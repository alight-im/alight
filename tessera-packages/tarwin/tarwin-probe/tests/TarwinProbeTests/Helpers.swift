import Synchronization
import Testing

@testable import TarwinProbe

/// Maps in fixed storage for one test: 0 an array of 16 four-byte elements,
/// 1 a per-CPU array on four CPUs, 2 a hash table, 3 a ring of three-word
/// records.
final class HelperMaps {
  let array = UnsafeMutablePointer<ProbeElementMap>.allocate(capacity: 1)
  let perCPU = UnsafeMutablePointer<ProbeElementMap>.allocate(capacity: 1)
  let hash = UnsafeMutablePointer<ProbeHashMap>.allocate(capacity: 1)
  let ring = UnsafeMutablePointer<ProbeRingMap>.allocate(capacity: 1)
  let locks = UnsafeMutablePointer<ProbeMapLock>.allocate(capacity: 4)
  let head = UnsafeMutablePointer<Atomic<UInt64>>.allocate(capacity: 1)
  let tail = UnsafeMutablePointer<Atomic<UInt64>>.allocate(capacity: 1)
  let bindings = UnsafeMutableBufferPointer<ProbeMapBinding>.allocate(capacity: 4)
  let storage: [UnsafeMutableRawBufferPointer]
  let frameStorage: UnsafeMutableRawBufferPointer
  let frames = UnsafeMutablePointer<ProbeHelperFrames>.allocate(capacity: 1)

  init(hashCapacity: UInt64 = 64, ringElementBytes: Int = 24) {
    let hashBytes = Int(hashCapacity * ProbeHashMap.entryBytes)
    storage = [16 * 4, 4 * 8 * 8, hashBytes, 64 * ringElementBytes].map {
      UnsafeMutableRawBufferPointer.allocate(byteCount: $0, alignment: 8)
    }
    array.initialize(
      to: ProbeElementMap(
        shape: .init(kind: .arrayMap, capacity: 16, elementSize: 4), cpus: 1, byteQuota: 64,
        slots: storage[0])!)
    perCPU.initialize(
      to: ProbeElementMap(
        shape: .init(kind: .perCpu, capacity: 8, elementSize: 8), cpus: 4, byteQuota: 256,
        slots: storage[1])!)
    hash.initialize(
      to: ProbeHashMap(capacity: hashCapacity, byteQuota: UInt64(hashBytes), slots: storage[2])!)
    ring.initialize(
      to: ProbeRingMap(
        shape: .init(kind: .ring, capacity: 64, elementSize: UInt64(ringElementBytes)),
        byteQuota: UInt64(64 * ringElementBytes),
        slots: storage[3])!)
    for index in 0..<4 { (locks + index).initialize(to: ProbeMapLock()) }
    head.initialize(to: Atomic(0))
    tail.initialize(to: Atomic(0))
    let maps: [ProbeBoundMap] = [
      .elements(array), .elements(perCPU), .hash(hash, key: (11, 22)),
      .ring(ring, head: UnsafePointer(head), tail: UnsafePointer(tail)),
    ]
    for (index, map) in maps.enumerated() {
      bindings.initializeElement(
        at: index, to: ProbeMapBinding(map: map, lock: UnsafePointer(locks + index)))
    }
    frameStorage = .allocate(
      byteCount: Int(ProbeHelperFrames.storageBytes(cpus: 4)!), alignment: 16)
    frames.initialize(to: ProbeHelperFrames(storage: frameStorage, cpus: 4)!)
  }

  deinit {
    for bytes in storage { bytes.deallocate() }
    frameStorage.deallocate()
    array.deallocate()
    perCPU.deallocate()
    hash.deallocate()
    ring.deallocate()
    locks.deallocate()
    head.deallocate()
    tail.deallocate()
    bindings.deallocate()
    frames.deallocate()
  }

  func frame(
    _ hook: ProbeHook = .tracepoint, cpu: UInt64 = 0,
    packet: UnsafeRawBufferPointer = .init(start: nil, count: 0)
  ) -> TestFrame {
    TestFrame(
      ProbeHelperFrame(hook: hook, cpu: cpu, maps: UnsafeBufferPointer(bindings), packet: packet)!)
  }
}

