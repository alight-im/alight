import KCore
import Testing

private struct HashRecord: IntrusiveHashNode {
  var hashLink = IntrusiveHashLink()
  var payload: UInt64
}

private func makeRecords(_ storage: UnsafeMutableBufferPointer<HashRecord>) {
  for index in storage.indices { storage[index] = HashRecord(payload: UInt64(index)) }
}

// Noncopyable kernel collections cannot be captured by #expect; use explicit
// issue recording as with the other intrusive-container tests.
@Test func intrusiveHashTableInsertsFindsRemovesAndRejectsDuplicates() {
  let nodeStorage = UnsafeMutableBufferPointer<HashRecord>.allocate(capacity: 5)
  let bucketStorage = UnsafeMutableBufferPointer<Int>.allocate(capacity: 4)
  defer {
    nodeStorage.deallocate()
    bucketStorage.deallocate()
  }
  makeRecords(nodeStorage)
  guard var table = IntrusiveHashTable(nodes: nodeStorage, buckets: bucketStorage, seed: 0x54)
  else {
    Issue.record("valid power-of-two table rejected")
    return
  }
  if !table.isEmpty || table.count != 0 || table.capacity != 5 || table.bucketCount != 4 {
    Issue.record("initial shape")
  }

  if table.insert(2, key: 0x2000) != .inserted { Issue.record("insert 2") }
  if table.insert(0, key: 0x1000) != .inserted { Issue.record("insert 0") }
  if table.insert(4, key: 0) != .inserted { Issue.record("zero key must be valid") }
  if table.count != 3 { Issue.record("count after insert") }
  if table.find(0x2000) != 2 || table.find(0x1000) != 0 || table.find(0) != 4 {
    Issue.record("inserted keys not found")
  }
  if table.find(0x9999) != nil { Issue.record("absent key found") }
  if table.key(at: 2) != 0x2000 || table.key(at: 1) != nil { Issue.record("key inspection") }

  if table.insert(3, key: 0x2000) != .duplicate(existing: 2) {
    Issue.record("duplicate key accepted")
  }
  if table.insert(2, key: 0x4444) != .alreadyLinked { Issue.record("linked node reinserted") }
  if table.insert(-1, key: 1) != .invalidIndex || table.insert(5, key: 1) != .invalidIndex {
    Issue.record("out-of-range insert accepted")
  }
  if table.count != 3 { Issue.record("failed insert mutated count") }

  if table.remove(1) { Issue.record("detached node removed") }
  if table.removeFirst(0x9999) != nil { Issue.record("absent key removed") }
  if table.removeFirst(0x1000) != 0 { Issue.record("remove by key") }
  if table.find(0x1000) != nil || table.count != 2 { Issue.record("remove by key state") }
  if table.remove(2) != true { Issue.record("remove by index") }
  if table.remove(2) { Issue.record("second remove accepted") }
  if table.count != 1 || !table.contains(0) { Issue.record("remaining state") }

  if table.insert(0, key: 0x1000) != .inserted { Issue.record("reinsert detached node") }
  table.removeAll()
  if !table.isEmpty || table.count != 0 || table.find(0) != nil || table.key(at: 4) != nil {
    Issue.record("removeAll left attachments")
  }
  if table.insert(4, key: 0) != .inserted { Issue.record("insert after removeAll") }
}

@Test func intrusiveHashTableRejectsBadStorageAndForeignOwners() {
  let nodeStorage = UnsafeMutableBufferPointer<HashRecord>.allocate(capacity: 2)
  let badBuckets = UnsafeMutableBufferPointer<Int>.allocate(capacity: 3)
  defer {
    nodeStorage.deallocate()
    badBuckets.deallocate()
  }
  makeRecords(nodeStorage)
  if case .some = IntrusiveHashTable(nodes: nodeStorage, buckets: badBuckets) {
    Issue.record("non-power-of-two bucket count accepted")
  }

  let bucketStorage = UnsafeMutableBufferPointer<Int>.allocate(capacity: 2)
  defer { bucketStorage.deallocate() }
  guard var table = IntrusiveHashTable(nodes: nodeStorage, buckets: bucketStorage) else {
    Issue.record("init")
    return
  }
  if table.insert(0, key: 42) != .inserted { Issue.record("insert") }
  if case .some = IntrusiveHashTable(nodes: nodeStorage, buckets: bucketStorage) {
    Issue.record("attached node pool accepted by second owner")
  }
  if table.remove(2) || table.remove(-1) { Issue.record("foreign index removed") }
}

