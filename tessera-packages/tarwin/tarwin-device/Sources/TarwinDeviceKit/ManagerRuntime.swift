// The DeviceKit manager lifecycle runtime: the serialized composition of
// candidate matching policy, per-node supervision, process membership,
// bootstrap health scheduling and exact restart-timer ownership across every
// node (DeviceKit.md sections 6.5, 8.3, 8.4, 8.5.4 and 8.6). This is pure
// decision logic a manager shell puts behind one lock or actor: every effect
// on the world stays an action the shell executes, and the runtime never
// allocates from input it does not own beyond the fixed per-node and
// per-process records exact live devices require.
//
// Exact failure ownership is the point of the composition. A process exit
// whose termination the manager already ordered — a kill after a hang or
// crash declaration, or the stop of a removed node — is not a new failure:
// the exit is swallowed for nodes already restarting or removed rather than
// consuming the restart budget twice. An exit with no such ordered
// termination is a failure of exactly the bound members of that process, in
// ascending node order, never of unrelated devices. A restart backoff timer
// is owned per node with a nonzero generation: a stale fire, a fire for a
// node whose device left, or a fire superseded by a newer backoff is inert
// before it can launch a replacement for the wrong instance.

/// One supervisor action annotated with the node it belongs to. The shell
/// executes these in batch order; ordering across nodes of one shared
/// process is ascending node order because `DriverProcessRegistry.members`
/// is sorted.
public struct ManagerNodeAction: Equatable, Sendable {
  public let node: UInt64
  public let action: SupervisorAction

  public init(node: UInt64, action: SupervisorAction) {
    self.node = node
    self.action = action
  }
}

/// A bootstrap-channel ping the shell must send to one driver process
/// instance, carrying the exact generation the answer must echo.
public struct ManagerProcessPing: Equatable, Sendable {
  public let process: DriverProcessKey
  public let generation: UInt64

  public init(process: DriverProcessKey, generation: UInt64) {
    self.process = process
    self.generation = generation
  }
}

/// The exact restart backoff timer the runtime armed or rearmed for one
/// node. The shell arms its own timer from `dueAt` and presents `generation`
/// back to `restartTimerFired`; a newer entry for the same node retires every
/// older generation without any separate cancellation message.
public struct ManagerRestartTimer: Equatable, Sendable {
  public let node: UInt64
  public let generation: UInt64
  /// Monotonic milliseconds at which the replacement may start.
  public let dueAt: UInt64

  public init(node: UInt64, generation: UInt64, dueAt: UInt64) {
    self.node = node
    self.generation = generation
    self.dueAt = dueAt
  }
}

/// The ordered effect of one runtime event. Everything the shell has to do
/// is in here; nothing in the runtime blocks, allocates unboundedly or asks
/// back.
public struct ManagerDecision: Equatable, Sendable {
  public var nodeActions: [ManagerNodeAction] = []
  public var pings: [ManagerProcessPing] = []
  public var restartTimers: [ManagerRestartTimer] = []

  public init() {}

  /// No effect at all: the input was stale, unknown or already handled.
  public static let empty = ManagerDecision()

  public var isEmpty: Bool {
    nodeActions.isEmpty && pings.isEmpty && restartTimers.isEmpty
  }
}

/// The manager runtime. One value owns every node's supervisor, the process
/// membership registry, the per-instance health schedulers and the live
/// restart timers. Lookups are indexed by node or process key: the cost of
/// any event depends on the nodes of the one process it touches, never on
/// unrelated devices.
public struct DeviceKitManagerRuntime: Sendable {
  /// Cap on log records drained from supervisors but not yet collected by
  /// the shell. Overflow is explicit; a burst of failures across the machine
  /// can never grow the manager without bound.
  public static let pendingLogLimit = 256

