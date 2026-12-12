import TarwinSyscallExact

/// Independent mutable-evidence oracle for the timer control surface after
/// EX-284's clock, option and period validation. The implementation under
/// test owns object storage, handle tables, port reservations and timer heaps;
/// this oracle pins only the externally visible ordering, rollback and
/// completion ownership of those edges.

/// The class cap of Tarwin section 17.2 rule 1, restated for the syscall
/// oracle without importing the scheduler implementation. Unknown classes
/// clamp to the standard band exactly as the scheduler policy does.
public func timerControlSlackCap(schedulingClass: UInt8, interval: UInt64) -> UInt64 {
  switch schedulingClass {
  case 6:
    return 0
  case 5:
    return 1_000_000
  case 0, 1:
    let fraction = interval / 10
    return min(fraction, 1_000_000_000)
  default:
    return 5_000_000
  }
}

/// Effective slack of one arming. A nil class applies no cap. The interval
/// measured by a periodic timer is its period; a one-shot measures the
/// remaining time to its first deadline, saturating at zero after expiry.
public func timerControlEffectiveSlack(
  statedSlack: UInt64,
  schedulingClass: UInt8?,
  first: UInt64,
  period: UInt64,
  now: UInt64
) -> UInt64 {
  guard let schedulingClass else { return statedSlack }
  let interval = period != 0 ? period : (first > now ? first - now : 0)
  return min(statedSlack, timerControlSlackCap(
    schedulingClass: schedulingClass, interval: interval))
}

/// Saturating end of the coalescing window `[deadline, latest]`.
public func timerControlWindowEnd(deadline: UInt64, slack: UInt64) -> UInt64 {
  deadline + min(slack, UInt64.max - deadline)
}

// MARK: - Timer.create

public enum TimerCreateFirstPoolEvidence: Equatable, Sendable {
  case created
  case exhausted
  case quotaExceeded
}

public enum TimerCreateRetryPoolEvidence: Equatable, Sendable {
  case created
  case exhausted
}

public struct TimerCreateControlEvidence: Equatable, Sendable {
  public var firstPool: TimerCreateFirstPoolEvidence
  public var retryPool: TimerCreateRetryPoolEvidence
  public var registrationAvailable: Bool
  public var handleInstalled: Bool
  public var handle: UInt64

  public init(
    firstPool: TimerCreateFirstPoolEvidence,
    retryPool: TimerCreateRetryPoolEvidence = .created,
    registrationAvailable: Bool,
    handleInstalled: Bool,
    handle: UInt64
  ) {
    self.firstPool = firstPool
    self.retryPool = retryPool
    self.registrationAvailable = registrationAvailable
    self.handleInstalled = handleInstalled
    self.handle = handle
  }
}

public enum TimerCreateControlOutcome: Equatable, Sendable {
  case created(handle: UInt64)
  case refused(SyscallErrorCode)
}

public enum TimerCreateControlStep: Equatable, Sendable {
  case validateClock
  case settleDestroyedTimers
  case chargeProcessAndTakeObject
  case runReclaimEpoch(UInt32)
  case retryObjectCreation
  case enterTableAndShardLocks
  case registerTimerObject
  case installHandle
  case freeTimerRegistration
  case dropCreatorReference
  case destroyUnpublishedTimer
}

public struct TimerCreateControlPlan: Equatable, Sendable {
  public var outcome: TimerCreateControlOutcome
  public var steps: [TimerCreateControlStep]

  public init(outcome: TimerCreateControlOutcome, steps: [TimerCreateControlStep]) {
    self.outcome = outcome
    self.steps = steps
  }
}

