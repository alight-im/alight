/// Architecture boundary for the run queue. The scheduler never knows the
/// layout of a machine frame; the architecture owns saving the outgoing
/// thread, restoring the incoming thread and entering the idle context.
/// Implementations must make the FP/vector part of every user frame eager,
/// apply their lazy extended-unit mask inside save/restore, and provide the
/// interrupt-excluded frame copies used by the scheduler-owned kernel-FP
/// nesting bracket without letting kernel register use leak into user state.
public protocol SchedulerMachine: ~Copyable {
  /// Save the complete machine context of a thread that was dispatched on
  /// this CPU. The thread is never destroyed by this call.
  @_semantics("tarwin.context.any")
  mutating func save(thread: UInt64)
  /// Restore the complete machine context of a thread selected for this CPU.
  @_semantics("tarwin.context.any")
  mutating func restore(thread: UInt64)
  /// Save the live FP/vector state into one zero-based per-CPU nesting frame
  /// for a @KernelFloatingPoint bracket. Implementations own at least
  /// SchedulerHeart.maximumKernelFloatingPointDepth frames per CPU. The copy
  /// executes with interrupt exclusion on this CPU lane: the scheduler claims
  /// a frame before saving and releases it only after restoring, so an
  /// interrupting bracket can never overwrite a partially copied frame.
  /// Thread zero is the idle context.
  @_semantics("tarwin.context.any")
  mutating func saveUserFPForKernel(thread: UInt64, depth: Int)
  /// Restore the exact state previously saved in the same zero-based lane
  /// frame. The scheduler passes frames in strict LIFO order; at depth zero
  /// this is the user state that must be live before any user execution or
  /// machine-frame switch.
  @_semantics("tarwin.context.any")
  mutating func restoreUserFPForKernel(thread: UInt64, depth: Int)
  /// Enter the architecture's idle context. No user frame is loaded for the
  /// idle context and no user frame is saved into it.
  @_semantics("tarwin.context.any")
  mutating func enterIdle()
  /// Enter idle in the platform state selected by the scheduler's idle
  /// governor. `nil` means no governor-selected state is available; the
  /// architecture uses its shallowest compatible wait. Implementations that
  /// predate idle-state selection use the default forwarding implementation.
  @_semantics("tarwin.context.any")
  mutating func enterIdle(state: Int?)
  /// Close the outgoing thread's CPU-time accounting run immediately before
  /// its machine frame is saved. `executing` is the architectural thread whose
  /// frame was live; `charging` is the thread that owns the scheduling context
  /// and therefore receives donated synchronous-IPC service. They differ only
  /// while executing a donated server context. This hook is part of the
  /// machine switch, not a later observer notification: implementations must
  /// forward it to the CPU-time owner at this exact boundary.
  @_semantics("tarwin.context.any")
  mutating func endCPUAccounting(executing: UInt64, charging: UInt64)
  /// Open the incoming thread's CPU-time accounting run immediately after its
  /// machine frame is restored, using the same executing/charging distinction
  /// as the matching end hook. Idle enters no accounting run.
  @_semantics("tarwin.context.any")
  mutating func beginCPUAccounting(executing: UInt64, charging: UInt64)
  /// Save the lazy units `mask` names (`ExtendedVectorUnit.bit`) for a
  /// thread whose ordinary frame was just saved: at a switch away from it,
  /// after `save(thread:)`, and at the outermost kernel floating-point
  /// bracket, after `saveUserFPForKernel(thread:depth:)` with depth zero.
  /// Called only with a mask that is not zero, so a thread that never used
  /// a lazy unit costs nothing here (section 12.10 rule 3). After the call
  /// the units' registers hold nothing the thread needs. The mask is the
  /// scheduler's, the one record of what the thread has used; a machine
  /// keeps none of its own. The default saves nothing: it is for a machine
  /// with no lazy unit, whose `enableExtendedVector` never admits one.
  @_semantics("tarwin.context.any")
  mutating func saveExtendedVectors(thread: UInt64, mask: UInt8)
  /// Let user code of `thread` execute the units of `mask` and no other
  /// (a unit outside it traps at its first use) and make the saved state of
  /// those units live. Called at every switch to a thread, after
  /// `restore(thread:)`, with a mask that may be zero, and at the end of the
  /// outermost kernel floating-point bracket, after
  /// `restoreUserFPForKernel(thread:depth:)` with depth zero, when the mask
  /// is not zero. The order is part of the contract: on aarch64 loading the
  /// ordinary vector registers may clear the rest of the scalable ones.
  @_semantics("tarwin.context.any")
  mutating func restoreExtendedVectors(thread: UInt64, mask: UInt8)
  /// The first use of `unit` by `thread`, which is running on this CPU and
  /// trapped: give the thread the unit with the state a first use has (no
  /// bit of another thread's), and let it execute the units of `mask`,
  /// which is the thread's switch mask with `unit` added. False when the
  /// machine cannot (it has no such unit, or no storage for its state);
  /// the thread's mask is then unchanged. The default refuses.
  @_semantics("tarwin.context.any")
  mutating func enableExtendedVector(_ unit: ExtendedVectorUnit, thread: UInt64, mask: UInt8) -> Bool
  /// Release every lazy-unit resource of a thread the scheduler has removed
  /// for good. Called once, after the queue removal and after the final
  /// machine-frame transition when the removed thread was running. Migration
  /// is not removal: export/import carries the mask and the resources stay
  /// with the thread. The scheduler never saves or restores the removed
  /// thread's units after this call, so an implementation may recycle their
  /// pinned storage; it must not refuse or wait. The default releases nothing.
  @_semantics("tarwin.context.any")
  mutating func releaseExtendedVectors(thread: UInt64)
  /// Observe one committed scheduler event (sections 27.3 and 28.2). Called
  /// on the owning CPU under the run-queue serialization, after the queue
  /// state changed; implementations forward to the CPU's trace ring and to
  /// attached scheduler probes and must not re-enter the scheduler. The
  /// default observes nothing.
  @_semantics("tarwin.context.any")
  mutating func schedulerEvent(_ event: SchedulerEvent)
  /// Take one measure of the section 12.11 targets. Called on the owning
  /// CPU under the run-queue serialization, after the incoming thread's
  /// frame is restored and its accounting run is open, so a machine that
  /// reads its clock here reads the instant the thread is running. It must
  /// not re-enter the scheduler. The default measures nothing.
  @_semantics("tarwin.context.any")
  mutating func schedulerMeasure(_ measure: SchedulerMeasure)
  /// Settle the currently open process-energy interval at a serialized
  /// scheduler observation point. Machines without process-energy
  /// accounting do nothing; a machine that composes section 26.5 accounts
  /// time up to its own clock's present instant.
  @_semantics("tarwin.context.any")
  mutating func settleEnergy()
  /// The executing CPU crossed a frequency boundary used by process-energy
  /// accounting. Called on that CPU under run-queue serialization, after
  /// the frequency evidence the composition trusts has changed; machines
  /// without energy accounting do nothing.
  @_semantics("tarwin.context.any")
  mutating func frequencyChanged()
  /// A performance-request write was accepted for `cpu` at the certified
  /// control-point frequency `hz`. This is the exact form of
  /// `frequencyChanged`: the frequency comes from the hardware-write
  /// evidence rather than from a later re-read, so coordinated clusters can
  /// attribute the boundary even when several requests crossed before this
  /// CPU observed them. Implementations that compose exact section 26.5
  /// accounting forward both arguments unchanged; machines without energy
  /// accounting do nothing. The default preserves the older machine
  /// boundary by reporting only that a trusted frequency boundary exists.
  @_semantics("tarwin.context.any")
  mutating func frequencyWriteAccepted(cpu: Int, hz: UInt64)
}

