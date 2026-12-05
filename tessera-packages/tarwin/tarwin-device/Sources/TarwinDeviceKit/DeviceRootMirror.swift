// DeviceRoot snapshot/delta reconciliation into the manager registry
// (Tarwin.md section 19.1). This is decision logic only: the manager shell
// owns reading the fixed records, performing the driver lifecycle operations
// in each removal plan, and serializing mutations under its registry lock.

import TarwinDevice

/// One hardware removal the manager must execute. `script` is the exact
/// section 8.7 provider-plane lifecycle order, computed before the registry
/// mutation so the shell can perform every driver call first.
public struct HardwareRemovalPlan: Equatable {
  public let root: UInt64
  public let ordering: RemovalOrdering
  public let script: [RemovalStep]

  public init(root: UInt64, ordering: RemovalOrdering, script: [RemovalStep]) {
    self.root = root
    self.ordering = ordering
    self.script = script
  }
}

/// The registry effects of one DeviceRoot snapshot or event. Removals always
/// precede additions, matching the kernel's hot-plug event order.
public struct HardwareReconciliationPlan: Equatable {
  public var removals: [HardwareRemovalPlan] = []
  public var additions: [RegistryNode] = []
  /// Firmware match evidence for the additions, keyed by the hardware
  /// location MachineInventory reports. It travels beside the fixed records
  /// because those records must remain fixed-size and allocation-free.
  public var firmwareEvidence: [DeviceLocation: FirmwareMatchEvidence] = [:]

  public init(
    removals: [HardwareRemovalPlan] = [], additions: [RegistryNode] = [],
    firmwareEvidence: [DeviceLocation: FirmwareMatchEvidence] = [:]
  ) {
    self.removals = removals
    self.additions = additions
    self.firmwareEvidence = firmwareEvidence
  }

  public var isEmpty: Bool { removals.isEmpty && additions.isEmpty }
}

extension DeviceKitRegistry {
  /// Insert one trusted hardware node. The kernel's boot-local node
  /// identifier is also the manager registry identifier: it is the same
  /// identifier `DeviceRoot.createSlot` later names, while the stable
  /// identity remains the salted cross-boot identity.
  public mutating func insertHardwareNode(
    _ node: RegistryNode, firmwareEvidence: FirmwareMatchEvidence? = nil
  ) -> RegistryRejection? {
    let projection = projectHardwareNode(node.device, firmwareEvidence: firmwareEvidence)
    return insert(
      id: node.id,
      stableID: StableNodeID(high: node.device.stable.high, low: node.device.stable.low),
      name: projection.name, provider: node.parentID, properties: projection.properties)
  }
}

/// Compact explicitly removed hardware nodes to their highest provider-plane
/// roots. Ancestry answers are cached so many removals do not rescan shared
/// provider chains.
private func compactRemovalRoots(_ removed: Set<UInt64>, registry: DeviceKitRegistry) -> [UInt64] {
  var ancestorCache: [UInt64: Bool] = [:]
  func hasRemovedAncestor(of id: UInt64) -> Bool {
    var path: [UInt64] = []
    var answer: Bool?
    var current = registry.node(id)?.provider ?? 0
    while current != 0 {
      if let cached = ancestorCache[current] {
        answer = cached
        break
      }
      if removed.contains(current) {
        answer = true
        break
      }
      path.append(current)
      guard let provider = registry.node(current)?.provider else {
        answer = false
        break
      }
      current = provider
    }
    let result = answer ?? false
    for ancestor in path { ancestorCache[ancestor] = result }
    return result
  }
  return removed.filter { !hasRemovedAncestor(of: $0) }.sorted()
}

private func evidence(
  for additions: [RegistryNode], from inventory: [DeviceLocation: FirmwareMatchEvidence]
) -> [DeviceLocation: FirmwareMatchEvidence] {
  var result: [DeviceLocation: FirmwareMatchEvidence] = [:]
  for addition in additions {
    if let evidence = inventory[addition.device.location] {
      result[addition.device.location] = evidence
    }
  }
  return result
}

