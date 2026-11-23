import TarwinMM
import Testing

@Test func smallZonesNeverChangeTypeAndNeverDrainOnExhaustion() {
  let memory = UnsafeMutableRawPointer.allocate(byteCount: 4096, alignment: 4096)
  defer { memory.deallocate() }
  let raw = UnsafeMutableRawBufferPointer(start: memory, count: 4096)
  for i in raw.indices { raw[i] = 0xbc }
  var slabs = [HeapSlab](repeating: HeapSlab(), count: 2)
  slabs.withUnsafeMutableBufferPointer { meta in
    guard var arena = HeapArena(storage: raw, metadata: meta, policy: .noHardwareTags),
      arena.provision(typeID: 111, sizeClass: 32, slots: 2),
      arena.provision(typeID: 222, sizeClass: 32, slots: 1)
    else {
      Issue.record("zone setup")
      return
    }
    func cleared(_ p: UnsafeRawPointer) -> Bool {
      UnsafeRawBufferPointer(start: p, count: 32).allSatisfy { $0 == 0 }
    }
    let wrong = arena.allocate(size: 25, alignment: 16, typeID: 333)
    #expect(wrong == nil)
    guard let a = arena.allocate(size: 25, alignment: 16, typeID: 111),
      let b = arena.allocate(size: 25, alignment: 16, typeID: 111),
      let c = arena.allocate(size: 25, alignment: 16, typeID: 222)
    else {
      Issue.record("capacity")
      return
    }
    #expect(
      a != b && b != c && a != c && UInt(bitPattern: c) % 32 == 0 && cleared(a) && cleared(b)
        && cleared(c))
    let prefix = arena.free(a + 1)
    #expect(!prefix)
    for i in 0..<32 { a.storeBytes(of: UInt8(0xac), toByteOffset: i, as: UInt8.self) }
    let first = arena.free(a)
    let twice = arena.free(a)
    #expect(first && !twice)
    guard let batch = arena.beginQuarantine() else {
      Issue.record("expected batch")
      return
    }
    let later = arena.free(b)
    let early = arena.allocate(size: 25, alignment: 16, typeID: 111)
    let nested = arena.beginQuarantine()
    #expect(later && early == nil && nested == nil)
    let ended = arena.completeQuarantine(batch)
    let stale = arena.completeQuarantine(batch)
    let ready = arena.allocate(size: 32, alignment: 32, typeID: 111)
    let stillHeld = arena.allocate(size: 32, alignment: 32, typeID: 111)
    let otherBucket = arena.allocate(size: 32, alignment: 32, typeID: 222)
    #expect(ended && !stale && ready == a && cleared(a) && stillHeld == nil && otherBucket == nil)
    guard let next = arena.beginQuarantine() else {
      Issue.record("late free lost")
      return
    }
    let old = arena.completeQuarantine(batch)
    let fresh = arena.completeQuarantine(next)
    let second = arena.allocate(size: 32, alignment: 32, typeID: 111)
    #expect(!old && fresh && second == b && raw[96...].allSatisfy { $0 == 0xbc })
  }
}

@Test func smallZoneBoundsAndTagPolicy() {
  let p = UnsafeMutableRawPointer.allocate(byteCount: 2048, alignment: 1024)
  defer { p.deallocate() }
  let memory = UnsafeMutableRawBufferPointer(start: p + 1, count: 2047)
  var slabs = [HeapSlab](repeating: HeapSlab(), count: 2)
  slabs.withUnsafeMutableBufferPointer { meta in
    let missingRandomness = HeapArena(storage: memory, metadata: meta, policy: .synchronousMTE)
    let missingRejected = missingRandomness == nil
    #expect(missingRejected)
    guard var heap = HeapArena(storage: memory, metadata: meta, policy: .noHardwareTags) else {
      Issue.record("small arena setup")
      return
    }
    for (size, n) in [(0, 1), (24, 1), (131072, 1), (1024, 2), (16, 0), (16, 65)] {
      let provisioned = heap.provision(typeID: 1, sizeClass: size, slots: n)
      #expect(!provisioned)
    }
    let ok = heap.provision(typeID: 1, sizeClass: 16, slots: 64)
    #expect(ok)
    for i in 0..<64 {
      let result = heap.allocate(size: 1, alignment: 16, typeID: 1)
      #expect(result == p + 16 + i * 16)
    }
    let full = heap.allocate(size: 1, alignment: 16, typeID: 1)
    #expect(full == nil)
    for (size, align) in [(0, 16), (-1, 16), (2, 0), (2, 3), (65537, 16)] {
      let result = heap.allocate(size: size, alignment: align, typeID: 1)
      #expect(result == nil)
    }
  }
}