extension SchedulerMachine where Self: ~Copyable {
  @_semantics("tarwin.context.any")
  public mutating func saveExtendedVectors(thread: UInt64, mask: UInt8) {}

  @_semantics("tarwin.context.any")
  public mutating func restoreExtendedVectors(thread: UInt64, mask: UInt8) {}

  @_semantics("tarwin.context.any")
  public mutating func enableExtendedVector(
    _ unit: ExtendedVectorUnit, thread: UInt64, mask: UInt8
  ) -> Bool { false }

  @_semantics("tarwin.context.any")
  public mutating func releaseExtendedVectors(thread: UInt64) {}

  @_semantics("tarwin.context.any")
  public mutating func schedulerEvent(_ event: SchedulerEvent) {}

  @_semantics("tarwin.context.any")
  public mutating func schedulerMeasure(_ measure: SchedulerMeasure) {}

  @_semantics("tarwin.context.any")
  public mutating func settleEnergy() {}

  @_semantics("tarwin.context.any")
  public mutating func frequencyChanged() {}

  @_semantics("tarwin.context.any")
  public mutating func frequencyWriteAccepted(cpu: Int, hz: UInt64) {
    frequencyChanged()
  }

  @_semantics("tarwin.context.any")
  public mutating func enterIdle(state: Int?) {
    enterIdle()
  }
}

public enum SchedulerSwitch: Equatable, Sendable {
  case unchanged(thread: UInt64)
  case switched(from: UInt64, to: UInt64)
  case enteredIdle(from: UInt64)
  case remainedIdle
  case leftIdle(to: UInt64)
}

/// Result of leaving a kernel floating-point bracket. A nested exit only
/// unwinds one frame; the outermost exit restores the user state and performs
/// any dispatch that was deferred while kernel FP state occupied the lane.
public enum SchedulerKernelFloatingPointExit: Equatable, Sendable {
  case nested(depth: Int)
  case completed(SchedulerSwitch)
}

/// What a first-use trap of a lazy unit came to (section 12.10 rule 3).
public enum SchedulerExtendedVectorTrap: Equatable, Sendable {
  /// The unit is the thread's from now on: it is in the switch mask and the
  /// machine enabled it. The trapped instruction is executed again.
  case enabled
  /// The unit was in the thread's mask already, so this was no first use
  /// and executing the instruction again would trap again. The machine was
  /// told nothing; the caller delivers the trap as the thread's fault.
  case alreadyEnabled
  /// The machine cannot give the thread the unit. The mask is unchanged and
  /// the caller delivers the trap as the thread's fault.
  case refused
  /// The named thread is not the one executing on this CPU, or the CPU is
  /// inside a kernel floating-point bracket: no user instruction trapped.
  case notRunning
}

/// Serialize one CPU's run queue with its architecture switch. This type is
/// deliberately small: all policy remains in BootstrapCPU, while the switch
/// side effects are impossible to reorder or omit. A dispatching operation
/// accounts time in the queue first, then saves the old frame, then restores
/// the new frame or enters idle. That is the only ordering exposed here.
public struct SchedulerHeart<Machine: SchedulerMachine & ~Copyable>: ~Copyable {
  public private(set) var cpu: BootstrapCPU
  public var machine: Machine
  private var pendingIdleState: Int?
  private var kernelFPDepth = 0
  private var kernelFPThread = UInt64(0)
  private var kernelFPDeferredDispatch = false
  /// Lazy units the outermost bracket's thread owns, saved for the bracket
  /// and restored at its end; zero outside a bracket and for a thread with
  /// none.
  private var kernelFPUnits = UInt8(0)
  /// True while the outermost bracket is copying those units out or back.
  /// Only the ordinary state has a frame per nesting level, so a bracket
  /// that interrupted the copy would run kernel vector code over units
  /// that are saved nowhere; it is refused instead.
  private var kernelFPUnitsInFlight = false
  /// Completed-idle history of this CPU lane. It is serialized with the run
  /// queue and never shared: interrupt pressure and timer ownership are
  /// lane-local evidence.
  public private(set) var idlePredictor = SchedulerIdlePredictor()
  /// Start of the currently open idle residency, in the same monotonic time
  /// base as dispatch. Nil while a thread runs or while the initial idle
  /// context has not yet been entered through a scheduler transition.
  private var idleEnteredAt: UInt64?

  @_semantics("tarwin.context.any")
  public init(now: UInt64, identity: UInt64, machine: consuming Machine) {
    cpu = BootstrapCPU(now: now, identity: identity)
    self.machine = machine
  }

  /// A heart whose run queue extends into caller-pinned storage, one more
  /// resident thread per element. The storage stays exclusively owned by
  /// this heart for its whole lifetime. The caller checks
  /// `BootstrapCPU.canExtend(by:)` first; the initializer cannot fail, so
  /// the heart is built in place (TS-107).
  // Invariant: Passes the storage to `BootstrapCPU`. The caller of this
  // `@unsafe` initializer vouches that it is pinned and exclusively this
  // queue's for its lifetime.
  @_semantics("tarwin.context.any")
  @unsafe public init(
    now: UInt64, identity: UInt64, machine: consuming Machine,
    extending storage: UnsafeMutableBufferPointer<SchedulerQueueSlot>
  ) {
    cpu = unsafe BootstrapCPU(now: now, identity: identity, extending: storage)
    self.machine = machine
  }

  /// Resident-thread capacity of this heart's run queue.
  @_semantics("tarwin.context.any")
  public var capacity: Int { cpu.capacity }

  /// Settle this CPU's process-energy interval at the machine's present
  /// time. The caller holds the same run-queue serialization as a switch;
  /// this changes no scheduling state.
  @_semantics("tarwin.context.any")
  public mutating func settleEnergy() {
    machine.settleEnergy()
  }

