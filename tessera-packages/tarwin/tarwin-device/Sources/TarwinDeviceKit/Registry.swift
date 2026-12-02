// The manager's device registry (DeviceKit.md section 5): nodes, provider
// and power planes, lifecycle transitions (section 8.3), queries and
// watchers (section 5.4).

public enum RegistryRejection: Equatable, Sendable {
  /// The node's stable ID is zero or already registered (DV-003).
  case duplicateStableID
  /// The provider does not exist in the provider plane.
  case danglingProvider
  /// A power-plane dependency does not exist or creates a cycle (DV-003).
  case danglingPowerDependency
  /// The transition is not an edge of the section 8.3 table.
  case illegalTransition
  /// The node does not exist.
  case unknownNode
  /// The registry's node or watch capacity is reached.
  case capacity
}

/// A registry query (section 5.4). A node matches when it offers every
/// listed family, holds every listed property with an equal value, and is in
/// one of the listed states — an empty list in any position is unconstrained
/// (DV-008).
public struct RegistryQuery: Equatable, Sendable {
  public var families: [String] = []
  public var properties: [(String, PropertyValue)] = []
  public var states: [NodeState] = []
  public init(
    families: [String] = [], properties: [(String, PropertyValue)] = [], states: [NodeState] = []
  ) {
    self.families = families
    self.properties = properties
    self.states = states
  }

  public static func == (a: RegistryQuery, b: RegistryQuery) -> Bool {
    guard a.families == b.families, a.states == b.states,
      a.properties.count == b.properties.count
    else { return false }
    for i in a.properties.indices where a.properties[i] != b.properties[i] { return false }
    return true
  }

  public borrowing func matches(_ node: NodeInfo) -> Bool {
    for family in families where !node.families.contains(family) { return false }
    for (key, value) in properties where node.properties[key] != value { return false }
    if !states.isEmpty && !states.contains(node.state) { return false }
    return true
  }
}

/// One registry change delivered to a watcher. Mutations of an already
/// matched node are visible as `changed` (DV-003).
public enum RegistryChange: Equatable, Sendable {
  case added(NodeInfo)
  case changed(NodeInfo)
  case removed(UInt64, StableNodeID)
}

/// A bounded watch queue. When the queue overflows the watch reports the lap
/// exactly once and the consumer rebuilds its baseline from a fresh query
/// (DV-003); events are never silently dropped.
public struct WatchEvents: Equatable, Sendable {
  public var lapped: Bool
  public var changes: [RegistryChange]
}

struct Watch {
  let id: UInt64
  let query: RegistryQuery
  var queue: [RegistryChange] = []
  var lapped = false
}

/// Internal mutable node record. `powerDependencies` is the power plane: the
/// nodes this node depends on for power, clocks, resets or bandwidth.
struct NodeRecord {
  var info: NodeInfo
  var powerDependencies: Set<UInt64>
}

/// The provider-plane removal order for one subtree: leaves first, the node
/// itself last (section 8.7).
public enum RemovalOrdering: Equatable, Sendable {
  case orderly
  case surprise
}

/// The manager registry. One writer at a time under the manager's registry
/// lock; there is no partial visibility of a mutation.
public struct DeviceKitRegistry {
  var nodes: [UInt64: NodeRecord] = [:]
  private var stableIndex: [StableNodeID: UInt64] = [:]
  private var watches: [UInt64: Watch] = [:]
  // Query indexes. They are redundant representations of `nodes`, updated in
  // the same mutation that commits the node record. A lookup starts from the
  // narrowest conjunct supplied by the query instead of scanning the whole
  // device registry; result filtering still uses the complete node snapshot.
  private var familyIndex: [String: Set<UInt64>] = [:]
  private var stateIndex: [NodeState: Set<UInt64>] = [:]
  private var propertyIndex: [String: Set<UInt64>] = [:]
  // Provider-plane adjacency, committed with the node record. Providers are
  // immutable once inserted, so removal ordering can follow only the subtree
  // it answers rather than rebuilding adjacency by scanning every device.
  private var providerChildrenIndex: [UInt64: Set<UInt64>] = [:]
  // Active device-policy overrides by boot node identifier. They are bounded
  // per node and disappear with the node, so registry memory follows live
  // devices rather than accumulating hot-plug history. The external policy
  // store owns cross-boot persistence and reinstalls policy for a replacement.
  private var matchOverridePolicies: [UInt64: MatchOverridePolicy] = [:]
  private var nextWatch: UInt64 = 1
  private let nodeLimit: Int
  private let watchLimit: Int
  private let queueLimit: Int
  private let reportLog: (DeviceKitLogEvent) -> Void

