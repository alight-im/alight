import TarwinObject
import TarwinTrace

// Service-side counterpart of `UserTraceRingObjectLifecycle`. The kernel
// lifecycle owns object backing, mappings and thread association; this
// directory owns export attachment. These operations make one thread ring
// enter or leave the two ownership domains in an order that never leaves
// enabled categories writing to an unattached ring and never unmaps bytes
// while export still owns a drain attachment.

/// Why installing a kernel user-ring object into the export association
/// directory was not atomic.
public enum PerfettoTraceObjectInstallError: Equatable, Sendable, Error {
  /// Kernel object creation, mapping or association failed. The kernel
  /// lifecycle already rolled back its own object exactly once.
  case lifecycle(UserTraceRingObjectInstallError)
  /// The kernel lifecycle reported success but its fixed association could
  /// not be read back. Rollback was attempted before this error was returned.
  case missingKernelAssociation
  /// The kernel association exists but lacks canonical lifecycle mapping
  /// facts or exposes no nonzero Memory-object identity. Rollback was
  /// attempted before this error was returned.
  case incompleteKernelAssociation
  /// The service directory refused publication. The kernel installation was
  /// withdrawn, unmapped and released before this error was returned.
  case service(PerfettoTraceRecordingPublicationError)
  /// External interference made rollback of a successful kernel installation
  /// impossible. This is composition damage: the service publication was not
  /// installed, but the kernel object may still be published.
  case rollbackFailed
}

/// Why the paired service/kernel withdrawal of one user ring failed.
public enum PerfettoTraceObjectWithdrawalError: Equatable, Sendable, Error {
  /// The thread key has no generation-exact kernel association.
  case missingKernelAssociation
  /// The kernel association was not published through the canonical lifecycle
  /// or has no nonzero Memory-object identity.
  case incompleteKernelAssociation
  /// The service directory has no association for the thread.
  case missingServiceAssociation
  /// Kernel and service associations disagree about object identity or the
  /// exact service mapping. Nothing was withdrawn.
  case associationMismatch
  /// The directory entry existed but its export attachment could not be
  /// withdrawn exactly, meaning the composition's exclusive ownership contract
  /// was violated externally. Nothing else was changed.
  case serviceWithdrawalFailed
  /// The service association was detached first (the required safety order),
  /// but the kernel object association then could not be withdrawn. This is
  /// composition damage and must fail the composing thread teardown closed;
  /// export no longer owns the ring, while the kernel object may remain
  /// published and mapped.
  case kernelWithdrawalFailed
}

/// Exact ownership facts returned after paired withdrawal. The service half
/// has already detached export; the kernel half has already unmapped and
/// released the object through its lifecycle callbacks.
public struct PerfettoTraceObjectWithdrawal: @unchecked Sendable {
  public let service: PerfettoTraceRecordingObjectWithdrawal
  public let kernel: UserTraceRingObjectTeardown

  init(
    service: PerfettoTraceRecordingObjectWithdrawal,
    kernel: UserTraceRingObjectTeardown
  ) {
    self.service = service
    self.kernel = kernel
  }
}

extension PerfettoTraceRecordingObjects {
  private static func sameMapping(
    _ first: UnsafeMutableRawBufferPointer,
    _ second: UnsafeMutableRawBufferPointer
  ) -> Bool {
    first.baseAddress == second.baseAddress && first.count == second.count
  }

  /// Install one thread ring through the canonical kernel lifecycle and then
  /// publish exactly that object association to the export directory.
  ///
  /// The order is atomic across the boundary that matters for evidence: the
  /// kernel object is initialized, mapped and associated first; the service
  /// publication then uses the association's generation-exact facts rather
  /// than caller-supplied writable bytes. If service publication is refused,
  /// the kernel installation is withdrawn, unmapped and released before the
  /// error returns. While a recording is active the underlying directory rule
  /// still applies: export attachment succeeds as part of publication or the
  /// whole installation fails.
  @discardableResult
  public mutating func installKernelUserTraceRing(
    thread key: UserTraceThreadKey,
    process: UInt64,
    ownerJob: UInt64,
    capacity: UInt64,
    lifecycle: borrowing UserTraceRingObjectLifecycle,
    space: borrowing UserTraceRingObjectSpace,
    evidence: inout PerfettoTraceEvidence
  ) -> Result<UserTraceRingObjectInstallation, PerfettoTraceObjectInstallError> {
    let installed = lifecycle.install(
      thread: key, process: process, ownerJob: ownerJob,
      capacity: capacity, space: space)
    let installation: UserTraceRingObjectInstallation
    switch installed {
    case .success(let value):
      installation = value
    case .failure(let error):
      return .failure(.lifecycle(error))
    }

    func rollback() -> Bool {
      lifecycle.withdraw(installation.token, space: space) != nil
    }

    guard let association = space.association(thread: key),
      association.token == installation.token
    else {
      return rollback()
        ? .failure(.missingKernelAssociation) : .failure(.rollbackFailed)
    }
    guard let mappings = association.mappings else {
      return rollback()
        ? .failure(.incompleteKernelAssociation) : .failure(.rollbackFailed)
    }
    let memoryObject = association.header.pointee.koid
    guard memoryObject != 0 else {
      return rollback()
        ? .failure(.incompleteKernelAssociation) : .failure(.rollbackFailed)
    }

    let publication = publishUserTraceRing(
      mapping: mappings.service, thread: key.koid,
      memoryObject: memoryObject, evidence: &evidence)
    if case .failure(let serviceError) = publication {
      return rollback()
        ? .failure(.service(serviceError)) : .failure(.rollbackFailed)
    }
    return .success(installation)
  }

  /// Withdraw one thread ring from export first and then from the kernel
  /// object lifecycle. The export-first order is required for memory safety:
  /// no drain attachment may survive into a teardown that unmaps the service
  /// mapping. Before anything is changed the two directories must agree about
  /// thread KOID, boot-unique Memory-object identity and exact service mapping
  /// bytes. A mismatch therefore changes no state.
  @discardableResult
  public mutating func withdrawKernelUserTraceRing(
    thread key: UserTraceThreadKey,
    lifecycle: borrowing UserTraceRingObjectLifecycle,
    space: borrowing UserTraceRingObjectSpace,
    evidence: inout PerfettoTraceEvidence
  ) -> Result<PerfettoTraceObjectWithdrawal, PerfettoTraceObjectWithdrawalError> {
    guard let association = space.association(thread: key) else {
      return .failure(.missingKernelAssociation)
    }
    guard let mappings = association.mappings else {
      return .failure(.incompleteKernelAssociation)
    }
    let memoryObject = association.header.pointee.koid
    guard memoryObject != 0 else { return .failure(.incompleteKernelAssociation) }
    guard published(thread: key.koid) else { return .failure(.missingServiceAssociation) }
    guard self.memoryObject(thread: key.koid) == memoryObject,
      let serviceMapping = mapping(thread: key.koid),
      Self.sameMapping(serviceMapping, mappings.service)
    else { return .failure(.associationMismatch) }

    guard let serviceWithdrawal = withdrawUserTraceRing(
      thread: key.koid, evidence: &evidence)
    else { return .failure(.serviceWithdrawalFailed) }
    guard let kernelWithdrawal = lifecycle.withdraw(
      association.token, space: space)
    else { return .failure(.kernelWithdrawalFailed) }
    return .success(PerfettoTraceObjectWithdrawal(
      service: serviceWithdrawal, kernel: kernelWithdrawal))
  }
}
