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
    #expect(tree.predecessor(of: minimum) == nil)
    #expect(tree.successor(of: maximum) == nil)
    #expect(tree.successor(of: -1) == nil)
    #expect(tree.predecessor(of: storage.count) == nil)
    let removedMinimum = tree.remove(minimum)
    #expect(removedMinimum)
    #expect(tree.successor(of: minimum) == nil)
    #expect(tree.predecessor(of: minimum) == nil)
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
  }
}