/// Evaluate `Timer.create` after the closed Monotonic/Boottime clock word has
/// been accepted. Destroyed-object settlement runs before the first pool
/// attempt. A full per-process timer quota is final immediately; fixed-pool
/// exhaustion alone runs two reclaim epochs and exactly one retry. Once an
/// object exists, timer-table registration and handle installation are one
/// locked publication transaction. Registration failure and installation
/// failure both drop the creator reference with no user-visible timer; only
/// installation failure has a registration to unwind, and it is
/// TooManyHandles rather than kernel-memory exhaustion.
public func assessTimerCreateControlWire(
  evidence: TimerCreateControlEvidence
) -> TimerCreateControlPlan {
  var steps: [TimerCreateControlStep] = [
    .validateClock, .settleDestroyedTimers, .chargeProcessAndTakeObject,
  ]
  func finish(_ outcome: TimerCreateControlOutcome) -> TimerCreateControlPlan {
    TimerCreateControlPlan(outcome: outcome, steps: steps)
  }

  switch evidence.firstPool {
  case .quotaExceeded:
    return finish(.refused(.quotaExceeded))
  case .created:
    break
  case .exhausted:
    steps.append(.runReclaimEpoch(1))
    steps.append(.runReclaimEpoch(2))
    steps.append(.retryObjectCreation)
    guard evidence.retryPool == .created else {
      return finish(.refused(.outOfMemory))
    }
  }

  steps.append(.enterTableAndShardLocks)
  steps.append(.registerTimerObject)
  guard evidence.registrationAvailable else {
    steps.append(.dropCreatorReference)
    steps.append(.destroyUnpublishedTimer)
    return finish(.refused(.outOfMemory))
  }

  steps.append(.installHandle)
  guard evidence.handleInstalled else {
    steps.append(.freeTimerRegistration)
    steps.append(.dropCreatorReference)
    steps.append(.destroyUnpublishedTimer)
    return finish(.refused(.tooManyHandles))
  }

  steps.append(.dropCreatorReference)
  return finish(.created(handle: evidence.handle))
}

// MARK: - Timer.set and Timer.setPeriodic

public enum TimerControlHandleEvidence: Equatable, Sendable {
  case missing
  case wrongType
  case lackingWrite
  case present(koid: UInt64)

  public var refusal: SyscallErrorCode? {
    switch self {
    case .missing: .invalidHandle
    case .wrongType: .wrongType
    case .lackingWrite: .accessDenied
    case .present: nil
    }
  }
}

public struct TimerArmControlEvidence: Equatable, Sendable {
  public var wakeEntitled: Bool
  public var timer: TimerControlHandleEvidence
  public var timerRegistered: Bool
  public var destination: TimerControlHandleEvidence
  public var priorArming: Bool
  public var portReachable: Bool
  public var portReservationAvailable: Bool

  public init(
    wakeEntitled: Bool,
    timer: TimerControlHandleEvidence,
    timerRegistered: Bool,
    destination: TimerControlHandleEvidence,
    priorArming: Bool,
    portReachable: Bool,
    portReservationAvailable: Bool
  ) {
    self.wakeEntitled = wakeEntitled
    self.timer = timer
    self.timerRegistered = timerRegistered
    self.destination = destination
    self.priorArming = priorArming
    self.portReachable = portReachable
    self.portReservationAvailable = portReservationAvailable
  }
}

public enum TimerArmControlOutcome: Equatable, Sendable {
  case armed(effectiveSlack: UInt64, windowEnd: UInt64, replacedPrior: Bool)
  case refused(SyscallErrorCode, replacedPrior: Bool)
}

public enum TimerArmControlStep: Equatable, Sendable {
  case validateOptionsAndPeriod
  case readWakeEntitlementAndSchedulingClass
  case computeEffectiveSlack
  case proveWakeEntitlement
  case resolveTimerWithWrite
  case proveTimerRegistration
  case resolveDestinationPortWithWrite
  case disarmPriorArming
  case completePriorArmingCancelled
  case reserveDestinationCompletion
  case publishNewArming
  case enqueueDeadlineAndWakeHeaps
}

public struct TimerArmControlPlan: Equatable, Sendable {
  public var outcome: TimerArmControlOutcome
  public var steps: [TimerArmControlStep]

  public init(outcome: TimerArmControlOutcome, steps: [TimerArmControlStep]) {
    self.outcome = outcome
    self.steps = steps
  }
}

