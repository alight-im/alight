// Proves Tarwin's rv64 hard-lockup counter source (section 30.2 rule 2) and
// performance-session counter state (section 28.3) live on QEMU. Both are
// hardware performance counters found, configured, started, stopped and
// re-armed entirely through production package code, with overflow
// interrupts delivered by the hart through the real SBI PMU firmware
// interface. The profiling half runs on the same local-counter-overflow
// interrupt as the watchdog, so the probe also exercises the architecture's
// ownership attribution and shared acknowledge ordering.
//
// The probe checks, in order:
//
// 1. discovery through SBI PMU finds watchdog and profiling hpmcounters
//    whose periods fit, over real machine-mode firmware programming real
//    counter registers;
// 2. a claim with nothing pending is `anotherOverflow` and writes nothing;
// 3. once armed, the watchdog counter overflows within its period and the
//    hart takes the local counter-overflow interrupt: sip.LCOFIP and the
//    counter's scountovf bit are set when the handler is entered, and the
//    claim is a heartbeat — the pending bit is cleared in the order
//    Sscofpmf requires and the next whole period is loaded;
// 4. the profiling counter overflows too. Its owner stops it, accounts at
//    least one exact period, acknowledges the shared pending bit once and
//    restarts it with the production overflow state machine;
// 5. both counters overflow again: restart reopened their overflow bits;
// 6. after watchdog disarm no further heartbeat arrives; an overflow
//    already pending when that counter stopped is reported
//    `anotherOverflow` (ALREADY_STOPPED is ownership evidence the source is
//    disarmed), never a heartbeat. The profiling owner then releases its
//    counter with interrupts masked and its accounted total remains exact.
//
// The harness vector (Boot.S) is the probe's own, not the kernel's trap
// entry: what is measured here is the counters and their interrupt, not
// general trap routing. A nonzero result of `probe_main`, or the argument
// of `probe_fail`, is a failure number, printed by Boot.S as two letters
// ('a' is 0): the high and low four bits of the number.
import KCore
import TarwinArchRv64

@_extern(c, "probe_fail") func reportFailure(_ code: UInt64)
func fail(_ code: UInt64) -> Never {
  reportFailure(code)
  while true {}
}
@_extern(c, "probe_unexpected") func reportUnexpected(_ cause: UInt64, _ pc: UInt64)
@_extern(c, "probe_words_address") func wordsAddress() -> UInt64

let patience: UInt64 = 400_000_000
let counterOverflowCause = (UInt64(1) << 63) | 13

/// The words the handler and the main flow share; each is a kcore atomic.
enum Word: UInt64 {
  case heartbeats, anotherOverflows, traps, failedRestarts
  case logical, hpm, width, period, event
  case evidenceSIP, evidenceOVF
  case profilingHpm, profilingOverflows, profilingRestarts
  case profilingInconsistent, unexpectedRoutes
}

// Invariant: Boot.S reserves sixteen zeroed 8-byte-aligned words at
// `probe_words`, never used as anything but `KernelAtomicUInt64`, whose
// layout is one such word; `Word` has no more than sixteen cases.
func word(_ which: Word) -> UnsafeMutablePointer<KernelAtomicUInt64> {
  unsafe UnsafeMutablePointer<KernelAtomicUInt64>(
    bitPattern: UInt(wordsAddress() + which.rawValue * 8))!
}
func read(_ which: Word) -> UInt64 { unsafe word(which).pointee.loadAcquire() }
func write(_ which: Word, _ value: UInt64) { unsafe word(which).pointee.storeRelease(value) }
func count(_ which: Word) { _ = unsafe word(which).pointee.wrappingAddSeqCst(1) }

/// The profiling counter owned by this probe. Interrupts are masked in the
/// trap handler and again before main inspects or releases it, so the single
/// hart has no concurrent access despite the necessarily nonisolated object.
nonisolated(unsafe) var profilingState: Rv64ProfiledCounter?

func spinUntil(_ limit: UInt64, _ done: () -> Bool) -> Bool {
  var spins: UInt64 = 0
  while !done() {
    spins &+= 1
    if spins > limit { return false }
    rv64SpinPause()
  }
  return true
}

/// The source under test, reconstructed in the trap handler from the words
/// the main flow published before arming: the counter's logical index, hpm
/// number, width, the period and the event.
func publishedSource() -> Rv64HardLockupSource? {
  let info = Rv64PMUCounterInfo(
    rawValue: (0xc00 + read(.hpm)) | (read(.width) - 1) << 12)
  guard let counter = Rv64LockupCounter(logicalIndex: read(.logical), info: info),
    let event = Rv64LockupCounterEvent(rawValue: UInt8(read(.event))),
    let source = Rv64HardLockupSource(counter: counter, event: event, period: read(.period))
  else { return nil }
  return source
}