@Test func mteHeapTagsAreRandomizedRetaggedAndChecked() {
  let memory = UnsafeMutableRawPointer.allocate(byteCount: 1024, alignment: 1024)
  defer { memory.deallocate() }
  let raw = UnsafeMutableRawBufferPointer(start: memory, count: 1024)
  var slabs = [HeapSlab](repeating: HeapSlab(), count: 1)
  slabs.withUnsafeMutableBufferPointer { meta in
    let draws: [UInt8] = [5, 7, 9]
    var index = 0
    guard var heap = HeapArena(
      storage: raw, metadata: meta, policy: .synchronousMTE,
      randomTag: {
        defer { index += 1 }
        return draws[min(index, draws.count - 1)]
      }, storeTag: { _, _, _ in }),
      heap.provision(typeID: 77, sizeClass: 32, slots: 1)
    else {
      Issue.record("tagged heap setup")
      return
    }
    guard let first = heap.allocate(size: 20, alignment: 16, typeID: 77) else {
      Issue.record("tagged allocation")
      return
    }
    let firstBits = UInt(bitPattern: first)
    #expect(HeapTags.tagOf(firstBits) == 5)
    let untagged = UnsafeMutableRawPointer(bitPattern: HeapTags.untag(firstBits))!
    #expect(UnsafeRawBufferPointer(start: untagged, count: 32).allSatisfy { $0 == 0 })
    let firstRelease = heap.free(first)
    let repeatedRelease = heap.free(first)
    #expect(firstRelease && !repeatedRelease)
    guard let second = heap.allocate(size: 20, alignment: 16, typeID: 77) else {
      Issue.record("tagged reuse")
      return
    }
    let secondBits = UInt(bitPattern: second)
    #expect(HeapTags.untag(secondBits) == HeapTags.untag(firstBits))
    #expect(HeapTags.tagOf(secondBits) == 7)
    let staleRelease = heap.free(first)
    let secondRelease = heap.free(second)
    #expect(!staleRelease && secondRelease)
  }
}


@Test func perCPUCacheFrontsSmallZonesAfterQuarantine() {
  let memory = UnsafeMutableRawPointer.allocate(byteCount: 4096, alignment: 4096)
  defer { memory.deallocate() }
  let raw = UnsafeMutableRawBufferPointer(start: memory, count: 4096)
  var slabs = [HeapSlab](repeating: HeapSlab(), count: 1)
  var lineStorage = [CacheLine](repeating: CacheLine(), count: 1)
  var objectStorage = [UInt](repeating: 0, count: 4)
  slabs.withUnsafeMutableBufferPointer { meta in
    lineStorage.withUnsafeMutableBufferPointer { lines in
      objectStorage.withUnsafeMutableBufferPointer { objects in
        guard var arena = HeapArena(storage: raw, metadata: meta, policy: .noHardwareTags),
          var cache = PerCPUCaches(
            lines: lines, objects: objects, cpuCount: 1, linesPerCPU: 1, capacityPerLine: 4),
          arena.provision(typeID: 111, sizeClass: 32, slots: 2),
          let first = arena.allocate(size: 25, alignment: 16, typeID: 111),
          let second = arena.allocate(size: 25, alignment: 16, typeID: 111)
        else {
          Issue.record("cached zone setup")
          return
        }
        for i in 0..<32 { first.storeBytes(of: UInt8(0xcc), toByteOffset: i, as: UInt8.self) }
        let released = arena.free(first)
        let secondReleased = arena.free(second)
        let tooEarly = arena.allocateCached(
          size: 25, alignment: 16, typeID: 111, cpu: 0, cache: &cache)
        guard let batch = arena.beginQuarantine() else {
          Issue.record("cached quarantine batch")
          return
        }
        let completed = arena.completeQuarantine(batch)
        let cachedFirst = arena.allocateCached(
          size: 25, alignment: 16, typeID: 111, cpu: 0, cache: &cache)
        let bypass = arena.allocate(size: 25, alignment: 16, typeID: 111)
        let cachedSecond = arena.allocateCached(
          size: 25, alignment: 16, typeID: 111, cpu: 0, cache: &cache)
        let exhausted = arena.allocateCached(
          size: 25, alignment: 16, typeID: 111, cpu: 0, cache: &cache)
        #expect(released && secondReleased && tooEarly == nil && completed)
        let pairInEitherOrder = (cachedFirst == first && cachedSecond == second)
          || (cachedFirst == second && cachedSecond == first)
        #expect(pairInEitherOrder && bypass == nil && exhausted == nil)
        if let cachedSecond {
          #expect(UnsafeRawBufferPointer(start: cachedSecond, count: 32).allSatisfy { $0 == 0 })
        }
      }
    }
  }
}

