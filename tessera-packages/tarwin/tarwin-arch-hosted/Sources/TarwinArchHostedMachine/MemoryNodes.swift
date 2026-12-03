import KCore

// Memory nodes (Tarwin.md section 32: "NUMA nodes | 64"; section 5.2: the
// firmware tables are how the kernel learns the machine). On a machine with
// several, each CPU and each range of memory belongs to one node, and
// memory in a CPU's own node is nearer to it than memory in another: the
// firmware states which is which and how far apart the nodes are, and a
// kernel places memory and threads by it.
//
// The hosted machine has the hardware's half: the nodes it was built with,
// what firmware says of them (`numa-node-id` and `/distance-map` in the
// tree, SRAT and SLIT in the ACPI tables), and what an access costs, so a
// test can see where a kernel's placement put the memory a CPU uses. A
// machine never given nodes is one node holding everything.

/// One node: the CPUs in it and the memory in it. A node may have memory
/// and no CPU, or CPUs and no memory.
public struct HostedMemoryNode: Equatable, Sendable {
  public let cpus: [Int]
  public let memory: [HostedFirmwareRange]

  public init(cpus: [Int], memory: [HostedFirmwareRange]) {
    self.cpus = cpus
    self.memory = memory
  }
}

/// The nodes of a machine and the distances between them.
public struct HostedMemoryNodeTopology: Equatable, Sendable {
  /// The most nodes a machine has (section 32).
  public static let maximumNodeCount = 64
  /// The distance from a node to itself, the unit the others are relative
  /// to: a node at 20 is twice as far.
  public static let localDistance: UInt8 = 10
  /// A node that cannot be reached from another at all.
  public static let unreachable: UInt8 = 255

  public let nodes: [HostedMemoryNode]
  /// From node `row` to node `column`, a row after another.
  let distances: [UInt8]
  /// Every range of every node, by base, with its node.
  let ranges: [(range: HostedFirmwareRange, node: UInt8)]

  public static func == (left: HostedMemoryNodeTopology, right: HostedMemoryNodeTopology) -> Bool {
    left.nodes == right.nodes && left.distances == right.distances
  }

  /// Nil for no node or more than the limit; a matrix that is not a row a
  /// node of a distance a node; a node that is not at the local distance
  /// from itself, or another that is no farther than that; a CPU that is
  /// negative or in two nodes; or memory that overlaps, within a node or
  /// between two.
  public init?(nodes: [HostedMemoryNode], distances: [[UInt8]]) {
    let count = nodes.count
    guard count >= 1, count <= Self.maximumNodeCount, distances.count == count else { return nil }
    var flat: [UInt8] = []
    flat.reserveCapacity(count * count)
    for (row, values) in distances.enumerated() {
      guard values.count == count else { return nil }
      for (column, value) in values.enumerated() {
        guard row == column ? value == Self.localDistance : value > Self.localDistance else {
          return nil
        }
        flat.append(value)
      }
    }
    var seen = Set<Int>()
    var all: [(range: HostedFirmwareRange, node: UInt8)] = []
    for (index, node) in nodes.enumerated() {
      for cpu in node.cpus {
        guard cpu >= 0, seen.insert(cpu).inserted else { return nil }
      }
      for range in node.memory { all.append((range, UInt8(index))) }
    }
    all.sort { $0.range.base < $1.range.base }
    for index in all.indices.dropFirst() where all[index].range.base <= all[index - 1].range.last {
      return nil
    }
    self.nodes = nodes
    self.distances = flat
    self.ranges = all
  }

  /// Nodes that are all `remote` from one another.
  public init?(nodes: [HostedMemoryNode], remote: UInt8 = 20) {
    let count = nodes.count
    self.init(
      nodes: nodes,
      distances: (0..<count).map { row in
        (0..<count).map { $0 == row ? Self.localDistance : remote }
      })
  }

  public func distance(from: Int, to: Int) -> UInt8? {
    guard from >= 0, from < nodes.count, to >= 0, to < nodes.count else { return nil }
    return distances[from * nodes.count + to]
  }

  /// The range holding `address` and its node: a search of the sorted
  /// ranges, whatever their number.
  func find(_ address: UInt64) -> (range: HostedFirmwareRange, node: Int)? {
    var low = 0
    var high = ranges.count
    while low < high {
      let middle = (low + high) / 2
      if ranges[middle].range.base <= address { low = middle + 1 } else { high = middle }
    }
    guard low > 0, address <= ranges[low - 1].range.last else { return nil }
    return (ranges[low - 1].range, Int(ranges[low - 1].node))
  }
}

/// What a CPU's memory accesses came to.
public struct HostedMemoryAccessCounts: Equatable, Sendable {
  /// Accesses to memory of the CPU's own node.
  public let local: UInt64
  /// Accesses to memory of another node.
  public let remote: UInt64
  /// The distances of all of them, added up.
  public let cost: UInt64
}

/// A CPU's counts: written by the CPU, read by anyone.
final class HostedMemoryAccessCounters: Sendable {
  let local = KernelAtomicUInt64(0)
  let remote = KernelAtomicUInt64(0)
  let cost = KernelAtomicUInt64(0)
}

/// The machine's nodes. Written once by `installMemoryNodes`; read without
/// a lock after `installed` is set.
final class HostedMemoryNodeState: @unchecked Sendable {
  let monitor = HostMonitor()
  let installed = KernelAtomicUInt32(0)
  var topology: HostedMemoryNodeTopology?
  var nodeOfCPU: [UInt8] = []
}

