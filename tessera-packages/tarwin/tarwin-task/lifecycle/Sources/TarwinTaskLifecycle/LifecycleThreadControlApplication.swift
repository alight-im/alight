import TarwinObject
import TarwinObjectCalls
import TarwinTaskCore

/// Result of the scheduler owner's already serialized half of one thread
/// control transaction. `committed` is the only outcome that allows the
/// lifecycle and job owners to keep their staged state. `unknownThread` after
/// exact generation validation is cross-owner divergence rather than ordinary
/// user-visible thread state; `admissionRefused` is a policy or capacity
/// refusal; `unsupported` is a host or scheduler inability to perform the
/// otherwise valid mutation; `inconsistentSchedulerState` is scheduler-owned
/// integrity evidence. The task owner deliberately does not collapse these
/// cases before mutation rollback: the transaction result carries this exact
/// evidence back to the control application.
public enum LifecycleThreadSchedulerControlMutation: Equatable, Sendable {
  case committed
  case unknownThread
  case admissionRefused
  case unsupported
  case inconsistentSchedulerState
}

/// Scheduler-owner inner mutations consumed by lifecycle thread control.
///
/// A conformance is entered only while the caller already holds the scheduler
/// serialization that owns the thread's run-queue or reservation state. These
/// requirements are therefore leaf state mutations, not public scheduler entry
/// points: they must not acquire that serialization again, enter lifecycle or
/// job-table ownership, wait, fault intentionally or copy user memory. The
/// exact token passed to each method is the generation lifecycle validated in
/// the same transaction; a correct scheduler uses it as identity evidence
/// rather than rediscovering a mutable thread name.
public protocol LifecycleThreadControlScheduler {
  mutating func replaceQoS(
    token: ThreadExecutionToken,
    old: UInt8,
    replacement: UInt8
  ) -> LifecycleThreadSchedulerControlMutation

  mutating func replaceScheduling(
    token: ThreadExecutionToken,
    old: ThreadSchedulingContract,
    replacement: ThreadSchedulingContract
  ) -> LifecycleThreadSchedulerControlMutation

  mutating func replaceRealtime(
    token: ThreadExecutionToken,
    contract: ThreadRealtimeContract
  ) -> LifecycleThreadSchedulerControlMutation

  mutating func revokeRealtime(
    token: ThreadExecutionToken,
    contract: ThreadRealtimeContract
  ) -> LifecycleThreadSchedulerControlMutation
}

/// Semantic outcome of one object-resolved ordinary scheduling operation.
/// `.applied` means lifecycle execution truth and the scheduler mutation both
/// committed. `.denied` is policy or admission refusal, `.notEntitled` is the
/// realtime entitlement boundary, `.badState` is exact generation or process
/// state refusal, `.unsupported` is missing machine backing or a valid mutation
/// the scheduler cannot perform, and `.inconsistentMachineState` is divergence
/// between owners after exact validation. The last case is deliberately not
/// rewritten as denial: it is machine-integrity evidence and must fail closed.
public enum LifecycleThreadControlOutcome: Equatable, Sendable {
  case applied
  case denied
  case notEntitled
  case badState
  case unsupported
  case inconsistentMachineState

  /// Project to the older object-call semantic vocabulary. Machine integrity
  /// has no public wire outcome of its own and therefore fails closed as
  /// unsupported rather than being misreported as policy denial or bad input.
  public var threadApplyResult: ThreadApplyResult {
    switch self {
    case .applied: return .ok
    case .denied: return .denied
    case .notEntitled: return .notEntitled
    case .badState: return .badState
    case .unsupported, .inconsistentMachineState: return .unsupported
    }
  }
}

