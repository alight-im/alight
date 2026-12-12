import KCore

// Memory nodes (Tarwin.md section 32: "NUMA nodes | 64"; section 5.2: the
// firmware tables are how the kernel learns the machine). On a machine with
// several, each CPU and each range of memory belongs to one node, and memory
// in a CPU's own node is nearer to it than memory in another: the firmware
// states which is which and how far apart the nodes are, and the kernel
// places memory and threads by it. This is the memory manager's half of that
// contract: the validated topology the boot composition hands in once, in
// fixed storage, before the first arena is assigned.
//
// The distance unit is the one the machine states: a node is at the local
// distance from itself, anything larger is remote proportionally, and the
// unreachable value means no memory access path exists between the two at
// all. Validation is total because the topology is ownership evidence for
// placement: a malformed matrix, a CPU or range outside the node population,
// overlapping memory or a sixty-fifth node is refused whole rather than
// narrowed, so nothing downstream ever places memory by a partial model.

/// One memory range of one node, exactly as firmware states it. Ranges of a
/// topology are ordered by base and disjoint; memory no range covers is
/// memory no node owns, which placement treats as equally distant for every
/// CPU rather than guessing at an affiliation.
public struct MemoryNodeRange: Equatable, Sendable {
  public var base: UInt64
  public var length: UInt64
  public var node: UInt8

  public init(base: UInt64, length: UInt64, node: UInt8) {
    self.base = base
    self.length = length
    self.node = node
  }
}

/// The validated memory-node topology of one machine, in fixed caller-owned
/// storage. Input tables are the firmware statement itself: one node index
/// per CPU, the square distance matrix row-major, and the ordered disjoint
/// memory ranges. Derived tables are computed once here because the
/// allocation path may not sort or scan: `rankings` holds, for every node,
/// every node ordered by distance from it with ties broken by node index,
/// and the CPU list groups CPUs by node so the boot assignment of a leaf to
/// a near CPU costs the same however many CPUs the machine has.
public struct MemoryNodeTopology {
  /// The most nodes a machine has (section 32). A topology stating more is
  /// refused, never truncated.
  public static let maximumNodeCount = 64
  /// The distance from a node to itself, the unit the others are relative
  /// to: a node at twice this value is twice as far.
  public static let localDistance: UInt8 = 10
  /// A node that cannot be reached from another at all. It still sorts after
  /// every reachable distance in a ranking, so unreachable memory is only
  /// ever the placement of last resort.
  public static let unreachable: UInt8 = 255

  public let nodeCount: Int
  public let cpuCount: Int
  /// One node index per CPU, as firmware states it.
  private let cpuNode: RecordTable<UInt8>
  /// Row-major nodeCount² matrix: `distances[from * nodeCount + to]`.
  private let distances: RecordTable<UInt8>
  /// Ordered disjoint memory ranges with their owning node.
  private let ranges: RecordTable<MemoryNodeRange>
  /// Row-major nodeCount² derived matrix: row `r` is every node ordered by
  /// distance from `r`, ties broken by node index, computed once at
  /// validation so the allocation fallback never sorts.
  private let rankings: RecordTable<UInt8>
  /// Every CPU grouped by its node, in CPU order within one node. The total
  /// over all nodes is exactly `cpuCount` entries because each CPU is in
  /// exactly one node.
  private let nodeCPUs: RecordTable<UInt16>
  /// Start positions in `nodeCPUs`: node `n` owns the entries
  /// `nodeCPUStart[n] ..< nodeCPUStart[n + 1]`. The table has nodeCount + 1
  /// entries so a node's span never depends on the next node's existence.
  private let nodeCPUStart: RecordTable<UInt16>

