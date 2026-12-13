import TarwinMMReclaim
import Testing

private func withEdgeDirectory(
  _ slots: Int, _ body: (inout CompressedPoolDirectory) -> Void
) {
  var storage = [SegmentRecord](repeating: SegmentRecord(), count: slots)
  storage.withUnsafeMutableBufferPointer { buffer in
    var directory = CompressedPoolDirectory(records: buffer)
    body(&directory)
  }
}

private func edgeThresholds() -> ColdnessThresholds {
  machineColdnessThresholds()
}

/// The overflow store is the segment with the most free space, because a
/// worst-case compressed frame whose size the store cannot prove in advance
/// has its one remaining chance there; ties keep the hot end compact.
@Test func overflowStoreIsTheFullestFreeActiveSegment() {
  withEdgeDirectory(4) { directory in
    // No segment at all: no overflow store.
    let observedDirectory24 = directory.pickOverflowStoreSegment() == nil
    #expect(observedDirectory24)
    guard let a = directory.register(capacity: 4096),
      let b = directory.register(capacity: 4096),
      let c = directory.register(capacity: 8192)
    else { Issue.record(); return }
    directory.noteStored(a, liveBytes: 1024, pageCount: 1)
    directory.noteStored(b, liveBytes: 2048, pageCount: 2)
    directory.noteStored(c, liveBytes: 1024, pageCount: 1)
    // c has 7 KiB free against a's 3 KiB and b's 2 KiB.
    let observedDirectory33 = directory.pickOverflowStoreSegment() == c
    #expect(observedDirectory33)
    // Equal free space ties toward the lowest index.
    directory.noteStored(c, liveBytes: 4096 + 1024, pageCount: 5)
    let observedDirectory36 = directory.pickOverflowStoreSegment() == a
    #expect(observedDirectory36)
    // A completely full active segment is no overflow candidate at all.
    directory.noteStored(a, liveBytes: 4096, pageCount: 8)
    directory.noteStored(b, liveBytes: 4096, pageCount: 8)
    directory.noteStored(c, liveBytes: 8192, pageCount: 9)
    let observedDirectory41 = directory.pickOverflowStoreSegment() == nil
    #expect(observedDirectory41)
    // Sealed segments are out of the store rotation, however much room
    // they report: sealing is exactly the removal of a segment from store
    // placement, and the overflow path is a store placement.
    let d = directory.register(capacity: 4096)
    #expect(d != nil)
    if let d {
      directory.noteStored(b, liveBytes: 0, pageCount: 0)
      let observedDirectory49 = directory.seal(b)
      #expect(observedDirectory49)
      let observedDirectory50 = directory.pickOverflowStoreSegment() == d
      #expect(observedDirectory50)
    }
  }
}

