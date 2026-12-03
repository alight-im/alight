import KCore

/// What a delivered interrupt is.
public enum HostedInterruptSource: Equatable, Sendable {
  /// Another CPU asked this CPU to run its scheduler (section 18.3).
  case reschedule
  /// This CPU is about to stop because another CPU stopped it (section 18.3).
  case stop
  /// This CPU's deadline comparator fired.
  case timer
  /// A device line, acknowledged and masked until `completeLine` (section 18.2).
  case line(Int)
  /// The hardware recorded an uncorrected memory error (section 18.5).
  /// Always non-maskable; the records are read with `takeMemoryErrorRecord`.
  case machineCheck
  /// The hardware recorded a corrected memory error (section 18.5).
  case correctedError
  /// The system is suspending (section 26.1): once the handler returns
  /// this CPU parks in its deepest idle state until the suspending CPU
  /// resumes it.
  case park
  /// The machine's low-power wake alarm fired (section 26.2).
  case wakeAlarm
  /// A sampling performance counter passed its period (section 28.3).
  /// Always non-maskable; `takePerformanceOverflow` says which.
  case performance
}

/// One interrupt delivered to the machine's handler on the receiving CPU.
public struct HostedInterrupt: Equatable, Sendable {
  public let source: HostedInterruptSource
  /// The virtual CPU the interrupt was delivered on.
  public let cpu: Int
  /// For a line, the delivery's identity: `completeLine` takes it back so a
  /// completion from before a driver restart cannot unmask a later delivery.
  public let sequence: UInt64
  /// True when delivered while ordinary interrupts were masked.
  public let nonMaskable: Bool
}

/// How a device line signals.
public enum HostedLineTrigger: Sendable { case edge, level }

/// A line's delivery class. Non-maskable lines stay deliverable while
/// ordinary interrupts are masked, as the watchdog and profiling interrupts
/// of section 18.1 do.
public enum HostedLineClass: Sendable { case ordinary, nonMaskable }

/// Where the machine's invariant counter comes from.
public enum HostedCounterKind: Sendable {
  /// The host's monotonic clock, in nanoseconds.
  case host
  /// A counter that moves only through `HostedMachine.advanceCounter`,
  /// for tests that need exact time.
  case manual(start: UInt64)
}

struct HostedLineState {
  var enabled = false
  var target = 0
  var trigger = HostedLineTrigger.edge
  var lineClass = HostedLineClass.ordinary
  /// Acknowledged and waiting for `completeLine`.
  var inService = false
  /// Raised while disabled or in service; delivered once deliverable.
  var latched = false
  /// A level line's current input.
  var asserted = false
  var sequence: UInt64 = 0
  /// Pending on its target CPU and not yet acknowledged there. A pending
  /// bit left behind by a line that was since released is not a delivery.
  var posted = false
  /// For a message vector, the device slot it is allocated to; zero when
  /// it is free. Always zero for a wired line.
  var owner: UInt64 = 0
  /// A wake source (section 26.2): pending, it ends a CPU's suspended idle.
  var wake = false
  /// For a message vector remapped to a guest (`DirectInjection.swift`),
  /// the interrupt file its messages are posted to, and as what.
  var guestFile: HostedGuestInterruptFile?
  var guestInterrupt: UInt32 = 0
}

final class HostedRemoteCall: @unchecked Sendable {
  let body: @Sendable (Int) -> Void
  let remaining = KernelAtomicUInt64(0)
  let waiter: HostMonitor
  init(body: @escaping @Sendable (Int) -> Void, waiter: HostMonitor) {
    self.body = body
    self.waiter = waiter
  }
}

/// The machine's counter, shared with its CPUs so that a wake can be
/// stamped where it is posted.
final class HostedCounterState: Sendable {
  let manual: Bool
  let value: KernelAtomicUInt64
  init(manual: Bool, start: UInt64) {
    self.manual = manual
    value = KernelAtomicUInt64(start)
  }
  func now() -> UInt64 { manual ? value.loadAcquire() : hostMonotonicNanos() }

  // The time the machine has run as a guest (GuestPlatform.swift): the
  // counter less what a hypervisor held the whole machine paused. Written
  // under the guest state's monitor, odd `guestSequence` while changing.
  let guestSequence = KernelAtomicUInt64(0)
  let pausedTotal = KernelAtomicUInt64(0)
  /// The counter when the pause in progress began; `.max` when running.
  let pauseStart = KernelAtomicUInt64(.max)
  /// The counter at the end of the last pause.
  let resumeStamp = KernelAtomicUInt64(0)

  /// The counter less every pause; it stands still during one.
  func guestNow() -> UInt64 {
    while true {
      let sequence = guestSequence.loadSeqCst()
      guard sequence & 1 == 0 else { continue }
      let start = pauseStart.loadSeqCst()
      let total = pausedTotal.loadSeqCst()
      let raw = start == .max ? now() : start
      if guestSequence.loadSeqCst() == sequence { return raw &- total }
    }
  }
}

