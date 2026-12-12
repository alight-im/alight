// The x64 boundary of the multiprocessor scheduling probe
// (`../SMPSchedulingProbe/Scenario.swift`): four CPUs of QEMU's q35 machine,
// started with INIT and startup interrupts, each with its local APIC in
// x2APIC mode and that APIC's timer in TSC-deadline mode as its one-shot
// timer, and the kernel's reschedule and remote-call interrupts between them.
// The counter is
// the time-stamp counter, at the rate the machine reports, corroborated
// against the power-management timer (`tarwin-time/tests/X64CounterRate.swift`).
//
// That timer exists only under hardware virtualization, where time is the
// host's: Monotonic is one clock for the four CPUs, so it cannot leave out
// what the host took from one of them, as the one-CPU probe's clock does.
// The probe instead reports how long the host kept its CPUs off the
// processors, and `run.sh` reads a failed run against that.
import KCore
import TarwinArchX64
import TarwinSched
import TarwinSchedPorts
import TarwinTime

@_extern(c, "probe_unexpected") func reportUnexpected(_ vector: UInt64, _ rip: UInt64)
@_extern(c, "probe_vector_stubs_address") func vectorStubsAddress() -> UInt64
@_extern(c, "probe_cpu_block_address") func cpuBlockAddress(_ cpu: UInt64) -> UInt64
@_extern(c, "probe_exception_stack_top") func exceptionStackTop(_ cpu: UInt64) -> UInt64
@_extern(c, "probe_thread_entry_address") func threadEntryAddress() -> UInt64
@_extern(c, "probe_context_address") func contextAddress(_ index: UInt64) -> UInt64
@_extern(c, "probe_idt_address") func idtAddress() -> UInt64
@_extern(c, "probe_arrived_address") func arrivedAddress() -> UInt64
@_extern(c, "probe_host_text_address") func hostTextAddress() -> UInt64
@_extern(c, "probe_install_trampoline") func installTrampoline(_ cpu: UInt64) -> UInt64
@_extern(c, "probe_idle_wait") func idleWait()
@_extern(c, "probe_steal_physical_address") func stealPhysicalAddress(_ cpu: UInt64) -> UInt64
@_extern(c, "probe_stolen_ns") func stolenNS(_ cpu: UInt64) -> UInt64
// TarwinTime's counter veneer (`tarwin-time/tools/X64Timer.swift`).
@_extern(c, "tarwin_x64_tsc_ticks") func platformCounterTicks() -> UInt64

let passMessage: StaticString = "X64-SMP-SCHEDULING\n"
let timerVector: UInt8 = 0x40
let spuriousVector: UInt8 = 0xff
// KVM's paravirtual interface: the leaf "KVMKVMKVM" announces, its feature
// leaf, and the stolen-time feature and register.
let kvmFeatureLeaf: UInt32 = 0x4000_0001
let kvmStealTimeFeature: UInt32 = 1 << 5
let kvmStealTimeMSR: UInt32 = 0x4b56_4d03

// Offsets inside a CPU's block (Boot.S, probe_cpu_block_address). The
// architecture's control block is the first 128 bytes.
let controlBytes = 128
let numberOffset: UInt64 = 128
let gdtOffset: UInt64 = 192
let tssOffset: UInt64 = 256
let pointerOffset: UInt64 = 384

/// The counter's corroborated rate, set once by `main` before another CPU
/// or a thread exists.
nonisolated(unsafe) var counterHz: UInt64 = 0

func platformCounterFrequency() -> UInt64 { counterHz }
func platformMaskInterrupts() -> UInt64 { x64MaskInterrupts() }
func platformRestoreInterrupts(_ mask: UInt64) { x64RestoreInterrupts(mask) }
func platformEnableInterrupts() { x64UnmaskInterrupts() }
func platformSpinHint() { x64SpinPause() }

/// HLT with interrupts masked would never end. The idle loop calls this
/// with them masked and unmasks them afterwards; here they are unmasked by
/// the instruction before the HLT, which takes effect only after it, so an
/// interrupt that is already pending ends the wait.
func platformWaitForInterrupt() { idleWait() }

