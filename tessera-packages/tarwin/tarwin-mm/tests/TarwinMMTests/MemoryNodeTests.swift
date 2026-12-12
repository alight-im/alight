import TarwinMM
import Testing

/// Build a topology in heap-backed test storage from the firmware-statement
/// tables the caller prepared, handing the closure the validated topology
/// (or nil) together with every table. The storage outlives the closure, so
/// the topology may be used freely inside it.
private func withTopology<R>(
  nodeCount: Int, cpuCount: Int,
  cpuNode: [UInt8], distances inputDistances: [UInt8]? = nil,
  ranges: [MemoryNodeRange] = [],
  use: (MemoryNodeTopology?) -> R
) -> R {
  var cpuNode = cpuNode
  var distances = inputDistances
    ?? (0..<nodeCount * nodeCount).map { index in
      index / nodeCount == index % nodeCount ? UInt8(10) : UInt8(20)
    }
  var ranges = ranges
  var rankings = [UInt8](repeating: 0, count: nodeCount * nodeCount)
  var nodeCPUs = [UInt16](repeating: 0, count: cpuCount)
  var nodeCPUStart = [UInt16](repeating: 0, count: nodeCount + 1)
  return cpuNode.withUnsafeMutableBufferPointer { cpuNodeBuffer in
    distances.withUnsafeMutableBufferPointer { distanceBuffer in
      ranges.withUnsafeMutableBufferPointer { rangeBuffer in
        rankings.withUnsafeMutableBufferPointer { rankingBuffer in
          nodeCPUs.withUnsafeMutableBufferPointer { nodeCPUBuffer in
            nodeCPUStart.withUnsafeMutableBufferPointer { startBuffer in
              use(MemoryNodeTopology(
                nodeCount: nodeCount, cpuCount: cpuCount,
                cpuNode: cpuNodeBuffer, distances: distanceBuffer, ranges: rangeBuffer,
                rankings: rankingBuffer, nodeCPUs: nodeCPUBuffer,
                nodeCPUStart: startBuffer))
            }
          }
        }
      }
    }
  }
}

@Test func topologyAcceptsTheLimitAndRefusesASixtyFifthNode() {
  // §32: NUMA nodes are bounded at 64. The limit itself validates; one past
  // it is refused whole rather than truncated to the first 64.
  let atLimit = withTopology(nodeCount: 64, cpuCount: 1, cpuNode: [0]) { $0 != nil }
  #expect(atLimit)

  let pastLimit = withTopology(nodeCount: 65, cpuCount: 1, cpuNode: [0]) { $0 == nil }
  #expect(pastLimit)

  let noneAtAll = withTopology(nodeCount: 0, cpuCount: 1, cpuNode: [0]) { $0 == nil }
  #expect(noneAtAll)
}

@Test func topologyRefusesMalformedFirmwareStatements() {
  // A diagonal that is not the local distance, an off-diagonal at or below
  // it, a CPU in a nonexistent node, memory out of order or overlapping,
  // memory naming a nonexistent node and a zero-length range are each
  // refused whole: placement by half a model is worse than none.
  let badDiagonal = withTopology(nodeCount: 2, cpuCount: 1, cpuNode: [0],
    distances: [11, 20, 20, 10]) { $0 == nil }
  #expect(badDiagonal)

  let nearOffDiagonal = withTopology(nodeCount: 2, cpuCount: 1, cpuNode: [0],
    distances: [10, 10, 20, 10]) { $0 == nil }
  #expect(nearOffDiagonal)

  let cpuOutsideNodes = withTopology(nodeCount: 1, cpuCount: 1, cpuNode: [1]) { $0 == nil }
  #expect(cpuOutsideNodes)

  let overlappingMemory = withTopology(nodeCount: 1, cpuCount: 1, cpuNode: [0],
    ranges: [
      MemoryNodeRange(base: 0x100000, length: 0x200000, node: 0),
      MemoryNodeRange(base: 0x200000, length: 0x100000, node: 0),
    ]) { $0 == nil }
  #expect(overlappingMemory)

  let unorderedMemory = withTopology(nodeCount: 1, cpuCount: 1, cpuNode: [0],
    ranges: [
      MemoryNodeRange(base: 0x400000, length: 0x100000, node: 0),
      MemoryNodeRange(base: 0x100000, length: 0x100000, node: 0),
    ]) { $0 == nil }
  #expect(unorderedMemory)

  let rangeOutsideNodes = withTopology(nodeCount: 1, cpuCount: 1, cpuNode: [0],
    ranges: [MemoryNodeRange(base: 0x100000, length: 0x100000, node: 1)]) { $0 == nil }
  #expect(rangeOutsideNodes)

  let emptyRange = withTopology(nodeCount: 1, cpuCount: 1, cpuNode: [0],
    ranges: [MemoryNodeRange(base: 0x100000, length: 0, node: 0)]) { $0 == nil }
  #expect(emptyRange)
}

