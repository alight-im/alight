/// Architecture boundary for the run queue. The scheduler never knows the
/// layout of a machine frame; the architecture owns saving the outgoing
/// thread, restoring the incoming thread and entering the idle context.
/// Implementations must make the FP/vector part of every user frame eager,
/// apply their lazy extended-unit mask inside save/restore, and implement the
/// kernel-FP bracket without letting kernel register use leak into user state.
public protocol SchedulerMachine {
  /// Save the complete machine context of a thread that was dispatched on
  /// this CPU. The thread is never destroyed by this call.
  mutating func save(thread: UInt64)
  /// Restore the complete machine context of a thread selected for this CPU.
  mutating func restore(thread: UInt64)
  /// Enter a strictly paired @KernelFloatingPoint bracket for the thread whose
  /// user frame is live on this CPU. Implementations own nesting/interruption
  /// reentrancy and per-CPU save storage; thread zero is the idle context.
  mutating func saveUserFPForKernel(thread: UInt64)
  /// Leave the paired @KernelFloatingPoint bracket and restore the exact user
  /// FP/vector state owned by the same thread before user execution resumes.
  mutating func restoreUserFPForKernel(thread: UInt64)
  /// Enter the architecture's idle context. No user frame is loaded for the
  /// idle context and no user frame is saved into it.
  mutating func enterIdle()
  /// Enter idle in the platform state selected by the scheduler's idle
  /// governor. `nil` means no governor-selected state is available; the
  /// architecture uses its shallowest compatible wait. Implementations that
  /// predate idle-state selection use the default forwarding implementation.
  mutating func enterIdle(state: Int?)
  /// Close the outgoing thread's CPU-time accounting run immediately before
  /// its machine frame is saved. `executing` is the architectural thread whose
  /// frame was live; `charging` is the thread that owns the scheduling context
  /// and therefore receives donated synchronous-IPC service. They differ only
  /// while executing a donated server context. This hook is part of the
  /// machine switch, not a later observer notification: implementations must
  /// forward it to the CPU-time owner at this exact boundary.
  mutating func endCPUAccounting(executing: UInt64, charging: UInt64)
  /// Open the incoming thread's CPU-time accounting run immediately after its
  /// machine frame is restored, using the same executing/charging distinction
  /// as the matching end hook. Idle enters no accounting run.
  mutating func beginCPUAccounting(executing: UInt64, charging: UInt64)
}

extension SchedulerMachine {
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

/// Serialize one CPU's run queue with its architecture switch. This type is
/// deliberately small: all policy remains in BootstrapCPU, while the switch
/// side effects are impossible to reorder or omit. A dispatching operation
/// accounts time in the queue first, then saves the old frame, then restores
/// the new frame or enters idle. That is the only ordering exposed here.
public struct SchedulerHeart<Machine: SchedulerMachine>: ~Copyable {
  public private(set) var cpu: BootstrapCPU
  public var machine: Machine
  private var pendingIdleState: Int?

  public init(now: UInt64, identity: UInt64, machine: Machine) {
    cpu = BootstrapCPU(now: now, identity: identity)
    self.machine = machine
  }

  public var running: UInt64 {
    mutating get { cpu.running }
  }

  /// Effective class of the scheduling context currently executing on this
  /// CPU. Frequency composition uses only running contexts; resident sleepers
  /// must not raise the cluster's QoS boost before they win a wake dispatch.
  public mutating func runningEffectiveClass(now: UInt64) -> UInt8? {
    cpu.runningEffectiveClass(now: now)
  }

  /// Instantaneous runnable count for SMP load ordering. This is a balancing
  /// tiebreak, not a utilization estimate.
  public var runnableLoad: UInt32 {
    mutating get { cpu.runnableLoad }
  }

  /// Observational thread residence used by the SMP composition to find the
  /// queue that currently owns a sleeping or suspended thread.
  public mutating func residence(of id: UInt64) -> SchedulerThreadResidence {
    cpu.residence(of: id)
  }

  /// Visit every occupied thread slot once for SMP observations that must
  /// scan one CPU without probing every possible member individually. The
  /// closure does not outlive the queue lock and is not a mutable snapshot.
  public func forEachOccupiedSlot(_ body: (UInt64) -> Void) {
    cpu.forEachOccupiedSlot(body)
  }

  /// Observational resident-class mix used by the idle governor. The closure
  /// does not outlive the queue lock and is not a mutable snapshot.
  public mutating func forEachResidentEffectiveClass(_ body: (UInt8) -> Void) {
    cpu.forEachResidentEffectiveClass(body)
  }

  /// Arm the governor-selected platform idle state for the next machine
  /// switch. The value is consumed even when that switch does not enter idle,
  /// so callers arm it only immediately before the transition they govern.
  public mutating func armIdleState(_ state: Int?) {
    pendingIdleState = state
  }

