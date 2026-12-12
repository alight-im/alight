import TarwinSyscallExact

/// The open-mode bits a fixed `File.open` call carries on the trap.
///
/// These constants are part of the oracle rather than imported filesystem
/// vocabulary: the boundary model keeps its own copy so a direct trap issuer
/// cannot use the implementation as the only description of the wire.
public enum FileOpenModeWire {
  public static let read: UInt64 = 1 << 0
  public static let write: UInt64 = 1 << 1
  public static let append: UInt64 = 1 << 2
  public static let truncate: UInt64 = 1 << 3
  public static let noCache: UInt64 = 1 << 4
  public static let sync: UInt64 = 1 << 5
  public static let changing: UInt64 = write | append | truncate
}


/// The second object-table resolution of the node. Unlike the provider
/// preflight it asks for no rights; filesystem Read and Write authority is
/// captured handle state and is proved inside the backing open operation.
public enum FileOpenOperationNodeEvidence: Equatable, Sendable {
  case missing
  case wrongType
  case present
}

/// The shape the backing reports for a resolved `Node`.
public enum FileOpenNodeShapeEvidence: Equatable, Sendable {
  case file
  case directory
  case absentOrSymlink
}

/// What a truncating open does before any new `File` object exists.
public enum FileOpenTruncateEvidence: Equatable, Sendable {
  /// The backing atomically cut the file to zero bytes. This evidence is
  /// ignored unless the open mode requests truncation.
  case truncated
  /// Truncation failed with this already selected file-wire error. Busy,
  /// OutOfRange and backend I/O failure all reach the caller here because
  /// shrinking can be refused by mappings or by backing allocation metadata.
  case failed(UInt32)
}

/// The first attempt to allocate the file-space object and its retry.
public enum FileOpenObjectCreationEvidence: Equatable, Sendable {
  case createdFirstAttempt
  case createdAfterReclaim
  case exhaustedAfterReclaim
}

/// Whether installation in the caller's handle table names the new object.
public enum FileOpenHandleInstallEvidence: Equatable, Sendable {
  case installed(UInt64)
  case tableFull
  case invalidHandle
  case accessDenied
}

/// Independent mutable evidence visible to `File.open` after the fixed wire
/// contract has already selected a valid open mode.
///
/// `backingError` is evidence about the first backing metadata lookup after
/// rights have been proved. It is a raw file-wire error because native and
/// server backing both translate their internal metadata failures into the
/// same file vocabulary. Shape and truncation are separate evidence because
/// they are strictly later observations.
public struct FileOpenMutableEvidence: Equatable, Sendable {
  public var preflightNode: FileControlObjectEvidence = .present
  public var preflightPort: FileControlPortEvidence = .present
  public var operationNode: FileOpenOperationNodeEvidence = .present
  public var reservationPort: FileControlPortEvidence = .present
  public var reservationHasCapacity = true
  public var route: FileControlRouteEvidence = .nativeVolume
  /// Rights captured when the operation re-resolved the node. The provider's
  /// preflight uses the mode-derived rights, while the operation itself asks
  /// the object layer for no rights and lets the backing enforce the captured
  /// Read/Write authority after completion ownership is established.
  public var nodeRightsSufficient = true
  public var backingError: UInt32? = nil
  public var nodeShape: FileOpenNodeShapeEvidence = .file
  public var truncate: FileOpenTruncateEvidence = .truncated
  public var objectCreation: FileOpenObjectCreationEvidence = .createdFirstAttempt
  public var handleInstallation: FileOpenHandleInstallEvidence = .installed(9)