/// Application of validated thread-control operations through object-pinned
/// lifecycle resolution and a scheduler owner's inner serialized mutations.
///
/// This edge is the canonical meaning assignment after the object owner has
/// proved handle validity, kind, object lifetime and Manage rights and after
/// scalar validation has copied immutable input. Realtime entitlement evidence
/// is then derived inside backing serialization from the exact process launch
/// contract and job ancestry, not supplied as a second mutable caller decision.
/// It does not perform the object or scalar-validation phases and it does not
/// take a public scheduler lock: the caller enters scheduler serialization
/// first, then invokes the application with the scheduler leaf owner.
/// Lifecycle/job backing serialization nests
/// beneath that outer serialization for the resolution itself. No method here
/// scans process backing, copies user memory or interprets a raw user handle.
/// Direct kill is not folded into this edge: its complete stop-request outcome
/// decides whether machine stop delivery is owed outside backing serialization,
/// so `LifecycleThreadManagementResolution.requestStop` remains that exact
/// control boundary.
@safe
public enum LifecycleThreadControlApplication {
  private static func schedulerRefusal(
    _ outcome: LifecycleThreadSchedulerControlMutation
  ) -> LifecycleThreadControlOutcome {
    switch outcome {
    case .committed, .unknownThread, .inconsistentSchedulerState:
      // A committed value cannot honestly be carried by mutationRefused, and
      // an unknown scheduler registration after exact live-generation
      // validation is owner divergence rather than user-visible bad state.
      return .inconsistentMachineState
    case .admissionRefused:
      return .denied
    case .unsupported:
      return .unsupported
    }
  }

  private static func resolutionFailure<Outcome>(
    _ resolution: LifecycleThreadMutationResolution<Outcome>,
    badState: LifecycleThreadControlOutcome = .badState
  ) -> LifecycleThreadControlOutcome? {
    switch resolution {
    case .outcome:
      return nil
    case .badState:
      return badState
    case .unsupported:
      return .unsupported
    }
  }

  /// Replace the requested ordinary QoS class of the exact generation behind
  /// one pinned thread object. The scheduler leaf receives the exact token,
  /// old class and replacement class once; its refusal restores execution
  /// truth bit-for-bit before this application outcome is formed.
  @_semantics("tarwin.context.any")
  public static func applyQoS<Backing: LifecycleTaskExecutionMutationBacking,
    Scheduler: LifecycleThreadControlScheduler>(
    backing: Backing,
    object: UnsafePointer<ObjectHeader>,
    qos: UInt8,
    scheduler: inout Scheduler
  ) -> LifecycleThreadControlOutcome {
    let resolution = unsafe LifecycleThreadManagementResolution.transactQoS(
      backing: backing,
      object: object,
      qos: qos
    ) { token, old, replacement in
      let mutation = scheduler.replaceQoS(token: token, old: old, replacement: replacement)
      return (result: mutation, commit: mutation == .committed)
    }
    if let failure = resolutionFailure(resolution) { return failure }
    guard case .outcome(let transaction) = resolution else { return .unsupported }
    switch transaction {
    case .committed:
      return .applied
    case .mutationRefused(let mutation):
      return schedulerRefusal(mutation)
    case .invalidQoS, .qosCeilingExceeded:
      return .denied
    case .notEntitled:
      return .notEntitled
    case .missingRealtimeReservation, .realtimeOwned:
      return .unsupported
    case .processTerminated, .invalidToken, .badState:
      return .badState
    case .inconsistentJobMembership, .inconsistentExecutionState:
      return .inconsistentMachineState
    }
  }

