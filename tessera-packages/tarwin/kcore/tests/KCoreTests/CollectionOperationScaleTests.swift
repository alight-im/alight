import Foundation
import KCore
import Testing

private struct ScaleSinglyRecord: IntrusiveNode {
  var listLink = IntrusiveLink()
}

private struct ScaleDoublyRecord: IntrusiveDoublyNode {
  var doublyLink = IntrusiveDoublyLink()
}

private struct ScaleTreeRecord: IntrusiveTreeNode {
  var treeLink = IntrusiveTreeLink()
  var treeKey: UInt64
}

private struct ScaleHashRecord: IntrusiveHashNode {
  var hashLink = IntrusiveHashLink()
}

private struct ScaleVectorAllocator: KernelAllocator {
  var liveAllocations = 0

  mutating func allocate(
    size: UInt64, alignment: UInt64, type: UInt64, flags: KernelAllocationContext
  ) -> UnsafeMutableRawPointer? {
    guard size != 0, size <= UInt64(Int.max), alignment <= UInt64(Int.max) else { return nil }
    let pointer = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: Int(alignment))
    liveAllocations += 1
    return pointer
  }

  mutating func allocateCounted(
    size: UInt64, alignment: UInt64, descriptor: UnsafeRawPointer, type: UInt64,
    flags: KernelAllocationContext
  ) -> UnsafeMutableRawPointer? { nil }

  mutating func allocateUnique(
    size: UInt64, alignment: UInt64, descriptor: UnsafeRawPointer, type: UInt64,
    flags: KernelAllocationContext
  ) -> UnsafeMutableRawPointer? { nil }

  mutating func reallocate(
    _ pointer: UnsafeMutableRawPointer, size: UInt64, alignment: UInt64,
    flags: KernelAllocationContext
  ) -> UnsafeMutableRawPointer? { nil }

  mutating func free(_ pointer: UnsafeMutableRawPointer) {
    liveAllocations -= 1
    pointer.deallocate()
  }

  mutating func retain(_ pointer: UnsafeMutableRawPointer) {}
  mutating func release(_ pointer: UnsafeMutableRawPointer) {}
  mutating func weakNew(_ pointer: UnsafeMutableRawPointer) -> UnsafeMutableRawPointer? { nil }
  mutating func weakLoad(_ token: UnsafeMutableRawPointer) -> UnsafeMutableRawPointer? { nil }
  mutating func weakRelease(_ token: UnsafeMutableRawPointer) {}
}

/// Splitmix64, the same avalanche mix kcore uses for integer keys: cheap
/// spread-behavioral input for scale benchmarks without depending on the
/// type under test.
private func scaleMixed(_ state: inout UInt64) -> UInt64 {
  state &+= 0x9e37_79b9_7f4a_7c15
  var z = state
  z = (z ^ (z >> 30)) &* 0xbf58_476d_1ce4_e5b9
  z = (z ^ (z >> 27)) &* 0x94d0_49bb_1331_11eb
  return z ^ (z >> 31)
}

private func nanoseconds(_ duration: ContinuousClock.Duration) -> Double {
  Double(duration.components.seconds) * 1e9 + Double(duration.components.attoseconds) / 1e9
}

/// Singly linked endpoint, anchored-neighbour and round-robin rotation
/// operations must remain link-local: their cost cannot scan the unrelated
/// population of the list. The large list has more cache footprint, so a
/// bounded constant factor is allowed; a scan would grow with the 64-fold
/// capacity ratio.
@Test func singlyListLinkLocalOperationCostDoesNotFollowPopulation() {
  let clock = ContinuousClock()
  func cost(capacity: Int, rounds: Int) -> Double {
    let storage = UnsafeMutableBufferPointer<ScaleSinglyRecord>.allocate(capacity: capacity)
    defer { storage.deallocate() }
    for index in storage.indices { storage[index] = ScaleSinglyRecord() }
    guard var list = IntrusiveList(nodes: storage) else {
      Issue.record("scale singly list refused")
      return .infinity
    }
    for index in 1..<capacity where !list.append(index) {
      Issue.record("scale singly append failed")
    }
    let anchor = capacity / 2
    var best = Double.infinity
    for _ in 0..<5 {
      let elapsed = clock.measure {
        for _ in 0..<rounds {
          if !list.insert(0, after: anchor) || list.removeAfter(anchor) != 0
            || !list.prepend(0) || list.popFirst() != 0 || !list.moveFirstToBack()
          {
            Issue.record("scale singly list operation failed")
            return
          }
        }
      }
      best = min(best, nanoseconds(elapsed) / Double(rounds * 5))
    }
    return best
  }

  let small = cost(capacity: 64, rounds: 20_000)
  let large = cost(capacity: 4_096, rounds: 1_000)
  print("singly link-local operations: \(small) ns at 64 nodes, \(large) ns at 4096 nodes")
  #expect(large < small * 12 + 150)
}

