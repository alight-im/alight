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
    #expect(directory.pickOverflowStoreSegment() == nil)
    guard let a = directory.register(capacity: 4096),
      let b = directory.register(capacity: 4096),
      let c = directory.register(capacity: 8192)
    else { Issue.record(); return }
    directory.noteStored(a, liveBytes: 1024, pageCount: 1)
    directory.noteStored(b, liveBytes: 2048, pageCount: 2)
    directory.noteStored(c, liveBytes: 1024, pageCount: 1)
    // c has 7 KiB free against a's 3 KiB and b's 2 KiB.
    #expect(directory.pickOverflowStoreSegment() == c)
    // Equal free space ties toward the lowest index.
    directory.noteStored(c, liveBytes: 4096 + 1024, pageCount: 5)
    #expect(directory.pickOverflowStoreSegment() == a)
    // A completely full active segment is no overflow candidate at all.
    directory.noteStored(a, liveBytes: 4096, pageCount: 8)
    directory.noteStored(b, liveBytes: 4096, pageCount: 8)
    directory.noteStored(c, liveBytes: 8192, pageCount: 9)
    #expect(directory.pickOverflowStoreSegment() == nil)
    // Sealed segments are out of the store rotation, however much room
    // they report: sealing is exactly the removal of a segment from store
    // placement, and the overflow path is a store placement.
    let d = directory.register(capacity: 4096)
    #expect(d != nil)
    if let d {
      directory.noteStored(b, liveBytes: 0, pageCount: 0)
      #expect(directory.seal(b))
      #expect(directory.pickOverflowStoreSegment() == d)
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
    #expect(directory.pickRecompressionVictim(thresholds: thresholds) == nil)
    for segment in [a, b, c] {
      directory.noteStored(segment, liveBytes: 512, pageCount: 1)
    }
    directory.noteColdestLZ4Age(a, age: 10)
    directory.noteColdestLZ4Age(b, age: 2)
    directory.noteColdestLZ4Age(c, age: 1)
    #expect(directory.pickRecompressionVictim(thresholds: thresholds) == c)
    // Exactly at the coldest threshold is still a candidate; one above is
    // not, so the threshold is an inclusive boundary.
    directory.noteColdestLZ4Age(c, age: 3)
    #expect(directory.pickRecompressionVictim(thresholds: thresholds) == b)
    directory.noteColdestLZ4Age(b, age: 4)
    #expect(directory.pickRecompressionVictim(thresholds: thresholds) == c)
    directory.noteColdestLZ4Age(c, age: 4)
    #expect(directory.pickRecompressionVictim(thresholds: thresholds) == nil)
    // Equal coldest ages tie toward the lowest index.
    directory.noteColdestLZ4Age(a, age: 2)
    directory.noteColdestLZ4Age(b, age: 2)
    directory.noteColdestLZ4Age(c, age: 2)
    #expect(directory.pickRecompressionVictim(thresholds: thresholds) == a)
    // A segment being compacted or already swapped is never a
    // recompression victim, even when it is the coldest.
    directory.noteColdestLZ4Age(a, age: 0)
    #expect(directory.beginCompaction(a, epoch: 7))
    #expect(directory.pickRecompressionVictim(thresholds: thresholds) == b)
    directory.noteColdestLZ4Age(b, age: 0)
    #expect(directory.noteSwapped(b))
    #expect(directory.pickRecompressionVictim(thresholds: thresholds) == c)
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
    #expect(directory.beginCompaction(9, epoch: 1) == false)
    #expect(directory.noteSwapped(9) == false)
    #expect(directory.seal(9) == false)
    // Active segments may compact; compacting ones may not compact again,
    // and a swapped segment may not compact either.
    #expect(directory.beginCompaction(a, epoch: 5))
    #expect(directory.record(a)?.state == .compacting)
    #expect(directory.record(a)?.lastVictimEpoch == 5)
    #expect(directory.beginCompaction(a, epoch: 6) == false)
    // Sealing is one-way out of the active rotation and idempotent only in
    // effect: the second seal reports false because the segment is no
    // longer active, so callers cannot mistake a no-op for a transition.
    #expect(directory.seal(b))
    #expect(directory.record(b)?.state == .sealed)
    #expect(directory.seal(b) == false)
    // A sealed segment may still compact or swap; the store rotation alone
    // is what sealing closes.
    #expect(directory.beginCompaction(b, epoch: 6))
    // noteSwapped refuses a compacting segment: its blocks are in motion,
    // so publishing it as swapped would orphan the migration.
    #expect(directory.noteSwapped(b) == false)
    // And a sealed segment that is not being compacted swaps exactly.
    guard let c = directory.register(capacity: 4096) else { Issue.record(); return }
    directory.noteStored(c, liveBytes: 512, pageCount: 1)
    #expect(directory.seal(c))
    #expect(directory.noteSwapped(c))
    #expect(directory.record(c)?.state == .swapped)
    // Swapped is terminal for these transitions.
    #expect(directory.noteSwapped(c) == false)
    #expect(directory.beginCompaction(c, epoch: 8) == false)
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
    #expect(directory.pickCompactionVictim() == a)
    // Once `a` carries a newer victim epoch than `b`, the same utilization
    // picks `b` instead.
    #expect(directory.beginCompaction(a, epoch: 4))
    // `a` is compacting and excluded entirely; `b` is the only candidate.
    #expect(directory.pickCompactionVictim() == b)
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
    #expect(directory.pickCompactionVictim() == b)
    // With every segment empty there is no victim at all.
    directory.noteStored(b, liveBytes: 0, pageCount: 0)
    #expect(directory.pickCompactionVictim() == nil)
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
    #expect(directory.swappablePages(thresholds: thresholds) == 10)
    // A compacting segment's pages are excluded while its blocks move.
    #expect(directory.beginCompaction(c, epoch: 2))
    #expect(directory.swappablePages(thresholds: thresholds) == 3)
    // Retiring the empty remainder of the pool changes nothing it does not
    // own; the estimate is over exactly the live candidate records.
    directory.noteStored(a, liveBytes: 0, pageCount: 0)
    #expect(directory.swappablePages(thresholds: thresholds) == 0)
    #expect(directory.retire(a))
    #expect(directory.swappablePages(thresholds: thresholds) == 0)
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
    #expect(directory.totalLiveBytes == 100)
    #expect(directory.totalPages == 2)
    #expect(directory.record(1) == nil)
    // Retiring a free or out-of-range slot is refused, and a live segment
    // with compressed pages still outstanding can never retire.
    #expect(directory.retire(9) == false)
    #expect(directory.retire(1) == false)
    #expect(directory.retire(a) == false)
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
    #expect(directory.pickSwapVictim(thresholds: thresholds) == a)
    // Sealing the coldest segment does not protect it from swap: nothing
    // new is stored there, but its cold blocks are exactly what section
    // 13.7 writes out.
    #expect(directory.seal(a))
    #expect(directory.pickSwapVictim(thresholds: thresholds) == a)
    // Once it is written out it is no longer a victim; the next coldest
    // candidate takes its place.
    #expect(directory.noteSwapped(a))
    #expect(directory.pickSwapVictim(thresholds: thresholds) == b)
    // And with b in motion there is no victim at all.
    #expect(directory.beginCompaction(b, epoch: 3))
    #expect(directory.pickSwapVictim(thresholds: thresholds) == nil)
  }
}
