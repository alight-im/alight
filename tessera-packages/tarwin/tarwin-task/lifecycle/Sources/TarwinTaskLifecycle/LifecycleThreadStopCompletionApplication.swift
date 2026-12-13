import TarwinObject
import TarwinTaskCore

/// Semantic outcome of one object-resolved thread stop completion.
///
/// `.ended` is the exact membership-debit edge and carries process-empty and
/// last-thread-death evidence. `.alreadyEnded` is duplicate machine evidence:
/// the generation's stop completion already ran, so this invocation must not
/// debit membership again. `.badState` means no owed stop completion exists
/// for the resident generation (or the generation has retired), while
/// `.unsupported` is absent object/backing evidence.
/// `.inconsistentMachineState` is cross-owner resource, token or accounting
/// divergence after exact object resolution and always fails closed.
public enum LifecycleThreadStopCompletionOutcome: Equatable, Sendable {
  case ended(processEmpty: Bool, termination: ProcessTerminationEffects?)
  case alreadyEnded
  case badState
  case unsupported
  case inconsistentMachineState

  /// Whether this invocation was the exact edge that ended execution
  /// membership. Only then may machine-resource retirement for the execution
  /// generation begin; duplicate or refused completions carry no such
  /// authority.
  public var endedMembership: Bool {
    if case .ended(_, _) = self { return true }
    return false
  }
}

/// Canonical application of architecture or scheduler stop completion after
/// object-resolved kill or process-termination delivery.
///
/// The machine owner calls this edge only after driving the exact generation
/// to its safe point outside backing serialization. The application resolves
/// the pinned thread object again rather than trusting a saved owner pointer:
/// association withdrawal, owner-slot recycling and generation retirement are
/// therefore rechecked in the same serialized edge that debits membership.
/// It does not interpret handles, copy user memory or perform machine stop
/// delivery itself.
@safe
public enum LifecycleThreadStopCompletionApplication {
  /// Complete one owed safe-point stop behind a pinned thread object.
  /// `resources` remains exact process membership evidence. A returned
  /// `.ended` is the first and only completion; later machine-resource
  /// retirement may use it as the start of teardown. `.alreadyEnded` is
  /// preserved distinctly so duplicate machine evidence cannot masquerade as
  /// a second successful debit.
  @_semantics("tarwin.context.any")
  public static func completeStop<Backing: LifecycleTaskExecutionMutationBacking>(
    backing: Backing,
    object: UnsafePointer<ObjectHeader>,
    resources: ProcessResourceSummary
  ) -> LifecycleThreadStopCompletionOutcome {
    let resolution = unsafe LifecycleThreadManagementResolution.completeStop(
      backing: backing,
      object: object,
      resources: resources)
    switch resolution {
    case .badState:
      return .badState
    case .unsupported:
      return .unsupported
    case .outcome(let outcome):
      switch outcome {
      case .ended(let processEmpty, let termination):
        return .ended(processEmpty: processEmpty, termination: termination)
      case .alreadyEnded:
        return .alreadyEnded
      case .badState, .alreadyStopping:
        return .badState
      case .invalidToken, .inconsistentProcessMembership,
        .inconsistentThreadAccounting, .inconsistentRealtimeAccounting:
        return .inconsistentMachineState
      }
    }
  }
}
