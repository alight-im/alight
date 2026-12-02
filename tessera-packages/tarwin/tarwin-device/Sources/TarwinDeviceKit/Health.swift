// Exact bootstrap-channel health scheduling (DeviceKit.md section 8.4). The
// manager shell owns the channel and monotonic clock; this value type decides
// when a ping is due, which answer may satisfy it, and when two consecutive
// expired pings make the driver hung. Keeping those decisions generation-bound
// prevents a late answer from one process instance or ping from being consumed
// as evidence for another.

public enum HealthPingAction: Equatable, Sendable {
  /// Send a bootstrap-channel ping carrying this nonzero generation.
  case sendPing(generation: UInt64)
  /// Two consecutive pings reached their deadlines without a timely answer.
  /// The shell kills the process and enters the restart path; it does not
  /// send further pings for this dead instance.
  case declareHung
}

/// Periodic health state for one driver process instance. A restart uses a
/// fresh scheduler, so generations need only be unique within the instance.
public struct HealthPingScheduler: Equatable, Sendable {
  public let intervalMilliseconds: UInt64
  /// Expired pings without an intervening timely answer.
  public private(set) var consecutiveMisses = 0
  public private(set) var nextPingDueAt: UInt64
  public private(set) var outstandingGeneration: UInt64?
  public private(set) var outstandingDeadline: UInt64?
  public private(set) var hung = false
  private var nextGeneration: UInt64 = 0

  /// `startedAt` is the monotonic millisecond stamp at which this process
  /// instance became subject to health checks. The first ping is due after
  /// one family interval, not at launch: section 8.4 specifies a ping
  /// interval rather than an additional launch probe.
  public init(intervalMilliseconds: UInt64, startedAt: UInt64) {
    precondition(intervalMilliseconds > 0, "health ping interval must be nonzero")
    self.intervalMilliseconds = intervalMilliseconds
    nextPingDueAt = startedAt &+ intervalMilliseconds
  }

  public init(policy: HealthPolicy, startedAt: UInt64) {
    self.init(intervalMilliseconds: policy.intervalMilliseconds, startedAt: startedAt)
  }

  /// Evaluate the schedule at monotonic millisecond time `now`. A ping is
  /// expired when the full interval has elapsed (`now >= deadline`); an
  /// answer at that same stamp is already late. Expiry of the first of two
  /// pings immediately makes the next periodic ping due, so a timely manager
  /// timer does not insert an extra idle interval between the two probes.
  /// Only one expiry is counted for one outstanding ping even if the shell's
  /// timer itself was delayed: unsent pings cannot have been missed.
  public mutating func evaluate(at now: UInt64) -> [HealthPingAction] {
    guard !hung else { return [] }
    if let deadline = outstandingDeadline, now >= deadline {
      consecutiveMisses += 1
      outstandingGeneration = nil
      outstandingDeadline = nil
      if consecutiveMisses >= 2 {
        hung = true
        return [.declareHung]
      }
    }
    guard outstandingGeneration == nil, now >= nextPingDueAt else { return [] }
    nextGeneration &+= 1
    // UInt64 millisecond monotonic time cannot wrap in any representable
    // uptime; generation zero is reserved even if the impossible happened.
    if nextGeneration == 0 { nextGeneration = 1 }
    outstandingGeneration = nextGeneration
    outstandingDeadline = now &+ intervalMilliseconds
    nextPingDueAt = now &+ intervalMilliseconds
    return [.sendPing(generation: nextGeneration)]
  }

  /// Consume one answer. Only the exact outstanding generation before its
  /// deadline is health evidence. Unknown, duplicate, stale or late answers
  /// are ignored and in particular do not clear the consecutive-miss streak.
  /// Returns true when the answer was accepted.
  public mutating func answer(generation: UInt64, at now: UInt64) -> Bool {
    guard !hung, generation == outstandingGeneration,
      let deadline = outstandingDeadline, now < deadline
    else { return false }
    outstandingGeneration = nil
    outstandingDeadline = nil
    consecutiveMisses = 0
    return true
  }
}