/// A frame the expectation macros can hold.
final class TestFrame {
  var frame: ProbeHelperFrame
  init(_ frame: consuming ProbeHelperFrame) { self.frame = frame }
  var faulted: Bool { frame.faulted }
  var faults: UInt64 { frame.faults }
  func mapLoad(_ map: UInt64, _ element: UInt64, _ offset: UInt64, _ width: UInt64) -> UInt64 {
    frame.mapLoad(map, element, offset, width)
  }
  func mapStore(_ map: UInt64, _ element: UInt64, _ offset: UInt64, _ width: UInt64, _ value: UInt64) {
    frame.mapStore(map, element, offset, width, value)
  }
  func hashLookup(_ map: UInt64, _ key: UInt64, _ missing: UInt64) -> UInt64 {
    frame.hashLookup(map, key, missing)
  }
  func hashInsert(_ map: UInt64, _ key: UInt64, _ value: UInt64) -> UInt64 {
    frame.hashInsert(map, key, value)
  }
  func hashErase(_ map: UInt64, _ key: UInt64) -> UInt64 { frame.hashErase(map, key) }
  func ringEmit(_ map: UInt64, _ words: UInt64, _ a: UInt64, _ b: UInt64, _ c: UInt64, _ d: UInt64)
    -> UInt64
  {
    frame.ringEmit(map, words, a, b, c, d)
  }
  func ringEmitWide(_ map: UInt64, _ words: UInt64, _ word0: UInt64, _ word1: UInt64, _ word2: UInt64, _ word3: UInt64, _ word4: UInt64, _ word5: UInt64, _ word6: UInt64, _ word7: UInt64, _ word8: UInt64, _ word9: UInt64, _ word10: UInt64, _ word11: UInt64, _ word12: UInt64, _ word13: UInt64, _ word14: UInt64, _ word15: UInt64, _ word16: UInt64, _ word17: UInt64, _ word18: UInt64, _ word19: UInt64, _ word20: UInt64, _ word21: UInt64, _ word22: UInt64, _ word23: UInt64, _ word24: UInt64, _ word25: UInt64, _ word26: UInt64, _ word27: UInt64, _ word28: UInt64, _ word29: UInt64, _ word30: UInt64, _ word31: UInt64) -> UInt64 {
    frame.ringEmitWide(map, words, word0, word1, word2, word3, word4, word5, word6, word7, word8, word9, word10, word11, word12, word13, word14, word15, word16, word17, word18, word19, word20, word21, word22, word23, word24, word25, word26, word27, word28, word29, word30, word31)
  }
  func packetRead(_ index: UInt64, _ width: UInt64) -> UInt64 { frame.packetRead(index, width) }
}

final class TestExtents {
  var extents: ProbeImageExtents
  init(_ extents: consuming ProbeImageExtents) { self.extents = extents }
  func insert(image: UInt64, base: UInt64, bytes: UInt64) -> Bool {
    extents.insert(image: image, base: base, bytes: bytes)
  }
  func remove(image: UInt64, base: UInt64) -> Bool { extents.remove(image: image, base: base) }
  func image(containing address: UInt64) -> UInt64 { extents.image(containing: address) }
}

