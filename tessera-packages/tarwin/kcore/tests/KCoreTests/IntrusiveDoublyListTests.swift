import KCore
import Testing

private struct DoublyRecord: IntrusiveDoublyNode {
  var doublyLink = IntrusiveDoublyLink()
  var payload: UInt64
}

// Noncopyable kernel collections cannot be captured by the #expect macro;
// record expectations imperatively instead.
@Test func doublyListAppendsRemovesAndPopsAtBothEndsWithoutAllocation() {
  let storage = UnsafeMutableBufferPointer<DoublyRecord>.allocate(capacity: 4)
  defer { storage.deallocate() }
  for i in 0..<4 { storage[i] = DoublyRecord(payload: UInt64(i * 10)) }
  guard var list = IntrusiveDoublyList(nodes: storage) else {
    Issue.record("init")
    return
  }
  if !list.isEmpty { Issue.record("new list not empty") }
  if !list.validate() { Issue.record("empty invalid") }
  if !list.append(1) { Issue.record("append 1") }
  if !list.prepend(0) { Issue.record("prepend 0") }
  if !list.append(2) { Issue.record("append 2") }
  if !list.append(3) { Issue.record("append 3") }
  if list.count != 4 { Issue.record("count after insert") }
  if list.first != 0 || list.last != 3 { Issue.record("endpoints") }
  if list.next(after: 0) != 1 || list.next(after: 1) != 2 { Issue.record("next links") }
  if list.previous(before: 3) != 2 { Issue.record("previous link") }
  if !list.validate() { Issue.record("inserted invalid") }
  if list.append(2) { Issue.record("duplicate append accepted") }

  if !list.remove(1) { Issue.record("remove middle") }
  if list.count != 3 { Issue.record("count after remove") }
  if list.next(after: 0) != 2 || list.previous(before: 2) != 0 { Issue.record("remove links") }
  if !list.validate() { Issue.record("remove invalid") }
  if list.remove(1) { Issue.record("detached remove accepted") }
  if !list.append(1) { Issue.record("reappend") }
  if list.last != 1 { Issue.record("tail after reappend") }
  if !list.validate() { Issue.record("reappend invalid") }

  if list.popFirst() != 0 { Issue.record("pop first 0") }
  if list.popLast() != 1 { Issue.record("pop last 1") }
  if list.popFirst() != 2 { Issue.record("pop first 2") }
  if list.popLast() != 3 { Issue.record("pop last 3") }
  if list.popFirst() != nil { Issue.record("empty pop") }
  if !list.isEmpty { Issue.record("drained list not empty") }
  if !list.validate() { Issue.record("drained invalid") }
}

@Test func doublyListRejectsAttachedOrForeignNodesAndOutOfRangeIndices() {
  let storage = UnsafeMutableBufferPointer<DoublyRecord>.allocate(capacity: 2)
  defer { storage.deallocate() }
  storage[0] = DoublyRecord(payload: 1)
  storage[1] = DoublyRecord(payload: 2)
  guard var list = IntrusiveDoublyList(nodes: storage) else {
    Issue.record("init")
    return
  }
  if list.append(-1) { Issue.record("negative index accepted") }
  if list.append(2) { Issue.record("out-of-range index accepted") }
  if !list.append(0) { Issue.record("append valid") }
  if list.prepend(0) { Issue.record("attached prepend accepted") }
  if list.remove(9) { Issue.record("foreign remove accepted") }
  if !list.contains(0) { Issue.record("attached node missing") }
  if list.contains(1) { Issue.record("detached node present") }
  if list.next(after: 1) != nil { Issue.record("detached next") }
  if !list.validate() { Issue.record("final invalid") }

  // Once one node is attached, constructing another owner over the same pool
  // fails closed instead of creating two writers for the same links.
  if case .some = IntrusiveDoublyList(nodes: storage) { Issue.record("attached pool accepted") }
}

