import TarwinSyscallExact

/// Exact mutable-evidence edge of `Memory.setCachePolicy` after EX-275's
/// closed scalar validation. The oracle is independent of the memory object
/// table but preserves the order a direct trap issuer can observe: driver
/// entitlement precedes handle resolution, device-only policies prove device
/// backing before the cache-policy domain is resolved, every consumer of the
/// whole backing domain is withdrawn before object mutation, shared-view
/// validation is a chain walk with exact visit accounting, copy-on-write
/// separation scans ascending pages before allocation, and a failed copy can
/// leave earlier separations in place without changing policy. Backing
/// placement, page contents and architecture cache maintenance remain memory
/// implementation evidence.

public enum MemoryCachePolicyWire: UInt64, Equatable, Sendable {
  case writeBack = 0
  case writeCombining = 1
  case uncached = 2
  case device = 3

  public var requiresDeviceMemory: Bool { rawValue >= 2 }
}

/// One entry in the owner chain validated before mutation. A valid entry is
/// linked, owned by the domain owner, a shared-kind object, unsealed and below
/// the generation ceiling. Corruption evidence is deliberately split so the
/// oracle preserves whether validation failed on shape or on mutability.
public struct MemoryCachePolicySharedViewEvidence: Equatable, Sendable {
  /// Whether the chain link even names a valid object-table index. Production
  /// checks this before the entry's link, owner and kind bits.
  public var indexValid: Bool
  public var linked: Bool
  public var ownerMatches: Bool
  public var sharedKind: Bool
  public var sealed: Bool
  public var generationExhausted: Bool

  public init(
    indexValid: Bool = true,
    linked: Bool = true,
    ownerMatches: Bool = true,
    sharedKind: Bool = true,
    sealed: Bool = false,
    generationExhausted: Bool = false
  ) {
    self.indexValid = indexValid
    self.linked = linked
    self.ownerMatches = ownerMatches
    self.sharedKind = sharedKind
    self.sealed = sealed
    self.generationExhausted = generationExhausted
  }

  public var structureValid: Bool { indexValid && linked && ownerMatches && sharedKind }
  public var mutable: Bool { !sealed && !generationExhausted }
}

/// The ascending-page separation scan stops at the first ownership edge that
/// makes copy-on-write separation impossible. Nonshared frames do not appear
/// here; a scan that reaches the end carries the exact number of shared frames
/// which must be copied.
public enum MemoryCachePolicySeparationScanFailure: Equatable, Sendable {
  case fileLeasePresent(page: Int)
  case pinnedFrame(page: Int)
  case backingFailedSharedFrame(page: Int)
  case nonseparableSharedFrame(page: Int)
}

public enum MemoryCachePolicySeparationScanEvidence: Equatable, Sendable {
  case failed(MemoryCachePolicySeparationScanFailure)
  case completed(sharedCopiesRequired: Int)
}

/// Copy allocation evidence after a completed scan. `insufficientFreePages`
/// is the preflight comparison; `allocationFailed` is the later allocator
/// edge and owns however many copies were already separated. In the latter
/// case production does not roll those copies back even though policy remains
/// unchanged.
public enum MemoryCachePolicyCopyAllocationEvidence: Equatable, Sendable {
  case completed
  case allocationFailed(completedCopies: Int)
}

public struct MemoryCachePolicyEvidence: Equatable, Sendable {
  public var callerHasDriverEntitlement: Bool
  public var resolution: MemoryObjectResolutionEvidence
  /// Whether the resolved object or its backing owner is device MMIO. This is
  /// consulted only by the uncached and device policies.
  public var deviceMemory: Bool
  /// Nil domain shape is the BadState edge before revocation. When present,
  /// the pages count is the whole backing owner rather than a shared window.
  public var domainPages: Int?
  public var revocation: MemoryTranslationEvidence
  public var currentPolicy: MemoryCachePolicyWire
  public var ownerSealed: Bool
  public var ownerGenerationExhausted: Bool
  public var ownerIsMMIO: Bool
  public var ownerFileBacked: Bool
  public var ownerIsContiguous: Bool
  public var ownerIsPhysical: Bool
  public var sharedViews: [MemoryCachePolicySharedViewEvidence]
  public var separationScan: MemoryCachePolicySeparationScanEvidence
  public var freeOrdinaryPages: Int
  public var copyAllocation: MemoryCachePolicyCopyAllocationEvidence

