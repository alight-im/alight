import TarwinSyscallExact

/// Exact mutable-evidence edges of the Memory object lifecycle after the fixed
/// operand validation of `ObjectMemoryEdges`: `Memory.create`, `Memory.resize`,
/// `Memory.slice`, `Memory.read` and `Memory.write`. These plans record the
/// ordering a direct trap issuer can observe through handle publication,
/// rollback, object-size and backing state: retired-object cleanup before
/// binding reservation, object construction before minting, mint discard before
/// unpublished-binding abandonment, translation withdrawal before copy-on-write
/// slice construction, truncation conflict inspection before resize mutation,
/// and per-512-byte data-copy partial progress in production chunk order.
/// Object allocation policy, backing representation and table architecture
/// remain memory implementation evidence.

/// The handle-table and object-liveness evidence shared by lifecycle calls
/// that receive a memory-object capability. `rights` is the exact ceiling the
/// resolved table entry carries; lifecycle assessors use it only where wire
/// behavior inherits or requires a right.
public enum MemoryObjectResolutionEvidence: Equatable, Sendable {
  case missing
  case wrongType
  case lackingRights
  case present(objectAlive: Bool, rights: UInt64)
}

private func memoryObjectResolutionError(
  _ evidence: MemoryObjectResolutionEvidence
) -> SyscallErrorCode? {
  switch evidence {
  case .missing:
    return .invalidHandle
  case .wrongType:
    return .wrongType
  case .lackingRights:
    return .accessDenied
  case .present(let objectAlive, _):
    return objectAlive ? nil : .internal
  }
}

/// The minting half of object publication. A failure is a fixed handle-table
/// capacity exhaustion, independent of the already-created object.
public enum MemoryObjectMintEvidence: Equatable, Sendable {
  case minted(handle: UInt64)
  case failed
}

/// Publication is the point at which a new memory object becomes visible.
/// When publication fails, production first tries to discard the minted local
/// handle. The unpublished binding is abandoned only when that discard is
/// complete; the binding is otherwise deliberately retained rather than
/// leaked into a caller-visible handle table entry.
public enum MemoryObjectPublicationEvidence: Equatable, Sendable {
  case published
  case failed(discardMintedHandle: Bool)
}

public struct MemoryObjectCreateEvidence: Equatable, Sendable {
  public var callerHasDriverEntitlement: Bool
  public var bindingReserved: Bool
  public var objectCreated: Bool
  public var discardableMarkingSucceeds: Bool
  public var mint: MemoryObjectMintEvidence
  public var publication: MemoryObjectPublicationEvidence

  public init(
    callerHasDriverEntitlement: Bool = true,
    bindingReserved: Bool = true,
    objectCreated: Bool = true,
    discardableMarkingSucceeds: Bool = true,
    mint: MemoryObjectMintEvidence = .minted(handle: 1),
    publication: MemoryObjectPublicationEvidence = .published
  ) {
    self.callerHasDriverEntitlement = callerHasDriverEntitlement
    self.bindingReserved = bindingReserved
    self.objectCreated = objectCreated
    self.discardableMarkingSucceeds = discardableMarkingSucceeds
    self.mint = mint
    self.publication = publication
  }
}

public enum MemoryObjectCreateOutcome: Equatable, Sendable {
  case created(handle: UInt64)
  case refused(SyscallErrorCode)
}

public enum MemoryObjectCreateStep: Equatable, Sendable {
  case validateContiguousEntitlement
  case reclaimRetiredObjects
  case reserveBinding
  case createObject
  case cancelEmptyReservation
  case attachObject
  case markDiscardable
  case mintHandle
  case publishBinding
  case discardMintedHandle
  case abandonUnpublishedBinding
  case reclaimAbandonedObjects
}

public struct MemoryObjectCreatePlan: Equatable, Sendable {
  public var outcome: MemoryObjectCreateOutcome
  public var steps: [MemoryObjectCreateStep]

  public init(outcome: MemoryObjectCreateOutcome, steps: [MemoryObjectCreateStep]) {
    self.outcome = outcome
    self.steps = steps
  }
}