/// Evaluate `Timer.set` or `Timer.setPeriodic` after fixed option/period
/// validation. Wake entitlement and the caller's class are read before handle
/// evidence, and a Wake arming without the entitlement is NotEntitled before
/// any timer object is probed. Re-arming is replacement, not rollback: the
/// prior pending arming is withdrawn and its owed Cancelled completion is
/// published before the new completion reservation is attempted. Therefore
/// port-reservation exhaustion refuses the new arming with OutOfMemory but
/// never restores the old one. Successful reservation is the only completion
/// storage the later fire can use, so firing never needs allocation.
public func assessTimerArmControlWire(
  wake: Bool,
  first: UInt64,
  period: UInt64,
  statedSlack: UInt64,
  schedulingClass: UInt8?,
  now: UInt64,
  evidence: TimerArmControlEvidence
) -> TimerArmControlPlan {
  var steps: [TimerArmControlStep] = [
    .validateOptionsAndPeriod,
    .readWakeEntitlementAndSchedulingClass,
    .computeEffectiveSlack,
  ]
  let effectiveSlack = timerControlEffectiveSlack(
    statedSlack: statedSlack, schedulingClass: schedulingClass,
    first: first, period: period, now: now)
  let windowEnd = timerControlWindowEnd(deadline: first, slack: effectiveSlack)

  func finishRefused(_ error: SyscallErrorCode, replacedPrior: Bool = false) -> TimerArmControlPlan {
    TimerArmControlPlan(outcome: .refused(error, replacedPrior: replacedPrior), steps: steps)
  }

  if wake {
    steps.append(.proveWakeEntitlement)
    guard evidence.wakeEntitled else { return finishRefused(.notEntitled) }
  }

  steps.append(.resolveTimerWithWrite)
  guard case .present = evidence.timer else {
    return finishRefused(evidence.timer.refusal ?? .internal)
  }
  steps.append(.proveTimerRegistration)
  guard evidence.timerRegistered else { return finishRefused(.invalidHandle) }

  steps.append(.resolveDestinationPortWithWrite)
  guard case .present = evidence.destination else {
    return finishRefused(evidence.destination.refusal ?? .internal)
  }

  var replacedPrior = false
  if evidence.priorArming {
    steps.append(.disarmPriorArming)
    steps.append(.completePriorArmingCancelled)
    replacedPrior = true
  }

  steps.append(.reserveDestinationCompletion)
  guard evidence.portReachable else {
    return finishRefused(.invalidHandle, replacedPrior: replacedPrior)
  }
  guard evidence.portReservationAvailable else {
    return finishRefused(.outOfMemory, replacedPrior: replacedPrior)
  }

  steps.append(.publishNewArming)
  steps.append(.enqueueDeadlineAndWakeHeaps)
  return TimerArmControlPlan(
    outcome: .armed(
      effectiveSlack: effectiveSlack, windowEnd: windowEnd,
      replacedPrior: replacedPrior),
    steps: steps)
}

// MARK: - Timer.cancel

public enum TimerCancelControlOutcome: Equatable, Sendable {
  case success(cancelled: Bool)
  case refused(SyscallErrorCode)
}

public enum TimerCancelControlStep: Equatable, Sendable {
  case resolveTimerWithWrite
  case proveTimerRegistration
  case inspectPendingArming
  case disarmPendingArming
  case completeCancelledTimer
}

public struct TimerCancelControlPlan: Equatable, Sendable {
  public var outcome: TimerCancelControlOutcome
  public var steps: [TimerCancelControlStep]

  public init(outcome: TimerCancelControlOutcome, steps: [TimerCancelControlStep]) {
    self.outcome = outcome
    self.steps = steps
  }
}

/// Evaluate `Timer.cancel`. Cancelling an idle registered timer is successful
/// with result0 zero; cancelling a pending arming withdraws it and publishes
/// the one Cancelled completion that arming was owed, with result0 one.
/// A missing registration after a successful exact handle lookup is the same
/// InvalidHandle wire outcome as a stale name because the timer object is not
/// part of the kernel timer space.
public func assessTimerCancelControlWire(
  timer: TimerControlHandleEvidence,
  registered: Bool,
  pendingArming: Bool
) -> TimerCancelControlPlan {
  var steps: [TimerCancelControlStep] = [.resolveTimerWithWrite]
  func finish(_ outcome: TimerCancelControlOutcome) -> TimerCancelControlPlan {
    TimerCancelControlPlan(outcome: outcome, steps: steps)
  }
  guard case .present = timer else {
    return finish(.refused(timer.refusal ?? .internal))
  }
  steps.append(.proveTimerRegistration)
  guard registered else { return finish(.refused(.invalidHandle)) }
  steps.append(.inspectPendingArming)
  guard pendingArming else { return finish(.success(cancelled: false)) }
  steps.append(.disarmPendingArming)
  steps.append(.completeCancelledTimer)
  return finish(.success(cancelled: true))
}
