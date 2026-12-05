import TarwinDevice
import TarwinDeviceKit

/// Why the integrated restart center refused a binding or replacement lease.
/// These refusals are fail-closed inventory decisions: a lease that cannot be
/// proven against both the IOMMU-group table and the per-binding restart
/// machine must never reach a driver process.
public enum DriverRestartCenterRejection: Error, Equatable, Sendable {
  case invalidBinding
  case duplicateBinding(node: UInt64, group: UInt64)
  case unknownNode(UInt64)
  case replacementNotAdmitted(node: UInt64)
  case isolation(IsolationLeaseRejection)
  case isolationLeaseConflict(group: UInt64, expectedEpoch: UInt64, actual: GroupLease)
}

/// The manager-side restart center: one serialized composition of exact
/// IOMMU-group lease inventory with the indexed per-node restart machines.
///
/// The lower-level pieces are deliberately usable on their own, but using only
/// one of them leaves a gap: an orchestrator can validate epoch ordering while
/// knowing nothing about group membership, and an isolation table can validate
/// membership while knowing nothing about whether containment has finished.
/// This center is the narrow composition point. It revokes manager-side lease
/// authority as soon as a failure enters containment, permits a replacement
/// grant only when both sides admit the same exact lease, and forgets terminal
/// removed bindings so years of hot-plug history do not become lookup or
/// memory cost.
///
/// The type is a decision core, not an effect executor. Its caller still
/// performs process termination, kernel containment, zeroing and launch in the
/// order the effects require. All inventory mutations needed to make later
/// decisions exact are performed here synchronously.
public struct DriverRestartCenter {
  private var isolation = IsolationLeaseTable()
  private var orchestrators = DriverRestartOrchestratorTable()

  public init() {}

  public var bindingCount: Int { orchestrators.count }
  public var liveLeaseCount: Int { isolation.liveLeaseCount }
  public var deviceCount: Int { isolation.nodeCount }

  public func orchestrator(for node: UInt64) -> DriverRestartOrchestrator? {
    orchestrators.orchestrator(for: node)
  }

  public func lease(forGroup group: UInt64) -> GroupLease? {
    isolation.lease(for: group)
  }

  public func leaseStatus(of lease: GroupLease) -> IsolationLeaseStatus {
    isolation.status(of: lease)
  }

  public func members(ofGroup group: UInt64) -> [UInt64] {
    isolation.members(of: group)
  }

  public func group(of node: UInt64) -> UInt64? {
    isolation.group(of: node)
  }

  /// The binding currently owning an inseparable group, resolved through the
  /// orchestrator table's group index rather than by scanning bindings.
  public func bindingNode(forGroup group: UInt64) -> UInt64? {
    orchestrators.node(forGroup: group)
  }

  /// Add registry evidence before any binding is made from it. Membership is
  /// immutable for a node; changed evidence must arrive as removal followed by
  /// a new registry node, matching the kernel registry's topology rules.
  public mutating func addDevice(
    node: UInt64, group: UInt64
  ) -> Result<IsolationAddition, IsolationLeaseRejection> {
    isolation.addDevice(node: node, group: group)
  }

  /// Grant the first lease of a binding and install its restart machine. The
  /// operation is atomic at this decision boundary: if either half refuses the
  /// binding, no live lease or orchestrator remains behind.
  public mutating func bindDriver(
    node: UInt64, process: UInt64, epoch: UInt64,
    driverVersion: DriverVersionIdentity,
    restartState: RestartStateHandoffController,
    budgetKind: DeviceRestartBudget
  ) -> Result<GroupLease, DriverRestartCenterRejection> {
    guard orchestrators.orchestrator(for: node) == nil else {
      return .failure(.duplicateBinding(node: node, group: isolation.group(of: node) ?? 0))
    }
    let granted: GroupLease
    switch isolation.grant(node: node, process: process, epoch: epoch) {
    case .failure(let rejection): return .failure(.isolation(rejection))
    case .success(let lease): granted = lease
    }
    guard let orchestrator = DriverRestartOrchestrator(
      node: node, initialLease: granted, driverVersion: driverVersion,
      restartState: restartState, budgetKind: budgetKind)
    else {
      _ = isolation.revoke(granted)
      return .failure(.invalidBinding)
    }
    guard orchestrators.insert(orchestrator) else {
      _ = isolation.revoke(granted)
      return .failure(.duplicateBinding(node: node, group: granted.group))
    }
    return .success(granted)
  }

  /// Lease authority ends when containment is ordered, not when a replacement
  /// later happens to be launched. A hung process can still be physically
  /// present while the kernel fences and resets the device; keeping its lease
  /// live in manager inventory would misstate that authority. Exact-lease
  /// revocation is idempotent and cannot catch a newer epoch.
  private mutating func retireLeaseAuthority(in effects: [DriverRestartEffect]) {
    for effect in effects {
      switch effect {
      case .withdrawLease(let lease), .containDevice(let lease, _):
        _ = isolation.revoke(lease)
      default:
        break
      }
    }
  }

  private mutating func apply(_ effects: [DriverRestartEffect]) -> [DriverRestartEffect] {
    retireLeaseAuthority(in: effects)
    return effects
  }

  public mutating func processTerminated(
    process: UInt64, at now: UInt64
  ) -> [DriverRestartEffect] {
    apply(orchestrators.processTerminated(process: process, at: now))
  }

  public mutating func watchdogHung(
    process: UInt64, at now: UInt64
  ) -> [DriverRestartEffect] {
    apply(orchestrators.watchdogHung(process: process, at: now))
  }

