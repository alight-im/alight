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
