import TarwinDevice

private struct RestartLeaseKey: Equatable, Hashable, Sendable {
  let node: UInt64
  let group: UInt64
  let process: UInt64
  let epoch: UInt64

  init(_ lease: GroupLease) {
    node = lease.node
    group = lease.group
    process = lease.process
    epoch = lease.epoch
  }
}

/// Indexed collection of per-binding restart orchestrators. DeviceKit events
/// arrive by node, group, process or lease; this table resolves each through
/// its own index instead of scanning every device. A shared-model process may
/// serve several nodes, so its process index maps to a set: one crash then
/// feeds the failure to every node the process served, as §8.6 requires.
public struct DriverRestartOrchestratorTable {
  private var orchestrators: [UInt64: DriverRestartOrchestrator] = [:]
  private var groupIndex: [UInt64: UInt64] = [:]
  private var processIndex: [UInt64: Set<UInt64>] = [:]
  private var leaseIndex: [RestartLeaseKey: UInt64] = [:]

  public init() {}

  public var count: Int { orchestrators.count }

  public func orchestrator(for node: UInt64) -> DriverRestartOrchestrator? {
    orchestrators[node]
  }

  /// The node whose binding currently owns `group`, resolved through the
  /// group index rather than a scan. A group can have several registry member
  /// nodes but only one binding under the one-live-lease isolation rule.
  public func node(forGroup group: UInt64) -> UInt64? {
    groupIndex[group]
  }

  /// Insert one orchestrator. Its node and group must be unique in the table;
  /// a process may repeat because a shared-model driver serves several nodes.
  @discardableResult
  public mutating func insert(_ orchestrator: DriverRestartOrchestrator) -> Bool {
    let node = orchestrator.node
    guard orchestrators[node] == nil, groupIndex[orchestrator.group] == nil,
      let lease = orchestrator.activeLease
    else { return false }
    orchestrators[node] = orchestrator
    groupIndex[orchestrator.group] = node
    processIndex[lease.process, default: []].insert(node)
    leaseIndex[RestartLeaseKey(lease)] = node
    return true
  }

  @discardableResult
  public mutating func remove(node: UInt64) -> DriverRestartOrchestrator? {
    guard let orchestrator = orchestrators.removeValue(forKey: node) else { return nil }
    groupIndex.removeValue(forKey: orchestrator.group)
    if let lease = orchestrator.activeLease {
      processIndex[lease.process]?.remove(node)
      if processIndex[lease.process]?.isEmpty == true {
        processIndex.removeValue(forKey: lease.process)
      }
      leaseIndex.removeValue(forKey: RestartLeaseKey(lease))
    }
    return orchestrator
  }

  private mutating func reindex(
    node: UInt64, oldLease: GroupLease?, newLease: GroupLease?
  ) {
    if oldLease != newLease {
      if let oldLease {
        processIndex[oldLease.process]?.remove(node)
        if processIndex[oldLease.process]?.isEmpty == true {
          processIndex.removeValue(forKey: oldLease.process)
        }
        leaseIndex.removeValue(forKey: RestartLeaseKey(oldLease))
      }
      if let newLease {
        processIndex[newLease.process, default: []].insert(node)
        leaseIndex[RestartLeaseKey(newLease)] = node
      }
    }
  }

  private mutating func mutate(
    node: UInt64, _ body: (inout DriverRestartOrchestrator) -> [DriverRestartEffect]
  ) -> [DriverRestartEffect] {
    guard var orchestrator = orchestrators[node] else { return [] }
    let before = orchestrator.activeLease
    let effects = body(&orchestrator)
    let after = orchestrator.activeLease
    orchestrators[node] = orchestrator
    reindex(node: node, oldLease: before, newLease: after)
    return effects
  }

  private mutating func mutateLease(
    lease: GroupLease, _ body: (inout DriverRestartOrchestrator) -> [DriverRestartEffect]
  ) -> [DriverRestartEffect] {
    guard let node = leaseIndex[RestartLeaseKey(lease)] else { return [] }
    return mutate(node: node, body)
  }