  /// Tell this CPU's machine that its frequency boundary for process-energy
  /// accounting was crossed. The caller holds the same run-queue
  /// serialization as a switch and invokes this on the CPU itself.
  @_semantics("tarwin.context.any")
  public mutating func frequencyChanged() {
    machine.frequencyChanged()
  }

  /// Tell this CPU's machine the exact certified frequency of an accepted
  /// hardware write. The caller holds the same serialization and invokes
  /// this on the CPU itself; machines that do not model the exact form use
  /// their ordinary frequency-boundary hook.
  @_semantics("tarwin.context.any")
  public mutating func frequencyWriteAccepted(cpu: Int, hz: UInt64) {
    machine.frequencyWriteAccepted(cpu: cpu, hz: hz)
  }

  @_semantics("tarwin.context.any")
  public var running: UInt64 {
    mutating get { cpu.running }
  }

  /// Effective class of the scheduling context currently executing on this
  /// CPU. Frequency composition uses only running contexts; resident sleepers
  /// must not raise the cluster's QoS boost before they win a wake dispatch.
  @_semantics("tarwin.context.any")
  public mutating func runningEffectiveClass(now: UInt64) -> UInt8? {
    cpu.runningEffectiveClass(now: now)
  }

  /// Instantaneous runnable count for SMP load ordering. This is a balancing
  /// tiebreak, not a utilization estimate.
  @_semantics("tarwin.context.any")
  public var runnableLoad: UInt32 {
    mutating get { cpu.runnableLoad }
  }

  /// Observational thread residence used by the SMP composition to find the
  /// queue that currently owns a sleeping or suspended thread.
  @_semantics("tarwin.context.any")
  public mutating func residence(of id: UInt64) -> SchedulerThreadResidence {
    cpu.residence(of: id)
  }

  /// Visit every occupied thread slot once for SMP observations that must
  /// scan one CPU without probing every possible member individually. The
  /// closure does not outlive the queue lock and is not a mutable snapshot.
  @_semantics("tarwin.context.any")
  public func forEachOccupiedSlot(_ body: (UInt64) -> Void) {
    cpu.forEachOccupiedSlot(body)
  }

  /// Exact number of resident thread slots, read in O(1) for evacuation
  /// accounting rather than by scanning the queue.
  @_semantics("tarwin.context.any")
  public var occupiedSlotCount: Int { cpu.occupiedSlotCount }

  /// Copy occupied thread ids for one bounded hotplug evacuation pass. The
  /// queue owns the rotating cursor so residents that cannot move do not
  /// hide migratable residents behind them across repeated passes.
  @_semantics("tarwin.context.any")
  public mutating func copyOccupiedSlotIDs(
    into output: UnsafeMutableBufferPointer<UInt64>
  ) -> (copied: Int, incomplete: Bool) {
    unsafe cpu.copyOccupiedSlotIDs(into: output)
  }

  /// Observational resident-class mix used by the idle governor. The closure
  /// does not outlive the queue lock and is not a mutable snapshot.
  @_semantics("tarwin.context.any")
  public mutating func forEachResidentClass(_ body: (UInt8) -> Void) {
    cpu.forEachResidentClass(body)
  }

  @_semantics("tarwin.context.any")
  public mutating func forEachResidentEffectiveClass(_ body: (UInt8) -> Void) {
    cpu.forEachResidentEffectiveClass(body)
  }

  /// Arm the governor-selected platform idle state for the next machine
  /// switch. The value is consumed even when that switch does not enter idle,
  /// so callers arm it only immediately before the transition they govern.
  @_semantics("tarwin.context.any")
  public mutating func armIdleState(_ state: Int?) {
    pendingIdleState = state
  }

  /// Predict this CPU's next idle interval from its completed residencies,
  /// capped by the next already programmed wake. Before the first completed
  /// residency this is exactly the programmed-wake horizon.
  @_semantics("tarwin.context.any")
  public func predictedIdleDuration(now: UInt64, nextWakeAt: UInt64?) -> UInt64 {
    idlePredictor.predictedIdleDuration(now: now, nextWakeAt: nextWakeAt)
  }

  /// Fixed nesting depth of the portable kernel-FP bracket. Eight frames
  /// cover ordinary nested kernel uses plus the bounded interrupt levels that
  /// can interrupt them while keeping every per-CPU architecture frame small
  /// and fixed. Depth is per heart, and therefore per hardware CPU lane.
  @_semantics("tarwin.context.any")
  public static var maximumKernelFloatingPointDepth: Int { 8 }

  /// Active kernel-FP bracket depth on this CPU lane. Diagnostics and the
  /// user-return path can use a nonzero value as proof that user FP state is
  /// not live and user execution must not resume yet.
  @_semantics("tarwin.context.any")
  public var kernelFloatingPointDepth: Int { kernelFPDepth }

  /// Enter a strictly paired kernel-FP bracket. The depth is claimed before
  /// the architecture copy, so an interrupt arriving after that claim uses a
  /// distinct frame; the architecture copy itself excludes interrupts. Nested
  /// entries save the interrupted kernel FP state, while the depth-zero entry
  /// saves the live user state. False means the fixed nesting capacity is
  /// exhausted; the caller must not execute floating-point code. While the
  /// depth is nonzero the lane is a short per-CPU critical section: wake- and
  /// timer-driven selection is deferred to the outermost exit, while operations
  /// that themselves block, retire or donate a thread fail closed rather than
  /// moving queue accounting away from the machine thread still executing here.
  @discardableResult
  @_semantics("tarwin.context.any")
  public mutating func enterKernelFloatingPoint() -> Bool {
    guard kernelFPDepth < Self.maximumKernelFloatingPointDepth, !kernelFPUnitsInFlight
    else { return false }
    let thread = running
    var units = UInt8(0)
    if kernelFPDepth == 0 {
      if thread != 0 { units = cpu.extendedVectorSaveMask(of: thread) ?? 0 }
      // Raised before the frame is claimed and lowered after the units are
      // out, so no bracket nests in between.
      if units != 0 { kernelFPUnitsInFlight = true }
      kernelFPThread = thread
    } else if kernelFPThread != thread {
      return false
    }
    let frame = kernelFPDepth
    kernelFPDepth += 1
    machine.saveUserFPForKernel(thread: thread, depth: frame)
    if units != 0 {
      machine.saveExtendedVectors(thread: thread, mask: units)
      kernelFPUnits = units
      kernelFPUnitsInFlight = false
    }
    return true
  }

