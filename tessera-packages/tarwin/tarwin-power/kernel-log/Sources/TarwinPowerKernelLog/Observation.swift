// The kernel composition's power observation points (Tarwin sections 26 and
// 28.1). The power-kernel spaces deliberately do not know what a composition
// does with a transition; these values join their exact machine-requirement
// points to the system power state machine and the kernel log. The events
// are still returned to the composition, which writes the same event to its
// power trace ring. Nothing here allocates or sleeps, so the reporting half
// may run under the power-policy or thermal lock whose serialization the
// method names.

import TarwinPower
import TarwinPowerLog
import TarwinTrace

/// The power state machine and the state-change log entries of one kernel
/// composition. Pin one beside the composition's sleep and shutdown
/// controllers. Every mutating method is part of the transition serialization:
/// sleep admission and finish are called from `powerSleepAdmitted` and
/// `powerSleepFinished`, and shutdown acceptance from
/// `powerShutdownAccepted`, while the power-policy lock is held.
public struct PowerTransitionObservation: ~Copyable {
  private var machine: SystemPowerStateMachine

  public init(bootNow: UInt64, standby: StandbyPolicy? = nil) {
    machine = SystemPowerStateMachine(bootNow: bootNow, standby: standby)
  }

  /// The state last accepted by the machine.
  public var state: SystemPowerState { machine.state }
  /// The connected-standby phase last accepted by the machine.
  public var phase: StandbyPhase { machine.phase }

  /// Residency including the time since the last change.
  public func residency(at now: UInt64) -> PowerResidency? {
    machine.residency(at: now)
  }

  /// Whether the maintenance interval has used its whole budget.
  public func maintenanceOverdue(at now: UInt64) -> Bool {
    machine.maintenanceOverdue(at: now)
  }

  /// Record and log admission of a suspend cycle. The returned event is the
  /// same value the composition writes to the power trace ring; nil means the
  /// state machine rejected inconsistent composition evidence and nothing was
  /// logged as a state change.
  @discardableResult
  public mutating func reportSleepAdmitted(
    _ mode: SleepMode, token: UInt64, at now: UInt64,
    log: borrowing KernelLog, cpu: UInt64, clock: () -> UInt64
  ) -> PowerStateEvent? {
    guard let event = machine.beginSleep(mode, at: now) else { return nil }
    log.report(.state(event), cpu: cpu, at: clock)
    return event
  }

  /// Record and log the end of a suspend cycle. The follow-up is returned
  /// unchanged because the composition must perform it only after the power
  /// locks have been released.
  @discardableResult
  public mutating func reportSleepFinished(
    _ exit: SleepExit, at now: UInt64,
    log: borrowing KernelLog, cpu: UInt64, clock: () -> UInt64
  ) -> (event: PowerStateEvent, followUp: SleepFollowUp)? {
    guard let finished = machine.finishSleep(exit, at: now) else { return nil }
    log.report(.state(finished.event), cpu: cpu, at: clock)
    return finished
  }

  /// Record and log connected standby ending while the machine is already in
  /// its maintenance phase.
  @discardableResult
  public mutating func reportLeaveStandby(
    cause: PowerStateCause, at now: UInt64,
    log: borrowing KernelLog, cpu: UInt64, clock: () -> UInt64
  ) -> PowerStateEvent? {
    guard let event = machine.leaveStandby(cause: cause, at: now) else { return nil }
    log.report(.state(event), cpu: cpu, at: clock)
    return event
  }

  /// Record and log a shutdown that reached the platform's point of no
  /// return. The shutdown audit entry is written even if inconsistent
  /// composition evidence makes the terminal state transition impossible:
  /// the platform has already accepted, so hiding that fact would be worse
  /// than exposing the inconsistency.
  @discardableResult
  public mutating func reportShutdownAccepted(
    _ kind: ShutdownKind, at now: UInt64,
    log: borrowing KernelLog, cpu: UInt64, clock: () -> UInt64
  ) -> PowerStateEvent? {
    let event = machine.powerOff(at: now)
    if let event { log.report(.state(event), cpu: cpu, at: clock) }
    log.report(.shutdown(.accepted(kind)), cpu: cpu, at: clock)
    return event
  }
}

