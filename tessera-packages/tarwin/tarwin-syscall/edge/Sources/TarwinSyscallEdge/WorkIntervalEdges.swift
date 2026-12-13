import TarwinSyscallExact

/// Exact mutable-evidence edges of the train-private WorkInterval calls after
/// the scalar validation of `WorkIntervalWireEdges`: `WorkInterval.create`,
/// `join`, `leave`, `begin` and `complete`. These plans bind the ordering a
/// direct trap issuer can observe: interval rights before thread rights in
/// membership operations, deferred destruction settlement before the object
/// boundary's second interval resolution, fixed registration memory before
/// object identity in creation, scheduler-thread membership evidence before
/// group mutation, activation only after epoch issuance and exactly one boost
/// publication for a successful membership or interval-state mutation. The
/// scheduler's group arithmetic, object-pool chains, read epochs and boost
/// mechanism remain implementation evidence represented by the explicit
/// values below.

/// What one resolution of a WorkInterval handle proved, in section 9.3.2
/// order: publication first, exact WorkInterval type second and the
/// operation's required right third. Membership calls perform this proof
/// twice because the provider first validates argument order and then enters
/// the object boundary after deferred-destruction settlement.
public enum WorkIntervalHandleEvidence: Equatable, Sendable {
  case missing
  case wrongType
  case lackingRights
  case present

  public var refusal: SyscallErrorCode? {
    switch self {
    case .missing: .invalidHandle
    case .wrongType: .wrongType
    case .lackingRights: .accessDenied
    case .present: nil
    }
  }
}

/// What one resolution of the membership Thread handle proved. The provider
/// requires exact Thread type and Manage because a thread handle never leaves
/// its process and changing the deadline the thread works toward mutates the
/// caller's own scheduling state.
public enum WorkIntervalThreadHandleEvidence: Equatable, Sendable {
  case missing
  case wrongType
  case lackingRights
  case present(koid: UInt64)

  public var refusal: SyscallErrorCode? {
    switch self {
    case .missing: .invalidHandle
    case .wrongType: .wrongType
    case .lackingRights: .accessDenied
    case .present: nil
    }
  }

  public var koid: UInt64? {
    guard case .present(let koid) = self else { return nil }
    return koid
  }
}

/// Whether the pinned object header belongs to the kernel WorkInterval
/// space. A correctly composed kernel can manufacture these objects only in
/// that space, but the space still proves slab ownership before treating the
/// header as one of its records; foreign evidence is WrongType rather than a
/// bad scheduler operation.
public enum WorkIntervalSpaceObjectEvidence: Equatable, Sendable {
  case owned
  case foreignHeader
}

// MARK: - WorkInterval.create

/// The object-pool and fixed-memory evidence available to creation. The
/// order is the production order: a free object slot is claimed first, the
/// complete registration memory is charged before object identity, and a
/// koid/generation failure reverses that charge before the slot returns.
public enum WorkIntervalCreationEvidence: Equatable, Sendable {
  case noFreeSlot
  case memoryRefused
  case objectIdentityUnavailable
  case objectCreated
}

/// What installing the construction reference into the creator's handle
/// table did. Every non-installed installation outcome is the same public
/// Limit edge: the construction reference is still released exactly once,
/// so no nameless interval object survives.
public enum WorkIntervalCreationInstallEvidence: Equatable, Sendable {
  case installed(name: UInt64)
  case failed
}

public enum WorkIntervalCreateOutcome: Equatable, Sendable {
  case created(name: UInt64)
  case refused(SyscallErrorCode)
}

public enum WorkIntervalCreateStep: Equatable, Sendable {
  /// Destroyed intervals queued for settlement are emptied before new
  /// capacity is measured.
  case settleDestroyedIntervals
  /// Reclaimed object slots whose read epoch has ended are returned before
  /// the free pool is measured.
  case reclaimRetiredSlots
  case takeFreeObjectSlot
  case chargeFixedRegistrationMemory
  case reverseFixedRegistrationMemory
  case issueObjectIdentity
  case constructSchedulerGroup
  case installHandle
  case releaseConstructionReference
  /// A failed installation destroys the fresh object and settles that
  /// destruction before answering Limit.
  case settleFailedConstruction
}

