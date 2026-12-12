import TarwinSyscallExact

/// Exact mutable-evidence edges of `Memory.map` after the fixed operand
/// validation of `MemoryAddressEdges`. The plans bind ordering a direct trap
/// issuer can observe: Memory before File source resolution, backing
/// acquisition consumption, object extent and backing protection before
/// placement, dynamic placement before allocation, writable translation
/// withdrawal before a private clone, mapping ownership accounting before
/// address-space insertion, and exact rollback or retained-cleanup ownership
/// when publication fails. Pager contents, allocator policy and architecture
/// page-table mechanics remain memory implementation evidence.

private let memoryMapRightRead: UInt64 = 1 << 2
private let memoryMapRightWrite: UInt64 = 1 << 3
private let memoryMapRightMap: UInt64 = 1 << 4
private let memoryMapRightExecute: UInt64 = 1 << 5

/// Whether rollback destruction of a newly created or cloned object
/// completed. When destruction fails production deliberately keeps a
/// zero-byte internal cleanup record rather than losing compressed, swap or
/// pager ownership.
public enum MemoryMapObjectDisposalEvidence: Equatable, Sendable {
  case destroyed
  case retainedForCleanup
}

/// How a File backing acquisition is consumed by one map attempt. Memory
/// sources have no acquisition and therefore use `.none`.
public enum MemoryMapBackingConsumption: Equatable, Sendable {
  case none
  case released
  case retainedUnpublished
  case publishedInMapping
}

/// Evidence for the terminal publication path of a newly owned object. The
/// same edge is used by a private Memory clone and by a file object or its
/// private clone; an ordinary shared Memory mapping does not create a new
/// object and does not use this path.
public struct MemoryMapPublicationEvidence: Equatable, Sendable {
  public var objectPresent: Bool
  public var objectPermitsProtection: Bool
  public var mappingAccountingReserved: Bool
  public var placementSucceeds: Bool
  public var internalRecordPublished: Bool
  /// Whether the rollback unmap completed when internal-record publication
  /// failed. Production deliberately cannot turn rollback failure into a
  /// different syscall error, but the fresh mapping may remain observable.
  public var rollbackMappingCompletes: Bool
  public var disposal: MemoryMapObjectDisposalEvidence

  public init(
    objectPresent: Bool = true,
    objectPermitsProtection: Bool = true,
    mappingAccountingReserved: Bool = true,
    placementSucceeds: Bool = true,
    internalRecordPublished: Bool = true,
    rollbackMappingCompletes: Bool = true,
    disposal: MemoryMapObjectDisposalEvidence = .destroyed
  ) {
    self.objectPresent = objectPresent
    self.objectPermitsProtection = objectPermitsProtection
    self.mappingAccountingReserved = mappingAccountingReserved
    self.placementSucceeds = placementSucceeds
    self.internalRecordPublished = internalRecordPublished
    self.rollbackMappingCompletes = rollbackMappingCompletes
    self.disposal = disposal
  }
}

/// Memory-object branch evidence. The shared path uses the extent, protection,
/// placement, accounting and insertion fields directly. The private path first
/// clones the whole object and then uses `publication` for the clone.
public struct MemoryMapMemoryObjectEvidence: Equatable, Sendable {
  /// The object identity a private clone's internal record publishes to
  /// Memory.query, and whether that record inherits the source's NoCommit
  /// contract. Neither is consumed by the shared mapping path.
  public var queryKoid: UInt64
  public var noCommit: Bool
  public var extentContained: Bool
  public var objectPresent: Bool
  public var objectPermitsProtection: Bool
  /// Nil is required exactly for a fixed mapping. Non-fixed mappings carry
  /// the same hint/drawn/fallback evidence as dynamic reservation placement.
  public var dynamicPlacement: MemoryPlacementEvidence?
  public var mappingAccountingReserved: Bool
  public var mappingPlacementSucceeds: Bool
  public var privateInternalSlotAvailable: Bool
  public var privateParentGeometryPresent: Bool
  public var privateWritableTranslationRevocation: MemoryTranslationEvidence
  public var privateCloneCreated: Bool
  public var publication: MemoryMapPublicationEvidence