  /// Replace relative priority and requested slice of the exact generation
  /// behind one pinned thread object. The lifecycle contract validates the
  /// closed section 12.2 scalar domains before the scheduler leaf is entered.
  @_semantics("tarwin.context.any")
  public static func applyScheduling<Backing: LifecycleTaskExecutionMutationBacking,
    Scheduler: LifecycleThreadControlScheduler>(
    backing: Backing,
    object: UnsafePointer<ObjectHeader>,
    relativePriority: Int,
    requestedSlice: UInt64,
    scheduler: inout Scheduler
  ) -> LifecycleThreadControlOutcome {
    let resolution = unsafe LifecycleThreadManagementResolution.transactScheduling(
      backing: backing,
      object: object,
      relativePriority: relativePriority,
      requestedSlice: requestedSlice
    ) { token, old, replacement in
      let mutation = scheduler.replaceScheduling(
        token: token, old: old, replacement: replacement)
      return (result: mutation, commit: mutation == .committed)
    }
    if let failure = resolutionFailure(resolution) { return failure }
    guard case .outcome(let transaction) = resolution else { return .unsupported }
    switch transaction {
    case .committed:
      return .applied
    case .mutationRefused(let mutation):
      return schedulerRefusal(mutation)
    case .invalidScheduling:
      return .denied
    case .processTerminated, .invalidToken, .badState:
      return .badState
    case .inconsistentExecutionState:
      return .inconsistentMachineState
    }
  }

  /// Install or replace deadline execution state behind one pinned thread
  /// object. `replacing` is the scheduler owner's current reservation evidence
  /// in parts per billion; requiring it here keeps stale scheduler evidence
  /// from authorizing capacity for a different reservation shape.
  @_semantics("tarwin.context.any")
  public static func applyRealtime<Backing: LifecycleTaskExecutionMutationBacking,
    Scheduler: LifecycleThreadControlScheduler>(
    backing: Backing,
    object: UnsafePointer<ObjectHeader>,
    replacing old: UInt64,
    period: UInt64,
    computation: UInt64,
    constraint: UInt64,
    scheduler: inout Scheduler
  ) -> LifecycleThreadControlOutcome {
    let resolution = unsafe LifecycleThreadManagementResolution.transactRealtime(
      backing: backing,
      object: object,
      replacing: old,
      period: period,
      computation: computation,
      constraint: constraint
    ) { token, contract in
      let mutation = scheduler.replaceRealtime(token: token, contract: contract)
      return (result: mutation, commit: mutation == .committed)
    }
    if let failure = resolutionFailure(resolution) { return failure }
    guard case .outcome(let transaction) = resolution else { return .unsupported }
    switch transaction {
    case .committed:
      return .applied
    case .mutationRefused(let mutation):
      return schedulerRefusal(mutation)
    case .invalidPolicy, .jobLimitExceeded, .qosCeilingExceeded:
      return .denied
    case .notEntitled:
      return .notEntitled
    case .processTerminated, .invalidToken, .badState:
      return .badState
    case .inconsistentJobMembership, .inconsistentRealtimeAccounting:
      return .inconsistentMachineState
    }
  }

  /// Withdraw one deadline reservation under thermal or system policy
  /// authority. A committed withdrawal leaves execution state, job accounting
  /// and scheduler reservation state removed exactly once; any scheduler
  /// refusal restores the generationed contract and job reservation evidence.
  @_semantics("tarwin.context.any")
  public static func applyRealtimeRevocation<Backing: LifecycleTaskExecutionMutationBacking,
    Scheduler: LifecycleThreadControlScheduler>(
    backing: Backing,
    object: UnsafePointer<ObjectHeader>,
    scheduler: inout Scheduler
  ) -> LifecycleThreadControlOutcome {
    let resolution = unsafe LifecycleThreadManagementResolution.transactRealtimeRevocation(
      backing: backing,
      object: object
    ) { token, contract in
      let mutation = scheduler.revokeRealtime(token: token, contract: contract)
      return (result: mutation, commit: mutation == .committed)
    }
    if let failure = resolutionFailure(resolution) { return failure }
    guard case .outcome(let transaction) = resolution else { return .unsupported }
    switch transaction {
    case .committed:
      return .applied
    case .mutationRefused(let mutation):
      return schedulerRefusal(mutation)
    case .noReservation, .invalidToken, .badState:
      return .badState
    case .inconsistentJobMembership, .inconsistentRealtimeAccounting:
      return .inconsistentMachineState
    }
  }
}