@Test func doublyListPositionalInsertionAndReorderingPreserveNeighbors() {
  let storage = UnsafeMutableBufferPointer<DoublyRecord>.allocate(capacity: 4)
  defer { storage.deallocate() }
  for i in 0..<4 { storage[i] = DoublyRecord(payload: UInt64(i)) }
  guard var list = IntrusiveDoublyList(nodes: storage) else {
    Issue.record("init")
    return
  }
  if !list.append(0) || !list.append(2) { Issue.record("initial append") }
  if !list.insert(1, after: 0) { Issue.record("insert after head") }
  if !list.insert(3, before: 2) { Issue.record("insert before tail") }
  if list.count != 4 || list.next(after: 0) != 1 || list.next(after: 1) != 3
    || list.previous(before: 2) != 3 || !list.validate()
  {
    Issue.record("positional insertion order")
  }
  if list.insert(1, after: 0) || list.insert(9, after: 0) || list.insert(-1, before: 0) {
    Issue.record("invalid positional insertion accepted")
  }
  if !list.moveToFront(2) { Issue.record("move to front") }
  if list.first != 2 || list.next(after: 2) != 0 || !list.validate() {
    Issue.record("front order")
  }
  if !list.moveToBack(0) { Issue.record("move to back") }
  if list.last != 0 || list.previous(before: 0) != 3 || list.count != 4 || !list.validate() {
    Issue.record("back order")
  }
  if list.moveToFront(9) || list.moveToBack(-1) { Issue.record("foreign move accepted") }
  if !list.remove(3) || !list.remove(0) { Issue.record("detached-anchor fixture removal") }
  let countBeforeRefusals = list.count
  if list.insert(0, after: 3) || list.insert(0, before: 3) {
    Issue.record("detached anchor accepted")
  }
  if list.count != countBeforeRefusals || !list.validate() {
    Issue.record("refused positional insertion mutated the list")
  }
}

/// Positional insertion and reordering are ownership operations, not merely
/// endpoint operations. Compare random operation sequences with a plain array
/// model whose elements are the same pool indices; every refused operation
/// must leave both representations untouched.
@Test func doublyListPositionalOperationsMatchArrayModelUnderChurn() {
  let capacity = 32
  let storage = UnsafeMutableBufferPointer<DoublyRecord>.allocate(capacity: capacity)
  defer { storage.deallocate() }
  for i in 0..<capacity { storage[i] = DoublyRecord(payload: UInt64(i)) }
  guard var list = IntrusiveDoublyList(nodes: storage) else {
    Issue.record("init")
    return
  }

  var active = [Bool](repeating: false, count: capacity)
  var model: [Int] = []
  var state: UInt64 = 0x9e37_79b9_7f4a_7c15
  func random() -> UInt64 {
    state ^= state << 13
    state ^= state >> 7
    state ^= state << 17
    return state
  }
  func randomIndex() -> Int { Int(random() % UInt64(capacity)) }
  func randomActive() -> Int? {
    guard !model.isEmpty else { return nil }
    return model[Int(random() % UInt64(model.count))]
  }

  for step in 0..<2_500 {
    switch random() % 8 {
    case 0:
      let index = randomIndex()
      let expected = !active[index]
      if list.append(index) != expected { Issue.record("append mismatch at \(step)") }
      if expected {
        active[index] = true
        model.append(index)
      }
    case 1:
      let index = randomIndex()
      let expected = !active[index]
      if list.prepend(index) != expected { Issue.record("prepend mismatch at \(step)") }
      if expected {
        active[index] = true
        model.insert(index, at: 0)
      }
    case 2, 3:
      let index = randomIndex()
      guard let anchor = randomActive(), index != anchor, !active[index] else { continue }
      let after = random() % 2 == 0
      let inserted =
        after ? list.insert(index, after: anchor) : list.insert(index, before: anchor)
      if !inserted { Issue.record("positional insertion refused at \(step)") }
      active[index] = true
      if let position = model.firstIndex(of: anchor) {
        model.insert(index, at: after ? position + 1 : position)
      } else {
        Issue.record("model anchor missing")
      }
    case 4:
      guard let index = randomActive() else { continue }
      if !list.moveToFront(index) { Issue.record("move-to-front refused at \(step)") }
      if let position = model.firstIndex(of: index) {
        model.remove(at: position)
        model.insert(index, at: 0)
      }
    case 5:
      guard let index = randomActive() else { continue }
      if !list.moveToBack(index) { Issue.record("move-to-back refused at \(step)") }
      if let position = model.firstIndex(of: index) {
        model.remove(at: position)
        model.append(index)
      }
    case 6:
      guard let index = randomActive() else { continue }
      if !list.remove(index) { Issue.record("remove refused at \(step)") }
      active[index] = false
      if let position = model.firstIndex(of: index) { model.remove(at: position) }
    default:
      if random() % 2 == 0 {
        if let popped = list.popFirst() {
          if model.isEmpty || model.first != popped {
            Issue.record("pop-first identity at \(step)")
          } else {
            active[popped] = false
            model.removeFirst()
          }
        } else if !model.isEmpty {
          Issue.record("pop-first empty while model nonempty")
        }
      } else {
        if let popped = list.popLast() {
          if model.isEmpty || model.last != popped {
            Issue.record("pop-last identity at \(step)")
          } else {
            active[popped] = false
            model.removeLast()
          }
        } else if !model.isEmpty {
          Issue.record("pop-last empty while model nonempty")
        }
      }
    }

    if list.count != model.count { Issue.record("count mismatch at \(step)") }
    if !list.validate() { Issue.record("invalid after mutation at \(step)") }
    if step % 37 == 0 {
      var walked: [Int] = []
      var cursor = list.first
      while let index = cursor {
        walked.append(index)
        cursor = list.next(after: index)
      }
      if walked != model { Issue.record("order mismatch at \(step): \(walked) != \(model)") }
      if !list.validate() { Issue.record("validation failure at \(step)") }
    }
  }
}

