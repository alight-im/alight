import KCore

/// A user thread's ordinary floating-point and vector registers (section
/// 12.10): thirty-two 128-bit registers and the control and status words.
/// Hosted these are a register file of their own and never the host
/// thread's registers, so what a test writes as "user state" is exactly
/// what a switch has to carry.
public struct HostedFloatingPointState: Equatable, Sendable {
  public static var registerCount: Int { 32 }
  var words: [UInt64]
  public var control: UInt64 = 0
  public var status: UInt64 = 0

  public init() { words = [UInt64](repeating: 0, count: Self.registerCount * 2) }

  /// One register as its low and high halves. The index must be below
  /// `registerCount`.
  public subscript(register: Int) -> (low: UInt64, high: UInt64) {
    get { (words[register * 2], words[register * 2 + 1]) }
    set {
      words[register * 2] = newValue.low
      words[register * 2 + 1] = newValue.high
    }
  }
}

/// The large vector units that are lazy per thread (section 12.10 item 3).
/// The raw values are the scheduler's unit numbers.
public enum HostedExtendedUnit: UInt8, Sendable, CaseIterable {
  case sve = 0
  case sme = 1
  case amx = 2

  public var bit: UInt8 { 1 << rawValue }

  /// Size of the unit's hosted register state in 64-bit words.
  public var wordCount: Int {
    switch self {
    case .sve: return 32 * 4
    case .sme: return 16 * 16
    case .amx: return 8 * 128
    }
  }
}

/// What a scheduler-machine operation was refused for. Each refusal leaves
/// every frame as it was and is counted on the machine.
public enum HostedFrameFault: UInt8, Sendable {
  /// The caller executes for no CPU of the machine.
  case noCPU = 1
  /// Thread zero is the idle context and has no frame.
  case idleThread
  /// A save named a thread other than the one loaded on the CPU.
  case notLoaded
  /// A restore or idle entry while another thread's frame is still loaded.
  case stillLoaded
  /// A restore of a thread that is loaded on a CPU.
  case loadedElsewhere
  /// The thread's context is finished or cannot be resumed.
  case contextUnavailable
  /// A kernel floating-point frame outside the per-CPU frames, saved twice
  /// or restored without a save.
  case kernelFrame
  /// An accounting hook that does not pair with the open run.
  case accounting
  /// A restore of a thread that has used a unit the CPU does not offer, or
  /// at a vector length above the one it offers (section 5.1).
  case unitUnavailable
}

/// One thread's saved machine frame.
final class HostedThreadFrame {
  let thread: UInt64
  /// The kernel context the thread continues on, when it has one.
  var context: HostedMachineContext?
  var floatingPoint = HostedFloatingPointState()
  /// The thread pointer register (section 11.3 rule 4): the address of the
  /// thread control block from creation on, then whatever the thread left.
  var threadPointer: UInt64
  /// Units the thread has used; only these are saved and restored.
  var usedUnits: UInt8 = 0
  var extended: [[UInt64]?]
  /// The vector length the thread has each used unit at, in bits; fixed at
  /// its first use.
  var unitBits: [UInt16]
  /// The CPU the frame is loaded on, or -1.
  var loadedOn = -1
  var cpuTicks: UInt64 = 0
  var restores: UInt64 = 0

  init(thread: UInt64, context: HostedMachineContext?, threadPointer: UInt64 = 0) {
    self.thread = thread
    self.context = context
    self.threadPointer = threadPointer
    extended = [[UInt64]?](repeating: nil, count: HostedExtendedUnit.allCases.count)
    unitBits = [UInt16](repeating: 0, count: HostedExtendedUnit.allCases.count)
  }
}

