import TarwinABI
import TarwinSyscall

/// The two-step publication edge of a restartable blocking syscall. A waiter
/// is published only after the condition has been found false under the
/// condition owner's serialization; publishing it is what makes completion
/// visible to the waiter. The second check below is therefore mandatory, not
/// an optimization.
public enum BlockingPublishAdmission: Equatable, Sendable {
  case finishBeforePublish
  case publishWaiterAndRecheck
}

public func admitBlockingPublication(conditionSatisfied: Bool) -> BlockingPublishAdmission {
  conditionSatisfied ? .finishBeforePublish : .publishWaiterAndRecheck
}

/// What the post-publication recheck decided. `claimCompletionThenUnlink`
/// means the waiting thread itself observed the condition before sleeping:
/// it must claim the exactly-once token as `.completed`, write or consume the
/// operation result according to the winner's ordering, unlink its waiter and
/// return without sleeping. An already terminal token wins even if the
/// condition is also true; completion and cancellation never both become
/// user-visible.
public enum BlockingPostPublicationDecision: Equatable, Sendable {
  case claimCompletionThenUnlink
  case sleep
  case useTerminal(SyscallParkEnd)
}

public func decideBlockingPostPublication(
  conditionSatisfied: Bool, parkEnd: SyscallParkEnd
) -> BlockingPostPublicationDecision {
  if parkEnd != .pending { return .useTerminal(parkEnd) }
  return conditionSatisfied ? .claimCompletionThenUnlink : .sleep
}

/// The user-visible effect of an external event delivered to a parked call.
/// The effects that finish an operation are still subject to claiming the
/// exactly-once token; this pure decision layer separates the semantic answer
/// from that atomic race so both can be conformance-tested independently.
public enum RestartableEventEffect: Equatable, Sendable {
  case useExistingTerminal(SyscallParkEnd)
  case remainParked
  case ignore
  case finishSuccess
  case finishWithOperationResult
  case finishCancelledRun
  case finishCancelled
  case finishTimeout
  case terminateNoResult
  case notApplicable
}

/// Resolve one event against the primitive-aware restart rules and the
/// exactly-once terminal edge. A terminal token always wins first: once a
/// timeout, cancellation, completion or termination has claimed the park, no
/// concurrent event may manufacture a second result. For a revalidation
/// event, the supplied condition/deadline facts decide whether the thread
/// stays parked or finishes; a false revalidation has no user-visible effect.
public func restartableBlockingEventEffect(
  primitive: SyscallBlockingPrimitive,
  event: SyscallExternalEvent,
  parkEnd: SyscallParkEnd,
  conditionSatisfied: Bool = false,
  deadline: UInt64 = UInt64.max,
  now: UInt64 = 0
) -> RestartableEventEffect {
  if parkEnd != .pending { return .useExistingTerminal(parkEnd) }
  switch syscallBlockingRestartDisposition(primitive: primitive, event: event) {
  case .remainParked:
    return .remainParked
  case .revalidateDeadline:
    switch syscallDeadlineAdmission(deadline: deadline, now: now) {
    case .expired:
      return primitive == .threadSleep ? .finishSuccess : .finishTimeout
    case .park, .parkForever:
      return .remainParked
    }
  case .revalidateCondition:
    return conditionSatisfied ? .finishWithOperationResult : .remainParked
  case .finishSuccess:
    return .finishSuccess
  case .finishWithOperationResult:
    return conditionSatisfied || event == .objectCompletion
      ? .finishWithOperationResult : .remainParked
  case .finishCancelledRun:
    return .finishCancelledRun
  case .finishCancelled:
    return .finishCancelled
  case .finishTimeout:
    return .finishTimeout
  case .terminateNoResult:
    return .terminateNoResult
  case .notApplicable:
    return .notApplicable
  }
}

/// A bounded record of one blocking operation's publication state. It is a
/// conformance oracle rather than a scheduler object: implementations use the
/// same decisions around their own wait queues, while tests can drive every
/// race order without depending on one kernel composition.
public struct RestartableBlockingOracle: Equatable, Sendable {
  public enum Phase: Equatable, Sendable {
    case beforePublication
    case published
    case finished
  }

  public let primitive: SyscallBlockingPrimitive
  public private(set) var phase: Phase

  public init(primitive: SyscallBlockingPrimitive) {
    self.primitive = primitive
    self.phase = .beforePublication
  }

  public enum Step: Equatable, Sendable {
    case finishBeforePublish
    case publishWaiterAndRecheck
    case claimCompletionThenUnlink
    case sleep
    case useTerminal(SyscallParkEnd)
    case ignoredAfterFinish
  }

  /// First edge: an already true completion condition never publishes a
  /// waiter at all. This is what prevents a lost wake when completion was
  /// serialized before the waiter became visible.
  public mutating func begin(conditionSatisfied: Bool) -> Step {
    guard phase == .beforePublication else { return .ignoredAfterFinish }
    switch admitBlockingPublication(conditionSatisfied: conditionSatisfied) {
    case .finishBeforePublish:
      phase = .finished
      return .finishBeforePublish
    case .publishWaiterAndRecheck:
      phase = .published
      return .publishWaiterAndRecheck
    }
  }

  /// Second edge: after publication, re-read the exactly-once end and the
  /// condition before committing to sleep. A terminal event that raced
  /// publication is consumed rather than overwritten; a condition now true is
  /// claimed by the waiting thread itself and the waiter is unlinked.
  public func afterPublication(
    conditionSatisfied: Bool, parkEnd: SyscallParkEnd
  ) -> Step {
    guard phase == .published else { return .ignoredAfterFinish }
    switch decideBlockingPostPublication(
      conditionSatisfied: conditionSatisfied, parkEnd: parkEnd)
    {
    case .claimCompletionThenUnlink:
      return .claimCompletionThenUnlink
    case .sleep:
      return .sleep
    case .useTerminal(let end):
      return .useTerminal(end)
    }
  }

  /// Mark the operation finished after a claimed terminal transition. A late
  /// event after this point is not a user-visible syscall effect.
  public mutating func finish() {
    phase = .finished
  }
}