  public init?(
    nodeLimit: Int = 4096, watchLimit: Int = 256, queueLimit: Int = 64,
    reportLog: @escaping (DeviceKitLogEvent) -> Void = { _ in }
  ) {
    guard (1...65536).contains(nodeLimit), (1...1024).contains(watchLimit),
      (1...256).contains(queueLimit)
    else { return nil }
    self.nodeLimit = nodeLimit
    self.watchLimit = watchLimit
    self.queueLimit = queueLimit
    self.reportLog = reportLog
  }

  private static func insert(_ id: UInt64, into index: inout [String: Set<UInt64>], key: String) {
    index[key, default: []].insert(id)
  }

  private static func remove(_ id: UInt64, from index: inout [String: Set<UInt64>], key: String) {
    guard var members = index[key] else { return }
    members.remove(id)
    index[key] = members.isEmpty ? nil : members
  }

  private mutating func indexNewNode(_ info: NodeInfo) {
    for family in info.families { Self.insert(info.id, into: &familyIndex, key: family) }
    stateIndex[info.state, default: []].insert(info.id)
    for key in info.properties.keys { Self.insert(info.id, into: &propertyIndex, key: key) }
  }

  private mutating func deindexNode(_ info: NodeInfo) {
    for family in info.families { Self.remove(info.id, from: &familyIndex, key: family) }
    if var members = stateIndex[info.state] {
      members.remove(info.id)
      stateIndex[info.state] = members.isEmpty ? nil : members
    }
    for key in info.properties.keys { Self.remove(info.id, from: &propertyIndex, key: key) }
  }

  /// Emit the mandatory section 21.2 lifecycle record for a committed state
  /// change. The transport may drop under its own policy, but the decision
  /// path never treats logging as optional or uses it as a control flow.
  private borrowing func reportStateChange(_ info: NodeInfo, from: NodeState?, to: NodeState) {
    reportLog(
      DeviceKitLogEvent(
        category: .lifecycle, level: .info, node: info.id, stableID: info.stableID,
        payload: .stateChange(from: from, to: to)))
  }

  /// Whether `start` reaches `goal` through power-plane edges. The plane is
  /// small and cold-path; exact reachability is preferable to caching a
  /// transitive closure that every dynamic dependency declaration would have
  /// to maintain.
  private func powerDependencyReachable(from start: UInt64, to goal: UInt64) -> Bool {
    var seen: Set<UInt64> = []
    var frontier = [start]
    while let current = frontier.popLast() {
      if current == goal { return true }
      guard seen.insert(current).inserted else { continue }
      for next in nodes[current]?.powerDependencies ?? [] where !seen.contains(next) {
        frontier.append(next)
      }
    }
    return false
  }

  /// Insert a discovered node. The stable ID must be nonzero and unique for
  /// the boot, the provider must exist unless the node is a root, and every
  /// power dependency must exist and must not close a cycle through this
  /// node's own dependents (DV-003). Families are declared at publication
  /// and extended by `addFamily` once the driver registers an endpoint.
  public mutating func insert(
    id: UInt64, stableID: StableNodeID, name: String, provider: UInt64,
    properties: [String: PropertyValue], powerDependencies: Set<UInt64> = []
  ) -> RegistryRejection? {
    guard nodes[id] == nil, !stableID.isZero, stableIndex[stableID] == nil else {
      return .duplicateStableID
    }
    guard nodes.count < nodeLimit else { return .capacity }
    if provider != 0 {
      guard nodes[provider] != nil else { return .danglingProvider }
    }
    for dependency in powerDependencies {
      guard dependency != id, nodes[dependency] != nil else { return .danglingPowerDependency }
      // A dependency that already depends on this node would close a cycle.
      // Because insertion requires dependencies to pre-exist, no edge to `id`
      // ordinarily exists yet; power updates use the same reachability rule.
      if powerDependencyReachable(from: dependency, to: id) { return .danglingPowerDependency }
    }
    let info = NodeInfo(
      id: id, stableID: stableID, name: name, provider: provider, families: [],
      properties: properties, state: .discovered, powerState: .on, driver: nil)
    nodes[id] = NodeRecord(info: info, powerDependencies: powerDependencies)
    stableIndex[stableID] = id
    if provider != 0 {
      providerChildrenIndex[provider, default: []].insert(id)
    }
    indexNewNode(info)
    publish(.added(info), for: id)
    reportStateChange(info, from: nil, to: .discovered)
    return nil
  }