  public init(
    queryKoid: UInt64 = 11,
    noCommit: Bool = false,
    extentContained: Bool = true,
    objectPresent: Bool = true,
    objectPermitsProtection: Bool = true,
    dynamicPlacement: MemoryPlacementEvidence? = .fit(base: 0x8000, source: .hint),
    mappingAccountingReserved: Bool = true,
    mappingPlacementSucceeds: Bool = true,
    privateInternalSlotAvailable: Bool = true,
    privateParentGeometryPresent: Bool = true,
    privateWritableTranslationRevocation: MemoryTranslationEvidence = .completed,
    privateCloneCreated: Bool = true,
    publication: MemoryMapPublicationEvidence = MemoryMapPublicationEvidence()
  ) {
    self.queryKoid = queryKoid
    self.noCommit = noCommit
    self.extentContained = extentContained
    self.objectPresent = objectPresent
    self.objectPermitsProtection = objectPermitsProtection
    self.dynamicPlacement = dynamicPlacement
    self.mappingAccountingReserved = mappingAccountingReserved
    self.mappingPlacementSucceeds = mappingPlacementSucceeds
    self.privateInternalSlotAvailable = privateInternalSlotAvailable
    self.privateParentGeometryPresent = privateParentGeometryPresent
    self.privateWritableTranslationRevocation = privateWritableTranslationRevocation
    self.privateCloneCreated = privateCloneCreated
    self.publication = publication
  }
}

/// The terminal state of the cleanup attempt after a private file parent
/// cannot be destroyed. The parent is chained behind its clone so the clone
/// must be reclaimed first; only complete reclamation releases the backing
/// acquisition immediately. Record insertion failure and every retained
/// object keep the acquisition unpublished.
public enum MemoryMapFailedParentCleanupEvidence: Equatable, Sendable {
  case recordsUnavailable
  case retained
  case cloneReclaimedParentRetained
  case bothReclaimed
}

/// File-backed branch evidence after the File backing acquisition succeeded.
/// `backingSize` is measured pager evidence; the assessor independently owns
/// the rounding and machine-width geometry. Slot count is numeric because a
/// private file mapping needs exactly two internal records while a shared
/// file mapping needs one.
public struct MemoryMapFileEvidence: Equatable, Sendable {
  /// The File object identity the internal record publishes to Memory.query.
  public var queryKoid: UInt64
  public var backingSize: UInt64
  /// Nil is required exactly for a fixed mapping; otherwise this is the same
  /// hint/drawn/fallback placement evidence as a Memory source uses.
  public var dynamicPlacement: MemoryPlacementEvidence?
  public var internalSlotsAvailable: Int
  public var fileObjectCreated: Bool
  public var privateCloneCreated: Bool
  public var fileObjectDisposal: MemoryMapObjectDisposalEvidence
  public var privateParentDestroyed: Bool
  public var privateParentCleanup: MemoryMapFailedParentCleanupEvidence
  public var publication: MemoryMapPublicationEvidence

  public init(
    queryKoid: UInt64 = 21,
    backingSize: UInt64 = 4096,
    dynamicPlacement: MemoryPlacementEvidence? = .fit(base: 0x8000, source: .hint),
    internalSlotsAvailable: Int = 2,
    fileObjectCreated: Bool = true,
    privateCloneCreated: Bool = true,
    fileObjectDisposal: MemoryMapObjectDisposalEvidence = .destroyed,
    privateParentDestroyed: Bool = true,
    privateParentCleanup: MemoryMapFailedParentCleanupEvidence = .bothReclaimed,
    publication: MemoryMapPublicationEvidence = MemoryMapPublicationEvidence()
  ) {
    self.queryKoid = queryKoid
    self.backingSize = backingSize
    self.dynamicPlacement = dynamicPlacement
    self.internalSlotsAvailable = internalSlotsAvailable
    self.fileObjectCreated = fileObjectCreated
    self.privateCloneCreated = privateCloneCreated
    self.fileObjectDisposal = fileObjectDisposal
    self.privateParentDestroyed = privateParentDestroyed
    self.privateParentCleanup = privateParentCleanup
    self.publication = publication
  }
}

/// The exact result of resolving the source capability. A wrong-type Memory
/// probe is the only case that proceeds to File; access denial and absence of
/// the first probe do not fall through. `vanishedAfterMemoryTypeMismatch` is
/// the narrow race in which the second File probe no longer finds the name.
public enum MemoryMapMutableEvidence: Equatable, Sendable {
  case missing
  case memoryAccessDenied
  case wrongType
  case vanishedAfterMemoryTypeMismatch
  case fileAccessDenied
  case fileBackingUnavailable
  case memory(objectAlive: Bool, rights: UInt64, behavior: MemoryMapMemoryObjectEvidence)
  case file(rights: UInt64, behavior: MemoryMapFileEvidence)
}