// The whole-machine x64 idle composition used by the scheduler probe. Every
// array is pinned in the arena before a secondary CPU starts. Each CPU
// probes its own MONITOR/MWAIT CPUID evidence as it comes up; the boot CPU
// finishes the parallel tables and publishes the composition once with a
// release store. Before that publication, and on a machine whose processors
// do not enumerate two distinct usable MWAIT states, the probe keeps its
// interrupt-only HLT boundary rather than mistaking emulation limits for a
// scheduler result.
let x64KernelIdleRowCount = 3
// Composition outcomes reported in `idle.x64.composition.state`: nothing
// decided, published, no distinct MWAIT pair, malformed parallel machine
// storage, heterogeneous timer retention, or a refused per-CPU table.
let x64IdleCompositionUndecided: UInt64 = 0
let x64IdleCompositionPublished: UInt64 = 1
let x64IdleCompositionNoMonitorPair: UInt64 = 2
let x64IdleCompositionMalformed: UInt64 = 3
let x64IdleCompositionHeterogeneousRetention: UInt64 = 4
let x64IdleCompositionTableRefused: UInt64 = 5
nonisolated(unsafe) var x64IdleCapabilitiesAddress: UInt = 0
nonisolated(unsafe) var x64IdleRetentionsAddress: UInt = 0
nonisolated(unsafe) var x64IdleEntriesAddress: UInt = 0
nonisolated(unsafe) var x64IdleOutputsAddress: UInt = 0
nonisolated(unsafe) var x64IdleTablesAddress: UInt = 0
nonisolated(unsafe) var x64IdleWordsAddress: UInt = 0
nonisolated(unsafe) var x64IdleObservationsAddress: UInt = 0
nonisolated(unsafe) var x64IdleCompositionAddress: UInt = 0
nonisolated(unsafe) var x64IdlePublicationAddress: UInt = 0
nonisolated(unsafe) var x64IdleCompositionState: UInt64 = x64IdleCompositionUndecided
nonisolated(unsafe) var x64IdlePrepares = InlineArray<4, UInt64>(repeating: 0)
nonisolated(unsafe) var x64IdlePublishCalls = InlineArray<4, UInt64>(repeating: 0)
nonisolated(unsafe) var x64IdlePublishSignals = InlineArray<4, UInt64>(repeating: 0)
nonisolated(unsafe) var x64IdleComposedEntries = InlineArray<4, UInt64>(repeating: 0)
nonisolated(unsafe) var x64IdleMonitorWaits = InlineArray<4, UInt64>(repeating: 0)
nonisolated(unsafe) var x64IdleMonitorSignalWakes = InlineArray<4, UInt64>(repeating: 0)
nonisolated(unsafe) var x64IdleHaltWaits = InlineArray<4, UInt64>(repeating: 0)
nonisolated(unsafe) var x64IdleFallbackWaits = InlineArray<4, UInt64>(repeating: 0)

// Invariant: the addresses above name complete pinned arena arrays of
// `cpuCount` elements after `platformInitializeKernelIdle`; no element is
// read through these helpers before the owner initialized it.
func x64IdleCapabilities() -> UnsafeMutableBufferPointer<X64MonitorWaitCapabilities> {
  let base = unsafe UnsafeMutablePointer<X64MonitorWaitCapabilities>(
    bitPattern: x64IdleCapabilitiesAddress)!
  return unsafe UnsafeMutableBufferPointer(start: base, count: cpuCount)
}

func x64IdleRetentions() -> UnsafeMutableBufferPointer<X64IdleRetention> {
  let base = unsafe UnsafeMutablePointer<X64IdleRetention>(bitPattern: x64IdleRetentionsAddress)!
  return unsafe UnsafeMutableBufferPointer(start: base, count: cpuCount)
}

/// Probe the idle evidence of the CPU executing this call. CPUID is a
/// per-CPU fact; storing the boot CPU's answer for another processor would
/// silently borrow hardware evidence the composition explicitly rejects.
// Invariant: `cpu` is bounded before the pinned parallel cells are written.
func x64ProbeKernelIdleEvidence(on cpu: Int) {
  guard cpu >= 0, cpu < cpuCount,
    x64IdleCapabilitiesAddress != 0, x64IdleRetentionsAddress != 0
  else { return }
  let highestBasic = cpuid(0, 0, 0)
  let powerLeaf = highestBasic >= 6 ? cpuid(6, 0, 0) : 0
  let highestExtended = cpuid(0x8000_0000, 0, 0)
  let invariantLeaf = highestExtended >= 0x8000_0007 ? cpuid(0x8000_0007, 0, 3) : 0
  unsafe x64IdleCapabilities()[cpu] = x64ProbeMonitorWait()
  unsafe x64IdleRetentions()[cpu] = X64IdleRetention(
    cpuid6EAX: powerLeaf, cpuid80000007EDX: invariantLeaf)
}