public extension HealthPolicy {
  /// Create the health schedule for one newly started driver process using
  /// this family policy.
  func scheduler(startedAt: UInt64) -> HealthPingScheduler {
    HealthPingScheduler(policy: self, startedAt: startedAt)
  }
}

/// The combined effect of one health-timer evaluation. `pingGeneration` is a
/// bootstrap-channel message the shell must send; `supervisorActions` are the
/// ordinary restart-path actions when the ping schedule declared the process
/// hung.
public struct DriverHealthEvaluation: Equatable, Sendable {
  public let pingGeneration: UInt64?
  public let supervisorActions: [SupervisorAction]
}

/// Evaluate health for the process instance currently serving a node. The
/// shell owns one scheduler per process instance and drops it when that
/// instance exits. A hang is not an independent shell policy decision: it is
/// fed into the node's supervisor as `.hung`, so the same kernel teardown,
/// restart budget, backoff and logging path handles it as every other driver
/// failure. The supervisor's lifecycle table accepts hang restart only for
/// Running or Suspended nodes; probe/start transport timeouts remain separate
/// shell inputs to `probeDeclined`/`startFailed`.
public func evaluateDriverHealth(
  _ health: inout HealthPingScheduler, node: inout NodeSupervisor, at now: UInt64
) -> DriverHealthEvaluation {
  var ping: UInt64?
  var supervisorActions: [SupervisorAction] = []
  for action in health.evaluate(at: now) {
    switch action {
    case .sendPing(let generation): ping = generation
    case .declareHung:
      supervisorActions.append(contentsOf: node.driverFailed(at: now, cause: .hung))
    }
  }
  return DriverHealthEvaluation(pingGeneration: ping, supervisorActions: supervisorActions)
}

/// Supervisor actions for one node affected by a process-wide health event.
/// Nodes are always emitted in ascending registry-identifier order because
/// `DriverProcessRegistry.members` is sorted.
public struct DriverHealthNodeActions: Equatable, Sendable {
  public let node: UInt64
  public let actions: [SupervisorAction]
}

/// The effect of evaluating one driver process's health in either process
/// model. There is at most one bootstrap ping because the process has one
/// bootstrap channel regardless of how many nodes it serves.
public struct DriverProcessHealthEvaluation: Equatable, Sendable {
  public let pingGeneration: UInt64?
  public let nodeActions: [DriverHealthNodeActions]
  /// Process members for which the shell failed to supply a supervisor. In a
  /// consistent manager this is empty; exposing it keeps a bookkeeping fault
  /// from looking like a successful restart fan-out.
  public let missingSupervisors: [UInt64]
}

/// Evaluate health for a whole driver process and fan a hang out to every
/// node membership of that process (section 8.6: a shared-process crash
/// restarts all its nodes). `processes` supplies exact membership; `nodes`
/// supplies each node's own supervisor. Each supervisor still receives the
/// ordinary `.killDriver` action because that action is node-scoped in the
/// lifecycle machine; when several nodes share `process`, the shell executes
/// the process kill once and the per-node slot/family teardown for every
/// node. Missing supervisors indicate a shell accounting inconsistency and
/// are not invented here.
public func evaluateDriverProcessHealth(
  _ health: inout HealthPingScheduler, process: DriverProcessKey,
  processes: DriverProcessRegistry, nodes: inout [UInt64: NodeSupervisor], at now: UInt64
) -> DriverProcessHealthEvaluation {
  var ping: UInt64?
  var affected: [DriverHealthNodeActions] = []
  var missing: [UInt64] = []
  for action in health.evaluate(at: now) {
    switch action {
    case .sendPing(let generation):
      ping = generation
    case .declareHung:
      for nodeID in processes.members(of: process) {
        guard var supervisor = nodes[nodeID] else {
          missing.append(nodeID)
          continue
        }
        let actions = supervisor.driverFailed(at: now, cause: .hung)
        nodes[nodeID] = supervisor
        affected.append(DriverHealthNodeActions(node: nodeID, actions: actions))
      }
    }
  }
  return DriverProcessHealthEvaluation(
    pingGeneration: ping, nodeActions: affected, missingSupervisors: missing)
}