/// The manager-side mirror of the hardware nodes it has inserted from
/// DeviceRoot. Driver-published nodes never enter this set; removal of their
/// hardware provider still removes their whole registry subtree.
///
/// The lifecycle protocol is explicit: first ask for a plan, perform every
/// `RemovalStep` in order, then call `apply`. Applying commits only registry
/// facts. A snapshot whose events were lapped has lost their orderly/surprise
/// evidence, so its disappeared nodes are planned as surprise removals.
public struct DeviceRootInventoryMirror {
  /// Boot-local identifiers of hardware nodes currently mirrored. Keeping the
  /// set separate from the manager registry is what prevents a driver-published
  /// node with no kernel record from being treated as disappeared hardware.
  public private(set) var nodes: Set<UInt64> = []

  public init() {}

  /// Plan reconciliation to a complete parent-first snapshot. Nil means the
  /// snapshot itself is malformed (zero or duplicate identifiers, or a parent
  /// that does not precede its child); no registry mutation has occurred.
  public func planSnapshot(
    _ snapshot: [RegistryNode], registry: DeviceKitRegistry,
    firmwareEvidence: [DeviceLocation: FirmwareMatchEvidence] = [:]
  ) -> HardwareReconciliationPlan? {
    var seen: Set<UInt64> = []
    var present: Set<UInt64> = []
    for node in snapshot {
      guard node.id != 0, seen.insert(node.id).inserted else { return nil }
      if node.parentID != 0 {
        // A complete kernel snapshot is parent-first. Accepting any other
        // order would make insertion failure depend on input order rather
        // than on the hardware facts.
        guard seen.contains(node.parentID) else { return nil }
      }
      present.insert(node.id)
    }

    let absent = nodes.subtracting(present)
    // If a provider and its descendant are both absent, removing the provider
    // subtree already removes the descendant. Emit only the highest roots;
    // their removal scripts remain leaf-to-root.
    let roots = compactRemovalRoots(absent, registry: registry)
    let removals = roots.map {
      HardwareRemovalPlan(
        root: $0, ordering: .surprise, script: registry.removalScript(root: $0, ordering: .surprise))
    }
    let additions = snapshot.filter { !nodes.contains($0.id) }
    return HardwareReconciliationPlan(
      removals: removals, additions: additions,
      firmwareEvidence: evidence(for: additions, from: firmwareEvidence))
  }

  /// Plan the retained events of one DeviceRoot revision. The batch is the
  /// reconciliation unit because section 8.7 orderly removal is two complete
  /// leaf-to-root phases: when a revision removes both a provider and its
  /// child, they must participate in one removal script rather than each
  /// event interleaving its own prepare and stop. Nil means the event batch
  /// is malformed: additions before removals, zero or duplicate identifiers,
  /// an addition whose added parent does not precede it, or inconsistent
  /// orderly/surprise evidence inside one removed subtree.
  public func planEvents(
    _ events: [RegistryEvent], registry: DeviceKitRegistry,
    firmwareEvidence: [DeviceLocation: FirmwareMatchEvidence] = [:]
  ) -> HardwareReconciliationPlan? {
    var kinds: [UInt64: Unplug] = [:]
    var additions: [RegistryNode] = []
    var seenAdditions: Set<UInt64> = []
    var additionPhase = false
    for event in events {
      switch event {
      case .removed(let id, let unplug):
        guard !additionPhase, id != 0, kinds[id] == nil, !seenAdditions.contains(id)
        else { return nil }
        kinds[id] = unplug
      case .added(let node):
        additionPhase = true
        guard node.id != 0, kinds[node.id] == nil, seenAdditions.insert(node.id).inserted
        else { return nil }
        if node.parentID != 0 {
          guard node.parentID != node.id, kinds[node.parentID] == nil else { return nil }
          if !nodes.contains(node.parentID), registry.node(node.parentID) == nil {
            guard seenAdditions.contains(node.parentID) else { return nil }
          }
        }
        additions.append(node)
      }
    }

    // Ignore unknown or already consumed removals so a retried batch remains
    // idempotent. Compact the live removals before scripting; the root's
    // kernel evidence governs its whole subtree. Every explicit removal in
    // that subtree must carry the same evidence or the batch is inconsistent.
    let live = Set(kinds.keys.filter { nodes.contains($0) && registry.node($0) != nil })
    let roots = compactRemovalRoots(live, registry: registry)
    var removals: [HardwareRemovalPlan] = []
    for root in roots {
      guard let unplug = kinds[root] else { return nil }
      for member in registry.removalOrder(root: root) {
        if let other = kinds[member], other != unplug { return nil }
      }
      let ordering: RemovalOrdering = unplug == .orderly ? .orderly : .surprise
      removals.append(
        HardwareRemovalPlan(
          root: root, ordering: ordering,
          script: registry.removalScript(root: root, ordering: ordering)))
    }
    let newAdditions = additions.filter { !nodes.contains($0.id) }
    return HardwareReconciliationPlan(
      removals: removals, additions: newAdditions,
      firmwareEvidence: evidence(for: newAdditions, from: firmwareEvidence))
  }

