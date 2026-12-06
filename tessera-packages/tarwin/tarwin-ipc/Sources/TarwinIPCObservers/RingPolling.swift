import TarwinIPC
import TarwinObject

/// One polling turn: the ring decision and how many submissions it consumed.
public struct RingPollTurn: Equatable {
  public let decision: PortEnterDecision
  public let consumed: UInt32

  public init(decision: PortEnterDecision, consumed: UInt32) {
    self.decision = decision
    self.consumed = consumed
  }
}

/// Decides which process may have a CPU dedicated to polling its port rings
/// (Tarwin section 10.5 rule 2: system services only, through the `Power`
/// resource's policy). The power composition conforms to this; nothing else
/// admits a grant.
public protocol RingPollingPolicy {
  /// Whether `process` is a system service that the Power policy currently
  /// allows to keep `cpu` out of its idle states for polling.
  func allowsDedicatedPolling(process: UInt64, cpu: UInt32) -> Bool
}

/// The outcome of asking the `Power` resource's policy for a dedicated
/// polling CPU (Tarwin §10.5 rule 2). Admission is the policy's alone: the
/// directory never second-guesses a refusal, and a grant covers the rings
/// the process already holds when it arrives after they exist.
public enum RingPollAdmission: Equatable {
  case admitted(RingPollGrant)
  /// The Power policy refuses this process or this CPU.
  case refused
}

/// What the dedicated CPU's polling loop needs from the kernel composition.
public protocol RingPollMachine {
  associatedtype Work: PortRingWork
  /// Run `body` under the polling directory's lock. The lock is never held
  /// while a port is locked.
  mutating func withDirectory<R>(_ body: (inout RingPollDirectory) -> R) -> R
  /// Find the live port object by its koid and run `body` holding the port
  /// lock and the owner process's handle-table lock, exactly as `Port.enter`
  /// does for a caller. Returns nil when no such port is alive any more.
  mutating func withPolledPort(
    _ port: UInt64, process: UInt64,
    _ body: (inout PortObject, inout HandleTable, inout Work, UInt64) -> RingPollTurn
  ) -> RingPollTurn?
}

/// How one pass of a dedicated polling CPU ended. The pass never waits for
/// a notification: a quiet pass means a whole round of the process's rings
/// consumed nothing, so the loop relaxes the CPU and starts the next pass,
/// and `unassigned` hands the CPU back to the scheduler.
public enum RingPollPass: Equatable {
  /// No process holds this CPU; it returns to the scheduler.
  case unassigned
  /// The budget ran out with rings still producing work.
  case busy(consumed: UInt32)
  /// A whole round of the process's rings held nothing. The CPU executes its
  /// relax hint and starts the next pass; it does not sleep.
  case quiet(consumed: UInt32)
}

/// Admit a polling grant through the Power policy.
public func grantRingPolling<M: RingPollMachine, P: RingPollingPolicy>(
  process: UInt64, cpu: UInt32, policy: borrowing P, machine: inout M
) -> RingPollAdmission {
  guard policy.allowsDedicatedPolling(process: process, cpu: cpu) else { return .refused }
  return .admitted(machine.withDirectory { $0.grant(process: process, cpu: cpu) })
}

/// One pass of a dedicated polling CPU: up to `budget` ring turns, round
/// robin over the rings of the process that holds this CPU. The CPU's loop
/// calls this again and again between its interrupt and preemption points;
/// it runs with no lock held between turns.
///
/// A port whose turn fails (closed, or its rings corrupted by the
/// process) leaves the directory: no later turn could consume from it.
public func ringPollPass<M: RingPollMachine>(
  cpu: UInt32, budget: UInt32, machine: inout M
) -> RingPollPass {
  var consumed: UInt32 = 0
  var turns: UInt32 = 0
  while turns < budget {
    turns += 1
    switch machine.withDirectory({ $0.step(cpu: cpu) }) {
    case .unassigned:
      return .unassigned
    case .empty:
      return .quiet(consumed: consumed)
    case .retire(let port, let process):
      // The ordinary turn that restores notifications. Its failure needs no
      // repair: a dead ring has nobody to notify.
      let turn = machine.withPolledPort(port, process: process) { entry, table, work, now in
        entry.stopPolling(process: process, table: &table, now: now, work: &work)
      }
      if let turn { consumed &+= turn.consumed }
    case .poll(let port, let process):
      let turn = machine.withPolledPort(port, process: process) { entry, table, work, now in
        entry.pollTurn(process: process, table: &table, now: now, work: &work)
      }
      guard let turn, turn.decision == .ready || turn.decision == .wouldSleep else {
        // Not a turn that found the ring empty: it says nothing about
        // whether the round was quiet.
        _ = machine.withDirectory { $0.withdraw(port: port) }
        continue
      }
      consumed &+= turn.consumed
      if machine.withDirectory({ $0.finished(cpu: cpu, consumed: turn.consumed) }) == .quiet {
        return .quiet(consumed: consumed)
      }
    }
  }
  return .busy(consumed: consumed)
}