/// One virtual CPU. Fields under "owner" are touched only by the host thread
/// currently executing for this CPU; the rest are guarded by `monitor`.
final class HostedCPU: @unchecked Sendable {
  let index: Int
  let monitor = HostMonitor()
  /// Nonzero while anything is pending, so a poll with nothing to do is one load.
  let attention = KernelAtomicUInt32(0)
  var ordinary: HostedVectorSet
  var nonMaskable: HostedVectorSet
  var calls: [HostedRemoteCall] = []
  var online = false
  /// Mirrors `online` for readers that must not take the monitor of every
  /// CPU of a large machine; written with `monitor` held.
  let onlineFlag = KernelAtomicUInt32(0)
  var stopped = false
  var stopReleased = false
  /// Pending ordinary vectors that are wake sources (section 26.2).
  var wakePending: HostedVectorSet
  /// A wake kick not yet consumed by a suspended idle.
  var wakeKicked = false
  /// Asked to park for a system suspend, and parked for one.
  var parkWanted = false
  var parked = false
  /// Waiting for an interrupt or a wake, in an idle state or not.
  var resting = false
  /// Whether the CPU's cluster counts it as drawing power (`Thermal.swift`).
  var drawsPower = false
  /// The wake alarm's deadline when this CPU is its target.
  let wakeAlarm = KernelAtomicUInt64(.max)
  // Owner state.
  var mask: UInt64 = 0
  var inNonMaskable = false
  var perCPUBase: UInt = 0
  var deadline = UInt64.max
  var space: HostedAddressSpace?
  var tlb = HostedTLB()
  let frames = HostedCPUFrameState()
  var exceptions = HostedCPUExceptionState()
  var exceptionStack = HostedCPUExceptionStackState()
  var speculation = HostedCPUSpeculationState()
  /// The data the CPU's buffers hold (section 25.8); zero when empty. An
  /// atomic because the other hardware threads of the core can sample it.
  let bufferData = KernelAtomicUInt64(0)
  let memoryAccess = HostedMemoryAccessCounters()
  /// Whether the CPU's model leaks between the hardware threads of a core:
  /// 0 until the CPU has been online, 1 no, 2 yes.
  let siblingLeak = KernelAtomicUInt32(0)
  var performance = HostedCPUPerformanceState()
  /// What the CPU's performance monitoring unit is; under `monitor`.
  var performanceUnit = HostedPerformanceUnitDescription.standard
  /// The writable alias onto protected data this CPU has open (section 25.2.1).
  var protectedAlias: HostedOpenAlias?
  /// The CPU's protection-key register (`ProtectionKeys.swift`).
  var keys = HostedCPUKeyState()
  /// The CPU's idle states and residency counts (section 12.7), under `monitor`.
  var idle = HostedCPUIdleState()
  /// The vector units the CPU has (section 5.1); under `monitor`, and
  /// changed only while the CPU is offline.
  var processorUnits = HostedProcessorUnits.full
  var tagging = HostedCPUTagState()
  var execution = HostedCPUExecutionState()
  var debug = HostedDebugRegisters()
  /// The execution controls the CPU has enabled (section 6.7), readable
  /// from any thread.
  let executionControls = KernelAtomicUInt32(0)
  /// How far ahead of the machine's counter this CPU reads it
  /// (`TimeHardware.swift`); written while the CPU is offline.
  let counterSkew = KernelAtomicUInt64(0)
  /// What a hypervisor under the machine does with this CPU.
  var guest = HostedCPUGuestState()
  /// Time the hypervisor ran something else while this CPU had work.
  let stolen = KernelAtomicUInt64(0)
  /// The steal record's fields other CPUs read: bit 0 the record is
  /// enabled, bit 1 the CPU is preempted with work to do.
  let stealRecord = KernelAtomicUInt32(0)
  /// Set when a pause of the whole machine ended, until acknowledged.
  let pauseFlag = KernelAtomicUInt32(0)

  let clock: HostedCounterState

  init(index: Int, vectors: Int, clock: HostedCounterState) {
    self.index = index
    self.clock = clock
    ordinary = HostedVectorSet(vectors: vectors)
    nonMaskable = HostedVectorSet(vectors: vectors)
    wakePending = HostedVectorSet(vectors: vectors)
  }

  /// Marks a vector pending and wakes the CPU if it is waiting. Called
  /// with `monitor` held. Inter-processor interrupts are always wake
  /// sources: a running CPU sent them. False when it was already pending.
  @discardableResult
  func pend(_ vector: Int, nonMaskable isNonMaskable: Bool, wake: Bool = false) -> Bool {
    let inserted: Bool
    if isNonMaskable {
      inserted = nonMaskable.insert(vector)
    } else {
      inserted = ordinary.insert(vector)
      if wake || vector < HostedMachine.timerVector { wakePending.insert(vector) }
    }
    raiseAttention()
    monitor.broadcast()
    return inserted
  }

  /// Something became pending. Called with `monitor` held. For a CPU in an
  /// idle state this is the wake event, stamped here: the CPU's host thread
  /// may notice it later than it happened.
  func raiseAttention() {
    attention.storeSeqCst(1)
    if idle.current != nil, idle.wakeStamp == nil { idle.wakeStamp = clock.now() }
    // A preempted CPU that was idle has work from here: its wait is stolen.
    if guest.preempted, guest.stolenSince == nil { beginStolenTime(at: clock.guestNow()) }
  }

  /// Withdraws a pending ordinary vector. Called with `monitor` held.
  @discardableResult
  func withdraw(_ vector: Int) -> Bool {
    wakePending.remove(vector)
    return ordinary.remove(vector)
  }

  /// Marks a vector pending and wakes the CPU if it is waiting.
  func post(_ vector: Int, nonMaskable isNonMaskable: Bool, wake: Bool = false) {
    monitor.lock()
    pend(vector, nonMaskable: isNonMaskable, wake: wake)
    monitor.unlock()
  }
}

/// The machine's online CPUs as eight atomic bitmap words. A scan costs the
/// machine's fixed bound, never one cache miss per offline CPU; transitions
/// are compare-and-exchange in the same total order as the online and
/// suspend flags whose publication protocol they belong to.
final class HostedOnlineCPUSet: @unchecked Sendable {
  private let word0 = KernelAtomicUInt64(0)
  private let word1 = KernelAtomicUInt64(0)
  private let word2 = KernelAtomicUInt64(0)
  private let word3 = KernelAtomicUInt64(0)
  private let word4 = KernelAtomicUInt64(0)
  private let word5 = KernelAtomicUInt64(0)
  private let word6 = KernelAtomicUInt64(0)
  private let word7 = KernelAtomicUInt64(0)

  private func load(_ word: Int) -> UInt64 {
    switch word {
    case 0: return word0.loadSeqCst()
    case 1: return word1.loadSeqCst()
    case 2: return word2.loadSeqCst()
    case 3: return word3.loadSeqCst()
    case 4: return word4.loadSeqCst()
    case 5: return word5.loadSeqCst()
    case 6: return word6.loadSeqCst()
    default: return word7.loadSeqCst()
    }
  }

  private func compareExchange(
    _ word: Int, expected: UInt64, desired: UInt64
  ) -> (exchanged: Bool, original: UInt64) {
    switch word {
    case 0: return word0.compareExchangeSeqCst(expected: expected, desired: desired)
    case 1: return word1.compareExchangeSeqCst(expected: expected, desired: desired)
    case 2: return word2.compareExchangeSeqCst(expected: expected, desired: desired)
    case 3: return word3.compareExchangeSeqCst(expected: expected, desired: desired)
    case 4: return word4.compareExchangeSeqCst(expected: expected, desired: desired)
    case 5: return word5.compareExchangeSeqCst(expected: expected, desired: desired)
    case 6: return word6.compareExchangeSeqCst(expected: expected, desired: desired)
    default: return word7.compareExchangeSeqCst(expected: expected, desired: desired)
    }
  }

  private func update(_ index: Int, inserting: Bool) {
    let word = index / 64
    let bit = UInt64(1) << UInt64(index % 64)
    while true {
      let old = load(word)
      let new = inserting ? old | bit : old & ~bit
      if new == old || compareExchange(word, expected: old, desired: new).exchanged { return }
    }
  }