@Test func theHelperVectorHoldsEachHelpersEntryBelowTheText() {
  let page = UnsafeMutableRawBufferPointer.allocate(
    byteCount: Int(ProbeHelperVector.pageBytes), alignment: 4096)
  defer { page.deallocate() }
  for index in page.indices { page[index] = 0xaa }
  #expect(ProbeHelperVector.fill(page, stackGuard: 0x1122_3344_5566_7700, stackFailure: 0x9000) { 0x1000 + $0.rawValue * 0x40 })
  var seen = Set<UInt64>()
  for helper in ProbeHelper.allCases {
    let slot = Int(ProbeHelperVector.pageBytes - ProbeHelperVector.distanceBelowText(helper))
    #expect(page.loadUnaligned(fromByteOffset: slot, as: UInt64.self).littleEndian
      == 0x1000 + helper.rawValue * 0x40)
    seen.insert(UInt64(slot))
  }
  #expect(seen.count == ProbeHelper.allCases.count)
  #expect(page.loadUnaligned(
    fromByteOffset: Int(ProbeHelperVector.guardSlot * ProbeHelperVector.slotBytes), as: UInt64.self
  ).littleEndian == 0x1122_3344_5566_7700)
  #expect(page.loadUnaligned(
    fromByteOffset: Int(ProbeHelperVector.failureSlot * ProbeHelperVector.slotBytes), as: UInt64.self
  ).littleEndian == 0x9000)
  // Nothing after the helper, guard and failure slots is a value a probe
  // could load or jump through.
  var slot = ProbeHelperVector.failureSlot + 1
  while slot * ProbeHelperVector.slotBytes < ProbeHelperVector.pageBytes {
    #expect(page.loadUnaligned(fromByteOffset: Int(slot * ProbeHelperVector.slotBytes), as: UInt64.self) == 0)
    slot += 1
  }

  // A missing entry, or storage that is not the page, fills nothing.
  #expect(!ProbeHelperVector.fill(page, stackGuard: 0x1122_3344_5566_7700, stackFailure: 0x9000) { $0 == .ringEmit ? 0 : 0x1000 })
  let short = UnsafeMutableRawBufferPointer(rebasing: page[0..<64])
  #expect(!ProbeHelperVector.fill(short, stackGuard: 0x1122_3344_5566_7700, stackFailure: 0x9000) { _ in 0x1000 })
}

@Test func arrayHelpersLoadWhatWasStoredAndFaultOutsideTheMap() {
  let maps = HelperMaps()
  let frame = maps.frame()
  frame.mapStore(0, 3, 0, 4, 0xaabb_ccdd_1122_3344)
  #expect(frame.mapLoad(0, 3, 0, 4) == 0x1122_3344)
  #expect(frame.mapLoad(0, 3, 0, 2) == 0x3344)
  #expect(frame.mapLoad(0, 3, 2, 2) == 0x1122)
  #expect(frame.mapLoad(0, 3, 3, 1) == 0x11)
  #expect(frame.mapLoad(0, 4, 0, 4) == 0)
  #expect(maps.storage[0][12] == 0x44)
  var clean = frame.faulted
  #expect(!clean)

  // Every access the verifier would have refused faults and changes nothing.
  let before = Array(maps.storage[0])
  let refused: [(UInt64, UInt64, UInt64, UInt64)] = [
    (0, 16, 0, 4), (0, 3, 2, 4), (0, 3, 0, 8), (0, 3, 0, 3), (0, 3, 0, 0), (2, 0, 0, 4),
    (3, 0, 0, 4), (4, 0, 0, 4), (UInt64.max, 0, 0, 1), (0, UInt64.max, 0, 1),
    (0, 0, UInt64.max, 1),
  ]
  for (map, element, offset, width) in refused {
    let frame = maps.frame()
    #expect(frame.mapLoad(map, element, offset, width) == 0)
    clean = frame.faulted
    #expect(clean)
    let storing = maps.frame()
    storing.mapStore(map, element, offset, width, UInt64.max)
    clean = storing.faulted
    #expect(clean)
  }
  #expect(Array(maps.storage[0]) == before)

  // A filter reads its declared maps but cannot mutate them.
  let filter = maps.frame(.packet)
  #expect(filter.mapLoad(0, 3, 0, 4) == 0x1122_3344)
  clean = filter.faulted
  #expect(!clean)
  filter.mapStore(0, 3, 0, 4, 0xffff_ffff)
  clean = filter.faulted
  #expect(clean)
  #expect(frame.mapLoad(0, 3, 0, 4) == 0x1122_3344)
}

@Test func perCPUArraysKeepOneCopyPerCPU() {
  let maps = HelperMaps()
  for cpu: UInt64 in 0..<4 {
    let frame = maps.frame(cpu: cpu)
    frame.mapStore(1, 5, 0, 8, 100 + cpu)
    let faulted = frame.faulted
    #expect(!faulted)
  }
  for cpu: UInt64 in 0..<4 {
    let frame = maps.frame(cpu: cpu)
    #expect(frame.mapLoad(1, 5, 0, 8) == 100 + cpu)
  }
  // A CPU the map has no copy for.
  let frame = maps.frame(cpu: 4)
  #expect(frame.mapLoad(1, 5, 0, 8) == 0)
  let faulted = frame.faulted
  #expect(faulted)
}