/// A CPU's live register state and frame bookkeeping. Touched only by the
/// host thread executing for the CPU.
final class HostedCPUFrameState {
  var live = HostedFloatingPointState()
  var liveExtended: [[UInt64]]
  /// The thread pointer register user code reads and writes.
  var liveThreadPointer: UInt64 = 0
  /// Units user code may touch without trapping: the loaded thread's.
  var enabledUnits: UInt8 = 0
  /// What the CPU has, and what the kernel lets user code use of it.
  var hardwareUnits = HostedProcessorUnits.full
  var offeredUnits = HostedProcessorUnits.full
  var undefinedUnitUses: UInt64 = 0
  var loaded: HostedThreadFrame?
  var kernelFrames: [HostedFloatingPointState?]
  var idleContext: HostedMachineContext?
  /// The context the CPU continues on once the switch in progress is
  /// completed; nil when that is the calling context.
  var pending: HostedMachineContext?
  var idleState: Int?
  var idle = false
  /// True until the CPU's first save, restore or idle entry: the thread
  /// that brought the CPU up is running and has not been saved yet.
  var boot = true
  var idleEntries: UInt64 = 0
  var firstUseTraps: UInt64 = 0
  var accounting: HostedThreadFrame?
  var accountingExecuting: UInt64 = 0
  var accountingStart: UInt64 = 0

  init() {
    liveExtended = HostedExtendedUnit.allCases.map { [UInt64](repeating: 0, count: $0.wordCount) }
    kernelFrames = [HostedFloatingPointState?](
      repeating: nil, count: HostedMachine.kernelFloatingPointFrameCount)
  }

  func clearLive() {
    live = HostedFloatingPointState()
    liveThreadPointer = 0
    for unit in HostedExtendedUnit.allCases where enabledUnits & unit.bit != 0 {
      liveExtended[Int(unit.rawValue)] = [UInt64](repeating: 0, count: unit.wordCount)
    }
    enabledUnits = 0
  }

  func reset(units: HostedProcessorUnits) {
    hardwareUnits = units
    offeredUnits = units
    enabledUnits = HostedExtendedUnit.allCases.reduce(0) { $0 | $1.bit }
    clearLive()
    loaded = nil
    for index in kernelFrames.indices { kernelFrames[index] = nil }
    idleContext = nil
    pending = nil
    idleState = nil
    idle = false
    boot = true
    accounting = nil
  }
}

/// The machine's thread frames, by thread identity.
final class HostedFrameTable: @unchecked Sendable {
  let monitor = HostMonitor()
  var frames: [UInt64: HostedThreadFrame] = [:]
  let faults = KernelAtomicUInt64(0)
  let lastFault = KernelAtomicUInt64(0)
  /// Lazy-unit release calls the machine has taken, under `monitor`.
  var extendedReleases: UInt64 = 0
}

extension HostedMachine {
  /// Kernel floating-point nesting frames each CPU owns.
  public static var kernelFloatingPointFrameCount: Int { 16 }

  // MARK: Thread frames

  /// Creates the zeroed frame of a thread. With `context`, the thread
  /// continues on that context after a restore (`completeSwitch`);
  /// without, the thread has no kernel continuation of its own and a
  /// restore only loads its registers. `threadPointer` is the address of
  /// the thread control block, which the thread pointer register holds
  /// when the thread first runs (section 11.3 rule 4). False
  /// for thread zero or a thread that already has a frame.
  public func createThreadFrame(
    _ thread: UInt64, context: HostedMachineContext? = nil, threadPointer: UInt64 = 0
  ) -> Bool {
    guard thread != 0 else { return false }
    return frameTable.monitor.withLock {
      guard frameTable.frames[thread] == nil else { return false }
      frameTable.frames[thread] = HostedThreadFrame(
        thread: thread, context: context, threadPointer: threadPointer)
      return true
    }
  }

  /// Makes the calling context the kernel continuation of `thread`, whose
  /// frame is created when it has none. This is how the thread that
  /// brought a CPU up becomes a schedulable thread. False off the machine,
  /// for thread zero, or when the thread is loaded on another CPU.
  public func adoptCurrentContext(forThread thread: UInt64) -> Bool {
    guard thread != 0, let cpu = current(), let context = currentContext else { return false }
    return frameTable.monitor.withLock {
      let frame = frameTable.frames[thread] ?? HostedThreadFrame(thread: thread, context: nil)
      guard frame.loadedOn < 0 || frame.loadedOn == cpu.index else { return false }
      frame.context = context
      frameTable.frames[thread] = frame
      return true
    }
  }