  public private(set) var supervisors: [UInt64: NodeSupervisor] = [:]
  public private(set) var processes = DriverProcessRegistry()
  /// One health scheduler per live driver process instance. The scheduler
  /// belongs to the instance: it is dropped when the instance fails or
  /// exits, and a replacement instance starts a fresh one, so a late answer
  /// is never consumed as health evidence for another instance.
  public private(set) var health: [DriverProcessKey: HealthPingScheduler] = [:]
  /// The shell-chosen instance token of the process currently bound under
  /// each key. `DriverProcessKey` is the logical identity of section 8.6 and
  /// a replacement instance of the same driver reuses it, so membership alone
  /// cannot distinguish instances: the exit of the old instance must never
  /// unbind the replacement's nodes or end its health evidence.
  public private(set) var instanceOfProcess: [DriverProcessKey: UInt64] = [:]
  /// The live restart timer per node, if any. Replacement generations
  /// strictly increase per node; zero is never a live generation.
  private var restartTimers: [UInt64: (generation: UInt64, dueAt: UInt64)] = [:]
  private var nextRestartGeneration: [UInt64: UInt64] = [:]
  /// Exact outstanding client-request counts of live nodes, keyed by node.
  /// Only nonzero counts occupy an entry, so the storage belongs to live
  /// demand rather than to every device the machine has ever seen, and a
  /// node leaving the machine drops its entry in the same event that retires
  /// its supervision (DV-164). The shell reports the same counts it already
  /// reports for the section 8.8 idle point.
  private var outstandingRequestCounts: [UInt64: UInt64] = [:]
  public private(set) var pendingLogs: [DeviceKitLogEvent] = []
  public private(set) var logsOverflowed = false

  public init() {}

  // MARK: - Queries

  public func state(of node: UInt64) -> NodeState? {
    supervisors[node]?.state
  }

  public func process(for node: UInt64) -> DriverProcessKey? {
    processes.process(for: node)
  }

  public func members(of process: DriverProcessKey) -> [UInt64] {
    processes.members(of: process)
  }

  public func pendingRestartTimer(for node: UInt64) -> (generation: UInt64, dueAt: UInt64)? {
    restartTimers[node]
  }

  /// Drain the structured records supervisors emitted since the previous
  /// drain. The shell writes them to subsystem `tessera.devicekit` after
  /// every event batch it executes.
  public mutating func drainLogs() -> [DeviceKitLogEvent] {
    defer {
      pendingLogs.removeAll(keepingCapacity: true)
      logsOverflowed = false
    }
    return pendingLogs
  }

  // MARK: - Internal helpers

  private mutating func absorbLogs(of node: UInt64) {
    guard var supervisor = supervisors[node] else { return }
    let drained = supervisor.drainLogEvents()
    supervisors[node] = supervisor
    for event in drained {
      appendLog(event)
    }
  }

  /// Buffer one exact manager event for the shell's next drain. The bound is
  /// the same one supervisor records obey: overflow is explicit rather than
  /// silent loss or unbounded growth.
  private mutating func appendLog(_ event: DeviceKitLogEvent) {
    guard pendingLogs.count < Self.pendingLogLimit else {
      logsOverflowed = true
      return
    }
    pendingLogs.append(event)
  }

  /// Wrap one node's supervisor actions into the decision, arming exact
  /// restart timers for backoff actions. `now` is the event's own monotonic
  /// stamp: the backoff of section 8.5.4 is measured from the failure.
  private mutating func absorb(
    node: UInt64, actions: [SupervisorAction], at now: UInt64, into decision: inout ManagerDecision
  ) {
    for action in actions {
      if case .scheduleRestart(let delay) = action {
        let generation = (nextRestartGeneration[node] ?? 0) &+ 1
        // UInt64 monotonic millisecond time cannot wrap in any representable
        // uptime; generation zero stays reserved even if the impossible
        // happened.
        let exact = generation == 0 ? 1 : generation
        nextRestartGeneration[node] = exact
        let dueAt = now &+ delay
        restartTimers[node] = (generation: exact, dueAt: dueAt)
        decision.restartTimers.append(
          ManagerRestartTimer(node: node, generation: exact, dueAt: dueAt))
      }
      decision.nodeActions.append(ManagerNodeAction(node: node, action: action))
    }
    absorbLogs(of: node)
  }

