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

  public func matches(_ node: NodeInfo) -> Bool {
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
  private var nextWatch: UInt64 = 1
  private let nodeLimit: Int
  private let watchLimit: Int
  private let queueLimit: Int

  public init?(nodeLimit: Int = 4096, watchLimit: Int = 256, queueLimit: Int = 64) {
    guard (1...65536).contains(nodeLimit), (1...1024).contains(watchLimit),
      (1...256).contains(queueLimit)
    else { return nil }
    self.nodeLimit = nodeLimit
    self.watchLimit = watchLimit
    self.queueLimit = queueLimit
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
      var seen: Set<UInt64> = [id]
      var frontier = [dependency]
      while let current = frontier.popLast() {
        if seen.contains(current) { return .danglingPowerDependency }
        seen.insert(current)
        for next in nodes[current]?.powerDependencies ?? [] where !seen.contains(next) {
          frontier.append(next)
        }
      }
    }
    let info = NodeInfo(
      id: id, stableID: stableID, name: name, provider: provider, families: [],
      properties: properties, state: .discovered, powerState: .on, driver: nil)
    nodes[id] = NodeRecord(info: info, powerDependencies: powerDependencies)
    stableIndex[stableID] = id
    publish(.added(info), for: id)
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
    record.info.state = state
    nodes[id] = record
    publish(.changed(record.info), for: id)
    return nil
  }

  /// Bind the driver record once `start` succeeds (sections 5.1, 18.3).
  public mutating func bindDriver(_ id: UInt64, driver: DriverBinding) -> RegistryRejection? {
    guard var record = nodes[id] else { return .unknownNode }
    record.info.driver = driver
    nodes[id] = record
    publish(.changed(record.info), for: id)
    return nil
  }

  /// Register a family endpoint the driver published for the node.
  public mutating func addFamily(_ id: UInt64, family: String) -> RegistryRejection? {
    guard var record = nodes[id] else { return .unknownNode }
    guard !record.info.families.contains(family) else { return nil }
    record.info.families.append(family)
    nodes[id] = record
    publish(.changed(record.info), for: id)
    return nil
  }

  /// Set one typed property (DriverContext.setProperty). Values are visible
  /// only as change notifications on the already matched node (DV-003).
  public mutating func setProperty(_ id: UInt64, key: String, value: PropertyValue)
    -> RegistryRejection?
  {
    guard var record = nodes[id] else { return .unknownNode }
    record.info.properties[key] = value
    nodes[id] = record
    publish(.changed(record.info), for: id)
    return nil
  }

  public mutating func setPowerState(_ id: UInt64, state: NodePowerState) -> RegistryRejection? {
    guard var record = nodes[id] else { return .unknownNode }
    record.info.powerState = state
    nodes[id] = record
    publish(.changed(record.info), for: id)
    return nil
  }

  public func node(_ id: UInt64) -> NodeInfo? { nodes[id]?.info }

  public func find(_ query: RegistryQuery) -> [NodeInfo] {
    nodes.values.map(\.info).filter { query.matches($0) }.sorted { $0.id < $1.id }
  }

  /// The power-plane dependencies of a node, for power operations that must
  /// order suppliers before consumers (section 5.3).
  public func powerDependencies(of id: UInt64) -> Set<UInt64> {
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
    // places dependencies before dependents. Registry insertion rejects power
    // cycles; the count check below remains a fail-closed invariant rather
    // than a recovery path.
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
  public func removalOrder(root id: UInt64) -> [UInt64] {
    guard nodes[id] != nil else { return [] }
    var order: [UInt64] = []
    var children: [UInt64: [UInt64]] = [:]
    for nodeID in nodes.keys.sorted() {
      guard let record = nodes[nodeID] else { continue }
      children[record.info.provider, default: []].append(nodeID)
    }
    // Iterative post-order over the provider tree.
    var stack: [(UInt64, Bool)] = [(id, false)]
    while let (current, expanded) = stack.popLast() {
      if expanded {
        order.append(current)
        continue
      }
      stack.append((current, true))
      // The stack is LIFO; pushing children in reverse identifier order makes
      // removal itself deterministic in ascending sibling order.
      for child in (children[current] ?? []).sorted(by: >) {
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
      publish(.removed(node, record.info.stableID), matching: final)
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
}