  /// Destroys a thread's frame. False when there is none or it is loaded.
  public func destroyThreadFrame(_ thread: UInt64) -> Bool {
    frameTable.monitor.withLock {
      guard let frame = frameTable.frames[thread], frame.loadedOn < 0 else { return false }
      frameTable.frames[thread] = nil
      return true
    }
  }

  public var threadFrameCount: Int { frameTable.monitor.withLock { frameTable.frames.count } }

  /// A thread's saved floating-point state. Nil without a frame or while
  /// the thread is loaded, when its registers are live on a CPU.
  public func savedFloatingPoint(ofThread thread: UInt64) -> HostedFloatingPointState? {
    frameTable.monitor.withLock {
      guard let frame = frameTable.frames[thread], frame.loadedOn < 0 else { return nil }
      return frame.floatingPoint
    }
  }

  /// Replaces a saved thread's floating-point state (a new thread's
  /// initial state, a debugger write). False without a frame or while the
  /// thread is loaded.
  public func setSavedFloatingPoint(_ state: HostedFloatingPointState, ofThread thread: UInt64) -> Bool {
    frameTable.monitor.withLock {
      guard let frame = frameTable.frames[thread], frame.loadedOn < 0 else { return false }
      frame.floatingPoint = state
      return true
    }
  }

  /// A saved thread's thread pointer register. Nil without a frame or
  /// while the thread is loaded, when the register is live on a CPU.
  public func savedThreadPointer(ofThread thread: UInt64) -> UInt64? {
    frameTable.monitor.withLock {
      guard let frame = frameTable.frames[thread], frame.loadedOn < 0 else { return nil }
      return frame.threadPointer
    }
  }

  /// Replaces a saved thread's thread pointer register (a debugger write).
  /// False without a frame or while the thread is loaded.
  public func setSavedThreadPointer(_ value: UInt64, ofThread thread: UInt64) -> Bool {
    frameTable.monitor.withLock {
      guard let frame = frameTable.frames[thread], frame.loadedOn < 0 else { return false }
      frame.threadPointer = value
      return true
    }
  }

  /// The lazy units a thread has used: its switch mask, which stays with
  /// the thread on whichever CPU restores it.
  public func extendedUnitMask(ofThread thread: UInt64) -> UInt8? {
    frameTable.monitor.withLock { frameTable.frames[thread]?.usedUnits }
  }

  /// A saved thread's state of one lazy unit; nil when the thread never
  /// used the unit, has no frame or is loaded.
  public func savedExtendedState(_ unit: HostedExtendedUnit, ofThread thread: UInt64) -> [UInt64]? {
    frameTable.monitor.withLock {
      guard let frame = frameTable.frames[thread], frame.loadedOn < 0 else { return nil }
      return frame.extended[Int(unit.rawValue)]
    }
  }

  /// Counter ticks charged to a thread by closed accounting runs.
  public func cpuTicks(ofThread thread: UInt64) -> UInt64? {
    frameTable.monitor.withLock { frameTable.frames[thread]?.cpuTicks }
  }

  /// Releases every lazy-unit resource of a thread the scheduler has
  /// removed for good (section 12.10 rule 3): the thread's used-unit mask,
  /// saved unit state and vector lengths are dropped, which is what a
  /// pinned-storage implementation hands back to its banks. The scheduler
  /// never saves or restores the thread again, so nothing observably
  /// changes for a correct kernel; the drop is what makes a resource leak
  /// or a use after removal visible. The call is taken exactly once per
  /// removal and is counted in `extendedUnitReleaseCount` whether or not
  /// the thread ever used a unit, so a missing or doubled call is
  /// evidence. Migration is not removal and never reaches here. A thread
  /// still loaded on a CPU is a contract violation: the release is
  /// counted as a frame fault and the live state is left alone, as it is
  /// the thread's real state rather than a copy the machine may recycle.
  public func releaseExtendedUnits(ofThread thread: UInt64) {
    frameTable.monitor.withLock {
      guard let frame = frameTable.frames[thread] else {
        frameTable.extendedReleases &+= 1
        return
      }
      guard frame.loadedOn < 0 else {
        frameFault(.loadedElsewhere)
        return
      }
      frame.usedUnits = 0
      for index in frame.extended.indices { frame.extended[index] = nil }
      for index in frame.unitBits.indices { frame.unitBits[index] = 0 }
      frameTable.extendedReleases &+= 1
    }
  }