  public init(
    preflightNode: FileControlObjectEvidence = .present,
    preflightPort: FileControlPortEvidence = .present,
    operationNode: FileOpenOperationNodeEvidence = .present,
    reservationPort: FileControlPortEvidence = .present,
    reservationHasCapacity: Bool = true,
    route: FileControlRouteEvidence = .nativeVolume,
    nodeRightsSufficient: Bool = true,
    backingError: UInt32? = nil,
    nodeShape: FileOpenNodeShapeEvidence = .file,
    truncate: FileOpenTruncateEvidence = .truncated,
    objectCreation: FileOpenObjectCreationEvidence = .createdFirstAttempt,
    handleInstallation: FileOpenHandleInstallEvidence = .installed(9)
  ) {
    self.preflightNode = preflightNode
    self.preflightPort = preflightPort
    self.operationNode = operationNode
    self.reservationPort = reservationPort
    self.reservationHasCapacity = reservationHasCapacity
    self.route = route
    self.nodeRightsSufficient = nodeRightsSufficient
    self.backingError = backingError
    self.nodeShape = nodeShape
    self.truncate = truncate
    self.objectCreation = objectCreation
    self.handleInstallation = handleInstallation
  }
}

/// The ordered mutable evidence of a `File.open` operation.
public enum FileOpenStep: Equatable, Sendable {
  case preflightNodeResolution
  case preflightPortResolution
  case operationNodeResolution
  case reserveCompletion
  case selectBackingRoute
  case proveOpenRights
  case queryBackingMetadata
  case inspectNodeShape
  case truncateFile
  case publishTruncationEvidence
  case createFileObject
  case reclaimFileObjectStorage
  case retryFileObjectCreation
  case installFileHandle
  case releaseFileObjectConstructionReference
  case publishCompletion
}

/// The asynchronous completion of `File.open`.
public enum FileOpenCompletion: Equatable, Sendable {
  case opened(UInt64)
  case failed(UInt32)
}

/// The result of the synchronous half of `File.open`.
public enum FileOpenOutcome: Equatable, Sendable {
  case refused(SyscallErrorCode)
  case submitted(FileOpenCompletion)
}

/// The complete independently assessed plan. `mintedRights` and the lifetime
/// booleans describe externally visible object state in addition to the
/// completion packet: a truncation remains truncated even if object creation
/// or handle installation fails, and the object's construction reference is
/// released after the installation attempt whatever that attempt answered.
/// When installation failed that release is also the last reference, so the
/// fresh file object is destroyed instead of leaking into the file space.
public struct FileOpenPlan: Equatable, Sendable {
  public var outcome: FileOpenOutcome
  public var steps: [FileOpenStep]
  public var mintedRights: UInt64?
  public var truncationPublished = false
  public var constructionReferenceReleased = false
  public var fileObjectDestroyed = false

  public init(
    outcome: FileOpenOutcome,
    steps: [FileOpenStep],
    mintedRights: UInt64? = nil,
    truncationPublished: Bool = false,
    constructionReferenceReleased: Bool = false,
    fileObjectDestroyed: Bool = false
  ) {
    self.outcome = outcome
    self.steps = steps
    self.mintedRights = mintedRights
    self.truncationPublished = truncationPublished
    self.constructionReferenceReleased = constructionReferenceReleased
    self.fileObjectDestroyed = fileObjectDestroyed
  }
}

/// The exact rights installed on a successfully opened `File`.
@_semantics("tarwin.context.any")
public func fileOpenMintedRights(mode: UInt64) -> UInt64 {
  var rights: UInt64 = (1 << 0) | (1 << 1) | (1 << 4) | (1 << 7) | (1 << 8)
  if mode & FileOpenModeWire.read != 0 { rights |= 1 << 2 }
  if mode & FileOpenModeWire.changing != 0 { rights |= 1 << 3 }
  return rights
}