/// Positional insertion, removal, neighbour lookup and LRU movement must
/// remain link-local: their cost cannot scan the unrelated population of the
/// list. The large list has more cache footprint, so a bounded constant
/// factor is allowed; a scan would grow with the 64-fold capacity ratio.
@Test func doublyListPositionalOperationCostDoesNotFollowPopulation() {
  let clock = ContinuousClock()
  func cost(capacity: Int, rounds: Int) -> Double {
    let storage = UnsafeMutableBufferPointer<ScaleDoublyRecord>.allocate(capacity: capacity)
    defer { storage.deallocate() }
    for index in storage.indices { storage[index] = ScaleDoublyRecord() }
    guard var list = IntrusiveDoublyList(nodes: storage) else {
      Issue.record("scale list refused")
      return .infinity
    }
    for index in 1..<capacity where !list.append(index) {
      Issue.record("scale append failed")
    }
    let anchor = capacity / 2
    var best = Double.infinity
    for _ in 0..<5 {
      var sink = 0
      let elapsed = clock.measure {
        for _ in 0..<rounds {
          if !list.insert(0, after: anchor) || !list.remove(0)
            || !list.insert(0, before: anchor) || !list.remove(0)
            || !list.moveToFront(anchor) || !list.moveToBack(anchor)
          {
            Issue.record("scale list operation failed")
            return
          }
          sink ^= list.next(after: anchor) ?? -1
          sink ^= list.previous(before: anchor) ?? -1
        }
      }
      if sink == -1 { Issue.record("unreachable benchmark sink") }
      best = min(best, nanoseconds(elapsed) / Double(rounds * 8))
    }
    return best
  }

  let small = cost(capacity: 64, rounds: 20_000)
  let large = cost(capacity: 4_096, rounds: 1_000)
  print("doubly positional/neighbour operations: \(small) ns at 64 nodes, \(large) ns at 4096 nodes")
  #expect(large < small * 12 + 150)
}

/// Boundary queries may cost tree height, which is logarithmic in live node
/// count, but must not scan unrelated leaves. Sixteen times the population
/// adds only a few AVL levels, while a scan would cost sixteen times as much.
@Test func intrusiveTreeBoundaryQueryCostFollowsHeightNotPopulation() {
  let clock = ContinuousClock()
  func cost(capacity: Int, rounds: Int) -> Double {
    let storage = UnsafeMutableBufferPointer<ScaleTreeRecord>.allocate(capacity: capacity)
    defer { storage.deallocate() }
    for index in storage.indices {
      storage[index] = ScaleTreeRecord(treeKey: UInt64(index * 4))
    }
    guard var tree = IntrusiveTree(nodes: storage) else {
      Issue.record("scale tree refused")
      return .infinity
    }
    for index in storage.indices where !tree.insert(index) {
      Issue.record("scale tree insert failed")
    }
    let probe = UInt64(capacity * 2 - 1)
    var best = Double.infinity
    for _ in 0..<7 {
      var sink = 0
      let elapsed = clock.measure {
        for _ in 0..<rounds {
          if let index = tree.lowerBound(of: probe) { sink ^= index }
          if let index = tree.upperBound(of: probe) { sink ^= index }
          if let index = tree.floor(of: probe) { sink ^= index }
        }
      }
      if sink == -1 { Issue.record("unreachable benchmark sink") }
      best = min(best, nanoseconds(elapsed) / Double(rounds * 3))
    }
    return best
  }

  let small = cost(capacity: 256, rounds: 50_000)
  let large = cost(capacity: 4_096, rounds: 20_000)
  print("tree boundary queries: \(small) ns at 256 nodes, \(large) ns at 4096 nodes")
  #expect(large < small * 6 + 100)
}

