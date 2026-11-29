import TarwinArchHosted
import TarwinSched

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