@Test func topologyAnswersMemoryAndCPUOwnershipExactly() {
  // Two nodes: CPUs 0,1 in node 0 and CPUs 2,3 in node 1; memory below
  // 0x400000 is node 0's, memory from 0x400000 is node 1's. An extent is one
  // node's only when wholly inside one range.
  let outcome = withTopology(nodeCount: 2, cpuCount: 4, cpuNode: [0, 0, 1, 1],
    ranges: [
      MemoryNodeRange(base: 0x100000, length: 0x300000, node: 0),
      MemoryNodeRange(base: 0x400000, length: 0x400000, node: 1),
    ]) { topology -> Bool? in
    guard let topology else { return nil }
    guard topology.node(ofCPU: 0) == 0, topology.node(ofCPU: 3) == 1,
      topology.node(ofCPU: 4) == nil
    else { return false }
    guard topology.cpuCount(ofNode: 0) == 2, topology.cpuCount(ofNode: 1) == 2
    else { return false }
    guard topology.cpu(ofNode: 0, position: 0) == 0, topology.cpu(ofNode: 0, position: 1) == 1,
      topology.cpu(ofNode: 1, position: 0) == 2, topology.cpu(ofNode: 1, position: 1) == 3
    else { return false }
    // Wholly inside: exact nodes. Straddling the boundary or outside every
    // range: no owner.
    guard topology.node(forMemoryBase: 0x100000, length: 0x100000) == 0,
      topology.node(forMemoryBase: 0x400000, length: 0x100000) == 1,
      topology.node(forMemoryBase: 0x200000, length: 0x300000) == nil,
      topology.node(forMemoryBase: 0x8000000, length: 0x100000) == nil,
      topology.node(forMemoryBase: 0x0, length: 0x100000) == nil
    else { return false }
    return topology.distance(from: 0, to: 0) == 10 && topology.distance(from: 0, to: 1) == 20
  }
  #expect(outcome == true)
}

@Test func topologyRanksNodesByDistanceWithUnreachableLast() {
  // Three nodes in a line: 0 is nearer to 1 than to 2, and 2 cannot reach 1
  // at all. From node 0 the ranking is 0,1,2; from node 2 the reachable
  // node 0 outranks the unreachable node 1 however the indices lie.
  var distances = [UInt8](repeating: 20, count: 9)
  for node in 0..<3 { distances[node * 3 + node] = 10 }
  distances[0 * 3 + 1] = 15; distances[1 * 3 + 0] = 15
  distances[0 * 3 + 2] = 25; distances[2 * 3 + 0] = 25
  distances[1 * 3 + 2] = 255; distances[2 * 3 + 1] = 255
  let outcome = withTopology(nodeCount: 3, cpuCount: 1, cpuNode: [0],
    distances: distances) { topology -> Bool? in
    guard let topology else { return nil }
    guard topology.rankedNode(0, position: 0) == 0,
      topology.rankedNode(0, position: 1) == 1,
      topology.rankedNode(0, position: 2) == 2
    else { return false }
    guard topology.rankedNode(2, position: 0) == 2,
      topology.rankedNode(2, position: 1) == 0,
      topology.rankedNode(2, position: 2) == 1
    else { return false }
    return topology.rankedNode(1, position: 1) == 0 && topology.rankedNode(1, position: 2) == 2
  }
  #expect(outcome == true)
}

private func withBuddy<R>(
  arenas: inout [PageArena], cpuCount: Int,
  _ body: (inout PerCPUBuddySet) -> R
) -> R? {
  var assignmentStorage = [ArenaAssignment](repeating: ArenaAssignment(), count: arenas.count)
  var headStorage = [Int](repeating: -1, count: cpuCount * 14)
  return arenas.withUnsafeMutableBufferPointer { arenaBuffer in
    assignmentStorage.withUnsafeMutableBufferPointer { assignments in
      headStorage.withUnsafeMutableBufferPointer { heads in
        guard var buddy = PerCPUBuddySet(
          arenas: arenaBuffer, assignments: assignments, listHeads: heads,
          cpuAvailability: buddyAvailability(cpuCount), cpuCount: cpuCount)
        else { return nil }
        return body(&buddy)
      }
    }
  }
}

@Test func bootAssignmentPlacesLeavesInTheirOwningNode() {
  // Four leaves in two nodes, four CPUs: node 0 holds CPUs 0,1 and the two
  // low leaves, node 1 holds CPUs 2,3 and the two high leaves. Boot
  // assignment under the topology gives leaf 0 to CPU 0 and leaf 1 to CPU 1
  // round-robin inside node 0, leaf 2 to CPU 2 inside node 1; leaf 3 is the
  // boot contiguous reserve, so it serves no ordinary allocation.
  let outcome = withTopology(nodeCount: 2, cpuCount: 4, cpuNode: [0, 0, 1, 1],
    ranges: [
      MemoryNodeRange(base: 0x100000, length: 0x80000, node: 0),
      MemoryNodeRange(base: 0x180000, length: 0x80000, node: 1),
    ]) { topology -> Int? in
    guard let topology else { return nil }
    var arenaStorage = (0..<4).map { index in
      makeArena(0x100000 + UInt64(index) * 0x40000, pageSize: 4096, usable: .max)
    }
    return withBuddy(arenas: &arenaStorage, cpuCount: 4) { buddy -> Int in
      // CPU 0's first whole-leaf grant is leaf 0 in its own node; CPU 1's
      // is leaf 1, the other node 0 leaf, never node 1 memory. CPU 2's is
      // leaf 2 in node 1 at 0x180000, the leaves being contiguous. The three
      // ordinary leaves then being gone, the reserve leaf serves no ordinary
      // allocation.
      let assigned = buddy.assignBoot(nodes: topology)
      #expect(assigned)
      let first = buddy.allocate(cpu: 0, order: 6)
      #expect(first.ok)
      #expect(first.address == 0x100000)
      let second = buddy.allocate(cpu: 1, order: 6)
      #expect(second.ok)
      #expect(second.address == 0x140000)
      let third = buddy.allocate(cpu: 2, order: 6)
      #expect(third.ok)
      #expect(third.address == 0x180000)
      #expect(!buddy.allocate(cpu: 3, order: 6).ok)
      return 0
    }
  }
}