/// Ordered insertion at the front legitimately shifts the live elements, but
/// unused reserved capacity must not participate. Two vectors with the same
/// live population and very different spare capacity therefore cost the same
/// insert/remove pair. The allocator's backing is live for the whole pair.
@Test func kernelVectorOrderedInsertionCostFollowsLiveElementsNotReservedCapacity() {
  let clock = ContinuousClock()
  func cost(liveCount: Int, reservedCapacity: Int, rounds: Int) -> Double {
    var allocator = ScaleVectorAllocator()
    var vector = KernelVector<UInt64>(typeIdentity: 0x1000_0100)
    guard vector.reserveCapacity(reservedCapacity, allocator: &allocator, context: .anyContext)
    else {
      Issue.record("vector reserve refused")
      return .infinity
    }
    for value in 0..<liveCount {
      guard vector.append(UInt64(value), allocator: &allocator, context: .anyContext) else {
        Issue.record("vector append refused")
        return .infinity
      }
    }
    var best = Double.infinity
    for _ in 0..<5 {
      let elapsed = clock.measure {
        for round in 0..<rounds {
          let value = UInt64(liveCount + round)
          if !vector.insert(value, at: 0, allocator: &allocator, context: .anyContext)
            || vector.remove(at: 0) != value
          {
            Issue.record("vector scale operation failed")
            return
          }
        }
      }
      best = min(best, nanoseconds(elapsed) / Double(rounds * 2))
    }
    vector.destroy(allocator: &allocator)
    if allocator.liveAllocations != 0 { Issue.record("vector benchmark leaked storage") }
    return best
  }

  let exact = cost(liveCount: 1_024, reservedCapacity: 1_025, rounds: 500)
  let spare = cost(liveCount: 1_024, reservedCapacity: 65_536, rounds: 500)
  print("vector ordered insertion: \(exact) ns with minimal spare, \(spare) ns with large reservation")
  #expect(spare < exact * 4 + 100)
}

/// swapRemove touches only the removed slot and the last slot. The append
/// that restores the population is also constant-position, so the pair must
/// not scan the vector as its population grows.
@Test func kernelVectorSwapRemoveCostDoesNotFollowPopulation() {
  let clock = ContinuousClock()
  func cost(count: Int, rounds: Int) -> Double {
    var allocator = ScaleVectorAllocator()
    var vector = KernelVector<UInt64>(typeIdentity: 0x1000_0101)
    guard vector.reserveCapacity(count, allocator: &allocator, context: .anyContext) else {
      Issue.record("vector reserve refused")
      return .infinity
    }
    for value in 0..<count {
      guard vector.append(UInt64(value), allocator: &allocator, context: .anyContext) else {
        Issue.record("vector append refused")
        return .infinity
      }
    }
    var best = Double.infinity
    for _ in 0..<5 {
      let elapsed = clock.measure {
        for _ in 0..<rounds {
          guard let removed = vector.swapRemove(at: 0) else {
            Issue.record("vector swap remove failed")
            return
          }
          let restoredIndex = vector.count
          guard vector.insert(
              removed, at: restoredIndex, allocator: &allocator, context: .anyContext)
          else {
            Issue.record("vector swap benchmark operation failed")
            return
          }
        }
      }
      best = min(best, nanoseconds(elapsed) / Double(rounds * 2))
    }
    vector.destroy(allocator: &allocator)
    if allocator.liveAllocations != 0 { Issue.record("vector benchmark leaked storage") }
    return best
  }

  let small = cost(count: 64, rounds: 20_000)
  let large = cost(count: 16_384, rounds: 2_000)
  print("vector swap-remove/append: \(small) ns at 64 elements, \(large) ns at 16384 elements")
  #expect(large < small * 12 + 150)
}

private struct ScaleHeapRecord: IntrusiveHeapNode {
  var heapLink = IntrusiveHeapLink()
  var heapPriority: UInt64
}

/// Insert, arbitrary removal, priority repair and pop all cost tree height
/// through the reverse position index. Sixteen times the population adds four
/// binary-heap levels, while a scan of the node pool or the position array
/// would multiply cost by the population ratio. The steady-state mixture
/// keeps the heap full of spread priorities so every operation really sifts.
@Test func intrusiveHeapOperationCostFollowsHeightNotPopulation() {
  let clock = ContinuousClock()
  func cost(capacity: Int, rounds: Int) -> Double {
    let nodeStorage = UnsafeMutableBufferPointer<ScaleHeapRecord>.allocate(capacity: capacity)
    let positionStorage = UnsafeMutableBufferPointer<Int>.allocate(capacity: capacity)
    defer {
      nodeStorage.deallocate()
      positionStorage.deallocate()
    }
    var state: UInt64 = UInt64(capacity) &* 0x9e37_79b9
    for index in nodeStorage.indices {
      nodeStorage[index] = ScaleHeapRecord(heapPriority: scaleMixed(&state))
    }
    guard var heap = IntrusiveMinHeap(nodes: nodeStorage, positions: positionStorage) else {
      Issue.record("scale heap refused")
      return .infinity
    }
    for index in nodeStorage.indices where !heap.insert(index) {
      Issue.record("scale heap insert failed")
    }
    var best = Double.infinity
    for _ in 0..<7 {
      var sink = 0
      let elapsed = clock.measure {
        for round in 0..<rounds {
          let slot = round % capacity
          // Reprioritize one attached node in place, remove and reinsert a
          // second, then pop the minimum and reinsert it: five operations
          // that must each stay height-bounded.
          nodeStorage[slot].heapPriority = scaleMixed(&state)
          if !heap.priorityDidChange(slot) {
            Issue.record("scale heap repair failed")
            return
          }
          let victim = (slot &+ capacity / 2 + 1) % capacity
          if !heap.remove(victim) {
            Issue.record("scale heap removal failed")
            return
          }
          nodeStorage[victim].heapPriority = scaleMixed(&state)
          if !heap.insert(victim) {
            Issue.record("scale heap reinsertion failed")
            return
          }
          guard let minimum = heap.popMinimum() else {
            Issue.record("scale heap pop failed")
            return
          }
          sink ^= minimum
          nodeStorage[minimum].heapPriority = scaleMixed(&state)
          if !heap.insert(minimum) {
            Issue.record("scale heap pop reinsertion failed")
            return
          }
        }
      }
      if sink == -1 { Issue.record("unreachable benchmark sink") }
      best = min(best, nanoseconds(elapsed) / Double(rounds * 5))
    }
    return best
  }

  let small = cost(capacity: 512, rounds: 4_000)
  let large = cost(capacity: 8_192, rounds: 2_000)
  print("heap mixed operations: \(small) ns at 512 nodes, \(large) ns at 8192 nodes")
  #expect(large < small * 8 + 150)
}

