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
    #expect(directory.register(capacity: 0) == nil)
    guard let a = directory.register(capacity: 4096),
      let b = directory.register(capacity: 8192)
    else { Issue.record(); return }
    #expect(a != b)
    #expect(directory.segmentCount == 2)
    // Accounting is maintained incrementally, matching reported totals.
    directory.noteStored(a, liveBytes: 1000, pageCount: 3)
    directory.noteStored(b, liveBytes: 2000, pageCount: 5)
    #expect(directory.totalLiveBytes == 3000)
    #expect(directory.totalPages == 8)
    // Reporting totals again replaces rather than adds.
    directory.noteStored(a, liveBytes: 500, pageCount: 1)
    #expect(directory.totalLiveBytes == 2500)
    #expect(directory.totalPages == 6)
    // A non-empty segment cannot retire; an empty one can.
    #expect(directory.retire(a) == false)
    directory.noteStored(a, liveBytes: 0, pageCount: 0)
    #expect(directory.retire(a) == true)
    #expect(directory.segmentCount == 1)
    // And its slot is reused by a later registration.
    #expect(directory.register(capacity: 1024) == a)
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
  #expect(directoryPointer.pointee.record(index)?.liveBytes == 1200)
  #expect(directoryPointer.pointee.record(index)?.pageCount == 3)
  #expect(directoryPointer.pointee.totalLiveBytes == 1200)
  #expect(directoryPointer.pointee.totalPages == 3)

  // Absolute reports replace rather than accumulate.
  accounting(41, 800, 2)
  #expect(directoryPointer.pointee.totalLiveBytes == 800)
  #expect(directoryPointer.pointee.totalPages == 2)

  // A different segment identity and unrepresentable totals are evidence
  // for some other record or a corrupt publisher, never for truncation here.
  accounting(42, 10, 1)
  accounting(41, UInt64(UInt32.max) + 1, 2)
  accounting(41, 800, UInt64(UInt32.max) + 1)
  #expect(directoryPointer.pointee.record(index)?.liveBytes == 800)
  #expect(directoryPointer.pointee.record(index)?.pageCount == 2)
}

@Test func storeSegmentIsBestFitWithinCapacity() {
  withDirectory(4) { directory in
    guard let small = directory.register(capacity: 4096),
      let large = directory.register(capacity: 16384)
    else { Issue.record(); return }
    // Both empty: the small segment is the tighter fit for a small page.
    #expect(directory.pickStoreSegment(pageBytes: 1000) == small)
    // A page that fits only the large one goes there.
    #expect(directory.pickStoreSegment(pageBytes: 5000) == large)
    // A page that fits neither goes nowhere.
    #expect(directory.pickStoreSegment(pageBytes: 20000) == nil)
    // As the small one fills, pages spill to the larger.
    directory.noteStored(small, liveBytes: 3500, pageCount: 4)
    #expect(directory.pickStoreSegment(pageBytes: 1000) == large)
    #expect(directory.pickStoreSegment(pageBytes: 400) == small)
    // Sealed segments accept nothing.
    #expect(directory.seal(small) == true)
    #expect(directory.pickStoreSegment(pageBytes: 400) == large)
    // The scan cost is the pool's segments, never memory.
    #expect(directory.lastStoreProbes <= 4)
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
    #expect(directory.pickCompactionVictim() == b)
    // A segment being compacted is never re-picked.
    #expect(directory.beginCompaction(b, epoch: 1) == true)
    #expect(directory.pickCompactionVictim() == c)
    // Empty segments are nobody's victim.
    directory.noteStored(a, liveBytes: 0, pageCount: 0)
    directory.noteStored(c, liveBytes: 0, pageCount: 0)
    #expect(directory.pickCompactionVictim() == nil)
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
    #expect(directory.pickSwapVictim(thresholds: thresholds) == coldest)
    directory.noteColdestAge(coldest, age: 250)
    #expect(directory.pickSwapVictim(thresholds: thresholds) == cold)
    // Warmed up entirely: no victim.
    directory.noteColdestAge(cold, age: 100)
    #expect(directory.pickSwapVictim(thresholds: thresholds) == nil)
    // The ladder's estimate counts exactly the swappable segments' pages.
    directory.noteColdestAge(cold, age: thresholds.coldest)
    directory.noteColdestAge(coldest, age: thresholds.coldest)
    #expect(directory.swappablePages(thresholds: thresholds) == 10)
    // Swapped segments leave the rotation.
    #expect(directory.noteSwapped(cold) == true)
    #expect(directory.swappablePages(thresholds: thresholds) == 5)
    #expect(directory.pickSwapVictim(thresholds: thresholds) == coldest)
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
    #expect(directory.pickSwapVictim(thresholds: thresholds) == empty)
  }
}