  /// Apply one mutating supervisor operation for `node` if a live supervisor
  /// exists, absorbing actions, timers and logs. Unknown nodes are inert:
  /// events for devices that never arrived or already left change nothing.
  private mutating func withSupervisor(
    _ node: UInt64, at now: UInt64, into decision: inout ManagerDecision,
    _ operation: (inout NodeSupervisor) -> [SupervisorAction]
  ) {
    guard var supervisor = supervisors[node] else { return }
    let actions = operation(&supervisor)
    supervisors[node] = supervisor
    absorb(node: node, actions: actions, at: now, into: &decision)
  }

  /// Drop the health schedule of one dead process instance. Pinging a
  /// crashed or hung instance is meaningless: the answer can never arrive,
  /// and section 8.4's evidence belongs to exact generations of the live
  /// instance only.
  private mutating func dropHealth(of process: DriverProcessKey) {
    health[process] = nil
  }

  /// Bind `node` into its driver process and start health evidence for the
  /// instance. A stale binding of an instance the manager already killed or
  /// stopped never blocks the replacement: the newest exact instance owns
  /// the membership. Health scheduling begins only for a newly launched
  /// process or one whose schedule is missing; attaching a node to a live
  /// shared process keeps the instance's existing schedule, because the ping
  /// belongs to the process, not the node (section 8.6).
  private mutating func bindStartedNode(
    _ node: UInt64, identity: DriverIdentity, model: DriverProcessModel,
    instance: UInt64, families: [String], at now: UInt64
  ) {
    if processes.process(for: node) != nil {
      _ = processes.unbind(node: node)
    }
    guard let binding = processes.bind(identity, node: node, model: model) else { return }
    if binding.launchNewProcess || instanceOfProcess[binding.key] == nil {
      instanceOfProcess[binding.key] = instance
    }
    if binding.launchNewProcess || health[binding.key] == nil {
      let policy = HealthPolicy(families: families)
      health[binding.key] = policy.scheduler(startedAt: now)
    }
  }

  // MARK: - Discovery and matching

  /// A device appeared in the registry. `candidates` are the installer's
  /// ranked matches for its properties; section 6.5 overrides are applied
  /// here, centrally, so no shell or driver can reorder them differently per
  /// node. A candidate list that is empty leaves the node Discovered and is
  /// reported once at Notice by the supervisor itself.
  public mutating func nodeDiscovered(
    node: UInt64, stableID: StableNodeID,
    candidates: [MatchCandidate], overrides: [MatchOverride], at now: UInt64
  ) -> ManagerDecision {
    // One node has exactly one supervisor for its exact lifetime. A repeated
    // discovery for a live node is a shell bookkeeping error, not a second
    // device.
    guard supervisors[node] == nil else { return .empty }
    var decision = ManagerDecision()
    let ranked = applyOverrides(candidates, overrides: overrides)
    var supervisor = NodeSupervisor(node: node, stableID: stableID, candidates: ranked)
    let actions = supervisor.candidateAvailable()
    supervisors[node] = supervisor
    absorb(node: node, actions: actions, at: now, into: &decision)
    return decision
  }

  /// After budget exhaustion the shell advances the node to its next
  /// candidate (section 8.5.4).
  public mutating func advanceFailedNode(_ node: UInt64, at now: UInt64) -> ManagerDecision {
    var decision = ManagerDecision()
    withSupervisor(node, at: now, into: &decision) { $0.tryNextCandidateAfterFailure() }
    return decision
  }

  // MARK: - Probe and start answers

  public mutating func probeAccepted(_ node: UInt64, at now: UInt64) -> ManagerDecision {
    var decision = ManagerDecision()
    withSupervisor(node, at: now, into: &decision) { $0.probeAccepted() }
    return decision
  }