/// AVL insertion and removal rebalance along one root path, so their cost is
/// the tree's height. Sixteen times the population adds only a few levels;
/// any scan of unrelated nodes would multiply cost by the population ratio.
/// The churn keeps the tree at steady population with spread keys so every
/// operation really descends and rebalances.
@Test func intrusiveTreeInsertionAndRemovalCostFollowsHeightNotPopulation() {
  let clock = ContinuousClock()
  func cost(capacity: Int, rounds: Int) -> Double {
    let storage = UnsafeMutableBufferPointer<ScaleTreeRecord>.allocate(capacity: capacity)
    defer { storage.deallocate() }
    var state: UInt64 = UInt64(capacity) &* 0xbf58_476d
    // A shuffled key order keeps the AVL shape honest: sequential keys would
    // still balance, but the mixture should not depend on insertion order.
    var permutation = [Int](0..<capacity)
    for index in stride(from: capacity - 1, through: 1, by: -1) {
      let swap = Int(scaleMixed(&state) % UInt64(index + 1))
      permutation.swapAt(index, swap)
    }
    for index in storage.indices {
      storage[index] = ScaleTreeRecord(treeKey: UInt64(permutation[index] * 4))
    }
    guard var tree = IntrusiveTree(nodes: storage) else {
      Issue.record("scale tree refused")
      return .infinity
    }
    var population = 0
    for index in 0..<(capacity / 2) {
      if !tree.insert(index) {
        Issue.record("scale tree insert failed")
        return .infinity
      }
      population += 1
    }
    var best = Double.infinity
    for _ in 0..<7 {
      var sink = 0
      let elapsed = clock.measure {
        for round in 0..<rounds {
          // Retire a live slot and readmit it under a changed key, twice per
          // round at opposite ends of the slot range: the population stays
          // constant, the keys stay unique because each slot owns one base
          // value spaced four apart with only a sub-spacing offset added, and
          // the changing keys force real descents and rebalancing.
          for lane in 0..<2 {
            let retired = (round + lane * capacity / 4) % (capacity / 2)
            if !tree.remove(retired) {
              Issue.record("scale tree removal failed")
              return
            }
            storage[retired].treeKey =
              UInt64(permutation[retired] * 4) &+ UInt64((round + lane) % 3)
            if !tree.insert(retired) {
              Issue.record("scale tree insertion failed")
              return
            }
          }
          sink ^= tree.count
        }
      }
      if sink == -1 { Issue.record("unreachable benchmark sink") }
      best = min(best, nanoseconds(elapsed) / Double(rounds * 4))
    }
    if tree.count != population { Issue.record("scale tree population drifted") }
    return best
  }

  let small = cost(capacity: 512, rounds: 2_000)
  let large = cost(capacity: 8_192, rounds: 1_000)
  print("tree insertion/removal: \(small) ns at 256 live nodes, \(large) ns at 4096 live nodes")
  #expect(large < small * 8 + 150)
}

