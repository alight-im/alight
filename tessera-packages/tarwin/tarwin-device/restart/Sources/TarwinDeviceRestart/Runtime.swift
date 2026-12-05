import TarwinDevice

/// One serialized output batch of the restart runtime. `effects` remain in
/// the causal order produced by the center; `timerUpdate` is the exact timer
/// ownership change implied by those same effects. `firedTimers` is evidence
/// of which live tokens a tick consumed, so the shell can reconcile its timer
/// source without guessing whether an event was stale.
public struct DriverRestartRuntimeBatch: Equatable {
  public var effects: [DriverRestartEffect] = []
  public var timerUpdate = DriverRestartTimerUpdate()
  public var firedTimers: [DriverRestartTimer] = []

  public init() {}

  public var isEmpty: Bool {
    effects.isEmpty && timerUpdate.scheduled.isEmpty
      && timerUpdate.cancelledNodes.isEmpty && firedTimers.isEmpty
  }

  mutating func append(_ other: DriverRestartRuntimeBatch) {
    effects.append(contentsOf: other.effects)
    timerUpdate.scheduled.append(contentsOf: other.timerUpdate.scheduled)
    for node in other.timerUpdate.cancelledNodes
    where !timerUpdate.cancelledNodes.contains(node) {
      timerUpdate.cancelledNodes.append(node)
    }
    firedTimers.append(contentsOf: other.firedTimers)
  }
}

/// The serialized manager-side restart runtime: the restart center plus the
/// exact timer queue its effects require.
///
/// Neither piece is sufficient on its own. The center knows when a replacement
/// may start but returns declarative effects; the timer queue knows token
/// exactness but nothing about the restart machine. This runtime is the small
/// composition boundary the DeviceKit manager shell can serialize behind one
/// lock or actor. It does not execute world effects itself: process control,
/// kernel containment, memory zeroing and launch remain shell capabilities,
/// preserving the pure decision-core pattern of the rest of DeviceKit.
public struct DriverRestartRuntime {
  public private(set) var center: DriverRestartCenter
  public private(set) var timers: DriverRestartTimerQueue

  public init(
    center: DriverRestartCenter = DriverRestartCenter(),
    timers: DriverRestartTimerQueue = DriverRestartTimerQueue()
  ) {
    self.center = center
    self.timers = timers
  }

  private mutating func emit(
    _ effects: [DriverRestartEffect], at now: UInt64,
    cancellingNodes extraCancelledNodes: [UInt64] = []
  ) -> DriverRestartRuntimeBatch {
    var batch = DriverRestartRuntimeBatch()
    batch.effects = effects
    batch.timerUpdate = timers.applyRestartEffects(effects, at: now)
    for node in extraCancelledNodes {
      if timers.cancel(node: node), !batch.timerUpdate.cancelledNodes.contains(node) {
        batch.timerUpdate.cancelledNodes.append(node)
      }
    }
    return batch
  }

  private mutating func emit(
    into result: inout DriverRestartRuntimeBatch,
    _ effects: [DriverRestartEffect], at now: UInt64
  ) {
    result.append(emit(effects, at: now))
  }

  /// Add registry topology evidence. The returned isolation addition still
  /// carries the lease invalidated by expansion; the shell must treat that as
  /// a topology event of the owning binding. This runtime does not disguise it
  /// as a driver failure.
  public mutating func addDevice(
    node: UInt64, group: UInt64
  ) -> Result<IsolationAddition, IsolationLeaseRejection> {
    center.addDevice(node: node, group: group)
  }

  public mutating func bindDriver(
    node: UInt64, process: UInt64, epoch: UInt64,
    driverVersion: DriverVersionIdentity,
    restartState: RestartStateHandoffController,
    budgetKind: DeviceRestartBudget
  ) -> Result<GroupLease, DriverRestartCenterRejection> {
    center.bindDriver(
      node: node, process: process, epoch: epoch, driverVersion: driverVersion,
      restartState: restartState, budgetKind: budgetKind)
  }

  public mutating func processTerminated(
    process: UInt64, at now: UInt64
  ) -> DriverRestartRuntimeBatch {
    emit(center.processTerminated(process: process, at: now), at: now)
  }

  public mutating func watchdogHung(
    process: UInt64, at now: UInt64
  ) -> DriverRestartRuntimeBatch {
    emit(center.watchdogHung(process: process, at: now), at: now)
  }

  public mutating func processTerminationConfirmed(
    lease: GroupLease, at now: UInt64
  ) -> DriverRestartRuntimeBatch {
    emit(center.processTerminationConfirmed(lease: lease, at: now), at: now)
  }

  public mutating func dmaFaultObserved(
    group: UInt64, at now: UInt64
  ) -> DriverRestartRuntimeBatch {
    emit(center.dmaFaultObserved(group: group, at: now), at: now)
  }

