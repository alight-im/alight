import KCore
import Testing

private struct TreeRecord: IntrusiveTreeNode {
  var treeLink = IntrusiveTreeLink()
  var treeKey: UInt64
  var payload: UInt64
}

@Test func intrusiveAVLFindsBalancesAndRemoves() {
  for count in 1...20 {
    var nodes = (0..<count).map { TreeRecord(treeKey: UInt64($0), payload: UInt64($0 * 31)) }
    nodes.withUnsafeMutableBufferPointer { storage in
      guard var tree = IntrusiveTree(nodes: storage) else { Issue.record(); return }
      for index in storage.indices {
        let inserted = tree.insert(index)
        let valid = tree.validate()
        #expect(inserted)
        #expect(valid)
      }
      let minimum = tree.minimum()
      let maximum = tree.maximum()
      #expect(minimum == 0)
      #expect(maximum == count - 1)
      for index in storage.indices {
        let duplicate = tree.insert(index)
        let found = tree.find(UInt64(index))
        #expect(found == index)
        #expect(!duplicate)
      }
      let insertedValid = tree.validate()
      #expect(insertedValid)
      var removal: [Int] = []
      for index in stride(from: 0, to: count, by: 2) { removal.append(index) }
      for index in stride(from: 1, to: count, by: 2) { removal.append(index) }
      var removed = Set<Int>()
      for index in removal {
        let didRemove = tree.remove(index)
        removed.insert(index)
        let valid = tree.validate()
        #expect(didRemove)
        #expect(valid)
        let removedLookup = tree.find(UInt64(index))
        #expect(removedLookup == nil)
        for other in 0..<count where !removed.contains(other) {
          let otherLookup = tree.find(UInt64(other))
          #expect(otherLookup == other)
        }
      }
      #expect(removed.count == count)
      let emptyAtEnd = tree.isEmpty
      #expect(emptyAtEnd)
    }
  }
}

@Test func intrusiveTreeSuccessorAndPredecessorTraverseInKeyOrder() {
  let keys: [UInt64] = [50, 20, 70, 10, 30, 60, 80, 25]
  var nodes = keys.enumerated().map { TreeRecord(treeKey: $0.element, payload: UInt64($0.offset)) }
  nodes.withUnsafeMutableBufferPointer { storage in
    guard var tree = IntrusiveTree(nodes: storage) else { Issue.record(); return }
    for index in storage.indices {
      let inserted = tree.insert(index)
      #expect(inserted)
    }

    var forward: [UInt64] = []
    var cursor = tree.minimum()
    while let index = cursor {
      forward.append(storage[index].treeKey)
      cursor = tree.successor(of: index)
    }
    #expect(forward == keys.sorted())

    var backward: [UInt64] = []
    cursor = tree.maximum()
    while let index = cursor {
      backward.append(storage[index].treeKey)
      cursor = tree.predecessor(of: index)
    }
    #expect(backward == Array(keys.sorted().reversed()))

    guard let minimum = tree.minimum(), let maximum = tree.maximum() else { Issue.record(); return }
    if tree.predecessor(of: minimum) != nil { Issue.record("minimum predecessor") }
    if tree.successor(of: maximum) != nil { Issue.record("maximum successor") }
    if tree.successor(of: -1) != nil { Issue.record("negative successor") }
    if tree.predecessor(of: storage.count) != nil { Issue.record("oversized predecessor") }
    let removedMinimum = tree.remove(minimum)
    #expect(removedMinimum)
    if tree.successor(of: minimum) != nil { Issue.record("detached successor") }
    if tree.predecessor(of: minimum) != nil { Issue.record("detached predecessor") }
  }
}

@Test func intrusiveTreeRejectsDuplicatesAndForeignIndices() {
  var nodes = [TreeRecord(treeKey: 10, payload: 1), TreeRecord(treeKey: 10, payload: 2)]
  nodes.withUnsafeMutableBufferPointer { storage in
    guard var tree = IntrusiveTree(nodes: storage) else { Issue.record(); return }
    let inserted = tree.insert(0)
    let duplicate = tree.insert(1)
    let negative = tree.insert(-1)
    let oversized = tree.insert(storage.count)
    #expect(inserted)
    #expect(!duplicate)
    let foundTen = tree.find(10)
    #expect(foundTen == 0)
    #expect(!negative)
    #expect(!oversized)
    let removed = tree.remove(0)
    let reinserted = tree.insert(1)
    let valid = tree.validate()
    #expect(removed)
    #expect(reinserted)
    #expect(valid)
  }
}

