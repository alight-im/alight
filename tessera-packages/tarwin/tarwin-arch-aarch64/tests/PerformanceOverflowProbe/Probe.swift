// Production-Swift half of the aarch64 shared performance-overflow probe
// (Tarwin sections 18.2 and 28.3). Boot.S owns reset, the QEMU virt GIC
// fixture and the first counter programming; this file owns the objects
// whose behavior is under test: the hard-lockup source, the sampling
// performance session, the fixed-bitmap overflow router and the shared PMU
// PPI service route.
//
// The assembly half deliberately programs both counters with the same event,
// privilege filter and 65536-cycle period before exposing the PPI. Production
// `arm` then reprograms those exact facts with readbacks. Their first
// overflow therefore arrives as one architectural PMOVSCLR bitmap containing
// the watchdog and profiling bits together. Interrupt dispatch must consume
// that one masked generation, restart both owners, and capture a bounded
// frame-pointer sample only for the profiling counter.
import KCore
import TarwinArchAarch64

@_extern(c, "probe_fail") func reportFailure(_ code: UInt64)
func fail(_ code: UInt64) -> Never {
  reportFailure(code)
  while true {}
}
@_extern(c, "probe_words_address") func probeWordsAddress() -> UInt64
@_extern(c, "probe_stack_start_address") func probeStackStartAddress() -> UInt64
@_extern(c, "probe_stack_end_address") func probeStackEndAddress() -> UInt64

let pmuInterruptID: UInt32 = 23
let redistributorBase: UInt64 = 0x080a_0000
let samplePeriod: UInt64 = 65_536

enum Word: UInt64 {
  case serviceCount
  case heartbeats
  case profilingOverflows
  case failedRestarts
  case foreignRoutes
  case firstSnapshot
  case firstRestarted
  case acceptedSamples
  case completedSampleChains
  case sampleEvidenceMismatches
  case unexpectedRoutes
  case interruptedPC
  case completionFailures
  case lostSamples
  case foreignSessions
  case unownedOverflows
}

// Invariant: Boot.S reserves sixteen aligned zeroed words at `probe_words`,
// never used except as `KernelAtomicUInt64` storage; `Word` has fewer cases.
func word(_ which: Word) -> UnsafeMutablePointer<KernelAtomicUInt64> {
  unsafe UnsafeMutablePointer<KernelAtomicUInt64>(
    bitPattern: UInt(probeWordsAddress() + which.rawValue * 8))!
}
func read(_ which: Word) -> UInt64 { unsafe word(which).pointee.loadAcquire() }
func write(_ which: Word, _ value: UInt64) { unsafe word(which).pointee.storeRelease(value) }
func count(_ which: Word) { _ = unsafe word(which).pointee.wrappingAddSeqCst(1) }

nonisolated(unsafe) var sharedRoute: ArmPerformanceCounterInterruptRoute?
nonisolated(unsafe) var profilingRouter = ArmPerformanceCounterOverflowRouter()
nonisolated(unsafe) var hardLockupSource: ArmHardLockupSource?
nonisolated(unsafe) var profilingCounterIndex: UInt8 = 0
nonisolated(unsafe) var profilingEvent: ArmPerformanceCounterEvent?
nonisolated(unsafe) var privateInterruptAllocation = ArmGICPrivateInterruptAllocation()

struct ProbeChainMemory: ArmCallChainMemory {
  // Invariant: the walker validates that this address is inside the probe's
  // boot-stack window before calling; translation is off in the fixture and
  // the interrupted CPU is quiescent for the duration of this service.
  mutating func readWord(at address: UInt64) -> UInt64? {
    unsafe UnsafePointer<UInt64>(bitPattern: UInt(address))?.pointee
  }
}

struct ProbeSampleSink: ArmPerformanceCounterOverflowSampleSink {
  mutating func consumeOverflowSample(_ sample: ArmPerformanceSampleEvidence) -> Bool {
    count(.acceptedSamples)
    guard let expectedEvent = profilingEvent,
      sample.counterIndex == profilingCounterIndex,
      sample.event == expectedEvent,
      sample.sampleOrdinal != 0,
      sample.guardedControlCallChain == nil,
      sample.callChain.count >= 2,
      sample.callChain[0] == read(.interruptedPC)
    else {
      count(.sampleEvidenceMismatches)
      return false
    }
    if sample.callChain.termination == .complete {
      count(.completedSampleChains)
    }
    return true
  }
}