@Test func hashHelpersInsertLookUpAndErase() {
  let maps = HelperMaps()
  let frame = maps.frame()
  #expect(frame.hashLookup(2, 7, 99) == 99)
  #expect(frame.hashInsert(2, 7, 70) == 1)
  #expect(frame.hashInsert(2, 8, 80) == 1)
  #expect(frame.hashLookup(2, 7, 99) == 70)
  #expect(frame.hashInsert(2, 7, 71) == 1)
  #expect(frame.hashLookup(2, 7, 99) == 71)
  #expect(frame.hashErase(2, 7) == 1)
  #expect(frame.hashErase(2, 7) == 0)
  #expect(frame.hashLookup(2, 7, 99) == 99)
  #expect(frame.hashLookup(2, 8, 99) == 80)

  // A table with no room says so; that is an answer, not a fault.
  var stored: UInt64 = 0
  var key: UInt64 = 1000
  while key < 1000 + 4 * maps.hash.pointee.capacity {
    stored += frame.hashInsert(2, key, key)
    key += 1
  }
  #expect(stored > 0 && stored < maps.hash.pointee.capacity)
  #expect(frame.hashInsert(2, 5_000_000, 1) == 0 || stored < maps.hash.pointee.capacity - 1)
  var clean = frame.faulted
  #expect(!clean)

  // Not a hash table, or a mutation at a filter hook. The filter may read
  // the table its attachment declares.
  #expect(frame.hashLookup(0, 7, 99) == 0)
  clean = frame.faulted
  #expect(clean)
  let filterMaps = HelperMaps()
  let writer = filterMaps.frame()
  #expect(writer.hashInsert(2, 9, 9) == 1)
  let filter = filterMaps.frame(.endpoint)
  #expect(filter.hashLookup(2, 9, 99) == 9)
  clean = filter.faulted
  #expect(!clean)
  #expect(filter.hashInsert(2, 10, 10) == 0)
  #expect(filter.hashErase(2, 9) == 0)
  clean = filter.faulted
  #expect(clean)
  let reader = filterMaps.frame()
  #expect(reader.hashLookup(2, 9, 99) == 9)
}

@Test func theKeyedHashDependsOnTheMapsKey() {
  var differing = 0
  var buckets = [Int](repeating: 0, count: 64)
  for word: UInt64 in 0..<6400 {
    let first = probeKeyedHash(word, key: (1, 2))
    #expect(first == probeKeyedHash(word, key: (1, 2)))
    if first != probeKeyedHash(word, key: (1, 3)) { differing += 1 }
    if first & 63 != probeKeyedHash(word, key: (2, 2)) & 63 { differing += 1 }
    buckets[Int(first & 63)] += 1
  }
  // Another key moves nearly every word, and consecutive words spread over
  // the table instead of filling one collision window.
  #expect(differing > 12_000)
  #expect(buckets.max()! < 3 * 100 && buckets.min()! > 100 / 3)
}

@Test func ringEmitPublishesWholeRecordsAndDropsWhenFull() {
  let maps = HelperMaps()
  let frame = maps.frame()
  #expect(frame.ringEmit(3, 3, 0x0102_0304_0506_0708, 22, 33, 44) == 1)
  #expect(maps.head.pointee.load(ordering: .relaxed) == 1)
  #expect(maps.storage[3].loadUnaligned(fromByteOffset: 0, as: UInt64.self).littleEndian
    == 0x0102_0304_0506_0708)
  #expect(maps.storage[3].loadUnaligned(fromByteOffset: 8, as: UInt64.self) == 22)
  #expect(maps.storage[3].loadUnaligned(fromByteOffset: 16, as: UInt64.self) == 33)

  var emitted: UInt64 = 1
  for record: UInt64 in 0..<200 { emitted += frame.ringEmit(3, 3, record, 0, 0, 0) }
  #expect(emitted == maps.ring.pointee.capacity)
  #expect(maps.head.pointee.load(ordering: .relaxed) == emitted)
  var clean = frame.faulted
  #expect(!clean)

  // The consumer releases records; the ring takes that many more.
  maps.tail.pointee.store(10, ordering: .relaxed)
  var more: UInt64 = 0
  for record: UInt64 in 0..<200 { more += frame.ringEmit(3, 3, record, 0, 0, 0) }
  #expect(more == 10)

  // A record of another size than the ring's, or not a ring.
  for (map, words): (UInt64, UInt64) in [(3, 2), (3, 4), (3, 0), (3, 5), (0, 3), (9, 3)] {
    let frame = maps.frame()
    #expect(frame.ringEmit(map, words, 1, 2, 3, 4) == 0)
    clean = frame.faulted
    #expect(clean)
  }
  let filter = maps.frame(.packet)
  #expect(filter.ringEmit(3, 3, 1, 2, 3, 4) == 0)
  clean = filter.faulted
  #expect(clean)
  #expect(maps.head.pointee.load(ordering: .relaxed) == emitted + 10)
}