@Test func intrusiveAVLSurvivesHostileRandomOperations() {
  var nodes = (0..<96).map {
    TreeRecord(treeKey: UInt64(($0 * 37) % 67) << 32, payload: UInt64($0))
  }
  nodes.withUnsafeMutableBufferPointer { storage in
    guard var tree = IntrusiveTree(nodes: storage) else { Issue.record(); return }
    var present = Set<Int>()
    var ownerByKey: [UInt64: Int] = [:]
    var state = UInt64(0x9e37_79b9_7f4a_7c15)
    for step in 0..<2_000 {
      state ^= state << 13
      state ^= state >> 7
      state ^= state << 17
      let index = Int(state % UInt64(storage.count))
      let key = storage[index].treeKey
      if (state >> 8) & 1 == 0 {
        let expected = !present.contains(index) && ownerByKey[key] == nil
        let inserted = tree.insert(index)
        #expect(inserted == expected, "insert step \(step) index \(index)")
        if expected {
          present.insert(index)
          ownerByKey[key] = index
        }
      } else {
        let expected = present.contains(index)
        let removed = tree.remove(index)
        #expect(removed == expected, "remove step \(step) index \(index)")
        if expected {
          present.remove(index)
          ownerByKey[key] = nil
        }
      }
      let valid = tree.validate()
      #expect(valid, "validate step \(step)")
      if step % 199 == 0 {
        for (key, owner) in ownerByKey {
          let found = tree.find(key)
          #expect(found == owner, "find step \(step) key \(key)")
        }
      }
    }
    for index in present.sorted().reversed() {
      let drained = tree.remove(index)
      #expect(drained, "drain index \(index)")
      let valid = tree.validate()
      #expect(valid, "validate drain index \(index)")
    }
    let empty = tree.isEmpty
    #expect(empty)
    if tree.count != 0 { Issue.record("count after drain") }
  }
}

@Test func intrusiveTreePopulationEvidenceTracksPinnedCapacity() {
  var nodes = [TreeRecord(treeKey: 30, payload: 0), TreeRecord(treeKey: 10, payload: 1)]
  nodes.withUnsafeMutableBufferPointer { storage in
    guard var tree = IntrusiveTree(nodes: storage) else { Issue.record(); return }
    if tree.capacity != storage.count { Issue.record("capacity is not the pinned pool width") }
    if !tree.isEmpty || tree.isFull { Issue.record("empty population evidence") }
    if tree.lowerBound(of: 0) != nil || tree.upperBound(of: UInt64.max) != nil
      || tree.floor(of: UInt64.max) != nil
    {
      Issue.record("empty boundary query found a node")
    }
    if !tree.insert(0) { Issue.record("first insertion") }
    if tree.count != 1 || tree.isEmpty || tree.isFull { Issue.record("partial population evidence") }
    if !tree.insert(1) { Issue.record("final insertion") }
    if tree.count != storage.count || !tree.isFull { Issue.record("full population evidence") }
    if !tree.remove(0) { Issue.record("population removal") }
    if tree.count != 1 || tree.isFull { Issue.record("post-removal population evidence") }
    if !tree.validate() { Issue.record("population validation") }
  }
}

@Test func intrusiveTreeBoundaryQueriesUseExactKeyOrder() {
  let keys: [UInt64] = [80, 20, 60, 40]
  var nodes = keys.enumerated().map { TreeRecord(treeKey: $0.element, payload: UInt64($0.offset)) }
  nodes.withUnsafeMutableBufferPointer { storage in
    guard var tree = IntrusiveTree(nodes: storage) else { Issue.record(); return }
    for index in storage.indices {
      let inserted = tree.insert(index)
      #expect(inserted)
    }
    if tree.count != keys.count { Issue.record("boundary fixture count") }
    func key(_ index: Int?) -> UInt64? {
      guard let index else { return nil }
      return storage[index].treeKey
    }
    if key(tree.lowerBound(of: 0)) != 20 { Issue.record("lower bound 0") }
    if key(tree.lowerBound(of: 20)) != 20 { Issue.record("lower bound exact") }
    if key(tree.lowerBound(of: 21)) != 40 { Issue.record("lower bound gap") }
    if tree.lowerBound(of: 81) != nil { Issue.record("lower bound past end") }
    if key(tree.upperBound(of: 0)) != 20 { Issue.record("upper bound 0") }
    if key(tree.upperBound(of: 20)) != 40 { Issue.record("upper bound exact") }
    if key(tree.upperBound(of: 79)) != 80 { Issue.record("upper bound gap") }
    if tree.upperBound(of: 80) != nil { Issue.record("upper bound past end") }
    if tree.floor(of: 19) != nil { Issue.record("floor before start") }
    if key(tree.floor(of: 20)) != 20 { Issue.record("floor exact") }
    if key(tree.floor(of: 79)) != 60 { Issue.record("floor gap") }
    if key(tree.floor(of: UInt64.max)) != 80 { Issue.record("floor maximum") }
  }
}