/// Hash lookup, keyed removal and insertion each walk only the selected
/// bucket chain. With bucket width proportional to node capacity and a
/// constant load factor, sixteen times the population must not make a mixed
/// operation scan sixteen times as many nodes. The churn removes and readmits
/// the same slot so the population and key set remain exact while lookup,
/// removal and insertion all execute on every measured round.
@Test func intrusiveHashTableOperationCostFollowsBucketChainNotPopulation() {
  let clock = ContinuousClock()
  func cost(capacity: Int, rounds: Int) -> Double {
    let storage = UnsafeMutableBufferPointer<ScaleHashRecord>.allocate(capacity: capacity)
    let buckets = UnsafeMutableBufferPointer<Int>.allocate(capacity: capacity * 2)
    defer {
      storage.deallocate()
      buckets.deallocate()
    }
    for index in storage.indices { storage[index] = ScaleHashRecord() }
    guard var table = IntrusiveHashTable(nodes: storage, buckets: buckets, seed: 0x5a17)
    else {
      Issue.record("scale hash table refused")
      return .infinity
    }

    // Each slot owns a distinct high-word key. The table's multiplication and
    // avalanche finalizer spread those keys across the proportional bucket
    // array without the benchmark depending on a caller-visible ordering.
    var keys = [UInt64](repeating: 0, count: capacity)
    for index in keys.indices {
      keys[index] = UInt64(index + 1) << 32
      if table.insert(index, key: keys[index]) != .inserted {
        Issue.record("scale hash insertion failed")
        return .infinity
      }
    }

    var state = UInt64(capacity) &* 0x9e37_79b9
    var best = Double.infinity
    for _ in 0..<7 {
      var sink = 0
      let elapsed = clock.measure {
        for _ in 0..<rounds {
          let slot = Int(scaleMixed(&state) % UInt64(capacity))
          let key = keys[slot]
          sink ^= table.find(key) ?? -1
          if table.removeFirst(key) != slot {
            Issue.record("scale hash keyed removal failed")
            return
          }
          if table.insert(slot, key: key) != .inserted {
            Issue.record("scale hash reinsertion failed")
            return
          }
        }
      }
      if sink == -1 { Issue.record("unreachable benchmark sink") }
      best = min(best, nanoseconds(elapsed) / Double(rounds * 3))
    }
    if table.count != capacity { Issue.record("scale hash population drifted") }
    return best
  }

  let small = cost(capacity: 512, rounds: 20_000)
  let large = cost(capacity: 8_192, rounds: 2_000)
  print("hash lookup/removal/insertion: \(small) ns at 512 nodes, \(large) ns at 8192 nodes")
  #expect(large < small * 12 + 100)
}

/// Whole-table teardown follows the bucket array plus the live chains, not
/// every detached slot in the node pool. Both measurements pin the same live
/// population in the same number of buckets and only grow the detached spare
/// node pool sixteen-fold. Reinsertion is included so every round tears down
/// the same exact population; a scan of detached pool slots would scale with
/// the large pool even though its live chains do not.
@Test func intrusiveHashTableTeardownCostDoesNotFollowDetachedPoolCapacity() {
  let clock = ContinuousClock()
  let live = 64
  let bucketCount = 128
  func cost(capacity: Int, rounds: Int) -> Double {
    let storage = UnsafeMutableBufferPointer<ScaleHashRecord>.allocate(capacity: capacity)
    let buckets = UnsafeMutableBufferPointer<Int>.allocate(capacity: bucketCount)
    defer {
      storage.deallocate()
      buckets.deallocate()
    }
    for index in storage.indices { storage[index] = ScaleHashRecord() }
    guard var table = IntrusiveHashTable(nodes: storage, buckets: buckets, seed: 0x5a17)
    else {
      Issue.record("scale hash teardown table refused")
      return .infinity
    }
    var keys = [UInt64](repeating: 0, count: live)
    for index in 0..<live {
      keys[index] = UInt64(index + 1) << 32
      if table.insert(index, key: keys[index]) != .inserted {
        Issue.record("scale hash teardown insertion failed")
        return .infinity
      }
    }

    var best = Double.infinity
    for _ in 0..<7 {
      var sink = 0
      let elapsed = clock.measure {
        for _ in 0..<rounds {
          table.removeAll()
          if table.count != 0 {
            Issue.record("scale hash teardown count failed")
            return
          }
          for index in 0..<live {
            if table.insert(index, key: keys[index]) != .inserted {
              Issue.record("scale hash teardown reinsertion failed")
              return
            }
          }
          sink ^= table.count
        }
      }
      if sink == -1 { Issue.record("unreachable benchmark sink") }
      best = min(best, nanoseconds(elapsed) / Double(rounds * live * 2))
    }
    return best
  }

  let small = cost(capacity: 512, rounds: 10_000)
  let large = cost(capacity: 8_192, rounds: 1_000)
  print("hash teardown/reinsertion: \(small) ns/node at 512 pool slots, \(large) ns/node at 8192 pool slots")
  #expect(large < small * 12 + 100)
}