  /// Lazy-unit release calls the machine has taken: one per permanent
  /// thread removal, never one per migration.
  public var extendedUnitReleaseCount: UInt64 {
    frameTable.monitor.withLock { frameTable.extendedReleases }
  }

  /// The CPU a thread's frame is loaded on, or nil.
  public func cpuLoaded(withThread thread: UInt64) -> Int? {
    frameTable.monitor.withLock {
      guard let frame = frameTable.frames[thread], frame.loadedOn >= 0 else { return nil }
      return frame.loadedOn
    }
  }

  // MARK: The calling CPU's live state

  /// The thread whose frame is loaded on the calling CPU; zero when none.
  public var loadedThread: UInt64 { current()?.frames.loaded?.thread ?? 0 }

  /// The calling CPU's live floating-point registers: the loaded thread's
  /// user state, or whatever kernel code inside a kernel floating-point
  /// bracket left there.
  public var liveFloatingPoint: HostedFloatingPointState {
    get { current()?.frames.live ?? HostedFloatingPointState() }
    set { current()?.frames.live = newValue }
  }

  /// The calling CPU's thread pointer register, which user code reads and
  /// writes without the kernel: the loaded thread's, zero on an idle CPU.
  /// A switch saves it with the outgoing thread and loads the incoming
  /// thread's (section 11.3 rule 4).
  public var userThreadPointer: UInt64 {
    get { current()?.frames.liveThreadPointer ?? 0 }
    set { current()?.frames.liveThreadPointer = newValue }
  }

  /// Uses a lazy unit on the calling CPU. The first use by the loaded
  /// thread traps once: the unit is enabled with zeroed state, it enters
  /// the thread's switch mask for good, and `firstUse` (the kernel's trap
  /// handler) is told. Later uses run `body` directly. The state is as
  /// long as the vector length the CPU offered at the first use. Nil when
  /// the caller executes for no CPU or no thread is loaded, and when the
  /// CPU does not offer the unit: that is an undefined instruction, which
  /// is counted and runs nothing.
  public func useExtendedUnit<R>(
    _ unit: HostedExtendedUnit,
    firstUse: (_ unit: HostedExtendedUnit, _ thread: UInt64) -> Void = { _, _ in },
    _ body: (inout [UInt64]) -> R
  ) -> R? {
    guard let cpu = current(), let frame = cpu.frames.loaded else { return nil }
    let state = cpu.frames
    let index = Int(unit.rawValue)
    guard state.offeredUnits.units & unit.bit != 0 else {
      state.undefinedUnitUses &+= 1
      return nil
    }
    if state.enabledUnits & unit.bit == 0 {
      let bits = state.offeredUnits.vectorBits(of: unit)
      state.liveExtended[index] = [UInt64](repeating: 0, count: unit.wordCount(vectorBits: bits))
      state.enabledUnits |= unit.bit
      state.firstUseTraps += 1
      frameTable.monitor.withLock {
        frame.usedUnits |= unit.bit
        frame.unitBits[index] = bits
      }
      firstUse(unit, frame.thread)
    }
    return body(&state.liveExtended[index])
  }

