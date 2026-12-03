import TarwinIPC
import TarwinIPCObservers

/// The `RingPollingPolicy` that `grantRingPolling` consults: the pinned
/// `PowerResourcePolicy`, read under the power-policy lock.
public struct DedicatedPollingPolicy: RingPollingPolicy {
  private let policy: UnsafePointer<PowerResourcePolicy>

  /// `policy` stays pinned and alive for as long as this value is used.
  public init(pinned policy: UnsafePointer<PowerResourcePolicy>) {
    self.policy = policy
  }

  public func allowsDedicatedPolling(process: UInt64, cpu: UInt32) -> Bool {
    policy.pointee.allowsDedicatedPolling(process: process, cpu: cpu)
  }
}

/// Take back every polling grant, after a sleep was admitted or a shutdown
/// began and before the secondary CPUs are parked. Returns how many CPUs are
/// still handing their rings back: each needs further `ringPollPass` calls,
/// and the caller parks nothing until a later call here returns zero.
public func suspendRingPolling<M: RingPollMachine>(
  _ policy: borrowing PowerResourcePolicy, machine: inout M
) -> Int {
  var retiring = 0
  policy.forEachAllowance { process, _ in
    if case .retiring = machine.withDirectory({ $0.revoke(process: process) }) { retiring += 1 }
  }
  return retiring
}

/// Dedicate the allowed CPUs again once the transition is over. Returns how
/// many allowances are polling; one whose CPU is still busy from before is
/// granted by a later call.
public func resumeRingPolling<M: RingPollMachine>(
  _ policy: UnsafePointer<PowerResourcePolicy>, machine: inout M
) -> Int {
  var polling = 0
  let view = DedicatedPollingPolicy(pinned: policy)
  policy.pointee.forEachAllowance { process, cpu in
    switch grantRingPolling(process: process, cpu: cpu, policy: view, machine: &machine) {
    case .admitted(.granted), .admitted(.unchanged): polling += 1
    default: break
    }
  }
  return polling
}