/// Reserve and initialize the fixed storage of the composition. Nothing is
/// published here because three processors have not yet probed their own
/// evidence; readers use the atomic publication word, never these addresses
/// directly.
func platformInitializeKernelIdle() {
  let capabilities = reserve(X64MonitorWaitCapabilities.self, cpuCount)
  unsafe capabilities.initialize(
    repeating: X64MonitorWaitCapabilities(
      cpuid1ECX: 0, leaf5: (eax: 0, ebx: 0, ecx: 0, edx: 0)),
    count: cpuCount)
  x64IdleCapabilitiesAddress = UInt(bitPattern: capabilities)

  let retentions = reserve(X64IdleRetention.self, cpuCount)
  unsafe retentions.initialize(
    repeating: X64IdleRetention(cpuid6EAX: 0, cpuid80000007EDX: 0), count: cpuCount)
  x64IdleRetentionsAddress = UInt(bitPattern: retentions)

  let entries = reserve(X64SchedulerIdleState.self, cpuCount * x64KernelIdleRowCount)
  let states = probeIdleStates()
  for index in 0..<(cpuCount * x64KernelIdleRowCount) {
    unsafe (entries + index).initialize(
      to: X64SchedulerIdleState(scheduler: states[0], kind: .halt))
  }
  x64IdleEntriesAddress = UInt(bitPattern: entries)

  let outputs = reserve(IdleState.self, cpuCount * x64KernelIdleRowCount)
  unsafe outputs.initialize(repeating: states[0], count: cpuCount * x64KernelIdleRowCount)
  x64IdleOutputsAddress = UInt(bitPattern: outputs)

  let tables = reserve(X64SchedulerIdleTable.self, cpuCount)
  x64IdleTablesAddress = UInt(bitPattern: tables)

  let words = reserve(X64IdleWakeWord?.self, cpuCount)
  unsafe words.initialize(repeating: nil, count: cpuCount)
  x64IdleWordsAddress = UInt(bitPattern: words)

  let observations = reserve(X64SchedulerIdleObservation.self, cpuCount)
  unsafe observations.initialize(repeating: X64SchedulerIdleObservation(), count: cpuCount)
  x64IdleObservationsAddress = UInt(bitPattern: observations)

  let composition = reserve(X64KernelIdleComposition.self, 1)
  x64IdleCompositionAddress = UInt(bitPattern: composition)
  let publication = reserve(KernelAtomicUInt64.self, 1)
  unsafe publication.initialize(to: KernelAtomicUInt64(0))
  x64IdlePublicationAddress = UInt(bitPattern: publication)

  // CPU zero is already running when the arena storage appears; secondary
  // CPUs probe themselves in `bringUp` before their arrival is published.
  x64ProbeKernelIdleEvidence(on: platformCurrentCPU())
}

/// The two distinct MONITOR/MWAIT rows this CPU can enter, or nil when its
/// enumeration has only C1 sub-state zero. The shallow row is always C1;
/// the deep row is the deepest enumerated hint. Interrupts are held pending
/// where the processor enumerates that extension, which lets the idle loop
/// re-examine scheduler state before any handler runs.
func x64KernelIdleMonitorPair(
  _ capabilities: X64MonitorWaitCapabilities
) -> (shallow: X64IdleHint, deep: X64IdleHint, delivery: X64IdleInterruptDelivery)? {
  let delivery: X64IdleInterruptDelivery = capabilities.interruptBreak ? .heldPending : .taken
  let shallow = X64IdleHint.c1
  guard capabilities.admits(shallow, delivery: delivery) else { return nil }
  var deepest: X64IdleHint? = nil
  var cState = 1
  while cState <= 7 {
    let subStates = capabilities.subStateCount(cState: cState)
    var subState = 0
    while subState < subStates {
      if let hint = X64IdleHint(cState: cState, subState: subState),
        hint != shallow, capabilities.admits(hint, delivery: delivery)
      {
        deepest = hint
      }
      subState &+= 1
    }
    cState &+= 1
  }
  guard let deep = deepest else { return nil }
  return (shallow: shallow, deep: deep, delivery: delivery)
}

