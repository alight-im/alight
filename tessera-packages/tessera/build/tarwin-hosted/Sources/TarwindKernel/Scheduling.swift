import TarwinArchHosted
import TarwinObjectCalls
import TarwinSched
import TarwinTaskProtocol
import TarwinTaskTransport

/// LibTessera QoS values exclude the scheduler's idle class. Realtime
/// requires a separately admitted policy, so its base class is interactive.
func hostedBaseSchedulingClass(_ qos: UInt32) -> UInt8 {
  switch qos {
  case 0: return SchedClass.background
  case 1: return SchedClass.utility
  case 2: return SchedClass.normal
  case 3: return SchedClass.initiated
  default: return SchedClass.interactive
  }
}

func hostedThreadSchedulingPolicy(_ qos: UInt32, threadID: UInt64) -> HostSchedulingPolicy {
  let key = DispatchKey(
    qos: hostedBaseSchedulingClass(qos), readySince: 0, virtualStart: 0,
    virtualDeadline: 0, classVirtualTime: 0, absoluteDeadline: 0,
    remainingBudget: 0, threadId: threadID)
  return hostedSchedulingPolicy(key)
}

func hostedPolicyCommand(threadID: UInt64, operation: ThreadOperation) -> TaskCommand? {
  switch operation {
  case .kill:
    return nil
  case .setRealtime(let period, let computation, let constraint):
    return .setThreadPolicy(
      id: threadID, policy: 1, periodNanos: period, computationNanos: computation,
      constraintNanos: constraint)
  case .setQos(let qos):
    let kind: UInt32
    switch hostedThreadSchedulingPolicy(qos, threadID: threadID) {
    case .interactive: kind = 0
    case .default: kind = 2
    case .background: kind = 3
    case .userInitiated: kind = 4
    case .utility: kind = 5
    case .realtime: return nil
    }
    return .setThreadPolicy(
      id: threadID, policy: kind, periodNanos: 0, computationNanos: 0, constraintNanos: 0)
  }
}

/// The caller holds the scheduler lock throughout preflight, host application
/// and commit, using one timestamp. A host refusal leaves the queue unchanged.
func applyHostedThreadScheduling<Machine: SchedulerMachine>(
  _ heart: inout SchedulerHeart<Machine>, threadID: UInt64, now: UInt64,
  operation: ThreadOperation, apply: (TaskCommand) -> ThreadApplyResult
) -> ThreadApplyResult {
  guard let command = hostedPolicyCommand(threadID: threadID, operation: operation) else {
    return .badState
  }
  switch operation {
  case .kill:
    return .badState
  case .setQos(let qos):
    let target = hostedBaseSchedulingClass(qos)
    guard heart.canReclassify(threadID, qos: target, now: now) else { return .badState }
    let applied = apply(command)
    guard applied == .ok else { return applied }
    return heart.reclassify(threadID, qos: target, now: now) ? .ok : .badState
  case .setRealtime(let period, let computation, let constraint):
    guard heart.canReclassifyDeadline(
      threadID, budget: computation, period: period, deadline: constraint, now: now,
      jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: true)
    else { return .denied }
    let applied = apply(command)
    guard applied == .ok else { return applied }
    return heart.reclassifyDeadline(
      threadID, budget: computation, period: period, deadline: constraint, now: now,
      jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: true) ? .ok : .badState
  }
}

extension CallContext {
  func applyScheduling(
    threadID: UInt64, processID: TarwindProcessID, target: KernelProcess,
    operation: ThreadOperation
  ) -> ThreadApplyResult {
    var transportError: TaskTransportError?
    let result = applyHostedThreadScheduling(
      &state.schedulerHeart, threadID: threadID, now: state.now().monotonic,
      operation: operation
    ) { command in
      // Kernel-created logical threads have no separate task host.
      guard let hosted = target.hosted else { return .ok }
      // XNU's realtime computation is a dispatch quantum, not a per-period
      // budget. Until actual host execution can be enforced, do not promise
      // Tarwin's deadline contract or change either scheduling state.
      switch operation {
      case .setRealtime, .setQos(5): return .unsupported
      default: break
      }
      switch hosted.task.command(command, timeout: 2_000) {
      case .success(let reply):
        if reply.status == KERN_SUCCESS { return .ok }
        if reply.status == KERN_NOT_SUPPORTED { return .unsupported }
        return .denied
      case .failure(let error):
        transportError = error
        return .badState
      }
    }
    if let transportError, let hosted = target.hosted {
      state.failHostedPolicyTransport(processID, error: transportError) {
        hosted.task.requestTermination()
      }
      return .badState
    }
    return result
  }
}

/// Map a scheduler-owned dispatch key to a host policy. The realtime mapping
/// is only a host hint; it does not enforce Tarwin's per-period budget.
public func hostedSchedulingPolicy(_ key: DispatchKey, periodNanos: UInt64 = 0) -> HostSchedulingPolicy {
  switch key.effective() {
  case SchedClass.deadline:
    return .realtime(periodNanos: periodNanos, computationNanos: key.remainingBudget)
  case SchedClass.interactive: return .interactive
  case SchedClass.initiated: return .userInitiated
  case SchedClass.utility: return .utility
  case SchedClass.background, SchedClass.idle: return .background
  default: return .default
  }
}

/// Failure to apply a scheduler policy to a hosted worker.
public enum HostedSchedulingChangeError: Error, Equatable, Sendable {
  /// The host cannot enforce Tarwin's per-period deadline budget.
  case deadlineUnsupported
}

/// Apply a non-deadline scheduler class transition to a hosted worker.
/// An unexhausted deadline cannot be enforced by the host policy.
public func applyHostedSchedulingChange(_ key: DispatchKey, to thread: HostThread, periodNanos: UInt64 = 0) throws {
  guard key.effective() != SchedClass.deadline else {
    throw HostedSchedulingChangeError.deadlineUnsupported
  }
  try thread.apply(hostedSchedulingPolicy(key, periodNanos: periodNanos))
}

/// Machine edge of the hosted CPU. XNU owns host-thread frames and performs
/// the dispatch itself (HS-010); therefore save, restore and idle have no
/// layer-zero frame operation here. The heart still orders every Tarwin state
/// transition, while ordinary QoS is translated to host policy. Hosted
/// deadline admission remains unsupported.
struct HostedSchedulerMachine: SchedulerMachine {
  func save(thread: UInt64) {}
  func restore(thread: UInt64) {}
  func enterIdle() {}
}