public struct WorkIntervalCreatePlan: Equatable, Sendable {
  public var outcome: WorkIntervalCreateOutcome
  public var steps: [WorkIntervalCreateStep]

  public init(outcome: WorkIntervalCreateOutcome, steps: [WorkIntervalCreateStep]) {
    self.outcome = outcome
    self.steps = steps
  }
}

/// Evaluate creation. Creation takes no user operand beyond the calling
/// process's job and table, so every refusal after settlement is capacity,
/// accounting or identity evidence rather than malformed input. Memory
/// refusal is distinct because the owning job's footprint accounting is the
/// exact resource that refused; object-pool exhaustion, koid exhaustion and
/// handle installation failure are all the section 32 object capacity edge.
public func assessWorkIntervalCreateEdge(
  creation: WorkIntervalCreationEvidence,
  installation: WorkIntervalCreationInstallEvidence
) -> WorkIntervalCreatePlan {
  var steps: [WorkIntervalCreateStep] = [.settleDestroyedIntervals, .reclaimRetiredSlots]
  switch creation {
  case .noFreeSlot:
    return WorkIntervalCreatePlan(outcome: .refused(.tooManyHandles), steps: steps)
  case .memoryRefused:
    steps.append(.takeFreeObjectSlot)
    steps.append(.chargeFixedRegistrationMemory)
    return WorkIntervalCreatePlan(outcome: .refused(.outOfMemory), steps: steps)
  case .objectIdentityUnavailable:
    steps.append(.takeFreeObjectSlot)
    steps.append(.chargeFixedRegistrationMemory)
    steps.append(.issueObjectIdentity)
    steps.append(.reverseFixedRegistrationMemory)
    return WorkIntervalCreatePlan(outcome: .refused(.tooManyHandles), steps: steps)
  case .objectCreated:
    break
  }

  steps.append(.takeFreeObjectSlot)
  steps.append(.chargeFixedRegistrationMemory)
  steps.append(.issueObjectIdentity)
  steps.append(.constructSchedulerGroup)
  steps.append(.installHandle)
  steps.append(.releaseConstructionReference)
  switch installation {
  case .installed(let name):
    return WorkIntervalCreatePlan(outcome: .created(name: name), steps: steps)
  case .failed:
    steps.append(.settleFailedConstruction)
    return WorkIntervalCreatePlan(outcome: .refused(.tooManyHandles), steps: steps)
  }
}

// MARK: - Shared membership evidence

/// Whether the scheduler can use the resolved thread as a member. A thread
/// works to at most one interval at a time; one the scheduler has let go
/// would never leave again, so both facts are the same public BadState edge.
public enum WorkIntervalThreadSchedulerEvidence: Equatable, Sendable {
  case available
  case alreadyInAnInterval
  case notScheduled
}

/// Whether the interval's fixed member slice can admit another member.
public enum WorkIntervalGroupCapacityEvidence: Equatable, Sendable {
  case available
  case full
}

/// Where the thread index found the thread when leaving.
public enum WorkIntervalMembershipEvidence: Equatable, Sendable {
  case memberOfThisInterval
  case memberOfAnotherInterval
  case notMember
}

public enum WorkIntervalMembershipStep: Equatable, Sendable {
  case preflightIntervalHandle
  case resolveThreadHandle
  case settleDestroyedIntervals
  case resolveIntervalHandleAtObjectBoundary
  case proveSpaceObjectOwnership
  case inspectThreadSchedulerState
  case inspectGroupMembershipCapacity
  case mutateSortedMembership
  case publishMembershipBoostChange
  case insertMembershipIndexEntry
  case lookupMembershipIndex
  case removeMembershipIndexEntry
  case clearThreadBoost
}