/// The exact construction edge of `Memory.create`. Retired objects are
/// reclaimed before fixed binding storage is spent. Object creation failure
/// cancels only the empty reservation; discardable-marking and mint failure
/// abandon the whole unpublished binding. Publication failure is the later
/// ownership edge: discard of the minted handle is attempted first and the
/// unpublished binding is abandoned only when that discard completed.
public func assessMemoryObjectCreateWire(
  contiguous: Bool,
  discardable: Bool,
  evidence: MemoryObjectCreateEvidence
) -> MemoryObjectCreatePlan {
  var steps: [MemoryObjectCreateStep] = []

  if contiguous {
    steps.append(.validateContiguousEntitlement)
    guard evidence.callerHasDriverEntitlement else {
      return MemoryObjectCreatePlan(outcome: .refused(.notEntitled), steps: steps)
    }
  }

  steps.append(.reclaimRetiredObjects)
  steps.append(.reserveBinding)
  guard evidence.bindingReserved else {
    return MemoryObjectCreatePlan(outcome: .refused(.quotaExceeded), steps: steps)
  }

  steps.append(.createObject)
  guard evidence.objectCreated else {
    steps.append(.cancelEmptyReservation)
    return MemoryObjectCreatePlan(outcome: .refused(.outOfMemory), steps: steps)
  }

  steps.append(.attachObject)
  if discardable {
    steps.append(.markDiscardable)
    guard evidence.discardableMarkingSucceeds else {
      steps.append(.abandonUnpublishedBinding)
      steps.append(.reclaimAbandonedObjects)
      return MemoryObjectCreatePlan(outcome: .refused(.internal), steps: steps)
    }
  }

  steps.append(.mintHandle)
  let handle: UInt64
  switch evidence.mint {
  case .minted(let minted):
    handle = minted
  case .failed:
    steps.append(.abandonUnpublishedBinding)
    steps.append(.reclaimAbandonedObjects)
    return MemoryObjectCreatePlan(outcome: .refused(.quotaExceeded), steps: steps)
  }

  steps.append(.publishBinding)
  switch evidence.publication {
  case .published:
    return MemoryObjectCreatePlan(outcome: .created(handle: handle), steps: steps)
  case .failed(let discardMintedHandle):
    steps.append(.discardMintedHandle)
    if discardMintedHandle {
      steps.append(.abandonUnpublishedBinding)
      steps.append(.reclaimAbandonedObjects)
    }
    return MemoryObjectCreatePlan(outcome: .refused(.internal), steps: steps)
  }
}

/// Which truncation ownership edge is occupied first in production's
/// mapped-range-then-shared-slice inspection. There is intentionally no
/// combined case: once a mapped truncated range is found, the shared-slice
/// question is not evaluated.
public enum MemoryObjectTruncationConflict: Equatable, Sendable {
  case none
  case mappedRange
  case sharedSlice
}

public struct MemoryObjectResizeEvidence: Equatable, Sendable {
  public var resolution: MemoryObjectResolutionEvidence
  public var resizable: Bool
  public var pagesRepresentable: Bool
  public var objectGeometryPresent: Bool
  public var truncationConflict: MemoryObjectTruncationConflict
  public var resizeSucceeds: Bool

  public init(
    resolution: MemoryObjectResolutionEvidence = .present(objectAlive: true, rights: 0),
    resizable: Bool = true,
    pagesRepresentable: Bool = true,
    objectGeometryPresent: Bool = true,
    truncationConflict: MemoryObjectTruncationConflict = .none,
    resizeSucceeds: Bool = true
  ) {
    self.resolution = resolution
    self.resizable = resizable
    self.pagesRepresentable = pagesRepresentable
    self.objectGeometryPresent = objectGeometryPresent
    self.truncationConflict = truncationConflict
    self.resizeSucceeds = resizeSucceeds
  }
}

public enum MemoryObjectResizeOutcome: Equatable, Sendable {
  case resized
  case refused(SyscallErrorCode)
}

public enum MemoryObjectResizeStep: Equatable, Sendable {
  case resolveMemoryObject
  case validateResizableObject
  case validateMachineGeometry
  case inspectTruncationConflicts
  case resizeObject
}

public struct MemoryObjectResizePlan: Equatable, Sendable {
  public var outcome: MemoryObjectResizeOutcome
  public var steps: [MemoryObjectResizeStep]

  public init(outcome: MemoryObjectResizeOutcome, steps: [MemoryObjectResizeStep]) {
    self.outcome = outcome
    self.steps = steps
  }
}

