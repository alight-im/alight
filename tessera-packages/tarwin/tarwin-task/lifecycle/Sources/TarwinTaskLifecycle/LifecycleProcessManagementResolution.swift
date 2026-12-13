import TarwinObject
import TarwinTaskCore

/// Copyable capability to the fixed storage and synchronization owner behind
/// lifecycle process-control mutations. This refines the thread-control
/// backing rather than changing that contract: a process object names the
/// process lifecycle directly, so its lookup carries no owning-process
/// evidence into the closure. A conformance must resolve the indexed process
/// association, keep the selected noncopyable lifecycle and job table
/// serialized for the whole closure and never scan process backing. As with
/// thread control, the closure never copies user memory or waits, and
/// withdrawal must not interpose before it returns.
public protocol LifecycleTaskProcessMutationBacking: LifecycleTaskExecutionMutationBacking {
  func withMutatingProcessLifecycle<R>(
    forProcessObjectKoid objectKoid: UInt64,
    _ body: (inout ProcessExecutionLifecycle, inout JobTable) -> R
  ) -> R?
}

/// External death causes that may be claimed through a pinned process object.
/// Voluntary `Process.exit` is current-thread execution rather than object
/// control, and last-thread-exit is derived by thread-end accounting, so
/// neither is representable here. Keeping the boundary domain closed prevents
/// a machine or object caller from forging voluntary death attribution for
/// another process.
public enum LifecycleExternalProcessTerminationCause: Equatable, Sendable {
  case killedWithManage
  case crashed
  case jobKilled
  case jetsam

  /// The execution-owner termination reason implementing this closed
  /// object-control cause.
  public var terminationReason: ProcessTerminationReason {
    switch self {
    case .killedWithManage: return .killedWithManage
    case .crashed: return .crashed
    case .jobKilled: return .jobKilled
    case .jetsam: return .jetsam
    }
  }
}

/// Availability of one pinned process object for lifecycle-owned process
/// control. `.outcome` carries the exact execution-owner outcome.
/// `.unsupported` means the pinned object is not task process evidence or the
/// machine association/backing evidence disagrees. Handle validity, object
/// lifetime and Manage rights were decided before this resolution edge.
public enum LifecycleProcessMutationResolution<Outcome> {
  case outcome(Outcome)
  case unsupported
}

/// Resolution from pinned process objects to lifecycle-owned process control.
///
/// The object owner supplies a pinned process object after handle, kind,
/// lifetime and rights validation. The mutation backing supplies the indexed
/// machine association and synchronized mutable access to the exact process
/// lifecycle and job table as one atomic ownership edge. This edge never
/// interprets a user handle, scans process backing or turns a bare scalar
/// into a lifecycle pointer. Control operations that condemn running threads
/// return their exact claim and sweep; architecture or scheduler safe-point
/// delivery remains outside backing serialization so machine stop machinery
/// cannot invert the scheduler/lifecycle lock order.
@safe
public enum LifecycleProcessManagementResolution {
  /// Resolve one pinned process object and invoke `operation` with its exact
  /// process lifecycle and job table. A process association already carries
  /// the object identity being resolved, so unlike thread resolution there is
  /// no separate owning-process evidence to compare; the selected lifecycle
  /// still must carry the same never-reused koid before any mutation is
  /// allowed to run.
  @_semantics("tarwin.context.any")
  private static func withResolvedProcess<Backing: LifecycleTaskProcessMutationBacking, R>(
    backing: Backing,
    object: UnsafePointer<ObjectHeader>,
    operation: (inout ProcessExecutionLifecycle, inout JobTable) -> R
  ) -> LifecycleProcessMutationResolution<R> {
    guard unsafe object.pointee.kind == TarwinKind.process else { return .unsupported }
    let objectKoid = unsafe object.pointee.koid
    guard let resolved = backing.withMutatingProcessLifecycle(
      forProcessObjectKoid: objectKoid, { lifecycle, jobs in
        guard lifecycle.processObjectKoid == objectKoid else {
          return LifecycleProcessMutationResolution<R>.unsupported
        }
        return .outcome(operation(&lifecycle, &jobs))
      })
    else { return .unsupported }
    return resolved
  }

  /// Change the process-wide user-dispatch veto behind one pinned process
  /// object. Authorization remains explicit execution-owner input: the
  /// canonical object-control application passes `true` only after the object
  /// owner has proved the Manage right, while direct machine users cannot
  /// accidentally turn resolution itself into authority.
  @_semantics("tarwin.context.any")
  public static func setSuspended<Backing: LifecycleTaskProcessMutationBacking>(
    backing: Backing,
    object: UnsafePointer<ObjectHeader>,
    suspended: Bool,
    authorizedWithManage: Bool
  ) -> LifecycleProcessMutationResolution<ProcessSuspensionControlOutcome> {
    unsafe withResolvedProcess(backing: backing, object: object) { lifecycle, _ in
      lifecycle.setSuspended(suspended, authorizedWithManage: authorizedWithManage)
    }
  }

  /// Claim process death behind one pinned process object and condemn every
  /// active member in the same serialized execution/job mutation. The exact
  /// first-claimant cause, terminal code, resource-membership evidence and
  /// job table remain execution-owner inputs; resolution supplies only the
  /// indexed object-to-owner edge. A returned `.claimed` value is the point at
  /// which death authority has been accepted. Its sweep is evidence for the
  /// machine owner, which performs any required stop delivery outside backing
  /// serialization.
  @_semantics("tarwin.context.any")
  public static func terminate<Backing: LifecycleTaskProcessMutationBacking>(
    backing: Backing,
    object: UnsafePointer<ObjectHeader>,
    cause: LifecycleExternalProcessTerminationCause,
    terminationCode: Int64,
    authorizedWithManage: Bool,
    resources: ProcessResourceSummary,
    alreadyAtSafePoint: (ThreadExecutionToken) -> Bool = { _ in false }
  ) -> LifecycleProcessMutationResolution<ProcessExecutionTerminationClaim> {
    unsafe withResolvedProcess(backing: backing, object: object) { lifecycle, jobs in
      lifecycle.terminate(
        cause.terminationReason,
        terminationCode: terminationCode,
        authorizedWithManage: authorizedWithManage,
        resources: resources,
        jobs: &jobs,
        alreadyAtSafePoint: alreadyAtSafePoint)
    }
  }
}