/// The ownership set of the interrupted hart, reconstructed from published
/// counter identities. The watchdog reservation is permanent. The profiling
/// counter remains owned until main masks interrupts and releases it at the
/// end, so sticky overflow evidence can never be reinterpreted as foreign
/// while the live part of the probe is running.
func trapOwnership() -> Rv64CounterOverflowOwnership {
  var ownership = Rv64CounterOverflowOwnership()
  _ = ownership.reserveHardLockup(UInt8(read(.hpm)))
  let profilingHpm = read(.profilingHpm)
  if profilingHpm != 0 { _ = ownership.acquireProfiling(UInt8(profilingHpm)) }
  return ownership
}

/// Drain the one profiling counter of this probe. `sharedAcknowledged` is
/// true when the watchdog claim has already performed the hart-wide
/// acknowledge. Otherwise this owner stops first, acknowledges once, then
/// restarts, the order required for Sscofpmf to reopen the counter's OF bit.
func drainProfiling(
  mask: UInt32,
  machine: inout Rv64LocalPerformanceMachine,
  sharedAcknowledged: Bool
) {
  let hpm = read(.profilingHpm)
  guard hpm != 0, mask == UInt32(1) << UInt32(hpm) else { fail(0x40) }
  guard var state = profilingState else { fail(0x41) }

  let stopped = state.stopForOverflow(&machine)
  guard case .stopped(let account) = stopped else { fail(0x42) }
  if account.inconsistent { count(.profilingInconsistent) }
  guard account.periods != 0 else { fail(0x43) }

  if !sharedAcknowledged { machine.clearCounterOverflowPending() }
  guard state.restartAfterOverflow(&machine) else { fail(0x44) }
  profilingState = state
  count(.profilingOverflows)
  count(.profilingRestarts)
}

/// Runs on the harness vector with supervisor interrupts off.
@_cdecl("probe_trap")
func trap(_ cause: UInt64, _ pc: UInt64) {
  count(.traps)
  guard cause == counterOverflowCause else {
    reportUnexpected(cause, pc)
    while true {}
  }
  guard let source = publishedSource() else { fail(0x20) }
  var machine = Rv64LocalPerformanceMachine()
  let pendingBefore = machine.readInterruptPending()
  let overflowBefore = machine.readSCounterOverflow()
  let ownership = trapOwnership()
  let route = rv64CounterOverflowRoute(
    interruptPendingWord: pendingBefore,
    counterOverflowWord: overflowBefore,
    ownership: ownership)

  switch route {
  case .hardLockupFirst(let attribution):
    switch source.claim(&machine) {
    case .heartbeat:
      // The first heartbeat carries the ownership evidence: the interrupt
      // was pending and the overflow bit was the watchdog counter's own.
      if read(.heartbeats) == 0 {
        write(.evidenceSIP, pendingBefore)
        write(.evidenceOVF, overflowBefore)
      }
      count(.heartbeats)
      if attribution.profilingDrainRequired {
        drainProfiling(
          mask: attribution.profilingMask, machine: &machine, sharedAcknowledged: true)
      }
    case .anotherOverflow:
      // Only a stale overflow of the disarmed watchdog counter reaches
      // this result. The claim rightly leaves the machine untouched. If a
      // profiling overflow accompanied it, that owner performs the shared
      // acknowledge; otherwise the harness clears the stale pending bit.
      if attribution.profilingDrainRequired {
        drainProfiling(
          mask: attribution.profilingMask, machine: &machine, sharedAcknowledged: false)
      } else {
        machine.clearCounterOverflowPending()
      }
      count(.anotherOverflows)
    case .heartbeatWithoutRestart:
      count(.failedRestarts)
    }
  case .profiling(let attribution):
    drainProfiling(
      mask: attribution.profilingMask, machine: &machine, sharedAcknowledged: false)
  case .malformedOverflowWord(_), .quiescent(_), .spurious, .machineFault(_):
    count(.unexpectedRoutes)
  }
}

