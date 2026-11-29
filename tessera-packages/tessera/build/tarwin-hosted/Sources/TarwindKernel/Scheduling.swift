import TarwinArchHosted
import TarwinSched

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

/// Map a scheduler-owned dispatch key; exhausted deadline budgets demote normally.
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

/// Apply on every scheduler class/budget transition, not on each gate call.
public func applyHostedSchedulingChange(_ key: DispatchKey, to thread: HostThread, periodNanos: UInt64 = 0) throws {
  try thread.apply(hostedSchedulingPolicy(key, periodNanos: periodNanos))
}

/// Machine edge of the hosted CPU. XNU owns host-thread frames and performs
/// the dispatch itself (HS-010); therefore save, restore and idle have no
/// layer-zero frame operation here. The heart still orders every Tarwin state
/// transition, while QoS/deadline state is translated to host policy.
struct HostedSchedulerMachine: SchedulerMachine {
  func save(thread: UInt64) {}
  func restore(thread: UInt64) {}
  func enterIdle() {}
}