  func insert(_ index: Int) { update(index, inserting: true) }
  func remove(_ index: Int) { update(index, inserting: false) }

  /// Calls `body` with every index set in one snapshot of each word. CPUs
  /// entering or leaving concurrently are handled by the publication
  /// protocol of the caller; the snapshot itself makes no claim about them.
  func forEach(_ body: (Int) -> Void) {
    for word in 0..<8 {
      var bits = load(word)
      while bits != 0 {
        let bit = bits.trailingZeroBitCount
        body(word * 64 + bit)
        bits &= bits &- 1
      }
    }
  }
}

/// A hosted machine: a fixed set of virtual CPUs, each executed by one host
/// thread at a time, with an interrupt controller, inter-processor
/// interrupts, per-CPU deadline comparators and one invariant counter.
///
/// Interrupts are delivered on the receiving CPU's own host thread at its
/// delivery points: when it unmasks interrupts, when it polls, and when it
/// waits for an interrupt. Nothing is delivered asynchronously inside
/// arbitrary host code, so kernel code under test sees exactly the
/// preemption points it would see between instructions on hardware, at the
/// places it allows them.
public final class HostedMachine: @unchecked Sendable {
  public static let maximumCPUCount = 512
  /// Vectors below the private range are inter-processor interrupts.
  static let rescheduleVector = 0
  static let remoteCallVector = 1
  static let stopVector = 2
  /// Uncorrected memory errors, posted non-maskably.
  static let machineCheckVector = 3
  /// The request to park for a system suspend.
  static let parkVector = 4
  /// Per-CPU private vectors start here; the deadline comparator is the first.
  static let timerVector = 16
  static let correctedErrorVector = 17
  /// The low-power wake alarm.
  static let wakeAlarmVector = 18
  /// The profiling interrupt, posted non-maskably.
  static let performanceVector = 19
  /// Device lines follow the private vectors.
  static let firstLineVector = 32
  public static let maximumLineCount = HostedVectorSet.capacity - firstLineVector

  public let cpuCount: Int
  public let lineCount: Int
  /// Message-signalled vectors (section 18.2 item 3), numbered as lines
  /// from `lineCount` up.
  public let messageVectorCount: Int
  var totalLineCount: Int { lineCount + messageVectorCount }
  let messages: HostedMessageVectorState
  let cpus: [HostedCPU]
  let onlineCPUSet = HostedOnlineCPUSet()
  /// CPUs currently blocked in `waitForInterrupt`, in the same fixed
  /// bitmap form. Device deadline reprogramming wakes only these; a
  /// running CPU already has its delivery points and lower-power waits
  /// are not ended early merely because a device timer was armed.
  let interruptWaitCPUSet = HostedOnlineCPUSet()
  let manual: Bool
  let clock: HostedCounterState
  private static let stripeCount = 64
  let stripes: [HostMonitor]
  let lines: UnsafeMutablePointer<HostedLineState>
  private let handlerLock = HostMonitor()
  private var handler: (@Sendable (HostedInterrupt) -> Void)?
  private let stopOwner = KernelAtomicUInt64(0)
  let spurious = KernelAtomicUInt64(0)
  private let spaceIdentities = KernelAtomicUInt64(0)
  let watchdog = HostedWatchdogState()
  let frameTable = HostedFrameTable()
  let memoryErrors = HostedMemoryErrorState()
  let exceptionTable = HostedExceptionTable()
  let speculationConfig = HostedSpeculationConfig()
  let coreTopology = HostedCoreTopologyState()
  let memoryNodes = HostedMemoryNodeState()
  let suspend = HostedSuspendState()
  let protected = HostedProtectedState()
  let protectionKeys = HostedKeyState()
  let deviceMemory = HostedDeviceMemoryState()
  let clockedDevices = HostedClockedDeviceSet()
  let userDevices = HostedUserDeviceState()
  let frequency = HostedFrequencyState()
  let thermal = HostedThermalState()
  let tagging = HostedTagState()
  let execution = HostedExecutionState()
  let debugger = HostedDebugState()
  let time = HostedTimeState()
  let entropy = HostedEntropyState()
  let guest = HostedGuestState()
  let cpuStart = HostedCPUStartState()
  let idleFirmware = HostedIdleFirmwareState()
  /// Which boot of `resetDomain` this machine is.
  let bootSequence: UInt64
  /// What outlives this machine's reset: the reserved memory and the reset
  /// indication the next boot reads.
  public let resetDomain: HostedResetDomain
  /// Nonzero once the machine has reset.
  /// 0 while the machine runs, 1 once it is over, `poweredOff` once its
  /// host threads were given back; with `enteredNextKernel` set when it
  /// ended by jumping into its next kernel rather than by a reset.
  let resetState = KernelAtomicUInt32(0)
  static let poweredOff: UInt32 = 2
  static let enteredNextKernel: UInt32 = 4
  /// Nonzero from the moment a jump into the next kernel (section 29.3)
  /// is being checked; cleared again only when it is refused.
  let kernelHandoff = KernelAtomicUInt32(0)
  func nextSpaceIdentity() -> UInt64 { spaceIdentities.wrappingAddAcquire(1).newValue }

  /// Nil when the geometry is outside what the machine can represent, or
  /// when `resetDomain` still belongs to a machine that has not reset. A
  /// machine given no domain has one of its own with no reserved memory.
  public init?(
    cpuCount: Int, lineCount: Int = 0, messageVectorCount: Int = 0,
    counter: HostedCounterKind = .host, resetDomain: HostedResetDomain? = nil
  ) {
    guard cpuCount > 0, cpuCount <= Self.maximumCPUCount,
      lineCount >= 0, lineCount <= Self.maximumLineCount,
      messageVectorCount >= 0, messageVectorCount <= Self.maximumLineCount - lineCount
    else { return nil }
    guard let domain = resetDomain ?? HostedResetDomain(reservedBytes: 0),
      let boot = domain.attach()
    else { return nil }
    self.resetDomain = domain
    bootSequence = boot
    self.cpuCount = cpuCount
    self.lineCount = lineCount
    self.messageVectorCount = messageVectorCount
    messages = HostedMessageVectorState(first: lineCount, count: messageVectorCount)
    switch counter {
    case .host:
      manual = false
      clock = HostedCounterState(manual: false, start: 0)
    case .manual(let start):
      manual = true
      clock = HostedCounterState(manual: true, start: start)
    }
    stripes = (0..<Self.stripeCount).map { _ in HostMonitor() }
    let total = lineCount + messageVectorCount
    lines = .allocate(capacity: max(total, 1))
    lines.initialize(repeating: HostedLineState(), count: max(total, 1))
    let vectors = Self.firstLineVector + total
    let shared = clock
    cpus = (0..<cpuCount).map { HostedCPU(index: $0, vectors: vectors, clock: shared) }
    // The real-time clock counts against this machine's counter from here.
    let hostCounter = !manual
    domain.withState {
      $0.anchorRealTime(at: shared.now(), hostCounter: hostCounter)
      // The firmware error store's operations take this machine's time.
      $0.machineClock = shared
      $0.errorStoreSlot?.attach(clock: shared)
      $0.secureElementSlot?.attach(clock: shared)
    }
    // A watchdog that counted through a soft reboot still counts.
    if let carried = domain.takeCarriedWatchdog() {
      watchdog.hardware = carried.hardware
      watchdog.armed = true
      watchdog.timeout = carried.timeout
      watchdog.deadline = carried.deadline
    }
  }

