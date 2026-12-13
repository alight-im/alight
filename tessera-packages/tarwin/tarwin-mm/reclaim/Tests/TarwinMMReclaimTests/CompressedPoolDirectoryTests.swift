import TarwinMM
import TarwinMMReclaim
import Testing

private func withDirectory(
  _ slots: Int, _ body: (inout CompressedPoolDirectory) -> Void
) {
  var storage = [SegmentRecord](repeating: SegmentRecord(), count: slots)
  storage.withUnsafeMutableBufferPointer { buffer in
    var directory = CompressedPoolDirectory(records: buffer)
    body(&directory)
  }
}

@Test func registrationLifecycleAndAccounting() {
  withDirectory(4) { directory in
    let observedDirectory17 = directory.register(capacity: 0) == nil
    #expect(observedDirectory17)
    guard let a = directory.register(capacity: 4096),
      let b = directory.register(capacity: 8192)
    else { Issue.record(); return }
    #expect(a != b)
    let observedDirectory22 = directory.segmentCount == 2
    #expect(observedDirectory22)
    // Accounting is maintained incrementally, matching reported totals.
    directory.noteStored(a, liveBytes: 1000, pageCount: 3)
    directory.noteStored(b, liveBytes: 2000, pageCount: 5)
    let observedDirectory26 = directory.totalLiveBytes == 3000
    #expect(observedDirectory26)
    let observedDirectory27 = directory.totalPages == 8
    #expect(observedDirectory27)
    // Reporting totals again replaces rather than adds.
    directory.noteStored(a, liveBytes: 500, pageCount: 1)
    let observedDirectory30 = directory.totalLiveBytes == 2500
    #expect(observedDirectory30)
    let observedDirectory31 = directory.totalPages == 6
    #expect(observedDirectory31)
    // A non-empty segment cannot retire; an empty one can.
    let observedDirectory33 = directory.retire(a) == false
    #expect(observedDirectory33)
    directory.noteStored(a, liveBytes: 0, pageCount: 0)
    let observedDirectory35 = directory.retire(a) == true
    #expect(observedDirectory35)
    let observedDirectory36 = directory.segmentCount == 1
    #expect(observedDirectory36)
    // And its slot is reused by a later registration.
    let observedDirectory38 = directory.register(capacity: 1024) == a
    #expect(observedDirectory38)
  }
}

/// The backing provider publishes stable segment identities and absolute
/// totals; the directory consumes fixed record indices. The production
/// adapter must translate that namespace exactly and refuse evidence that
/// would truncate or corrupt a record.
@Test func providerAccountingMirrorsOnlyTheMatchingSegmentExactly() {
  let records = UnsafeMutableBufferPointer<SegmentRecord>.allocate(capacity: 1)
  records.initialize(repeating: SegmentRecord())
  let directoryPointer = UnsafeMutablePointer<CompressedPoolDirectory>.allocate(capacity: 1)
  var directory = CompressedPoolDirectory(records: records)
  guard let index = directory.register(capacity: 4096) else {
    Issue.record("directory registration refused")
    records.deinitialize()
    records.deallocate()
    directoryPointer.deallocate()
    return
  }
  directoryPointer.initialize(to: consume directory)
  defer {
    directoryPointer.deinitialize(count: 1)
    directoryPointer.deallocate()
    records.deinitialize()
    records.deallocate()
  }

  let accounting = compressedPoolDirectoryAccounting(
    directory: directoryPointer, directorySegment: index, segmentIdentity: 41)
  accounting(41, 1200, 3)
  let observedPointerNoncopyable79 = directoryPointer.pointee.record(index)?.liveBytes == 1200
  #expect(observedPointerNoncopyable79)
  let observedPointerNoncopyable80 = directoryPointer.pointee.record(index)?.pageCount == 3
  #expect(observedPointerNoncopyable80)
  let observedPointerNoncopyable81 = directoryPointer.pointee.totalLiveBytes == 1200
  #expect(observedPointerNoncopyable81)
  let observedPointerNoncopyable82 = directoryPointer.pointee.totalPages == 3
  #expect(observedPointerNoncopyable82)

  // Absolute reports replace rather than accumulate.
  accounting(41, 800, 2)
  let observedPointerNoncopyable86 = directoryPointer.pointee.totalLiveBytes == 800
  #expect(observedPointerNoncopyable86)
  let observedPointerNoncopyable87 = directoryPointer.pointee.totalPages == 2
  #expect(observedPointerNoncopyable87)

  // A different segment identity and unrepresentable totals are evidence
  // for some other record or a corrupt publisher, never for truncation here.
  accounting(42, 10, 1)
  accounting(41, UInt64(UInt32.max) + 1, 2)
  accounting(41, 800, UInt64(UInt32.max) + 1)
  let observedPointerNoncopyable94 = directoryPointer.pointee.record(index)?.liveBytes == 800
  #expect(observedPointerNoncopyable94)
  let observedPointerNoncopyable95 = directoryPointer.pointee.record(index)?.pageCount == 2
  #expect(observedPointerNoncopyable95)
}