/// Internal ownership published by a successful newly-owned map. Shared
/// Memory mappings have no such record; private Memory clones carry the
/// source query identity and NoCommit contract, while file objects carry the
/// File query identity and never inherit Memory NoCommit.
public enum MemoryMapInternalOwnership: Equatable, Sendable {
  case none
  case published(queryKoid: UInt64, noCommit: Bool)
}

public enum MemoryMapOutcome: Equatable, Sendable {
  case mapped(base: UInt64, readRight: Bool, writeRight: Bool, executeRight: Bool)
  case refused(SyscallErrorCode)
}

public enum MemoryMapStep: Equatable, Sendable {
  case cleanupRetiredInternalObjects
  case resolveMemorySource
  case resolveFileSource
  case acquireFileBacking
  case validateObjectExtent
  case validateObjectProtection
  case validateFileBackingGeometry
  case selectPlacement
  case reserveMappingAccounting
  case placeMapping
  case noteSharedMapping
  case reservePrivateInternalSlot
  case inspectPrivateParentGeometry
  case revokeWritableTranslations
  case cloneSourceObject
  case reserveFileInternalSlots
  case createFileObject
  case cloneFileObject
  case destroyFileParent
  case preserveFailedParentAndClone
  case validateNewObjectProtection
  case publishInternalObjectRecord
  case rollbackMapping
  case rollbackMappingAccounting
  case discardUnpublishedObject
  case retainUnpublishedObjectForCleanup
  case releaseFileBacking
}

public struct MemoryMapPlan: Equatable, Sendable {
  public var outcome: MemoryMapOutcome
  public var backingConsumption: MemoryMapBackingConsumption
  public var internalOwnership: MemoryMapInternalOwnership
  /// A newly created or cloned object remained in zero-byte cleanup ownership
  /// after the syscall refused. Shared source objects are never consumed this
  /// way; only objects created for the map can be.
  public var unpublishedObjectRetained: Bool
  /// Internal publication failure after address-space insertion could not
  /// roll the fresh mapping back. The syscall still refuses, but the mapping
  /// remains observable; this is explicit rather than hidden by the error.
  public var failedMappingRetained: Bool
  public var steps: [MemoryMapStep]

  public init(
    outcome: MemoryMapOutcome,
    backingConsumption: MemoryMapBackingConsumption = .none,
    internalOwnership: MemoryMapInternalOwnership = .none,
    unpublishedObjectRetained: Bool = false,
    failedMappingRetained: Bool = false,
    steps: [MemoryMapStep]
  ) {
    self.outcome = outcome
    self.backingConsumption = backingConsumption
    self.internalOwnership = internalOwnership
    self.unpublishedObjectRetained = unpublishedObjectRetained
    self.failedMappingRetained = failedMappingRetained
    self.steps = steps
  }
}

private struct MemoryMapAssessmentState {
  var steps: [MemoryMapStep] = []
  var backingConsumption: MemoryMapBackingConsumption = .none
  var internalOwnership: MemoryMapInternalOwnership = .none
  var unpublishedObjectRetained = false
  var failedMappingRetained = false

  func finish(_ outcome: MemoryMapOutcome) -> MemoryMapPlan {
    MemoryMapPlan(
      outcome: outcome,
      backingConsumption: backingConsumption,
      internalOwnership: internalOwnership,
      unpublishedObjectRetained: unpublishedObjectRetained,
      failedMappingRetained: failedMappingRetained,
      steps: steps)
  }
}

private func memoryMapRequiredRights(_ facts: MemoryMapWireFacts) -> UInt64 {
  var need = memoryMapRightMap
  if facts.requiresReadRight { need |= memoryMapRightRead }
  if facts.requiresWriteRight { need |= memoryMapRightWrite }
  if facts.requiresExecuteRight { need |= memoryMapRightExecute }
  return need
}

private func memoryMapRightsConsistent(_ rights: UInt64, facts: MemoryMapWireFacts) -> Bool {
  rights & memoryMapRequiredRights(facts) == memoryMapRequiredRights(facts)
}

