public enum SleepMode: Equatable { case suspendToIdle, connectedStandby }
public enum SleepExit: Equatable {
  case wake(WakeCause)
  case armingFailed, deviceRefused, platformReturned
}
public enum SuspendResult: Equatable {
  case busy, recovering
  case finished(SleepExit)
}
public enum SleepAdmission: Equatable {
  case blocked, busy, unsupported
  case admitted(UInt64)
}

/// One controller per power plane. Serialize changes of locks/topology with
/// admission: a change after admission must wake the gate or wait for recovery.
public struct SystemSleep: ~Copyable {
  private let gate: UnsafePointer<WakeGate>
  private let connectedStandbySupported: Bool
  private var devices: SleepTransaction, generation: UInt64?, outcome: SleepExit?, mode: SleepMode?
  /// `order` must be initialized, pinned storage of at least `nodes` words
  /// and remain immutable while this controller exists. `scratch` needs the
  /// `suspendScratchCount` words only during validation and may be reused
  /// afterwards; neither validation nor a later suspend cycle allocates.
  public init?(
    nodes: Int, dependencies: UnsafeBufferPointer<PowerEdge>,
    scratch: UnsafeMutableBufferPointer<Int>, order: UnsafeMutableBufferPointer<Int>,
    gate: UnsafePointer<WakeGate>, connectedStandbySupported: Bool = false
  ) {
    guard planSuspend(nodes, dependencies, scratch: scratch, into: order) else { return nil }
    // `order` is caller-pinned capacity and may be larger than the plane.
    // Validation writes exactly `nodes` entries; carrying the whole backing
    // into the transaction would treat uninitialized spare capacity as devices.
    devices = SleepTransaction(
      order: UnsafeBufferPointer(start: order.baseAddress, count: nodes))
    self.gate = gate
    self.connectedStandbySupported = connectedStandbySupported
  }
  /// Hold the policy and topology admission lock for this short section
  /// only. Publish the token to policy-change producers before unlocking.
  /// Connected standby additionally requires the ID of a live periodic
  /// maintenance wake in the same serialized alarm registry. That direct
  /// generationed lookup is the admission proof that Tarwin's periodic wake
  /// half of connected standby is armed; a maintenance deadline already
  /// reached blocks admission until the wake is drained and rearmed.
  public mutating func admit(
    _ mode: SleepMode, locks: inout WakeLocks, alarms: borrowing WakeAlarms,
    maintenanceWake: UInt64? = nil, now: UInt64,
    expired: (WakeHolder) -> Void
  ) -> SleepAdmission {
    guard generation == nil else { return .busy }
    if mode == .connectedStandby {
      guard connectedStandbySupported, let maintenanceWake,
        let maintenance = alarms.alarm(id: maintenanceWake), maintenance.period != 0
      else { return .unsupported }
      guard maintenance.deadline > now else { return .blocked }
    }
    // Every registered Power.scheduleWake alarm is a wake timer. While the
    // alarm is inside its post-deadline tolerance window the platform can
    // still program the window end as the low-power wake. Once that end has
    // also been reached, however, the alarm is a pending wake source rather
    // than merely work that may be noticed after resume: entering suspend
    // before draining it could leave no future timer interrupt. Connected
    // standby maintenance is checked above as well because admission must
    // prove that particular periodic registration rather than infer it from
    // any queue head.
    if let latestWake = alarms.nextWakeLimit, latestWake <= now { return .blocked }
    // Expiry and the prevents-sleep test are one atomic policy-lock operation:
    // a CPU lock whose Boot-time deadline has passed must never block admission.
    // Attribution cannot be discarded here: the power service owes each holder
    // the same audit/close notification as a timer-driven expiry.
    locks.expire(now: now, yield: expired)
    guard !locks.preventsSystemSleep() else { return .blocked }
    guard let token = gate.pointee.arm() else { return .busy }
    generation = token
    self.mode = mode
    return .admitted(token)
  }
  /// Arm sources before powering down the first device. The platform idle
  /// primitive must check gate.armed(token) as part of parking, paired with
  /// the producer's persistent kick. A plain check followed by WFI is unsafe.
  public mutating func suspend(
    _ token: UInt64,
    arm: (SleepMode, UInt64) -> Bool, sleep: (Int) -> Bool,
    park: (SleepMode, UInt64) -> Void, resume: (Int) -> Bool, disarmAndDrain: (UInt64) -> Bool
  ) -> SuspendResult {
    guard generation == token, let mode, outcome == nil else { return .busy }
    if !arm(mode, token) {
      // A wake can race partial arming. Even when the arm operation then
      // reports failure, the validated cause means the machine must take the
      // wake path rather than misclassifying the event as a mere arming
      // failure; stale causes cannot exist because the token names this cycle.
      if let cause = gate.pointee.cause(token) {
        outcome = .wake(cause)
      } else {
        outcome = .armingFailed
      }
    } else if !devices.quiesce(sleep, { !gate.pointee.armed(token) }, resume) {
      if let cause = gate.pointee.cause(token) {
        outcome = .wake(cause)
      } else {
        outcome = .deviceRefused
      }
      if devices.asleep != 0 { return .recovering }
    } else {
      if gate.pointee.armed(token) { park(mode, token) }
      if let cause = gate.pointee.cause(token) {
        outcome = .wake(cause)
      } else {
        outcome = .platformReturned
      }
    }
    return recover(resume: resume, disarmAndDrain: disarmAndDrain)
  }
  /// Retry only the unavailable provider or undrained wake sources. No
  /// second sleep is admitted and no already restored dependent is replayed.
  public mutating func recover(resume: (Int) -> Bool, disarmAndDrain: (UInt64) -> Bool)
    -> SuspendResult
  {
    guard let token = generation, let outcome else { return .busy }
    guard devices.restore(resume), disarmAndDrain(token) else { return .recovering }
    gate.pointee.retire(token)
    generation = nil
    mode = nil
    self.outcome = nil
    return .finished(outcome)
  }
}