@Test func storeSegmentIsBestFitWithinCapacity() {
  withDirectory(4) { directory in
    guard let small = directory.register(capacity: 4096),
      let large = directory.register(capacity: 16384)
    else { Issue.record(); return }
    // Both empty: the small segment is the tighter fit for a small page.
    let observedDirectory94 = directory.pickStoreSegment(pageBytes: 1000) == small
    #expect(observedDirectory94)
    // A page that fits only the large one goes there.
    let observedDirectory96 = directory.pickStoreSegment(pageBytes: 5000) == large
    #expect(observedDirectory96)
    // A page that fits neither goes nowhere.
    let observedDirectory98 = directory.pickStoreSegment(pageBytes: 20000) == nil
    #expect(observedDirectory98)
    // As the small one fills, pages spill to the larger.
    directory.noteStored(small, liveBytes: 3500, pageCount: 4)
    let observedDirectory101 = directory.pickStoreSegment(pageBytes: 1000) == large
    #expect(observedDirectory101)
    let observedDirectory102 = directory.pickStoreSegment(pageBytes: 400) == small
    #expect(observedDirectory102)
    // Sealed segments accept nothing.
    let observedDirectory104 = directory.seal(small) == true
    #expect(observedDirectory104)
    let observedDirectory105 = directory.pickStoreSegment(pageBytes: 400) == large
    #expect(observedDirectory105)
    // The scan cost is the pool's segments, never memory.
    let observedDirectory107 = directory.lastStoreProbes <= 4
    #expect(observedDirectory107)
  }
}

@Test func compactionVictimIsTheEmptiestSegment() {
  withDirectory(4) { directory in
    guard let a = directory.register(capacity: 4096),
      let b = directory.register(capacity: 4096),
      let c = directory.register(capacity: 4096)
    else { Issue.record(); return }
    directory.noteStored(a, liveBytes: 3000, pageCount: 10)
    directory.noteStored(b, liveBytes: 500, pageCount: 2)
    directory.noteStored(c, liveBytes: 2000, pageCount: 8)
    // The least-utilized non-empty segment is the victim.
    let observedDirectory121 = directory.pickCompactionVictim() == b
    #expect(observedDirectory121)
    // A segment being compacted is never re-picked.
    let observedDirectory123 = directory.beginCompaction(b, epoch: 1) == true
    #expect(observedDirectory123)
    let observedDirectory124 = directory.pickCompactionVictim() == c
    #expect(observedDirectory124)
    // Empty segments are nobody's victim.
    directory.noteStored(a, liveBytes: 0, pageCount: 0)
    directory.noteStored(c, liveBytes: 0, pageCount: 0)
    let observedDirectory128 = directory.pickCompactionVictim() == nil
    #expect(observedDirectory128)
  }
}

@Test func swapVictimIsTheColdestSegment() {
  let thresholds = machineColdnessThresholds()
  withDirectory(4) { directory in
    guard let warm = directory.register(capacity: 4096),
      let cold = directory.register(capacity: 4096),
      let coldest = directory.register(capacity: 4096)
    else { Issue.record(); return }
    for segment in [warm, cold, coldest] {
      directory.noteStored(segment, liveBytes: 2000, pageCount: 5)
    }
    // Coldness is a low age: the coldest block is the smallest age.
    directory.noteColdestAge(warm, age: 200)
    directory.noteColdestAge(cold, age: thresholds.coldest)
    directory.noteColdestAge(coldest, age: thresholds.coldest > 3 ? thresholds.coldest - 3 : 0)
    // Only segments at the coldest class are swap victims at all, and the
    // smaller age wins.
    let observedDirectory148 = directory.pickSwapVictim(thresholds: thresholds) == coldest
    #expect(observedDirectory148)
    directory.noteColdestAge(coldest, age: 250)
    let observedDirectory150 = directory.pickSwapVictim(thresholds: thresholds) == cold
    #expect(observedDirectory150)
    // Warmed up entirely: no victim.
    directory.noteColdestAge(cold, age: 100)
    let observedDirectory153 = directory.pickSwapVictim(thresholds: thresholds) == nil
    #expect(observedDirectory153)
    // The ladder's estimate counts exactly the swappable segments' pages.
    directory.noteColdestAge(cold, age: thresholds.coldest)
    directory.noteColdestAge(coldest, age: thresholds.coldest)
    let observedDirectory157 = directory.swappablePages(thresholds: thresholds) == 10
    #expect(observedDirectory157)
    // Swapped segments leave the rotation.
    let observedDirectory159 = directory.noteSwapped(cold) == true
    #expect(observedDirectory159)
    let observedDirectory160 = directory.swappablePages(thresholds: thresholds) == 5
    #expect(observedDirectory160)
    let observedDirectory161 = directory.pickSwapVictim(thresholds: thresholds) == coldest
    #expect(observedDirectory161)
  }
}