  public mutating func containmentFinished(
    group: UInt64, epoch: UInt64, at now: UInt64
  ) -> DriverRestartRuntimeBatch {
    emit(center.containmentFinished(group: group, epoch: epoch, at: now), at: now)
  }

  public mutating func containmentFailed(
    group: UInt64, epoch: UInt64, at now: UInt64
  ) -> DriverRestartRuntimeBatch {
    emit(center.containmentFailed(group: group, epoch: epoch), at: now)
  }

  /// Deliver one timer-source event. The token must exactly match the live
  /// token for its node. A stale, replayed or foreign token is consumed by the
  /// shell and otherwise has no effect. An early delivery is ignored without
  /// consuming the live token. A live due token is consumed before the
  /// orchestrator is invoked, so even an orchestrator that chooses more
  /// backoff cannot make the old delivery live again.
  public mutating func timerDelivered(
    _ timer: DriverRestartTimer, at now: UInt64
  ) -> DriverRestartRuntimeBatch {
    // A timer-source anomaly must not consume the only live backoff evidence:
    // an early delivery is ignored and the real deadline remains armed.
    guard now >= timer.deadline, timers.cancel(timer) else {
      return DriverRestartRuntimeBatch()
    }
    var batch = DriverRestartRuntimeBatch()
    batch.firedTimers.append(timer)
    emit(
      into: &batch,
      center.restartTimerFired(node: timer.node, at: now), at: now)
    return batch
  }

  /// Drain due replacement timers in deadline order and feed each exact node
  /// machine. `limit` bounds one manager tick. Undelivered timers remain in
  /// the queue; a due timer whose orchestrator has already left its waiting
  /// phase is consumed rather than being replayed forever.
  public mutating func tick(
    at now: UInt64, limit: Int = Int.max
  ) -> DriverRestartRuntimeBatch {
    let fired = timers.fireDue(at: now, limit: limit)
    var batch = DriverRestartRuntimeBatch()
    batch.firedTimers = fired
    for timer in fired {
      emit(
        into: &batch,
        center.restartTimerFired(node: timer.node, at: now), at: now)
    }
    return batch
  }

  public func replacementLeaseWouldBeAdmitted(
    node: UInt64, process: UInt64, epoch: UInt64
  ) -> Bool {
    center.replacementLeaseWouldBeAdmitted(node: node, process: process, epoch: epoch)
  }

  public mutating func replacementLeaseCreated(
    node: UInt64, process: UInt64, epoch: UInt64
  ) -> Result<GroupLease, DriverRestartCenterRejection> {
    center.replacementLeaseCreated(node: node, process: process, epoch: epoch)
  }

  public mutating func replacementStartSucceeded(
    lease: GroupLease, at now: UInt64
  ) -> DriverRestartRuntimeBatch {
    emit(center.replacementStartSucceeded(lease: lease, at: now), at: now)
  }

  public mutating func replacementLaunchFailed(
    node: UInt64, at now: UInt64
  ) -> DriverRestartRuntimeBatch {
    emit(center.replacementLaunchFailed(node: node, at: now), at: now)
  }

  public mutating func replacementStartFailed(
    lease: GroupLease, processTerminated: Bool, at now: UInt64
  ) -> DriverRestartRuntimeBatch {
    emit(
      center.replacementStartFailed(
        lease: lease, processTerminated: processTerminated, at: now), at: now)
  }

  /// Retire the failed candidate and any timer shell state belonging to its
  /// node. A healthy orchestrator has already emitted `markFailed`, but the
  /// cancellation is repeated here because retirement is the last point after
  /// which a stale timer may never reconstruct the candidate.
  @discardableResult
  public mutating func retireFailedBinding(node: UInt64) -> Bool {
    _ = timers.cancel(node: node)
    return center.retireFailedBinding(node: node)
  }

  /// Removal is terminal for the binding and therefore also terminal for its
  /// timer. `completeOperationsDeviceRemoved` names only the group in the
  /// kernel effect; this composition knows the node and closes the shell-side
  /// timer hole exactly.
  public mutating func deviceRemoved(
    node: UInt64, at now: UInt64
  ) -> DriverRestartRuntimeBatch {
    emit(center.deviceRemoved(node: node, at: now), at: now, cancellingNodes: [node])
  }

  public mutating func deviceMemberRemoved(
    node: UInt64, at now: UInt64
  ) -> DriverRestartRuntimeBatch {
    // Removal effects intentionally name the group for the kernel, not the
    // shell's timer identity. Resolve the exact binding through the center's
    // indexes before it forgets the terminal machine; never infer it by
    // scanning or by assuming the removed member was the bound node.
    let group = center.group(of: node)
    let bound = group.flatMap { center.bindingNode(forGroup: $0) }
    let effects = center.deviceMemberRemoved(node: node, at: now)
    return emit(effects, at: now, cancellingNodes: bound.map { [$0] } ?? [])
  }
}