/// A fixed-size local fixed-ring batch copies the elements it moves and uses
/// the serialized head/count words directly. Slot lookup and wrap splitting
/// must not scan the backing storage, so the same batch size must cost
/// essentially the same in a small ring and a ring with 64 times the slots.
@Test func fixedRingBatchOperationCostDoesNotFollowRingCapacity() {
  let clock = ContinuousClock()
  let batchCount = 16
  func cost(capacity: Int, rounds: Int) -> Double {
    let elements = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: capacity)
    elements.initialize(repeating: 0)
    let input = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: batchCount)
    input.initialize(repeating: 1)
    let output = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: batchCount)
    output.initialize(repeating: 0)
    defer {
      elements.deallocate()
      input.deallocate()
      output.deallocate()
    }
    guard let inputBase = input.baseAddress, let outputBase = output.baseAddress else {
      Issue.record("scale fixed-ring batch storage had no base")
      return .infinity
    }
    var ring = FixedRing(storage: elements)
    let source = UnsafeBufferPointer(start: inputBase, count: batchCount)
    let destination = UnsafeMutableBufferPointer(start: outputBase, count: batchCount)
    var best = Double.infinity
    for _ in 0..<5 {
      var sink: UInt64 = 0
      let elapsed = clock.measure {
        for _ in 0..<rounds {
          if ring.pushBatch(source) != batchCount
            || ring.popBatch(into: destination) != batchCount
          {
            Issue.record("scale fixed-ring batch operation failed")
            return
          }
          sink ^= outputBase[0]
        }
      }
      if sink == UInt64.max { Issue.record("unreachable benchmark sink") }
      best = min(best, nanoseconds(elapsed) / Double(rounds * batchCount * 2))
    }
    return best
  }

  let small = cost(capacity: 64, rounds: 10_000)
  let large = cost(capacity: 4_096, rounds: 1_000)
  print("fixed-ring batch operations: \(small) ns/element at 64 slots, \(large) ns/element at 4096 slots")
  #expect(large < small * 12 + 100)
}

/// A fixed-size SPSC batch copies the elements it moves and publishes one
/// cursor per batch. Neither cursor arithmetic nor slot lookup may scan the
/// ring backing, so the same batch size must cost essentially the same in a
/// small ring and a ring with 64 times the slot capacity.
@Test func spscBatchOperationCostDoesNotFollowRingCapacity() {
  let clock = ContinuousClock()
  let batchCount = 16
  func cost(capacity: Int, rounds: Int) -> Double {
    let controlStorage = UnsafeMutableRawBufferPointer.allocate(
      byteCount: KernelSPSCRing<UInt64>.controlBytes,
      alignment: KernelSPSCRing<UInt64>.controlAlignment)
    let elements = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: capacity)
    elements.initialize(repeating: 0)
    let input = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: batchCount)
    input.initialize(repeating: 1)
    let output = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: batchCount)
    output.initialize(repeating: 0)
    guard let control = KernelSPSCRing<UInt64>.initializeControl(controlStorage) else {
      controlStorage.deallocate()
      elements.deallocate()
      input.deallocate()
      output.deallocate()
      Issue.record("scale SPSC control refused")
      return .infinity
    }
    defer {
      KernelSPSCRing<UInt64>.deinitializeControl(control)
      controlStorage.deallocate()
      elements.deallocate()
      input.deallocate()
      output.deallocate()
    }
    guard let ring = KernelSPSCRing(storage: elements, control: control),
      let inputBase = input.baseAddress, let outputBase = output.baseAddress
    else {
      Issue.record("scale SPSC ring refused")
      return .infinity
    }
    let source = UnsafeBufferPointer(start: inputBase, count: batchCount)
    let destination = UnsafeMutableBufferPointer(start: outputBase, count: batchCount)
    var best = Double.infinity
    for _ in 0..<5 {
      var sink: UInt64 = 0
      let elapsed = clock.measure {
        for _ in 0..<rounds {
          if ring.produceBatch(source) != batchCount
            || ring.consumeBatch(into: destination) != batchCount
          {
            Issue.record("scale SPSC batch operation failed")
            return
          }
          sink ^= outputBase[0]
        }
      }
      if sink == UInt64.max { Issue.record("unreachable benchmark sink") }
      best = min(best, nanoseconds(elapsed) / Double(rounds * batchCount * 2))
    }
    return best
  }

  let small = cost(capacity: 64, rounds: 10_000)
  let large = cost(capacity: 4_096, rounds: 1_000)
  print("SPSC batch operations: \(small) ns/element at 64 slots, \(large) ns/element at 4096 slots")
  #expect(large < small * 12 + 100)
}