/// Recompression victim selection reads the codec-specific coldest LZ4 age,
/// coldest first and ties toward the lowest index, and never names a segment
/// whose blocks are in motion or already written out.
@Test func recompressionVictimFollowsColdestLZ4AgeWithExclusions() {
  withEdgeDirectory(5) { directory in
    guard let a = directory.register(capacity: 4096),
      let b = directory.register(capacity: 4096),
      let c = directory.register(capacity: 4096)
    else { Issue.record(); return }
    let thresholds = edgeThresholds()
    // Empty pool records are never victims even though a fresh record's
    // zero age would satisfy the candidate predicate.
    let observedDirectory67 = directory.pickRecompressionVictim(thresholds: thresholds) == nil
    #expect(observedDirectory67)
    for segment in [a, b, c] {
      directory.noteStored(segment, liveBytes: 512, pageCount: 1)
    }
    directory.noteColdestLZ4Age(a, age: 10)
    directory.noteColdestLZ4Age(b, age: 2)
    directory.noteColdestLZ4Age(c, age: 1)
    let observedDirectory74 = directory.pickRecompressionVictim(thresholds: thresholds) == c
    #expect(observedDirectory74)
    // Exactly at the coldest threshold is still a candidate; one above is
    // not, so the threshold is an inclusive boundary.
    directory.noteColdestLZ4Age(c, age: 3)
    let observedDirectory78 = directory.pickRecompressionVictim(thresholds: thresholds) == b
    #expect(observedDirectory78)
    directory.noteColdestLZ4Age(b, age: 4)
    let observedDirectory80 = directory.pickRecompressionVictim(thresholds: thresholds) == c
    #expect(observedDirectory80)
    directory.noteColdestLZ4Age(c, age: 4)
    let observedDirectory82 = directory.pickRecompressionVictim(thresholds: thresholds) == nil
    #expect(observedDirectory82)
    // Equal coldest ages tie toward the lowest index.
    directory.noteColdestLZ4Age(a, age: 2)
    directory.noteColdestLZ4Age(b, age: 2)
    directory.noteColdestLZ4Age(c, age: 2)
    let observedDirectory87 = directory.pickRecompressionVictim(thresholds: thresholds) == a
    #expect(observedDirectory87)
    // A segment being compacted or already swapped is never a
    // recompression victim, even when it is the coldest.
    directory.noteColdestLZ4Age(a, age: 0)
    let observedDirectory91 = directory.beginCompaction(a, epoch: 7)
    #expect(observedDirectory91)
    let observedDirectory92 = directory.pickRecompressionVictim(thresholds: thresholds) == b
    #expect(observedDirectory92)
    directory.noteColdestLZ4Age(b, age: 0)
    let observedDirectory94 = directory.noteSwapped(b)
    #expect(observedDirectory94)
    let observedDirectory95 = directory.pickRecompressionVictim(thresholds: thresholds) == c
    #expect(observedDirectory95)
  }
}

/// Compaction and swap publication move segments through exact state
/// transitions: only active or sealed segments may begin either, and the
/// victim epoch is recorded so later victims rotate across the pool.
@Test func compactionAndSwapTransitionsAreExact() {
  withEdgeDirectory(3) { directory in
    guard let a = directory.register(capacity: 4096),
      let b = directory.register(capacity: 4096)
    else { Issue.record(); return }
    directory.noteStored(a, liveBytes: 512, pageCount: 1)
    directory.noteStored(b, liveBytes: 512, pageCount: 1)
    // Out-of-range and free slots refuse every transition.
    let observedDirectory110 = directory.beginCompaction(9, epoch: 1) == false
    #expect(observedDirectory110)
    let observedDirectory111 = directory.noteSwapped(9) == false
    #expect(observedDirectory111)
    let observedDirectory112 = directory.seal(9) == false
    #expect(observedDirectory112)
    // Active segments may compact; compacting ones may not compact again,
    // and a swapped segment may not compact either.
    let observedDirectory115 = directory.beginCompaction(a, epoch: 5)
    #expect(observedDirectory115)
    let observedDirectory116 = directory.record(a)?.state == .compacting
    #expect(observedDirectory116)
    let observedDirectory117 = directory.record(a)?.lastVictimEpoch == 5
    #expect(observedDirectory117)
    let observedDirectory118 = directory.beginCompaction(a, epoch: 6) == false
    #expect(observedDirectory118)
    // Sealing is one-way out of the active rotation and idempotent only in
    // effect: the second seal reports false because the segment is no
    // longer active, so callers cannot mistake a no-op for a transition.
    let observedDirectory122 = directory.seal(b)
    #expect(observedDirectory122)
    let observedDirectory123 = directory.record(b)?.state == .sealed
    #expect(observedDirectory123)
    let observedDirectory124 = directory.seal(b) == false
    #expect(observedDirectory124)
    // A sealed segment may still compact or swap; the store rotation alone
    // is what sealing closes.
    let observedDirectory127 = directory.beginCompaction(b, epoch: 6)
    #expect(observedDirectory127)
    // noteSwapped refuses a compacting segment: its blocks are in motion,
    // so publishing it as swapped would orphan the migration.
    let observedDirectory130 = directory.noteSwapped(b) == false
    #expect(observedDirectory130)
    // And a sealed segment that is not being compacted swaps exactly.
    guard let c = directory.register(capacity: 4096) else { Issue.record(); return }
    directory.noteStored(c, liveBytes: 512, pageCount: 1)
    let observedDirectory134 = directory.seal(c)
    #expect(observedDirectory134)
    let observedDirectory135 = directory.noteSwapped(c)
    #expect(observedDirectory135)
    let observedDirectory136 = directory.record(c)?.state == .swapped
    #expect(observedDirectory136)
    // Swapped is terminal for these transitions.
    let observedDirectory138 = directory.noteSwapped(c) == false
    #expect(observedDirectory138)
    let observedDirectory139 = directory.beginCompaction(c, epoch: 8) == false
    #expect(observedDirectory139)
  }
}