@Test func wideRingEmitPublishesAComplete256ByteRecordAtomically() {
  let maps = HelperMaps(ringElementBytes: 256)
  let frame = maps.frame()
  #expect(frame.ringEmitWide(3, 32, UInt64(0), UInt64(1), UInt64(2), UInt64(3), UInt64(4), UInt64(5), UInt64(6), UInt64(7), UInt64(8), UInt64(9), UInt64(10), UInt64(11), UInt64(12), UInt64(13), UInt64(14), UInt64(15), UInt64(16), UInt64(17), UInt64(18), UInt64(19), UInt64(20), UInt64(21), UInt64(22), UInt64(23), UInt64(24), UInt64(25), UInt64(26), UInt64(27), UInt64(28), UInt64(29), UInt64(30), UInt64(31)) == 1)
  #expect(maps.head.pointee.load(ordering: .relaxed) == 1)
  for index in 0..<32 {
    #expect(maps.storage[3].loadUnaligned(fromByteOffset: index * 8, as: UInt64.self) == UInt64(index))
  }
  #expect(!frame.faulted)

  let short = maps.frame()
  #expect(short.ringEmitWide(3, 31, UInt64(0), UInt64(1), UInt64(2), UInt64(3), UInt64(4), UInt64(5), UInt64(6), UInt64(7), UInt64(8), UInt64(9), UInt64(10), UInt64(11), UInt64(12), UInt64(13), UInt64(14), UInt64(15), UInt64(16), UInt64(17), UInt64(18), UInt64(19), UInt64(20), UInt64(21), UInt64(22), UInt64(23), UInt64(24), UInt64(25), UInt64(26), UInt64(27), UInt64(28), UInt64(29), UInt64(30), UInt64(31)) == 0)
  #expect(short.faulted)
  #expect(maps.head.pointee.load(ordering: .relaxed) == 1)
}

@Test func ringEmissionUsesCeilingWordsForByteExactRecords() {
  let maps = HelperMaps(ringElementBytes: 255)
  let frame = maps.frame()
  #expect(frame.ringEmitWide(3, 32, UInt64(0), UInt64(0), UInt64(0), UInt64(0), UInt64(0), UInt64(0), UInt64(0), UInt64(0), UInt64(0), UInt64(0), UInt64(0), UInt64(0), UInt64(0), UInt64(0), UInt64(0), UInt64(0), UInt64(0), UInt64(0), UInt64(0), UInt64(0), UInt64(0), UInt64(0), UInt64(0), UInt64(0), UInt64(0), UInt64(0), UInt64(0), UInt64(0), UInt64(0), UInt64(0), UInt64(0), UInt64(0x0001_0000_0000_0000)) == 1)
  #expect(maps.head.pointee.load(ordering: .relaxed) == 1)
  // Byte 254 is byte six of word 31; byte 255 is outside the fixed record and
  // must remain the zeroed backing byte rather than receiving ignored data.
  #expect(maps.storage[3][254] == 1)
  #expect(maps.storage[3][255] == 0)
  #expect(!frame.faulted)

  let narrow = HelperMaps(ringElementBytes: 9)
  let small = narrow.frame()
  #expect(small.ringEmit(3, 2, 0x0807_0605_0403_0201, 0x0011_100f_0e0d_0c09, 0, 0) == 1)
  #expect(narrow.storage[3][0] == 1)
  #expect(narrow.storage[3][8] == 9)
  #expect(narrow.storage[3][9] == 0)
  #expect(!small.faulted)
}

