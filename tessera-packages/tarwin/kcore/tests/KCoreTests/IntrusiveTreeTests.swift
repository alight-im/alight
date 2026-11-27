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