  /// A driver process terminated. For a shared-model process this fans out to
  /// every node it served, in ascending node order for deterministic effects;
  /// the per-node machines still serialize their own containment and restart.
  public mutating func processTerminated(
    process: UInt64, at now: UInt64
  ) -> [DriverRestartEffect] {
    let nodes = (processIndex[process] ?? []).sorted()
    var effects: [DriverRestartEffect] = []
    for node in nodes {
      guard let lease = orchestrators[node]?.activeLease, lease.process == process else {
        continue
      }
      effects.append(
        contentsOf: mutate(node: node) { $0.driverTerminated(lease: lease, at: now) })
    }
    return effects
  }

  /// The watchdog declared a whole driver process hung. As with termination,
  /// every node of a shared process enters its own restart path.
  public mutating func watchdogHung(
    process: UInt64, at now: UInt64
  ) -> [DriverRestartEffect] {
    let nodes = (processIndex[process] ?? []).sorted()
    var effects: [DriverRestartEffect] = []
    for node in nodes {
      guard let lease = orchestrators[node]?.activeLease, lease.process == process else {
        continue
      }
      effects.append(
        contentsOf: mutate(node: node) { $0.watchdogHung(lease: lease, at: now) })
    }
    return effects
  }

  /// Confirmation from the process model that one exact lease's process ended.
  public mutating func processTerminationConfirmed(
    lease: GroupLease, at now: UInt64
  ) -> [DriverRestartEffect] {
    mutateLease(lease: lease) { $0.processTerminationConfirmed(lease: lease, at: now) }
  }

  public mutating func dmaFaultObserved(
    group: UInt64, at now: UInt64
  ) -> [DriverRestartEffect] {
    guard let node = groupIndex[group] else { return [] }
    return mutate(node: node) { $0.dmaFaultObserved(group: group, at: now) }
  }

  public mutating func containmentFinished(
    group: UInt64, epoch: UInt64, at now: UInt64
  ) -> [DriverRestartEffect] {
    guard let node = groupIndex[group] else { return [] }
    return mutate(node: node) { $0.containmentFinished(group: group, epoch: epoch, at: now) }
  }

  public mutating func containmentFailed(
    group: UInt64, epoch: UInt64
  ) -> [DriverRestartEffect] {
    guard let node = groupIndex[group] else { return [] }
    return mutate(node: node) { $0.containmentFailed(group: group, epoch: epoch) }
  }

  public mutating func restartTimerFired(
    node: UInt64, at now: UInt64
  ) -> [DriverRestartEffect] {
    mutate(node: node) { $0.restartTimerFired(at: now) }
  }

  @discardableResult
  public mutating func replacementLeaseCreated(node: UInt64, lease: GroupLease) -> Bool {
    guard var orchestrator = orchestrators[node] else { return false }
    let before = orchestrator.activeLease
    let accepted = orchestrator.replacementLeaseCreated(lease)
    let after = orchestrator.activeLease
    orchestrators[node] = orchestrator
    reindex(node: node, oldLease: before, newLease: after)
    return accepted
  }

  public mutating func replacementStartSucceeded(
    lease: GroupLease, at now: UInt64
  ) -> [DriverRestartEffect] {
    mutateLease(lease: lease) { $0.replacementStartSucceeded(lease: lease, at: now) }
  }

  public mutating func replacementLaunchFailed(
    node: UInt64, at now: UInt64
  ) -> [DriverRestartEffect] {
    mutate(node: node) { $0.replacementLaunchFailed(at: now) }
  }

  public mutating func replacementStartFailed(
    lease: GroupLease, processTerminated: Bool, at now: UInt64
  ) -> [DriverRestartEffect] {
    mutateLease(lease: lease) {
      $0.replacementStartFailed(lease: lease, processTerminated: processTerminated, at: now)
    }
  }

  public mutating func deviceRemoved(node: UInt64, at now: UInt64) -> [DriverRestartEffect] {
    mutate(node: node) { $0.deviceRemoved(at: now) }
  }
}
