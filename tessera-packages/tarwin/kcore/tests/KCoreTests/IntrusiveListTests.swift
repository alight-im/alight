import KCore
import Testing

private struct Record: IntrusiveNode {
  var listLink = IntrusiveLink()
  var payload: Int
}

@Test func listRejectsInvalidOrLinkedIndicesAndPreservesPayloads() {
  var nodes = (0..<5).map { Record(payload: $0 * 17) }
  nodes.withUnsafeMutableBufferPointer { storage in
    guard var list = IntrusiveList(nodes: storage) else { Issue.record(); return }
    for i in [-1, storage.count, Int.max] {
      let inserted = list.prepend(i)
      #expect(!inserted)
    }
    for i in [2, 4, 0] {
      let inserted = list.prepend(i)
      #expect(inserted)
    }
    for i in [0, 4, 2] {
      let duplicate = list.prepend(i)
      #expect(!duplicate)
    }
    let refused = IntrusiveList(nodes: storage) == nil
    #expect(refused)
    #expect(list.count == 3 && list.first == 0 && list.last == 2)
    var popped = list.popFirst()
    #expect(popped == 0)
    let inserted = list.prepend(0)
    #expect(inserted)
    for i in [0, 4, 2] {
      #expect(list.first == i)
      popped = list.popFirst()
      #expect(popped == i)
    }
    popped = list.popFirst()
    #expect(popped == nil && list.first == nil && list.last == nil && list.count == 0)
    for i in storage.indices { #expect(storage[i].payload == i * 17) }
    let reusable = IntrusiveList(nodes: storage) != nil
    #expect(reusable)
  }
}

// Noncopyable kernel collections cannot be captured by the #expect macro;
// record detailed invariant failures imperatively instead.
@Test func singlyListFifoAnchorsNeighboursAndRotationAreExact() {
  let storage = UnsafeMutableBufferPointer<Record>.allocate(capacity: 5)
  defer { storage.deallocate() }
  for index in 0..<5 { storage[index] = Record(payload: index * 11) }
  guard var list = IntrusiveList(nodes: storage) else {
    Issue.record("init")
    return
  }

  if !list.append(2) || !list.append(4) || !list.prepend(0) {
    Issue.record("initial endpoint insertion")
  }
  if list.first != 0 || list.next(after: 0) != 2 || list.next(after: 2) != 4
    || list.last != 4 || list.count != 3 || !list.validate()
  {
    Issue.record("initial order or population")
  }
  if !list.insert(1, after: 0) || !list.insert(3, after: 4) {
    Issue.record("anchored insertion")
  }
  if list.next(after: 0) != 1 || list.next(after: 1) != 2 || list.next(after: 4) != 3
    || list.last != 3 || list.count != 5 || !list.validate()
  {
    Issue.record("anchored order")
  }
  if list.next(after: 3) != nil || list.next(after: 9) != nil {
    Issue.record("next boundary")
  }

  if list.removeAfter(0) != 1 || list.count != 4 || list.next(after: 0) != 2 {
    Issue.record("remove after head")
  }
  if list.removeAfter(4) != 3 || list.last != 4 || list.count != 3 || !list.validate() {
    Issue.record("remove after tail predecessor")
  }
  if list.removeAfter(4) != nil { Issue.record("tail successor removal") }
  if !list.append(1) || !list.append(3) { Issue.record("repopulate") }

  // The order is now 0, 2, 4, 1, 3. Rotation moves only the head to the tail.
  if !list.moveFirstToBack() || list.first != 2 || list.last != 0
    || list.next(after: 3) != 0 || list.next(after: 0) != nil || !list.validate()
  {
    Issue.record("first rotation")
  }
  if !list.moveFirstToBack() || list.first != 4 || list.last != 2 || list.count != 5 {
    Issue.record("second rotation")
  }

  if list.popFirst() != 4 || list.first != 1 || list.count != 4 || !list.validate() {
    Issue.record("pop after rotation")
  }
  if !list.removeByScanning(3) || list.contains(3) || list.count != 3 || !list.validate() {
    Issue.record("scanning removal")
  }
  if list.removeByScanning(3) { Issue.record("detached scanning removal accepted") }
  list.removeAll()
  if !list.isEmpty || list.first != nil || list.last != nil || list.count != 0 || !list.validate() {
    Issue.record("removeAll empty state")
  }
  for index in 0..<5 where list.contains(index) { Issue.record("removeAll left member") }
}

@Test func singlyListRefusalsLeaveOrderAndPopulationUnchanged() {
  let storage = UnsafeMutableBufferPointer<Record>.allocate(capacity: 3)
  defer { storage.deallocate() }
  for index in 0..<3 { storage[index] = Record(payload: index) }
  guard var list = IntrusiveList(nodes: storage) else {
    Issue.record("init")
    return
  }
  if !list.append(0) || !list.append(1) { Issue.record("fixture append") }
  let count = list.count
  let first = list.first
  let second = list.next(after: 0)
  let last = list.last

  if list.append(0) || list.prepend(1) || list.insert(0, after: 0)
    || list.insert(2, after: 9) || list.insert(-1, after: 0)
    || list.removeAfter(9) != nil || list.removeByScanning(2)
  {
    Issue.record("invalid operation accepted")
  }
  if list.count != count || list.first != first || list.next(after: 0) != second
    || list.last != last || !list.validate()
  {
    Issue.record("refusal mutated list")
  }
  if case .some = IntrusiveList(nodes: storage) { Issue.record("attached pool accepted") }
}

/// Positional and rotation operations are link-local ownership operations.
/// Compare a randomized sequence with a plain array model of the same pool
/// indices; every operation must preserve order, endpoints, membership and
/// payload ownership exactly.
@Test func singlyListOperationsMatchArrayModelUnderChurn() {
  let capacity = 32
  let storage = UnsafeMutableBufferPointer<Record>.allocate(capacity: capacity)
  defer { storage.deallocate() }
  for index in 0..<capacity { storage[index] = Record(payload: index) }
  guard var list = IntrusiveList(nodes: storage) else {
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
  func randomActivePosition() -> Int? {
    guard !model.isEmpty else { return nil }
    return Int(random() % UInt64(model.count))
  }

  for step in 0..<3_000 {
    switch random() % 8 {
    case 0:
      let index = randomIndex()
      if !active[index] {
        if !list.append(index) { Issue.record("append refused at \(step)") }
        active[index] = true
        model.append(index)
      } else if list.append(index) {
        Issue.record("duplicate append accepted at \(step)")
      }
    case 1:
      let index = randomIndex()
      if !active[index] {
        if !list.prepend(index) { Issue.record("prepend refused at \(step)") }
        active[index] = true
        model.insert(index, at: 0)
      } else if list.prepend(index) {
        Issue.record("duplicate prepend accepted at \(step)")
      }
    case 2, 3:
      let index = randomIndex()
      guard let position = randomActivePosition(), !active[index] else { continue }
      let anchor = model[position]
      if !list.insert(index, after: anchor) { Issue.record("insert refused at \(step)") }
      active[index] = true
      model.insert(index, at: position + 1)
    case 4:
      guard let position = randomActivePosition(), position + 1 < model.count else { continue }
      let anchor = model[position]
      let victim = model[position + 1]
      if list.removeAfter(anchor) != victim { Issue.record("removeAfter mismatch at \(step)") }
      active[victim] = false
      model.remove(at: position + 1)
    case 5:
      if model.isEmpty {
        if list.popFirst() != nil { Issue.record("empty pop at \(step)") }
      } else if let popped = list.popFirst() {
        if popped != model.first { Issue.record("pop identity at \(step)") }
        active[popped] = false
        model.removeFirst()
      } else {
        Issue.record("pop refused at \(step)")
      }
    case 6:
      if model.count > 1 {
        guard let first = model.first else { continue }
        if !list.moveFirstToBack() { Issue.record("rotation refused at \(step)") }
        model.removeFirst()
        model.append(first)
      } else if list.moveFirstToBack(), model.count < 2 {
        Issue.record("short rotation accepted at \(step)")
      }
    default:
      guard let position = randomActivePosition() else { continue }
      let victim = model[position]
      if !list.removeByScanning(victim) { Issue.record("scanning removal refused at \(step)") }
      active[victim] = false
      model.remove(at: position)
    }

    if list.count != model.count || !list.validate() {
      Issue.record("population or invariant mismatch at \(step)")
    }
    if step % 41 == 0 {
      var walked: [Int] = []
      var cursor = list.first
      while let index = cursor {
        walked.append(index)
        cursor = list.next(after: index)
      }
      if walked != model || list.first != model.first || list.last != model.last {
        Issue.record("order mismatch at \(step): \(walked) != \(model)")
      }
    }
  }
}

/// Draining transfers exact live ownership in list order. A short output is
/// refused before mutation, entries beyond the returned population are never
/// written, and every drained index is immediately reusable detached storage.
@Test func singlyListDrainTransfersExactLiveOwnershipInOrder() {
  let storage = UnsafeMutableBufferPointer<Record>.allocate(capacity: 6)
  defer { storage.deallocate() }
  for index in storage.indices { storage[index] = Record(payload: index * 19) }
  guard var list = IntrusiveList(nodes: storage) else {
    Issue.record("drain init")
    return
  }
  for index in [3, 0, 5] where !list.append(index) {
    Issue.record("drain fixture append \(index)")
  }
  if !list.insert(2, after: 0) { Issue.record("drain fixture insert") }
  let expected = [3, 0, 2, 5]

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
  var emptyOutput: [Int] = []
  let emptyDrain = emptyOutput.withUnsafeMutableBufferPointer { buffer in
    unsafe list.drain(into: buffer)
  }
  #expect(emptyDrain == 0)
}