@Test func packetReadIsBigEndianAndZeroPastTheEnd() {
  let maps = HelperMaps()
  let bytes: [UInt8] = [0x45, 1, 2, 3, 4, 5, 6, 7, 8, 9]
  bytes.withUnsafeBytes { packet in
    let frame = maps.frame(.packet, packet: packet)
    #expect(frame.packetRead(0, 1) == 0x45)
    #expect(frame.packetRead(1, 2) == 0x0102)
    #expect(frame.packetRead(1, 4) == 0x0102_0304)
    #expect(frame.packetRead(2, 8) == 0x0203_0405_0607_0809)
    #expect(frame.packetRead(3, 8) == 0)
    #expect(frame.packetRead(10, 1) == 0)
    #expect(frame.packetRead(UInt64.max, 8) == 0)
    var clean = frame.faulted
    #expect(!clean)
    #expect(frame.packetRead(0, 3) == 0)
    clean = frame.faulted
    #expect(clean)
    let endpoint = maps.frame(.endpoint, packet: packet)
    #expect(endpoint.packetRead(9, 1) == 9)
    let tracing = maps.frame(.tracepoint, packet: packet)
    #expect(tracing.packetRead(0, 1) == 0)
    clean = tracing.faulted
    #expect(clean)
  }
}

/// A hit that interrupts a helper holding a map on its own CPU cannot wait
/// for it: its access fails the hit and the map is as the holder left it.
/// A holder on another CPU that never leaves fails the hit too.
@Test func aHeldMapFailsTheHitInsteadOfBlockingIt() {
  let maps = HelperMaps()
  let frame = maps.frame(cpu: 2)
  frame.mapStore(0, 1, 0, 4, 5)
  for holder: UInt64 in [2, 0] {
    let heldholder = maps.locks.pointee.acquire(cpu: holder)
    #expect(heldholder)
    let nested = maps.frame(cpu: 2)
    nested.mapStore(0, 1, 0, 4, 6)
    #expect(nested.mapLoad(0, 1, 0, 4) == 0)
    let faults = nested.faults
    #expect(faults == 2)
    // Per-CPU maps need no lock: the nested hit still reaches its own copy.
    let heldSecond = (maps.locks + 1).pointee.acquire(cpu: holder)
    #expect(heldSecond)
    nested.mapStore(1, 0, 0, 8, 9)
    #expect(nested.mapLoad(1, 0, 0, 8) == 9)
    (maps.locks + 1).pointee.release()
    maps.locks.pointee.release()
  }
  #expect(frame.mapLoad(0, 1, 0, 4) == 5)
  for (index, map): (Int, UInt64) in [(2, 2), (3, 3)] {
    let held2 = (maps.locks + index).pointee.acquire(cpu: 2)
    #expect(held2)
    let nested = maps.frame(cpu: 2)
    #expect(nested.hashInsert(map, 1, 1) == 0 && nested.ringEmit(map, 3, 1, 1, 1, 1) == 0)
    let faulted = nested.faulted
    #expect(faulted)
    (maps.locks + index).pointee.release()
  }
  let faulted = frame.faulted
  #expect(!faulted)
}

