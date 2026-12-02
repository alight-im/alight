// `devicekit status` registry projection (DeviceKit.md section 21.4). The
// command is system diagnostics, not the application-visible registry query
// of section 5.4: the shell applies whatever interactive formatting and
// visibility policy it owns, while this projection preserves the registry's
// exact node snapshots.

/// One row of the manager's status snapshot. `node` is the immutable registry
/// snapshot at the instant the status was taken; it carries the lifecycle
/// state, power state and the bound driver's process, package digest, package
/// version and Driver API version. `restartCount` is the candidate-local
/// restart ordinal the manager supplies for that node (the same count that
/// becomes `RestartInfo.count`), zero when the node has no supervised driver
/// yet or its candidate has never restarted.
public struct DeviceKitStatusEntry: Equatable, Sendable {
  public let node: NodeInfo
  public let restartCount: UInt32

  public init(node: NodeInfo, restartCount: UInt32) {
    self.node = node
    self.restartCount = restartCount
  }
}

extension DeviceKitRegistry {
  /// Take one deterministic status snapshot in ascending boot-node order.
  /// The command inherently emits every row, so its cost is proportional to
  /// the registry rows it returns plus their ordering; it never scans the
  /// supervisor table. Missing counts mean no restart has been recorded for
  /// the node, and counts for nodes no longer present are not output.
  public borrowing func status(restartCounts: [UInt64: UInt32] = [:])
    -> [DeviceKitStatusEntry]
  {
    nodes.keys.sorted().compactMap { id in
      guard let info = nodes[id]?.info else { return nil }
      return DeviceKitStatusEntry(node: info, restartCount: restartCounts[id] ?? 0)
    }
  }
}