  /// Leave one kernel-FP bracket. The frame remains claimed until after the
  /// architecture restore completes, so an interrupting bracket cannot reuse
  /// the frame being restored. The outermost restore makes exact user state
  /// live again before any machine-frame save. If a dispatch was deferred
  /// while kernel FP state occupied this lane, it is performed at this first
  /// safe preemption point. Nil means an unpaired or cross-thread exit; the
  /// bracket state is unchanged and the caller must treat it as a kernel bug.
  @discardableResult
  @_semantics("tarwin.context.any")
  public mutating func leaveKernelFloatingPoint(now: UInt64) -> SchedulerKernelFloatingPointExit? {
    guard kernelFPDepth != 0, kernelFPThread == running else { return nil }
    let frame = kernelFPDepth - 1
    let units = frame == 0 ? kernelFPUnits : 0
    if units != 0 { kernelFPUnitsInFlight = true }
    machine.restoreUserFPForKernel(thread: kernelFPThread, depth: frame)
    // The ordinary state first: loading it may clear what the units hold.
    if units != 0 { machine.restoreExtendedVectors(thread: kernelFPThread, mask: units) }
    kernelFPDepth = frame
    if frame != 0 { return .nested(depth: frame) }
    kernelFPUnits = 0
    kernelFPUnitsInFlight = false
    kernelFPThread = 0
    guard kernelFPDeferredDispatch else { return .completed(steady()) }
    kernelFPDeferredDispatch = false
    return .completed(dispatch(now: now))
  }

  @_semantics("tarwin.context.any")
  private mutating func steady() -> SchedulerSwitch {
    let current = cpu.running
    return current == 0 ? .remainedIdle : .unchanged(thread: current)
  }

  /// Whether this CPU is a hardware thread of an isolated core (§25.8).
  @_semantics("tarwin.context.any")
  public var enforcesCoreIsolation: Bool { cpu.enforcesCoreIsolation }

  /// Publish this CPU's load on a placement board slot (section 12.8).
  @_semantics("tarwin.context.any")
  public mutating func attachPlacementBoard(_ board: SchedulerPlacementBoard, slot: Int) {
    cpu.attachPlacementBoard(board, slot: slot)
  }

  /// Stop publishing on the placement board.
  @_semantics("tarwin.context.any")
  public mutating func detachPlacementBoard() { cpu.detachPlacementBoard() }

  /// Whether `attachIsolatedCore` would accept this queue on a free lane:
  /// it is idle, belongs to no core and is outside any kernel
  /// floating-point bracket.
  @_semantics("tarwin.context.any")
  public var canAttachIsolatedCore: Bool {
    kernelFPDepth == 0 && cpu.canAttachIsolatedCore
  }

  /// Undo `attachIsolatedCore` on a queue that has stayed idle since.
  @_semantics("tarwin.context.any")
  mutating func detachIsolatedCore() { cpu.detachIsolatedCore() }

  /// Join an isolated core as hardware thread `lane` while idle.
  // Invariant: Passes the core to the queue. The caller of this `@unsafe`
  // function vouches that the core outlives the heart and is serialized with
  // it.
  @_semantics("tarwin.context.any")
  @unsafe public mutating func attachIsolatedCore(
    _ core: UnsafeMutablePointer<SchedulerIsolatedCore>, lane: Int
  ) -> Bool {
    guard kernelFPDepth == 0 else { return false }
    return unsafe cpu.attachIsolatedCore(core, lane: lane)
  }

  /// Record the job of a resident thread that is not runnable.
  @discardableResult
  @_semantics("tarwin.context.any")
  public mutating func assignJob(_ id: UInt64, job: UInt64) -> Bool {
    cpu.assignJob(id, job: job)
  }

  /// Job recorded for a resident thread.
  @_semantics("tarwin.context.any")
  public mutating func job(of id: UInt64) -> UInt64? { cpu.job(of: id) }

  /// Stable identity of the CPU this heart schedules.
  @_semantics("tarwin.context.any")
  public var cpuIdentity: UInt64 { cpu.identity }

  @_semantics("tarwin.context.any")
  private mutating func performSwitch(
    from old: UInt64, charging oldCharging: UInt64, to next: UInt64, at now: UInt64
  ) -> SchedulerSwitch {
    if old == next {
      pendingIdleState = nil
      return steady()
    }
    machine.schedulerEvent(
      .contextSwitch(
        cpu: cpu.identity, from: old,
        fromRunnable: old != 0 && cpu.residence(of: old) == .ready,
        to: next, charging: next == 0 ? 0 : cpu.charging, at: now))
    let idleState = pendingIdleState
    pendingIdleState = nil
    if old != 0 {
      machine.endCPUAccounting(executing: old, charging: oldCharging)
      machine.save(thread: old)
      let units = cpu.extendedVectorSaveMask(of: old) ?? 0
      if units != 0 { machine.saveExtendedVectors(thread: old, mask: units) }
    }
    if next == 0 {
      idleEnteredAt = now
      machine.enterIdle(state: idleState)
      return .enteredIdle(from: old)
    }
    if old == 0 {
      if let entered = idleEnteredAt, now >= entered {
        idlePredictor.recordIdleResidency(now - entered)
      }
      idleEnteredAt = nil
    }
    machine.restore(thread: next)
    machine.restoreExtendedVectors(thread: next, mask: cpu.extendedVectorSaveMask(of: next) ?? 0)
    machine.beginCPUAccounting(executing: next, charging: cpu.charging)
    if let wake = cpu.takePendingWake() {
      machine.schedulerMeasure(
        .wakeToRunning(
          cpu: cpu.identity, thread: next, qos: wake.qos, wokenAt: wake.wokenAt, selectedAt: now))
    }
    return old == 0 ? .leftIdle(to: next) : .switched(from: old, to: next)
  }

  /// Run the selection discipline and carry out the resulting machine switch.
  /// Yield and slice-expiry semantics are exactly those of BootstrapCPU.
  @discardableResult
  @_semantics("tarwin.context.any")
  public mutating func dispatch(now: UInt64, yield: Bool = false) -> SchedulerSwitch {
    // Defer before EEVDF selection changes the active accounting subject. The
    // machine still executes the bracket owner, so charging must continue to
    // accrue to that owner until the outermost leave performs this rescan.
    if kernelFPDepth != 0 {
      kernelFPDeferredDispatch = true
      return steady()
    }
    let old = cpu.running
    let oldCharging = cpu.charging
    let next = cpu.select(now: now, yield: yield)
    return performSwitch(from: old, charging: oldCharging, to: next, at: now)
  }

  /// Install the thermal class caps and redispatch immediately. A running
  /// thread whose effective class exhausted or lost its cap is switched out
  /// under the same accounting-save-restore ordering as every other switch.
  /// Inside a kernel floating-point bracket the caps are installed all the
  /// same and the selection waits for the outermost leave, as a wake-up's
  /// does: the caps move no thread's accounting, and a CPU that refused them
  /// would run uncapped for as long as its composer does not ask again
  /// (TS-124). Nil is an invalid policy or a time before the queue's.
  @discardableResult
  @_semantics("tarwin.context.any")
  public mutating func applyThermalThrottlePolicy(
    _ policy: ThermalThrottlePolicy?, now: UInt64
  ) -> SchedulerSwitch? {
    guard cpu.setThermalThrottlePolicy(policy, now: now) else { return nil }
    return dispatch(now: now)
  }