  /// Strictly paired kernel-FP brackets used by code marked
  /// @KernelFloatingPoint. The scheduler supplies the thread whose user frame
  /// is live; the architecture owns nesting, interrupted-kernel reentrancy and
  /// the actual register save area. These forwarders deliberately carry no
  /// depth counter of their own: duplicating that state here could disagree
  /// with the architecture's per-CPU truth.
  public mutating func enterKernelFloatingPoint() {
    machine.saveUserFPForKernel(thread: running)
  }

  public mutating func leaveKernelFloatingPoint() {
    machine.restoreUserFPForKernel(thread: running)
  }

  private mutating func steady() -> SchedulerSwitch {
    let current = cpu.running
    return current == 0 ? .remainedIdle : .unchanged(thread: current)
  }

  private mutating func performSwitch(
    from old: UInt64, charging oldCharging: UInt64, to next: UInt64
  ) -> SchedulerSwitch {
    let idleState = pendingIdleState
    pendingIdleState = nil
    if old == next { return steady() }
    if old != 0 {
      machine.endCPUAccounting(executing: old, charging: oldCharging)
      machine.save(thread: old)
    }
    if next == 0 {
      machine.enterIdle(state: idleState)
      return .enteredIdle(from: old)
    }
    machine.restore(thread: next)
    machine.beginCPUAccounting(executing: next, charging: cpu.charging)
    return old == 0 ? .leftIdle(to: next) : .switched(from: old, to: next)
  }

  /// Run the selection discipline and carry out the resulting machine switch.
  /// Yield and slice-expiry semantics are exactly those of BootstrapCPU.
  @discardableResult
  public mutating func dispatch(now: UInt64, yield: Bool = false) -> SchedulerSwitch {
    let old = cpu.running
    let oldCharging = cpu.charging
    let next = cpu.select(now: now, yield: yield)
    return performSwitch(from: old, charging: oldCharging, to: next)
  }

  /// Install the thermal class caps and redispatch immediately. A running
  /// thread whose effective class exhausted or lost its cap is switched out
  /// under the same accounting-save-restore ordering as every other switch.
  @discardableResult
  public mutating func applyThermalThrottlePolicy(
    _ policy: ThermalThrottlePolicy?, now: UInt64
  ) -> SchedulerSwitch? {
    let old = cpu.running
    let oldCharging = cpu.charging
    guard cpu.setThermalThrottlePolicy(policy, now: now) else { return nil }
    let next = cpu.select(now: now)
    return performSwitch(from: old, charging: oldCharging, to: next)
  }

  /// Mark a thread stopped at its user-return boundary and redispatch. The
  /// job/first-entry composer calls this only after its own freeze gate has
  /// committed the stop; the heart then performs the machine switch instead
  /// of letting the thread execute one more user instruction.
  @discardableResult
  public mutating func stopAtUserReturn(_ id: UInt64, now: UInt64) -> SchedulerSwitch? {
    guard cpu.setStoppedAtUserReturn(id, stopped: true, now: now) else { return nil }
    return dispatch(now: now)
  }

  /// Release a job-freeze user-return stop after the whole job ancestry has
  /// thawed, then redispatch. Releasing never clears a genuine wait state;
  /// it only removes the independent scheduler veto.
  @discardableResult
  public mutating func releaseFromUserReturnStop(_ id: UInt64, now: UInt64) -> SchedulerSwitch? {
    guard cpu.setStoppedAtUserReturn(id, stopped: false, now: now) else { return nil }
    return dispatch(now: now)
  }

  /// Observational stop state used by the job-freeze composition when it
  /// migrates or tears down a thread.
  public mutating func isStoppedAtUserReturn(_ id: UInt64) -> Bool? {
    cpu.isStoppedAtUserReturn(id)
  }

  /// Observational realtime reservation used by SMP admission composition
  /// before replacement or teardown. Zero means no deadline reservation.
  public mutating func realtimeReservationPpb(of id: UInt64) -> UInt64? {
    cpu.realtimeReservationPpb(of: id)
  }

  /// Create a suspended thread in the run queue. It cannot dispatch until
  /// wake; creation itself therefore never causes a machine switch.
  @discardableResult
  public mutating func create(id: UInt64, qos: UInt8, priority: Int = 0, slice: UInt64 = 3_000_000) -> Bool {
    cpu.create(id: id, qos: qos, priority: priority, slice: slice)
  }

  @discardableResult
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
  @discardableResult
  public mutating func wake(_ id: UInt64, now: UInt64) -> SchedulerSwitch? {
    guard cpu.wake(id, now: now) else { return nil }
    return dispatch(now: now)
  }