  public mutating func probeDeclined(
    _ node: UInt64, failure: DeviceKitProbeFailure = .declined(reason: nil), at now: UInt64
  ) -> ManagerDecision {
    var decision = ManagerDecision()
    withSupervisor(node, at: now, into: &decision) { $0.probeDeclined(failure) }
    return decision
  }

  public mutating func startFailed(_ node: UInt64, at now: UInt64) -> ManagerDecision {
    var decision = ManagerDecision()
    withSupervisor(node, at: now, into: &decision) { $0.startFailed() }
    return decision
  }

  /// The initial `start` of the driver serving `node` succeeded. The node
  /// must have reached Running through the exact instance this answer
  /// belongs to: an answer consumed after the node moved on — removal, a
  /// restart, a fallback to another candidate — binds nothing, because
  /// membership is exact device authority and cannot belong to an instance
  /// the supervisor no longer expects.
  /// `instance` is the shell's nonzero token for this exact process
  /// instance (a launch ordinal or process identity), unique per instance of
  /// the driver. It never needs to be random, only never reused for two
  /// overlapping instances of one driver.
  public mutating func driverStarted(
    node: UInt64, identity: DriverIdentity, model: DriverProcessModel,
    instance: UInt64, families: [String], at now: UInt64
  ) -> ManagerDecision {
    var decision = ManagerDecision()
    var becameRunning = false
    withSupervisor(node, at: now, into: &decision) { supervisor in
      let actions = supervisor.started()
      becameRunning = supervisor.state == .running
      return actions
    }
    if becameRunning {
      bindStartedNode(
        node, identity: identity, model: model, instance: instance, families: families, at: now)
    }
    return decision
  }

  // MARK: - Power calls

  public mutating func requestSuspend(
    _ node: UInt64, target: NodePowerState, at now: UInt64
  ) -> ManagerDecision {
    var decision = ManagerDecision()
    withSupervisor(node, at: now, into: &decision) { $0.requestSuspend(target: target) }
    return decision
  }

  public mutating func suspendSucceeded(_ node: UInt64, at now: UInt64) -> ManagerDecision {
    var decision = ManagerDecision()
    withSupervisor(node, at: now, into: &decision) { $0.suspendSucceeded() }
    return decision
  }

  public mutating func suspendFailed(_ node: UInt64) {
    guard var supervisor = supervisors[node] else { return }
    supervisor.suspendFailed()
    supervisors[node] = supervisor
  }

  public mutating func requestResume(_ node: UInt64, at now: UInt64) -> ManagerDecision {
    var decision = ManagerDecision()
    withSupervisor(node, at: now, into: &decision) { $0.requestResume() }
    return decision
  }

  public mutating func resumeSucceeded(_ node: UInt64, at now: UInt64) -> ManagerDecision {
    var decision = ManagerDecision()
    withSupervisor(node, at: now, into: &decision) { $0.resumeSucceeded() }
    return decision
  }

  public mutating func resumeFailed(_ node: UInt64) {
    guard var supervisor = supervisors[node] else { return }
    supervisor.resumeFailed()
    supervisors[node] = supervisor
  }

  // MARK: - Process exit, failure ownership