@Test func intrusiveHashTableRemovesEveryPositionInOneCollisionChain() {
  let nodeStorage = UnsafeMutableBufferPointer<HashRecord>.allocate(capacity: 4)
  let bucketStorage = UnsafeMutableBufferPointer<Int>.allocate(capacity: 1)
  defer {
    nodeStorage.deallocate()
    bucketStorage.deallocate()
  }
  makeRecords(nodeStorage)
  guard var table = IntrusiveHashTable(nodes: nodeStorage, buckets: bucketStorage) else {
    Issue.record("single-bucket table rejected")
    return
  }

  // One bucket forces insertion order 3,2,1,0 at the chain head. Removal then
  // exercises head, middle and tail pointer repair rather than only empty-chain
  // or single-node cases.
  for index in 0..<4 {
    if table.insert(index, key: UInt64(10 * (index + 1))) != .inserted {
      Issue.record("collision-chain insert \(index)")
    }
  }
  if table.count != 4 { Issue.record("collision-chain count") }

  if table.remove(2) != true { Issue.record("remove collision middle") }
  if table.find(30) != nil || table.find(40) != 3 || table.find(20) != 1 || table.find(10) != 0 {
    Issue.record("collision middle links")
  }
  if table.remove(3) != true { Issue.record("remove collision head") }
  if table.find(40) != nil || table.find(20) != 1 || table.find(10) != 0 {
    Issue.record("collision head links")
  }
  if table.remove(0) != true { Issue.record("remove collision tail") }
  if table.find(10) != nil || table.find(20) != 1 { Issue.record("collision tail links") }
  if table.remove(1) != true || !table.isEmpty { Issue.record("collision final removal") }
}

@Test func intrusiveHashTableKeyedRemovalUnlinksCollisionChainInOnePass() {
  let nodeStorage = UnsafeMutableBufferPointer<HashRecord>.allocate(capacity: 5)
  let bucketStorage = UnsafeMutableBufferPointer<Int>.allocate(capacity: 1)
  defer {
    nodeStorage.deallocate()
    bucketStorage.deallocate()
  }
  makeRecords(nodeStorage)
  guard var table = IntrusiveHashTable(nodes: nodeStorage, buckets: bucketStorage, seed: 7)
  else {
    Issue.record("keyed removal table init")
    return
  }

  // One bucket forces every key into the chain. Removing first the middle
  // and then the newest head exercises both predecessor splice forms of the
  // keyed single-pass removal rather than only the bucket-head fast path.
  _ = table.insert(0, key: 10)
  _ = table.insert(1, key: 20)
  _ = table.insert(2, key: 30)
  _ = table.insert(3, key: 40)

  #expect(table.removeFirst(30) == 2)
  #expect(table.count == 3)
  #expect(table.find(30) == nil)
  #expect(table.find(10) == 0 && table.find(20) == 1 && table.find(40) == 3)
  #expect(table.key(at: 2) == nil)

  #expect(table.removeFirst(40) == 3)
  #expect(table.count == 2)
  #expect(table.find(40) == nil)
  #expect(table.find(10) == 0 && table.find(20) == 1)

  #expect(table.removeFirst(99) == nil)
  #expect(table.count == 2)
}