@Test func equalColdnessPrefersEmptierSegmentForSwap() {
  let thresholds = machineColdnessThresholds()
  withDirectory(3) { directory in
    guard let full = directory.register(capacity: 4096),
      let empty = directory.register(capacity: 4096)
    else { Issue.record(); return }
    directory.noteStored(full, liveBytes: 3900, pageCount: 20)
    directory.noteStored(empty, liveBytes: 400, pageCount: 2)
    directory.noteColdestAge(full, age: thresholds.coldest)
    directory.noteColdestAge(empty, age: thresholds.coldest)
    let observedDirectory175 = directory.pickSwapVictim(thresholds: thresholds) == empty
    #expect(observedDirectory175)
  }
}

/// Multi-segment provider accounting joins stable identities to their own
/// fixed directory records. Unknown identities are still ignored, and the
/// lookup remains the fixed pool population rather than memory history.
@Test func providerAccountingRoutesPopulationIdentitiesExactly() {
  let records = UnsafeMutableBufferPointer<SegmentRecord>.allocate(capacity: 2)
  records.initialize(repeating: SegmentRecord())
  let directoryPointer = UnsafeMutablePointer<CompressedPoolDirectory>.allocate(capacity: 1)
  var directory = CompressedPoolDirectory(records: records)
  guard let firstIndex = directory.register(capacity: 4096),
    let secondIndex = directory.register(capacity: 4096)
  else {
    Issue.record("directory registration refused")
    records.deinitialize()
    records.deallocate()
    directoryPointer.deallocate()
    return
  }
  directoryPointer.initialize(to: consume directory)
  defer {
    directoryPointer.deinitialize(count: 1)
    directoryPointer.deallocate()
    records.deinitialize()
    records.deallocate()
  }

  let firstStorage = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
  let secondStorage = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
  let firstSlots = UnsafeMutablePointer<CompressedSlot>.allocate(capacity: 2)
  let secondSlots = UnsafeMutablePointer<CompressedSlot>.allocate(capacity: 2)
  firstSlots.initialize(repeating: CompressedSlot(), count: 2)
  secondSlots.initialize(repeating: CompressedSlot(), count: 2)
  let first = UnsafeMutablePointer<CompressedSegment>.allocate(capacity: 1)
  let second = UnsafeMutablePointer<CompressedSegment>.allocate(capacity: 1)
  defer {
    first.deinitialize(count: 1)
    second.deinitialize(count: 1)
    first.deallocate()
    second.deallocate()
    firstSlots.deinitialize(count: 2)
    secondSlots.deinitialize(count: 2)
    firstSlots.deallocate()
    secondSlots.deallocate()
    firstStorage.deallocate()
    secondStorage.deallocate()
  }
  first.initialize(
    to: CompressedSegment(
      identity: 71,
      storage: UnsafeMutableBufferPointer(start: firstStorage, count: 4096),
      slots: UnsafeMutableBufferPointer(start: firstSlots, count: 2))!)
  second.initialize(
    to: CompressedSegment(
      identity: 97,
      storage: UnsafeMutableBufferPointer(start: secondStorage, count: 4096),
      slots: UnsafeMutableBufferPointer(start: secondSlots, count: 2))!)

  var references = [
    CompressedPoolReference(directoryIndex: firstIndex, segment: first),
    CompressedPoolReference(directoryIndex: secondIndex, segment: second),
  ]
  references.withUnsafeMutableBufferPointer { referenceBuffer in
    guard let population = CompressedPoolReferences(references: referenceBuffer) else {
      Issue.record("population initialization refused")
      return
    }
    let accounting = compressedPoolDirectoryAccounting(
      directory: directoryPointer, population: population)
    accounting(71, 1000, 1)
    accounting(97, 2000, 2)
    accounting(42, 4000, 4)
    let observedPointerNoncopyable279 = directoryPointer.pointee.record(firstIndex)?.liveBytes == 1000
    #expect(observedPointerNoncopyable279)
    let observedPointerNoncopyable280 = directoryPointer.pointee.record(firstIndex)?.pageCount == 1
    #expect(observedPointerNoncopyable280)
    let observedPointerNoncopyable281 = directoryPointer.pointee.record(secondIndex)?.liveBytes == 2000
    #expect(observedPointerNoncopyable281)
    let observedPointerNoncopyable282 = directoryPointer.pointee.record(secondIndex)?.pageCount == 2
    #expect(observedPointerNoncopyable282)
    let observedPointerNoncopyable283 = directoryPointer.pointee.totalLiveBytes == 3000
    #expect(observedPointerNoncopyable283)
    let observedPointerNoncopyable284 = directoryPointer.pointee.totalPages == 3
    #expect(observedPointerNoncopyable284)
  }
}