/// Build and publish the fixed composition once every CPU has arrived. A
/// machine without two distinct MWAIT rows keeps the legacy HLT boundary;
/// that is hardware evidence, not a table silently filtered after boot.
func platformFinishKernelIdle() {
  guard x64IdleCapabilitiesAddress != 0, x64IdleRetentionsAddress != 0,
    x64IdleEntriesAddress != 0, x64IdleOutputsAddress != 0,
    x64IdleTablesAddress != 0, x64IdleWordsAddress != 0,
    x64IdleObservationsAddress != 0, x64IdleCompositionAddress != 0,
    x64IdlePublicationAddress != 0
  else { return }

  // Re-probe the boot CPU at the serialization point so every cell is
  // written after the final CPU's arrival, in the same machine state.
  x64ProbeKernelIdleEvidence(on: platformCurrentCPU())
  let capabilities = unsafe x64IdleCapabilities()
  let retentions = unsafe x64IdleRetentions()
  let machineRetention = unsafe retentions[0]
  for cpu in 1..<cpuCount {
    guard unsafe retentions[cpu] == machineRetention else {
      x64IdleCompositionState = x64IdleCompositionHeterogeneousRetention
      return
    }
  }

  let capabilityView = unsafe UnsafeBufferPointer(
    start: capabilities.baseAddress, count: capabilities.count)
  guard
    let uniformBlock = unsafe x64KernelIdleUniformWakeBlockBytes(capabilityView),
    let wakeBytes = unsafe x64KernelIdleWakeStorageBytes(capabilities: capabilityView)
  else {
    x64IdleCompositionState = x64IdleCompositionMalformed
    return
  }

  let wakeStorage: UnsafeMutableRawBufferPointer
  if uniformBlock == 0 {
    wakeStorage = unsafe UnsafeMutableRawBufferPointer(start: nil, count: 0)
  } else {
    let storage = reserveAlignedBytes(wakeBytes, alignment: UInt64(uniformBlock))
    wakeStorage = unsafe UnsafeMutableRawBufferPointer(start: storage, count: wakeBytes)
  }
  let wordBase = unsafe UnsafeMutablePointer<X64IdleWakeWord?>(bitPattern: x64IdleWordsAddress)!
  let words = unsafe UnsafeMutableBufferPointer(start: wordBase, count: cpuCount)
  guard unsafe x64BuildKernelIdleWakeWords(
    capabilities: capabilityView, storage: wakeStorage, into: words)
  else {
    x64IdleCompositionState = x64IdleCompositionMalformed
    return
  }

  let entriesBase = unsafe UnsafeMutablePointer<X64SchedulerIdleState>(
    bitPattern: x64IdleEntriesAddress)!
  let outputsBase = unsafe UnsafeMutablePointer<IdleState>(bitPattern: x64IdleOutputsAddress)!
  let tablesBase = unsafe UnsafeMutablePointer<X64SchedulerIdleTable>(
    bitPattern: x64IdleTablesAddress)!
  let states = probeIdleStates()
  for cpu in 0..<cpuCount {
    let cpuCapabilities = unsafe capabilities[cpu]
    guard let pair = x64KernelIdleMonitorPair(cpuCapabilities) else {
      x64IdleCompositionState = x64IdleCompositionNoMonitorPair
      return
    }
    let entries = unsafe entriesBase.advanced(by: cpu * x64KernelIdleRowCount)
    unsafe entries.pointee = X64SchedulerIdleState(scheduler: states[0], kind: .halt)
    unsafe entries.advanced(by: 1).pointee = X64SchedulerIdleState(
      scheduler: states[1], kind: .monitor(pair.shallow, pair.delivery))
    unsafe entries.advanced(by: 2).pointee = X64SchedulerIdleState(
      scheduler: states[2], kind: .monitor(pair.deep, pair.delivery))
    let entryBuffer = unsafe UnsafeBufferPointer(start: entries, count: x64KernelIdleRowCount)
    let outputs = unsafe outputsBase.advanced(by: cpu * x64KernelIdleRowCount)
    let outputBuffer = unsafe UnsafeMutableBufferPointer(
      start: outputs, count: x64KernelIdleRowCount)
    guard
      let table = unsafe X64SchedulerIdleTable(
        entries: entryBuffer, into: outputBuffer, capabilities: cpuCapabilities)
    else {
      x64IdleCompositionState = x64IdleCompositionTableRefused
      return
    }
    unsafe tablesBase.advanced(by: cpu).initialize(to: table)
  }

  let tables = unsafe UnsafeBufferPointer(start: tablesBase, count: cpuCount)
  let wakeWords = unsafe UnsafeBufferPointer(start: wordBase, count: cpuCount)
  let observationBase = unsafe UnsafeMutablePointer<X64SchedulerIdleObservation>(
    bitPattern: x64IdleObservationsAddress)!
  let observations = unsafe UnsafeMutableBufferPointer(start: observationBase, count: cpuCount)
  // The scheduler CPU descriptions of this probe mark sibling leakage as a
  // machine property, so idle entry overwrites the CPU buffers as the
  // architecture port defines for that evidence.
  guard
    let composition = unsafe X64KernelIdleComposition(
      tables: tables, wakeWords: wakeWords, observations: observations,
      capabilities: capabilityView, retention: machineRetention, clearBuffers: true)
  else {
    x64IdleCompositionState = x64IdleCompositionMalformed
    return
  }
  let storage = unsafe UnsafeMutablePointer<X64KernelIdleComposition>(
    bitPattern: x64IdleCompositionAddress)!
  unsafe storage.initialize(to: composition)
  let publication = unsafe UnsafeMutablePointer<KernelAtomicUInt64>(
    bitPattern: x64IdlePublicationAddress)!
  unsafe publication.pointee.storeRelease(UInt64(UInt(bitPattern: storage)))
  x64IdleCompositionState = x64IdleCompositionPublished
}