  deinit {
    if resetState.loadSeqCst() == 0 { resetDomain.detach(at: clock.now()) }
    lines.deinitialize(count: max(totalLineCount, 1))
    lines.deallocate()
  }

  // MARK: Counter and deadline comparator

  /// Counter ticks per second. The hosted counter counts nanoseconds.
  public var counterFrequency: UInt64 { 1_000_000_000 }

  /// The machine's invariant counter. It never goes backwards.
  public func counter() -> UInt64 {
    clock.now()
  }

  /// Moves a manual counter forward and wakes every CPU whose deadline it
  /// may have passed. False on a host-counter machine or on overflow.
  @discardableResult
  public func advanceCounter(by ticks: UInt64) -> Bool {
    guard manual else { return false }
    while true {
      let old = clock.value.loadAcquire()
      let (new, overflow) = old.addingReportingOverflow(ticks)
      guard !overflow else { return false }
      if clock.value.compareExchangeSeqCst(expected: old, desired: new).exchanged { break }
    }
    // Device time is machine time: commands, links and power controllers
    // whose deadlines the advance passed complete before any CPU wakes.
    advanceClockedDevices()
    for cpu in cpus {
      cpu.monitor.lock()
      cpu.monitor.broadcast()
      cpu.monitor.unlock()
    }
    return true
  }

  /// Arms the calling CPU's comparator: a timer interrupt is delivered on
  /// this CPU once the counter reaches `deadline`. Arming replaces the
  /// previous deadline. False when the caller executes for no CPU.
  @discardableResult
  public func armDeadline(_ deadline: UInt64) -> Bool {
    guard let cpu = current() else { return false }
    cpu.deadline = deadline
    return true
  }

  /// Disarms the calling CPU's comparator. A timer interrupt that already
  /// became pending is withdrawn too, so none arrives after this returns.
  @discardableResult
  public func disarmDeadline() -> Bool {
    guard let cpu = current() else { return false }
    cpu.deadline = .max
    cpu.monitor.lock()
    cpu.withdraw(Self.timerVector)
    cpu.monitor.unlock()
    return true
  }

  // MARK: CPUs

  /// The CPU the calling host thread executes for on this machine.
  func current() -> HostedCPU? {
    let record = hostedThreadRecord()
    guard record.machine === self else { return nil }
    return record.cpu
  }

  /// The index of the virtual CPU the calling host thread executes for.
  public var currentCPU: Int? { current()?.index }

  /// True while a host thread executes for the CPU and it is not stopped.
  public func isOnline(_ cpu: Int) -> Bool {
    guard cpu >= 0, cpu < cpuCount else { return false }
    let target = cpus[cpu]
    return target.monitor.withLock { target.online && !target.stopped }
  }

  /// True while the CPU is parked by a stop request.
  public func isStopped(_ cpu: Int) -> Bool {
    guard cpu >= 0, cpu < cpuCount else { return false }
    let target = cpus[cpu]
    return target.monitor.withLock { target.stopped }
  }

  /// Brings a CPU online on the calling host thread. The CPU starts with
  /// ordinary interrupts masked, as section 6.6 enters the kernel. False
  /// when the index is invalid, the CPU is already online, the thread
  /// already executes for a CPU, the machine has reset, is entering or has
  /// entered its next kernel, or memory is in self-refresh for a suspend.
  public func enter(cpu index: Int) -> Bool {
    guard index >= 0, index < cpuCount else { return false }
    let record = hostedThreadRecord()
    guard record.cpu == nil else { return false }
    let cpu = cpus[index]
    cpu.monitor.lock()
    // Checked under the CPU's monitor: a reset that begins after this sees
    // the CPU online and halts it.
    guard !cpu.online, resetState.loadSeqCst() == 0 else {
      cpu.monitor.unlock()
      return false
    }
    // The bitmap first, then the checks: entering self-refresh or the next
    // kernel sets its flag first and then scans the bitmap, so one of the
    // two sees the other. The per-CPU flag remains what those scans test
    // after a bitmap bit has selected this CPU.
    onlineCPUSet.insert(index)
    cpu.onlineFlag.storeSeqCst(1)
    guard suspend.selfRefresh.loadSeqCst() == 0, kernelHandoff.loadSeqCst() == 0 else {
      cpu.onlineFlag.storeSeqCst(0)
      onlineCPUSet.remove(index)
      cpu.monitor.unlock()
      return false
    }
    cpu.online = true
    cpu.parkWanted = false
    powerStateChanged(of: cpu)
    let units = cpu.processorUnits
    cpu.monitor.unlock()
    cpu.mask = 1
    cpu.inNonMaskable = false
    cpu.deadline = .max
    cpu.perCPUBase = 0
    cpu.space = nil
    cpu.tlb.flushAll()
    cpu.frames.reset(units: units)
    cpu.exceptions = HostedCPUExceptionState()
    cpu.exceptionStack.depth = 0
    cpu.exceptionStack.threadWork = false
    cpu.tagging = HostedCPUTagState()
    cpu.execution = HostedCPUExecutionState()
    cpu.debug = HostedDebugRegisters()
    // The key register comes up with every key open.
    cpu.keys = HostedCPUKeyState()
    // Its performance request is the one firmware left.
    resetPerformanceRequest(of: cpu)
    cpu.executionControls.storeSeqCst(0)
    cpu.speculation.model = speculationConfig.monitor.withLock { speculationConfig.model }
    cpu.siblingLeak.storeSeqCst(cpu.speculation.model.leaksAcrossThreads ? 2 : 1)
    record.cpu = cpu
    record.machine = self
    return true
  }

