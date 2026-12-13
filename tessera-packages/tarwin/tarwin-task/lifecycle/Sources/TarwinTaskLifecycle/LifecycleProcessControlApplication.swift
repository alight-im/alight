import TarwinObject
import TarwinTaskCore

/// Semantic outcome of one object-resolved process suspension operation.
/// `.applied` is a new suspension-level edge, `.alreadyApplied` is exact
/// idempotent success at the already installed level, `.denied` is missing
/// Manage authority, `.badState` is a process that is already dead and
/// `.unsupported` is missing or inconsistent machine backing evidence.
public enum LifecycleProcessSuspensionControlOutcome: Equatable, Sendable {
  case applied
  case alreadyApplied
  case denied
  case badState
  case unsupported

  /// Whether the older object-call edge reports success. Repetition of the
  /// installed suspension level is exact success even though it is not a new
  /// execution edge; authority, death and machine evidence still fail closed.
  public var objectControlSuccess: Bool {
    self == .applied || self == .alreadyApplied
  }
}

/// Semantic outcome of one object-resolved external process-death claim.
/// `.claimed` carries the exact first claimant and thread-condemnation sweep
/// because the machine owner needs both to perform safe-point delivery and
/// later ordered termination effects. `.alreadyTerminated` is exact idempotent
/// success for a control operation such as Process.kill while preserving that
/// no second claimant won. `.denied` is missing Manage authority,
/// `.unsupported` is absent or contradictory machine backing and
/// `.inconsistentMachineState` is cross-owner resource or realtime-accounting
/// divergence after exact object resolution, including the theoretically
/// unreachable reserved-cause outcome after the closed external-cause domain
/// has already been applied.
public enum LifecycleProcessTerminationControlOutcome: Equatable, Sendable {
  case claimed(effects: ProcessTerminationEffects, sweep: ThreadStopSweep)
  case alreadyTerminated
  case denied
  case unsupported
  case inconsistentMachineState

  /// Whether the older object-call edge reports success. A repeated kill of
  /// an already dying process is idempotently successful, but it must not be
  /// represented internally as a second death claim.
  public var objectControlSuccess: Bool {
    switch self {
    case .claimed(_, _), .alreadyTerminated:
      return true
    case .denied, .unsupported, .inconsistentMachineState:
      return false
    }
  }
}

/// Canonical application of process control after object and scalar
/// validation.
///
/// The caller supplies a pinned process object whose handle, kind, lifetime
/// and required rights have already been proved by the object owner. This
/// edge resolves that object through lifecycle backing and assigns the exact
/// public control meaning once. It does not interpret a raw handle, scan
/// process backing, copy user memory or perform architecture stop delivery.
/// In particular, a returned termination claim's sweep is still only evidence:
/// the machine owner performs any required thread stops outside backing
/// serialization.
@safe
public enum LifecycleProcessControlApplication {
  /// Apply one process-wide suspension transition behind a pinned process
  /// object. `authorizedWithManage` is normally true because the object owner
  /// has already proved the Manage right; keeping it explicit prevents this
  /// meaning-assignment edge itself from becoming a rights grant.
  @_semantics("tarwin.context.any")
  public static func applySuspension<Backing: LifecycleTaskProcessMutationBacking>(
    backing: Backing,
    object: UnsafePointer<ObjectHeader>,
    suspended: Bool,
    authorizedWithManage: Bool
  ) -> LifecycleProcessSuspensionControlOutcome {
    let resolution = unsafe LifecycleProcessManagementResolution.setSuspended(
      backing: backing,
      object: object,
      suspended: suspended,
      authorizedWithManage: authorizedWithManage)
    guard case .outcome(let outcome) = resolution else { return .unsupported }
    switch outcome {
    case .suspended, .resumed:
      return .applied
    case .alreadySuspended, .alreadyResumed:
      return .alreadyApplied
    case .unauthorized:
      return .denied
    case .processTerminated:
      return .badState
    }
  }

  /// Apply one external process-death claim behind a pinned process object.
  /// The cause, terminal code, resource-membership evidence and safe-point
  /// predicate remain inputs of the owning machine operation rather than
  /// being reconstructed here. The exact claim outcome is preserved; no
  /// rewrite from machine corruption to caller denial occurs in this edge.
  @_semantics("tarwin.context.any")
  public static func applyTermination<Backing: LifecycleTaskProcessMutationBacking>(
    backing: Backing,
    object: UnsafePointer<ObjectHeader>,
    cause: LifecycleExternalProcessTerminationCause,
    terminationCode: Int64,
    authorizedWithManage: Bool,
    resources: ProcessResourceSummary,
    alreadyAtSafePoint: (ThreadExecutionToken) -> Bool = { _ in false }
  ) -> LifecycleProcessTerminationControlOutcome {
    let resolution = unsafe LifecycleProcessManagementResolution.terminate(
      backing: backing,
      object: object,
      cause: cause,
      terminationCode: terminationCode,
      authorizedWithManage: authorizedWithManage,
      resources: resources,
      alreadyAtSafePoint: alreadyAtSafePoint)
    guard case .outcome(let outcome) = resolution else { return .unsupported }
    switch outcome {
    case .claimed(let effects, let sweep):
      return .claimed(effects: effects, sweep: sweep)
    case .alreadyTerminated:
      return .alreadyTerminated
    case .unauthorized:
      return .denied
    case .invalidCause, .inconsistentProcessMembership, .inconsistentRealtimeAccounting:
      return .inconsistentMachineState
    }
  }
}