  /// The exact section 8.3 transition table. Nothing else is an edge.
  public static func permits(_ from: NodeState, _ to: NodeState) -> Bool {
    switch (from, to) {
    case (.discovered, .matching),
      (.matching, .starting),
      (.matching, .discovered),
      (.starting, .running),
      (.starting, .matching),
      (.starting, .failed),
      (.running, .suspended),
      (.suspended, .running),
      (.running, .restarting),
      (.suspended, .restarting),
      (.restarting, .running),
      (.restarting, .failed),
      (.failed, .matching):
      // Failed -> Matching exists because section 8.5.4 requires trying the
      // next matching driver after the restart budget is exhausted; the
      // table does not list it because it is not a driver-lifecycle event
      // but a new matching round for the same node (DV-010).
      return true
    case (_, .removed):
      // Any state reaches Removed on device removal (table row "Any").
      return true
    default:
      return false
    }
  }

  /// Drive one lifecycle transition. Returns the rejection when the edge is
  /// not in the table; the state is unchanged in that case and nothing is
  /// published.
  public mutating func transition(_ id: UInt64, to state: NodeState) -> RegistryRejection? {
    guard var record = nodes[id] else { return .unknownNode }
    guard Self.permits(record.info.state, state) else { return .illegalTransition }
    let before = record.info
    let oldState = before.state
    record.info.state = state
    nodes[id] = record
    if var oldMembers = stateIndex[oldState] {
      oldMembers.remove(id)
      stateIndex[oldState] = oldMembers.isEmpty ? nil : oldMembers
    }
    stateIndex[state, default: []].insert(id)
    publishMutation(.changed(record.info), before: before, after: record.info)
    reportStateChange(record.info, from: oldState, to: state)
    return nil
  }

  /// Bind the driver record once `start` succeeds (sections 5.1, 18.3).
  public mutating func bindDriver(_ id: UInt64, driver: DriverBinding) -> RegistryRejection? {
    guard var record = nodes[id] else { return .unknownNode }
    let before = record.info
    record.info.driver = driver
    nodes[id] = record
    publishMutation(.changed(record.info), before: before, after: record.info)
    return nil
  }

  /// Atomically replace the section 6.5 override set recorded for one active
  /// node. The shell supplies policy already attributed to the device maker's
  /// certified-device policy or to the developer-mode user; this boundary
  /// validates shape, commits the complete replacement and emits its mandatory
  /// registry log record. An empty set clears the record. Replaying the exact
  /// current policy is an idempotent no-op rather than a second audit event.
  public mutating func setMatchOverrides(
    node id: UInt64, origin: MatchOverrideOrigin, overrides: [MatchOverride]
  ) -> MatchOverrideRejection? {
    guard let info = nodes[id]?.info, info.state != .removed else { return .unknownNode }
    if let rejection = validateMatchOverrides(overrides) { return rejection }
    let previous = matchOverridePolicies[id]
    let current = overrides.isEmpty ? nil : MatchOverridePolicy(origin: origin, overrides: overrides)
    guard current != previous else { return nil }
    matchOverridePolicies[id] = current
    reportLog(
      DeviceKitLogEvent(
        category: .match, level: .info, node: info.id, stableID: info.stableID,
        payload: .matchOverrideChange(previous: previous, current: current)))
    return nil
  }

  /// The complete active override policy for one node. The small bounded
  /// array is copied so later registry mutation cannot alter a value already
  /// handed to matching.
  public borrowing func matchOverridePolicy(for id: UInt64) -> MatchOverridePolicy? {
    matchOverridePolicies[id]
  }

  /// The overrides in application order for `applyOverrides`.
  public borrowing func matchOverrides(for id: UInt64) -> [MatchOverride] {
    matchOverridePolicies[id]?.overrides ?? []
  }