  public init(
    callerHasDriverEntitlement: Bool = true,
    resolution: MemoryObjectResolutionEvidence = .present(objectAlive: true, rights: 0),
    deviceMemory: Bool = true,
    domainPages: Int? = 1,
    revocation: MemoryTranslationEvidence = .completed,
    currentPolicy: MemoryCachePolicyWire = .writeBack,
    ownerSealed: Bool = false,
    ownerGenerationExhausted: Bool = false,
    ownerIsMMIO: Bool = true,
    ownerFileBacked: Bool = false,
    ownerIsContiguous: Bool = false,
    ownerIsPhysical: Bool = false,
    sharedViews: [MemoryCachePolicySharedViewEvidence] = [],
    separationScan: MemoryCachePolicySeparationScanEvidence = .completed(
      sharedCopiesRequired: 0),
    freeOrdinaryPages: Int = 0,
    copyAllocation: MemoryCachePolicyCopyAllocationEvidence = .completed
  ) {
    self.callerHasDriverEntitlement = callerHasDriverEntitlement
    self.resolution = resolution
    self.deviceMemory = deviceMemory
    self.domainPages = domainPages
    self.revocation = revocation
    self.currentPolicy = currentPolicy
    self.ownerSealed = ownerSealed
    self.ownerGenerationExhausted = ownerGenerationExhausted
    self.ownerIsMMIO = ownerIsMMIO
    self.ownerFileBacked = ownerFileBacked
    self.ownerIsContiguous = ownerIsContiguous
    self.ownerIsPhysical = ownerIsPhysical
    self.sharedViews = sharedViews
    self.separationScan = separationScan
    self.freeOrdinaryPages = freeOrdinaryPages
    self.copyAllocation = copyAllocation
  }
}

public enum MemoryCachePolicyOutcome: Equatable, Sendable {
  case applied(policy: MemoryCachePolicyWire)
  case refused(SyscallErrorCode)
}

public enum MemoryCachePolicyStep: Equatable, Sendable {
  case validateDriverEntitlement
  case resolveMemoryObject
  case validateDeviceMemoryNeed
  case resolveCachePolicyDomain
  case revokeDomainTranslations
  case validateOwnerMutation
  case validateSharedViewChain
  case scanCopyOnWritePages
  case compareSeparationCopyNeed
  case separateCopyOnWriteFrames
  case mutateOwnerCachePolicy
  case mutateSharedViewCachePolicies
}

/// Residual mutation owned by an unsuccessful separation. Scan and preflight
/// failures mutate no frames. Allocator failure can leave a strict prefix of
/// the required copy-on-write separations in place; policy and generations
/// still remain unchanged.
public enum MemoryCachePolicyDamage: Equatable, Sendable {
  case none
  case separatedCopyOnWriteFrames(Int)
}

public struct MemoryCachePolicyPlan: Equatable, Sendable {
  public var outcome: MemoryCachePolicyOutcome
  public var steps: [MemoryCachePolicyStep]
  /// Exact `lastCachePolicyObjectVisits` publication once the object mutation
  /// operation is entered. It is nil for entitlement, handle, device-shape,
  /// domain-resolution and revocation failures because those are before the
  /// mutation operation.
  public var objectVisits: Int?
  public var domainPages: Int?
  public var sharedViewCount: Int
  public var policyChanged: Bool
  public var generationAdvanced: Bool
  public var damage: MemoryCachePolicyDamage

  public init(
    outcome: MemoryCachePolicyOutcome,
    steps: [MemoryCachePolicyStep],
    objectVisits: Int? = nil,
    domainPages: Int? = nil,
    sharedViewCount: Int = 0,
    policyChanged: Bool = false,
    generationAdvanced: Bool = false,
    damage: MemoryCachePolicyDamage = .none
  ) {
    self.outcome = outcome
    self.steps = steps
    self.objectVisits = objectVisits
    self.domainPages = domainPages
    self.sharedViewCount = sharedViewCount
    self.policyChanged = policyChanged
    self.generationAdvanced = generationAdvanced
    self.damage = damage
  }
}