private func memoryMapStoredRights(
  _ rights: UInt64, privateCopy: Bool
) -> (read: Bool, write: Bool, execute: Bool) {
  (
    read: rights & memoryMapRightRead != 0,
    write: privateCopy || rights & memoryMapRightWrite != 0,
    execute: rights & memoryMapRightExecute != 0
  )
}

/// Resolve dynamic placement evidence for a non-fixed map. The source/hint
/// consistency rule is the reservation placement rule exactly; inconsistent
/// composition evidence is Internal rather than user behavior.
private func memoryMapDynamicBase(
  hint: UInt64, evidence: MemoryPlacementEvidence
) -> (base: UInt64?, error: SyscallErrorCode?) {
  switch evidence {
  case .fit(_, let source):
    guard (hint != 0) == (source == .hint) else { return (nil, .internal) }
  case .entropyUnavailable:
    guard hint == 0 else { return (nil, .internal) }
  case .noFit:
    break
  }
  switch evidence {
  case .fit(let base, _):
    return (base, nil)
  case .noFit, .entropyUnavailable:
    return (nil, .outOfMemory)
  }
}

private func memoryMapDisposeNewObject(
  _ state: inout MemoryMapAssessmentState
) {
  state.steps.append(.discardUnpublishedObject)
}

private func memoryMapFinishDisposal(
  _ state: inout MemoryMapAssessmentState,
  disposal: MemoryMapObjectDisposalEvidence,
  backing: Bool
) {
  if disposal == .retainedForCleanup {
    state.steps.append(.retainUnpublishedObjectForCleanup)
    state.unpublishedObjectRetained = true
    if backing { state.backingConsumption = .retainedUnpublished }
  } else if backing {
    state.steps.append(.releaseFileBacking)
    state.backingConsumption = .released
  }
}

/// Evaluate the publication path shared by objects newly owned by a map:
/// private Memory clones and file objects or clones. Every failure destroys
/// or retains exactly that new object; the source Memory object itself is
/// never consumed. Mapping ownership accounting is reserved before insertion
/// and rolled back after insertion failure. Internal-record failure after
/// insertion attempts rollback in the opposite order and deliberately keeps
/// the same user-visible error even if rollback cannot complete.
private func assessMemoryMapNewObjectPublication(
  facts: MemoryMapWireFacts,
  base: UInt64,
  evidence: MemoryMapPublicationEvidence,
  backing: Bool,
  ownership: MemoryMapInternalOwnership,
  state: inout MemoryMapAssessmentState
) -> SyscallErrorCode? {
  state.steps.append(.validateNewObjectProtection)
  if !evidence.objectPresent {
    memoryMapDisposeNewObject(&state)
    memoryMapFinishDisposal(&state, disposal: evidence.disposal, backing: backing)
    return .internal
  }
  if !evidence.objectPermitsProtection {
    memoryMapDisposeNewObject(&state)
    memoryMapFinishDisposal(&state, disposal: evidence.disposal, backing: backing)
    return .accessDenied
  }

  state.steps.append(.reserveMappingAccounting)
  guard evidence.mappingAccountingReserved else {
    memoryMapDisposeNewObject(&state)
    memoryMapFinishDisposal(&state, disposal: evidence.disposal, backing: backing)
    return .quotaExceeded
  }

  state.steps.append(.placeMapping)
  guard evidence.placementSucceeds else {
    state.steps.append(.rollbackMappingAccounting)
    memoryMapDisposeNewObject(&state)
    memoryMapFinishDisposal(&state, disposal: evidence.disposal, backing: backing)
    return facts.fixed ? .alreadyExists : .outOfMemory
  }

  state.steps.append(.publishInternalObjectRecord)
  guard evidence.internalRecordPublished else {
    state.steps.append(.rollbackMapping)
    if !evidence.rollbackMappingCompletes { state.failedMappingRetained = true }
    state.steps.append(.rollbackMappingAccounting)
    memoryMapDisposeNewObject(&state)
    memoryMapFinishDisposal(&state, disposal: evidence.disposal, backing: backing)
    return .internal
  }

  if backing { state.backingConsumption = .publishedInMapping }
  state.internalOwnership = ownership
  _ = base
  return nil
}