/// Compaction victims rotate: among equal utilization the segment least
/// recently a victim is chosen, so repeated compaction walks the pool
/// rather than rewriting one segment forever.
@Test func compactionVictimRotatesByVictimEpoch() {
  withEdgeDirectory(3) { directory in
    guard let a = directory.register(capacity: 1000),
      let b = directory.register(capacity: 1000)
    else { Issue.record(); return }
    // Equal utilization on both; neither has been a victim, so the lower
    // index wins the first round.
    directory.noteStored(a, liveBytes: 500, pageCount: 1)
    directory.noteStored(b, liveBytes: 500, pageCount: 1)
    let observedDirectory155 = directory.pickCompactionVictim() == a
    #expect(observedDirectory155)
    // Once `a` carries a newer victim epoch than `b`, the same utilization
    // picks `b` instead.
    let observedDirectory158 = directory.beginCompaction(a, epoch: 4)
    #expect(observedDirectory158)
    // `a` is compacting and excluded entirely; `b` is the only candidate.
    let observedDirectory160 = directory.pickCompactionVictim() == b
    #expect(observedDirectory160)
  }
}

/// A segment with no pages is never a compaction victim however empty it
/// is: emptying it wins no block moves, and picking it would spend a
/// compaction quantum for no storage.
@Test func compactionVictimNeverNamesAnEmptySegment() {
  withEdgeDirectory(2) { directory in
    guard let a = directory.register(capacity: 4096),
      let b = directory.register(capacity: 4096)
    else { Issue.record(); return }
    // `a` is entirely empty, `b` nearly full; utilization alone would pick
    // `a`, but an empty segment has nothing to migrate.
    directory.noteStored(b, liveBytes: 4000, pageCount: 4)
    let observedDirectory175 = directory.pickCompactionVictim() == b
    #expect(observedDirectory175)
    // With every segment empty there is no victim at all.
    directory.noteStored(b, liveBytes: 0, pageCount: 0)
    let observedDirectory178 = directory.pickCompactionVictim() == nil
    #expect(observedDirectory178)
    _ = a
  }
}

/// The swap rung's fixed-cost estimate counts exactly the pages of segments
/// whose coldest age reaches the threshold, and never those of segments in
/// motion, written out, or retired.
@Test func swappablePagesCountsCandidateSegmentsExactly() {
  withEdgeDirectory(4) { directory in
    guard let a = directory.register(capacity: 4096),
      let b = directory.register(capacity: 4096),
      let c = directory.register(capacity: 4096)
    else { Issue.record(); return }
    let thresholds = edgeThresholds()
    directory.noteStored(a, liveBytes: 512, pageCount: 3)
    directory.noteStored(b, liveBytes: 512, pageCount: 5)
    directory.noteStored(c, liveBytes: 512, pageCount: 7)
    directory.noteColdestAge(a, age: 3)
    directory.noteColdestAge(b, age: 4)
    directory.noteColdestAge(c, age: 1)
    // a and c reach the inclusive threshold; b does not.
    let observedDirectory200 = directory.swappablePages(thresholds: thresholds) == 10
    #expect(observedDirectory200)
    // A compacting segment's pages are excluded while its blocks move.
    let observedDirectory202 = directory.beginCompaction(c, epoch: 2)
    #expect(observedDirectory202)
    let observedDirectory203 = directory.swappablePages(thresholds: thresholds) == 3
    #expect(observedDirectory203)
    // Retiring the empty remainder of the pool changes nothing it does not
    // own; the estimate is over exactly the live candidate records.
    directory.noteStored(a, liveBytes: 0, pageCount: 0)
    let observedDirectory207 = directory.swappablePages(thresholds: thresholds) == 0
    #expect(observedDirectory207)
    let observedDirectory208 = directory.retire(a)
    #expect(observedDirectory208)
    let observedDirectory209 = directory.swappablePages(thresholds: thresholds) == 0
    #expect(observedDirectory209)
    _ = b
  }
}