/// The published composition, with acquire ordering matching the boot CPU's
/// release publication. Nil before publication or when the machine cannot
/// use MONITOR/MWAIT rows.
func x64PublishedKernelIdleComposition() -> X64KernelIdleComposition? {
  guard x64IdlePublicationAddress != 0 else { return nil }
  let publication = unsafe UnsafeMutablePointer<KernelAtomicUInt64>(
    bitPattern: x64IdlePublicationAddress)!
  let address = unsafe publication.pointee.loadAcquire()
  guard address != 0,
    let composition = unsafe UnsafePointer<X64KernelIdleComposition>(bitPattern: UInt(address))
  else { return nil }
  return unsafe composition.pointee
}

func platformPrepareIdleWait(on cpu: Int) {
  guard let composition = x64PublishedKernelIdleComposition() else { return }
  if cpu >= 0, cpu < cpuCount { x64IdlePrepares[cpu] &+= 1 }
  composition.prepareWait(on: cpu)
}

func platformPublishThreadWork(to cpu: Int) {
  guard let composition = x64PublishedKernelIdleComposition() else { return }
  let publisher = platformCurrentCPU()
  if publisher >= 0, publisher < cpuCount {
    x64IdlePublishCalls[publisher] &+= 1
    if composition.signalWork(on: cpu) { x64IdlePublishSignals[publisher] &+= 1 }
  } else {
    _ = composition.signalWork(on: cpu)
  }
}

func platformIdleStates(on cpu: Int) -> UnsafeBufferPointer<IdleState> {
  guard let composition = x64PublishedKernelIdleComposition(),
    let table = composition.table(on: cpu)
  else { return probeIdleStates() }
  return table.idleStates
}

/// Enter the governor-selected state through the composed per-CPU lane.
/// The exact outcome is evidence only: every outcome already means the CPU
/// ran again, whether the wait was MWAIT or the architectural HLT fallback.
func platformEnterIdle(plan: IdleGovernorPlan) {
  guard let composition = x64PublishedKernelIdleComposition() else {
    platformWaitForInterrupt()
    return
  }
  let cpu = platformCurrentCPU()
  if cpu < 0 || cpu >= cpuCount {
    platformWaitForInterrupt()
    return
  }
  x64IdleComposedEntries[cpu] &+= 1
  guard let outcome = composition.enter(plan: plan, on: cpu) else {
    platformWaitForInterrupt()
    return
  }
  switch outcome {
  case .monitorWoke(_, let signalled):
    x64IdleMonitorWaits[cpu] &+= 1
    if signalled { x64IdleMonitorSignalWakes[cpu] &+= 1 }
  case .haltWoke:
    x64IdleHaltWaits[cpu] &+= 1
  case .portWoke:
    // The probe never makes a port row; keep this impossible outcome out of
    // the MONITOR/MWAIT evidence.
    x64IdleFallbackWaits[cpu] &+= 1
  case .monitorRefusedFallback, .portRefusedFallback, .timerUnsafeFallback,
    .missingStateFallback:
    x64IdleFallbackWaits[cpu] &+= 1
  }
}

func platformNoteKernelIdle() {
  var prepares: UInt64 = 0
  var calls: UInt64 = 0
  var signals: UInt64 = 0
  var entries: UInt64 = 0
  var monitorWaits: UInt64 = 0
  var signalWakes: UInt64 = 0
  var haltWaits: UInt64 = 0
  var fallbackWaits: UInt64 = 0
  for cpu in 0..<cpuCount {
    prepares &+= x64IdlePrepares[cpu]
    calls &+= x64IdlePublishCalls[cpu]
    signals &+= x64IdlePublishSignals[cpu]
    entries &+= x64IdleComposedEntries[cpu]
    monitorWaits &+= x64IdleMonitorWaits[cpu]
    signalWakes &+= x64IdleMonitorSignalWakes[cpu]
    haltWaits &+= x64IdleHaltWaits[cpu]
    fallbackWaits &+= x64IdleFallbackWaits[cpu]
  }
  // A published composition is not decoration: the SMP scenarios must have
  // prepared and entered it, at least one governed C1/deeper row must have
  // used MWAIT, and cross-processor scheduler work must have advanced a
  // monitored word. Otherwise the wiring compiled but was not exercised.
  // The failure numbers stay disjoint from the thermal ladder's 0xc8...0xcc
  // range so the probe's exit word names the evidence that was missing.
  if x64IdleCompositionState == x64IdleCompositionPublished {
    guard prepares != 0 else { fail(0xd9) }
    guard entries != 0 else { fail(0xda) }
    guard monitorWaits != 0 else { fail(0xdb) }
    guard calls != 0 else { fail(0xdc) }
    guard signals != 0 else { fail(0xdd) }
  }
  note("idle.x64.composition.state", x64IdleCompositionState)
  note("idle.x64.prepares", prepares)
  note("idle.x64.wake-word.calls", calls)
  note("idle.x64.wake-word.signals", signals)
  note("idle.x64.composed.entries", entries)
  note("idle.x64.monitor.waits", monitorWaits)
  note("idle.x64.monitor.signal-wakes", signalWakes)
  note("idle.x64.halt.waits", haltWaits)
  note("idle.x64.fallback.waits", fallbackWaits)
}