/// Draining transfers exact live ownership in list order. A short output is
/// refused before mutation, entries beyond the returned population are never
/// written, and every drained index is immediately reusable detached storage.
@Test func doublyListDrainTransfersExactLiveOwnershipInOrder() {
  let storage = UnsafeMutableBufferPointer<DoublyRecord>.allocate(capacity: 6)
  defer { storage.deallocate() }
  for index in storage.indices { storage[index] = DoublyRecord(payload: UInt64(index * 23)) }
  guard var list = IntrusiveDoublyList(nodes: storage) else {
    Issue.record("drain init")
    return
  }
  for index in [4, 1, 5] where !list.append(index) {
    Issue.record("drain fixture append \(index)")
  }
  if !list.insert(0, before: 4) || !list.insert(3, after: 1) {
    Issue.record("drain fixture anchored insertion")
  }
  let expected = [0, 4, 1, 3, 5]

  var shortOutput = [Int](repeating: -1, count: expected.count - 1)
  let shortResult = shortOutput.withUnsafeMutableBufferPointer { buffer in
    unsafe list.drain(into: buffer)
  }
  let shortRefused = shortResult == nil
  let shortShape = list.count == expected.count && list.first == expected.first
    && list.last == expected.last && list.validate()
  #expect(shortRefused)
  #expect(shortShape)

  var output = [Int](repeating: -1, count: storage.count)
  let drained = output.withUnsafeMutableBufferPointer { buffer in
    unsafe list.drain(into: buffer)
  }
  let exactOutput = Array(output.prefix(drained ?? 0)) == expected
  let emptyShape = list.isEmpty && list.count == 0 && list.first == nil && list.last == nil
    && list.validate()
  #expect(drained == expected.count)
  #expect(exactOutput)
  #expect(emptyShape)
  for position in expected.count..<output.count where output[position] != -1 {
    Issue.record("drain wrote past its returned population")
  }
  for index in expected where list.contains(index) {
    Issue.record("drained node \(index) remains attached")
  }
  for index in expected where !list.append(index) {
    Issue.record("drained node \(index) was not reusable")
  }
  let reusableShape = list.count == expected.count && list.validate()
  #expect(reusableShape)

  list.removeAll()
  let removeAllShape = list.isEmpty && list.count == 0 && list.validate()
  #expect(removeAllShape)
  for index in expected where list.contains(index) {
    Issue.record("removeAll left node \(index) attached")
  }
  var emptyOutput: [Int] = []
  let emptyDrain = emptyOutput.withUnsafeMutableBufferPointer { buffer in
    unsafe list.drain(into: buffer)
  }
  #expect(emptyDrain == 0)
}
