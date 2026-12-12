import KCore
import Testing

private struct HeapRecord: IntrusiveHeapNode {
  var heapLink = IntrusiveHeapLink()
  var heapPriority: UInt64
}

private func makeHeapRecords(
  _ storage: UnsafeMutableBufferPointer<HeapRecord>, priorities: [UInt64]? = nil
) {
  for index in storage.indices {
    storage[index] = HeapRecord(
      heapPriority: priorities?[index] ?? UInt64((index * 37 + 11) & 0xff))
  }
}

@Test func intrusiveMinHeapInsertsPopsDuplicatesAndRejectsInvalidInput() {
  let nodeStorage = UnsafeMutableBufferPointer<HeapRecord>.allocate(capacity: 5)
  let positionStorage = UnsafeMutableBufferPointer<Int>.allocate(capacity: 5)
  defer {
    nodeStorage.deallocate()
    positionStorage.deallocate()
  }
  makeHeapRecords(nodeStorage, priorities: [50, 10, 30, 10, 20])

  guard var heap = IntrusiveMinHeap(nodes: nodeStorage, positions: positionStorage) else {
    Issue.record("valid heap rejected")
    return
  }
  if !heap.isEmpty || heap.count != 0 || heap.capacity != 5 || heap.minimum() != nil {
    Issue.record("initial shape")
  }
  for index in [0, 1, 2, 3, 4] where !heap.insert(index) {
    Issue.record("insert \(index)")
  }
  if !heap.isFull || heap.count != 5 || !heap.validate() { Issue.record("full count or shape") }
  guard let minimum = heap.minimum(), nodeStorage[minimum].heapPriority == 10 else {
    Issue.record("minimum priority")
    return
  }
  if heap.insert(5) || heap.insert(-1) || heap.insert(minimum) {
    Issue.record("invalid or attached insert accepted")
  }

  var previous: UInt64 = 0
  var popped = 0
  while let index = heap.popMinimum() {
    let priority = nodeStorage[index].heapPriority
    if popped != 0, priority < previous { Issue.record("pop order regressed") }
    previous = priority
    popped += 1
    if heap.contains(index) { Issue.record("popped node remains attached") }
  }
  if popped != 5 || !heap.isEmpty || heap.minimum() != nil || !heap.validate() {
    Issue.record("pop count or final shape")
  }
}

@Test func intrusiveMinHeapRejectsWrongStorageAndForeignOwnership() {
  let nodeStorage = UnsafeMutableBufferPointer<HeapRecord>.allocate(capacity: 2)
  let shortPositions = UnsafeMutableBufferPointer<Int>.allocate(capacity: 1)
  defer {
    nodeStorage.deallocate()
    shortPositions.deallocate()
  }
  makeHeapRecords(nodeStorage)
  if case .some = IntrusiveMinHeap(nodes: nodeStorage, positions: shortPositions) {
    Issue.record("short position storage accepted")
  }

  let positionStorage = UnsafeMutableBufferPointer<Int>.allocate(capacity: 2)
  defer { positionStorage.deallocate() }
  guard var heap = IntrusiveMinHeap(nodes: nodeStorage, positions: positionStorage) else {
    Issue.record("init")
    return
  }
  if !heap.insert(0) { Issue.record("insert for ownership test") }
  if case .some = IntrusiveMinHeap(nodes: nodeStorage, positions: positionStorage) {
    Issue.record("attached node pool accepted by second owner")
  }
  if heap.remove(1) || heap.remove(-1) || heap.remove(2) {
    Issue.record("foreign or detached remove accepted")
  }
}