/// Assess `File.open` after fixed validation. Reservation is the ownership
/// boundary: backing authorization, shape, truncation, object allocation and
/// handle installation are all asynchronous evidence once a completion has
/// been reserved.
@_semantics("tarwin.context.any")
public func assessFileOpenMutableWire(
  mode: UInt64,
  evidence: FileOpenMutableEvidence
) -> FileOpenPlan {
  var steps: [FileOpenStep] = [.preflightNodeResolution]

  func refused(_ error: SyscallErrorCode) -> FileOpenPlan {
    FileOpenPlan(outcome: .refused(error), steps: steps)
  }
  func completion(
    _ completion: FileOpenCompletion,
    mintedRights: UInt64? = nil,
    truncationPublished: Bool = false,
    constructionReferenceReleased: Bool = false,
    fileObjectDestroyed: Bool = false
  ) -> FileOpenPlan {
    steps.append(.publishCompletion)
    return FileOpenPlan(
      outcome: .submitted(completion), steps: steps, mintedRights: mintedRights,
      truncationPublished: truncationPublished,
      constructionReferenceReleased: constructionReferenceReleased,
      fileObjectDestroyed: fileObjectDestroyed)
  }

  if let error = fileControlObjectError(evidence.preflightNode) { return refused(error) }
  steps.append(.preflightPortResolution)
  if let error = fileControlPreflightPortError(evidence.preflightPort) { return refused(error) }
  steps.append(.operationNodeResolution)
  switch evidence.operationNode {
  case .missing: return refused(.invalidHandle)
  case .wrongType: return refused(.wrongType)
  case .present: break
  }
  steps.append(.reserveCompletion)
  if let error = fileControlPortError(evidence.reservationPort) {
    return refused(error)
  }
  guard evidence.reservationHasCapacity else { return refused(.quotaExceeded) }

  steps.append(.selectBackingRoute)
  guard evidence.route != .stale else {
    return completion(.failed(2))
  }

  steps.append(.proveOpenRights)
  guard evidence.nodeRightsSufficient else {
    return completion(.failed(4))
  }
  steps.append(.queryBackingMetadata)
  if let backingError = evidence.backingError {
    return completion(.failed(backingError))
  }
  steps.append(.inspectNodeShape)
  switch evidence.nodeShape {
  case .file: break
  case .directory: return completion(.failed(41))
  case .absentOrSymlink: return completion(.failed(20))
  }

  var truncationPublished = false
  if mode & FileOpenModeWire.truncate != 0 {
    steps.append(.truncateFile)
    switch evidence.truncate {
    case .truncated:
      truncationPublished = true
      steps.append(.publishTruncationEvidence)
    case .failed(let error):
      return completion(.failed(error))
    }
  }

  var mintedRights: UInt64? = nil
  var constructionReferenceReleased = false
  steps.append(.createFileObject)
  let created = evidence.objectCreation != .exhaustedAfterReclaim
  if evidence.objectCreation != .createdFirstAttempt {
    steps.append(.reclaimFileObjectStorage)
    steps.append(.retryFileObjectCreation)
  }
  guard created else {
    return completion(.failed(30), truncationPublished: truncationPublished)
  }
  mintedRights = fileOpenMintedRights(mode: mode)

  steps.append(.installFileHandle)
  steps.append(.releaseFileObjectConstructionReference)
  constructionReferenceReleased = true
  switch evidence.handleInstallation {
  case .installed(let handle):
    return completion(
      .opened(handle), mintedRights: mintedRights,
      truncationPublished: truncationPublished,
      constructionReferenceReleased: constructionReferenceReleased,
      fileObjectDestroyed: false)
  case .tableFull:
    return completion(
      .failed(30), mintedRights: mintedRights,
      truncationPublished: truncationPublished,
      constructionReferenceReleased: constructionReferenceReleased,
      fileObjectDestroyed: true)
  case .invalidHandle:
    return completion(
      .failed(2), mintedRights: mintedRights,
      truncationPublished: truncationPublished,
      constructionReferenceReleased: constructionReferenceReleased,
      fileObjectDestroyed: true)
  case .accessDenied:
    return completion(
      .failed(4), mintedRights: mintedRights,
      truncationPublished: truncationPublished,
      constructionReferenceReleased: constructionReferenceReleased,
      fileObjectDestroyed: true)
  }
}
