import Testing

@testable import TarwinProbe

private func rejectsInvalidBacking(_ memory: UnsafeMutableRawBufferPointer) -> Bool {
  if ProbeHashMap(capacity: 0, byteQuota: 48, slots: memory) != nil { return false }
  if ProbeHashMap(capacity: 3, byteQuota: 48, slots: memory) != nil { return false }
  if ProbeHashMap(capacity: 2, byteQuota: 47, slots: memory) != nil { return false }
  let short = UnsafeMutableRawBufferPointer(start: memory.baseAddress, count: 40)
  if ProbeHashMap(capacity: 2, byteQuota: 48, slots: short) != nil { return false }
  return true
}

@Test func hashMapClearsExactFixedStorageAndPreservesCanonicalSlots() {
  var backing = [UInt8](repeating: 0xa5, count: 8 * 24)
  backing.withUnsafeMutableBytes { memory in
    guard var map = ProbeHashMap(capacity: 8, byteQuota: UInt64(memory.count), slots: memory) else {
      Issue.record("init")
      return
    }
    #expect(memory.allSatisfy { $0 == 0 })
    let initiallyCanonical = map.canonicallyEncoded()
    #expect(initiallyCanonical)

    let inserted = map.operate(hook: .tracepoint, key: 11, value: 110, hash: 3, operation: .insert)
    let lookedUp = map.operate(hook: .tracepoint, key: 11, value: 0, hash: 3, operation: .lookup)
    #expect(inserted.status == .inserted)
    #expect(lookedUp.value == 110)
    #expect(memory[72] == 1)
    #expect(memory[80] == 11 && memory[88] == 110)
    let populatedCanonical = map.canonicallyEncoded()
    #expect(populatedCanonical)

    let erased = map.operate(hook: .tracepoint, key: 11, value: 0, hash: 3, operation: .erase)
    let absent = map.operate(hook: .tracepoint, key: 11, value: 0, hash: 3, operation: .lookup)
    #expect(erased.status == .removed)
    #expect(memory[72] == 2)
    #expect(absent.status == .absent)
    let erasedCanonical = map.canonicallyEncoded()
    #expect(erasedCanonical)
  }
}

@Test func hashMapRejectsFilterHooksAndWrongBackingBeforeMutation() {
  var backing = [UInt8](repeating: 42, count: 2 * 24)
  backing.withUnsafeMutableBytes { memory in
    #expect(rejectsInvalidBacking(memory))
    #expect(memory.allSatisfy { $0 == 42 })

    guard var map = ProbeHashMap(capacity: 2, byteQuota: 48, slots: memory) else {
      Issue.record("init")
      return
    }
    let reply = map.operate(hook: .packet, key: 1, value: 2, hash: 0, operation: .insert)
    #expect(reply.status == .absent)
    #expect(memory.allSatisfy { $0 == 0 })
  }
}

@Test func hashMapHelperKeepsCollidingKeysReachableAcrossTombstones() {
  var backing = [UInt8](repeating: 0, count: 128 * 24)
  backing.withUnsafeMutableBytes { memory in
    guard var map = ProbeHashMap(capacity: 128, byteQuota: UInt64(memory.count), slots: memory) else {
      Issue.record("init")
      return
    }
    var inserted = true
    for key in UInt64(1)...64 {
      inserted = inserted
        && map.operate(hook: .audit, key: key, value: key * 10, hash: 0, operation: .insert).status
          == .inserted
    }
    #expect(inserted)
    var erased = true
    for key in UInt64(1)...64 where key % 2 == 1 {
      erased = erased
        && map.operate(hook: .audit, key: key, value: 0, hash: 0, operation: .erase).status == .removed
    }
    #expect(erased)
    var survivors = true
    for key in UInt64(1)...64 where key % 2 == 0 {
      survivors = survivors
        && map.operate(hook: .audit, key: key, value: 0, hash: 0, operation: .lookup).value == key * 10
    }
    #expect(survivors)
    let reinserted = map.operate(hook: .audit, key: 65, value: 650, hash: 0, operation: .insert)
    let relookup = map.operate(hook: .audit, key: 65, value: 0, hash: 0, operation: .lookup)
    #expect(reinserted.status == .inserted)
    #expect(relookup.value == 650)
    let canonical = map.canonicallyEncoded()
    #expect(canonical)
  }
}