  /// Block the running thread and redispatch. The outgoing frame is saved
  /// once, after the queue has accounted its execution.
  @discardableResult
  public mutating func blockRunning(now: UInt64) -> SchedulerSwitch? {
    let old = cpu.running
    let oldCharging = cpu.charging
    guard cpu.sleepRunning(now: now) else { return nil }
    let next = cpu.select(now: now)
    return performSwitch(from: old, charging: oldCharging, to: next)
  }

  /// Block a specific runnable thread. If it was not the incumbent, the queue
  /// state changes without a machine switch; blocking the incumbent dispatches.
  @discardableResult
  public mutating func block(_ id: UInt64, now: UInt64) -> SchedulerSwitch? {
    let old = cpu.running
    let oldCharging = cpu.charging
    guard cpu.sleep(id, now: now) else { return nil }
    guard old == id else { return steady() }
    let next = cpu.select(now: now)
    return performSwitch(from: old, charging: oldCharging, to: next)
  }

  /// Remove a non-serving thread. Removing the running thread retires its
  /// queue slot before the machine switch; the architecture still receives a
  /// final save so the owning object can drop the frame at its own safe point.
  @discardableResult
  public mutating func remove(_ id: UInt64, now: UInt64) -> SchedulerSwitch? {
    let old = cpu.running
    let oldCharging = cpu.charging
    let wasRunning = old == id
    guard cpu.remove(id, now: now) else { return nil }
    guard wasRunning else { return steady() }
    let next = cpu.select(now: now)
    return performSwitch(from: old, charging: oldCharging, to: next)
  }

  /// First donor-side ready thread in dispatcher order, or nil when no
  /// quiesced runnable work can migrate.
  public mutating func readyMigrationCandidate(now: UInt64) -> UInt64? {
    cpu.readyMigrationCandidate(now: now)
  }

  /// Visit every donor-side ready thread in dispatcher order while `body`
  /// keeps returning true. False stops the visit; false as the returned value
  /// means a candidate's migration snapshot invariant failed.
  @discardableResult
  public mutating func forEachReadyMigrationCandidate(
    now: UInt64, _ body: (UInt64, BootstrapCPU.Migration) -> Bool
  ) -> Bool {
    cpu.forEachReadyMigrationCandidate(now: now, body)
  }

  /// Capture a quiesced thread for migration to another CPU. The migration
  /// itself carries no machine frame; the architecture remains the owner of
  /// frame lifetime and must move or recreate it under its own locks.
  public mutating func migrationSnapshot(_ id: UInt64, now: UInt64) -> BootstrapCPU.Migration? {
    cpu.migrationSnapshot(id, now: now)
  }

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
  public mutating func exportMigration(_ migration: BootstrapCPU.Migration, now: UInt64) -> Bool {
    cpu.exportMigration(migration, now: now)
  }