@Test func bootAssignmentRoundRobinsWithinTheOwningNode() {
  // Five leaves of one node shared by two CPUs: ownership alternates
  // between them rather than piling every leaf of the node onto its first
  // CPU, so the two processors of the node draw their first memory from
  // their own lists.
  let outcome = withTopology(nodeCount: 1, cpuCount: 2, cpuNode: [0, 0],
    ranges: [MemoryNodeRange(base: 0x100000, length: 0x140000, node: 0)]
  ) { topology -> Int? in
    guard let topology else { return nil }
    var arenaStorage = (0..<5).map { index in
      makeArena(0x100000 + UInt64(index) * 0x40000, pageSize: 4096, usable: .max)
    }
    return withBuddy(arenas: &arenaStorage, cpuCount: 2) { buddy -> Int in
      guard buddy.assignBoot(nodes: topology) else { return 1 }
      // Leaves 0,2 to CPU 0, leaves 1,3 to CPU 1, leaf 4 the reserve. The
      // availability lists are newest-first, so each CPU's first grant is
      // its later-assigned leaf and the grants prove both CPUs of the node
      // draw from their own lists before touching the other CPU's.
      let first = buddy.allocate(cpu: 0, order: 6)
      guard first.ok else { return 2 }
      guard first.address == 0x180000 else { return 3 }
      let second = buddy.allocate(cpu: 1, order: 6)
      guard second.ok else { return 4 }
      guard second.address == 0x1c0000 else { return 5 }
      let third = buddy.allocate(cpu: 0, order: 6)
      guard third.ok else { return 6 }
      guard third.address == 0x100000 else { return 7 }
      let fourth = buddy.allocate(cpu: 1, order: 6)
      guard fourth.ok else { return 8 }
      return fourth.address == 0x140000 ? 0 : 9
    }
  }
  #expect(outcome == 0)
}

@Test func bootAssignmentWithoutNodeCoverageKeepsMachineRoundRobin() {
  // Memory no node owns is equally distant for every CPU, so it spreads
  // across the machine exactly as the topology-less assignment does.
  let outcome = withTopology(nodeCount: 2, cpuCount: 2, cpuNode: [0, 1],
    ranges: [MemoryNodeRange(base: 0x4000000, length: 0x100000, node: 0)]
  ) { topology -> Bool? in
    guard let topology else { return nil }
    var arenaStorage = (0..<4).map { index in
      makeArena(0x100000 + UInt64(index) * 0x40000, pageSize: 4096, usable: .max)
    }
    return withBuddy(arenas: &arenaStorage, cpuCount: 2) { buddy in
      guard buddy.assignBoot(nodes: topology) else { return false }
      // Round-robin over the machine: leaves 0,2 to CPU 0, leaf 1 to CPU 1
      // (leaf 3 the reserve). The availability lists are newest-first, so
      // CPU 0's first whole-leaf grant is leaf 2 and CPU 1's is leaf 1,
      // exactly as `assignBoot` would place them.
      let first = buddy.allocate(cpu: 0, order: 6)
      guard first.ok, first.address == 0x180000 else { return false }
      let second = buddy.allocate(cpu: 1, order: 6)
      guard second.ok, second.address == 0x140000 else { return false }
      return true
    }
  }
  #expect(outcome == true)
}

@Test func bootAssignmentRefusesAMismatchedCPUPopulation() {
  // A topology describing a different machine is no evidence for this one:
  // nothing is assigned rather than memory being placed by another
  // population's nodes.
  let outcome = withTopology(nodeCount: 1, cpuCount: 2, cpuNode: [0, 0]) { topology -> Bool? in
    guard let topology else { return nil }
    var arenaStorage = [makeArena(0x100000, pageSize: 4096, usable: .max)]
    return withBuddy(arenas: &arenaStorage, cpuCount: 4) { buddy in
      // cpuCount 4 against the topology's 2: refused whole, and no leaf is
      // assigned, so allocation finds nothing.
      guard !buddy.assignBoot(nodes: topology) else { return false }
      return !buddy.allocate(cpu: 0, order: 0).ok
    }
  }
  #expect(outcome == true)
}

