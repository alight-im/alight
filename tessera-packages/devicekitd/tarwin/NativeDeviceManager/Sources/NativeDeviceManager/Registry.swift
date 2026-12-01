/// DeviceKit's service-side registry (DeviceKit §5). The kernel inventory
/// supplies hardware nodes; drivers publish logical children and family
/// endpoints through the manager. Identifiers are boot-local and never reused.
public enum DeviceKitNodeState: Equatable {
  case discovered
  case matching
  case starting
  case running
  case suspended
  case restarting
  case failed
  case removed
}

public enum DeviceKitPowerState: Equatable {
  case on
  case idle
  case standby
  case off
}

public indirect enum RegistryPropertyValue: Equatable {
  case boolean(Bool)
  case signed(Int64)
  case unsigned(UInt64)
  case real(Double)
  case string(String)
  case bytes([UInt8])
  case array([RegistryPropertyValue])
  case dictionary([String: RegistryPropertyValue])

  fileprivate var valid: Bool { valid(depth: 0) }

  private func valid(depth: Int) -> Bool {
    guard depth <= 16 else { return false }
    switch self {
    case .real(let value): return value.isFinite
    case .array(let values): return values.count <= 256 && values.allSatisfy { $0.valid(depth: depth + 1) }
    case .dictionary(let values):
      return values.count <= 256 && values.allSatisfy { key, value in
        !key.isEmpty && key.count <= 128 && value.valid(depth: depth + 1)
      }
    case .bytes(let bytes): return bytes.count <= 1_048_576
    case .string(let string): return string.utf8.count <= 65_536
    case .boolean, .signed, .unsigned: return true
    }
  }
}

public struct DeviceKitStableID: Equatable {
  public let high: UInt64
  public let low: UInt64
  public init?(high: UInt64, low: UInt64) {
    guard high != 0 || low != 0 else { return nil }
    self.high = high
    self.low = low
  }
}

public struct DeviceKitNodeInfo: Equatable {
  public internal(set) var id: UInt64
  public internal(set) var stableID: DeviceKitStableID
  public internal(set) var name: String
  public internal(set) var providerID: UInt64
  public internal(set) var families: [String: UInt64]
  public internal(set) var properties: [String: RegistryPropertyValue]
  public internal(set) var state: DeviceKitNodeState
  public internal(set) var powerState: DeviceKitPowerState
  public internal(set) var driverID: String?
  public internal(set) var driverAPI: DriverVersion?
  public internal(set) var powerDependencies: Set<UInt64>

  fileprivate init(
    id: UInt64, stableID: DeviceKitStableID, name: String, providerID: UInt64,
    properties: [String: RegistryPropertyValue], powerDependencies: Set<UInt64>
  ) {
    self.id = id
    self.stableID = stableID
    self.name = name
    self.providerID = providerID
    self.families = [:]
    self.properties = properties
    self.state = .discovered
    self.powerState = .on
    self.driverID = nil
    self.driverAPI = nil
    self.powerDependencies = powerDependencies
  }
}

public struct RegistryQuery {
  public let families: [String]
  public let properties: [(String, RegistryPropertyValue)]
  public let states: [DeviceKitNodeState]

  public init(
    families: [String] = [], properties: [(String, RegistryPropertyValue)] = [],
    states: [DeviceKitNodeState] = []
  ) {
    self.families = families
    self.properties = properties
    self.states = states
  }

  fileprivate var valid: Bool {
    families.count <= 64 && properties.count <= 128 && states.count <= 8
      && families.allSatisfy { !$0.isEmpty && $0.count <= 128 }
      && properties.allSatisfy { !$0.0.isEmpty && $0.0.count <= 128 && $0.1.valid }
      && Set(states).count == states.count
  }

  fileprivate func matches(_ node: DeviceKitNodeInfo) -> Bool {
    guard states.isEmpty || states.contains(node.state) else { return false }
    for family in families where node.families[family] == nil { return false }
    for (key, expected) in properties where node.properties[key] != expected { return false }
    return true
  }
}