@Test func intrusiveHashTableDrainTransfersExactDetachedPopulation() {
  let nodeStorage = UnsafeMutableBufferPointer<HashRecord>.allocate(capacity: 8)
  let bucketStorage = UnsafeMutableBufferPointer<Int>.allocate(capacity: 4)
  defer {
    nodeStorage.deallocate()
    bucketStorage.deallocate()
  }
  makeRecords(nodeStorage)
  guard var table = IntrusiveHashTable(nodes: nodeStorage, buckets: bucketStorage, seed: 0x31)
  else {
    Issue.record("drain table init")
    return
  }

  let keys: [UInt64] = [0x100, 0x201, 0x302, 0x403, 0x504, 0x605, 0x706, 0x807]
  let attached = [0, 2, 4, 6, 7]
  for index in attached {
    if table.insert(index, key: keys[index]) != .inserted {
      Issue.record("drain insert \(index)")
    }
  }

  // A short output is refused before mutation: every key remains live and
  // every count and bucket exactly as it was.
  var shortOutput = [IntrusiveHashDrainEntry](
    repeating: IntrusiveHashDrainEntry(index: -1, key: .max), count: attached.count - 1)
  let shortResult = shortOutput.withUnsafeMutableBufferPointer { buffer in
    unsafe table.drain(into: buffer)
  }
  #expect(shortResult == nil)
  #expect(table.count == attached.count)
  for index in attached where table.find(keys[index]) != index {
    Issue.record("short drain mutated the table")
  }

  let sentinel = IntrusiveHashDrainEntry(index: -1, key: .max)
  var output = [IntrusiveHashDrainEntry](repeating: sentinel, count: nodeStorage.count)
  let drained = output.withUnsafeMutableBufferPointer { buffer in
    unsafe table.drain(into: buffer)
  }
  #expect(drained == attached.count)
  #expect(table.isEmpty && table.count == 0)

  var seen = [Bool](repeating: false, count: nodeStorage.count)
  for position in 0..<(drained ?? 0) {
    let entry = output[position]
    guard nodeStorage.indices.contains(entry.index), attached.contains(entry.index),
      !seen[entry.index], entry.key == keys[entry.index]
    else {
      Issue.record("drain entry \(position) is not an exact detached node")
      continue
    }
    seen[entry.index] = true
  }
  for index in attached where !seen[index] {
    Issue.record("drain lost node \(index)")
  }
  for position in attached.count..<output.count where output[position] != sentinel {
    Issue.record("drain wrote beyond its returned population")
  }
  for index in attached where table.key(at: index) != nil || table.find(keys[index]) != nil {
    Issue.record("drained node \(index) remains linked")
  }

  // Detached ownership is reusable immediately, with no hidden membership
  // left behind by the drain.
  for index in attached {
    if table.insert(index, key: keys[index]) != .inserted {
      Issue.record("post-drain reinsert \(index)")
    }
  }
  #expect(table.count == attached.count)

  var emptyOutput: [IntrusiveHashDrainEntry] = []
  table.removeAll()
  let emptyDrain = emptyOutput.withUnsafeMutableBufferPointer { buffer in
    unsafe table.drain(into: buffer)
  }
  #expect(emptyDrain == 0)
}

@Test func intrusiveHashTableLookupsStayBucketedAtScale() {
  let capacity = 4096
  let nodeStorage = UnsafeMutableBufferPointer<HashRecord>.allocate(capacity: capacity)
  let bucketStorage = UnsafeMutableBufferPointer<Int>.allocate(capacity: capacity)
  defer {
    nodeStorage.deallocate()
    bucketStorage.deallocate()
  }
  makeRecords(nodeStorage)
  let seed: UInt64 = 0x9e37_79b9_7f4a_7c15
  guard var table = IntrusiveHashTable(nodes: nodeStorage, buckets: bucketStorage, seed: seed)
  else {
    Issue.record("scale table init")
    return
  }

  // Keys with identical low bits are the important adversarial shape for a
  // power-of-two table: only the avalanche mix distributes them.
  var occupancy = [Int](repeating: 0, count: capacity)
  for index in 0..<capacity {
    let key = UInt64(index + 1) << 32
    if table.insert(index, key: key) != .inserted {
      Issue.record("scale insert \(index) failed")
      return
    }
    occupancy[table.bucketIndex(for: key)] += 1
  }
  if table.count != capacity || !table.isFull { Issue.record("scale count") }

  let maximumOccupancy = occupancy.max() ?? 0
  if maximumOccupancy > 32 {
    Issue.record("bucket chain length \(maximumOccupancy) violates fixed-bucket scale bound")
  }
  var occupiedBuckets = 0
  for count in occupancy where count != 0 { occupiedBuckets += 1 }
  if occupiedBuckets < capacity / 2 {
    Issue.record("hash keys collapsed into too few buckets")
  }

  for index in stride(from: 0, to: capacity, by: 7) {
    let key = UInt64(index + 1) << 32
    if table.find(key) != index { Issue.record("scale lookup mismatch") }
  }
  for index in stride(from: 0, to: capacity, by: 3) {
    let key = UInt64(index + 1) << 32
    if table.removeFirst(key) != index { Issue.record("scale removal mismatch") }
  }
  let expectedRemaining = capacity - (capacity + 2) / 3
  if table.count != expectedRemaining { Issue.record("scale removal count") }
}