@Test func fallbackReachesNearNodesBeforeFarOnes() {
  // Three nodes in a line: node 0's CPU has no memory of its own, node 1 is
  // nearer than node 2. When CPU 0's allocation falls back, the near node's
  // memory serves before the far node's even though the cyclic machine
  // order would visit CPU 2 first.
  var distances = [UInt8](repeating: 20, count: 9)
  for node in 0..<3 { distances[node * 3 + node] = 10 }
  distances[0 * 3 + 1] = 15; distances[1 * 3 + 0] = 15
  distances[0 * 3 + 2] = 25; distances[2 * 3 + 0] = 25
  // CPU 1 is in the far node 2 and CPU 2 in the near node 1, so the
  // machine-wide cyclic order after CPU 0 would reach far memory first;
  // distance ordering must not.
  let outcome = withTopology(nodeCount: 3, cpuCount: 3, cpuNode: [0, 2, 1],
    distances: distances,
    ranges: [
      MemoryNodeRange(base: 0x100000, length: 0x40000, node: 1),
      MemoryNodeRange(base: 0x200000, length: 0x40000, node: 2),
    ]) { topology -> Bool? in
    guard let topology else { return nil }
    var arenaStorage = [
      makeArena(0x100000, pageSize: 4096, usable: .max),
      makeArena(0x200000, pageSize: 4096, usable: .max),
    ]
    var membership = [UInt64](repeating: 0, count: 3)
    var assignmentStorage = [ArenaAssignment](repeating: ArenaAssignment(), count: 2)
    var headStorage = [Int](repeating: -1, count: 3 * 14)
    return arenaStorage.withUnsafeMutableBufferPointer { arenaBuffer in
      membership.withUnsafeMutableBufferPointer { membershipBuffer in
        assignmentStorage.withUnsafeMutableBufferPointer { assignments in
          headStorage.withUnsafeMutableBufferPointer { heads in
            guard var buddy = PerCPUBuddySet(
              arenas: arenaBuffer, assignments: assignments, listHeads: heads,
              cpuAvailability: buddyAvailability(3), cpuCount: 3)
            else { return nil }
            guard buddy.installNodeTopology(topology, membership: membershipBuffer)
            else { return false }
            // Leaf 0 is node 1 memory owned by CPU 2, the near node's
            // processor; leaf 1 is node 2 memory owned by CPU 1. CPU 0 owns
            // nothing.
            guard buddy.assign(0, cpu: 2, use: .ordinary),
              buddy.assign(1, cpu: 1, use: .ordinary)
            else { return false }
            // The fallback passes over nothing in node 0 and serves node
            // 1's memory first although CPU 1 is cyclically closer to CPU 0
            // than CPU 2: distances decide, not indices.
            let first = buddy.allocate(cpu: 0, order: 6)
            guard first.ok, first.address == 0x100000 else { return false }
            let second = buddy.allocate(cpu: 0, order: 6)
            guard second.ok, second.address == 0x200000 else { return false }
            return !buddy.allocate(cpu: 0, order: 6).ok
          }
        }
      }
    }
  }
  #expect(outcome == true)
}

@Test func fallbackPrefersCpusOfTheSameNodeBeforeRemoteNodes() {
  // CPU 0 and CPU 2 share node 0; CPU 1 is alone in node 1. CPU 0's own
  // list is empty but CPU 2's is not: the fallback serves node 0 memory
  // through CPU 2 before reaching CPU 1's cyclically nearer remote list.
  let outcome = withTopology(nodeCount: 2, cpuCount: 3, cpuNode: [0, 1, 0],
    ranges: [
      MemoryNodeRange(base: 0x100000, length: 0x40000, node: 0),
      MemoryNodeRange(base: 0x200000, length: 0x40000, node: 1),
    ]) { topology -> Bool? in
    guard let topology else { return nil }
    var arenaStorage = [
      makeArena(0x100000, pageSize: 4096, usable: .max),
      makeArena(0x200000, pageSize: 4096, usable: .max),
    ]
    var membership = [UInt64](repeating: 0, count: 2)
    var assignmentStorage = [ArenaAssignment](repeating: ArenaAssignment(), count: 2)
    var headStorage = [Int](repeating: -1, count: 3 * 14)
    return arenaStorage.withUnsafeMutableBufferPointer { arenaBuffer in
      membership.withUnsafeMutableBufferPointer { membershipBuffer in
        assignmentStorage.withUnsafeMutableBufferPointer { assignments in
          headStorage.withUnsafeMutableBufferPointer { heads in
            guard var buddy = PerCPUBuddySet(
              arenas: arenaBuffer, assignments: assignments, listHeads: heads,
              cpuAvailability: buddyAvailability(3), cpuCount: 3)
            else { return nil }
            guard buddy.installNodeTopology(topology, membership: membershipBuffer)
            else { return false }
            guard buddy.assign(0, cpu: 2, use: .ordinary),
              buddy.assign(1, cpu: 1, use: .ordinary)
            else { return false }
            let first = buddy.allocate(cpu: 0, order: 6)
            guard first.ok, first.address == 0x100000 else { return false }
            let second = buddy.allocate(cpu: 0, order: 6)
            return second.ok && second.address == 0x200000
          }
        }
      }
    }
  }
  #expect(outcome == true)
}

@Test func installNodeTopologyRefusesWrongStorageAndPopulation() {
  // Membership storage is exactly one availability row per node, and the
  // topology must describe this set's CPUs; anything else installs nothing
  // and fallback keeps the machine-wide cyclic order.
  let outcome = withTopology(nodeCount: 2, cpuCount: 2, cpuNode: [0, 1]) { topology -> Bool? in
    guard let topology else { return nil }
    var arenaStorage = [makeArena(0x100000, pageSize: 4096, usable: .max)]
    var short = [UInt64](repeating: 0, count: 1)
    var exact = [UInt64](repeating: 0, count: 2)
    var assignmentStorage = [ArenaAssignment](repeating: ArenaAssignment(), count: 1)
    var headStorage = [Int](repeating: -1, count: 2 * 14)
    return arenaStorage.withUnsafeMutableBufferPointer { arenaBuffer in
      short.withUnsafeMutableBufferPointer { shortBuffer in
        exact.withUnsafeMutableBufferPointer { exactBuffer in
          assignmentStorage.withUnsafeMutableBufferPointer { assignments in
            headStorage.withUnsafeMutableBufferPointer { heads in
              guard var buddy = PerCPUBuddySet(
                arenas: arenaBuffer, assignments: assignments, listHeads: heads,
                cpuAvailability: buddyAvailability(2), cpuCount: 2)
              else { return nil }
              guard !buddy.installNodeTopology(topology, membership: shortBuffer)
              else { return false }
              guard buddy.installNodeTopology(topology, membership: exactBuffer)
              else { return false }
              guard buddy.assign(0, cpu: 1, use: .ordinary) else { return false }
              // Fallback still allocates exactly as before through the
              // index.
              let grant = buddy.allocate(cpu: 0, order: 6)
              return grant.ok && grant.address == 0x100000
            }
          }
        }
      }
    }
  }
  #expect(outcome == true)
}