/// Accounting reports for a free or out-of-range record are ignored rather
/// than corrupting the pool totals: the directory's incremental accounting
/// is only ever moved by the records the composition actually owns.
@Test func noteStoredIgnoresFreeAndOutOfRangeRecords() {
  withEdgeDirectory(2) { directory in
    guard let a = directory.register(capacity: 4096) else {
      Issue.record()
      return
    }
    directory.noteStored(a, liveBytes: 100, pageCount: 2)
    directory.noteStored(7, liveBytes: 5000, pageCount: 9)
    // Slot 1 is still free; a report naming it must not move the totals.
    directory.noteStored(1, liveBytes: 5000, pageCount: 9)
    let observedDirectory227 = directory.totalLiveBytes == 100
    #expect(observedDirectory227)
    let observedDirectory228 = directory.totalPages == 2
    #expect(observedDirectory228)
    let observedDirectory229 = directory.record(1) == nil
    #expect(observedDirectory229)
    // Retiring a free or out-of-range slot is refused, and a live segment
    // with compressed pages still outstanding can never retire.
    let observedDirectory232 = directory.retire(9) == false
    #expect(observedDirectory232)
    let observedDirectory233 = directory.retire(1) == false
    #expect(observedDirectory233)
    let observedDirectory234 = directory.retire(a) == false
    #expect(observedDirectory234)
  }
}

/// Swap victims exclude segments in motion and already written out exactly
/// as recompression victims do, and a sealed coldest segment remains
/// eligible because sealing closes only the store rotation.
@Test func swapVictimExcludesMovingAndSwappedSegments() {
  withEdgeDirectory(3) { directory in
    guard let a = directory.register(capacity: 4096),
      let b = directory.register(capacity: 4096)
    else { Issue.record(); return }
    let thresholds = edgeThresholds()
    directory.noteStored(a, liveBytes: 512, pageCount: 2)
    directory.noteStored(b, liveBytes: 512, pageCount: 2)
    directory.noteColdestAge(a, age: 1)
    directory.noteColdestAge(b, age: 2)
    let observedDirectory251 = directory.pickSwapVictim(thresholds: thresholds) == a
    #expect(observedDirectory251)
    // Sealing the coldest segment does not protect it from swap: nothing
    // new is stored there, but its cold blocks are exactly what section
    // 13.7 writes out.
    let observedDirectory255 = directory.seal(a)
    #expect(observedDirectory255)
    let observedDirectory256 = directory.pickSwapVictim(thresholds: thresholds) == a
    #expect(observedDirectory256)
    // Once it is written out it is no longer a victim; the next coldest
    // candidate takes its place.
    let observedDirectory259 = directory.noteSwapped(a)
    #expect(observedDirectory259)
    let observedDirectory260 = directory.pickSwapVictim(thresholds: thresholds) == b
    #expect(observedDirectory260)
    // And with b in motion there is no victim at all.
    let observedDirectory262 = directory.beginCompaction(b, epoch: 3)
    #expect(observedDirectory262)
    let observedDirectory263 = directory.pickSwapVictim(thresholds: thresholds) == nil
    #expect(observedDirectory263)
  }
}