@Test func theCurrentFrameFollowsNestedHitsPerCPU() {
  let maps = HelperMaps()
  let frames = maps.frames
  #expect(frames.pointee.current(cpu: 1) == nil)
  let outer = maps.frame(cpu: 1)
  let other = maps.frame(cpu: 3)
  let word = frames.pointee.run(&outer.frame) {
    let outerFrame = frames.pointee.current(cpu: 1)
    #expect(outerFrame != nil && frames.pointee.current(cpu: 3) == nil)
    outerFrame?.pointee.mapStore(0, 2, 0, 4, 77)
    let inner = maps.frame(.packet, cpu: 1)
    let innerWord = frames.pointee.run(&inner.frame) {
      #expect(frames.pointee.current(cpu: 1) != outerFrame)
      #expect(frames.pointee.current(cpu: 1)?.pointee.hook == .packet)
      return 1
    }
    #expect(innerWord == 1)
    #expect(frames.pointee.current(cpu: 1) == outerFrame)
    _ = frames.pointee.run(&other.frame) {
      #expect(frames.pointee.current(cpu: 3)?.pointee.cpu == 3)
      return 0
    }
    return 0x504
  }
  #expect(word == 0x504)
  #expect(frames.pointee.current(cpu: 1) == nil && frames.pointee.current(cpu: 3) == nil)
  #expect(frames.pointee.current(cpu: 4) == nil)

  // A fault makes the hit fail whatever the image returned, and so does a
  // CPU the table has no slot for, whose image is never entered.
  let faulting = maps.frame(cpu: 1)
  let failed = frames.pointee.run(&faulting.frame) {
    _ = frames.pointee.current(cpu: 1)?.pointee.mapLoad(0, 99, 0, 4)
    return 1
  }
  #expect(ProbeNativeVerdict.decode(failed) == nil)
  var entered = false
  let outside = maps.frame(cpu: 9)
  let refused = frames.pointee.run(&outside.frame) {
    entered = true
    return 1
  }
  #expect(ProbeNativeVerdict.decode(refused) == nil && !entered)
  #expect(frames.pointee.current(cpu: 1) == nil)
}

@Test func aTrapAddressFindsTheImageWhoseTextHoldsIt() {
  let storage = UnsafeMutableRawBufferPointer.allocate(
    byteCount: Int(ProbeImageExtents.storageBytes(capacity: 4)!), alignment: 8)
  defer { storage.deallocate() }
  let extents = TestExtents(ProbeImageExtents(storage: storage)!)
  #expect(extents.image(containing: 0x5000) == 0)
  #expect(extents.insert(image: 7, base: 0x5000, bytes: 0x2000))
  #expect(extents.insert(image: 8, base: 0x1000, bytes: 0x1000))
  #expect(extents.insert(image: 9, base: 0x9000, bytes: 0x10))
  for (address, image): (UInt64, UInt64) in [
    (0x5000, 7), (0x6fff, 7), (0x7000, 0), (0x4fff, 0), (0x1000, 8), (0x1fff, 8), (0x2000, 0),
    (0xfff, 0), (0x9000, 9), (0x900f, 9), (0x9010, 0), (0, 0), (UInt64.max, 0),
  ] {
    #expect(extents.image(containing: address) == image)
  }
  // Overlaps, empty or wrapping extents and a full table are refused.
  for (base, bytes): (UInt64, UInt64) in [
    (0x5000, 0x10), (0x4fff, 2), (0x6fff, 0x10), (0x800, 0x1000), (0x3000, 0),
    (UInt64.max - 1, 4),
  ] {
    #expect(!extents.insert(image: 10, base: base, bytes: bytes))
  }
  #expect(!extents.insert(image: 0, base: 0x3000, bytes: 0x10))
  #expect(extents.insert(image: 10, base: 0x3000, bytes: 0x10))
  #expect(!extents.insert(image: 11, base: 0x20000, bytes: 0x10))
  // Removing needs the image that owns the extent.
  #expect(!extents.remove(image: 8, base: 0x5000))
  #expect(!extents.remove(image: 7, base: 0x5001))
  #expect(extents.remove(image: 7, base: 0x5000))
  #expect(extents.image(containing: 0x5800) == 0)
  #expect(extents.image(containing: 0x1800) == 8 && extents.image(containing: 0x9008) == 9)
  #expect(extents.insert(image: 11, base: 0x5800, bytes: 0x100))
  #expect(extents.image(containing: 0x5800) == 11)
}

/// A packet whose owner gives only bounded reads, the way the network
/// worker's filter context does.
private struct OwnedPacket {
  let bytes: [UInt8]
  var reads = 0
}