  /// Enables a lazy unit for the thread loaded on the calling CPU, as the
  /// kernel's first-use trap handler leaves the hardware once it admits the
  /// use: the unit live with the state a first use has, in the thread's
  /// switch mask for good. A unit the thread already has is a correct
  /// no-op, which is what a trap handler through `useExtendedUnit` finds:
  /// the machine enabled the unit when the trap was taken, so the handler's
  /// own enable is the confirmation the scheduler's mask waits for. False
  /// when the caller executes for no CPU, when the loaded thread is not
  /// `thread` (counted as a frame fault) or when the CPU does not offer the
  /// unit — the scheduler then refuses the use, and the thread's mask stays
  /// unchanged.
  @discardableResult
  public func enableExtendedUnit(_ unit: HostedExtendedUnit, forThread thread: UInt64) -> Bool {
    guard let cpu = current() else {
      frameFault(.noCPU)
      return false
    }
    let state = cpu.frames
    guard let frame = state.loaded, frame.thread == thread else {
      frameFault(.notLoaded)
      return false
    }
    guard state.offeredUnits.units & unit.bit != 0 else { return false }
    if state.enabledUnits & unit.bit == 0 {
      let index = Int(unit.rawValue)
      let bits = state.offeredUnits.vectorBits(of: unit)
      state.liveExtended[index] = [UInt64](repeating: 0, count: unit.wordCount(vectorBits: bits))
      state.enabledUnits |= unit.bit
      frameTable.monitor.withLock {
        frame.usedUnits |= unit.bit
        frame.unitBits[index] = bits
      }
    }
    return true
  }

  /// First-use traps the calling CPU has taken.
  public var extendedUnitTrapCount: UInt64 { current()?.frames.firstUseTraps ?? 0 }

  /// Units enabled on the calling CPU.
  public var enabledExtendedUnits: UInt8 { current()?.frames.enabledUnits ?? 0 }

  // MARK: Idle

  /// Makes the calling context the calling CPU's idle context: after an
  /// idle entry from another context, `completeSwitch` resumes it. A CPU
  /// that runs threads with contexts of their own needs one, or a thread
  /// it saved stays on the CPU and cannot be resumed elsewhere. False off
  /// the machine.
  public func bindIdleContext() -> Bool {
    guard let cpu = current(), let context = currentContext else { return false }
    cpu.frames.idleContext = context
    return true
  }

  /// True from an idle entry on the calling CPU until a thread is restored.
  public var isIdle: Bool { current()?.frames.idle ?? false }

  /// The idle state the scheduler's governor selected at the last idle
  /// entry of the calling CPU; nil when it selected none.
  public var selectedIdleState: Int? { current()?.frames.idleState }

  /// Idle entries of the calling CPU.
  public var idleEntryCount: UInt64 { current()?.frames.idleEntries ?? 0 }

  // MARK: Faults

  /// Scheduler-machine operations refused so far.
  public var frameFaultCount: UInt64 { frameTable.faults.loadAcquire() }

  /// The most recent refusal.
  public var lastFrameFault: HostedFrameFault? {
    HostedFrameFault(rawValue: UInt8(truncatingIfNeeded: frameTable.lastFault.loadAcquire()))
  }

  func frameFault(_ fault: HostedFrameFault) {
    frameTable.lastFault.storeRelease(UInt64(fault.rawValue))
    _ = frameTable.faults.wrappingAddRelease(1)
  }

  // MARK: Switch

  /// Saves the loaded thread's frame from the calling CPU's live state:
  /// the ordinary floating-point state always, a lazy unit only when the
  /// thread has used it. Until its first switch a CPU is running the
  /// thread that brought it up, which that first save may name.
  func saveFrame(thread: UInt64) {
    guard let cpu = current() else { return frameFault(.noCPU) }
    guard thread != 0 else { return frameFault(.idleThread) }
    let state = cpu.frames
    frameTable.monitor.lock()
    defer { frameTable.monitor.unlock() }
    let frame: HostedThreadFrame
    if let loaded = state.loaded {
      guard loaded.thread == thread else { return frameFault(.notLoaded) }
      frame = loaded
    } else {
      guard state.boot else { return frameFault(.notLoaded) }
      let found = frameTable.frames[thread] ?? HostedThreadFrame(thread: thread, context: nil)
      guard found.loadedOn < 0 else { return frameFault(.loadedElsewhere) }
      frameTable.frames[thread] = found
      frame = found
    }
    frame.floatingPoint = state.live
    frame.threadPointer = state.liveThreadPointer
    for unit in HostedExtendedUnit.allCases where frame.usedUnits & unit.bit != 0 {
      frame.extended[Int(unit.rawValue)] = state.liveExtended[Int(unit.rawValue)]
    }
    frame.loadedOn = -1
    state.loaded = nil
    state.boot = false
  }

