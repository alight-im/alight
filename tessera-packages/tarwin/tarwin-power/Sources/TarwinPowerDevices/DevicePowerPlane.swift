import TarwinDevice
import TarwinPower

/// A power dependency the device tree does not show (a shared power domain,
/// a regulator, a clock provider), by registry identifier. DeviceKit's
/// platform services supply these.
public struct DevicePowerDependency: Equatable, Sendable {
  public let dependent: UInt64
  public let provider: UInt64
  public init(dependent: UInt64, provider: UInt64) {
    self.dependent = dependent
    self.provider = provider
  }
}

/// The power plane of one revision of the kernel's device registry
/// (Tarwin §19.1): every registered device is a node, and a device depends
/// on its parent and on the providers of the dependencies supplied with it.
/// `SystemSleep` and `SystemShutdown` are built from `nodes` and
/// `dependencies`. A plane is valid for the registry revision it was built
/// from and for no other.
public struct DevicePowerPlane: ~Copyable {
  public let revision: UInt64
  public let nodes: Int
  private let devices: UnsafeMutableBufferPointer<UInt64>
  private let edges: UnsafeMutableBufferPointer<PowerEdge>
  private let edgeCount: Int
  private let index: UnsafeMutableBufferPointer<Int32>

  /// Slots of the identifier index for `nodes` devices: a power of two at
  /// least twice the count, so a lookup probes a short run.
  public static func indexSlots(nodes: Int) -> Int? {
    guard nodes >= 0, nodes <= Int(Int32.max) / 2 else { return nil }
    var slots = 2
    while slots < nodes * 2 { slots <<= 1 }
    return slots
  }

  @inline(__always)
  private static func mix(_ value: UInt64) -> UInt64 {
    var x = value &+ 0x9e37_79b9_7f4a_7c15
    x = (x ^ (x >> 30)) &* 0xbf58_476d_1ce4_e5b9
    x = (x ^ (x >> 27)) &* 0x94d0_49bb_1331_11eb
    return x ^ (x >> 31)
  }

  private static func find(
    _ device: UInt64, _ devices: UnsafeMutableBufferPointer<UInt64>,
    _ index: UnsafeMutableBufferPointer<Int32>
  ) -> Int? {
    let mask = index.count - 1
    var at = Int(truncatingIfNeeded: mix(device)) & mask
    while index[at] >= 0 {
      if devices[Int(index[at])] == device { return Int(index[at]) }
      at = (at + 1) & mask
    }
    return nil
  }

  /// Build the plane of the registry's current revision into caller-pinned
  /// storage: `devices` at least the node count, `edges` at least the node
  /// count plus `extra.count`, `index` exactly `indexSlots(nodes:)`. Refused
  /// while the registry is reconciling a change, when storage is short, or
  /// when a supplied dependency names a device the registry does not hold or
  /// names one device twice. A dependency cycle is refused by the
  /// controller built from the plane.
  public init?(
    registry: borrowing HardwareRegistry, extra: UnsafeBufferPointer<DevicePowerDependency>,
    devices: UnsafeMutableBufferPointer<UInt64>, edges: UnsafeMutableBufferPointer<PowerEdge>,
    index: UnsafeMutableBufferPointer<Int32>
  ) {
    guard case .snapshot(let revision, let count) = registry.change(deviceRoot: true, after: nil),
      devices.count >= count, edges.count - extra.count >= count,
      let slots = Self.indexSlots(nodes: count), index.count == slots
    else { return nil }
    for at in 0..<slots { index[at] = -1 }
    var produced = 0
    let mask = slots - 1
    for node in 0..<count {
      guard let record = registry.snapshotNode(at: node), record.id != 0,
        Self.find(record.id, devices, index) == nil
      else { return nil }
      devices[node] = record.id
      var at = Int(truncatingIfNeeded: Self.mix(record.id)) & mask
      while index[at] >= 0 { at = (at + 1) & mask }
      index[at] = Int32(node)
      if record.parentID != 0 {
        // The snapshot is parent first, so the parent is already indexed.
        guard let parent = Self.find(record.parentID, devices, index) else { return nil }
        edges[produced] = PowerEdge(dependent: node, provider: parent)
        produced += 1
      }
    }
    for dependency in extra {
      guard dependency.dependent != dependency.provider,
        let dependent = Self.find(dependency.dependent, devices, index),
        let provider = Self.find(dependency.provider, devices, index)
      else { return nil }
      edges[produced] = PowerEdge(dependent: dependent, provider: provider)
      produced += 1
    }
    self.revision = revision
    self.nodes = count
    self.devices = devices
    self.edges = edges
    self.edgeCount = produced
    self.index = index
  }

  /// Every dependent-to-provider edge of the plane, by node.
  public var dependencies: UnsafeBufferPointer<PowerEdge> {
    UnsafeBufferPointer(start: edges.baseAddress, count: edgeCount)
  }

  /// The registry identifier of a node.
  public func device(at node: Int) -> UInt64? {
    node >= 0 && node < nodes ? devices[node] : nil
  }

  /// The node of a registry identifier: one probe run of the index.
  public func node(of device: UInt64) -> Int? {
    device == 0 ? nil : Self.find(device, devices, index)
  }

  /// Whether the registry still holds the revision this plane describes. A
  /// hot-plug in progress or since makes the plane stale: no transition may
  /// be admitted on it.
  public func isCurrent(_ registry: borrowing HardwareRegistry) -> Bool {
    registry.change(deviceRoot: true, after: revision) == .unchanged
  }
}

extension WakeSourceRegistry {
  /// Register a device's wake source (Tarwin §26.2): an interrupt or a
  /// network pattern is accepted only for a device the registry holds and
  /// marks wake-capable. Timers are not device sources and are refused here.
  public mutating func registerDeviceSource(
    registry: borrowing HardwareRegistry, owner: UInt64, device: UInt64, kind: WakeSourceKind,
    pattern: WakePattern?
  ) -> UInt64 {
    guard kind != .timer, device != 0, let node = registry.node(device), node.device.wakeCapable
    else { return 0 }
    return register(owner: owner, device: device, kind: kind, pattern: pattern)
  }
}