@Test func topologyAtTheNodeAndCPULimitsAnswersExactly() {
  // §32's whole population: 64 nodes, 4,096 CPUs, 64 to a node. Every CPU
  // is reported in its own node, every node in every ranking, and the
  // memory search costs the node structure, not the population.
  let nodeCount = 64
  let cpuCount = 4096
  let outcome = withTopology(nodeCount: nodeCount, cpuCount: cpuCount,
    cpuNode: (0..<cpuCount).map { UInt8($0 / 64) },
    ranges: [MemoryNodeRange(base: 0x100000, length: 0x1000000, node: 7)]
  ) { topology -> Bool? in
    guard let topology else { return nil }
    guard topology.cpuCount(ofNode: 0) == 64, topology.cpuCount(ofNode: 63) == 64
    else { return false }
    guard topology.cpu(ofNode: 0, position: 0) == 0,
      topology.cpu(ofNode: 0, position: 63) == 63,
      topology.cpu(ofNode: 63, position: 0) == 4032,
      topology.cpu(ofNode: 63, position: 63) == 4095
    else { return false }
    // Every row of every ranking is a permutation: node 5's ranking holds
    // each node exactly once.
    var seen = [Bool](repeating: false, count: nodeCount)
    for position in 0..<nodeCount {
      let ranked = topology.rankedNode(5, position: position)
      guard ranked >= 0, ranked < nodeCount, !seen[ranked] else { return false }
      seen[ranked] = true
    }
    guard topology.rankedNode(5, position: 0) == 5 else { return false }
    // Node 7 owns the middle of the memory; the edges belong to no node.
    guard topology.node(forMemoryBase: 0x100000, length: 0x40000) == 7,
      topology.node(forMemoryBase: 0x1100000 - 0x40000, length: 0x40000) == 7,
      topology.node(forMemoryBase: 0x1100000, length: 0x40000) == nil
    else { return false }
    return topology.node(ofCPU: 4095) == 63 && topology.node(ofCPU: 64) == 1
  }
  #expect(outcome == true)
}

@Test func bootAssignmentPlacesLargePageLeavesInTheirNode() {
  // 16 KiB leaves span a MiB each; ownership is exact whole-leaf
  // affiliation: a leaf inside one node's range goes to that node's CPUs,
  // while a leaf straddling a node boundary is machine round-robin because
  // no single node owns it.
  let outcome = withTopology(nodeCount: 2, cpuCount: 2, cpuNode: [0, 1],
    ranges: [
      MemoryNodeRange(base: 0x100000, length: 0x100000, node: 0),
      MemoryNodeRange(base: 0x280000, length: 0x180000, node: 1),
    ]) { topology -> Bool? in
    guard let topology else { return nil }
    // Leaf 0 [0x100000,0x200000) is wholly node 0 memory. Leaf 1
    // [0x200000,0x300000) straddles: node 1's statement begins inside it at
    // 0x280000. Leaf 2 [0x300000,0x400000) is wholly node 1 memory. Leaf 3
    // is the boot reserve.
    var arenaStorage = (0..<4).map { index in
      makeArena(0x100000 + UInt64(index) * 0x100000, pageSize: 16384, usable: .max)
    }
    var assignmentStorage = [ArenaAssignment](repeating: ArenaAssignment(), count: 4)
    var headStorage = [Int](repeating: -1, count: 2 * 14)
    return arenaStorage.withUnsafeMutableBufferPointer { arenaBuffer in
      assignmentStorage.withUnsafeMutableBufferPointer { assignments in
        headStorage.withUnsafeMutableBufferPointer { heads in
          guard var buddy = PerCPUBuddySet(
            arenas: arenaBuffer, assignments: assignments, listHeads: heads,
            cpuAvailability: buddyAvailability(2), cpuCount: 2)
          else { return nil }
          guard buddy.assignBoot(nodes: topology) else { return false }
          // CPU 0's list is exactly leaf 0; CPU 1's is leaf 2 over leaf 1 —
          // the node leaf ahead of the straddling one because it was
          // assigned later and the lists are newest-first.
          let first = buddy.allocate(cpu: 0, order: 6)
          guard first.ok, first.address == 0x100000 else { return false }
          let second = buddy.allocate(cpu: 1, order: 6)
          guard second.ok, second.address == 0x300000 else { return false }
          let third = buddy.allocate(cpu: 1, order: 6)
          guard third.ok, third.address == 0x200000 else { return false }
          return !buddy.allocate(cpu: 0, order: 6).ok
        }
      }
    }
  }
  #expect(outcome == true)
}