  /// Loads a thread's frame into the calling CPU. A thread never restored
  /// before starts from a zeroed frame. When the thread continues on a
  /// context other than the calling one, that context is resumed by
  /// `completeSwitch`, after the scheduler has finished the switch.
  func restoreFrame(thread: UInt64) {
    guard let cpu = current() else { return frameFault(.noCPU) }
    guard thread != 0 else { return frameFault(.idleThread) }
    let state = cpu.frames
    guard state.loaded == nil else { return frameFault(.stillLoaded) }
    frameTable.monitor.lock()
    let frame: HostedThreadFrame
    if let found = frameTable.frames[thread] {
      frame = found
    } else {
      frame = HostedThreadFrame(thread: thread, context: nil)
      frameTable.frames[thread] = frame
    }
    guard frame.loadedOn < 0 else {
      frameTable.monitor.unlock()
      return frameFault(.loadedElsewhere)
    }
    let context = frame.context
    if let context, context.isFinished {
      frameTable.monitor.unlock()
      return frameFault(.contextUnavailable)
    }
    // Hardware has nowhere to put the state of a unit it lacks, and would
    // cut a longer vector down to its own length.
    guard state.offeredUnits.holds(units: frame.usedUnits, bits: frame.unitBits) else {
      frameTable.monitor.unlock()
      return frameFault(.unitUnavailable)
    }
    frame.loadedOn = cpu.index
    frame.restores &+= 1
    let floatingPoint = frame.floatingPoint
    let threadPointer = frame.threadPointer
    let used = frame.usedUnits
    let extended = frame.extended
    let unitBits = frame.unitBits
    frameTable.monitor.unlock()

    // Units the incoming thread never used are disabled and their live
    // contents cleared, so the outgoing thread's state cannot be read.
    for unit in HostedExtendedUnit.allCases {
      let index = Int(unit.rawValue)
      if used & unit.bit != 0, let saved = extended[index] {
        state.liveExtended[index] = saved
      } else if used & unit.bit != 0 {
        state.liveExtended[index] = [UInt64](
          repeating: 0, count: unit.wordCount(vectorBits: unitBits[index]))
      } else if state.enabledUnits & unit.bit != 0 {
        state.liveExtended[index] = [UInt64](repeating: 0, count: unit.wordCount)
      }
    }
    state.enabledUnits = used
    state.live = floatingPoint
    state.liveThreadPointer = threadPointer
    state.loaded = frame
    state.idle = false
    state.boot = false

    state.pending = context === currentContext ? nil : context
  }

  /// The tail of a switch, where hardware returns from the kernel entry
  /// onto the selected thread's stack: hands the calling CPU to the
  /// context of the thread the scheduler restored (or to the idle context
  /// after an idle entry) and parks the calling context until it is next
  /// resumed. Does nothing when the CPU continues on the calling context.
  /// False when the caller executes for no CPU or the selected context can
  /// no longer be resumed.
  @discardableResult
  public func completeSwitch() -> Bool {
    guard let cpu = current() else { return false }
    guard let target = cpu.frames.pending else { return true }
    cpu.frames.pending = nil
    guard target !== currentContext else { return true }
    // The thread may have been saved on another CPU a moment ago and its
    // context not yet parked there; that CPU is on its way out of it.
    target.waitUntilResumable()
    guard switchContext(to: target) else {
      frameFault(.contextUnavailable)
      return false
    }
    return true
  }

  /// Enters the idle context: no user frame is loaded and the live
  /// registers are cleared. The CPU's idle context, when one is bound and
  /// is not the caller, is resumed by `completeSwitch`.
  func enterIdleContext(state selected: Int?) {
    guard let cpu = current() else { return frameFault(.noCPU) }
    let state = cpu.frames
    guard state.loaded == nil else { return frameFault(.stillLoaded) }
    state.clearLive()
    state.idle = true
    state.boot = false
    state.idleState = selected
    state.idleEntries &+= 1
    state.pending = state.idleContext === currentContext ? nil : state.idleContext
  }