  /// Pull one ready thread from a donor into this idle CPU. The architecture
  /// must already have arranged ownership of the thread's machine frame for
  /// the destination; the migration moves only run-queue state. Admission is
  /// preflighted before source export. If a later import unexpectedly fails,
  /// the same snapshot is reimported into the donor before reporting failure.
  @discardableResult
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
      migration, now: now, jobUsedPpb: jobUsedPpb, jobLimitPpb: jobLimitPpb, entitled: entitled)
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
      clusterCapacityPpb: destinationCapacity)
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
  public mutating func importMigration(
    _ migration: BootstrapCPU.Migration, now: UInt64,
    jobUsedPpb: UInt64, jobLimitPpb: UInt64, entitled: Bool,
    clusterCapacityPpb: UInt64 = 1_000_000_000
  ) -> SchedulerSwitch? {
    guard cpu.importMigration(
      migration, now: now, jobUsedPpb: jobUsedPpb, jobLimitPpb: jobLimitPpb, entitled: entitled,
      clusterCapacityPpb: clusterCapacityPpb)
    else { return nil }
    guard migration.isReady else { return steady() }
    return dispatch(now: now)
  }

  /// Park the running receiver and switch to the next runnable thread.
  public mutating func waitForService(
    _ service: UInt64, now: UInt64
  ) -> (receiver: BootstrapCPU.Receiver, transition: SchedulerSwitch)? {
    let old = cpu.running
    let oldCharging = cpu.charging
    guard let receiver = cpu.waitForService(service, now: now) else { return nil }
    let next = cpu.select(now: now)
    return (receiver, performSwitch(from: old, charging: oldCharging, to: next))
  }

  /// Withdraw a pending receive and schedule the newly runnable thread.
  @discardableResult
  public mutating func withdraw(
    _ receiver: BootstrapCPU.Receiver, now: UInt64
  ) -> SchedulerSwitch? {
    guard cpu.withdraw(receiver, now: now) else { return nil }
    return dispatch(now: now)
  }

  /// Publish a synchronous call and directly switch to its waiting receiver.
  /// The caller's scheduling context remains responsible for service time.
  public mutating func call(
    _ service: UInt64, waiting receiver: BootstrapCPU.Receiver, now: UInt64,
    deliver: () -> Bool
  ) -> BootstrapCPU.Donation? {
    let old = cpu.running
    let oldCharging = cpu.charging
    guard let loan = cpu.call(service, waiting: receiver, now: now, deliver: deliver) else {
      return nil
    }
    _ = performSwitch(from: old, charging: oldCharging, to: cpu.running)
    return loan
  }

  /// Deliver a reply and return directly to the caller's saved context.
  @discardableResult
  public mutating func reply(
    _ loan: BootstrapCPU.Donation, now: UInt64, deliver: () -> Bool
  ) -> Bool {
    let old = cpu.running
    let oldCharging = cpu.charging
    guard cpu.reply(loan, now: now, deliver: deliver) else { return false }
    _ = performSwitch(from: old, charging: oldCharging, to: cpu.running)
    return true
  }

  /// Revoke a loan; a blocked receiver returns the now-runnable caller.
  @discardableResult
  public mutating func revoke(_ loan: BootstrapCPU.Donation, now: UInt64) -> Bool {
    let old = cpu.running
    let oldCharging = cpu.charging
    guard cpu.revoke(loan, now: now) else { return false }
    let next = cpu.select(now: now)
    _ = performSwitch(from: old, charging: oldCharging, to: next)
    return true
  }

  /// Apply an inherited class and immediately reconsider the running thread.
  public mutating func propagateQoS(_ id: UInt64, to inherited: UInt8?, now: UInt64) -> Bool {
    guard cpu.propagateQoS(id, to: inherited, now: now) else { return false }
    _ = dispatch(now: now)
    return true
  }

  /// Zero-execution origin for the first cluster frequency window.
  public func initialUtilizationSample() -> SchedulerCPUUtilizationSample {
    cpu.initialUtilizationSample()
  }

  /// Snapshot this CPU's cumulative scheduler-attributed execution for the
  /// cluster frequency composer. This forwarding point keeps the accounting
  /// barrier inside the same queue lock as dispatch while preserving the
  /// machine switch's ownership of architectural overhead.
  public mutating func utilizationSample(now: UInt64) -> SchedulerCPUUtilizationSample? {
    cpu.utilizationSample(now: now)
  }

  @discardableResult
  public mutating func serviceTime(_ id: UInt64, now: UInt64) -> UInt64? {
    cpu.serviceTime(id, now: now)
  }

  /// Forward a lazy extended-vector first-use trap for the architectural
  /// thread live on this CPU. The architecture performs the hardware enable;
  /// the scheduler records the permanent per-thread switch-mask bit so exact
  /// migration can carry it. No redispatch is needed: the mask does not
  /// change scheduling precedence.
  public mutating func noteExtendedVectorFirstUse(
    _ unit: ExtendedVectorUnit, thread: UInt64, now: UInt64
  ) -> Bool? {
    cpu.noteExtendedVectorFirstUse(unit, thread: thread, now: now)
  }

  /// Current lazy SVE/SME/AMX switch mask of a resident thread.
  public mutating func extendedVectorSaveMask(of id: UInt64) -> UInt8? {
    cpu.extendedVectorSaveMask(of: id)
  }

  public mutating func canReclassify(_ id: UInt64, qos: UInt8, now: UInt64) -> Bool {
    cpu.canReclassify(id, qos: qos, now: now)
  }

  /// Preflight and commit must share the scheduler lock and timestamp.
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

  /// Install or clear this thread's independent work-interval miss boost and
  /// immediately reconsider the incumbent. A boost that waits for the next
  /// timer or wake cannot meet the interval it was meant to rescue.
  @discardableResult
  public mutating func propagateWorkIntervalBoost(_ id: UInt64, enabled: Bool, now: UInt64) -> Bool {
    guard cpu.propagateWorkIntervalBoost(id, enabled: enabled, now: now) else { return false }
    _ = dispatch(now: now)
    return true
  }

  /// Mutate the queue without switching. After committing related policy
  /// metadata, the caller must dispatch before releasing the scheduler lock.
  @discardableResult
  public mutating func reclassify(_ id: UInt64, qos: UInt8, now: UInt64) -> Bool {
    cpu.reclassify(id, qos: qos, now: now)
  }

  /// Mutate the reservation without switching; dispatch after committing
  /// related policy metadata and before releasing the scheduler lock.
  @discardableResult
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

  public mutating func nextSliceEnd(now: UInt64) -> UInt64? {
    cpu.nextSliceEnd(now: now)
  }
}