func performanceEvent() -> ArmPerformanceCounterEvent? {
  ArmPerformanceCounterEvent(rawEvent: 0x11, scope: .system)
}

/// Bounded wait used by Boot.S. Interrupts are expected while this compiled
/// Swift frame is live, so every profiling sample also exercises a real
/// frame-pointer record in the boot-stack window rather than only the ABI's
/// empty root chain. The return is one on arrival and zero on timeout.
@_cdecl("probe_wait_service")
func waitForService(_ target: UInt64) -> UInt64 {
  var spins: UInt64 = 0
  while read(.serviceCount) < target {
    spins &+= 1
    if spins > 0x40_0000 { return 0 }
    armWaitForInterrupt()
  }
  return 1
}

/// Cold-install and publish the production PPI route, then build and arm the
/// production overflow owners. No owned counter is running when the route is
/// published; the assembly fixture's earlier register writes only establish
/// the same quiescent starting state and prove the low-level accessors. A
/// nonzero return is the small-step failure number printed by Boot.S.
@_cdecl("probe_prepare")
func prepare() -> UInt64 {
  guard var interruptMachine = ArmGICPrivateInterruptMMIO(rdBase: redistributorBase),
    let space = ArmGICPrioritySpace(controlRegister: ArmGICCPUInterface.readControl()),
    let policy = armGICTarwinPseudoNMIPolicy(space: space)
  else { return 1 }
  let typer = ArmGICRedistributorTyper(rawValue: interruptMachine.readRedistributorTyper())
  var allocation = ArmGICPrivateInterruptAllocation()
  guard
    let route = ArmPerformanceCounterInterruptRoute(
      firmware: ArmFirmwareInterrupt(
        interruptID: pmuInterruptID, edgeTriggered: false, activeLow: false),
      redistributorTyper: typer,
      prioritySpace: space,
      pseudoNMIPolicy: policy,
      allocation: &allocation)
  else { return 2 }
  guard route.installMasked(
    interruptMachine: &interruptMachine, registerWritePolls: 1_000_000)
  else { return 3 }
  guard route.publish(
    interruptMachine: &interruptMachine, registerWritePolls: 1_000_000)
  else { return 4 }

  var machine = ArmLocalPerformanceMonitorMachine()
  guard
    let source = ArmHardLockupSource.configure(
      nanoseconds: samplePeriod,
      countsPerSecond: 1_000_000_000,
      machine: &machine,
      requiredWidth: .bits32)
  else { return 5 }
  guard source.arm(&machine) else { return 6 }

  let discovered = armDiscoverPerformanceCounterEvidence(machine: &machine)
  guard let evidence = discovered.constrainingEventCounterWidth(.bits32),
    evidence.hasArchitectedPMU,
    evidence.counterCount >= 2,
    source.counter.index == evidence.counterCount - 1,
    source.counter.index > 0,
    let event = performanceEvent(),
    evidence.supports(event)
  else { return 7 }

  let index = source.counter.index - 1
  guard
    let session = ArmPerformanceCounterSession(
      counterIndex: index,
      event: event,
      mode: .sampling(period: samplePeriod),
      evidence: evidence)
  else { return 8 }
  var router = ArmPerformanceCounterOverflowRouter()
  guard router.install(session), router.arm(counterIndex: index, machine: &machine)
  else { return 9 }

  profilingCounterIndex = index
  profilingEvent = event
  hardLockupSource = source
  profilingRouter = router
  sharedRoute = route
  privateInterruptAllocation = allocation
  return 0
}