public enum WorkIntervalJoinOutcome: Equatable, Sendable {
  case joined(thread: UInt64)
  case refused(SyscallErrorCode)
}

public struct WorkIntervalJoinPlan: Equatable, Sendable {
  public var outcome: WorkIntervalJoinOutcome
  public var steps: [WorkIntervalMembershipStep]

  public init(outcome: WorkIntervalJoinOutcome, steps: [WorkIntervalMembershipStep]) {
    self.outcome = outcome
    self.steps = steps
  }
}

/// Evaluate `WorkInterval.join`. The interval handle is deliberately proved
/// before the thread handle because that is argument order. The admission
/// lookup after settlement is independent evidence: closing or replacing the
/// interval between those lookups is a synchronous refusal, never a mutation
/// of a stale object.
public func assessWorkIntervalJoinEdge(
  intervalPreflight: WorkIntervalHandleEvidence,
  thread: WorkIntervalThreadHandleEvidence,
  intervalAdmission: WorkIntervalHandleEvidence,
  spaceObject: WorkIntervalSpaceObjectEvidence,
  schedulerThread: WorkIntervalThreadSchedulerEvidence,
  groupCapacity: WorkIntervalGroupCapacityEvidence
) -> WorkIntervalJoinPlan {
  var steps: [WorkIntervalMembershipStep] = [.preflightIntervalHandle]
  if let refusal = intervalPreflight.refusal {
    return WorkIntervalJoinPlan(outcome: .refused(refusal), steps: steps)
  }
  steps.append(.resolveThreadHandle)
  guard let threadKoid = thread.koid else {
    return WorkIntervalJoinPlan(outcome: .refused(thread.refusal ?? .invalidHandle), steps: steps)
  }
  steps.append(.settleDestroyedIntervals)
  steps.append(.resolveIntervalHandleAtObjectBoundary)
  if let refusal = intervalAdmission.refusal {
    return WorkIntervalJoinPlan(outcome: .refused(refusal), steps: steps)
  }
  steps.append(.proveSpaceObjectOwnership)
  guard spaceObject == .owned else {
    return WorkIntervalJoinPlan(outcome: .refused(.wrongType), steps: steps)
  }
  steps.append(.inspectThreadSchedulerState)
  guard schedulerThread == .available else {
    return WorkIntervalJoinPlan(outcome: .refused(.badState), steps: steps)
  }
  steps.append(.inspectGroupMembershipCapacity)
  guard groupCapacity == .available else {
    return WorkIntervalJoinPlan(outcome: .refused(.tooManyHandles), steps: steps)
  }
  steps.append(.mutateSortedMembership)
  steps.append(.publishMembershipBoostChange)
  steps.append(.insertMembershipIndexEntry)
  return WorkIntervalJoinPlan(outcome: .joined(thread: threadKoid), steps: steps)
}

public enum WorkIntervalLeaveOutcome: Equatable, Sendable {
  case left(thread: UInt64)
  case refused(SyscallErrorCode)
}

public struct WorkIntervalLeavePlan: Equatable, Sendable {
  public var outcome: WorkIntervalLeaveOutcome
  public var steps: [WorkIntervalMembershipStep]

  public init(outcome: WorkIntervalLeaveOutcome, steps: [WorkIntervalMembershipStep]) {
    self.outcome = outcome
    self.steps = steps
  }
}