/// Construct a three-node object space with one frame in each node. Node 2
/// is deliberately nearer to node 0 than node 1 so numeric node order and
/// firmware distance order are observably different.
private func withThreeNodeObjectSpace<R>(
  frameBase: UInt64 = 0x10_0000,
  use: (borrowing MemoryObjectSpace) -> R
) -> R {
  let frameCount = 3
  var objectSlots = [MemoryObjectRecord](repeating: MemoryObjectRecord(), count: 4)
  var entrySlots = [MemoryObjectPage](repeating: MemoryObjectPage(), count: 16)
  var pageSlots = [MemoryPageSlot](repeating: MemoryPageSlot(), count: frameCount)
  var memoryIndex = MemoryObjectSpaceIndex()
  var cpuNode: [UInt8] = [0, 1, 2]
  var distances: [UInt8] = [
    10, 30, 20,
    30, 10, 40,
    20, 40, 10,
  ]
  let pageBytes = UInt64(4096)
  var ranges = [
    MemoryNodeRange(base: frameBase, length: pageBytes, node: 0),
    MemoryNodeRange(base: frameBase + pageBytes, length: pageBytes, node: 1),
    MemoryNodeRange(base: frameBase + pageBytes * 2, length: pageBytes, node: 2),
  ]
  var rankings = [UInt8](repeating: 0, count: 9)
  var nodeCPUs = [UInt16](repeating: 0, count: 3)
  var nodeCPUStart = [UInt16](repeating: 0, count: 4)
  let backing = UnsafeMutableRawPointer.allocate(byteCount: frameCount * 4096, alignment: 4096)
  defer { backing.deallocate() }
  return objectSlots.withUnsafeMutableBufferPointer { objects in
    entrySlots.withUnsafeMutableBufferPointer { entries in
      pageSlots.withUnsafeMutableBufferPointer { pages in
        cpuNode.withUnsafeMutableBufferPointer { cpuNodeBuffer in
          distances.withUnsafeMutableBufferPointer { distanceBuffer in
            ranges.withUnsafeMutableBufferPointer { rangeBuffer in
              rankings.withUnsafeMutableBufferPointer { rankingBuffer in
                nodeCPUs.withUnsafeMutableBufferPointer { nodeCPUBuffer in
                  nodeCPUStart.withUnsafeMutableBufferPointer { startBuffer in
                    guard let topology = MemoryNodeTopology(
                      nodeCount: 3, cpuCount: 3,
                      cpuNode: cpuNodeBuffer, distances: distanceBuffer,
                      ranges: rangeBuffer, rankings: rankingBuffer,
                      nodeCPUs: nodeCPUBuffer, nodeCPUStart: startBuffer)
                    else {
                      fatalError("valid three-node topology refused")
                    }
                    let bytes = UnsafeMutableRawBufferPointer(
                      start: backing, count: frameCount * 4096)
                    guard let space = MemoryObjectSpace(
                      objects: objects, entries: entries, pages: pages, bytes: bytes,
                      index: &memoryIndex, pageCapacity: 4, pageSize: 4096,
                      nodeTopology: topology, frameBase: frameBase)
                    else {
                      fatalError("valid three-node object space refused")
                    }
                    return use(space)
                  }
                }
              }
            }
          }
        }
      }
    }
  }
}

@Test func memoryObjectFallbackFollowsDistanceRatherThanNodeNumber() {
  withThreeNodeObjectSpace { space in
    guard let first = space.create(kind: .anonymous, pages: 1),
      let second = space.create(kind: .anonymous, pages: 1)
    else {
      Issue.record("object creation failed")
      return
    }
    var byte = UInt8(1)
    let wrote = space.withAllocationNode(0) {
      withUnsafeBytes(of: &byte) { space.write(first, offset: 0, from: $0) }
        && withUnsafeBytes(of: &byte) { space.write(second, offset: 0, from: $0) }
    }
    #expect(wrote)
    guard case .frame(let firstFrame)? = space.translationFrame(first, page: 0)?.location,
      case .frame(let secondFrame)? = space.translationFrame(second, page: 0)?.location
    else {
      Issue.record("written backing is not resident")
      return
    }
    #expect(firstFrame == 0)
    // Node numbering would choose frame 1. Firmware distance makes frame 2,
    // in nearer node 2, the correct first fallback.
    #expect(secondFrame == 2)
    #expect(space.frameMemoryNode(secondFrame) == 2)
  }
}

/// Construct a two-node object space whose frame slots exactly follow the
/// firmware memory ranges. The topology's tables, the object records and the
/// backing bytes all live for the closure, matching the kernel's pinned-
/// storage contract in host-test form.
private func withTwoNodeObjectSpace<R>(
  frameCount: Int, nodeZeroFrames: Int, frameBase: UInt64 = 0x10_0000,
  coveredFrames: Int? = nil,
  use: (borrowing MemoryObjectSpace) -> R
) -> R {
  var objectSlots = [MemoryObjectRecord](repeating: MemoryObjectRecord(), count: 4)
  var entrySlots = [MemoryObjectPage](repeating: MemoryObjectPage(), count: 16)
  var pageSlots = [MemoryPageSlot](repeating: MemoryPageSlot(), count: frameCount)
  var memoryIndex = MemoryObjectSpaceIndex()
  var cpuNode: [UInt8] = [0, 0, 1, 1]
  var distances: [UInt8] = [10, 20, 30, 10]
  let pageBytes = UInt64(4096)
  let topologyFrames = coveredFrames ?? frameCount
  var ranges = [
    MemoryNodeRange(
      base: frameBase, length: UInt64(nodeZeroFrames) * pageBytes, node: 0),
    MemoryNodeRange(
      base: frameBase + UInt64(nodeZeroFrames) * pageBytes,
      length: UInt64(topologyFrames - nodeZeroFrames) * pageBytes, node: 1),
  ]
  var rankings = [UInt8](repeating: 0, count: 4)
  var nodeCPUs = [UInt16](repeating: 0, count: 4)
  var nodeCPUStart = [UInt16](repeating: 0, count: 3)
  let backing = UnsafeMutableRawPointer.allocate(byteCount: frameCount * 4096, alignment: 4096)
  defer { backing.deallocate() }
  return objectSlots.withUnsafeMutableBufferPointer { objects in
    entrySlots.withUnsafeMutableBufferPointer { entries in
      pageSlots.withUnsafeMutableBufferPointer { pages in
        cpuNode.withUnsafeMutableBufferPointer { cpuNodeBuffer in
          distances.withUnsafeMutableBufferPointer { distanceBuffer in
            ranges.withUnsafeMutableBufferPointer { rangeBuffer in
              rankings.withUnsafeMutableBufferPointer { rankingBuffer in
                nodeCPUs.withUnsafeMutableBufferPointer { nodeCPUBuffer in
                  nodeCPUStart.withUnsafeMutableBufferPointer { startBuffer in
                    guard let topology = MemoryNodeTopology(
                      nodeCount: 2, cpuCount: 4,
                      cpuNode: cpuNodeBuffer, distances: distanceBuffer,
                      ranges: rangeBuffer, rankings: rankingBuffer,
                      nodeCPUs: nodeCPUBuffer, nodeCPUStart: startBuffer)
                    else {
                      fatalError("valid two-node topology refused")
                    }
                    let bytes = UnsafeMutableRawBufferPointer(
                      start: backing, count: frameCount * 4096)
                    guard let space = MemoryObjectSpace(
                      objects: objects, entries: entries, pages: pages, bytes: bytes,
                      index: &memoryIndex, pageCapacity: 4, pageSize: 4096,
                      nodeTopology: topology, frameBase: frameBase)
                    else {
                      fatalError("valid two-node object space refused")
                    }
                    return use(space)
                  }
                }
              }
            }
          }
        }
      }
    }
  }
}

