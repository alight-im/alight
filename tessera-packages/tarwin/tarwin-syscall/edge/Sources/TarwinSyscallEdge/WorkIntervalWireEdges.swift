import TarwinSyscallExact

/// Exact wire edges of the train-private WorkInterval calls. These validators
/// cover only scalar facts that do not depend on the interval object, its
/// current epoch, the scheduler clock or handle-table state. Handle existence,
/// type and rights, membership, whether an interval is active, the effective
/// start after the zero-start/last-completion floor and scheduler capacity
/// remain implementation evidence.

public enum WorkIntervalBeginWireIssue: Equatable, Sendable {
  case zeroDeadline
  case deadlineNotAfterExplicitStart(start: UInt64, deadline: UInt64)
}

public enum WorkIntervalBeginWireAssessment: Equatable, Sendable {
  case valid(start: UInt64, deadline: UInt64)
  case refused(WorkIntervalBeginWireIssue)
}

/// WorkInterval.begin declares a monotonic start and deadline. A zero start
/// is the valid “now” form and its effective ordering depends on the clock
/// and on the group's completion floor, so a nonzero deadline's ordering is
/// not wire-malformed merely because it is small. Zero can never be after
/// the nonnegative effective start. A nonzero explicit start is already the
/// earliest possible effective start; a deadline not after it is invalid
/// before object state is consulted.
public func assessWorkIntervalBeginWire(
  start: UInt64, deadline: UInt64
) -> WorkIntervalBeginWireAssessment {
  guard deadline != 0 else { return .refused(.zeroDeadline) }
  guard start == 0 || deadline > start else {
    return .refused(.deadlineNotAfterExplicitStart(start: start, deadline: deadline))
  }
  return .valid(start: start, deadline: deadline)
}

public enum WorkIntervalCompleteWireIssue: Equatable, Sendable {
  case zeroEpoch
}

public enum WorkIntervalCompleteWireAssessment: Equatable, Sendable {
  case valid(epoch: UInt64)
  case refused(WorkIntervalCompleteWireIssue)
}

/// WorkInterval epoch serials begin at one and the generator refuses to wrap,
/// so zero can never name an interval epoch. Nonzero stale or foreign epoch
/// words remain object-state evidence and answer exactly as the implementation's
/// epoch comparison does.
public func assessWorkIntervalCompleteWire(
  epoch: UInt64
) -> WorkIntervalCompleteWireAssessment {
  guard epoch != 0 else { return .refused(.zeroEpoch) }
  return .valid(epoch: epoch)
}
