import TarwinObject
import TarwinObjectCalls
import TarwinTaskCore

/// Semantic outcome of one object-resolved `Thread.kill` operation.
///
/// Direct kill is accepted exactly once and only for a started thread of a
/// live process. `.stopRequested` is the only outcome that owes machine stop
/// delivery: the generation was running when kill authority was accepted and
/// must be driven to its safe point outside backing serialization.
/// `.stoppedAtSafePoint` already ended execution membership inside the
/// request and carries its exact process-empty and last-thread-death evidence.
/// `.badState` is the exact refusal for a created-not-started, already
/// stopping, ended or process-exiting generation. `.unsupported` is absent
/// object/backing evidence and `.inconsistentMachineState` is cross-owner
/// resource, token or accounting divergence after exact object resolution.
public enum LifecycleThreadKillControlOutcome: Equatable, Sendable {
  case stopRequested
  case stoppedAtSafePoint(processEmpty: Bool, termination: ProcessTerminationEffects?)
  case badState
  case unsupported
  case inconsistentMachineState

  /// Whether the architecture or scheduler owner must deliver a machine stop
  /// after this application returns. Only a newly accepted stop of a running
  /// thread carries that debt. A safe-point outcome completed membership in
  /// the request and a refused kill creates no machine work.
  public var machineStopDeliveryOwed: Bool {
    self == .stopRequested
  }

  /// Project to the older object-call semantic vocabulary. Machine integrity
  /// has no public wire outcome of its own and therefore fails closed as
  /// unsupported rather than being misreported as thread state.
  public var threadApplyResult: ThreadApplyResult {
    switch self {
    case .stopRequested, .stoppedAtSafePoint(_, _):
      return .ok
    case .badState:
      return .badState
    case .unsupported, .inconsistentMachineState:
      return .unsupported
    }
  }
}

/// Canonical application of direct thread kill after object and scalar
/// validation.
///
/// The caller supplies a pinned thread object whose handle, kind, lifetime
/// and Manage rights have already been proved by the object owner. This edge
/// resolves that object through lifecycle backing and assigns the exact public
/// kill meaning once. It does not interpret a raw handle, scan process backing,
/// copy user memory or perform architecture stop delivery. When the result is
/// `.stopRequested`, the machine owner must use the same generation's stop
/// completion path after performing that delivery; a safe-point result is
/// already membership-complete and must not be completed a second time.
@safe
public enum LifecycleThreadKillApplication {
  /// Accept direct-kill authority for the exact resident generation behind one
  /// pinned thread object. `resources` remains process membership evidence,
  /// not caller-selected accounting, and `alreadyAtSafePoint` is architecture
  /// or freeze evidence that the running generation cannot execute another
  /// user instruction. Both are forwarded bit-for-bit to the execution owner
  /// inside backing serialization.
  @_semantics("tarwin.context.any")
  public static func applyKill<Backing: LifecycleTaskExecutionMutationBacking>(
    backing: Backing,
    object: UnsafePointer<ObjectHeader>,
    resources: ProcessResourceSummary,
    alreadyAtSafePoint: (ThreadExecutionToken) -> Bool = { _ in false }
  ) -> LifecycleThreadKillControlOutcome {
    let resolution = unsafe LifecycleThreadManagementResolution.requestDirectKill(
      backing: backing,
      object: object,
      resources: resources,
      alreadyAtSafePoint: alreadyAtSafePoint)
    switch resolution {
    case .badState:
      return .badState
    case .unsupported:
      return .unsupported
    case .outcome(let outcome):
      switch outcome {
      case .stopRequested:
        return .stopRequested
      case .stoppedAtSafePoint(let processEmpty, let termination):
        return .stoppedAtSafePoint(processEmpty: processEmpty, termination: termination)
      case .badState:
        return .badState
      case .invalidToken, .inconsistentProcessMembership,
        .inconsistentThreadAccounting, .inconsistentRealtimeAccounting:
        return .inconsistentMachineState
      }
    }
  }
}