  /// Takes the calling thread's CPU offline. Remote calls already queued on
  /// it run first, so no waiting CPU is left behind; pending interrupts
  /// stay latched for the next thread that brings the CPU online.
  public func leave() {
    let record = hostedThreadRecord()
    guard record.machine === self, let cpu = record.cpu else { return }
    abandonSuspend(by: cpu)
    unloadFrames(of: cpu)
    // An offline CPU keeps no writable alias onto protected data.
    closeProtectedAlias(on: cpu)
    clearPerformanceCounters(of: cpu)
    // An offline hardware thread runs nothing a sibling could sample.
    vacateCoreThread(of: cpu)
    // The thread stops being a kernel context: its shadow stack is free.
    record.shadow?.release()
    record.shadow = nil
    cpu.monitor.lock()
    cpu.online = false
    cpu.onlineFlag.storeSeqCst(0)
    onlineCPUSet.remove(cpu.index)
    powerStateChanged(of: cpu)
    // An offline CPU is not one the hypervisor schedules.
    endPreemption(of: cpu)
    cpu.guest.kicked = false
    cpu.stealRecord.storeSeqCst(0)
    let calls = cpu.calls
    cpu.calls.removeAll(keepingCapacity: true)
    cpu.withdraw(Self.remoteCallVector)
    // An offline CPU is not part of a suspend.
    cpu.parkWanted = false
    cpu.withdraw(Self.parkVector)
    cpu.monitor.broadcast()
    cpu.monitor.unlock()
    run(calls, on: cpu)
    cpu.space = nil
    record.cpu = nil
    record.machine = nil
    record.context = nil
  }

  /// Runs `body` as the CPU on the calling thread, then takes it offline.
  /// Nil when the CPU could not be entered.
  public func run<R>(cpu index: Int, _ body: () throws -> R) rethrows -> R? {
    guard enter(cpu: index) else { return nil }
    defer { leave() }
    return try body()
  }

  /// Starts a host thread that executes `body` as the CPU. The CPU is
  /// online before this returns. Nil when it could not be started.
  public func start(cpu index: Int, _ body: @escaping @Sendable () -> Void) -> HostedCPUThread? {
    guard index >= 0, index < cpuCount else { return nil }
    let gate = HostMonitor()
    let state = StartState()
    let thread = HostThreadHandle(stack: nil) { [self] in
      let entered = enter(cpu: index)
      gate.lock()
      state.entered = entered
      state.reported = true
      gate.broadcast()
      gate.unlock()
      guard entered else { return }
      body()
      leave()
    }
    guard let thread else { return nil }
    gate.lock()
    while !state.reported { gate.wait() }
    let entered = state.entered
    gate.unlock()
    guard entered else {
      thread.join()
      return nil
    }
    return HostedCPUThread(thread: thread)
  }

  private final class StartState: @unchecked Sendable {
    var entered = false
    var reported = false
  }

  // MARK: Per-CPU base (section 8.4)

  /// The calling CPU's per-CPU base, or zero before one is installed.
  public func perCPUBase() -> UInt { current()?.perCPUBase ?? 0 }

  /// Installs the per-CPU block of the calling CPU. The caller owns the
  /// block and keeps it pinned while the CPU is online. False for a null or
  /// misaligned base, or when the caller executes for no CPU.
  public func installPerCPUBase(_ base: UInt) -> Bool {
    guard base != 0, base & 15 == 0, let cpu = current() else { return false }
    cpu.perCPUBase = base
    return true
  }

  // MARK: Interrupt mask

  /// Masks ordinary interrupts on the calling CPU and returns the prior
  /// state. A thread that executes for no CPU keeps its own mask word, so
  /// lock code behaves the same there; it simply has no interrupts.
  public func maskInterrupts() -> UInt64 {
    let record = hostedThreadRecord()
    if record.machine === self, let cpu = record.cpu {
      let prior = cpu.mask
      cpu.mask = 1
      return prior
    }
    let prior = record.unboundMask
    record.unboundMask = 1
    return prior
  }

  /// Restores a state returned by `maskInterrupts`. Unmasking is a delivery
  /// point: everything pending is delivered before this returns.
  public func restoreInterrupts(_ token: UInt64) {
    let record = hostedThreadRecord()
    if record.machine === self, let cpu = record.cpu {
      cpu.mask = token
      if token == 0 { deliver(on: cpu) }
      return
    }
    record.unboundMask = token
  }

  /// True when ordinary interrupts are masked on the calling CPU or thread.
  public var interruptsMasked: Bool {
    let record = hostedThreadRecord()
    if record.machine === self, let cpu = record.cpu { return cpu.mask != 0 }
    return record.unboundMask != 0
  }

  // MARK: Delivery

  /// Installs the kernel's interrupt dispatch. It runs on the receiving
  /// CPU's host thread with ordinary interrupts masked.
  public func setInterruptHandler(_ handler: (@Sendable (HostedInterrupt) -> Void)?) {
    handlerLock.lock()
    self.handler = handler
    handlerLock.unlock()
  }

  /// Interrupts acknowledged for a line that could no longer take them
  /// (disabled or rerouted in between), the hosted spurious count.
  public var spuriousInterruptCount: UInt64 { spurious.loadAcquire() }

  /// A delivery point: delivers everything deliverable on the calling CPU.
  /// With nothing pending this is one atomic load and, when a deadline is
  /// armed, one counter read.
  public func pollInterrupts() {
    guard let cpu = current() else { return }
    deliver(on: cpu)
  }

  /// Waits until an interrupt is pending for the calling CPU or its
  /// deadline is reached, then delivers what the mask allows. Like the
  /// hardware wait, a masked pending interrupt ends the wait undelivered.
  public func waitForInterrupt() {
    guard let cpu = current() else { return }
    cpu.monitor.lock()
    holdForHypervisor(cpu)
    while cpu.attention.loadSeqCst() == 0 {
      // A device deadline ends the wait too: delivery advances the device
      // before deciding whether it produced an interrupt for this CPU.
      let deadline = min(cpu.deadline, cpu.wakeAlarm.loadAcquire(), clockedDevices.earliestDeadline)
      if deadline != .max, counter() >= deadline { break }
      rest(cpu)
      interruptWaitCPUSet.insert(cpu.index)
      if deadline != .max {
        if manual { cpu.monitor.wait() } else { cpu.monitor.wait(untilHostNanos: deadline) }
      } else {
        cpu.monitor.wait()
      }
      interruptWaitCPUSet.remove(cpu.index)
    }
    endRest(cpu)
    cpu.monitor.unlock()
    deliver(on: cpu)
  }