  /// Ends the thread loaded on the calling CPU, for a context whose entry
  /// is about to return: its frame is unloaded and destroyed without being
  /// saved, the CPU enters idle, and the idle context is returned for the
  /// entry to return. Nil, changing nothing, when no thread is loaded or
  /// the CPU has no idle context other than the caller.
  public func retireLoadedThread() -> HostedMachineContext? {
    guard let cpu = current(), let frame = cpu.frames.loaded,
      let idle = cpu.frames.idleContext, idle !== currentContext
    else { return nil }
    let state = cpu.frames
    if state.accounting != nil {
      endAccounting(executing: state.accountingExecuting, charging: state.accounting?.thread ?? 0)
    }
    frameTable.monitor.withLock {
      frame.loadedOn = -1
      frameTable.frames[frame.thread] = nil
    }
    state.loaded = nil
    state.pending = nil
    state.clearLive()
    state.idle = true
    state.idleState = nil
    state.idleEntries &+= 1
    return idle
  }

  // MARK: Kernel floating point (section 12.10 item 2)

  func saveForKernelFloatingPoint(thread: UInt64, depth: Int) {
    guard let cpu = current() else { return frameFault(.noCPU) }
    let state = cpu.frames
    guard depth >= 0, depth < state.kernelFrames.count, state.kernelFrames[depth] == nil,
      (state.loaded?.thread ?? 0) == thread
    else { return frameFault(.kernelFrame) }
    state.kernelFrames[depth] = state.live
  }

  func restoreFromKernelFloatingPoint(thread: UInt64, depth: Int) {
    guard let cpu = current() else { return frameFault(.noCPU) }
    let state = cpu.frames
    guard depth >= 0, depth < state.kernelFrames.count, let saved = state.kernelFrames[depth],
      (state.loaded?.thread ?? 0) == thread
    else { return frameFault(.kernelFrame) }
    state.live = saved
    state.kernelFrames[depth] = nil
  }

  /// Saves the lazy units of `mask` for the loaded thread beside its frame
  /// and clears them from the calling CPU's live registers, the hardware
  /// half of the scheduler's outermost kernel floating-point bracket
  /// (section 12.10 item 3): once it returns, the units hold nothing the
  /// thread needs, so kernel register use inside the bracket cannot leak
  /// into user state or be leaked back. Bits naming a unit the thread never
  /// used save nothing: their live state is already not the thread's.
  /// When the thread is not loaded on
  /// the calling CPU its ordinary frame was just saved, which already put
  /// every used unit beside the frame — the call is the switch-time half of
  /// the same contract and there is nothing left to save. Counted as a
  /// frame fault, changing nothing, only when the caller executes for no
  /// CPU, or the thread is neither loaded nor known to a frame.
  public func saveExtendedUnits(forThread thread: UInt64, mask: UInt8) {
    guard let cpu = current() else { return frameFault(.noCPU) }
    let state = cpu.frames
    if state.loaded?.thread != thread {
      let known = frameTable.monitor.withLock { frameTable.frames[thread] != nil }
      if !known { frameFault(.notLoaded) }
      return
    }
    guard let frame = state.loaded else { return }
    frameTable.monitor.withLock {
      for unit in HostedExtendedUnit.allCases where mask & unit.bit != 0 && frame.usedUnits & unit.bit != 0 {
        let index = Int(unit.rawValue)
        frame.extended[index] = state.liveExtended[index]
        state.liveExtended[index] = [UInt64](
          repeating: 0, count: unit.wordCount(vectorBits: frame.unitBits[index]))
      }
    }
  }