/// Evaluate `WorkInterval.leave`. Membership lookup is exact rather than a
/// scan of unrelated threads: member-of-another-interval and no index entry
/// are the same public NotFound because neither can leave this interval.
/// Successful removal clears the exact thread's scheduler boost after the
/// sorted group and the index entry agree on removal.
public func assessWorkIntervalLeaveEdge(
  intervalPreflight: WorkIntervalHandleEvidence,
  thread: WorkIntervalThreadHandleEvidence,
  intervalAdmission: WorkIntervalHandleEvidence,
  spaceObject: WorkIntervalSpaceObjectEvidence,
  membership: WorkIntervalMembershipEvidence
) -> WorkIntervalLeavePlan {
  var steps: [WorkIntervalMembershipStep] = [.preflightIntervalHandle]
  if let refusal = intervalPreflight.refusal {
    return WorkIntervalLeavePlan(outcome: .refused(refusal), steps: steps)
  }
  steps.append(.resolveThreadHandle)
  guard let threadKoid = thread.koid else {
    return WorkIntervalLeavePlan(outcome: .refused(thread.refusal ?? .invalidHandle), steps: steps)
  }
  steps.append(.settleDestroyedIntervals)
  steps.append(.resolveIntervalHandleAtObjectBoundary)
  if let refusal = intervalAdmission.refusal {
    return WorkIntervalLeavePlan(outcome: .refused(refusal), steps: steps)
  }
  steps.append(.proveSpaceObjectOwnership)
  guard spaceObject == .owned else {
    return WorkIntervalLeavePlan(outcome: .refused(.wrongType), steps: steps)
  }
  steps.append(.lookupMembershipIndex)
  guard membership == .memberOfThisInterval else {
    return WorkIntervalLeavePlan(outcome: .refused(.notFound), steps: steps)
  }
  steps.append(.mutateSortedMembership)
  steps.append(.removeMembershipIndexEntry)
  steps.append(.clearThreadBoost)
  return WorkIntervalLeavePlan(outcome: .left(thread: threadKoid), steps: steps)
}

// MARK: - WorkInterval.begin / complete

/// Whether the interval object's generation can issue another epoch. Under
/// correct composition the object owner cannot mismatch because the owner is
/// the object's koid, so exhaustion of the nonzero UInt64 generation is the
/// only group refusal a conforming caller can reach.
public enum WorkIntervalEpochIssuanceEvidence: Equatable, Sendable {
  case issued(epoch: UInt64)
  case generationExhausted
}

public enum WorkIntervalBeginOutcome: Equatable, Sendable {
  case begun(epoch: UInt64, effectiveStart: UInt64)
  case refused(SyscallErrorCode)
}

public enum WorkIntervalIntervalStep: Equatable, Sendable {
  case settleDestroyedIntervals
  case resolveIntervalHandleAtObjectBoundary
  case proveSpaceObjectOwnership
  case inspectActiveState
  case applyCompletionFloorAndClock
  case validateEffectiveDeadline
  case issueEpoch
  case activateInterval
  case publishIntervalBoostChange
  case compareEpoch
  case completeAtClampedTime
  case advanceCompletionFloor
  case deactivateInterval
}

public struct WorkIntervalBeginPlan: Equatable, Sendable {
  public var outcome: WorkIntervalBeginOutcome
  public var steps: [WorkIntervalIntervalStep]

  public init(outcome: WorkIntervalBeginOutcome, steps: [WorkIntervalIntervalStep]) {
    self.outcome = outcome
    self.steps = steps
  }
}

