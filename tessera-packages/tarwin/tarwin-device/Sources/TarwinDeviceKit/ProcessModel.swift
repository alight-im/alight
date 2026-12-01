// Driver process-model decisions (DeviceKit.md section 8.6). Pure state:
// the manager shell owns jobs, process launch, per-node slot/endpoint grants
// and restart execution.

/// One driver inside one package. Package identity is already unique in the
/// installation inventory; the driver name is unique inside a validated
/// package. The package version is deliberately not part of the key: update
/// replacement is a lifecycle operation on the same logical driver.
public struct DriverIdentity: Equatable, Hashable, Sendable {
  public let package: String
  public let driver: String

  public init(package: String, driver: String) {
    self.package = package
    self.driver = driver
  }
}

/// The process identity selected by the manifest's process model. Per-device
/// keys are distinct for every node; a shared key is system-wide for the
/// logical driver.
public enum DriverProcessKey: Equatable, Hashable, Sendable {
  case perDevice(DriverIdentity, node: UInt64)
  case shared(DriverIdentity)
}

/// The binding decision for one node. `launchNewProcess` distinguishes the
/// first node of a process from a later node attached to the existing shared
/// process. Slot and family endpoint grants always remain per `node`.
public struct DriverProcessBinding: Equatable, Sendable {
  public let key: DriverProcessKey
  public let node: UInt64
  public let launchNewProcess: Bool
}

public enum DriverProcessUnbind: Equatable, Sendable {
  case unknownNode
  /// The node left its process; other nodes keep that process alive.
  case detach(DriverProcessKey)
  /// The last node left. For per-device this is always the result; for
  /// shared it is exactly the empty-membership point.
  case stopProcess(DriverProcessKey)
}

/// Tracks which nodes share driver processes. A shared-process crash is a
/// failure of every node in `members(of:)`, while its per-node slots and
/// endpoints remain distinct grants. No process is kept alive with no bound
/// nodes (DV-023).
public struct DriverProcessRegistry: Equatable, Sendable {
  private var processOfNode: [UInt64: DriverProcessKey] = [:]
  private var membersOfProcess: [DriverProcessKey: Set<UInt64>] = [:]

  public init() {}

  public func process(for node: UInt64) -> DriverProcessKey? {
    processOfNode[node]
  }

  /// Nodes whose driver instance is lost when this process crashes or is
  /// declared hung. Sorted identifiers make the manager's restart fan-out
  /// deterministic; the set is otherwise just the exact membership.
  public func members(of process: DriverProcessKey) -> [UInt64] {
    membersOfProcess[process]?.sorted() ?? []
  }

  /// Bind one node. Rebinding the same node without an unbind is refused
  /// because it would make restart fan-out and removal accounting ambiguous.
  public mutating func bind(
    _ identity: DriverIdentity, node: UInt64, model: DriverProcessModel
  ) -> DriverProcessBinding? {
    guard processOfNode[node] == nil else { return nil }
    let key: DriverProcessKey
    switch model {
    case .perDevice: key = .perDevice(identity, node: node)
    case .shared: key = .shared(identity)
    }
    var members = membersOfProcess[key] ?? []
    let launch = members.isEmpty
    members.insert(node)
    membersOfProcess[key] = members
    processOfNode[node] = key
    return DriverProcessBinding(key: key, node: node, launchNewProcess: launch)
  }

  /// Remove one node's binding after unbind, removal or a completed process
  /// restart fan-out. The process is stopped exactly when its last node has
  /// left; a shared process with surviving members keeps running for them.
  @discardableResult
  public mutating func unbind(node: UInt64) -> DriverProcessUnbind {
    guard let key = processOfNode.removeValue(forKey: node) else { return .unknownNode }
    guard var members = membersOfProcess[key] else { return .stopProcess(key) }
    members.remove(node)
    if members.isEmpty {
      membersOfProcess[key] = nil
      return .stopProcess(key)
    }
    membersOfProcess[key] = members
    return .detach(key)
  }
}