/// Boundary selection is the part of an ordered tree a sorted exact-match
/// search cannot replace. Under random insertion and removal, compare every
/// lower bound, strict upper bound and floor answer with a sorted-array
/// reference over the live key set, including queries between keys and at the
/// integer edges.
@Test func intrusiveTreeBoundaryQueriesMatchSortedReferenceUnderChurn() {
  let capacity = 192
  var nodes = (0..<capacity).map {
    TreeRecord(treeKey: UInt64($0 * 8), payload: UInt64($0))
  }
  nodes.withUnsafeMutableBufferPointer { storage in
    guard var tree = IntrusiveTree(nodes: storage) else { Issue.record(); return }
    var active = [Bool](repeating: false, count: capacity)
    var liveCount = 0
    var state: UInt64 = 0x243f_6a88_85a3_08d3
    func random() -> UInt64 {
      state ^= state << 13
      state ^= state >> 7
      state ^= state << 17
      return state
    }
    func sortedKeys() -> [UInt64] {
      var keys: [UInt64] = []
      for index in 0..<capacity where active[index] { keys.append(storage[index].treeKey) }
      return keys.sorted()
    }
    func answerKey(_ index: Int?) -> UInt64? {
      guard let index else { return nil }
      return storage[index].treeKey
    }

    for step in 0..<4_000 {
      let index = Int(random() % UInt64(capacity))
      if random() & 1 == 0 {
        let expected = !active[index]
        if tree.insert(index) != expected { Issue.record("insert mismatch at \(step)") }
        if expected {
          active[index] = true
          liveCount += 1
        }
      } else {
        let expected = active[index]
        if tree.remove(index) != expected { Issue.record("remove mismatch at \(step)") }
        if expected {
          active[index] = false
          liveCount -= 1
        }
      }
      if tree.count != liveCount { Issue.record("count mismatch at \(step)") }

      if step % 17 == 0 {
        let keys = sortedKeys()
        let probe: UInt64
        switch step % 5 {
        case 0: probe = 0
        case 1: probe = UInt64.max
        default: probe = random() % UInt64(capacity * 8 + 16)
        }
        let expectedLower = keys.first { $0 >= probe }
        let expectedUpper = keys.first { $0 > probe }
        let expectedFloor = keys.last { $0 <= probe }
        if answerKey(tree.lowerBound(of: probe)) != expectedLower {
          Issue.record("lower bound mismatch at \(step) probe \(probe)")
        }
        if answerKey(tree.upperBound(of: probe)) != expectedUpper {
          Issue.record("upper bound mismatch at \(step) probe \(probe)")
        }
        if answerKey(tree.floor(of: probe)) != expectedFloor {
          Issue.record("floor mismatch at \(step) probe \(probe)")
        }
      }
      if step % 211 == 0, !tree.validate() { Issue.record("invalid tree at \(step)") }
    }
    if !tree.validate() { Issue.record("final invalid") }
  }
}

/// Draining transfers exact live ownership in ascending key order. A short
/// output is refused before mutation, entries beyond the returned population
/// are never written, and every drained index is immediately reusable
/// detached storage.
@Test func intrusiveTreeDrainTransfersExactLiveOwnershipInAscendingKeyOrder() {
  let storage = UnsafeMutableBufferPointer<TreeRecord>.allocate(capacity: 7)
  defer { storage.deallocate() }
  let keys: [UInt64] = [50, 20, 70, 10, 30, 60, 80]
  for index in storage.indices {
    storage[index] = TreeRecord(treeKey: keys[index], payload: UInt64(index * 29))
  }
  guard var tree = IntrusiveTree(nodes: storage) else {
    Issue.record("drain init")
    return
  }
  let attached = [0, 1, 2, 3, 4, 6]
  for index in [2, 0, 4, 1, 6, 3] where !tree.insert(index) {
    Issue.record("drain fixture insert \(index)")
  }
  let expected = [3, 1, 4, 0, 2, 6]

  var shortOutput = [Int](repeating: -1, count: attached.count - 1)
  let shortResult = shortOutput.withUnsafeMutableBufferPointer { buffer in
    unsafe tree.drain(into: buffer)
  }
  let shortRefused = shortResult == nil
  let shortShape = tree.count == attached.count && tree.validate()
  #expect(shortRefused)
  #expect(shortShape)

  var output = [Int](repeating: -1, count: storage.count)
  let drained = output.withUnsafeMutableBufferPointer { buffer in
    unsafe tree.drain(into: buffer)
  }
  let exactOutput = Array(output.prefix(drained ?? 0)) == expected
  let emptyShape = tree.isEmpty && tree.count == 0 && tree.validate()
  #expect(drained == attached.count)
  #expect(exactOutput)
  #expect(emptyShape)

  let expectedKeys: [UInt64] = [10, 20, 30, 50, 70, 80]
  for position in 0..<(drained ?? 0) {
    let index = output[position]
    if keys[index] != expectedKeys[position] {
      Issue.record("drain key order mismatch at \(position)")
    }
    if tree.find(keys[index]) != nil { Issue.record("drained node \(index) remains reachable") }
  }
  for position in attached.count..<output.count where output[position] != -1 {
    Issue.record("drain wrote past its returned population")
  }

  for index in attached where !tree.insert(index) {
    Issue.record("drained node \(index) was not reusable")
  }
  let reusableShape = tree.count == attached.count && tree.validate()
  #expect(reusableShape)

  tree.removeAll()
  let removeAllShape = tree.isEmpty && tree.count == 0 && tree.validate()
  #expect(removeAllShape)
  for index in attached where tree.find(keys[index]) != nil {
    Issue.record("removeAll left node \(index) reachable")
  }
  var emptyOutput: [Int] = []
  let emptyDrain = emptyOutput.withUnsafeMutableBufferPointer { buffer in
    unsafe tree.drain(into: buffer)
  }
  #expect(emptyDrain == 0)
}