@Test func memoryObjectFirstTouchUsesTheFaultingNode() {
  withTwoNodeObjectSpace(frameCount: 8, nodeZeroFrames: 4) { space in
    guard let local = space.create(kind: .anonymous, pages: 2),
      let remote = space.create(kind: .anonymous, pages: 2)
    else {
      Issue.record("object creation failed")
      return
    }
    var byte = UInt8(1)
    let localWrite = space.withAllocationNode(0) {
      withUnsafeBytes(of: &byte) { space.write(local, offset: 0, from: $0) }
    }
    let remoteWrite = space.withAllocationNode(1) {
      withUnsafeBytes(of: &byte) { space.write(remote, offset: 0, from: $0) }
    }
    #expect(localWrite)
    #expect(remoteWrite)
    guard case .frame(let localFrame)? = space.translationFrame(local, page: 0)?.location,
      case .frame(let remoteFrame)? = space.translationFrame(remote, page: 0)?.location
    else {
      Issue.record("written backing is not resident")
      return
    }
    #expect(space.frameMemoryNode(localFrame) == 0)
    #expect(space.frameMemoryNode(remoteFrame) == 1)
    // Two-page objects use the transparent large-page reservation path.
    // The exact frame must therefore be both node-local and extent-aligned.
    #expect(localFrame % 2 == 0)
    #expect(remoteFrame % 2 == 0)
    #expect(space.allocationNode(forCPU: 0) == 0)
    #expect(space.allocationNode(forCPU: 2) == 1)
  }
}

@Test func memoryObjectPlacementFallsBackByFirmwareDistance() {
  withTwoNodeObjectSpace(frameCount: 8, nodeZeroFrames: 1) { space in
    guard let first = space.create(kind: .anonymous, pages: 1),
      let second = space.create(kind: .anonymous, pages: 1)
    else {
      Issue.record("object creation failed")
      return
    }
    var byte = UInt8(1)
    let wrote = space.withAllocationNode(0) {
      withUnsafeBytes(of: &byte) { space.write(first, offset: 0, from: $0) }
        && withUnsafeBytes(of: &byte) { space.write(second, offset: 0, from: $0) }
    }
    #expect(wrote)
    guard case .frame(let firstFrame)? = space.translationFrame(first, page: 0)?.location,
      case .frame(let secondFrame)? = space.translationFrame(second, page: 0)?.location
    else {
      Issue.record("written backing is not resident")
      return
    }
    #expect(space.frameMemoryNode(firstFrame) == 0)
    // Node zero owned only one frame. The second first-touch allocation must
    // fall back through the distance ranking rather than failing while node
    // one has free memory.
    #expect(space.frameMemoryNode(secondFrame) == 1)
  }
}

@Test func memoryObjectBuddyBlocksDoNotCrossNodeOwnership() {
  withTwoNodeObjectSpace(frameCount: 8, nodeZeroFrames: 4) { space in
    // Four physically contiguous frames per node would make one order-three
    // block without topology. Splitting at firmware ownership preserves the
    // invariant that a block allocated as node-local is wholly node-local.
    #expect(space.largestFreeOrdinaryOrder() == 2)
    #expect(space.freeOrdinaryPages() == 8)
  }
}