  /// Validate the firmware statement and compute the derived tables. The
  /// storage contract is the one `RecordTable` states for every buffer:
  /// initialized storage of the exact count each position documents, kept
  /// allocated and reached through nothing else for as long as any copy of
  /// the topology is used. Nil — refusing the whole topology — for: no node
  /// or more than the section 32 limit; a matrix of the wrong count, a node
  /// not at the local distance from itself, or one no farther from another
  /// than that; a CPU stated in a node that does not exist; a memory range
  /// that is not a valid physical extent, is out of order or overlaps its
  /// neighbour, or names a node that does not exist; or derived storage of
  /// the wrong count.
  // Invariant: every buffer is the caller's own initialized storage of its
  // count, handed over for the topology's whole life; the tables here keep
  // exactly those bases and counts, and every position written is inside
  // them.
  public init?(
    nodeCount: Int, cpuCount: Int,
    cpuNode: UnsafeMutableBufferPointer<UInt8>,
    distances: UnsafeMutableBufferPointer<UInt8>,
    ranges: UnsafeMutableBufferPointer<MemoryNodeRange>,
    rankings: UnsafeMutableBufferPointer<UInt8>,
    nodeCPUs: UnsafeMutableBufferPointer<UInt16>,
    nodeCPUStart: UnsafeMutableBufferPointer<UInt16>
  ) {
    guard nodeCount >= 1, nodeCount <= Self.maximumNodeCount,
      cpuCount >= 1, cpuCount <= 4096,
      cpuNode.count == cpuCount, distances.count == nodeCount * nodeCount,
      rankings.count == nodeCount * nodeCount,
      nodeCPUs.count == cpuCount, nodeCPUStart.count == nodeCount + 1
    else { return nil }
    for cpu in cpuNode.indices {
      guard Int(unsafe cpuNode[cpu]) < nodeCount else { return nil }
    }
    for row in 0..<nodeCount {
      for column in 0..<nodeCount {
        let value = unsafe distances[row * nodeCount + column]
        if row == column {
          guard value == Self.localDistance else { return nil }
        } else {
          guard value > Self.localDistance else { return nil }
        }
      }
    }
    var previousEnd: UInt64 = 0
    for index in ranges.indices {
      let range = unsafe ranges[index]
      guard Int(range.node) < nodeCount, validExtent(range.base, length: range.length),
        range.base + range.length <= physicalMemoryAddressLimit
      else { return nil }
      if index != 0 {
        guard range.base >= previousEnd else { return nil }
      }
      previousEnd = range.base + range.length
    }

    // Group the CPUs by node with one counting pass. Each CPU is in exactly
    // one node, so the grouped list is exactly cpuCount entries long and a
    // node's CPUs cost their own number to visit, never the machine's.
    for position in nodeCPUStart.indices { unsafe nodeCPUStart[position] = 0 }
    for cpu in cpuNode.indices {
      let node = Int(unsafe cpuNode[cpu])
      unsafe nodeCPUStart[node + 1] += 1
    }
    for node in 1...nodeCount {
      unsafe nodeCPUStart[node] += nodeCPUStart[node - 1]
    }
    // Fill each node's span in CPU order with a per-node cursor. The cursor
    // table is fixed inline storage because nodes are bounded by section 32.
    var cursors = InlineArray<64, UInt16>(repeating: 0)
    for node in 0..<nodeCount { cursors[node] = unsafe nodeCPUStart[node] }
    for cpu in cpuNode.indices {
      let node = Int(unsafe cpuNode[cpu])
      let at = Int(cursors[node])
      guard at < Int(unsafe nodeCPUStart[node + 1]) else { return nil }
      unsafe nodeCPUs[at] = UInt16(cpu)
      cursors[node] += 1
    }

    // Rank every node from every node. Insertion ordering by (distance,
    // index) over at most the section 32 node count is exact, bounded boot
    // work, and keeps unreachable nodes after every reachable one because
    // their distance value is the largest.
    for row in 0..<nodeCount {
      for node in 0..<nodeCount {
        unsafe rankings[row * nodeCount + node] = UInt8(node)
      }
      var index = 1
      while index < nodeCount {
        let at = row * nodeCount + index
        let candidate = unsafe rankings[at]
        let candidateDistance = unsafe distances[row * nodeCount + Int(candidate)]
        var hole = index
        while hole > 0 {
          let standing = unsafe rankings[row * nodeCount + hole - 1]
          let standingDistance = unsafe distances[row * nodeCount + Int(standing)]
          let precedes = standingDistance < candidateDistance
            || (standingDistance == candidateDistance && standing < candidate)
          if precedes { break }
          unsafe rankings[row * nodeCount + hole] = standing
          hole -= 1
        }
        unsafe rankings[row * nodeCount + hole] = candidate
        index += 1
      }
    }

    self.nodeCount = nodeCount
    self.cpuCount = cpuCount
    self.cpuNode = unsafe RecordTable(cpuNode)
    self.distances = unsafe RecordTable(distances)
    self.ranges = unsafe RecordTable(ranges)
    self.rankings = unsafe RecordTable(rankings)
    self.nodeCPUs = unsafe RecordTable(nodeCPUs)
    self.nodeCPUStart = unsafe RecordTable(nodeCPUStart)
  }