// Invariant: `bringUp` installs the CPU's block, 512 bytes reserved by
// Boot.S, as its per-CPU base before anything asks, and stores the number
// in the word after the architecture's control block; the block is never
// moved, and the caller has interrupts masked.
func platformCurrentCPU() -> Int {
  Int(unsafe UnsafePointer<UInt64>(bitPattern: UInt(x64PerCPUBase() + numberOffset))!.pointee)
}

func platformSetDeadline(_ deadline: UInt64?) -> Bool {
  unsafe setX64TscDeadline(deadline, clock: clocks.pointee)
}

func platformProgramCompare(_ word: UInt64) -> Bool {
  unsafe setX64TscCompare(word)
}

func platformDisarmCompare() {
  guard unsafe setX64TscCompare(nil) else { fail(0x1e) }
}

func platformPrepare(_ thread: UInt64) -> Bool {
  unsafe initializeX64MachineContext(
    storage: contextAddress(thread), stackTop: threadStackTop(thread),
    entry: threadEntryAddress(), argument: thread, shadowToken: 0)
}

/// The context a CPU saves into or restores from: a thread's own, or the
/// CPU's idle context for thread zero.
func context(_ thread: UInt64, on cpu: Int) -> UInt64 {
  contextAddress(thread == 0 ? threadLimit + UInt64(cpu) : thread)
}

func platformSwitch(from: UInt64, to: UInt64, on cpu: Int) {
  let top = to == 0 ? idleStackTop(UInt64(cpu)) : threadStackTop(to)
  // Invariant: Boot.S reserves this CPU's task-state segment at this
  // address, and `bringUp` loaded it.
  guard
    unsafe x64PublishThreadStack(
      top: top, supervisorShadowToken: 0,
      tss: UnsafeMutableRawPointer(bitPattern: UInt(cpuBlockAddress(UInt64(cpu)) + tssOffset))!)
  else { fail(0x1d) }
  unsafe switchX64MachineContext(save: context(from, on: cpu), restore: context(to, on: cpu))
}

// Invariant: Boot.S reserves a zeroed 8-byte-aligned word at
// `probe_arrived`, never used as anything but a `KernelAtomicUInt64`, whose
// layout is one such word.
var arrived: UnsafeMutablePointer<KernelAtomicUInt64> {
  unsafe UnsafeMutablePointer<KernelAtomicUInt64>(bitPattern: UInt(arrivedAddress()))!
}

func spinUntil(_ limit: UInt64, _ done: () -> Bool) -> Bool {
  var spins: UInt64 = 0
  while !done() {
    spins &+= 1
    if spins > limit { return false }
    x64SpinPause()
  }
  return true
}

/// Start a CPU: INIT, then the startup interrupt, a second one if the first
/// was not taken. A CPU's local APIC identifier is its number here.
func platformStartCPU(_ cpu: Int) -> Bool {
  guard
    let start = X64StartupIPIs(
      trampolinePhysical: installTrampoline(UInt64(cpu)), destination: UInt32(cpu))
  else { return false }
  let before = unsafe arrived.pointee.loadAcquire()
  x64SendInterruptCommand(start.initAssertCommand)
  _ = spinUntil(1_000_000, { false })
  x64SendInterruptCommand(start.startupCommand)
  if spinUntil(10_000_000, { unsafe arrived.pointee.loadAcquire() != before }) { return true }
  x64SendInterruptCommand(start.startupCommand)
  return spinUntil(200_000_000, { unsafe arrived.pointee.loadAcquire() != before })
}

func platformSendReschedule(to cpu: Int) -> Bool {
  x64SendKernelIPI(.reschedule, to: UInt32(cpu))
}

func platformSendRemoteCall(to cpu: Int) -> Bool {
  x64SendKernelIPI(.remoteCall, to: UInt32(cpu))
}