/// Access presented to one client. Family publication policy is authenticated
/// manager input; a client cannot use a property hidden from every family it
/// may see as a match oracle.
public struct RegistryAccess: Equatable, Sendable {
  public let system: Bool
  public let families: Set<String>
  public let publishedProperties: [String: Set<String>]

  public init(
    system: Bool = false, families: Set<String> = [],
    publishedProperties: [String: Set<String>] = [:]
  ) {
    self.system = system
    self.families = families
    self.publishedProperties = publishedProperties
  }

  public static let systemAccess = RegistryAccess(system: true)

  fileprivate func visibleFamilies(of node: DeviceKitNodeInfo) -> Set<String> {
    system ? Set(node.families.keys) : Set(node.families.keys).intersection(families)
  }

  fileprivate func project(_ node: DeviceKitNodeInfo) -> DeviceKitNodeInfo? {
    guard !system else { return node }
    guard !visibleFamilies(of: node).isEmpty else { return nil }
    var copy = node
    var visibleKeys = Set<String>()
    for family in visibleFamilies(of: node) {
      visibleKeys.formUnion(publishedProperties[family] ?? [])
    }
    copy.properties = copy.properties.filter { key, _ in visibleKeys.contains(key) }
    return copy
  }
}

public enum RegistryNotification: Equatable {
  case appeared(DeviceKitNodeInfo)
  case changed(DeviceKitNodeInfo)
  case disappeared(UInt64)
  case lapped
}

private struct Watch {
  let query: RegistryQuery
  let access: RegistryAccess
  var matched = Set<UInt64>()
  var pending: [RegistryNotification] = []
  var lapped = false
}

/// The mutable manager registry. Every mutation is serialized by the caller;
/// event production is deterministic in boot-local node order. Watcher queues
/// are bounded and lap explicitly rather than dropping a removal silently.
public struct DeviceKitRegistry {
  public let nodeLimit: Int
  public let watcherLimit: Int
  public let queueLimit: Int
  private var nodes: [UInt64: DeviceKitNodeInfo] = [:]
  private var order: [UInt64] = []
  private var nextWatcher: UInt64 = 1
  private var watchers: [UInt64: Watch] = [:]

  public init?(nodeLimit: Int = 4096, watcherLimit: Int = 1024, queueLimit: Int = 256) {
    guard (1...65_536).contains(nodeLimit), (1...65_536).contains(watcherLimit),
      (1...4096).contains(queueLimit)
    else { return nil }
    self.nodeLimit = nodeLimit
    self.watcherLimit = watcherLimit
    self.queueLimit = queueLimit
  }

  public func node(_ id: UInt64) -> DeviceKitNodeInfo? { nodes[id] }

  @discardableResult
  public mutating func insert(
    id: UInt64, stableID: DeviceKitStableID, name: String, providerID: UInt64 = 0,
    properties: [String: RegistryPropertyValue] = [:], powerDependencies: Set<UInt64> = []
  ) -> Bool {
    guard id != 0, nodes[id] == nil, order.count < nodeLimit,
      !name.isEmpty, name.utf8.count <= 128, properties.count <= 256,
      properties.allSatisfy({ key, value in
        !key.isEmpty && key.count <= 128 && value.valid
      }),
      providerID == 0 || nodes[providerID]?.state != .removed,
      !nodes.values.contains(where: { $0.stableID == stableID }),
      !powerDependencies.contains(id),
      powerDependencies.allSatisfy({ nodes[$0] != nil && nodes[$0]?.state != .removed })
    else { return false }
    // Dependencies refer only to existing nodes, so a cycle cannot be formed
    // through this insertion-only power plane.
    nodes[id] = DeviceKitNodeInfo(
      id: id, stableID: stableID, name: name, providerID: providerID,
      properties: properties, powerDependencies: powerDependencies)
    order.append(id)
    order.sort()
    publish(id)
    return true
  }

  @discardableResult
  public mutating func setState(_ id: UInt64, _ state: DeviceKitNodeState) -> Bool {
    guard var node = nodes[id], node.state != .removed else { return false }
    if state == node.state { return true }
    guard DeviceKitRegistry.validStateTransition(from: node.state, to: state) else { return false }
    node.state = state
    nodes[id] = node
    publish(id)
    return true
  }