/// The thermal log deduplication state of one kernel thermal space. Pin one
/// beside that space; `reportEvaluation` is the composition's consumer of the
/// thermal space's `powerThermalEvaluationApplied` machine hook, called only
/// under the thermal lock after the evaluation has become the state in force,
/// machine-wide enforcement has completed and process-visible publications are
/// installed.
public struct PowerThermalObservation {
  private var logged = ThermalLogState()

  public init() {}

  /// Log an evaluation when the state in force or the completeness of its
  /// input changed. Nil means this evaluation repeats what was last reported.
  @discardableResult
  public mutating func reportEvaluation(
    _ evaluation: ThermalZoneEvaluation,
    log: borrowing KernelLog, cpu: UInt64, clock: () -> UInt64
  ) -> KernelLogWriteResult? {
    log.report(evaluation, since: &logged, cpu: cpu, at: clock)
  }
}

extension KernelLog {
  /// Log the service-visible end of a `Power.sleep` call. Wake and cycle
  /// refusal exits produce no entry here because their state transition is
  /// reported by `powerSleepFinished`; admission refusals and a degraded
  /// recovery have no such hook and are reported here.
  @discardableResult
  public borrowing func reportSleepTransition(
    _ transition: PowerSleepTransition, mode: SleepMode,
    cpu: UInt64, at clock: () -> UInt64
  ) -> KernelLogWriteResult? {
    let event: PowerLogEvent
    switch transition {
    case .blocked:
      event = .sleepRefused(mode, .blocked)
    case .busy:
      event = .sleepRefused(mode, .busy)
    case .unsupported:
      event = .sleepRefused(mode, .unsupported)
    case .recovering:
      event = .recovering
    case .wake(_), .armingFailed, .deviceRefused, .platformRefused, .platformReturned:
      return nil
    }
    return report(event, cpu: cpu, at: clock)
  }

  /// Log the service-visible end of a `Power.shutdown` call. An accepted
  /// shutdown is reported through `powerShutdownAccepted`, so repeating it
  /// here would write the same fact twice; a busy answer is a transition
  /// exclusion rather than a shutdown outcome.
  @discardableResult
  public borrowing func reportShutdownResult(
    _ result: ShutdownResult, cpu: UInt64, at clock: () -> UInt64
  ) -> KernelLogWriteResult? {
    let event: PowerLogEvent
    switch result {
    case .finished(.accepted(_)):
      return nil
    case .finished(let exit):
      event = .shutdown(exit)
    case .recovering:
      event = .recovering
    case .busy:
      return nil
    }
    return report(event, cpu: cpu, at: clock)
  }

  /// Log the terminal end of one wake lock from the power space's
  /// `powerWakeLockEnded` machine hook. Active and released locks produce no
  /// entry: release is the ordinary capability close, while expiry and
  /// revocation are power events §28.1 records.
  @discardableResult
  public borrowing func reportWakeLockEnd(
    _ holder: WakeHolder, state: WakeLockState,
    cpu: UInt64, at clock: () -> UInt64
  ) -> KernelLogWriteResult? {
    guard let end = WakeLockEnd(state) else { return nil }
    return report(.wakeLock(end, process: holder.process, kind: holder.kind), cpu: cpu, at: clock)
  }

  /// Log the outcome of one effective frequency-ceiling programming. The
  /// caller passes the control-point frequency actually programmed, not the
  /// possibly higher policy ceiling the service requested. An unsatisfiable
  /// or unknown cluster programs nothing and is the call's ordinary error,
  /// not a kernel-log event.
  @discardableResult
  public borrowing func reportFrequencyCeiling(
    _ application: PowerFrequencyCeilingApplication,
    cluster: UInt64, hertz: UInt64,
    cpu: UInt64, at clock: () -> UInt64
  ) -> KernelLogWriteResult? {
    let event: PowerLogEvent
    switch application {
    case .applied:
      event = .frequencyCeiling(cluster: cluster, hertz: hertz)
    case .actuatorRefused:
      event = .actuatorRefused(cluster: cluster)
    case .noSuchCluster, .unsatisfiable:
      return nil
    }
    return report(event, cpu: cpu, at: clock)
  }
}