  /// Validate and register one driver family endpoint. The manager shell
  /// supplies the requesting driver's exact authority, the Driver API family
  /// catalog and the matched entry's `offers`; the registry supplies node
  /// existence/removal and duplicate facts. A rejection mutates nothing.
  public mutating func registerFamily(
    _ id: UInt64, family: String, authority: PublicationAuthority,
    apiFamilies: Set<String>, offeredFamilies: Set<String>
  ) -> FamilyRegistrationRejection? {
    let info = nodes[id]?.info
    if let rejection = evaluateRegisterFamily(
      family: family, node: id, authority: authority,
      nodeStateRemoved: info == nil || info?.state == .removed,
      apiFamilies: apiFamilies, offeredFamilies: offeredFamilies,
      existingFamilies: Set(info?.families ?? []))
    {
      return rejection
    }
    // Validation has established that the node exists and lacks the family;
    // the low-level insertion therefore cannot fail or no-op.
    _ = addFamily(id, family: family)
    return nil
  }

  /// Insert an already validated family endpoint. Registration authority is
  /// not optional policy, so this primitive is private: public mutation goes
  /// through `registerFamily` alone.
  private mutating func addFamily(_ id: UInt64, family: String) -> RegistryRejection? {
    guard var record = nodes[id] else { return .unknownNode }
    guard !record.info.families.contains(family) else { return nil }
    let before = record.info
    record.info.families.append(family)
    nodes[id] = record
    Self.insert(id, into: &familyIndex, key: family)
    publishMutation(.changed(record.info), before: before, after: record.info)
    return nil
  }

  /// Set one typed property (DriverContext.setProperty). Values are visible
  /// only as change notifications on the already matched node (DV-003).
  public mutating func setProperty(_ id: UInt64, key: String, value: PropertyValue)
    -> RegistryRejection?
  {
    guard var record = nodes[id] else { return .unknownNode }
    let before = record.info
    record.info.properties[key] = value
    nodes[id] = record
    Self.insert(id, into: &propertyIndex, key: key)
    publishMutation(.changed(record.info), before: before, after: record.info)
    return nil
  }

  public mutating func setPowerState(_ id: UInt64, state: NodePowerState) -> RegistryRejection? {
    guard var record = nodes[id] else { return .unknownNode }
    let before = record.info
    record.info.powerState = state
    nodes[id] = record
    publishMutation(.changed(record.info), before: before, after: record.info)
    return nil
  }

  /// Declare one dynamic power-plane edge for a driver-owned dependent. The
  /// edge kind is part of the driver API contract; every kind has the same
  /// ordering semantics in the registry plane, so the registry stores the
  /// edge once rather than duplicating it per kind. A rejection mutates
  /// nothing.
  public mutating func declareDependency(
    dependent: UInt64, target: UInt64, kind: DependencyKind,
    authority: PublicationAuthority
  ) -> PublicationRejection? {
    _ = kind
    let targetExists = nodes[target] != nil
    let wouldCycle = targetExists && powerDependencyReachable(from: target, to: dependent)
    if let rejection = evaluateDeclareDependency(
      dependent: dependent, target: target, authority: authority,
      targetExists: targetExists, wouldCycle: wouldCycle)
    {
      return rejection
    }
    guard var record = nodes[dependent] else { return .notDependentDriver }
    record.powerDependencies.insert(target)
    nodes[dependent] = record
    return nil
  }

  public borrowing func node(_ id: UInt64) -> NodeInfo? { nodes[id]?.info }

  public borrowing func find(_ query: RegistryQuery) -> [NodeInfo] {
    // Start from the narrowest indexed conjunct. Every index is exact at key
    // granularity; the final `query.matches` still checks all values and all
    // remaining conjuncts, so a broad property key can never change results.
    var seed: Set<UInt64>?
    func consider(_ members: Set<UInt64>) {
      if seed == nil || members.count < seed!.count { seed = members }
    }
    for family in query.families {
      guard let members = familyIndex[family], !members.isEmpty else { return [] }
      consider(members)
    }
    for (key, _) in query.properties {
      guard let members = propertyIndex[key], !members.isEmpty else { return [] }
      consider(members)
    }
    if !query.states.isEmpty {
      // State is the query's only ORed dimension. Its exact candidate seed is
      // the union of the per-state buckets, but materializing that union can
      // itself scan most of the registry. A node has exactly one state, so
      // after duplicate query entries are removed the bucket counts sum to the
      // union's exact cardinality. When an already selected family/property
      // conjunct is narrower, keep it and let the final exact `matches` filter
      // enforce the state condition.
      let requestedStates = Set(query.states)
      var stateCardinality = 0
      for state in requestedStates { stateCardinality += stateIndex[state]?.count ?? 0 }
      guard stateCardinality != 0 else { return [] }
      if seed == nil || stateCardinality < seed!.count {
        var states: Set<UInt64> = []
        for state in requestedStates { states.formUnion(stateIndex[state] ?? []) }
        consider(states)
      }
    }
    let candidates = seed?.sorted() ?? nodes.keys.sorted()
    return candidates.compactMap { nodes[$0]?.info }.filter { query.matches($0) }
  }

