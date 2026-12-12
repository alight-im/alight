import KCore
import Testing

/// `#expect` cannot take an expression on a noncopyable value, so evaluate
/// first and report the result.
private func check(_ condition: Bool, sourceLocation: SourceLocation = #_sourceLocation) {
  #expect(condition, sourceLocation: sourceLocation)
}

private struct MapTestAllocator: KernelAllocator {
  var liveAllocations = 0
  var allocationCalls = 0
  var failNextAllocation = false

  mutating func allocate(
    size: UInt64, alignment: UInt64, type: UInt64, flags: KernelAllocationContext
  ) -> UnsafeMutableRawPointer? {
    allocationCalls += 1
    guard !failNextAllocation, size != 0, size <= UInt64(Int.max), alignment <= 1024 else {
      failNextAllocation = false
      return nil
    }
    failNextAllocation = false
    let pointer = UnsafeMutableRawPointer.allocate(
      byteCount: Int(size), alignment: Int(alignment))
    pointer.initializeMemory(as: UInt8.self, repeating: 0, count: Int(size))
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

@Test func kernelHashMapStoresReplacesAndRemoves() {
  var allocator = MapTestAllocator()
  var map = KernelHashMap<UInt32>(typeIdentity: 0x2000_0001, seed: 0x9e37_79b9_7f4a_7c15)
  check(map.isEmpty)
  check(map.value(for: 1) == nil)
  check(map.remove(1) == nil)
  check(map.entry(from: 0) == nil)

  for key in UInt64(0)..<1000 {
    guard case .inserted = map.update(UInt32(key) &* 3, for: key &* 0x1_0000_0001, allocator: &allocator, context: .anyContext)
    else {
      Issue.record("insert \(key) failed")
      return
    }
  }
  check(map.count == 1000)
  check(map.capacity >= 1000)
  check(allocator.liveAllocations == 1)
  for key in UInt64(0)..<1000 {
    check(map.value(for: key &* 0x1_0000_0001) == UInt32(key) &* 3)
  }
  check(!map.contains(1000 &* 0x1_0000_0001))

  let calls = allocator.allocationCalls
  guard case .replaced(let old) = map.update(7, for: 0, allocator: &allocator, context: .anyContext)
  else {
    Issue.record("replace did not report the old value")
    return
  }
  check(old == 0)
  check(map.value(for: 0) == 7)
  check(map.count == 1000)
  check(allocator.allocationCalls == calls)

  for key in stride(from: UInt64(0), to: 1000, by: 2) {
    check(map.remove(key &* 0x1_0000_0001) != nil)
  }
  check(map.count == 500)
  for key in UInt64(0)..<1000 {
    check(map.contains(key &* 0x1_0000_0001) == (key % 2 == 1))
  }

  var seen = 0
  var sum: UInt64 = 0
  var cursor = 0
  while let entry = map.entry(from: cursor) {
    seen += 1
    sum &+= entry.key / 0x1_0000_0001
    check(entry.value == UInt32(entry.key / 0x1_0000_0001) &* 3)
    cursor = entry.next
  }
  check(seen == 500)
  check(sum == 250_000)

  map.removeAll()
  check(map.isEmpty)
  check(map.entry(from: 0) == nil)
  check(allocator.liveAllocations == 1)
  map.destroy(allocator: &allocator)
  map.destroy(allocator: &allocator)
  check(allocator.liveAllocations == 0)
}

@Test func kernelHashMapIsUnchangedWhenGrowthFails() {
  var allocator = MapTestAllocator()
  var map = KernelHashMap<UInt64>(typeIdentity: 0x2000_0002, seed: 1)
  allocator.failNextAllocation = true
  guard case .allocationFailed = map.update(1, for: 1, allocator: &allocator, context: .anyContext)
  else {
    Issue.record("a refused first allocation was not reported")
    return
  }
  check(map.count == 0)
  check(map.slotCount == 0)

  check(map.reserveCapacity(6, allocator: &allocator, context: .sleepable))
  check(map.capacity == 6)
  let calls = allocator.allocationCalls
  for key in UInt64(1)...6 {
    guard case .inserted = map.update(key, for: key, allocator: &allocator, context: .anyContext)
    else {
      Issue.record("reserved insert failed")
      return
    }
  }
  check(allocator.allocationCalls == calls)

  allocator.failNextAllocation = true
  guard case .allocationFailed = map.update(7, for: 7, allocator: &allocator, context: .anyContext)
  else {
    Issue.record("a refused growth was not reported")
    return
  }
  check(map.count == 6)
  check(map.capacity == 6)
  for key in UInt64(1)...6 { check(map.value(for: key) == key) }
  check(!map.contains(7))
  check(!map.reserveCapacity(-1, allocator: &allocator, context: .sleepable))
  check(!map.reserveCapacity(Int.max, allocator: &allocator, context: .sleepable))
  check(map.count == 6)
  map.destroy(allocator: &allocator)
  check(allocator.liveAllocations == 0)
}

/// Random inserts, replacements and removals against a reference dictionary.
/// The small key range forces long runs and removals from their middle.
@Test func kernelHashMapMatchesAReferenceUnderChurn() {
  var allocator = MapTestAllocator()
  var map = KernelHashMap<UInt64>(typeIdentity: 0x2000_0003, seed: 0xfeed)
  var reference: [UInt64: UInt64] = [:]
  var state: UInt64 = 0x1234_5678_9abc_def0
  func next() -> UInt64 {
    state ^= state << 13
    state ^= state >> 7
    state ^= state << 17
    return state
  }
  for step in 0..<200_000 {
    let key = next() % 600
    if next() % 3 == 0 {
      check(map.remove(key) == reference.removeValue(forKey: key))
    } else {
      let value = UInt64(step)
      let expected = reference.updateValue(value, forKey: key)
      switch map.update(value, for: key, allocator: &allocator, context: .anyContext) {
      case .inserted: check(expected == nil)
      case .replaced(let old): check(expected == old)
      case .allocationFailed: Issue.record("allocation failed")
      }
    }
    if step % 4096 == 0 {
      check(map.count == reference.count)
      for probe in UInt64(0)..<600 { check(map.value(for: probe) == reference[probe]) }
    }
  }
  check(map.count == reference.count)
  for probe in UInt64(0)..<600 { check(map.value(for: probe) == reference[probe]) }

  // Draining after hostile insertion/removal runs transfers exactly the same
  // key/value population as the reference, independent of mechanical slot
  // order and with no occupancy byte left behind.
  let outputCapacity = max(1, reference.count)
  let keys = UnsafeMutablePointer<UInt64>.allocate(capacity: outputCapacity)
  let values = UnsafeMutablePointer<UInt64>.allocate(capacity: outputCapacity)
  defer {
    keys.deallocate()
    values.deallocate()
  }
  let drained = unsafe map.drain(
    keysInto: keys, valuesInto: values, capacity: reference.count)
  check(drained == reference.count)
  check(map.isEmpty)
  var drainedReference: [UInt64: UInt64] = [:]
  for index in 0..<reference.count {
    drainedReference[keys[index]] = values[index]
  }
  check(drainedReference == reference)
  values.deinitialize(count: reference.count)

  map.destroy(allocator: &allocator)
  check(allocator.liveAllocations == 0)
}

@Test func kernelHashMapDrainTransfersExactKeyValueOwnership() {
  var allocator = MapTestAllocator()
  var map = KernelHashMap<UInt64>(typeIdentity: 0x2000_0005, seed: 0x51ed)
  var reference: [UInt64: UInt64] = [:]
  for key in UInt64(0)..<37 {
    let storedKey = key &* 0x1_0000_0001
    let value = key &* 17 &+ 3
    reference[storedKey] = value
    guard case .inserted = map.update(value, for: storedKey, allocator: &allocator, context: .anyContext)
    else {
      Issue.record("drain fixture insert failed")
      return
    }
  }

  let keys = UnsafeMutablePointer<UInt64>.allocate(capacity: 37)
  let values = UnsafeMutablePointer<UInt64>.allocate(capacity: 37)
  defer {
    keys.deallocate()
    values.deallocate()
  }

  let beforeCount = map.count
  let beforeSlots = map.slotCount
  let short = unsafe map.drain(keysInto: keys, valuesInto: values, capacity: 36)
  check(short == nil)
  check(map.count == beforeCount)
  check(map.slotCount == beforeSlots)
  for (key, value) in reference {
    check(map.value(for: key) == value)
  }

  let drained = unsafe map.drain(keysInto: keys, valuesInto: values, capacity: 37)
  check(drained == 37)
  check(map.count == 0)
  check(map.isEmpty)
  check(map.entry(from: 0) == nil)
  var drainedReference: [UInt64: UInt64] = [:]
  for index in 0..<37 {
    drainedReference[keys[index]] = values[index]
  }
  check(drainedReference == reference)
  values.deinitialize(count: 37)

  // Every occupancy byte was cleared by the drain: the retained allocation
  // accepts new ownership without confusing a moved-out value for a live one.
  guard case .inserted = map.update(91, for: 77, allocator: &allocator, context: .anyContext)
  else {
    Issue.record("map was not reusable after drain")
    return
  }
  check(map.value(for: 77) == 91)
  map.destroy(allocator: &allocator)
  check(allocator.liveAllocations == 0)
}

@Test func kernelHashMapDrainNegativeCapacityAndEmptyMapChangeNothing() {
  var allocator = MapTestAllocator()
  var map = KernelHashMap<UInt64>(typeIdentity: 0x2000_0006, seed: 9)
  let keys = UnsafeMutablePointer<UInt64>.allocate(capacity: 1)
  let values = UnsafeMutablePointer<UInt64>.allocate(capacity: 1)
  defer {
    keys.deallocate()
    values.deallocate()
  }

  check(unsafe map.drain(keysInto: keys, valuesInto: values, capacity: -1) == nil)
  check(unsafe map.drain(keysInto: keys, valuesInto: values, capacity: 0) == 0)
  check(map.isEmpty)
  guard case .inserted = map.update(4, for: 3, allocator: &allocator, context: .anyContext)
  else {
    Issue.record("insert before negative drain failed")
    return
  }
  check(unsafe map.drain(keysInto: keys, valuesInto: values, capacity: -1) == nil)
  check(map.count == 1)
  check(map.value(for: 3) == 4)
  map.destroy(allocator: &allocator)
  check(allocator.liveAllocations == 0)
}

/// Lookup cost must not grow with the number of entries: time the same
/// number of lookups in a small and in a 4096 times larger map.
@Test func kernelHashMapLookupDoesNotGrowWithSize() {
  var allocator = MapTestAllocator()
  let clock = ContinuousClock()
  let lookups = 1_000_000
  func measure(entries: UInt64) -> Duration {
    var map = KernelHashMap<UInt64>(typeIdentity: 0x2000_0004, seed: 0xabcdef)
    check(map.reserveCapacity(Int(entries), allocator: &allocator, context: .sleepable))
    for key in 0..<entries {
      _ = map.update(key, for: key &* 0x9e37_79b9_7f4a_7c15, allocator: &allocator, context: .anyContext)
    }
    var hits: UInt64 = 0
    let elapsed = clock.measure {
      for index in 0..<lookups {
        let key = (UInt64(index) % entries) &* 0x9e37_79b9_7f4a_7c15
        hits &+= map.value(for: key) == nil ? 0 : 1
      }
    }
    check(hits == UInt64(lookups))
    map.destroy(allocator: &allocator)
    return elapsed
  }
  let small = measure(entries: 256)
  let large = measure(entries: 1 << 20)
  print("kernel hash map: \(lookups) lookups in \(small) at 256 entries, \(large) at 1048576 entries")
  // Cache misses make the large table slower per lookup; a table whose cost
  // followed its size would be thousands of times slower.
  check(large < small * 40)
  check(allocator.liveAllocations == 0)
}