  /// Convenience for a revision containing one event. Multi-event revisions
  /// must use `planEvents` so orderly subtree removal remains two-phase.
  public func planEvent(
    _ event: RegistryEvent, registry: DeviceKitRegistry,
    firmwareEvidence: [DeviceLocation: FirmwareMatchEvidence] = [:]
  ) -> HardwareReconciliationPlan {
    planEvents([event], registry: registry, firmwareEvidence: firmwareEvidence)
      ?? HardwareReconciliationPlan()
  }

  /// Commit only the removal half of a plan after the shell has executed its
  /// removal scripts. Physical removal can never be vetoed by addition-side
  /// policy or capacity evidence, so whole-batch composition commits this half
  /// before deciding whether the additions may be published. The operation is
  /// idempotent for an already committed retry.
  public mutating func applyRemovals(
    _ plan: HardwareReconciliationPlan, to registry: inout DeviceKitRegistry
  ) {
    for removal in plan.removals {
      // Removal scripts are computed before mutation, but the subtree is
      // still present here under the manager's serialization. Drop every
      // mirrored hardware descendant together with the root because
      // removeSubtree removes driver-published children as well.
      let subtree = registry.removalOrder(root: removal.root)
      registry.removeSubtree(root: removal.root)
      for id in subtree { nodes.remove(id) }
      nodes.remove(removal.root)
    }
  }

  /// Commit only the addition half of a plan. The first registry rejection
  /// stops application and is returned; hardware entries committed before it
  /// remain mirrored, so the caller can diagnose or retry exact remaining
  /// work rather than double-inserting them.
  @discardableResult
  public mutating func applyAdditions(
    _ plan: HardwareReconciliationPlan, to registry: inout DeviceKitRegistry
  ) -> RegistryRejection? {
    for addition in plan.additions {
      guard !nodes.contains(addition.id) else { continue }
      if let rejection = registry.insertHardwareNode(
        addition, firmwareEvidence: plan.firmwareEvidence[addition.device.location])
      { return rejection }
      nodes.insert(addition.id)
    }
    return nil
  }

  /// Commit a plan after the shell has executed its removal scripts. The
  /// first registry rejection stops addition application and is returned;
  /// hardware entries committed before it remain mirrored, so the caller can
  /// diagnose or retry exact remaining work rather than double-inserting them.
  @discardableResult
  public mutating func apply(
    _ plan: HardwareReconciliationPlan, to registry: inout DeviceKitRegistry
  ) -> RegistryRejection? {
    applyRemovals(plan, to: &registry)
    return applyAdditions(plan, to: &registry)
  }
}