  func deliver(on first: HostedCPU) {
    // Hardware clocks do not wait for a driver register access. Work that
    // became due on the machine counter is done before interrupt delivery
    // is evaluated, so its lines and messages are part of this point.
    advanceClockedDevices()
    var cpu = first
    while true {
      if cpu.deadline != .max, counter() >= cpu.deadline {
        cpu.deadline = .max
        cpu.post(Self.timerVector, nonMaskable: false)
      }
      let alarm = cpu.wakeAlarm.loadAcquire()
      if alarm != .max, counter() >= alarm,
        cpu.wakeAlarm.compareExchangeSeqCst(expected: alarm, desired: .max).exchanged
      {
        // One-shot: a rearm that raced keeps its own deadline.
        cpu.post(Self.wakeAlarmVector, nonMaskable: false, wake: true)
      }
      guard cpu.attention.loadSeqCst() != 0 else { return }
      cpu.monitor.lock()
      // A CPU the hypervisor has taken runs nothing, interrupts included.
      holdForHypervisor(cpu)
      var vector: Int?
      var isNonMaskable = false
      if !cpu.inNonMaskable {
        if let found = cpu.nonMaskable.popLowest() {
          vector = found
          isNonMaskable = true
        } else if cpu.mask == 0 {
          vector = cpu.ordinary.popLowest()
          if let vector { cpu.wakePending.remove(vector) }
        }
      }
      var calls: [HostedRemoteCall] = []
      if vector == Self.remoteCallVector {
        calls = cpu.calls
        cpu.calls.removeAll(keepingCapacity: true)
      }
      if cpu.ordinary.isEmpty, cpu.nonMaskable.isEmpty { cpu.attention.storeSeqCst(0) }
      cpu.monitor.unlock()
      guard let vector else { return }

      let priorMask = cpu.mask
      cpu.mask = 1
      if isNonMaskable { cpu.inNonMaskable = true }
      // Section 8.3: on the CPU's exception stack, where the machine has them.
      let entered = cpu
      let outermost = onExceptionStack(of: entered) {
        dispatch(vector, calls: calls, nonMaskable: isNonMaskable, on: entered)
      }
      if isNonMaskable { cpu.inNonMaskable = false }
      if outermost, priorMask == 0 {
        // What was interrupted can be preempted: the thread work a handler
        // asked for runs here, off the exception stack, and the thread may
        // come back from it on another CPU.
        runThreadWork(on: cpu, frame: nil)
        guard let resumed = hostedThreadRecord().cpu else { return }
        cpu = resumed
      }
      cpu.mask = priorMask
    }
  }

  private func dispatch(
    _ vector: Int, calls: [HostedRemoteCall], nonMaskable: Bool, on cpu: HostedCPU
  ) {
    switch vector {
    case Self.remoteCallVector:
      run(calls, on: cpu)
    case Self.rescheduleVector:
      handle(HostedInterrupt(source: .reschedule, cpu: cpu.index, sequence: 0, nonMaskable: nonMaskable))
    case Self.timerVector:
      handle(HostedInterrupt(source: .timer, cpu: cpu.index, sequence: 0, nonMaskable: nonMaskable))
    case Self.stopVector:
      handle(HostedInterrupt(source: .stop, cpu: cpu.index, sequence: 0, nonMaskable: nonMaskable))
      park(cpu)
    case Self.machineCheckVector:
      handle(HostedInterrupt(source: .machineCheck, cpu: cpu.index, sequence: 0, nonMaskable: nonMaskable))
    case Self.correctedErrorVector:
      handle(HostedInterrupt(source: .correctedError, cpu: cpu.index, sequence: 0, nonMaskable: nonMaskable))
    case Self.wakeAlarmVector:
      handle(HostedInterrupt(source: .wakeAlarm, cpu: cpu.index, sequence: 0, nonMaskable: nonMaskable))
    case Self.performanceVector:
      // Withdrawn overflows leave nothing to report.
      guard performanceInterruptAsserted(on: cpu) else { return }
      handle(HostedInterrupt(source: .performance, cpu: cpu.index, sequence: 0, nonMaskable: nonMaskable))
    case Self.parkVector:
      handle(HostedInterrupt(source: .park, cpu: cpu.index, sequence: 0, nonMaskable: nonMaskable))
      suspendPark(cpu)
    default:
      let line = vector - Self.firstLineVector
      let stripe = stripes[line % Self.stripeCount]
      stripe.lock()
      let wasPosted = lines[line].posted
      lines[line].posted = false
      guard wasPosted, lines[line].enabled, !lines[line].inService else {
        // A delivery that moved to a guest left its pending bit here.
        let moved = !wasPosted && lines[line].guestFile != nil
        stripe.unlock()
        if !moved { _ = spurious.wrappingAddRelease(1) }
        return
      }
      guard lines[line].target == cpu.index else {
        // Rerouted while pending here: the delivery follows the line.
        lines[line].posted = true
        cpus[lines[line].target].post(
          vector, nonMaskable: lines[line].lineClass == .nonMaskable, wake: lines[line].wake)
        stripe.unlock()
        return
      }
      // Section 18.2: acknowledged and masked until the driver completes it.
      lines[line].inService = true
      lines[line].sequence &+= 1
      let sequence = lines[line].sequence
      stripe.unlock()
      handle(HostedInterrupt(source: .line(line), cpu: cpu.index, sequence: sequence, nonMaskable: nonMaskable))
    }
  }

  private func handle(_ interrupt: HostedInterrupt) {
    handlerLock.lock()
    let handler = self.handler
    handlerLock.unlock()
    handler?(interrupt)
  }

  func run(_ calls: [HostedRemoteCall], on cpu: HostedCPU) {
    for call in calls {
      call.body(cpu.index)
      if call.remaining.wrappingSubAcqRel(1).newValue == 0 {
        call.waiter.lock()
        call.waiter.broadcast()
        call.waiter.unlock()
      }
    }
  }