  /// Makes the state `saveExtendedUnits` put beside the thread's frame live
  /// again on the calling CPU, in the scheduler's strict LIFO order with the
  /// kernel floating-point frame it accompanies. As on a switch, a unit of
  /// the mask the thread never used comes up with the state a first use
  /// has, so nothing of another thread can be read from it.
  public func restoreExtendedUnits(forThread thread: UInt64, mask: UInt8) {
    guard let cpu = current() else { return frameFault(.noCPU) }
    let state = cpu.frames
    guard let frame = state.loaded, frame.thread == thread else { return frameFault(.notLoaded) }
    frameTable.monitor.withLock {
      for unit in HostedExtendedUnit.allCases where mask & unit.bit != 0 && frame.usedUnits & unit.bit != 0 {
        let index = Int(unit.rawValue)
        if let saved = frame.extended[index] {
          state.liveExtended[index] = saved
        } else {
          state.liveExtended[index] = [UInt64](
            repeating: 0, count: unit.wordCount(vectorBits: frame.unitBits[index]))
        }
      }
    }
  }

  /// Kernel floating-point frames in use on the calling CPU.
  public var kernelFloatingPointDepth: Int {
    current()?.frames.kernelFrames.reduce(0) { $0 + ($1 == nil ? 0 : 1) } ?? 0
  }

  // MARK: CPU accounting

  func beginAccounting(executing: UInt64, charging: UInt64) {
    guard let cpu = current() else { return frameFault(.noCPU) }
    let state = cpu.frames
    guard state.accounting == nil, charging != 0 else { return frameFault(.accounting) }
    let frame: HostedThreadFrame = frameTable.monitor.withLock {
      if let found = frameTable.frames[charging] { return found }
      let made = HostedThreadFrame(thread: charging, context: nil)
      frameTable.frames[charging] = made
      return made
    }
    state.accounting = frame
    state.accountingExecuting = executing
    state.accountingStart = counter()
  }

  func endAccounting(executing: UInt64, charging: UInt64) {
    guard let cpu = current() else { return frameFault(.noCPU) }
    let state = cpu.frames
    guard let frame = state.accounting, frame.thread == charging,
      state.accountingExecuting == executing
    else { return frameFault(.accounting) }
    let ran = counter() &- state.accountingStart
    state.accounting = nil
    frameTable.monitor.withLock { frame.cpuTicks &+= ran }
  }

  /// Takes the calling CPU's frame state down as the CPU goes offline: a
  /// loaded thread is saved, so it can be restored elsewhere.
  func unloadFrames(of cpu: HostedCPU) {
    if let loaded = cpu.frames.loaded { saveFrame(thread: loaded.thread) }
    if let open = cpu.frames.accounting {
      endAccounting(executing: cpu.frames.accountingExecuting, charging: open.thread)
    }
  }
}

/// The scheduler's machine boundary over a hosted machine. Its members have
/// the shapes of the scheduler's `SchedulerMachine`, so the conformance is
/// an empty extension in the package that owns that protocol. Every call
/// acts on the CPU the calling host thread executes for.
public struct HostedSchedulerMachine: Sendable {
  public let machine: HostedMachine
  public init(machine: HostedMachine) { self.machine = machine }

  public mutating func save(thread: UInt64) { machine.saveFrame(thread: thread) }
  public mutating func restore(thread: UInt64) { machine.restoreFrame(thread: thread) }
  public mutating func saveUserFPForKernel(thread: UInt64, depth: Int) {
    machine.saveForKernelFloatingPoint(thread: thread, depth: depth)
  }
  public mutating func restoreUserFPForKernel(thread: UInt64, depth: Int) {
    machine.restoreFromKernelFloatingPoint(thread: thread, depth: depth)
  }
  public mutating func enterIdle() { machine.enterIdleContext(state: nil) }
  public mutating func enterIdle(state: Int?) { machine.enterIdleContext(state: state) }
  public mutating func endCPUAccounting(executing: UInt64, charging: UInt64) {
    machine.endAccounting(executing: executing, charging: charging)
  }
  public mutating func beginCPUAccounting(executing: UInt64, charging: UInt64) {
    machine.beginAccounting(executing: executing, charging: charging)
  }
  public mutating func releaseExtendedVectors(thread: UInt64) {
    machine.releaseExtendedUnits(ofThread: thread)
  }
}
