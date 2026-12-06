// Hot-add discovery composition for DeviceRoot reconciliation additions
// (DeviceKit.md sections 6 and 8.7). The mirror has already committed the
// hardware records to the registry; this boundary turns exactly those live
// additions into lifecycle supervision and their first probe actions.

import TarwinDevice

/// The exact disposition of one planned hardware addition. A row is emitted
/// for every addition in plan order, so a partial registry commit or an
/// idempotent retry is explicit rather than disappearing into a batch count.
public enum DeviceKitHardwareAdditionDisposition: Equatable, Sendable {
  /// The node entered supervision and the first candidate probe is in the
  /// batch's lifecycle decision. The count is the number of candidates left
  /// after the node's active section 6.5 overrides, in fallback order.
  case probeStarted(candidateCount: Int)
  /// The node entered supervision, but no installed candidate remains after
  /// matching, the Driver API window and overrides. It correctly stays
  /// Discovered; the supervisor owns the one Notice report of section 6.3.
  case unmatched
  /// The same addition was already consumed. Repeating discovery is inert,
  /// never a second probe or replacement supervisor.
  case alreadySupervised
  /// The registry/mirror transaction did not commit this planned addition
  /// (or it has already left again). Nothing is matched against a node the
  /// registry does not currently publish as live hardware.
  case notCommitted
  /// The registry row is no longer in its insertion state before lifecycle
  /// discovery. That is shell bookkeeping corruption, so discovery is
  /// fail-closed instead of repairing an unknown lifecycle by guessing.
  case registryStateMismatch(NodeState)
  /// The registry refused the insertion-state to Matching edge. No runtime
  /// supervision is created in this case, so the two state owners cannot
  /// diverge behind the manager shell's back.
  case registryTransitionRejected(RegistryRejection)
}

public struct DeviceKitHardwareAdditionRow: Equatable, Sendable {
  public let node: UInt64
  public let disposition: DeviceKitHardwareAdditionDisposition

  public init(node: UInt64, disposition: DeviceKitHardwareAdditionDisposition) {
    self.node = node
    self.disposition = disposition
  }
}

/// The result of one hot-add discovery batch. `lifecycle` is the ordered
/// merge of the runtime decisions for the consumed nodes; `rows` remains in
/// the reconciliation plan's parent-first addition order.
public struct DeviceKitHardwareAdditionBatch: Equatable, Sendable {
  public var rows: [DeviceKitHardwareAdditionRow] = []
  public var lifecycle = ManagerDecision()

  public init() {}
}

/// Stateless hot-add matching composition. It is invoked after
/// `DeviceRootInventoryMirror.apply` and after the external device-policy
/// store has installed any stable-identity overrides for the inserted nodes,
/// while the manager still holds its serialization. Keeping the policy and
/// insertion steps separate is deliberate: section 6.5 policy must be present
/// before the first candidate is chosen, and insertion itself must not race
/// it. Lifecycle supervision and driver-update rows are admitted in this same
/// serialized boundary, so no probe or unmatched report can precede update
/// ownership of its exact node lifetime.
///
/// The operation follows only the addition records in the plan. It never
/// scans unrelated registry nodes to find work, and repeated presentation of
/// the same plan is idempotent through the runtime's exact per-node
/// supervision ownership.
public enum DeviceKitHardwareAdditionDiscovery {
  private static func merge(_ decision: ManagerDecision, into batch: inout ManagerDecision) {
    batch.nodeActions.append(contentsOf: decision.nodeActions)
    batch.pings.append(contentsOf: decision.pings)
    batch.restartTimers.append(contentsOf: decision.restartTimers)
  }

  /// Discover every committed addition of one reconciliation plan in its
  /// parent-first order. `installedCandidates` is the install inventory's
  /// candidate set before per-node ranking; the Driver API window is applied
  /// here, and the registry's active overrides are left in their original
  /// form for the runtime so pin, exclusion and prefer-generic semantics are
  /// interpreted by exactly one central implementation.
  public static func discover(
    plan: HardwareReconciliationPlan,
    mirror: DeviceRootInventoryMirror,
    registry: inout DeviceKitRegistry,
    runtime: inout DeviceKitManagerRuntime,
    updates: inout DeviceKitDriverUpdateCenter,
    installedCandidates: [MatchCandidate],
    driverAPIWindowEnd: DriverAPIVersion,
    at now: UInt64
  ) -> DeviceKitHardwareAdditionBatch {
    var batch = DeviceKitHardwareAdditionBatch()
    for addition in plan.additions {
      let node = addition.id
      guard mirror.nodes.contains(node), let info = registry.node(node) else {
        batch.rows.append(
          DeviceKitHardwareAdditionRow(node: node, disposition: .notCommitted))
        continue
      }
      guard runtime.state(of: node) == nil else {
        updates.nodeDiscovered(node)
        batch.rows.append(
          DeviceKitHardwareAdditionRow(node: node, disposition: .alreadySupervised))
        continue
      }
      guard info.state == .discovered else {
        batch.rows.append(
          DeviceKitHardwareAdditionRow(
            node: node, disposition: .registryStateMismatch(info.state)))
        continue
      }

      let ranked = rankedCandidates(
        for: info.properties, among: installedCandidates, windowEnd: driverAPIWindowEnd)
      let overrides = registry.matchOverrides(for: node)
      let effective = applyOverrides(ranked, overrides: overrides)

      // Public registry state must not claim Discovered while the manager is
      // probing. Commit the one legal edge before creating supervision; if
      // that edge cannot commit, no half-discovered runtime state is made.
      if !effective.isEmpty {
        if let rejection = registry.transition(node, to: .matching) {
          batch.rows.append(
            DeviceKitHardwareAdditionRow(
              node: node, disposition: .registryTransitionRejected(rejection)))
          continue
        }
      }

      let decision = runtime.nodeDiscovered(
        node: node, stableID: info.stableID, candidates: ranked, overrides: overrides,
        at: now)
      updates.nodeDiscovered(node)
      merge(decision, into: &batch.lifecycle)
      if effective.isEmpty {
        batch.rows.append(DeviceKitHardwareAdditionRow(node: node, disposition: .unmatched))
      } else {
        batch.rows.append(
          DeviceKitHardwareAdditionRow(
            node: node, disposition: .probeStarted(candidateCount: effective.count)))
      }
    }
    return batch
  }
}