/// How the firmware tables state the nodes.
struct HostedFirmwareNodes {
  let topology: HostedMemoryNodeTopology
  let nodeOfCPU: [UInt8]
  /// The node of each of the board's memory ranges, in the order given.
  let nodeOfMemory: [UInt32]
}

extension HostedMachine {
  /// Says which nodes the machine has. It is what the machine is, so it is
  /// said once: false, changing nothing, when it was said before, or when
  /// the nodes do not hold every CPU of the machine and no other.
  @discardableResult
  public func installMemoryNodes(_ topology: HostedMemoryNodeTopology) -> Bool {
    var nodeOfCPU = [UInt8](repeating: .max, count: cpuCount)
    var placed = 0
    for (index, node) in topology.nodes.enumerated() {
      for cpu in node.cpus {
        guard cpu < cpuCount else { return false }
        nodeOfCPU[cpu] = UInt8(index)
        placed += 1
      }
    }
    guard placed == cpuCount else { return false }
    let state = memoryNodes
    state.monitor.lock()
    defer { state.monitor.unlock() }
    guard state.installed.loadSeqCst() == 0 else { return false }
    state.topology = topology
    state.nodeOfCPU = nodeOfCPU
    state.installed.storeSeqCst(1)
    return true
  }

  private var installedNodes: HostedMemoryNodeState? {
    memoryNodes.installed.loadSeqCst() != 0 ? memoryNodes : nil
  }

  /// The nodes the machine was given; nil for a machine of one node.
  public var memoryNodeTopology: HostedMemoryNodeTopology? { installedNodes?.topology }

  public var memoryNodeCount: Int { installedNodes?.topology?.nodes.count ?? 1 }

  /// The node a CPU is in; nil for no CPU of the machine.
  public func memoryNode(ofCPU cpu: Int) -> Int? {
    guard cpu >= 0, cpu < cpuCount else { return nil }
    guard let state = installedNodes else { return 0 }
    return Int(state.nodeOfCPU[cpu])
  }

  /// The node the memory at a physical address is in; nil for an address
  /// no node has. A machine of one node has every address.
  public func memoryNode(ofAddress address: UInt64) -> Int? {
    guard let topology = installedNodes?.topology else { return 0 }
    return topology.find(address)?.node
  }

  /// How far `to` is from `from`; nil for a node the machine does not have.
  public func memoryNodeDistance(from: Int, to: Int) -> UInt8? {
    guard let topology = installedNodes?.topology else {
      return from == 0 && to == 0 ? HostedMemoryNodeTopology.localDistance : nil
    }
    return topology.distance(from: from, to: to)
  }

  /// Stands for the calling CPU reading or writing the memory at a
  /// physical address: the access costs the distance between the CPU's
  /// node and the memory's, which is returned and counted. Nil, counting
  /// nothing, off the machine, for an address no node has, or for memory
  /// the CPU's node cannot reach.
  @discardableResult
  public func touchMemory(at address: UInt64) -> UInt8? {
    guard let cpu = current() else { return nil }
    let counters = cpu.memoryAccess
    guard let state = installedNodes, let topology = state.topology else {
      _ = counters.local.wrappingAddRelease(1)
      _ = counters.cost.wrappingAddRelease(UInt64(HostedMemoryNodeTopology.localDistance))
      return HostedMemoryNodeTopology.localDistance
    }
    guard let found = topology.find(address) else { return nil }
    let own = Int(state.nodeOfCPU[cpu.index])
    let distance = topology.distances[own * topology.nodes.count + found.node]
    guard distance != HostedMemoryNodeTopology.unreachable else { return nil }
    if found.node == own {
      _ = counters.local.wrappingAddRelease(1)
    } else {
      _ = counters.remote.wrappingAddRelease(1)
    }
    _ = counters.cost.wrappingAddRelease(UInt64(distance))
    return distance
  }

  /// What a CPU's accesses came to since the machine was made; nil for no
  /// CPU of the machine.
  public func memoryAccessCounts(cpu: Int) -> HostedMemoryAccessCounts? {
    guard cpu >= 0, cpu < cpuCount else { return nil }
    let counters = cpus[cpu].memoryAccess
    return HostedMemoryAccessCounts(
      local: counters.local.loadAcquire(), remote: counters.remote.loadAcquire(),
      cost: counters.cost.loadAcquire())
  }

  /// The nodes as the firmware tables state them for a board with this
  /// memory. `.some(nil)` for a machine of one node, which states none;
  /// nil when a range of the board's memory does not lie whole in one
  /// node's memory, so the tables could not say whose it is.
  func firmwareNodes(memory: [HostedFirmwareRange]) -> HostedFirmwareNodes?? {
    guard let state = installedNodes, let topology = state.topology else { return .some(nil) }
    var nodeOfMemory: [UInt32] = []
    nodeOfMemory.reserveCapacity(memory.count)
    for range in memory {
      guard let found = topology.find(range.base), range.last <= found.range.last else { return nil }
      nodeOfMemory.append(UInt32(found.node))
    }
    return HostedFirmwareNodes(
      topology: topology, nodeOfCPU: state.nodeOfCPU, nodeOfMemory: nodeOfMemory)
  }
}