/// The exact mutation edge of `Memory.resize`. A growth request performs no
/// truncation-conflict lookup. A shrink refuses Busy before mutation when any
/// truncated range is mapped or any shared slice spans the boundary; the
/// mapped-range question is asked before the shared-slice question. Once those
/// ownership edges pass, object resize failure is memory evidence and is not
/// reclassified as a capability error.
public func assessMemoryObjectResizeWire(
  shrinks: Bool,
  evidence: MemoryObjectResizeEvidence
) -> MemoryObjectResizePlan {
  var steps: [MemoryObjectResizeStep] = [.resolveMemoryObject]
  if let error = memoryObjectResolutionError(evidence.resolution) {
    return MemoryObjectResizePlan(outcome: .refused(error), steps: steps)
  }

  steps.append(.validateResizableObject)
  guard evidence.resizable else {
    return MemoryObjectResizePlan(outcome: .refused(.invalidArgument), steps: steps)
  }

  steps.append(.validateMachineGeometry)
  guard evidence.pagesRepresentable, evidence.objectGeometryPresent else {
    return MemoryObjectResizePlan(outcome: .refused(.invalidArgument), steps: steps)
  }

  if shrinks {
    steps.append(.inspectTruncationConflicts)
    if evidence.truncationConflict != .none {
      return MemoryObjectResizePlan(outcome: .refused(.busy), steps: steps)
    }
  }

  steps.append(.resizeObject)
  guard evidence.resizeSucceeds else {
    return MemoryObjectResizePlan(outcome: .refused(.outOfMemory), steps: steps)
  }
  return MemoryObjectResizePlan(outcome: .resized, steps: steps)
}

public struct MemoryObjectSliceEvidence: Equatable, Sendable {
  public var resolution: MemoryObjectResolutionEvidence
  public var parentOptions: UInt64
  public var extentContained: Bool
  public var bindingReserved: Bool
  public var writableTranslationRevocation: MemoryTranslationEvidence
  public var childCreated: Bool
  public var mint: MemoryObjectMintEvidence
  public var publication: MemoryObjectPublicationEvidence

  public init(
    resolution: MemoryObjectResolutionEvidence = .present(objectAlive: true, rights: 0),
    parentOptions: UInt64 = 0,
    extentContained: Bool = true,
    bindingReserved: Bool = true,
    writableTranslationRevocation: MemoryTranslationEvidence = .completed,
    childCreated: Bool = true,
    mint: MemoryObjectMintEvidence = .minted(handle: 2),
    publication: MemoryObjectPublicationEvidence = .published
  ) {
    self.resolution = resolution
    self.parentOptions = parentOptions
    self.extentContained = extentContained
    self.bindingReserved = bindingReserved
    self.writableTranslationRevocation = writableTranslationRevocation
    self.childCreated = childCreated
    self.mint = mint
    self.publication = publication
  }
}

public enum MemoryObjectSliceOutcome: Equatable, Sendable {
  case sliced(handle: UInt64, rights: UInt64, inheritedOptions: UInt64)
  case refused(SyscallErrorCode)
}

public enum MemoryObjectSliceStep: Equatable, Sendable {
  case resolveParentObject
  case validateWindowExtent
  case cleanupRetiredObjects
  case reserveChildBinding
  case revokeWritableTranslations
  case createChildObject
  case cancelEmptyReservation
  case attachChildObject
  case mintChildHandle
  case publishChildBinding
  case discardMintedHandle
  case abandonUnpublishedBinding
  case reclaimAbandonedObjects
}

public struct MemoryObjectSlicePlan: Equatable, Sendable {
  public var outcome: MemoryObjectSliceOutcome
  public var steps: [MemoryObjectSliceStep]

  public init(outcome: MemoryObjectSliceOutcome, steps: [MemoryObjectSliceStep]) {
    self.outcome = outcome
    self.steps = steps
  }
}

/// The memory-slice inheritance ceiling. This is the exact §3.3 generic
/// creation vocabulary plus Memory's natural Map right, copied as conformance
/// evidence so the syscall oracle remains independent of the object package it
/// assesses.
private let memorySliceRightsInheritanceMask: UInt64 = 0x7df

/// DeviceShareable (bit 2) and NoCommit (bit 4) always inherit into a slice;
/// Contiguous (bit 1) additionally inherits only for a shared slice. These are
/// wire constants independently recorded by the conformance oracle.
private let memorySliceAlwaysInheritedOptionsMask: UInt64 = 0x14
private let memorySliceSharedContiguousOption: UInt64 = 0x2