/// Context identity allocation must follow the fixed summary-tree height, not
/// scan the identity width. Both spaces are filled and their highest identity
/// is then repeatedly released, allocated, counted and released again: a flat
/// bitmap scan would cross every full leaf before reaching that hole, while
/// the summary tree descends directly to it. Population must stay exact in the
/// same constant-width evidence because `activeCount` reads the population
/// tree root rather than recounting live bits.
@Test func contextIDSpaceOperationCostDoesNotFollowIdentityWidth() {
  let clock = ContinuousClock()
  func cost(capacity: Int, rounds: Int) -> Double {
    let bits = UnsafeMutableBufferPointer<UInt64>.allocate(
      capacity: ContextIDSpace.bitWordCount(forCapacity: capacity))
    let summary = UnsafeMutableBufferPointer<UInt64>.allocate(
      capacity: ContextIDSpace.summaryWordCount(forCapacity: capacity))
    defer {
      bits.deallocate()
      summary.deallocate()
    }
    guard var space = ContextIDSpace(bits: bits, summary: summary, capacity: capacity) else {
      Issue.record("scale context identity space refused")
      return .infinity
    }
    while space.allocate() != nil {}
    let highest = UInt16(capacity - 1)
    guard space.release(highest) else {
      Issue.record("scale context identity setup release failed")
      return .infinity
    }
    var best = Double.infinity
    for _ in 0..<7 {
      var sink = 0
      let elapsed = clock.measure {
        for _ in 0..<rounds {
          guard let id = space.allocate(), id == highest else {
            Issue.record("scale context identity allocation failed")
            return
          }
          let active = space.activeCount
          guard space.release(id) else {
            Issue.record("scale context identity release failed")
            return
          }
          sink ^= active ^ Int(id)
        }
      }
      if sink == -1 { Issue.record("unreachable benchmark sink") }
      best = min(best, nanoseconds(elapsed) / Double(rounds * 3))
    }
    return best
  }

  let small = cost(capacity: 256, rounds: 20_000)
  let large = cost(capacity: 65_536, rounds: 2_000)
  print("context identity operations: \(small) ns at 256 identities, \(large) ns at 65536 identities")
  #expect(large < small * 8 + 150)
}