  /// The driver process exited. `cause` is what the shell knows: `.crash`
  /// for a fault, `.terminated` for any other unhandled exit. The exit is a
  /// failure of exactly the members still Running or Suspended. A member
  /// already Restarting or Removed had its termination ordered by the
  /// manager — the kill after a hang declaration, the stop of a removed
  /// device — and the exit is the expected consequence of that order, never
  /// a second failure consuming the budget again. An unknown process or a
  /// process with no live members is inert: probe instances and
  /// start-failure launches are never bound, so their exits can never be
  //  confused with the failure of a running driver.
  public mutating func processExited(
    _ process: DriverProcessKey, instance: UInt64, cause: DeviceKitRestartCause, at now: UInt64
  ) -> ManagerDecision {
    var decision = ManagerDecision()
    // The exit belongs to an exact instance. A replacement already bound
    // under the same logical key makes the old instance's exit inert: its
    // members migrated or were unbound when the replacement started, and
    // the replacement's health evidence is not the dead instance's.
    guard instanceOfProcess[process] == instance else { return .empty }
    let members = processes.members(of: process)
    instanceOfProcess[process] = nil
    guard !members.isEmpty else {
      dropHealth(of: process)
      return .empty
    }
    for node in members {
      guard let supervisor = supervisors[node] else { continue }
      // Ordered terminations: the failure was already recorded when the
      // manager declared it, and removal is not a failure at all.
      if supervisor.state == .restarting || supervisor.state == .removed { continue }
      withSupervisor(node, at: now, into: &decision) { $0.driverFailed(at: now, cause: cause) }
    }
    for node in members {
      _ = processes.unbind(node: node)
    }
    dropHealth(of: process)
    return decision
  }

  // MARK: - Health

  /// The shell's health timer for one process fired. At most one bootstrap
  /// ping is emitted because the process has one bootstrap channel however
  /// many nodes it serves. Two consecutive expired pings declare the
  /// instance hung and fan the failure out to every node it serves; the
  /// dead instance's schedule is dropped, so no further ping is sent to a
  /// process the manager is killing.
  public mutating func evaluateHealth(
    _ process: DriverProcessKey, at now: UInt64
  ) -> ManagerDecision {
    guard var scheduler = health[process] else { return .empty }
    var decision = ManagerDecision()
    var hung = false
    for action in scheduler.evaluate(at: now) {
      switch action {
      case .sendPing(let generation):
        decision.pings.append(ManagerProcessPing(process: process, generation: generation))
      case .declareHung:
        hung = true
      }
    }
    health[process] = scheduler
    if hung {
      for node in processes.members(of: process) {
        withSupervisor(node, at: now, into: &decision) {
          $0.driverFailed(at: now, cause: .hung)
        }
      }
      dropHealth(of: process)
    }
    return decision
  }

  /// One bootstrap-channel answer arrived. Only the exact outstanding
  /// generation of the exact live instance before its deadline is health
  /// evidence; anything else is ignored here exactly as in the scheduler.
  public mutating func healthAnswered(
    _ process: DriverProcessKey, generation: UInt64, at now: UInt64
  ) {
    guard var scheduler = health[process] else { return }
    _ = scheduler.answer(generation: generation, at: now)
    health[process] = scheduler
  }

  // MARK: - Restart timers and replacement instances

  /// A restart backoff timer fired. Only the exact live generation of the
  /// exact node starts a replacement: a stale fire after a rearm, a fire for
  /// a device that left, or a fire the manager never armed is inert before
  /// it can hand the device to an instance the budget did not admit.
  public mutating func restartTimerFired(
    _ node: UInt64, generation: UInt64, at now: UInt64
  ) -> ManagerDecision {
    guard let live = restartTimers[node], live.generation == generation else { return .empty }
    restartTimers[node] = nil
    var decision = ManagerDecision()
    withSupervisor(node, at: now, into: &decision) { $0.restartDue() }
    return decision
  }

  /// The replacement instance's `start` succeeded (section 8.3 row
  /// "Restarting: new instance started"). As with the first start, an answer
  /// for a node that moved on binds nothing.
  public mutating func restartStarted(
    node: UInt64, identity: DriverIdentity, model: DriverProcessModel,
    instance: UInt64, families: [String], at now: UInt64
  ) -> ManagerDecision {
    var decision = ManagerDecision()
    var becameRunning = false
    withSupervisor(node, at: now, into: &decision) { supervisor in
      let actions = supervisor.restartSucceeded(at: now)
      becameRunning = supervisor.state == .running
      return actions
    }
    if becameRunning {
      bindStartedNode(
        node, identity: identity, model: model, instance: instance, families: families, at: now)
    }
    return decision
  }