  /// Install the thermal class caps on the run queue without choosing again:
  /// the form for a CPU other than the one this heart runs on, whose
  /// registers only it can switch. True means the caps differ from those
  /// enforced before, so the CPU has to be sent the reschedule interrupt and
  /// `dispatch` there; false means the queue already enforced them and its
  /// window is kept. Nil is an invalid policy or a time before the queue's
  /// (TS-124).
  @_semantics("tarwin.context.any")
  public mutating func stateThermalThrottlePolicy(
    _ policy: ThermalThrottlePolicy?, now: UInt64
  ) -> Bool? {
    let differs = cpu.thermalThrottlePolicy != policy
    guard cpu.setThermalThrottlePolicy(policy, now: now) else { return nil }
    return differs
  }

  /// The thermal class caps this CPU's run queue enforces, nil for none.
  @_semantics("tarwin.context.any")
  public var thermalThrottlePolicy: ThermalThrottlePolicy? { cpu.thermalThrottlePolicy }

  /// Install or clear the job-freeze user-return veto without choosing
  /// again: the form for a CPU other than the one this heart runs on, whose
  /// registers only it can switch. True means the thread exists and carries
  /// the requested state; the caller follows a change with the CPU's
  /// reschedule interrupt, where `dispatch` applies it.
  @discardableResult
  @_semantics("tarwin.context.any")
  public mutating func stateUserReturnStop(_ id: UInt64, stopped: Bool, now: UInt64) -> Bool {
    cpu.setStoppedAtUserReturn(id, stopped: stopped, now: now)
  }

  /// Mark a thread stopped at its user-return boundary and redispatch. The
  /// job/first-entry composer calls this only after its own freeze gate has
  /// committed the stop; the heart then performs the machine switch instead
  /// of letting the thread execute one more user instruction.
  @discardableResult
  @_semantics("tarwin.context.any")
  public mutating func stopAtUserReturn(_ id: UInt64, now: UInt64) -> SchedulerSwitch? {
    guard stateUserReturnStop(id, stopped: true, now: now) else { return nil }
    return dispatch(now: now)
  }

  /// Release a job-freeze user-return stop after the whole job ancestry has
  /// thawed, then redispatch. Releasing never clears a genuine wait state;
  /// it only removes the independent scheduler veto.
  @discardableResult
  @_semantics("tarwin.context.any")
  public mutating func releaseFromUserReturnStop(_ id: UInt64, now: UInt64) -> SchedulerSwitch? {
    guard stateUserReturnStop(id, stopped: false, now: now) else { return nil }
    return dispatch(now: now)
  }

  /// Observational stop state used by the job-freeze composition when it
  /// migrates or tears down a thread.
  @_semantics("tarwin.context.any")
  public mutating func isStoppedAtUserReturn(_ id: UInt64) -> Bool? {
    cpu.isStoppedAtUserReturn(id)
  }

  /// Observational realtime reservation used by SMP admission composition
  /// before replacement or teardown. Zero means no deadline reservation.
  @_semantics("tarwin.context.any")
  public mutating func realtimeReservationPpb(of id: UInt64) -> UInt64? {
    cpu.realtimeReservationPpb(of: id)
  }

  /// Create a suspended thread in the run queue. It cannot dispatch until
  /// wake; creation itself therefore never causes a machine switch.
  @discardableResult
  @_semantics("tarwin.context.any")
  public mutating func create(id: UInt64, qos: UInt8, priority: Int = 0, slice: UInt64 = 3_000_000) -> Bool {
    cpu.create(id: id, qos: qos, priority: priority, slice: slice)
  }

  @discardableResult
  @_semantics("tarwin.context.any")
  public mutating func createDeadline(
    id: UInt64, budget: UInt64, period: UInt64, deadline: UInt64,
    priority: Int = 0, slice: UInt64 = 3_000_000,
    jobUsedPpb: UInt64, jobLimitPpb: UInt64, entitled: Bool,
    clusterCapacityPpb: UInt64 = 1_000_000_000
  ) -> Bool {
    cpu.createDeadline(
      id: id, budget: budget, period: period, deadline: deadline, priority: priority,
      slice: slice, jobUsedPpb: jobUsedPpb, jobLimitPpb: jobLimitPpb, entitled: entitled,
      clusterCapacityPpb: clusterCapacityPpb)
  }

  /// Wake a thread and redispatch. If the woken thread does not win the
  /// selection, the machine state remains with the incumbent.
  /// `owedAt` is the instant the wake-up was owed when that is before `now`,
  /// a timer's deadline for a thread it releases; the section 12.11 measures
  /// count from the earlier of the two.
  @discardableResult
  @_semantics("tarwin.context.any")
  public mutating func wake(
    _ id: UInt64, now: UInt64, owedAt: UInt64 = .max
  ) -> SchedulerSwitch? {
    guard cpu.wake(id, now: now, owedAt: owedAt) else { return nil }
    machine.schedulerEvent(.wakeUp(cpu: cpu.identity, thread: id, at: now))
    return dispatch(now: now)
  }

  /// Block the running thread and redispatch. The outgoing frame is saved
  /// once, after the queue has accounted its execution.
  @discardableResult
  @_semantics("tarwin.context.any")
  public mutating func blockRunning(now: UInt64) -> SchedulerSwitch? {
    guard kernelFPDepth == 0 else { return nil }
    let old = cpu.running
    let oldCharging = cpu.charging
    guard cpu.sleepRunning(now: now) else { return nil }
    let next = cpu.select(now: now)
    return performSwitch(from: old, charging: oldCharging, to: next, at: now)
  }

  /// Block a specific runnable thread. If it was not the incumbent, the queue
  /// state changes without a machine switch; blocking the incumbent dispatches.
  @discardableResult
  @_semantics("tarwin.context.any")
  public mutating func block(_ id: UInt64, now: UInt64) -> SchedulerSwitch? {
    guard kernelFPDepth == 0 else { return nil }
    let old = cpu.running
    let oldCharging = cpu.charging
    guard cpu.sleep(id, now: now) else { return nil }
    guard old == id else { return steady() }
    let next = cpu.select(now: now)
    return performSwitch(from: old, charging: oldCharging, to: next, at: now)
  }

  /// Remove a non-serving thread. Removing the running thread retires its
  /// queue slot before the machine switch; the architecture still receives a
  /// final save so the owning object can drop the frame at its own safe point.
  @discardableResult
  @_semantics("tarwin.context.any")
  public mutating func remove(_ id: UInt64, now: UInt64) -> SchedulerSwitch? {
    guard kernelFPDepth == 0 else { return nil }
    let old = cpu.running
    let oldCharging = cpu.charging
    let wasRunning = old == id
    guard cpu.remove(id, now: now) else { return nil }
    let transition: SchedulerSwitch
    if wasRunning {
      let next = cpu.select(now: now)
      transition = performSwitch(from: old, charging: oldCharging, to: next, at: now)
    } else {
      transition = steady()
    }
    machine.releaseExtendedVectors(thread: id)
    return transition
  }