/// The exact construction edge of `Memory.slice`. The requested window is
/// validated against the parent before cleanup or storage allocation. A
/// copy-on-write slice withdraws writable translations before constructing the
/// child, so a revocation or clone failure consumes no visible child object;
/// a shared slice has no revocation step. The child receives exactly the
/// parent's rights intersected with the object creation ceiling, and the
/// publication rollback edge is the same ownership order as `Memory.create`.
public func assessMemoryObjectSliceWire(
  copyOnWrite: Bool,
  evidence: MemoryObjectSliceEvidence
) -> MemoryObjectSlicePlan {
  var steps: [MemoryObjectSliceStep] = [.resolveParentObject]
  if let error = memoryObjectResolutionError(evidence.resolution) {
    return MemoryObjectSlicePlan(outcome: .refused(error), steps: steps)
  }

  steps.append(.validateWindowExtent)
  guard evidence.extentContained else {
    return MemoryObjectSlicePlan(outcome: .refused(.outOfRange), steps: steps)
  }

  steps.append(.cleanupRetiredObjects)
  steps.append(.reserveChildBinding)
  guard evidence.bindingReserved else {
    return MemoryObjectSlicePlan(outcome: .refused(.quotaExceeded), steps: steps)
  }

  if copyOnWrite {
    steps.append(.revokeWritableTranslations)
    guard evidence.writableTranslationRevocation == .completed else {
      steps.append(.cancelEmptyReservation)
      return MemoryObjectSlicePlan(outcome: .refused(.outOfMemory), steps: steps)
    }
  }

  steps.append(.createChildObject)
  guard evidence.childCreated else {
    steps.append(.cancelEmptyReservation)
    return MemoryObjectSlicePlan(outcome: .refused(.outOfMemory), steps: steps)
  }

  steps.append(.attachChildObject)
  steps.append(.mintChildHandle)
  let handle: UInt64
  switch evidence.mint {
  case .minted(let minted):
    handle = minted
  case .failed:
    steps.append(.abandonUnpublishedBinding)
    steps.append(.reclaimAbandonedObjects)
    return MemoryObjectSlicePlan(outcome: .refused(.quotaExceeded), steps: steps)
  }

  steps.append(.publishChildBinding)
  switch evidence.publication {
  case .published:
    let parentRights: UInt64
    if case .present(_, let rights) = evidence.resolution {
      parentRights = rights
    } else {
      parentRights = 0
    }
    var inheritedOptions = evidence.parentOptions & memorySliceAlwaysInheritedOptionsMask
    if !copyOnWrite {
      inheritedOptions |= evidence.parentOptions & memorySliceSharedContiguousOption
    }
    return MemoryObjectSlicePlan(
      outcome: .sliced(
        handle: handle,
        rights: parentRights & memorySliceRightsInheritanceMask,
        inheritedOptions: inheritedOptions),
      steps: steps)
  case .failed(let discardMintedHandle):
    steps.append(.discardMintedHandle)
    if discardMintedHandle {
      steps.append(.abandonUnpublishedBinding)
      steps.append(.reclaimAbandonedObjects)
    }
    return MemoryObjectSlicePlan(outcome: .refused(.internal), steps: steps)
  }
}

public enum MemoryObjectDataDirection: Equatable, Sendable {
  case read
  case write
}

/// One production 512-byte copy chunk. `userCopySucceeds` is the user-memory
/// half in whichever direction the operation needs it; `backingSucceeds` is
/// the backing object's read or write operation. The operation-specific
/// assessor applies the two halves in opposite orders for read and write.
public struct MemoryObjectCopyChunkEvidence: Equatable, Sendable {
  public var userCopySucceeds: Bool
  public var backingSucceeds: Bool

  public init(userCopySucceeds: Bool = true, backingSucceeds: Bool = true) {
    self.userCopySucceeds = userCopySucceeds
    self.backingSucceeds = backingSucceeds
  }
}

public struct MemoryObjectCopyEvidence: Equatable, Sendable {
  public var resolution: MemoryObjectResolutionEvidence
  public var extentContained: Bool
  public var objectWritable: Bool
  public var chunks: [MemoryObjectCopyChunkEvidence]

  public init(
    resolution: MemoryObjectResolutionEvidence = .present(objectAlive: true, rights: 0),
    extentContained: Bool = true,
    objectWritable: Bool = true,
    chunks: [MemoryObjectCopyChunkEvidence] = [MemoryObjectCopyChunkEvidence()]
  ) {
    self.resolution = resolution
    self.extentContained = extentContained
    self.objectWritable = objectWritable
    self.chunks = chunks
  }
}

public enum MemoryObjectCopyFailureStage: Equatable, Sendable {
  case objectResolution
  case objectExtent
  case writePermission
  case userMemory(chunk: Int)
  case backing(chunk: Int)
  case malformedEvidence(chunk: Int)
}

public enum MemoryObjectCopyOutcome: Equatable, Sendable {
  case copied(byteCount: UInt64)
  case refused(
    error: SyscallErrorCode,
    completedBytes: UInt64,
    stage: MemoryObjectCopyFailureStage
  )
}

public enum MemoryObjectCopyStep: Equatable, Sendable {
  case resolveMemoryObject
  case validateObjectExtent
  case validateWriteBackingPermission
  case copyChunk(Int)
}