  @discardableResult
  public mutating func bindDriver(
    _ id: UInt64, driverID: String, api: DriverVersion
  ) -> Bool {
    guard var node = nodes[id], node.state != .removed, !driverID.isEmpty else { return false }
    node.driverID = driverID
    node.driverAPI = api
    nodes[id] = node
    publish(id)
    return true
  }

  @discardableResult
  public mutating func unbindDriver(_ id: UInt64) -> Bool {
    guard var node = nodes[id], node.driverID != nil else { return false }
    node.driverID = nil
    node.driverAPI = nil
    nodes[id] = node
    publish(id)
    return true
  }

  @discardableResult
  public mutating func setProperty(
    _ id: UInt64, key: String, value: RegistryPropertyValue
  ) -> Bool {
    guard var node = nodes[id], node.state != .removed,
      !key.isEmpty, key.count <= 128, value.valid
    else { return false }
    guard node.properties[key] != value else { return true }
    node.properties[key] = value
    nodes[id] = node
    publish(id)
    return true
  }

  @discardableResult
  public mutating func registerFamily(_ id: UInt64, family: String, endpoint: UInt64) -> Bool {
    guard var node = nodes[id], node.state != .removed,
      !family.isEmpty, family.count <= 128, endpoint != 0
    else { return false }
    guard node.families[family] != endpoint else { return true }
    node.families[family] = endpoint
    nodes[id] = node
    publish(id)
    return true
  }

  @discardableResult
  public mutating func unregisterFamily(_ id: UInt64, family: String) -> Bool {
    guard var node = nodes[id], node.families[family] != nil else { return false }
    node.families[family] = nil
    nodes[id] = node
    publish(id)
    return true
  }

  @discardableResult
  public mutating func setPowerState(_ id: UInt64, _ state: DeviceKitPowerState) -> Bool {
    guard var node = nodes[id], node.state != .removed else { return false }
    guard node.powerState != state else { return true }
    node.powerState = state
    nodes[id] = node
    publish(id)
    return true
  }

  /// Mark a provider subtree removed, leaves before their provider. This is
  /// the registry half of DeviceKit §8.7; stopping drivers and draining slots
  /// remains serialized by the supervisor before this mutation is committed.
  @discardableResult
  public mutating func removeSubtree(_ id: UInt64) -> [UInt64]? {
    guard nodes[id] != nil else { return nil }
    var children: [UInt64: [UInt64]] = [:]
    for node in nodes.values where node.providerID != 0 {
      children[node.providerID, default: []].append(node.id)
    }
    var result: [UInt64] = []
    var stack: [(UInt64, Bool)] = [(id, false)]
    while let (nodeID, expanded) = stack.popLast() {
      if expanded {
        result.append(nodeID)
      } else {
        stack.append((nodeID, true))
        for child in children[nodeID]?.sorted(by: >) ?? [] {
          stack.append((child, false))
        }
      }
    }
    for nodeID in result {
      guard var node = nodes[nodeID] else { continue }
      node.state = .removed
      node.families.removeAll()
      node.driverID = nil
      node.driverAPI = nil
      nodes[nodeID] = node
      publish(nodeID, disappearance: true)
    }
    return result
  }

  public func find(_ query: RegistryQuery, access: RegistryAccess) -> [DeviceKitNodeInfo]? {
    guard query.valid else { return nil }
    var result: [DeviceKitNodeInfo] = []
    for id in order {
      guard let node = nodes[id], let projected = access.project(node), query.matches(projected)
      else { continue }
      result.append(projected)
    }
    return result
  }

  public mutating func watch(_ query: RegistryQuery, access: RegistryAccess) -> UInt64? {
    guard query.valid, watchers.count < watcherLimit, nextWatcher != 0 else { return nil }
    let id = nextWatcher
    nextWatcher &+= 1
    if nextWatcher == 0 { nextWatcher = 1 }
    var watch = Watch(query: query, access: access)
    for nodeID in order {
      guard let node = nodes[nodeID], let projected = access.project(node), query.matches(projected)
      else { continue }
      watch.matched.insert(nodeID)
      append(.appeared(projected), to: &watch)
    }
    watchers[id] = watch
    return id
  }