  /// First donor-side ready thread in dispatcher order, or nil when no
  /// quiesced runnable work can migrate.
  @_semantics("tarwin.context.any")
  public mutating func readyMigrationCandidate(now: UInt64) -> UInt64? {
    cpu.readyMigrationCandidate(now: now)
  }

  /// Visit donor-side ready threads in dispatcher order while `body` keeps
  /// returning true, at most `perClassLimit` of each scheduling class. False
  /// stops the visit; false as the returned value means a candidate's
  /// migration snapshot invariant failed.
  @discardableResult
  @_semantics("tarwin.context.any")
  public mutating func forEachReadyMigrationCandidate(
    now: UInt64, perClassLimit: Int = .max, _ body: (UInt64, BootstrapCPU.Migration) -> Bool
  ) -> Bool {
    cpu.forEachReadyMigrationCandidate(now: now, perClassLimit: perClassLimit, body)
  }

  /// Capture a quiesced thread for migration to another CPU. The migration
  /// itself carries no machine frame; the architecture remains the owner of
  /// frame lifetime and must move or recreate it under its own locks.
  @_semantics("tarwin.context.any")
  public mutating func migrationSnapshot(_ id: UInt64, now: UInt64) -> BootstrapCPU.Migration? {
    cpu.migrationSnapshot(id, now: now)
  }

  @_semantics("tarwin.context.any")
  public mutating func canImportMigration(
    _ migration: BootstrapCPU.Migration, now: UInt64,
    jobUsedPpb: UInt64, jobLimitPpb: UInt64, entitled: Bool,
    clusterCapacityPpb: UInt64 = 1_000_000_000
  ) -> Bool {
    cpu.canImportMigration(
      migration, now: now, jobUsedPpb: jobUsedPpb, jobLimitPpb: jobLimitPpb, entitled: entitled,
      clusterCapacityPpb: clusterCapacityPpb)
  }

  /// Remove exactly the preflighted source queue state. A ready migration is
  /// not running on this CPU, so removal itself never switches the machine.
  @discardableResult
  @_semantics("tarwin.context.any")
  public mutating func exportMigration(_ migration: BootstrapCPU.Migration, now: UInt64) -> Bool {
    cpu.exportMigration(migration, now: now)
  }

  /// Pull one ready thread from a donor into this idle CPU. The architecture
  /// must already have arranged ownership of the thread's machine frame for
  /// the destination; the migration moves only run-queue state. Admission is
  /// preflighted before source export. If a later import unexpectedly fails,
  /// the same snapshot is reimported into the donor before reporting failure.
  @discardableResult
  @_semantics("tarwin.context.any")
  public mutating func pullReadyMigration(
    from source: inout SchedulerHeart, now: UInt64,
    jobUsedPpb: UInt64, jobLimitPpb: UInt64, entitled: Bool
  ) -> SchedulerSwitch? {
    guard cpu.running == 0, let id = source.readyMigrationCandidate(now: now),
      let migration = source.migrationSnapshot(id, now: now),
      canImportMigration(
        migration, now: now, jobUsedPpb: jobUsedPpb, jobLimitPpb: jobLimitPpb,
        entitled: entitled),
      source.exportMigration(migration, now: now)
    else { return nil }
    if let transition = importMigration(
      migration, now: now, jobUsedPpb: jobUsedPpb, jobLimitPpb: jobLimitPpb, entitled: entitled,
      arrivingFrom: source.cpuIdentity)
    {
      return transition
    }
    _ = source.importMigration(
      migration, now: now, jobUsedPpb: jobUsedPpb, jobLimitPpb: jobLimitPpb, entitled: entitled)
    return nil
  }

  /// Idle-CPU pull that keeps the cluster-wide deadline ledger of section
  /// 12.3 consistent with the run-queue transfer. The ledger move is
  /// preflighted before the source queue is disturbed; under the composition
  /// lock the post-import move then cannot fail. A thread without a deadline
  /// reservation costs no ledger operation. When the destination cluster
  /// cannot hold the reservation nothing migrates and neither the source
  /// queue nor the ledger changes.
  @discardableResult
  @_semantics("tarwin.context.any")
  public mutating func pullReadyMigration(
    from source: inout SchedulerHeart, now: UInt64,
    jobUsedPpb: UInt64, jobLimitPpb: UInt64, entitled: Bool,
    ledger: inout DeadlineClusterLedger, sourceCluster: UInt32, destinationCluster: UInt32
  ) -> SchedulerSwitch? {
    let destinationCapacity = ledger.capacityPpb(of: destinationCluster) ?? 0
    let sourceCapacity = ledger.capacityPpb(of: sourceCluster) ?? 0
    guard cpu.running == 0, let id = source.readyMigrationCandidate(now: now),
      let migration = source.migrationSnapshot(id, now: now),
      canImportMigration(
        migration, now: now, jobUsedPpb: jobUsedPpb, jobLimitPpb: jobLimitPpb,
        entitled: entitled, clusterCapacityPpb: destinationCapacity)
    else { return nil }
    let reservation = migration.realtimeReservationPpb
    guard reservation == 0
      || ledger.canMove(reservation, from: sourceCluster, to: destinationCluster)
    else { return nil }
    guard source.exportMigration(migration, now: now) else { return nil }
    guard let transition = importMigration(
      migration, now: now, jobUsedPpb: jobUsedPpb, jobLimitPpb: jobLimitPpb, entitled: entitled,
      clusterCapacityPpb: destinationCapacity, arrivingFrom: source.cpuIdentity)
    else {
      _ = source.importMigration(
        migration, now: now, jobUsedPpb: jobUsedPpb, jobLimitPpb: jobLimitPpb, entitled: entitled,
        clusterCapacityPpb: sourceCapacity)
      return nil
    }
    if reservation != 0 {
      _ = ledger.move(reservation, from: sourceCluster, to: destinationCluster)
    }
    return transition
  }

  /// Import a preflighted migration and dispatch when it is runnable. The
  /// destination machine switch follows the same accounting-then-save-then-
  /// restore order as every other scheduler transition.
  @discardableResult
  @_semantics("tarwin.context.any")
  public mutating func importMigration(
    _ migration: BootstrapCPU.Migration, now: UInt64,
    jobUsedPpb: UInt64, jobLimitPpb: UInt64, entitled: Bool,
    clusterCapacityPpb: UInt64 = 1_000_000_000,
    arrivingFrom sourceCPU: UInt64? = nil
  ) -> SchedulerSwitch? {
    guard cpu.importMigration(
      migration, now: now, jobUsedPpb: jobUsedPpb, jobLimitPpb: jobLimitPpb, entitled: entitled,
      clusterCapacityPpb: clusterCapacityPpb)
    else { return nil }
    // A rollback into the donor passes no origin: nothing migrated.
    if let sourceCPU {
      machine.schedulerEvent(
        .migration(thread: migration.thread, from: sourceCPU, to: cpu.identity, at: now))
    }
    guard migration.isReady else { return steady() }
    return dispatch(now: now)
  }