  /// The replacement instance refused or failed `start`: another failure of
  /// the same candidate on the same budget (DV-061).
  public mutating func restartStartFailed(_ node: UInt64, at now: UInt64) -> ManagerDecision {
    var decision = ManagerDecision()
    withSupervisor(node, at: now, into: &decision) { $0.restartStartFailed(at: now) }
    return decision
  }

  // MARK: - Outstanding requests

  /// The exact count of client requests outstanding against one live node.
  /// The shell reports every change as it does for the section 8.8 idle
  /// point; the runtime keeps the exact count so removal can own the
  /// DK-0050 diagnostic rather than guessing it from zero/nonzero edges.
  /// Zero counts free the entry. A report for a node the runtime does not
  /// supervise — never discovered or already removed — is inert, so a late
  /// report can never resurrect demand against a device that is gone.
  public mutating func outstandingRequests(node: UInt64, count: UInt64) {
    guard supervisors[node] != nil else { return }
    if count == 0 {
      outstandingRequestCounts[node] = nil
    } else {
      outstandingRequestCounts[node] = count
    }
  }

  /// The exact outstanding count of one node, for `devicekit status` and
  /// the removal diagnostic. Absent and zero are the same fact.
  public func outstandingRequestCount(of node: UInt64) -> UInt64 {
    outstandingRequestCounts[node] ?? 0
  }

  // MARK: - Removal

  /// Commit `node` to section 8.7 removal before its first asynchronous
  /// prepare or stop driver call. The visible lifecycle transition still
  /// belongs to `nodeRemoved` after the removal script, but failure ownership
  /// changes now: probe, start, power and restart answers already in flight
  /// become inert, an already armed restart timer is retired so its queued
  /// fire is stale, and a crash or hang can order only the idempotent kill,
  /// never a replacement for a device that is leaving. Removal has no cancel
  /// operation, so repeating the commitment is inert. Unknown nodes are
  /// inert; the shell commits exactly the scripted nodes it supervises.
  public mutating func nodeRemovalBegan(_ node: UInt64) {
    guard var supervisor = supervisors[node] else { return }
    supervisor.commitRemoval()
    supervisors[node] = supervisor
    restartTimers[node] = nil
  }

  /// The device left the machine in any state (section 8.3 row "Any"). The
  /// node stops being supervised: its restart timer is retired, its process
  /// membership is unbound, and a shared process keeps running for its
  /// surviving members while the last member's departure ends the instance's
  /// health evidence. Terminal supervision state is forgotten rather than
  /// accumulating with hot-plug history; events for the node are inert from
  /// here on, including the exit of the process the manager just stopped.
  /// A removal with exact requests still outstanding emits DK-0050 exactly
  /// once (DV-164): the count is forgotten in the same event, no path
  /// re-reports it, and the diagnostic is emitted after the supervisor's own
  /// removal records so the log reads in causal order.
  public mutating func nodeRemoved(_ node: UInt64, at now: UInt64) -> ManagerDecision {
    var decision = ManagerDecision()
    let process = processes.process(for: node)
    withSupervisor(node, at: now, into: &decision) { $0.removed() }
    if let process, case .stopProcess = processes.unbind(node: node) {
      dropHealth(of: process)
    }
    restartTimers[node] = nil
    nextRestartGeneration[node] = nil
    if let outstanding = outstandingRequestCounts[node], let stableID = supervisors[node]?.stableID {
      appendLog(
        DeviceKitLogEvent(
          category: .lifecycle, level: .notice, node: node, stableID: stableID,
          payload: .deviceRemovedWithOutstandingRequests(outstanding: outstanding)))
    }
    outstandingRequestCounts[node] = nil
    // The supervisor is terminal: forget it after its final actions and log
    // records have been absorbed, so years of hot-plug history cannot grow
    // the runtime.
    supervisors[node] = nil
    return decision
  }
}