  /// Parks a stopped CPU until it is released. Remote calls queued before
  /// the stop run first; later ones skip a stopped CPU.
  private func park(_ cpu: HostedCPU) {
    cpu.monitor.lock()
    cpu.stopped = true
    powerStateChanged(of: cpu)
    // A maskable request and a forced stop for the same halt are one stop.
    cpu.withdraw(Self.stopVector)
    cpu.nonMaskable.remove(Self.stopVector)
    let calls = cpu.calls
    cpu.calls.removeAll(keepingCapacity: true)
    cpu.withdraw(Self.remoteCallVector)
    cpu.monitor.broadcast()
    cpu.monitor.unlock()
    run(calls, on: cpu)
    cpu.monitor.lock()
    // A CPU that took its stop just as a reset machine was powered off was
    // not yet stopped when the power-off looked: it must not wait for a
    // release that already happened.
    while !cpu.stopReleased, resetState.loadSeqCst() & Self.poweredOff == 0 { cpu.monitor.wait() }
    cpu.stopReleased = false
    cpu.stopped = false
    powerStateChanged(of: cpu)
    // Invalidations sent while stopped skipped this CPU.
    cpu.tlb.flushAll()
    cpu.monitor.broadcast()
    cpu.monitor.unlock()
  }

  // MARK: Inter-processor interrupts (section 18.3)

  /// Asks a CPU to run its scheduler. The request stays pending while the
  /// CPU is offline or masked. False for an invalid index.
  @discardableResult
  public func sendReschedule(to cpu: Int) -> Bool {
    guard cpu >= 0, cpu < cpuCount else { return false }
    cpus[cpu].post(Self.rescheduleVector, nonMaskable: false)
    return true
  }

  /// Runs `body` on each listed online CPU, with ordinary interrupts
  /// masked there, and returns how many CPUs ran or will run it. Offline,
  /// stopped and suspend-parked CPUs are skipped: they execute nothing the
  /// call could affect. With `wait`, returns after every one of them has finished;
  /// while waiting, the calling CPU keeps running remote calls sent to it,
  /// so two CPUs calling each other cannot deadlock.
  @discardableResult
  public func remoteCall(
    on targets: some Sequence<Int>, wait: Bool, _ body: @escaping @Sendable (Int) -> Void
  ) -> Int {
    let caller = current()
    let call = HostedRemoteCall(body: body, waiter: caller?.monitor ?? HostMonitor())
    // Hold one reference for the sender so no target can finish the call early.
    call.remaining.storeSeqCst(1)
    var accepted = 0
    var runsHere = false
    var seen = HostedVectorSet(vectors: Self.maximumCPUCount)
    for index in targets where index >= 0 && index < cpuCount && seen.insert(index) {
      if let caller, caller.index == index {
        runsHere = true
        accepted += 1
        continue
      }
      let target = cpus[index]
      target.monitor.lock()
      if target.online, !target.stopped, !target.parked {
        _ = call.remaining.wrappingAddAcquire(1)
        target.calls.append(call)
        target.pend(Self.remoteCallVector, nonMaskable: false)
        accepted += 1
      }
      target.monitor.unlock()
    }
    if runsHere, let caller {
      let prior = caller.mask
      caller.mask = 1
      body(caller.index)
      caller.mask = prior
    }
    let outstanding = call.remaining.wrappingSubAcqRel(1).newValue
    guard wait, outstanding != 0 else { return accepted }
    let waiter = call.waiter
    while true {
      waiter.lock()
      while call.remaining.loadSeqCst() != 0, caller?.calls.isEmpty ?? true,
        caller.map({ $0.nonMaskable.isEmpty || $0.inNonMaskable }) ?? true
      { waiter.wait() }
      let finished = call.remaining.loadSeqCst() == 0
      var mine: [HostedRemoteCall] = []
      if !finished, let caller {
        mine = caller.calls
        caller.calls.removeAll(keepingCapacity: true)
      }
      waiter.unlock()
      if finished { return accepted }
      if let caller {
        let prior = caller.mask
        caller.mask = 1
        run(mine, on: caller)
        // A stop or another non-maskable interrupt is taken here too, so a
        // CPU waiting on a remote call can still be stopped.
        if !caller.inNonMaskable { deliver(on: caller) }
        caller.mask = prior
      }
    }
  }

  /// Runs `body` on every online CPU, the caller's included.
  @discardableResult
  public func remoteCallAll(wait: Bool, _ body: @escaping @Sendable (Int) -> Void) -> Int {
    remoteCall(on: 0..<cpuCount, wait: wait, body)
  }

  /// Stops every other online CPU and waits until each is parked. The stop
  /// is non-maskable: a CPU inside a masked section stops at its next
  /// delivery point. When two CPUs stop the machine at once, one wins and
  /// the other gets false and is stopped at its next delivery point. A CPU
  /// brought online after this returns is not part of the stop.
  public func stopOthers() -> Bool {
    let me = current()
    let identity = UInt64((me?.index ?? cpuCount) + 1)
    guard stopOwner.compareExchangeSeqCst(expected: 0, desired: identity).exchanged else { return false }
    for cpu in cpus where cpu !== me {
      cpu.monitor.lock()
      while cpu.online, !cpu.stopped {
        // Posted here, under the CPU's monitor, so a CPU that came online
        // while the stop was being sent is stopped as well.
        if cpu.nonMaskable.insert(Self.stopVector) { cpu.raiseAttention() }
        cpu.monitor.broadcast()
        cpu.monitor.wait()
      }
      cpu.monitor.unlock()
    }
    return true
  }

  /// The first step of a panic's halt (section 30.1): sends the maskable
  /// stop interrupt to every online CPU but `cpu` and returns without
  /// waiting. A CPU with interrupts masked takes it only once it unmasks;
  /// `forceStop` is for the ones that never do. The caller becomes the
  /// machine's stopper, as with `stopOthers`; false when another already is.
  @discardableResult
  public func requestStop(excluding cpu: Int) -> Bool {
    let identity = UInt64((current()?.index ?? cpuCount) + 1)
    guard stopOwner.compareExchangeSeqCst(expected: 0, desired: identity).exchanged
      || stopOwner.loadSeqCst() == identity
    else { return false }
    for target in cpus where target.index != cpu {
      target.monitor.lock()
      if target.online, !target.stopped {
        target.pend(Self.stopVector, nonMaskable: false)
      }
      target.monitor.unlock()
    }
    return true
  }

  /// Sends the non-maskable stop to one CPU and returns without waiting:
  /// the CPU stops at its next delivery point whatever its mask. Only the
  /// machine's stopper may force a stop. True when the CPU is stopped or
  /// will be; false for the caller's own CPU, an offline CPU, an invalid
  /// index, or a caller that is not the stopper.
  @discardableResult
  public func forceStop(_ cpu: Int) -> Bool {
    let me = current()
    let identity = UInt64((me?.index ?? cpuCount) + 1)
    guard stopOwner.loadSeqCst() == identity, cpu >= 0, cpu < cpuCount, cpu != me?.index else {
      return false
    }
    let target = cpus[cpu]
    target.monitor.lock()
    defer { target.monitor.unlock() }
    if target.stopped { return true }
    guard target.online else { return false }
    target.nonMaskable.insert(Self.stopVector)
    target.raiseAttention()
    target.monitor.broadcast()
    return true
  }