@Test func memoryObjectTopologyRejectsAMisalignedFrameBase() {
  var objectSlots = [MemoryObjectRecord](repeating: MemoryObjectRecord(), count: 1)
  var entrySlots = [MemoryObjectPage](repeating: MemoryObjectPage(), count: 4)
  var pageSlots = [MemoryPageSlot](repeating: MemoryPageSlot(), count: 1)
  var memoryIndex = MemoryObjectSpaceIndex()
  var cpuNode: [UInt8] = [0]
  var distances: [UInt8] = [10]
  var ranges = [MemoryNodeRange(base: 0x10_0000, length: 4096, node: 0)]
  var rankings = [UInt8](repeating: 0, count: 1)
  var nodeCPUs = [UInt16](repeating: 0, count: 1)
  var nodeCPUStart = [UInt16](repeating: 0, count: 2)
  let backing = UnsafeMutableRawPointer.allocate(byteCount: 4096, alignment: 4096)
  defer { backing.deallocate() }
  objectSlots.withUnsafeMutableBufferPointer { objects in
    entrySlots.withUnsafeMutableBufferPointer { entries in
      pageSlots.withUnsafeMutableBufferPointer { pages in
        cpuNode.withUnsafeMutableBufferPointer { cpuNodeBuffer in
          distances.withUnsafeMutableBufferPointer { distanceBuffer in
            ranges.withUnsafeMutableBufferPointer { rangeBuffer in
              rankings.withUnsafeMutableBufferPointer { rankingBuffer in
                nodeCPUs.withUnsafeMutableBufferPointer { nodeCPUBuffer in
                  nodeCPUStart.withUnsafeMutableBufferPointer { startBuffer in
                    let topology = MemoryNodeTopology(
                      nodeCount: 1, cpuCount: 1,
                      cpuNode: cpuNodeBuffer, distances: distanceBuffer,
                      ranges: rangeBuffer, rankings: rankingBuffer,
                      nodeCPUs: nodeCPUBuffer, nodeCPUStart: startBuffer)
                    let bytes = UnsafeMutableRawBufferPointer(start: backing, count: 4096)
                    var refused = true
                    if let rejected = MemoryObjectSpace(
                      objects: objects, entries: entries, pages: pages, bytes: bytes,
                      index: &memoryIndex, pageCapacity: 4, pageSize: 4096,
                      nodeTopology: topology, frameBase: 0x10_0800)
                    {
                      _ = rejected.freeOrdinaryPages()
                      refused = false
                    }
                    #expect(refused)
                  }
                }
              }
            }
          }
        }
      }
    }
  }
}

@Test func memoryObjectAllocationNodeScopeRestoresThePriorHint() {
  withTwoNodeObjectSpace(frameCount: 8, nodeZeroFrames: 4) { space in
    guard let hinted = space.create(kind: .anonymous, pages: 1),
      let unhinted = space.create(kind: .anonymous, pages: 1)
    else {
      Issue.record("object creation failed")
      return
    }
    var byte = UInt8(1)
    let hintedWrite = space.withAllocationNode(1) {
      withUnsafeBytes(of: &byte) { space.write(hinted, offset: 0, from: $0) }
    }
    let unhintedWrite = withUnsafeBytes(of: &byte) {
      space.write(unhinted, offset: 0, from: $0)
    }
    #expect(hintedWrite)
    #expect(unhintedWrite)
    guard case .frame(let hintedFrame)? = space.translationFrame(hinted, page: 0)?.location,
      case .frame(let unhintedFrame)? = space.translationFrame(unhinted, page: 0)?.location
    else {
      Issue.record("written backing is not resident")
      return
    }
    #expect(space.frameMemoryNode(hintedFrame) == 1)
    // Restoration is part of the scoped contract: without a live hint the
    // allocator falls back to its deterministic machine-wide order rather
    // than inheriting the prior caller's affinity.
    #expect(space.frameMemoryNode(unhintedFrame) == 0)
  }
}

@Test func memoryObjectPlacementWithoutEvidenceUsesEveryNode() {
  withTwoNodeObjectSpace(frameCount: 2, nodeZeroFrames: 1) { space in
    guard let first = space.create(kind: .anonymous, pages: 1),
      let second = space.create(kind: .anonymous, pages: 1)
    else {
      Issue.record("object creation failed")
      return
    }
    var byte = UInt8(1)
    let wrote = withUnsafeBytes(of: &byte) { space.write(first, offset: 0, from: $0) }
      && withUnsafeBytes(of: &byte) { space.write(second, offset: 0, from: $0) }
    #expect(wrote)
    guard case .frame(let firstFrame)? = space.translationFrame(first, page: 0)?.location,
      case .frame(let secondFrame)? = space.translationFrame(second, page: 0)?.location
    else {
      Issue.record("written backing is not resident")
      return
    }
    // No first-touch evidence is not a node-zero claim: after that memory is
    // gone, allocation must still reach the other firmware node.
    #expect(space.frameMemoryNode(firstFrame) == 0)
    #expect(space.frameMemoryNode(secondFrame) == 1)
  }
}

@Test func memoryObjectPlacementUsesUnownedMemoryOnlyAfterEveryNode() {
  withTwoNodeObjectSpace(frameCount: 8, nodeZeroFrames: 1, coveredFrames: 2) { space in
    guard let local = space.create(kind: .anonymous, pages: 1),
      let remote = space.create(kind: .anonymous, pages: 1),
      let unowned = space.create(kind: .anonymous, pages: 1)
    else {
      Issue.record("object creation failed")
      return
    }
    var byte = UInt8(1)
    let wrote = space.withAllocationNode(0) {
      withUnsafeBytes(of: &byte) { space.write(local, offset: 0, from: $0) }
        && withUnsafeBytes(of: &byte) { space.write(remote, offset: 0, from: $0) }
        && withUnsafeBytes(of: &byte) { space.write(unowned, offset: 0, from: $0) }
    }
    #expect(wrote)
    guard case .frame(let localFrame)? = space.translationFrame(local, page: 0)?.location,
      case .frame(let remoteFrame)? = space.translationFrame(remote, page: 0)?.location,
      case .frame(let unownedFrame)? = space.translationFrame(unowned, page: 0)?.location
    else {
      Issue.record("written backing is not resident")
      return
    }
    #expect(space.frameMemoryNode(localFrame) == 0)
    #expect(space.frameMemoryNode(remoteFrame) == 1)
    // The first two frames are the only memory firmware assigns to a node.
    // Unowned memory is not nearer than remote memory, so it is exactly the
    // final fallback rather than an attractive low-address alternative.
    #expect(space.frameMemoryNode(unownedFrame) == nil)
    #expect(unownedFrame == 2)
  }
}