@Test func intrusiveMinHeapRemovesArbitraryNodesAndRepairsChangedPriorities() {
  let nodeStorage = UnsafeMutableBufferPointer<HeapRecord>.allocate(capacity: 7)
  let positionStorage = UnsafeMutableBufferPointer<Int>.allocate(capacity: 7)
  defer {
    nodeStorage.deallocate()
    positionStorage.deallocate()
  }
  makeHeapRecords(nodeStorage, priorities: [40, 10, 20, 30, 50, 60, 70])
  guard var heap = IntrusiveMinHeap(nodes: nodeStorage, positions: positionStorage) else {
    Issue.record("init")
    return
  }
  for index in 0..<7 where !heap.insert(index) { Issue.record("insert \(index)") }

  if !heap.remove(0) { Issue.record("remove arbitrary non-root") }
  if heap.contains(0) || heap.count != 6 { Issue.record("arbitrary removal state") }
  if heap.minimum() != 1 { Issue.record("minimum after arbitrary removal") }
  if !heap.remove(1) { Issue.record("remove root by index") }
  if heap.minimum() != 2 { Issue.record("minimum after root removal") }

  nodeStorage[6].heapPriority = 5
  if !heap.priorityDidChange(6) || heap.minimum() != 6 {
    Issue.record("decreased priority did not rise")
  }
  nodeStorage[6].heapPriority = 100
  if !heap.priorityDidChange(6) || heap.minimum() == 6 {
    Issue.record("increased priority did not sink")
  }
  if heap.priorityDidChange(0) || heap.priorityDidChange(1) {
    Issue.record("detached priority repair accepted")
  }

  // Several payload mutations may be batched only through the explicit linear
  // rebuild operation; afterwards the same min-heap ordering rule applies.
  nodeStorage[2].heapPriority = 90
  nodeStorage[3].heapPriority = 2
  nodeStorage[4].heapPriority = 3
  heap.rebuild()
  if !heap.validate() || heap.minimum() != 3 {
    Issue.record("batch priority rebuild")
  }

  var last: UInt64 = 0
  var first = true
  while let index = heap.popMinimum() {
    let priority = nodeStorage[index].heapPriority
    if !first, priority < last { Issue.record("post-repair order regressed") }
    first = false
    last = priority
  }
}

@Test func intrusiveMinHeapMatchesAModelAcrossChurnAtFixedScale() {
  let capacity = 256
  let nodeStorage = UnsafeMutableBufferPointer<HeapRecord>.allocate(capacity: capacity)
  let positionStorage = UnsafeMutableBufferPointer<Int>.allocate(capacity: capacity)
  defer {
    nodeStorage.deallocate()
    positionStorage.deallocate()
  }
  makeHeapRecords(nodeStorage)
  guard var heap = IntrusiveMinHeap(nodes: nodeStorage, positions: positionStorage) else {
    Issue.record("scale init")
    return
  }

  var active = [Bool](repeating: false, count: capacity)
  var activeCount = 0
  var state: UInt64 = 0x9e37_79b9_7f4a_7c15
  func nextRandom() -> UInt64 {
    state = state &* 6364136223846793005 &+ 1442695040888963407
    return state >> 32
  }
  func modelMinimum() -> UInt64? {
    var result: UInt64?
    for index in 0..<capacity where active[index] {
      let priority = nodeStorage[index].heapPriority
      if result == nil || priority < result! { result = priority }
    }
    return result
  }

  for step in 0..<3000 {
    let choice = nextRandom() % 10
    if activeCount == 0 || choice < 4 {
      var inserted = false
      for _ in 0..<capacity {
        let index = Int(nextRandom() % UInt64(capacity))
        if !active[index] {
          nodeStorage[index].heapPriority = nextRandom() & 0xff
          if !heap.insert(index) { Issue.record("model insert failed") }
          active[index] = true
          activeCount += 1
          inserted = true
          break
        }
      }
      if activeCount < capacity, !inserted { Issue.record("model found no inactive node") }
    } else if choice < 7 {
      var removable: Int?
      for _ in 0..<capacity {
        let index = Int(nextRandom() % UInt64(capacity))
        if active[index] { removable = index; break }
      }
      if let index = removable {
        if !heap.remove(index) { Issue.record("model arbitrary remove failed") }
        active[index] = false
        activeCount -= 1
      }
    } else if choice < 9 {
      if let index = heap.popMinimum() {
        if !active[index] { Issue.record("pop returned inactive node") }
        active[index] = false
        activeCount -= 1
      } else {
        Issue.record("pop missing while model nonempty")
      }
    } else {
      if let index = heap.minimum() {
        nodeStorage[index].heapPriority = nextRandom() & 0xff
        if !heap.priorityDidChange(index) { Issue.record("model priority repair failed") }
      }
    }

    if heap.count != activeCount { Issue.record("model count mismatch at step \(step)") }
    if step & 31 == 0, !heap.validate() { Issue.record("heap invariant broken at step \(step)") }
    if step & 31 == 0, let expected = modelMinimum() {
      guard let minimum = heap.minimum() else {
        Issue.record("heap minimum missing at step \(step)")
        return
      }
      if nodeStorage[minimum].heapPriority != expected {
        Issue.record("heap minimum mismatch at step \(step)")
      }
    }
  }

  var previous: UInt64 = 0
  var first = true
  while let index = heap.popMinimum() {
    let priority = nodeStorage[index].heapPriority
    if !first, priority < previous { Issue.record("final pop order regressed") }
    first = false
    previous = priority
  }
}