private struct MemoryCachePolicyAssessmentState {
  var steps: [MemoryCachePolicyStep] = []
  var objectVisits: Int?
  var domainPages: Int?
  var sharedViewCount = 0
  var policyChanged = false
  var generationAdvanced = false
  var damage: MemoryCachePolicyDamage = .none

  func finish(_ outcome: MemoryCachePolicyOutcome) -> MemoryCachePolicyPlan {
    MemoryCachePolicyPlan(
      outcome: outcome,
      steps: steps,
      objectVisits: objectVisits,
      domainPages: domainPages,
      sharedViewCount: sharedViewCount,
      policyChanged: policyChanged,
      generationAdvanced: generationAdvanced,
      damage: damage)
  }
}

/// Evaluate the serialized cache-policy operation. The policy scalar itself
/// is already closed by fixed validation. Rights other than Manage do not
/// affect this operation; resolution evidence carries the exact handle table
/// failure classes shared by memory-object lifecycle calls.
public func assessMemoryCachePolicyWire(
  policy: MemoryCachePolicyWire,
  evidence: MemoryCachePolicyEvidence
) -> MemoryCachePolicyPlan {
  var state = MemoryCachePolicyAssessmentState()
  state.steps.append(.validateDriverEntitlement)
  guard evidence.callerHasDriverEntitlement else {
    return state.finish(.refused(.notEntitled))
  }

  state.steps.append(.resolveMemoryObject)
  switch evidence.resolution {
  case .missing:
    return state.finish(.refused(.invalidHandle))
  case .wrongType:
    return state.finish(.refused(.wrongType))
  case .lackingRights:
    return state.finish(.refused(.accessDenied))
  case .present(let objectAlive, _):
    guard objectAlive else { return state.finish(.refused(.internal)) }
  }

  if policy.requiresDeviceMemory {
    state.steps.append(.validateDeviceMemoryNeed)
    guard evidence.deviceMemory else {
      return state.finish(.refused(.badState))
    }
  }

  state.steps.append(.resolveCachePolicyDomain)
  guard let pages = evidence.domainPages else {
    return state.finish(.refused(.badState))
  }
  state.domainPages = pages

  if pages != 0 {
    state.steps.append(.revokeDomainTranslations)
    guard evidence.revocation == .completed else {
      return state.finish(.refused(.outOfMemory))
    }
  }

  state.steps.append(.validateOwnerMutation)
  var visits = 1
  guard !evidence.ownerSealed, !evidence.ownerGenerationExhausted else {
    state.objectVisits = visits
    return state.finish(.refused(.badState))
  }
  if evidence.ownerIsMMIO && policy == .writeBack {
    state.objectVisits = visits
    return state.finish(.refused(.badState))
  }

  state.steps.append(.validateSharedViewChain)
  var validSharedViews = 0
  for view in evidence.sharedViews {
    visits += 1
    guard view.structureValid else {
      state.objectVisits = visits
      state.sharedViewCount = validSharedViews
      return state.finish(.refused(.badState))
    }
    guard view.mutable else {
      state.objectVisits = visits
      state.sharedViewCount = validSharedViews
      return state.finish(.refused(.badState))
    }
    validSharedViews += 1
  }
  state.objectVisits = visits
  state.sharedViewCount = validSharedViews

  state.policyChanged = evidence.currentPolicy != policy
  if state.policyChanged {
    guard !evidence.ownerFileBacked else {
      return state.finish(.refused(.badState))
    }

    state.steps.append(.scanCopyOnWritePages)
    let copiesRequired: Int
    switch evidence.separationScan {
    case .failed:
      return state.finish(.refused(.badState))
    case .completed(let required):
      copiesRequired = required
    }

    state.steps.append(.compareSeparationCopyNeed)
    guard copiesRequired <= evidence.freeOrdinaryPages else {
      return state.finish(.refused(.badState))
    }
    state.steps.append(.separateCopyOnWriteFrames)
    if case .allocationFailed(let completedCopies) = evidence.copyAllocation {
      if completedCopies > 0 {
        state.damage = .separatedCopyOnWriteFrames(completedCopies)
      }
      return state.finish(.refused(.badState))
    }
  }

  state.steps.append(.mutateOwnerCachePolicy)
  if validSharedViews != 0 {
    state.steps.append(.mutateSharedViewCachePolicies)
  }
  state.generationAdvanced = true
  return state.finish(.applied(policy: policy))
}