  public mutating func readWatch(_ id: UInt64) -> [RegistryNotification]? {
    guard var watch = watchers[id] else { return nil }
    let result = watch.pending
    watch.pending.removeAll(keepingCapacity: false)
    if watch.lapped {
      // After the client has been told to resnapshot, rebuild the transition
      // baseline. The resnapshot itself is a find/query, not a replay of lost events.
      watch.matched.removeAll()
      for nodeID in order {
        guard let node = nodes[nodeID], let projected = watch.access.project(node),
          watch.query.matches(projected)
        else { continue }
        watch.matched.insert(nodeID)
      }
      watch.lapped = false
    }
    watchers[id] = watch
    return result
  }

  public mutating func closeWatch(_ id: UInt64) -> Bool {
    watchers.removeValue(forKey: id) != nil
  }

  /// Dependents before providers for suspend. Reverse the result for resume.
  /// Removed nodes are excluded. Deterministic Kahn ordering keeps each node's
  /// power dependencies behind all of its dependents.
  public func powerSuspendOrder() -> [UInt64]? {
    var active = Set<UInt64>()
    for id in order where nodes[id]?.state != .removed { active.insert(id) }
    // A provider is blocked by the number of active dependents not yet emitted.
    var blockers: [UInt64: Int] = active.reduce(into: [:]) { $0[$1] = 0 }
    for id in active {
      guard let node = nodes[id] else { return nil }
      for dependency in node.powerDependencies {
        guard active.contains(dependency) else { return nil }
        blockers[dependency, default: 0] += 1
      }
    }
    var ready = active.filter { blockers[$0] == 0 }.sorted()
    var result: [UInt64] = []
    while !ready.isEmpty {
      let id = ready.removeFirst()
      result.append(id)
      guard let node = nodes[id] else { return nil }
      for dependency in node.powerDependencies.sorted() {
        blockers[dependency, default: 0] -= 1
        if blockers[dependency] == 0 {
          ready.append(dependency)
          ready.sort()
        }
      }
    }
    return result.count == active.count ? result : nil
  }

  private static func validStateTransition(
    from old: DeviceKitNodeState, to new: DeviceKitNodeState
  ) -> Bool {
    if new == .removed { return old != .removed }
    switch (old, new) {
    case (.discovered, .matching),
      (.matching, .starting), (.matching, .discovered),
      (.starting, .running), (.starting, .matching), (.starting, .failed),
      (.running, .suspended), (.running, .restarting),
      (.suspended, .running), (.suspended, .restarting),
      (.restarting, .running), (.restarting, .failed):
      return true
    default:
      return false
    }
  }

  private mutating func publish(_ id: UInt64, disappearance: Bool = false) {
    guard let node = nodes[id], !watchers.isEmpty else { return }
    for watchID in watchers.keys.sorted() {
      guard var watch = watchers[watchID] else { continue }
      let wasMatched = watch.matched.contains(id)
      let projected = watch.access.project(node)
      let isMatched = projected.map(watch.query.matches) ?? false
      if disappearance {
        if wasMatched { append(.disappeared(id), to: &watch) }
        watch.matched.remove(id)
      } else if wasMatched && isMatched, let projected {
        append(.changed(projected), to: &watch)
      } else if !wasMatched && isMatched, let projected {
        watch.matched.insert(id)
        append(.appeared(projected), to: &watch)
      } else if wasMatched && !isMatched {
        watch.matched.remove(id)
        append(.disappeared(id), to: &watch)
      }
      watchers[watchID] = watch
    }
  }

  private func append(_ notification: RegistryNotification, to watch: inout Watch) {
    if watch.lapped { return }
    if watch.pending.count >= queueLimit {
      watch.pending = [.lapped]
      watch.lapped = true
      return
    }
    watch.pending.append(notification)
  }
}