public struct MemoryObjectCopyPlan: Equatable, Sendable {
  public var outcome: MemoryObjectCopyOutcome
  public var steps: [MemoryObjectCopyStep]

  public init(outcome: MemoryObjectCopyOutcome, steps: [MemoryObjectCopyStep]) {
    self.outcome = outcome
    self.steps = steps
  }
}

private func memoryObjectCopyCompletedBytes(length: UInt64, chunks: Int) -> UInt64 {
  let copied = UInt64(chunks) &* 512
  return min(length, copied)
}

/// The exact partial-progress edge of `Memory.read` and `Memory.write` after
/// the immutable user-span wire validation. Object extent is tested before a
/// write object's backing-write permission. Data motion is chunked in the
/// production 512-byte order and is not transactional: for a write the user
/// copy is proved before backing mutation in each chunk, while for a read the
/// backing bytes are produced before the user copy-out. A failure therefore
/// leaves exactly the completed earlier chunks visible and reports the failing
/// half of the current chunk; it never rolls back or retries a completed
/// prefix. Missing evidence for a chunk that the length requires is malformed
/// oracle composition, not user behavior, and is reported Internal.
public func assessMemoryObjectCopyWire(
  direction: MemoryObjectDataDirection,
  length: UInt64,
  evidence: MemoryObjectCopyEvidence
) -> MemoryObjectCopyPlan {
  var steps: [MemoryObjectCopyStep] = [.resolveMemoryObject]
  if let error = memoryObjectResolutionError(evidence.resolution) {
    return MemoryObjectCopyPlan(
      outcome: .refused(error: error, completedBytes: 0, stage: .objectResolution),
      steps: steps)
  }

  steps.append(.validateObjectExtent)
  guard evidence.extentContained else {
    return MemoryObjectCopyPlan(
      outcome: .refused(error: .outOfRange, completedBytes: 0, stage: .objectExtent),
      steps: steps)
  }

  if direction == .write && length != 0 {
    steps.append(.validateWriteBackingPermission)
    guard evidence.objectWritable else {
      return MemoryObjectCopyPlan(
        outcome: .refused(error: .accessDenied, completedBytes: 0, stage: .writePermission),
        steps: steps)
    }
  }

  let requiredWords = length / 512 + (length % 512 == 0 ? 0 : 1)
  guard requiredWords <= UInt64(Int.max) else {
    return MemoryObjectCopyPlan(
      outcome: .refused(
        error: .internal, completedBytes: 0, stage: .malformedEvidence(chunk: 0)),
      steps: steps)
  }
  let requiredChunks = Int(requiredWords)

  var completedChunks = 0
  while completedChunks < requiredChunks {
    guard completedChunks < evidence.chunks.count else {
      return MemoryObjectCopyPlan(
        outcome: .refused(
          error: .internal,
          completedBytes: memoryObjectCopyCompletedBytes(
            length: length, chunks: completedChunks),
          stage: .malformedEvidence(chunk: completedChunks)),
        steps: steps)
    }

    steps.append(.copyChunk(completedChunks))
    let chunk = evidence.chunks[completedChunks]
    if direction == .write {
      guard chunk.userCopySucceeds else {
        return MemoryObjectCopyPlan(
          outcome: .refused(
            error: .invalidArgument,
            completedBytes: memoryObjectCopyCompletedBytes(
              length: length, chunks: completedChunks),
            stage: .userMemory(chunk: completedChunks)),
          steps: steps)
      }
      guard chunk.backingSucceeds else {
        return MemoryObjectCopyPlan(
          outcome: .refused(
            error: .unsupported,
            completedBytes: memoryObjectCopyCompletedBytes(
              length: length, chunks: completedChunks),
            stage: .backing(chunk: completedChunks)),
          steps: steps)
      }
    } else {
      guard chunk.backingSucceeds else {
        return MemoryObjectCopyPlan(
          outcome: .refused(
            error: .unsupported,
            completedBytes: memoryObjectCopyCompletedBytes(
              length: length, chunks: completedChunks),
            stage: .backing(chunk: completedChunks)),
          steps: steps)
      }
      guard chunk.userCopySucceeds else {
        return MemoryObjectCopyPlan(
          outcome: .refused(
            error: .invalidArgument,
            completedBytes: memoryObjectCopyCompletedBytes(
              length: length, chunks: completedChunks),
            stage: .userMemory(chunk: completedChunks)),
          steps: steps)
      }
    }
    completedChunks += 1
  }

  return MemoryObjectCopyPlan(
    outcome: .copied(byteCount: length),
    steps: steps)
}