@Test func aPacketHeldByItsOwnerIsReadThroughTheOwnersAccessor() {
  let maps = HelperMaps()
  var owned = OwnedPacket(bytes: [0x45, 1, 2, 3, 4, 5, 6, 7, 8, 9])
  withUnsafeMutablePointer(to: &owned) { owner in
    let packet = ProbePacket(owner: UnsafeRawPointer(owner)) { owner, index, width, value in
      let owned = UnsafeMutableRawPointer(mutating: owner).assumingMemoryBound(
        to: OwnedPacket.self)
      owned.pointee.reads += 1
      let bytes = owned.pointee.bytes
      guard index <= UInt64(bytes.count), width <= UInt64(bytes.count) - index else {
        return false
      }
      var word: UInt64 = 0
      for offset in 0..<width { word = word << 8 | UInt64(bytes[Int(index + offset)]) }
      value.pointee = word
      return true
    }
    let frame = TestFrame(
      ProbeHelperFrame(
        hook: .packet, cpu: 0, maps: UnsafeBufferPointer(maps.bindings), packet: packet)!)
    // The same answers as for contiguous bytes: big-endian, zero past the
    // end, and a width no helper has faults without asking the owner.
    #expect(frame.packetRead(0, 1) == 0x45)
    #expect(frame.packetRead(1, 4) == 0x0102_0304)
    #expect(frame.packetRead(3, 8) == 0)
    #expect(!frame.faulted)
    #expect(owner.pointee.reads == 3)
    #expect(frame.packetRead(0, 3) == 0)
    #expect(frame.faulted)
    #expect(owner.pointee.reads == 3)
    // A hook with no packet never reaches the owner.
    let tracing = TestFrame(
      ProbeHelperFrame(
        hook: .tracepoint, cpu: 0, maps: UnsafeBufferPointer(maps.bindings), packet: packet)!)
    #expect(tracing.packetRead(0, 1) == 0)
    #expect(tracing.faulted)
    #expect(owner.pointee.reads == 3)
  }
  #expect(ProbePacket.none.read(at: 0, width: 1) == nil)
}

/// SipHash with one compression round and three finalization rounds, written
/// from the algorithm's description over a byte message.
private func referenceSipHash13(_ message: [UInt8], key: (UInt64, UInt64)) -> UInt64 {
  var v: [UInt64] = [
    key.0 ^ 0x736f_6d65_7073_6575, key.1 ^ 0x646f_7261_6e64_6f6d,
    key.0 ^ 0x6c79_6765_6e65_7261, key.1 ^ 0x7465_6462_7974_6573,
  ]
  func rotl(_ x: UInt64, _ b: UInt64) -> UInt64 { (x << b) | (x >> (64 - b)) }
  func round() {
    v[0] &+= v[1]; v[1] = rotl(v[1], 13); v[1] ^= v[0]; v[0] = rotl(v[0], 32)
    v[2] &+= v[3]; v[3] = rotl(v[3], 16); v[3] ^= v[2]
    v[0] &+= v[3]; v[3] = rotl(v[3], 21); v[3] ^= v[0]
    v[2] &+= v[1]; v[1] = rotl(v[1], 17); v[1] ^= v[2]; v[2] = rotl(v[2], 32)
  }
  var padded = message
  while padded.count % 8 != 7 { padded.append(0) }
  padded.append(UInt8(truncatingIfNeeded: message.count))
  for block in stride(from: 0, to: padded.count, by: 8) {
    var m: UInt64 = 0
    for byte in 0..<8 { m |= UInt64(padded[block + byte]) << UInt64(8 * byte) }
    v[3] ^= m
    round()
    v[0] ^= m
  }
  v[2] ^= 0xff
  round(); round(); round()
  return v[0] ^ v[1] ^ v[2] ^ v[3]
}

@Test func theKeyedHashOfAWordIsSipHashOfItsLittleEndianBytes() {
  var word: UInt64 = 0x9e37_79b9_7f4a_7c15
  for step in 0..<512 as Range<UInt64> {
    word = word &* 6_364_136_223_846_793_005 &+ step
    let key = (word ^ 0x0706_0504_0302_0100, ~word &+ step)
    let bytes = (0..<8).map { UInt8(truncatingIfNeeded: word >> UInt64(8 * $0)) }
    #expect(probeKeyedHash(word, key: key) == referenceSipHash13(bytes, key: key))
  }
}