/// Evaluate `Memory.map` after fixed operand validation. Source resolution is
/// exact: Memory absence or Memory access denial never falls through to File,
/// while a Memory type mismatch does. The map attempt consumes a File backing
/// acquisition on every outcome. A shared Memory map never consumes its source
/// object; private Memory and every File map create or clone an object whose
/// rollback ownership is explicit.
public func assessMemoryMapMutableWire(
  facts: MemoryMapWireFacts,
  objectOffset: UInt64,
  length: UInt64,
  hint: UInt64,
  machinePageSize: UInt64,
  evidence: MemoryMapMutableEvidence
) -> MemoryMapPlan {
  var state = MemoryMapAssessmentState()
  state.steps.append(.cleanupRetiredInternalObjects)
  state.steps.append(.resolveMemorySource)

  func finish(_ outcome: MemoryMapOutcome) -> MemoryMapPlan { state.finish(outcome) }

  let memoryRights: UInt64
  let memoryBehavior: MemoryMapMemoryObjectEvidence?
  let fileRights: UInt64
  let fileBehavior: MemoryMapFileEvidence?

  switch evidence {
  case .missing:
    return finish(.refused(.invalidHandle))
  case .memoryAccessDenied:
    return finish(.refused(.accessDenied))
  case .wrongType:
    state.steps.append(.resolveFileSource)
    return finish(.refused(.wrongType))
  case .vanishedAfterMemoryTypeMismatch:
    state.steps.append(.resolveFileSource)
    return finish(.refused(.invalidHandle))
  case .fileAccessDenied:
    state.steps.append(.resolveFileSource)
    return finish(.refused(.accessDenied))
  case .fileBackingUnavailable:
    state.steps.append(.resolveFileSource)
    state.steps.append(.acquireFileBacking)
    return finish(.refused(.internal))
  case .memory(let objectAlive, let rights, let behavior):
    memoryRights = rights
    memoryBehavior = behavior
    fileRights = 0
    fileBehavior = nil
    guard objectAlive else { return finish(.refused(.internal)) }
  case .file(let rights, let behavior):
    state.steps.append(.resolveFileSource)
    state.steps.append(.acquireFileBacking)
    memoryRights = 0
    memoryBehavior = nil
    fileRights = rights
    fileBehavior = behavior
  }

  if let behavior = memoryBehavior {
    guard memoryMapRightsConsistent(memoryRights, facts: facts) else {
      return finish(.refused(.internal))
    }
    let rights = memoryMapStoredRights(memoryRights, privateCopy: facts.privateCopy)

    state.steps.append(.validateObjectExtent)
    guard behavior.extentContained else { return finish(.refused(.outOfRange)) }

    if !facts.privateCopy {
      state.steps.append(.validateObjectProtection)
      guard behavior.objectPresent else { return finish(.refused(.internal)) }
      guard behavior.objectPermitsProtection else { return finish(.refused(.accessDenied)) }
    }

    state.steps.append(.selectPlacement)
    let base: UInt64
    if facts.fixed {
      guard behavior.dynamicPlacement == nil else { return finish(.refused(.internal)) }
      base = hint
    } else {
      guard let placement = behavior.dynamicPlacement else { return finish(.refused(.internal)) }
      let selected = memoryMapDynamicBase(hint: hint, evidence: placement)
      if let error = selected.error { return finish(.refused(error)) }
      guard let selectedBase = selected.base else { return finish(.refused(.outOfMemory)) }
      base = selectedBase
    }

    if !facts.privateCopy {
      state.steps.append(.reserveMappingAccounting)
      guard behavior.mappingAccountingReserved else { return finish(.refused(.quotaExceeded)) }
      state.steps.append(.placeMapping)
      guard behavior.mappingPlacementSucceeds else {
        state.steps.append(.rollbackMappingAccounting)
        return finish(.refused(facts.fixed ? .alreadyExists : .outOfMemory))
      }
      state.steps.append(.noteSharedMapping)
      return finish(
        .mapped(
          base: base, readRight: rights.read, writeRight: rights.write,
          executeRight: rights.execute))
    }

    state.steps.append(.reservePrivateInternalSlot)
    guard behavior.privateInternalSlotAvailable else { return finish(.refused(.outOfMemory)) }
    state.steps.append(.inspectPrivateParentGeometry)
    guard behavior.privateParentGeometryPresent else { return finish(.refused(.outOfMemory)) }
    state.steps.append(.revokeWritableTranslations)
    guard behavior.privateWritableTranslationRevocation == .completed else {
      return finish(.refused(.outOfMemory))
    }
    state.steps.append(.cloneSourceObject)
    guard behavior.privateCloneCreated else { return finish(.refused(.outOfMemory)) }

    if let error = assessMemoryMapNewObjectPublication(
      facts: facts, base: base, evidence: behavior.publication, backing: false,
      ownership: .published(queryKoid: behavior.queryKoid, noCommit: behavior.noCommit),
      state: &state)
    {
      return finish(.refused(error))
    }
    return finish(
      .mapped(
        base: base, readRight: rights.read, writeRight: rights.write,
        executeRight: rights.execute))
  }

  guard let file = fileBehavior else { return finish(.refused(.internal)) }
  guard memoryMapRightsConsistent(fileRights, facts: facts) else {
    return finish(.refused(.internal))
  }
  let rights = memoryMapStoredRights(fileRights, privateCopy: facts.privateCopy)

  state.steps.append(.validateFileBackingGeometry)
  guard file.backingSize <= UInt64.max - (machinePageSize - 1) else {
    state.steps.append(.releaseFileBacking)
    state.backingConsumption = .released
    return finish(.refused(.outOfRange))
  }
  let pages = file.backingSize / machinePageSize
    + (file.backingSize % machinePageSize == 0 ? 0 : 1)
  guard pages <= UInt64(Int.max) else {
    state.steps.append(.releaseFileBacking)
    state.backingConsumption = .released
    return finish(.refused(.outOfRange))
  }
  let objectBytes = pages * machinePageSize
  guard objectOffset <= objectBytes, length <= objectBytes - objectOffset else {
    state.steps.append(.releaseFileBacking)
    state.backingConsumption = .released
    return finish(.refused(.outOfRange))
  }

  state.steps.append(.selectPlacement)
  let base: UInt64
  if facts.fixed {
    guard file.dynamicPlacement == nil else { return finish(.refused(.internal)) }
    base = hint
  } else {
    guard let placement = file.dynamicPlacement else { return finish(.refused(.internal)) }
    let selected = memoryMapDynamicBase(hint: hint, evidence: placement)
    if let error = selected.error {
      state.steps.append(.releaseFileBacking)
      state.backingConsumption = .released
      return finish(.refused(error))
    }
    guard let selectedBase = selected.base else {
      state.steps.append(.releaseFileBacking)
      state.backingConsumption = .released
      return finish(.refused(.outOfMemory))
    }
    base = selectedBase
  }

  state.steps.append(.reserveFileInternalSlots)
  guard file.internalSlotsAvailable >= (facts.privateCopy ? 2 : 1) else {
    state.steps.append(.releaseFileBacking)
    state.backingConsumption = .released
    return finish(.refused(.outOfMemory))
  }

  state.steps.append(.createFileObject)
  guard file.fileObjectCreated else {
    state.steps.append(.releaseFileBacking)
    state.backingConsumption = .released
    return finish(.refused(.outOfMemory))
  }

  if facts.privateCopy {
    state.steps.append(.cloneFileObject)
    guard file.privateCloneCreated else {
      memoryMapDisposeNewObject(&state)
      memoryMapFinishDisposal(&state, disposal: file.fileObjectDisposal, backing: true)
      return finish(.refused(.outOfMemory))
    }
    state.steps.append(.destroyFileParent)
    guard file.privateParentDestroyed else {
      state.steps.append(.preserveFailedParentAndClone)
      if file.privateParentCleanup != .recordsUnavailable {
        state.steps.append(.cleanupRetiredInternalObjects)
      }
      switch file.privateParentCleanup {
      case .bothReclaimed:
        state.steps.append(.releaseFileBacking)
        state.backingConsumption = .released
      case .recordsUnavailable, .retained, .cloneReclaimedParentRetained:
        state.backingConsumption = .retainedUnpublished
        state.unpublishedObjectRetained = true
      }
      return finish(.refused(.internal))
    }
  }

  if let error = assessMemoryMapNewObjectPublication(
    facts: facts, base: base, evidence: file.publication, backing: true,
    ownership: .published(queryKoid: file.queryKoid, noCommit: false),
    state: &state)
  {
    return finish(.refused(error))
  }
  return finish(
    .mapped(
      base: base, readRight: rights.read, writeRight: rights.write,
      executeRight: rights.execute))
}