// Invariant: `address` is an 8-byte-aligned block Boot.S reserves, or a trap
// frame the entry assembly made, and `offset` a word offset inside it.
func store(_ address: UInt64, _ offset: Int, _ value: UInt64) {
  unsafe UnsafeMutablePointer<UInt64>(bitPattern: UInt(address) + UInt(offset))!.pointee = value
}

func load(_ address: UInt64, _ offset: Int) -> UInt64 {
  unsafe UnsafeMutablePointer<UInt64>(bitPattern: UInt(address) + UInt(offset))!.pointee
}

// Invariant: Boot.S reserves `count` writable bytes at `address`.
func bytes(_ address: UInt64, _ count: Int) -> UnsafeMutableRawBufferPointer {
  unsafe UnsafeMutableRawBufferPointer(
    start: UnsafeMutableRawPointer(bitPattern: UInt(address)), count: count)
}

/// Runs on the per-CPU exception stack. It may not switch threads there, so
/// it records the interrupt, silencing the timer when it is the timer's,
/// and asks for thread work.
@_cdecl("tarwin_x64_exception_dispatch")
func dispatch(_ frame: UInt64, _ vector: UInt64) {
  if vector == UInt64(timerVector) {
    x64EndOfInterrupt()
    guard setX64TscCompare(nil) else { fail(0x20) }
    timerInterrupt()
  } else if X64KernelIPI(acknowledgedVector: vector) == .reschedule {
    x64EndOfInterrupt()
    rescheduleInterrupt()
  } else if X64KernelIPI(acknowledgedVector: vector) == .remoteCall {
    // Finish first: a call posted while the queue drains must observe an
    // empty queue and raise a new remote-call interrupt.
    x64EndOfInterrupt()
    remoteCallInterrupt()
    return
  } else {
    reportUnexpected(vector, load(frame, X64TrapLayout.rip))
    while true {}
  }
  unsafe x64RequestThreadWork()
}

/// Runs on the interrupted thread's kernel stack with interrupts masked.
@_cdecl("tarwin_x64_thread_work")
func architectureThreadWork(_ frame: UInt64, _ vector: UInt64) {
  guard unsafe x64TakeThreadWork(), !x64InterruptsUnmasked() else { fail(0x21) }
  threadWork()
}

/// What the host took from the four CPUs so far, on one line. Boot.S calls
/// this before it ends the run, passed or failed.
// Invariant: Boot.S reserves 64 bytes at `probe_host_text`; the name is 15
// bytes and a value at most 20 digits, so with the newline and the NUL
// every index stays below 64. Only the CPU ending the run writes it.
@_cdecl("probe_host_report")
func hostReport() {
  var stolen: UInt64 = 0
  for cpu in 0..<cpuCount { stolen &+= stolenNS(UInt64(cpu)) }
  let name: StaticString = "host.stolen.ns="
  let text = unsafe UnsafeMutablePointer<UInt8>(bitPattern: UInt(hostTextAddress()))!
  var length = 0
  while length < name.utf8CodeUnitCount {
    unsafe text[length] = unsafe name.utf8Start[length]
    length &+= 1
  }
  var divisor: UInt64 = 10_000_000_000_000_000_000
  var started = false
  while divisor != 0 {
    let digit = stolen / divisor % 10
    if digit != 0 || started || divisor == 1 {
      unsafe text[length] = 0x30 &+ UInt8(truncatingIfNeeded: digit)
      length &+= 1
      started = true
    }
    divisor /= 10
  }
  unsafe text[length] = 0x0a
  unsafe text[length &+ 1] = 0
  write(hostTextAddress())
}