/// Draining teardown follows the live population, not detached spare slots
/// in the node pool. Each measurement keeps the same 64 live nodes while the
/// pool grows sixteen-fold, drains exactly those nodes into caller output and
/// reinserts them for the next round. A teardown implementation that scanned
/// the whole pool would scale with the spare capacity; the ordered evidence
/// transfer must not.
@Test func intrusiveDrainCostDoesNotFollowDetachedPoolCapacity() {
  let clock = ContinuousClock()
  let live = 64

  func singlyCost(capacity: Int, rounds: Int) -> Double {
    let storage = UnsafeMutableBufferPointer<ScaleSinglyRecord>.allocate(capacity: capacity)
    let output = UnsafeMutableBufferPointer<Int>.allocate(capacity: live)
    output.initialize(repeating: -1)
    defer {
      storage.deallocate()
      output.deallocate()
    }
    for index in storage.indices { storage[index] = ScaleSinglyRecord() }
    guard var list = IntrusiveList(nodes: storage) else {
      Issue.record("scale singly drain list refused")
      return .infinity
    }
    for index in 0..<live where !list.append(index) {
      Issue.record("scale singly drain insertion failed")
    }
    var best = Double.infinity
    for _ in 0..<5 {
      var sink = 0
      let elapsed = clock.measure {
        for _ in 0..<rounds {
          if unsafe list.drain(into: output) != live {
            Issue.record("scale singly drain count failed")
            return
          }
          for index in 0..<live where !list.append(index) {
            Issue.record("scale singly drain reinsertion failed")
            return
          }
          sink ^= list.count
        }
      }
      if sink == -1 { Issue.record("unreachable benchmark sink") }
      best = min(best, nanoseconds(elapsed) / Double(rounds * live * 2))
    }
    return best
  }

  func doublyCost(capacity: Int, rounds: Int) -> Double {
    let storage = UnsafeMutableBufferPointer<ScaleDoublyRecord>.allocate(capacity: capacity)
    let output = UnsafeMutableBufferPointer<Int>.allocate(capacity: live)
    output.initialize(repeating: -1)
    defer {
      storage.deallocate()
      output.deallocate()
    }
    for index in storage.indices { storage[index] = ScaleDoublyRecord() }
    guard var list = IntrusiveDoublyList(nodes: storage) else {
      Issue.record("scale doubly drain list refused")
      return .infinity
    }
    for index in 0..<live where !list.append(index) {
      Issue.record("scale doubly drain insertion failed")
    }
    var best = Double.infinity
    for _ in 0..<5 {
      var sink = 0
      let elapsed = clock.measure {
        for _ in 0..<rounds {
          if unsafe list.drain(into: output) != live {
            Issue.record("scale doubly drain count failed")
            return
          }
          for index in 0..<live where !list.append(index) {
            Issue.record("scale doubly drain reinsertion failed")
            return
          }
          sink ^= list.count
        }
      }
      if sink == -1 { Issue.record("unreachable benchmark sink") }
      best = min(best, nanoseconds(elapsed) / Double(rounds * live * 2))
    }
    return best
  }

  func treeCost(capacity: Int, rounds: Int) -> Double {
    let storage = UnsafeMutableBufferPointer<ScaleTreeRecord>.allocate(capacity: capacity)
    let output = UnsafeMutableBufferPointer<Int>.allocate(capacity: live)
    output.initialize(repeating: -1)
    defer {
      storage.deallocate()
      output.deallocate()
    }
    for index in storage.indices {
      storage[index] = ScaleTreeRecord(treeKey: UInt64(index * 4 + 1))
    }
    guard var tree = IntrusiveTree(nodes: storage) else {
      Issue.record("scale drain tree refused")
      return .infinity
    }
    for index in 0..<live where !tree.insert(index) {
      Issue.record("scale tree drain insertion failed")
    }
    var best = Double.infinity
    for _ in 0..<5 {
      var sink = 0
      let elapsed = clock.measure {
        for _ in 0..<rounds {
          if unsafe tree.drain(into: output) != live {
            Issue.record("scale tree drain count failed")
            return
          }
          for index in 0..<live where !tree.insert(index) {
            Issue.record("scale tree drain reinsertion failed")
            return
          }
          sink ^= tree.count
        }
      }
      if sink == -1 { Issue.record("unreachable benchmark sink") }
      best = min(best, nanoseconds(elapsed) / Double(rounds * live * 2))
    }
    return best
  }

  func heapCost(capacity: Int, rounds: Int) -> Double {
    let nodeStorage = UnsafeMutableBufferPointer<ScaleHeapRecord>.allocate(capacity: capacity)
    let positionStorage = UnsafeMutableBufferPointer<Int>.allocate(capacity: capacity)
    let output = UnsafeMutableBufferPointer<Int>.allocate(capacity: live)
    output.initialize(repeating: -1)
    defer {
      nodeStorage.deallocate()
      positionStorage.deallocate()
      output.deallocate()
    }
    var state = UInt64(capacity) &* 0x9e37_79b9
    for index in nodeStorage.indices {
      nodeStorage[index] = ScaleHeapRecord(heapPriority: scaleMixed(&state))
    }
    guard var heap = IntrusiveMinHeap(nodes: nodeStorage, positions: positionStorage) else {
      Issue.record("scale drain heap refused")
      return .infinity
    }
    for index in 0..<live where !heap.insert(index) {
      Issue.record("scale heap drain insertion failed")
    }
    var best = Double.infinity
    for _ in 0..<5 {
      var sink = 0
      let elapsed = clock.measure {
        for _ in 0..<rounds {
          if unsafe heap.drain(into: output) != live {
            Issue.record("scale heap drain count failed")
            return
          }
          for index in 0..<live where !heap.insert(index) {
            Issue.record("scale heap drain reinsertion failed")
            return
          }
          sink ^= heap.count
        }
      }
      if sink == -1 { Issue.record("unreachable benchmark sink") }
      best = min(best, nanoseconds(elapsed) / Double(rounds * live * 2))
    }
    return best
  }

  let singlySmall = singlyCost(capacity: 512, rounds: 2_000)
  let singlyLarge = singlyCost(capacity: 8_192, rounds: 500)
  let doublySmall = doublyCost(capacity: 512, rounds: 2_000)
  let doublyLarge = doublyCost(capacity: 8_192, rounds: 500)
  let treeSmall = treeCost(capacity: 512, rounds: 1_000)
  let treeLarge = treeCost(capacity: 8_192, rounds: 250)
  let heapSmall = heapCost(capacity: 512, rounds: 500)
  let heapLarge = heapCost(capacity: 8_192, rounds: 125)
  print("drain/reinsertion per node: singly \(singlySmall) ns at 512 slots, \(singlyLarge) ns at 8192; doubly \(doublySmall) ns at 512 slots, \(doublyLarge) ns at 8192; tree \(treeSmall) ns at 512 slots, \(treeLarge) ns at 8192; heap \(heapSmall) ns at 512 slots, \(heapLarge) ns at 8192")
  #expect(singlyLarge < singlySmall * 12 + 100)
  #expect(doublyLarge < doublySmall * 12 + 100)
  #expect(treeLarge < treeSmall * 12 + 100)
  #expect(heapLarge < heapSmall * 12 + 100)
}