@_cdecl("probe_main")
func main() -> UInt64 {
  var machine = Rv64LocalPerformanceMachine()
  // Periods of 2048 counts: long enough that a handful of instructions
  // separate two overflows, short enough that the periods pass well inside
  // the spin bounds at any counting rate the machine offers.
  guard
    let source = Rv64HardLockupSource.configure(
      nanoseconds: 2048, countsPerSecond: 1_000_000_000, machine: &machine)
  else { return 0x10 }
  guard source.counter.hpmIndex >= 3, source.counter.width >= 32 else { return 0x11 }

  // A claim with nothing pending neither claims nor writes.
  guard source.claim(&machine) == .anotherOverflow else { return 0x12 }

  var ownership = Rv64CounterOverflowOwnership()
  guard ownership.reserveHardLockup(source.counter.hpmIndex) else { return 0x30 }

  // Inventory is fixed once, then acquisition must avoid the watchdog's
  // lifetime reservation and choose another overflow-capable hpmcounter.
  let inventory: Rv64PerformanceCounterInventory
  switch Rv64PerformanceCounterInventory.probe(machine: &machine) {
  case .success(let probed): inventory = probed
  case .failure: return 0x31
  }
  guard let filtering = Rv64PerformanceFilteringEvidence(
    machineCounterAccess: UInt64(Rv64CounterOverflowBits.validHpmMask),
    exactPrivilegeFiltering: true)
  else { return 0x32 }
  let program: Rv64PerformanceCounterProgram
  switch Rv64PerformanceCounterAcquisition.acquire(
    event: .general(.cpuCycles),
    privilege: .supervisor,
    period: 2048,
    inventory: inventory,
    evidence: filtering,
    ownership: &ownership,
    machine: &machine)
  {
  case .success(let acquired): program = acquired
  case .failure: return 0x33
  }
  guard program.counter.hpmIndex != source.counter.hpmIndex else { return 0x34 }

  var profiling = Rv64ProfiledCounter(program: program)
  guard profiling.start(&machine) else { return 0x35 }
  profilingState = profiling
  write(.profilingHpm, UInt64(program.counter.hpmIndex))

  // Publish the watchdog source before the first interrupt can arrive.
  write(.logical, source.counter.logicalIndex)
  write(.hpm, UInt64(source.counter.hpmIndex))
  write(.width, UInt64(source.counter.width))
  write(.period, source.period)
  write(.event, UInt64(source.event.rawValue))

  guard source.arm(&machine) else { return 0x13 }
  rv64UnmaskInterrupts()

  // 3. The first watchdog overflow is a heartbeat with ownership evidence.
  guard spinUntil(patience, { read(.heartbeats) == 1 }) else { return 0x14 }
  guard read(.failedRestarts) == 0 else { return 0x15 }
  guard read(.evidenceSIP) & Rv64InterruptEnable.counterOverflow != 0 else { return 0x16 }
  guard read(.evidenceOVF) & source.counter.overflowMask != 0 else { return 0x17 }

  // 4. The same architectural interrupt delivers profiling overflow work.
  guard spinUntil(patience, { read(.profilingOverflows) >= 1 }) else { return 0x36 }
  guard read(.profilingRestarts) == read(.profilingOverflows) else { return 0x37 }
  guard read(.profilingInconsistent) == 0 else { return 0x38 }

  // 5. Both restarts reopened their overflow bits: interrupts repeat.
  guard spinUntil(patience, { read(.heartbeats) >= 2 }) else { return 0x18 }
  guard spinUntil(patience, { read(.profilingOverflows) >= 2 }) else { return 0x39 }
  guard read(.failedRestarts) == 0 else { return 0x19 }

  // 6. Disarmed, the watchdog produces no further heartbeat. An overflow
  // already pending when the counter stopped may still interrupt once; the
  // claim then reports anotherOverflow because the counter is already
  // stopped, which is counted, not failed. The window is many periods.
  _ = rv64MaskInterrupts()
  let heartbeatsBeforeDisarm = read(.heartbeats)
  source.disarm(&machine)
  rv64UnmaskInterrupts()
  _ = spinUntil(2_000_000, { false })
  guard read(.heartbeats) == heartbeatsBeforeDisarm else { return 0x1a }
  guard read(.failedRestarts) == 0 else { return 0x1b }
  guard read(.unexpectedRoutes) == 0 else { return 0x1c }

  // Once interrupts are masked the hart is again single-threaded. Releasing
  // the profiling counter must stop counting without losing the accounted
  // total or its ownership token.
  _ = rv64MaskInterrupts()
  guard var finalProfiling = profilingState else { return 0x3a }
  guard finalProfiling.completedSamples != 0, finalProfiling.total >= 2048 else { return 0x3b }
  guard finalProfiling.release(&machine, ownership: &ownership) else { return 0x3c }
  profilingState = nil
  guard ownership.owner(ofHpm: program.counter.hpmIndex) == .unowned else { return 0x3d }
  return 0
}