  /// The power-plane dependencies of a node, for power operations that must
  /// order suppliers before consumers (section 5.3).
  public borrowing func powerDependencies(of id: UInt64) -> Set<UInt64> {
    nodes[id]?.powerDependencies ?? []
  }

  /// All nodes in power-plane suspension order: every dependent precedes the
  /// nodes it depends on (section 16.2.3). The order is deterministic and the
  /// graph is cycle-free by insertion validation; nil is reserved as a
  /// defensive answer for corruption that would otherwise make the order
  /// partial.
  public func powerPlaneSuspendOrder() -> [UInt64]? {
    powerPlaneOrder(dependenciesAfterDependents: true)
  }

  /// All nodes in power-plane resume order: every supplier resumes before its
  /// dependents. This is the exact reverse of suspension order (section 16.3).
  public func powerPlaneResumeOrder() -> [UInt64]? {
    powerPlaneOrder(dependenciesAfterDependents: false)
  }

  private func powerPlaneOrder(dependenciesAfterDependents: Bool) -> [UInt64]? {
    // Edges run from a node to each power dependency it needs. Kahn's order
    // therefore places dependents before dependencies. Reversing that order
    // places dependencies before dependents. Registry insertion and dynamic
    // dependency declaration reject power cycles; the count check below
    // remains a fail-closed invariant rather than a recovery path.
    let ids = nodes.keys.sorted()
    var indegree: [UInt64: Int] = [:]
    var outgoing: [UInt64: [UInt64]] = [:]
    for id in ids {
      indegree[id] = 0
      outgoing[id] = []
    }
    for id in ids {
      for dependency in nodes[id]?.powerDependencies ?? [] where nodes[dependency] != nil {
        outgoing[id, default: []].append(dependency)
        indegree[dependency, default: 0] += 1
      }
    }
    // A small binary min-heap keeps ties in node-identifier order without an
    // insertion pass per node: ordering a system suspend is O(V log V + E),
    // not quadratic in the number of devices.
    func heapPush(_ heap: inout [UInt64], _ value: UInt64) {
      heap.append(value)
      var child = heap.count - 1
      while child > 0 {
        let parent = (child - 1) / 2
        guard heap[child] < heap[parent] else { break }
        heap.swapAt(child, parent)
        child = parent
      }
    }
    func heapPop(_ heap: inout [UInt64]) -> UInt64? {
      guard let first = heap.first else { return nil }
      let last = heap.removeLast()
      guard !heap.isEmpty else { return first }
      heap[0] = last
      var parent = 0
      while true {
        let left = parent * 2 + 1
        let right = left + 1
        var smallest = parent
        if left < heap.count, heap[left] < heap[smallest] { smallest = left }
        if right < heap.count, heap[right] < heap[smallest] { smallest = right }
        guard smallest != parent else { break }
        heap.swapAt(parent, smallest)
        parent = smallest
      }
      return first
    }
    var ready: [UInt64] = []
    for id in ids where (indegree[id] ?? 0) == 0 { heapPush(&ready, id) }
    var order: [UInt64] = []
    while let current = heapPop(&ready) {
      order.append(current)
      for next in outgoing[current]?.sorted() ?? [] {
        guard let degree = indegree[next] else { continue }
        indegree[next] = degree - 1
        if degree - 1 == 0 { heapPush(&ready, next) }
      }
    }
    guard order.count == ids.count else { return nil }
    return dependenciesAfterDependents ? order : order.reversed()
  }