  /// Park the running receiver and switch to the next runnable thread.
  @_semantics("tarwin.context.any")
  public mutating func waitForService(
    _ service: UInt64, now: UInt64
  ) -> (receiver: BootstrapCPU.Receiver, transition: SchedulerSwitch)? {
    guard kernelFPDepth == 0 else { return nil }
    let old = cpu.running
    let oldCharging = cpu.charging
    guard let receiver = cpu.waitForService(service, now: now) else { return nil }
    let next = cpu.select(now: now)
    return (receiver, performSwitch(from: old, charging: oldCharging, to: next, at: now))
  }

  /// Withdraw a pending receive and schedule the newly runnable thread.
  @discardableResult
  @_semantics("tarwin.context.any")
  public mutating func withdraw(
    _ receiver: BootstrapCPU.Receiver, now: UInt64
  ) -> SchedulerSwitch? {
    guard cpu.withdraw(receiver, now: now) else { return nil }
    return dispatch(now: now)
  }

  /// Publish a synchronous call and directly switch to its waiting receiver.
  /// The caller's scheduling context remains responsible for service time.
  @_semantics("tarwin.context.any")
  public mutating func call(
    _ service: UInt64, waiting receiver: BootstrapCPU.Receiver, now: UInt64,
    deliver: () -> Bool
  ) -> BootstrapCPU.Donation? {
    guard kernelFPDepth == 0 else { return nil }
    let old = cpu.running
    let oldCharging = cpu.charging
    guard let loan = cpu.call(service, waiting: receiver, now: now, deliver: deliver) else {
      return nil
    }
    // On an isolated core the executing job just changed with the loan, so
    // the sibling rule is applied again before the machine switch.
    let next = cpu.enforcesCoreIsolation ? cpu.select(now: now) : cpu.running
    _ = performSwitch(from: old, charging: oldCharging, to: next, at: now)
    return loan
  }

  /// Deliver a reply and return directly to the caller's saved context.
  @discardableResult
  @_semantics("tarwin.context.any")
  public mutating func reply(
    _ loan: BootstrapCPU.Donation, now: UInt64, deliver: () -> Bool
  ) -> Bool {
    guard kernelFPDepth == 0 else { return false }
    let old = cpu.running
    let oldCharging = cpu.charging
    guard cpu.reply(loan, now: now, deliver: deliver) else { return false }
    // On an isolated core the executing job just changed with the loan, so
    // the sibling rule is applied again before the machine switch.
    let next = cpu.enforcesCoreIsolation ? cpu.select(now: now) : cpu.running
    _ = performSwitch(from: old, charging: oldCharging, to: next, at: now)
    return true
  }

  /// Deliver a reply, return directly to the caller's saved context and
  /// leave the server thread parked as a receiver of the service it served.
  @_semantics("tarwin.context.any")
  public mutating func replyAndWait(
    _ loan: BootstrapCPU.Donation, now: UInt64, deliver: () -> Bool
  ) -> BootstrapCPU.ReplyWait {
    guard kernelFPDepth == 0 else { return .failed }
    let old = cpu.running
    let oldCharging = cpu.charging
    let ended = cpu.replyAndWait(loan, now: now, deliver: deliver)
    if case .failed = ended { return .failed }
    // As in `reply`: the executing job just changed with the loan.
    let next = cpu.enforcesCoreIsolation ? cpu.select(now: now) : cpu.running
    _ = performSwitch(from: old, charging: oldCharging, to: next, at: now)
    return ended
  }

  /// Revoke a loan; a blocked receiver returns the now-runnable caller.
  @discardableResult
  @_semantics("tarwin.context.any")
  public mutating func revoke(_ loan: BootstrapCPU.Donation, now: UInt64) -> Bool {
    guard kernelFPDepth == 0 else { return false }
    let old = cpu.running
    let oldCharging = cpu.charging
    guard cpu.revoke(loan, now: now) else { return false }
    let next = cpu.select(now: now)
    _ = performSwitch(from: old, charging: oldCharging, to: next, at: now)
    return true
  }

  /// Apply an inherited class and immediately reconsider the running thread.
  @_semantics("tarwin.context.any")
  public mutating func propagateQoS(_ id: UInt64, to inherited: UInt8?, now: UInt64) -> Bool {
    guard cpu.propagateQoS(id, to: inherited, now: now) else { return false }
    _ = dispatch(now: now)
    return true
  }

  /// `propagateQoS` without the selection: the thread's class is changed in
  /// the run queue and the running thread stays. For a composition that
  /// cannot switch where it stands (it holds another lock, or changes
  /// another processor's queue) and has the processor select afterwards.
  @_semantics("tarwin.context.any")
  public mutating func inheritClass(_ id: UInt64, _ inherited: UInt8?, now: UInt64) -> Bool {
    cpu.propagateQoS(id, to: inherited, now: now)
  }

  /// `inheritClass`, also reporting whether the thread's effective class
  /// changed. Frequency evidence needs that distinction because inherited
  /// state below the thread's own class is exact wait state but does not
  /// change the class the frequency governor observes.
  @_semantics("tarwin.context.any")
  public mutating func inheritClassReportingEffectiveChange(
    _ id: UInt64, _ inherited: UInt8?, now: UInt64
  ) -> (applied: Bool, effectiveChanged: Bool) {
    cpu.propagateQoSReportingEffectiveChange(id, to: inherited, now: now)
  }

  /// `withdraw` without the selection: the receiver is runnable again and
  /// the running thread stays, for the same compositions as `inheritClass`.
  @_semantics("tarwin.context.any")
  public mutating func makeReceiverReady(_ receiver: BootstrapCPU.Receiver, now: UInt64) -> Bool {
    cpu.withdraw(receiver, now: now)
  }

  /// The class a resident thread was given by its owner.
  @_semantics("tarwin.context.any")
  public mutating func ownClass(of id: UInt64) -> UInt8? { cpu.ownClass(of: id) }

  /// The effective class of one resident thread, including deadline budget
  /// state, wait donation and work-interval boost state.
  @_semantics("tarwin.context.any")
  public mutating func effectiveClass(of id: UInt64, now: UInt64) -> UInt8? {
    cpu.effectiveClass(of: id, now: now)
  }

  /// Zero-execution origin for the first cluster frequency window.
  @_semantics("tarwin.context.any")
  public func initialUtilizationSample() -> SchedulerCPUUtilizationSample {
    cpu.initialUtilizationSample()
  }

