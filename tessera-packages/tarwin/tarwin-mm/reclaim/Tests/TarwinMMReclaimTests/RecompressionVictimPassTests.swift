import TarwinMM
import TarwinMMReclaim
import Testing

private func victimEvidence(
  attempted: UInt32, recompressed: UInt32, exhausted: Bool,
  liveBytes: UInt32, pageCount: UInt32, coldestAge: UInt8, coldestLZ4Age: UInt8
) -> RecompressionVictimBatchEvidence {
  var report = ObjectRecompressionBatchReport()
  report.attempted = attempted
  report.recompressed = recompressed
  report.exhaustedCandidates = exhausted
  return RecompressionVictimBatchEvidence(
    report: report, liveBytes: liveBytes, pageCount: pageCount,
    coldestAge: coldestAge, coldestLZ4Age: coldestLZ4Age)
}

/// Pool-wide recompression victim selection drains the coldest LZ4 segment
/// first and republishes codec-specific evidence before reselecting. A victim
/// whose LZ4 blocks are gone cannot keep attracting idle passes merely because
/// zstd or already-converted blocks remain cold for swap ordering.
@Test func recompressionVictimPassDrainsVictimsAndRepublishesCodecEvidence() {
  let thresholds = machineColdnessThresholds()
  var records = [SegmentRecord](repeating: SegmentRecord(), count: 4)
  records.withUnsafeMutableBufferPointer { buffer in
    var directory = CompressedPoolDirectory(records: buffer)
    guard let warmer = directory.register(capacity: 4096),
      let coldest = directory.register(capacity: 4096),
      let zstdOnly = directory.register(capacity: 4096)
    else { Issue.record("register"); return }
    for segment in [warmer, coldest, zstdOnly] {
      directory.noteStored(segment, liveBytes: 1000, pageCount: 1)
      directory.noteColdestAge(segment, age: 1)
    }
    directory.noteColdestLZ4Age(warmer, age: 2)
    directory.noteColdestLZ4Age(coldest, age: 1)
    directory.noteColdestLZ4Age(zstdOnly, age: 255)

    var victims: [Int] = []
    let report = executeRecompressionVictimPass(
      directory: &directory, thresholds: thresholds, blocks: 3
    ) { victim, coldThreshold, budget in
      victims.append(victim)
      #expect(coldThreshold == thresholds.coldest)
      #expect(budget > 0)
      return victimEvidence(
        attempted: 1, recompressed: 1, exhausted: true,
        liveBytes: 800, pageCount: 1, coldestAge: 1, coldestLZ4Age: 255)
    }

    #expect(victims == [coldest, warmer])
    #expect(report.victimsAttempted == 2)
    #expect(report.victimsDrained == 2)
    #expect(report.attempted == 2)
    #expect(report.recompressed == 2)
    #expect(report.failed == 0)
    #expect(report.exhaustedVictims)
    #expect(!report.victimRepeated)
    #expect(!recompressionVictimPassWorkRemains(report, budget: 3))
    let observedNoncopyable60 = directory.record(coldest)?.coldestLZ4Age == 255
    #expect(observedNoncopyable60)
    let observedNoncopyable61 = directory.record(warmer)?.coldestLZ4Age == 255
    #expect(observedNoncopyable61)
    let observedNoncopyable62 = directory.record(coldest)?.liveBytes == 800
    #expect(observedNoncopyable62)
    let observedNoncopyable63 = directory.record(warmer)?.liveBytes == 800
    #expect(observedNoncopyable63)
  }
}

/// Exact republication makes a reselected victim zero-progress evidence: the
/// pass stops instead of spinning its fixed quantum on a victim whose owner
/// conversions produce nothing.
@Test func recompressionVictimPassStopsOnRepeatedZeroProgressVictim() {
  var records = [SegmentRecord](repeating: SegmentRecord(), count: 1)
  records.withUnsafeMutableBufferPointer { buffer in
    var directory = CompressedPoolDirectory(records: buffer)
    guard let victim = directory.register(capacity: 4096)
    else { Issue.record("register"); return }
    directory.noteStored(victim, liveBytes: 1000, pageCount: 1)
    directory.noteColdestAge(victim, age: 1)
    directory.noteColdestLZ4Age(victim, age: 1)

    var calls = 0
    let report = executeRecompressionVictimPass(
      directory: &directory, thresholds: machineColdnessThresholds(), blocks: 4
    ) { _, _, _ in
      calls += 1
      return victimEvidence(
        attempted: 0, recompressed: 0, exhausted: false,
        liveBytes: 1000, pageCount: 1, coldestAge: 1, coldestLZ4Age: 1)
    }

    #expect(calls == 1)
    #expect(report.victimsAttempted == 1)
    #expect(report.attempted == 0)
    #expect(report.victimRepeated)
    #expect(!report.exhaustedVictims)
    #expect(!recompressionVictimPassWorkRemains(report, budget: 4))
  }
}