@Test func mteSmallCacheKeepsOwnedSlotsOutOfZoneReuse() {
  let memory = UnsafeMutableRawPointer.allocate(byteCount: 1024, alignment: 1024)
  defer { memory.deallocate() }
  let raw = UnsafeMutableRawBufferPointer(start: memory, count: 1024)
  var slabs = [HeapSlab](repeating: HeapSlab(), count: 1)
  var lineStorage = [CacheLine](repeating: CacheLine(), count: 1)
  var objectStorage = [UInt](repeating: 0, count: 2)
  slabs.withUnsafeMutableBufferPointer { meta in
    lineStorage.withUnsafeMutableBufferPointer { lines in
      objectStorage.withUnsafeMutableBufferPointer { objects in
        let draws: [UInt8] = [5, 7, 9]
        var index = 0
        guard var arena = HeapArena(
          storage: raw, metadata: meta, policy: .synchronousMTE,
          randomTag: {
            defer { index += 1 }
            return draws[min(index, draws.count - 1)]
          }, storeTag: { _, _, _ in }),
          var cache = PerCPUCaches(
            lines: lines, objects: objects, cpuCount: 1, linesPerCPU: 1, capacityPerLine: 2),
          arena.provision(typeID: 77, sizeClass: 32, slots: 1),
          let first = arena.allocate(size: 20, alignment: 16, typeID: 77)
        else {
          Issue.record("tagged cache setup")
          return
        }
        let released = arena.free(first)
        let cached = arena.allocateCached(size: 20, alignment: 16, typeID: 77, cpu: 0, cache: &cache)
        let bypass = arena.allocate(size: 20, alignment: 16, typeID: 77)
        #expect(released && cached != nil && bypass == nil)
        if let cached {
          #expect(HeapTags.untag(UInt(bitPattern: cached)) == HeapTags.untag(UInt(bitPattern: first)))
          #expect(HeapTags.tagOf(UInt(bitPattern: cached)) == 7)
        }
      }
    }
  }
}
@Test func typeZeroZonesAndAllocationsFailClosed() {
  let memory = UnsafeMutableRawPointer.allocate(byteCount: 4096, alignment: 4096)
  defer { memory.deallocate() }
  let raw = UnsafeMutableRawBufferPointer(start: memory, count: 4096)
  var slabs = [HeapSlab](repeating: HeapSlab(), count: 2)
  slabs.withUnsafeMutableBufferPointer { buffer in
    guard var arena = HeapArena(storage: raw, metadata: buffer, policy: .noHardwareTags) else {
      Issue.record("arena setup")
      return
    }
    let zeroProvision = arena.provision(typeID: 0, sizeClass: 32, slots: 2)
    #expect(!zeroProvision)
    let validProvision = arena.provision(typeID: 77, sizeClass: 32, slots: 2)
    #expect(validProvision)
    let zeroAllocation = arena.allocate(size: 24, alignment: 8, typeID: 0)
    #expect(zeroAllocation == nil)
  }
}