/// Shared performance-monitor interrupt dispatch. This runs on the exception
/// stack with IRQs masked. The route masks the redistributor line before it
/// samples PMOVSCLR, so the profiling restart and watchdog claim consume one
/// hardware generation even when their counters overflow nearly together.
@_cdecl("tarwin_aarch64_exception_dispatch")
func dispatch(_ frameAddress: UInt64, _ slot: UInt64) {
  guard ArmExceptionVectorSlot(rawValue: UInt8(truncatingIfNeeded: slot)) == .currentSPxIRQ,
    let interrupt = ArmGICGroup1InterruptIO.acknowledge(),
    interrupt == pmuInterruptID,
    let route = sharedRoute,
    let source = hardLockupSource,
    let frameBase = unsafe UnsafeMutableRawPointer(bitPattern: UInt(frameAddress))
  else { fail(0x20) }

  // Invariant: the vector entry passes the base of its complete pinned trap
  // allocation, which is sixteen-byte aligned by the exception stack contract.
  let frameBytes = unsafe UnsafeMutableRawBufferPointer(
    start: frameBase, count: ArmTrapLayout.allocationSize)
  guard case .some(let frame) = unsafe ArmTrapFrame(bytes: frameBytes) else { fail(0x21) }
  write(.interruptedPC, frame.exceptionLink)

  guard
    let window = ArmCallChainWindow(
      baseAddress: probeStackStartAddress(),
      length: probeStackEndAddress() - probeStackStartAddress()),
    let walker = ArmFramePointerCallChainWalker(window: window, depth: 16)
  else { fail(0x22) }

  var machine = ArmLocalPerformanceMonitorMachine()
  guard var interruptMachine = ArmGICPrivateInterruptMMIO(rdBase: redistributorBase)
  else { fail(0x23) }
  var memory = ProbeChainMemory()
  var sink = ProbeSampleSink()
  var router = profilingRouter
  let result = route.serviceSharedSamples(
    interruptID: interrupt,
    hardLockup: source,
    router: &router,
    performanceMachine: &machine,
    interruptMachine: &interruptMachine,
    registerWritePolls: 1_000_000,
    frame: frame,
    walker: walker,
    memory: &memory,
    sink: &sink)
  profilingRouter = router
  ArmGICGroup1InterruptIO.finish(interrupt)

  switch result {
  case .completed(let service):
    if read(.serviceCount) == 0 {
      write(.firstSnapshot, service.pendingBits)
      write(.firstRestarted, service.counterSummary.restartedBits)
    }
    if let claim = service.watchdogClaim {
      switch claim {
      case .heartbeat: count(.heartbeats)
      case .heartbeatWithoutRestart: count(.failedRestarts)
      case .anotherOverflow: break
      }
    } else {
      count(.unexpectedRoutes)
    }
    let profilingBit = UInt64(1) << profilingCounterIndex
    if service.counterSummary.restartedBits & profilingBit != 0 {
      count(.profilingOverflows)
    }
    if service.counterSummary.restartFailedBits != 0 {
      count(.failedRestarts)
    }
    if service.counterSummary.lostSampleBits != 0 {
      count(.lostSamples)
    }
    if service.counterSummary.foreignSessionBits != 0 {
      count(.foreignSessions)
    }
    if service.counterSummary.unownedOverflowBits != 0 {
      count(.unownedOverflows)
    }
    count(.serviceCount)
  case .foreignSource(_), .foreignInterrupt:
    count(.foreignRoutes)
  case .completionFailed(_):
    count(.completionFailures)
  case .ownershipConflict, .maskFailed, .sampleCaptureRequired(_):
    count(.unexpectedRoutes)
  }
}

/// Stop both production owners before the assembly silence window. The
/// watchdog's event programming remains as ownership evidence, exactly as the
/// production disarm contract specifies; both interrupt-enable bits are clear.
@_cdecl("probe_disarm")
func disarmProbe() -> UInt64 {
  guard let source = hardLockupSource else { return 1 }
  var machine = ArmLocalPerformanceMonitorMachine()
  var router = profilingRouter
  guard router.stop(counterIndex: profilingCounterIndex, machine: &machine) != nil
  else { return 2 }
  profilingRouter = router
  source.disarm(&machine)
  return 0
}

@_cdecl("tarwin_aarch64_thread_work")
func threadWork(_ frame: UInt64, _ slot: UInt64) { fail(0x24) }