/// Directory-driven compactor planning chooses the coldest LZ4 segment without
/// a caller-supplied candidate and falls through to compaction only when no
/// segment has reclaim-path LZ4 storage at the coldest threshold.
@Test func compactorPlanUsesPoolWideLZ4ColdnessEvidence() {
  let thresholds = machineColdnessThresholds()
  var records = [SegmentRecord](repeating: SegmentRecord(), count: 2)
  records.withUnsafeMutableBufferPointer { buffer in
    var directory = CompressedPoolDirectory(records: buffer)
    guard let warmer = directory.register(capacity: 4096),
      let coldest = directory.register(capacity: 4096)
    else { Issue.record("register"); return }
    for segment in [warmer, coldest] {
      directory.noteStored(segment, liveBytes: 1000, pageCount: 2)
    }
    directory.noteColdestLZ4Age(warmer, age: 2)
    directory.noteColdestLZ4Age(coldest, age: 1)

    #expect(
      planCompactorPass(directory: directory, thresholds: thresholds)
        == .recompress(segment: coldest, blocks: compactorPassBudget()))

    directory.noteColdestLZ4Age(coldest, age: 255)
    #expect(
      planCompactorPass(directory: directory, thresholds: thresholds)
        == .recompress(segment: warmer, blocks: compactorPassBudget()))

    directory.noteColdestLZ4Age(warmer, age: 255)
    #expect(
      planCompactorPass(directory: directory, thresholds: thresholds)
        == .compact(victim: warmer, blocks: compactorPassBudget()))
  }
}

/// Aging publishes codec-specific coldness: a zstd-only segment is still cold
/// compressed memory for swap ordering, but it is not recompression work.
@Test func agingEpochPublishesZstdOnlySegmentAsHavingNoLZ4Victim() {
  var poolBytes = [UInt8](repeating: 0, count: 4096)
  var slots = [CompressedSlot](repeating: CompressedSlot(), count: 64)
  var records = [SegmentRecord](repeating: SegmentRecord(), count: 1)
  poolBytes.withUnsafeMutableBufferPointer { storage in
    slots.withUnsafeMutableBufferPointer { slotBuffer in
      records.withUnsafeMutableBufferPointer { recordBuffer in
        guard var pool = CompressedSegment(
          identity: 1801, storage: storage, slots: slotBuffer)
        else { Issue.record("pool"); return }
        var directory = CompressedPoolDirectory(records: recordBuffer)
        guard let segmentIndex = directory.register(capacity: 4096)
        else { Issue.record("register"); return }

        let frame = reclaimTestBuffer(4096, fill: 0)
        var table = ReclaimTestTable()
        guard let source = pool.store(frame, tagged: false, table: &table)
        else { Issue.record("store"); return }
        var scratch = reclaimTestBuffer(4096, fill: 0)
        var workspace = ZstdWorkspace()
        guard pool.recompressZstd(
          source, scratch: &scratch, table: &table, workspace: &workspace) != nil
        else { Issue.record("recompress"); return }

        let report = executeCompressedPoolAgingEpoch(
          directory: &directory,
          withPoolSegment: { index, body in
            guard index == segmentIndex else { return false }
            body(&pool)
            return true
          })

        #expect(report.segmentsAged == 1)
        #expect(report.coldestAge == 127)
        #expect(report.coldestLZ4Age == 255)
        let observedNoncopyable169 = directory.record(segmentIndex)?.coldestAge == 127
        #expect(observedNoncopyable169)
        let observedNoncopyable170 = directory.record(segmentIndex)?.coldestLZ4Age == 255
        #expect(observedNoncopyable170)
        let observedNoncopyable171 = directory.pickRecompressionVictim(thresholds: machineColdnessThresholds()) == nil
        #expect(observedNoncopyable171)
      }
    }
  }
}

/// Coordination-blocked victims consume the serialized quantum even though
/// they are not owner conversion attempts. Otherwise a virt-joined batch that
/// spent its time revoking translations could be reselected inside the same
/// maintenance pass and multiply the bounded revocation critical section.
@Test func recompressionVictimPassTreatsBlockedVictimAsSpentQuantum() {
  var records = [SegmentRecord](repeating: SegmentRecord(), count: 1)
  records.withUnsafeMutableBufferPointer { buffer in
    var directory = CompressedPoolDirectory(records: buffer)
    guard let victim = directory.register(capacity: 4096)
    else { Issue.record("register"); return }
    directory.noteStored(victim, liveBytes: 1000, pageCount: 1)
    directory.noteColdestAge(victim, age: 1)
    directory.noteColdestLZ4Age(victim, age: 1)

    var calls = 0
    let report = executeRecompressionVictimPass(
      directory: &directory, thresholds: machineColdnessThresholds(), blocks: 4
    ) { _, _, budget in
      calls += 1
      #expect(budget == 4)
      var evidence = victimEvidence(
        attempted: 0, recompressed: 0, exhausted: false,
        liveBytes: 1000, pageCount: 1, coldestAge: 1, coldestLZ4Age: 1)
      evidence.blocked = 1
      return evidence
    }

    #expect(calls == 1)
    #expect(report.victimsAttempted == 1)
    #expect(report.attempted == 0)
    #expect(report.blocked == 1)
    #expect(!report.victimRepeated)
    #expect(!report.exhaustedVictims)
    #expect(!recompressionVictimPassWorkRemains(report, budget: 4))
  }
}