  /// The node firmware states for `cpu`; nil for a CPU outside the
  /// population the topology was validated over.
  @_semantics("tarwin.context.any")
  public func node(ofCPU cpu: Int) -> Int? {
    guard cpu >= 0, cpu < cpuCount else { return nil }
    return Int(cpuNode[cpu])
  }

  /// The number of CPUs in `node`.
  @_semantics("tarwin.context.any")
  public func cpuCount(ofNode node: Int) -> Int {
    guard node >= 0, node < nodeCount else { return 0 }
    return Int(nodeCPUStart[node + 1]) - Int(nodeCPUStart[node])
  }

  /// The `position`-th CPU of `node`, in CPU order. Positions are taken
  /// modulo the node's CPU count by the caller when round-robin assignment
  /// wraps; a position outside the span is a precondition failure of the
  /// table access, so callers size their positions by `cpuCount(ofNode:)`.
  @_semantics("tarwin.context.any")
  public func cpu(ofNode node: Int, position: Int) -> Int {
    Int(nodeCPUs[Int(nodeCPUStart[node]) + position])
  }

  /// The distance from node `from` to node `to` in the machine's unit,
  /// where the local distance is the unit and the unreachable value means
  /// no path. Out-of-population nodes report unreachable rather than
  /// guessing at an affinity.
  @_semantics("tarwin.context.any")
  public func distance(from: Int, to: Int) -> UInt8 {
    guard from >= 0, from < nodeCount, to >= 0, to < nodeCount else { return Self.unreachable }
    return distances[from * nodeCount + to]
  }

  /// The node at rank `position` in the distance ordering from `node`:
  /// position zero is the node itself, later positions are farther or
  /// equally near nodes with unreachable ones last. The ordering is the one
  /// computed at validation, so reading it costs one indexed access.
  @_semantics("tarwin.context.any")
  public func rankedNode(_ node: Int, position: Int) -> Int {
    guard node >= 0, node < nodeCount, position >= 0, position < nodeCount else { return node }
    return Int(rankings[node * nodeCount + position])
  }

  /// The one node owning the whole physical extent `[base, base + length)`,
  /// or nil when no range covers it entirely — memory no node owns, and
  /// memory straddling two nodes alike. Placement treats both as remote
  /// everywhere rather than pinning a leaf to one node its memory only
  /// partly belongs to. The search is binary over the ordered disjoint
  /// ranges, so its cost follows the machine's node structure rather than
  /// the amount of memory.
  @_semantics("tarwin.context.any")
  public func node(forMemoryBase base: UInt64, length: UInt64) -> Int? {
    guard length != 0, base <= UInt64.max - length else { return nil }
    let end = base + length
    var low = 0
    var high = ranges.count
    while low < high {
      let middle = (low + high) / 2
      if ranges[middle].base <= base { low = middle + 1 } else { high = middle }
    }
    guard low > 0 else { return nil }
    let found = ranges[low - 1]
    guard end <= found.base + found.length else { return nil }
    return Int(found.node)
  }
}