  /// Lets every stopped CPU continue and ends the stop. Only the CPU (or
  /// thread) that stopped the machine may release it, and not once the
  /// machine has reset: those CPUs are let go by `powerOff`.
  @discardableResult
  public func releaseStopped() -> Bool {
    let identity = UInt64((current()?.index ?? cpuCount) + 1)
    guard stopOwner.loadSeqCst() == identity, resetState.loadSeqCst() == 0 else { return false }
    releaseEveryStoppedCPU()
    return true
  }

  /// True when the CPU has a host thread, stopped or not.
  func hasThread(_ cpu: Int) -> Bool {
    guard cpu >= 0, cpu < cpuCount else { return false }
    let target = cpus[cpu]
    return target.monitor.withLock { target.online }
  }

  /// Posts the non-maskable stop to every online CPU but `excluded` and
  /// returns without waiting. The reset's halt: it has no stopper.
  func haltForReset(excluding excluded: HostedCPU?) {
    for cpu in cpus where cpu !== excluded {
      cpu.monitor.lock()
      if cpu.online, !cpu.stopped {
        cpu.nonMaskable.insert(Self.stopVector)
        cpu.raiseAttention()
        cpu.monitor.broadcast()
      }
      cpu.monitor.unlock()
    }
  }

  /// Lets every parked CPU continue, withdraws stops not yet taken and
  /// leaves the machine without a stopper.
  func releaseEveryStoppedCPU() {
    for cpu in cpus {
      cpu.monitor.lock()
      if cpu.stopped {
        cpu.stopReleased = true
        cpu.monitor.broadcast()
      } else {
        // A stop that was posted but not yet taken is withdrawn.
        cpu.withdraw(Self.stopVector)
        cpu.nonMaskable.remove(Self.stopVector)
      }
      cpu.monitor.unlock()
    }
    for cpu in cpus {
      cpu.monitor.lock()
      while cpu.stopped { cpu.monitor.wait() }
      cpu.monitor.unlock()
    }
    stopOwner.storeSeqCst(0)
  }

  // MARK: Device lines (sections 18.1 and 18.2)

  func withLine<R>(_ line: Int, _ body: (inout HostedLineState) -> R) -> R? {
    guard line >= 0, line < totalLineCount else { return nil }
    let stripe = stripes[line % Self.stripeCount]
    stripe.lock()
    defer { stripe.unlock() }
    return body(&lines[line])
  }

  /// Pends a line on its target when it is enabled and not in service.
  /// Called with the line's stripe held.
  func pendIfDeliverable(_ line: Int, _ state: inout HostedLineState) {
    guard state.enabled, !state.inService else { return }
    guard state.latched || (state.trigger == .level && state.asserted) else { return }
    state.latched = false
    state.posted = true
    cpus[state.target].post(
      Self.firstLineVector + line, nonMaskable: state.lineClass == .nonMaskable, wake: state.wake)
  }

  /// Routes a line to a CPU with a trigger and class, and enables it. A
  /// raise that arrived while it was disabled is delivered now.
  @discardableResult
  public func enableLine(
    _ line: Int, target: Int, trigger: HostedLineTrigger = .edge,
    lineClass: HostedLineClass = .ordinary
  ) -> Bool {
    guard target >= 0, target < cpuCount, line < lineCount else { return false }
    return withLine(line) { state -> Bool in
      state.enabled = true
      state.target = target
      state.trigger = trigger
      state.lineClass = lineClass
      pendIfDeliverable(line, &state)
      return true
    } ?? false
  }

  /// Disables a line. A delivery already pending on a CPU is dropped there
  /// as spurious; an in-service delivery still needs its completion.
  @discardableResult
  public func disableLine(_ line: Int) -> Bool {
    guard line < lineCount else { return false }
    return withLine(line) { state -> Bool in
      state.enabled = false
      return true
    } ?? false
  }

  /// An edge on the line's input. While the line is disabled or in service
  /// the edge is latched (once) and delivered when it can be.
  @discardableResult
  public func raiseLine(_ line: Int) -> Bool {
    guard line < lineCount else { return false }
    return withLine(line) { state -> Bool in
      state.latched = true
      pendIfDeliverable(line, &state)
      return true
    } ?? false
  }

  /// Sets a level line's input. An asserted level is delivered again after
  /// each completion until it is deasserted.
  @discardableResult
  public func setLineLevel(_ line: Int, asserted: Bool) -> Bool {
    guard line < lineCount else { return false }
    return withLine(line) { state -> Bool in
      state.asserted = asserted
      pendIfDeliverable(line, &state)
      return true
    } ?? false
  }

  /// The driver finished handling delivery `sequence`: the line is unmasked
  /// and anything that arrived meanwhile is delivered. False when the line
  /// is not in service or `sequence` names another delivery.
  public func completeLine(_ line: Int, sequence: UInt64) -> Bool {
    withLine(line) { state -> Bool in
      guard state.inService, state.sequence == sequence else { return false }
      state.inService = false
      pendIfDeliverable(line, &state)
      return true
    } ?? false
  }

  /// True while the line is acknowledged and waiting for its completion.
  public func lineInService(_ line: Int) -> Bool {
    withLine(line) { $0.inService } ?? false
  }
}

/// A host thread executing as one virtual CPU.
public final class HostedCPUThread: Sendable {
  private let thread: HostThreadHandle
  init(thread: HostThreadHandle) { self.thread = thread }
  /// Waits until the CPU's body has returned and the CPU is offline.
  public func join() { thread.join() }
}

/// `KernelInterruptMask` over one hosted machine, for kcore's
/// interrupt-masking locks. The token is the complete prior mask state.
public struct HostedInterruptMask: KernelInterruptMask {
  public let machine: HostedMachine
  public init(machine: HostedMachine) { self.machine = machine }
  public borrowing func maskInterrupts() -> UInt64 { machine.maskInterrupts() }
  public borrowing func restoreInterrupts(_ token: UInt64) { machine.restoreInterrupts(token) }
}

/// The machine counter in the shape the scheduler samples at its execution
/// boundaries (`SchedulerCounterSource` in tarwin-sched).
public struct HostedCounterSource: Sendable {
  public let machine: HostedMachine
  public init(machine: HostedMachine) { self.machine = machine }
  public mutating func sample() -> UInt64 { machine.counter() }
}