/// Bring up what a CPU owns: its control block and descriptor tables, its
/// local APIC with the timer taking TSC deadlines, and the hypervisor's
/// record of the time taken from it. A result is zero, or the step that
/// failed.
func bringUp(_ cpu: Int) -> UInt64 {
  let block = cpuBlockAddress(UInt64(cpu))
  let tss = block + tssOffset
  let gdt = block + gdtOffset
  let pointer = block + pointerOffset
  // Invariant: Boot.S reserves the 512-byte block at this address, zeroed
  // and used by this CPU alone.
  let words = unsafe UnsafeMutableBufferPointer<UInt64>(
    start: UnsafeMutablePointer<UInt64>(bitPattern: UInt(block)), count: controlBytes / 8)
  let exceptionTop = exceptionStackTop(UInt64(cpu))
  let idleTop = idleStackTop(UInt64(cpu))
  guard
    unsafe initializeX64PerCPUControlBlock(
      words, exceptionStackTop: exceptionTop, syscallStackTop: idleTop, speculation: .none),
    x64InstallPerCPUBase(block, bytes: controlBytes)
  else { return 0x01 }
  store(block, Int(numberOffset), UInt64(cpu))
  guard
    x64WriteTSS(
      into: bytes(tss, 104), rsp0: idleTop,
      ist: (
        exceptionTop, exceptionTop, exceptionTop, exceptionTop, exceptionTop, exceptionTop,
        exceptionTop
      )),
    x64WriteGDT(into: bytes(gdt, X64GDTLayout.byteCount), tssBase: tss)
  else { return 0x02 }
  // The pseudo-descriptor LGDT reads: a 16-bit limit, then the base.
  unsafe bytes(pointer, 10).storeBytes(
    of: UInt16(X64GDTLayout.byteCount - 1), toByteOffset: 0, as: UInt16.self)
  unsafe bytes(pointer, 10).storeBytes(of: gdt, toByteOffset: 2, as: UInt64.self)
  guard
    unsafe x64InstallSegmentation(
      gdtPointer: UnsafeRawBufferPointer(bytes(pointer, 10)),
      tssSelector: X64GDTLayout.tssSelector),
    // Reloading GS with a selector cleared its base.
    x64InstallPerCPUBase(block, bytes: controlBytes)
  else { return 0x03 }
  // One IDT for every CPU, written by the boot CPU before another starts.
  let idt = idtAddress()
  if cpu == 0 {
    for vector in 0..<256 {
      guard
        let gate = X64InterruptDescriptor(offset: vectorStubsAddress() + UInt64(vector) * 16)
      else { return 0x04 }
      store(idt, vector * 16, gate.low)
      store(idt, vector * 16 + 8, gate.high)
    }
  }
  guard x64WriteIDTPointer(into: bytes(pointer, 10), base: idt, entries: 256),
    unsafe x64InstallIDT(pointer: UnsafeRawBufferPointer(bytes(pointer, 10))),
    unsafe x64PublishThreadStack(
      top: idleTop, supervisorShadowToken: 0,
      tss: UnsafeMutableRawPointer(bitPattern: UInt(tss))!)
  else { return 0x05 }

  // Section 5.1: x2APIC and TSC-deadline mode are mandatory. Nothing is
  // programmed on a CPU that lacks one of them.
  let features = cpuid(1, 0, 2)
  guard features & (1 << 21) != 0, features & (1 << 24) != 0 else { return 0x06 }
  guard x64EnableX2APIC(), x64LocalAPICID() == UInt32(cpu),
    let timer = x64LVTimerEntry(vector: timerVector, mode: .tscDeadline, masked: false),
    // No I/O APIC interrupt is in use here, so nothing depends on whether
    // this APIC broadcasts its EOIs; not every model can suppress that.
    x64InstallSpuriousVector(spuriousVector, suppressEOIBroadcast: false)
  else { return 0x0c }
  x64WriteMSR(X64X2APICMSR.taskPriority, 0)
  x64WriteMSR(X64X2APICMSR.lvtTimer, timer)
  guard setX64TscCompare(nil) else { return 0x0d }

  // KVM keeps a record of the time it took from a CPU for a guest that
  // asks.
  guard cpuid(1, 0, 2) & (1 << 31) != 0, cpuid(0x4000_0000, 0, 0) >= kvmFeatureLeaf,
    cpuid(0x4000_0000, 0, 1) == 0x4b4d_564b, cpuid(0x4000_0000, 0, 2) == 0x564b_4d56,
    cpuid(0x4000_0000, 0, 3) == 0x4d, cpuid(kvmFeatureLeaf, 0, 0) & kvmStealTimeFeature != 0
  else { return 0x0e }
  x64WriteMSR(kvmStealTimeMSR, stealPhysicalAddress(UInt64(cpu)) | 1)
  x64ProbeKernelIdleEvidence(on: cpu)
  return 0
}

/// The boot CPU: bring it up, settle the counter's rate, then run the
/// probe, which starts the others.
@_cdecl("probe_main")
func main() -> UInt64 {
  let failure = bringUp(0)
  guard failure == 0 else { return failure }
  // The rate is the machine's own report, held to a second reference.
  guard let reported = advertisedHz() else { return 0x07 }
  enablePowerTimer()
  var reference = PowerTimerClock()
  guard let rate = corroborate(reported, &reference) else { return 0x0b }
  counterHz = rate.frequency
  return runProbe()
}

/// A CPU the boot CPU started, on its own idle stack.
@_cdecl("probe_secondary_main")
func secondaryMain(_ cpu: UInt64) -> UInt64 {
  guard cpu != 0, cpu < UInt64(cpuCount) else { return 0x13 }
  _ = unsafe arrived.pointee.wrappingAddSeqCst(1)
  let failure = bringUp(Int(cpu))
  guard failure == 0 else { return failure &+ 0x80 }
  runSecondary(Int(cpu))
}