  /// Snapshot this CPU's cumulative scheduler-attributed execution for the
  /// cluster frequency composer. This forwarding point keeps the accounting
  /// barrier inside the same queue lock as dispatch while preserving the
  /// machine switch's ownership of architectural overhead.
  @_semantics("tarwin.context.any")
  public mutating func utilizationSample(now: UInt64) -> SchedulerCPUUtilizationSample? {
    cpu.utilizationSample(now: now)
  }

  @discardableResult
  @_semantics("tarwin.context.any")
  public mutating func serviceTime(_ id: UInt64, now: UInt64) -> UInt64? {
    cpu.serviceTime(id, now: now)
  }

  /// Forward a lazy extended-vector first-use trap for the architectural
  /// thread live on this CPU. The architecture performs the hardware enable;
  /// the scheduler records the permanent per-thread switch-mask bit so exact
  /// migration can carry it. No redispatch is needed: the mask does not
  /// change scheduling precedence.
  @_semantics("tarwin.context.any")
  public mutating func noteExtendedVectorFirstUse(
    _ unit: ExtendedVectorUnit, thread: UInt64, now: UInt64
  ) -> Bool? {
    cpu.noteExtendedVectorFirstUse(unit, thread: thread, now: now)
  }

  /// A lazy unit's first-use trap, taken from user code of the thread
  /// executing on this CPU (section 12.10 rule 3). The machine enables the
  /// unit first and the mask gains it only when the machine did, so the
  /// mask never names a unit whose state has nowhere to be saved. From then
  /// on every switch away from the thread saves the unit and every switch
  /// to it restores it, on whichever CPU.
  @_semantics("tarwin.context.any")
  public mutating func extendedVectorFirstUse(
    _ unit: ExtendedVectorUnit, thread: UInt64, now: UInt64
  ) -> SchedulerExtendedVectorTrap {
    guard thread != 0, kernelFPDepth == 0, cpu.running == thread,
      let mask = cpu.extendedVectorSaveMask(of: thread)
    else { return .notRunning }
    if mask & unit.bit != 0 { return .alreadyEnabled }
    guard machine.enableExtendedVector(unit, thread: thread, mask: mask | unit.bit)
    else { return .refused }
    return cpu.noteExtendedVectorFirstUse(unit, thread: thread, now: now) == true
      ? .enabled : .notRunning
  }

  /// Current lazy SVE/SME/AMX switch mask of a resident thread.
  @_semantics("tarwin.context.any")
  public mutating func extendedVectorSaveMask(of id: UInt64) -> UInt8? {
    cpu.extendedVectorSaveMask(of: id)
  }

  @_semantics("tarwin.context.any")
  public mutating func canReclassify(_ id: UInt64, qos: UInt8, now: UInt64) -> Bool {
    cpu.canReclassify(id, qos: qos, now: now)
  }

  /// Preflight and commit must share the scheduler lock and timestamp.
  @_semantics("tarwin.context.any")
  public mutating func canReclassifyDeadline(
    _ id: UInt64, budget: UInt64, period: UInt64, deadline: UInt64, now: UInt64,
    jobUsedPpb: UInt64, jobLimitPpb: UInt64, entitled: Bool,
    clusterCapacityPpb: UInt64 = 1_000_000_000
  ) -> Bool {
    cpu.canReclassifyDeadline(
      id, budget: budget, period: period, deadline: deadline, now: now,
      jobUsedPpb: jobUsedPpb, jobLimitPpb: jobLimitPpb, entitled: entitled,
      clusterCapacityPpb: clusterCapacityPpb)
  }

  /// Install or clear this thread's independent work-interval miss boost
  /// without choosing on this processor. SMP composition uses this form for
  /// a heart whose registers only that processor may switch; the caller
  /// notifies that processor, or settles locally when this is its own heart.
  @discardableResult
  @_semantics("tarwin.context.any")
  public mutating func stateWorkIntervalBoost(_ id: UInt64, enabled: Bool, now: UInt64) -> Bool {
    cpu.propagateWorkIntervalBoost(id, enabled: enabled, now: now)
  }

  /// Install or clear this thread's independent work-interval miss boost and
  /// immediately reconsider the incumbent. A boost that waits for the next
  /// timer or wake cannot meet the interval it was meant to rescue. This is
  /// the local-processor form; never use it through another processor's heart.
  @discardableResult
  @_semantics("tarwin.context.any")
  public mutating func propagateWorkIntervalBoost(_ id: UInt64, enabled: Bool, now: UInt64) -> Bool {
    guard stateWorkIntervalBoost(id, enabled: enabled, now: now) else { return false }
    _ = dispatch(now: now)
    return true
  }

  /// Mutate the queue without switching. After committing related policy
  /// metadata, the caller must dispatch before releasing the scheduler lock.
  @discardableResult
  @_semantics("tarwin.context.any")
  public mutating func reclassify(_ id: UInt64, qos: UInt8, now: UInt64) -> Bool {
    cpu.reclassify(id, qos: qos, now: now)
  }

  /// Change a live thread's relative priority and requested slice without
  /// switching. The caller dispatches after any related policy metadata is
  /// committed, before releasing the scheduler lock.
  @discardableResult
  @_semantics("tarwin.context.any")
  public mutating func setPriorityAndSlice(
    _ id: UInt64, priority: Int, slice: UInt64, now: UInt64
  ) -> Bool {
    cpu.setPriorityAndSlice(id, priority: priority, slice: slice, now: now)
  }

  /// Preflight under the same scheduler lock and timestamp as the commit.
  @_semantics("tarwin.context.any")
  public mutating func canSetPriorityAndSlice(
    _ id: UInt64, priority: Int, slice: UInt64, now: UInt64
  ) -> Bool {
    cpu.canSetPriorityAndSlice(id, priority: priority, slice: slice, now: now)
  }

  /// Mutate the reservation without switching; dispatch after committing
  /// related policy metadata and before releasing the scheduler lock.
  @discardableResult
  @_semantics("tarwin.context.any")
  public mutating func reclassifyDeadline(
    _ id: UInt64, budget: UInt64, period: UInt64, deadline: UInt64, now: UInt64,
    jobUsedPpb: UInt64, jobLimitPpb: UInt64, entitled: Bool,
    clusterCapacityPpb: UInt64 = 1_000_000_000
  ) -> Bool {
    cpu.reclassifyDeadline(
      id, budget: budget, period: period, deadline: deadline, now: now,
      jobUsedPpb: jobUsedPpb, jobLimitPpb: jobLimitPpb, entitled: entitled,
      clusterCapacityPpb: clusterCapacityPpb)
  }

  @_semantics("tarwin.context.any")
  public mutating func nextSliceEnd(now: UInt64) -> UInt64? {
    cpu.nextSliceEnd(now: now)
  }
}
