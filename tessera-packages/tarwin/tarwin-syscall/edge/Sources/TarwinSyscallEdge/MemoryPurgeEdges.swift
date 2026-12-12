import TarwinSyscallExact

/// Exact mutable-evidence edge of `Memory.lock` and `Memory.unlock`. Both
/// operations share the Manage-capability resolution and the Discardable
/// creation-state proof. Their object mutation order is deliberately
/// different: lock unlinks volatile reclaim membership before consuming and
/// resetting the loss epoch, while unlock marks the object volatile before
/// scanning backing and linking a backed object into the volatile reclaim
/// class. The object table's purge-state representation and reclaim list
/// layout remain memory implementation evidence.

public enum MemoryPurgeDirection: Equatable, Sendable {
  case lock
  case unlock
}

/// The object-record shape visible to purge marking after the memory binding
/// has already proved that the koid is a live Memory object. Unsupported
/// physical/code shapes and a corrupt missing object record both make the
/// object operation absent and therefore BadState; the cases stay distinct
/// because correct composition can produce only the former.
public enum MemoryPurgeObjectEvidence: Equatable, Sendable {
  case missingRecord
  case unsupportedKind
  /// `backingPresent` is the exact whole-object scan result used when a
  /// volatile object is linked. `contentsLost` is the purge epoch consumed
  /// by lock; it is not consulted by unlock.
  case purgeable(backingPresent: Bool, contentsLost: Bool)
}

public struct MemoryPurgeEvidence: Equatable, Sendable {
  public var resolution: MemoryObjectResolutionEvidence
  public var discardableCreationState: Bool
  public var object: MemoryPurgeObjectEvidence
  /// Sealing does not make purge marking fail, but it prevents a newly
  /// volatile backed object from entering reclaim membership.
  public var objectSealed: Bool
  /// Prior list membership is memory evidence because `linkVolatileObject`
  /// is a no-op for an already linked object rather than unlinking it.
  public var alreadyVolatileLinked: Bool

  public init(
    resolution: MemoryObjectResolutionEvidence = .present(objectAlive: true, rights: 0),
    discardableCreationState: Bool = true,
    object: MemoryPurgeObjectEvidence = .purgeable(backingPresent: true, contentsLost: false),
    objectSealed: Bool = false,
    alreadyVolatileLinked: Bool = false
  ) {
    self.resolution = resolution
    self.discardableCreationState = discardableCreationState
    self.object = object
    self.objectSealed = objectSealed
    self.alreadyVolatileLinked = alreadyVolatileLinked
  }
}

public enum MemoryPurgeOutcome: Equatable, Sendable {
  /// Lock always clears the purge epoch. The Boolean is exactly the survival
  /// bit returned in the first result word: false means backing was lost
  /// while the object was volatile.
  case locked(contentsSurvived: Bool)
  case unlocked
  case refused(SyscallErrorCode)
}

public enum MemoryPurgeStep: Equatable, Sendable {
  case resolveMemoryObject
  case validateDiscardableCreationState
  case inspectPurgeableObject
  case unlinkVolatileMembership
  case consumeAndClearLossEpoch
  case markVolatile
  case scanWholeObjectBacking
  case linkVolatileMembership
}

public struct MemoryPurgePlan: Equatable, Sendable {
  public var outcome: MemoryPurgeOutcome
  public var steps: [MemoryPurgeStep]
  /// Whether the operation ends with the object linked in volatile reclaim
  /// membership. Lock always ends unlinked; unlock links exactly when the
  /// whole-object backing scan found resident, compressed, swapped or
  /// file-cache backing.
  public var volatileReclaimListed: Bool
  /// Whether a loss epoch was consumed and cleared. Only lock performs this
  /// edge; unlock preserves any already recorded loss until a later lock.
  public var lossEpochConsumed: Bool

  public init(
    outcome: MemoryPurgeOutcome,
    steps: [MemoryPurgeStep],
    volatileReclaimListed: Bool = false,
    lossEpochConsumed: Bool = false
  ) {
    self.outcome = outcome
    self.steps = steps
    self.volatileReclaimListed = volatileReclaimListed
    self.lossEpochConsumed = lossEpochConsumed
  }
}

/// Evaluate lock or unlock after fixed argument-count validation. Unlock's
/// Internal branch in the production provider is unreachable for a purgeable
/// object because volatile marking cannot fail once the object shape is
/// accepted; unsupported or corrupt object shape is the earlier BadState
/// edge. The oracle therefore has no evidence case that would falsely make
/// volatile marking fallible.
public func assessMemoryPurgeWire(
  direction: MemoryPurgeDirection,
  evidence: MemoryPurgeEvidence
) -> MemoryPurgePlan {
  var steps: [MemoryPurgeStep] = [.resolveMemoryObject]
  switch evidence.resolution {
  case .missing:
    return MemoryPurgePlan(outcome: .refused(.invalidHandle), steps: steps)
  case .wrongType:
    return MemoryPurgePlan(outcome: .refused(.wrongType), steps: steps)
  case .lackingRights:
    return MemoryPurgePlan(outcome: .refused(.accessDenied), steps: steps)
  case .present(let objectAlive, _):
    guard objectAlive else {
      return MemoryPurgePlan(outcome: .refused(.internal), steps: steps)
    }
  }

  steps.append(.validateDiscardableCreationState)
  guard evidence.discardableCreationState else {
    return MemoryPurgePlan(outcome: .refused(.badState), steps: steps)
  }

  steps.append(.inspectPurgeableObject)
  guard case .purgeable(let backingPresent, let contentsLost) = evidence.object else {
    return MemoryPurgePlan(outcome: .refused(.badState), steps: steps)
  }

  switch direction {
  case .lock:
    steps.append(.unlinkVolatileMembership)
    steps.append(.consumeAndClearLossEpoch)
    return MemoryPurgePlan(
      outcome: .locked(contentsSurvived: !contentsLost),
      steps: steps,
      volatileReclaimListed: false,
      lossEpochConsumed: true)
  case .unlock:
    steps.append(.markVolatile)
    steps.append(.scanWholeObjectBacking)
    if backingPresent {
      steps.append(.linkVolatileMembership)
    }
    return MemoryPurgePlan(
      outcome: .unlocked,
      steps: steps,
      volatileReclaimListed: evidence.alreadyVolatileLinked
        || (backingPresent && !evidence.objectSealed),
      lossEpochConsumed: false)
  }
}