/// Evaluate the mutable edge of `WorkInterval.begin` after
/// `assessWorkIntervalBeginWire` accepted its scalar pair. Zero start means
/// the scheduler clock; either form is then raised to the group's last
/// completion or charge floor. Active-state evidence is inspected before
/// that arithmetic, so a malformed effective deadline cannot be observed
/// through an interval already in progress.
public func assessWorkIntervalBeginEdge(
  start: UInt64,
  deadline: UInt64,
  resolution: WorkIntervalHandleEvidence,
  spaceObject: WorkIntervalSpaceObjectEvidence,
  alreadyActive: Bool,
  schedulerNow: UInt64,
  completionFloor: UInt64,
  issuance: WorkIntervalEpochIssuanceEvidence
) -> WorkIntervalBeginPlan {
  var steps: [WorkIntervalIntervalStep] = [
    .settleDestroyedIntervals, .resolveIntervalHandleAtObjectBoundary,
  ]
  if let refusal = resolution.refusal {
    return WorkIntervalBeginPlan(outcome: .refused(refusal), steps: steps)
  }
  steps.append(.proveSpaceObjectOwnership)
  guard spaceObject == .owned else {
    return WorkIntervalBeginPlan(outcome: .refused(.wrongType), steps: steps)
  }
  steps.append(.inspectActiveState)
  guard !alreadyActive else {
    return WorkIntervalBeginPlan(outcome: .refused(.badState), steps: steps)
  }
  steps.append(.applyCompletionFloorAndClock)
  let requestedStart = start == 0 ? schedulerNow : start
  let effectiveStart = max(requestedStart, completionFloor)
  steps.append(.validateEffectiveDeadline)
  guard deadline > effectiveStart else {
    return WorkIntervalBeginPlan(outcome: .refused(.invalidArgument), steps: steps)
  }
  steps.append(.issueEpoch)
  guard case .issued(let epoch) = issuance else {
    return WorkIntervalBeginPlan(outcome: .refused(.tooManyHandles), steps: steps)
  }
  steps.append(.publishIntervalBoostChange)
  steps.append(.activateInterval)
  return WorkIntervalBeginPlan(
    outcome: .begun(epoch: epoch, effectiveStart: effectiveStart), steps: steps)
}

public enum WorkIntervalCompleteOutcome: Equatable, Sendable {
  case completed(at: UInt64)
  case refused(SyscallErrorCode)
}

public struct WorkIntervalCompletePlan: Equatable, Sendable {
  public var outcome: WorkIntervalCompleteOutcome
  public var steps: [WorkIntervalIntervalStep]

  public init(outcome: WorkIntervalCompleteOutcome, steps: [WorkIntervalIntervalStep]) {
    self.outcome = outcome
    self.steps = steps
  }
}

/// Evaluate the mutable edge of `WorkInterval.complete` after
/// `assessWorkIntervalCompleteWire` accepted a nonzero epoch. Inactive state
/// is BadState before epoch comparison; an active interval with the wrong
/// epoch is InvalidArgument. Completion time is the maximum of the scheduler
/// clock, the declared effective start and the group's charge/completion
/// floor, so an interval declared in the future cannot complete in its past
/// and charged work cannot be ordered after its completion. The scheduler
/// boost publication is part of the group mutation in both operations: it
/// precedes activation in `begin` and floor/deactivation in `complete`.
public func assessWorkIntervalCompleteEdge(
  epoch: UInt64,
  resolution: WorkIntervalHandleEvidence,
  spaceObject: WorkIntervalSpaceObjectEvidence,
  activeEpoch: UInt64?,
  effectiveStart: UInt64,
  schedulerNow: UInt64,
  completionFloor: UInt64
) -> WorkIntervalCompletePlan {
  var steps: [WorkIntervalIntervalStep] = [
    .settleDestroyedIntervals, .resolveIntervalHandleAtObjectBoundary,
  ]
  if let refusal = resolution.refusal {
    return WorkIntervalCompletePlan(outcome: .refused(refusal), steps: steps)
  }
  steps.append(.proveSpaceObjectOwnership)
  guard spaceObject == .owned else {
    return WorkIntervalCompletePlan(outcome: .refused(.wrongType), steps: steps)
  }
  steps.append(.inspectActiveState)
  guard let activeEpoch else {
    return WorkIntervalCompletePlan(outcome: .refused(.badState), steps: steps)
  }
  steps.append(.compareEpoch)
  guard activeEpoch == epoch else {
    return WorkIntervalCompletePlan(outcome: .refused(.invalidArgument), steps: steps)
  }
  steps.append(.completeAtClampedTime)
  let completedAt = max(max(schedulerNow, effectiveStart), completionFloor)
  steps.append(.publishIntervalBoostChange)
  steps.append(.advanceCompletionFloor)
  steps.append(.deactivateInterval)
  return WorkIntervalCompletePlan(outcome: .completed(at: completedAt), steps: steps)
}