  public mutating func processTerminationConfirmed(
    lease: GroupLease, at now: UInt64
  ) -> [DriverRestartEffect] {
    apply(orchestrators.processTerminationConfirmed(lease: lease, at: now))
  }

  public mutating func dmaFaultObserved(
    group: UInt64, at now: UInt64
  ) -> [DriverRestartEffect] {
    apply(orchestrators.dmaFaultObserved(group: group, at: now))
  }

  public mutating func containmentFinished(
    group: UInt64, epoch: UInt64, at now: UInt64
  ) -> [DriverRestartEffect] {
    apply(orchestrators.containmentFinished(group: group, epoch: epoch, at: now))
  }

  public mutating func containmentFailed(
    group: UInt64, epoch: UInt64
  ) -> [DriverRestartEffect] {
    apply(orchestrators.containmentFailed(group: group, epoch: epoch))
  }

  public mutating func restartTimerFired(
    node: UInt64, at now: UInt64
  ) -> [DriverRestartEffect] {
    apply(orchestrators.restartTimerFired(node: node, at: now))
  }

  /// Record the lease minted for the replacement the orchestrator has asked
  /// to start. Both admission checks are mandatory and both name the same
  /// lease: exact group inventory, a strictly newer epoch, the requested node
  /// and a restart machine that is in its replacement-grant window.
  public func replacementLeaseWouldBeAdmitted(
    node: UInt64, process: UInt64, epoch: UInt64
  ) -> Bool {
    guard let orchestrator = orchestrators.orchestrator(for: node) else { return false }
    return orchestrator.admitsReplacementLease(
      GroupLease(node: node, group: orchestrator.group, process: process, epoch: epoch))
  }

  /// Record the replacement lease after the shell minted it from the kernel's
  /// lease source. When a legacy path left the failed lease in inventory, it
  /// may be retired here only if it is exactly the lease whose epoch forms the
  /// replacement floor; anything else is a conflict and fails closed.
  public mutating func replacementLeaseCreated(
    node: UInt64, process: UInt64, epoch: UInt64
  ) -> Result<GroupLease, DriverRestartCenterRejection> {
    guard let orchestrator = orchestrators.orchestrator(for: node) else {
      return .failure(.unknownNode(node))
    }
    let lease = GroupLease(node: node, group: orchestrator.group, process: process, epoch: epoch)
    guard orchestrator.admitsReplacementLease(lease),
      let epochFloor = orchestrator.replacementEpochFloor
    else { return .failure(.replacementNotAdmitted(node: node)) }

    if let current = isolation.lease(for: orchestrator.group) {
      guard current.node == node, current.epoch == epochFloor else {
        return .failure(
          .isolationLeaseConflict(
            group: orchestrator.group, expectedEpoch: epochFloor, actual: current))
      }
      _ = isolation.revoke(current)
    }

    switch isolation.grant(node: node, process: process, epoch: epoch) {
    case .failure(let rejection):
      return .failure(.isolation(rejection))
    case .success(let granted):
      // The nonmutating check above and the serialized value-type machine make
      // this second admission a certainty; keep the rollback anyway because
      // the lease must never survive if future maintenance changes that fact.
      guard orchestrators.replacementLeaseCreated(node: node, lease: granted) else {
        _ = isolation.revoke(granted)
        return .failure(.replacementNotAdmitted(node: node))
      }
      return .success(granted)
    }
  }

  public mutating func replacementStartSucceeded(
    lease: GroupLease, at now: UInt64
  ) -> [DriverRestartEffect] {
    apply(orchestrators.replacementStartSucceeded(lease: lease, at: now))
  }

  public mutating func replacementLaunchFailed(
    node: UInt64, at now: UInt64
  ) -> [DriverRestartEffect] {
    apply(orchestrators.replacementLaunchFailed(node: node, at: now))
  }

  public mutating func replacementStartFailed(
    lease: GroupLease, processTerminated: Bool, at now: UInt64
  ) -> [DriverRestartEffect] {
    apply(
      orchestrators.replacementStartFailed(
        lease: lease, processTerminated: processTerminated, at: now))
  }

  /// Retire a candidate whose restart budget is exhausted so the manager can
  /// bind the next matching driver (DeviceKit §8.5.4). A failed machine has no
  /// live process or lease; keeping it indexed would make every later candidate
  /// look like a duplicate of a driver the node has already convicted. Running,
  /// containing and restarting machines are not removable through this path.
  @discardableResult
  public mutating func retireFailedBinding(node: UInt64) -> Bool {
    guard orchestrators.orchestrator(for: node)?.state == .failed else { return false }
    return orchestrators.remove(node: node) != nil
  }

  /// A registry member left the machine. Removal of any member invalidates
  /// the lease of its inseparable group; when that lease belongs to another
  /// member's binding, the binding is removed too because the topology it was
  /// granted no longer exists. The terminal orchestrator is forgotten after
  /// producing its final effects, keeping hot-plug history out of the table.
  public mutating func deviceMemberRemoved(
    node: UInt64, at now: UInt64
  ) -> [DriverRestartEffect] {
    guard let removal = isolation.removeDevice(node: node) else { return [] }
    guard let boundNode = orchestrators.node(forGroup: removal.group) else { return [] }
    let effects = orchestrators.deviceRemoved(node: boundNode, at: now)
    _ = orchestrators.remove(node: boundNode)
    return apply(effects)
  }

  /// Remove the binding's own device node. This is the common removal event;
  /// it shares the member-removal path so multi-node groups have one policy.
  public mutating func deviceRemoved(
    node: UInt64, at now: UInt64
  ) -> [DriverRestartEffect] {
    deviceMemberRemoved(node: node, at: now)
  }
}