/// Draining transfers exact live ownership in priority order. A short output
/// is refused before mutation, entries beyond the returned population are
/// never written, and every drained index is immediately reusable detached
/// storage.
@Test func intrusiveMinHeapDrainTransfersExactLiveOwnershipInPriorityOrder() {
  let nodeStorage = UnsafeMutableBufferPointer<HeapRecord>.allocate(capacity: 7)
  let positionStorage = UnsafeMutableBufferPointer<Int>.allocate(capacity: 7)
  defer {
    nodeStorage.deallocate()
    positionStorage.deallocate()
  }
  makeHeapRecords(nodeStorage, priorities: [50, 10, 30, 10, 20, 70, 60])
  guard var heap = IntrusiveMinHeap(nodes: nodeStorage, positions: positionStorage) else {
    Issue.record("drain init")
    return
  }
  let attached = [0, 1, 2, 3, 4, 6]
  for index in attached where !heap.insert(index) {
    Issue.record("drain fixture insert \(index)")
  }

  var shortOutput = [Int](repeating: -1, count: attached.count - 1)
  let shortResult = shortOutput.withUnsafeMutableBufferPointer { buffer in
    unsafe heap.drain(into: buffer)
  }
  let shortRefused = shortResult == nil
  let shortShape = heap.count == attached.count && heap.validate()
  #expect(shortRefused)
  #expect(shortShape)

  var output = [Int](repeating: -1, count: nodeStorage.count)
  let drained = output.withUnsafeMutableBufferPointer { buffer in
    unsafe heap.drain(into: buffer)
  }
  let emptyShape = heap.isEmpty && heap.count == 0 && heap.validate()
  #expect(drained == attached.count)
  #expect(emptyShape)

  var seen = [Bool](repeating: false, count: nodeStorage.count)
  var previous: UInt64 = 0
  for position in 0..<(drained ?? 0) {
    let index = output[position]
    guard nodeStorage.indices.contains(index), attached.contains(index), !seen[index] else {
      Issue.record("drain entry \(position) is not an exact detached node")
      continue
    }
    let priority = nodeStorage[index].heapPriority
    if position != 0, priority < previous { Issue.record("drain priority order regressed") }
    previous = priority
    seen[index] = true
    if heap.contains(index) { Issue.record("drained node \(index) remains attached") }
  }
  for index in attached where !seen[index] { Issue.record("drain lost node \(index)") }
  for position in attached.count..<output.count where output[position] != -1 {
    Issue.record("drain wrote past its returned population")
  }

  for index in attached where !heap.insert(index) {
    Issue.record("drained node \(index) was not reusable")
  }
  let reusableShape = heap.count == attached.count && heap.validate()
  #expect(reusableShape)

  heap.removeAll()
  let removeAllShape = heap.isEmpty && heap.count == 0 && heap.validate()
  #expect(removeAllShape)
  for index in attached where heap.contains(index) {
    Issue.record("removeAll left node \(index) attached")
  }
  var emptyOutput: [Int] = []
  let emptyDrain = emptyOutput.withUnsafeMutableBufferPointer { buffer in
    unsafe heap.drain(into: buffer)
  }
  #expect(emptyDrain == 0)
}