  /// The removal order of a subtree in the provider plane: leaves first,
  /// the node itself last. Every descendant is included; the caller runs
  /// `prepareForRemoval` in this order for orderly removal (section 8.7).
  public borrowing func removalOrder(root id: UInt64) -> [UInt64] {
    guard nodes[id] != nil else { return [] }
    var order: [UInt64] = []
    // Iterative post-order over the provider tree. The adjacency index is
    // part of the committed registry state, so a small hot-unplug subtree
    // does not pay for unrelated devices elsewhere in the registry.
    var stack: [(UInt64, Bool)] = [(id, false)]
    while let (current, expanded) = stack.popLast() {
      if expanded {
        order.append(current)
        continue
      }
      stack.append((current, true))
      // The stack is LIFO; pushing children in reverse identifier order makes
      // removal itself deterministic in ascending sibling order.
      for child in (providerChildrenIndex[current] ?? []).sorted(by: >) {
        stack.append((child, false))
      }
    }
    return order
  }

  /// Remove a subtree in provider-plane order. Watchers see one removal per
  /// node in leaf-to-root order.
  public mutating func removeSubtree(root id: UInt64) {
    for node in removalOrder(root: id) {
      guard let record = nodes[node] else { continue }
      let final = record.info
      nodes[node] = nil
      stableIndex[record.info.stableID] = nil
      if final.provider != 0, var siblings = providerChildrenIndex[final.provider] {
        siblings.remove(node)
        providerChildrenIndex[final.provider] = siblings.isEmpty ? nil : siblings
      }
      // The order is leaves-first, so every child edge of this node has
      // already been deindexed. Drop the node's own adjacency entry as part
      // of the same mutation rather than leaving authority for a gone node.
      providerChildrenIndex[node] = nil
      matchOverridePolicies[node] = nil
      deindexNode(final)
      publish(.removed(node, record.info.stableID), matching: final)
      reportStateChange(final, from: final.state, to: .removed)
    }
  }

  // MARK: Watches

  /// Register a watch. The consumer first runs `find` for its baseline and
  /// then drains events; a lap invalidates the baseline (DV-003).
  public mutating func watch(_ query: RegistryQuery) -> UInt64? {
    guard watches.count < watchLimit else { return nil }
    let id = nextWatch
    nextWatch &+= 1
    watches[id] = Watch(id: id, query: query)
    return id
  }

  public mutating func unwatch(_ id: UInt64) {
    watches[id] = nil
  }

  /// Drain a watch. The lap flag is reported exactly once and cleared.
  public mutating func drain(_ id: UInt64) -> WatchEvents? {
    guard var watch = watches[id] else { return nil }
    let events = WatchEvents(lapped: watch.lapped, changes: watch.queue)
    watch.queue.removeAll(keepingCapacity: true)
    watch.lapped = false
    watches[id] = watch
    return events
  }

  /// Deliver one change to every watch whose query matches the node as the
  /// consumer last could or now can see it: additions and changes match the
  /// post-mutation snapshot, removals the final pre-removal record, so a
  /// watcher of one family's nodes sees exactly its own nodes go. Overflow
  /// marks the lap; nothing is silently lost.
  private mutating func publish(_ change: RegistryChange, matching snapshot: NodeInfo) {
    for id in watches.keys.sorted() {
      guard var watch = watches[id] else { continue }
      guard watch.query.matches(snapshot) else { continue }
      if watch.queue.count >= queueLimit {
        watch.lapped = true
      } else {
        watch.queue.append(change)
      }
      watches[id] = watch
    }
  }

  private mutating func publish(_ change: RegistryChange, for node: UInt64) {
    guard let snapshot = nodes[node]?.info else { return }
    publish(change, matching: snapshot)
  }

  /// Publish a mutation to every consumer that either already matched the
  /// pre-mutation node or now matches the post-mutation node. The first half
  /// is required by DV-003: when a mutation takes a node out of a query, the
  /// consumer must still receive one final change so it can remove the node
  /// from its baseline rather than keep stale registry state forever.
  private mutating func publishMutation(
    _ change: RegistryChange, before: NodeInfo, after: NodeInfo
  ) {
    for id in watches.keys.sorted() {
      guard var watch = watches[id] else { continue }
      guard watch.query.matches(before) || watch.query.matches(after) else { continue }
      if watch.queue.count >= queueLimit {
        watch.lapped = true
      } else {
        watch.queue.append(change)
      }
      watches[id] = watch
    }
  }
}
