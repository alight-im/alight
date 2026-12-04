import TarwinMM
import TarwinMMReclaim
import Testing

private func makeCompressibleFrame(_ seed: UInt8) -> ReclaimTestBytes {
  var frame = reclaimTestBuffer(4096)
  for i in frame.data.indices {
    frame.data[i] = i % 128 < 96 ? seed : UInt8(i % 251)
  }
  return frame
}

private func withCompressedSegment(
  slots: Int,
  _ body: (inout CompressedSegment) -> Void
) {
  var backing = [UInt8](repeating: 0, count: 4096)
  var slotStorage = [CompressedSlot](repeating: CompressedSlot(), count: slots)
  backing.withUnsafeMutableBufferPointer { storage in
    slotStorage.withUnsafeMutableBufferPointer { slotBuffer in
      guard var segment = CompressedSegment(identity: 41, storage: storage, slots: slotBuffer)
      else { Issue.record("segment"); return }
      body(&segment)
    }
  }
}

@Test func recompressionPassCommitsReportedReplacementAndPreservesAge() {
  withCompressedSegment(slots: 6) { segment in
    var table = ReclaimTestTable()
    let frame = makeCompressibleFrame(0x41)
    guard let source = segment.store(frame, tagged: false, table: &table)
    else { Issue.record("store"); return }
    // Six halving epochs take the just-written age 255 through 127, 63, 31,
    // 15 and 7 to the machine's coldest class at 3.
    for _ in 0..<6 { segment.ageCompressedBlocks() }
    let thresholds = machineColdnessThresholds()
    guard segment.recompressCandidate(coldThreshold: thresholds.coldest) == source
    else { Issue.record("candidate"); return }

    var scratch = reclaimTestBuffer(4096)
    var workspace = ZstdWorkspace()
    let report = executeRecompressionPass(
      segment: &segment, coldThreshold: thresholds.coldest, blocks: 1,
      scratch: &scratch, table: &table, workspace: &workspace)

    #expect(report.attempted == 1)
    #expect(report.recompressed == 1)
    #expect(report.failed == 0)
    // A one-block pass spent its whole budget, so it cannot know whether the
    // index is empty beyond the replacement it committed.
    #expect(report.exhaustedCandidates == false)
    #expect(recompressionWorkRemains(report, budget: 1) == true)
    #expect(report.replacementCount == 1)
    guard let operation = report.replacement(0) else { Issue.record("replacement"); return }
    #expect(operation.source == source)
    #expect(segment.codec(operation.source) == nil)
    #expect(segment.codec(operation.replacement) == .zstdLevel1Background)
    // Recompression is pool maintenance, not use: the replacement remains in
    // the coldest class rather than becoming hot merely because bytes moved.
    #expect((segment.accessAge(operation.replacement) ?? 255) <= thresholds.coldest)
    var restored = reclaimTestBuffer(4096)
    #expect(segment.restore(operation.replacement, into: &restored, tagged: false))
    #expect(restored.data == frame.data)
  }
}

@Test func recompressionPassVisitsSeveralColdBlocksWithinItsBudget() {
  withCompressedSegment(slots: 8) { segment in
    var table = ReclaimTestTable()
    let first = makeCompressibleFrame(0x35)
    let second = makeCompressibleFrame(0x53)
    guard segment.store(first, tagged: false, table: &table) != nil,
      segment.store(second, tagged: false, table: &table) != nil
    else { Issue.record("stores"); return }
    for _ in 0..<6 { segment.ageCompressedBlocks() }
    var scratch = reclaimTestBuffer(4096)
    var workspace = ZstdWorkspace()
    let report = executeRecompressionPass(
      segment: &segment, coldThreshold: machineColdnessThresholds().coldest,
      blocks: compactorPassBudget(), scratch: &scratch, table: &table,
      workspace: &workspace)
    #expect(report.attempted == 2)
    #expect(report.recompressed == 2)
    #expect(report.failed == 0)
    #expect(report.replacementCount == 2)
    #expect(report.replacement(0)?.source != report.replacement(1)?.source)
    #expect(report.exhaustedCandidates == true)
    #expect(recompressionWorkRemains(report, budget: compactorPassBudget()) == false)
  }
}

@Test func failedCandidatesAreSkippedRatherThanRetriedWithinOnePass() {
  withCompressedSegment(slots: 8) { segment in
    var table = ReclaimTestTable()
    let frame = makeCompressibleFrame(0x24)
    guard segment.store(frame, tagged: false, table: &table) != nil,
      segment.store(frame, tagged: false, table: &table) != nil
    else { Issue.record("stores"); return }
    for _ in 0..<6 { segment.ageCompressedBlocks() }
    // Badly sized composition scratch makes every replacement fail. The pass
    // still visits each candidate once and reaches the index end; it must not
    // spend its budget retrying the first failure.
    var badScratch = reclaimTestBuffer(32)
    var workspace = ZstdWorkspace()
    let report = executeRecompressionPass(
      segment: &segment, coldThreshold: machineColdnessThresholds().coldest,
      blocks: compactorPassBudget(), scratch: &badScratch, table: &table,
      workspace: &workspace)
    #expect(report.attempted == 2)
    #expect(report.recompressed == 0)
    #expect(report.failed == 2)
    #expect(report.exhaustedCandidates == true)
  }
}

@Test func executionLimitIsFixedAndIndependentOfPoolHistory() {
  // The executor's reporting storage is fixed at the compactor budget; this
  // is the bounded-memory contract that lets it run under the memory lock.
  #expect(recompressionExecutionLimit() == compactorPassBudget())
  var report = RecompressionPassReport()
  report.attempted = recompressionExecutionLimit()
  #expect(recompressionWorkRemains(report, budget: recompressionExecutionLimit()) == true)
  // A larger policy budget is clamped by the executor; reaching the executor's
  // own 32-block limit still means the next scheduler pass has work to do.
  #expect(recompressionWorkRemains(report, budget: recompressionExecutionLimit() + 1) == true)
  report.exhaustedCandidates = true
  #expect(recompressionWorkRemains(report, budget: recompressionExecutionLimit()) == false)
}

@Test func compactionPassEmitsBoundedVictimMovesWithoutIdentityRetargeting() {
  let shardCount = 3
  var backing = [UInt8](repeating: 0, count: shardCount * 4096)
  var slots = [CompressedSlot](repeating: CompressedSlot(), count: shardCount * 64)
  var shardRecords = [CompressedSegmentShard](repeating: CompressedSegmentShard(), count: shardCount)
  var positions = [Int](repeating: 0, count: shardCount)
  backing.withUnsafeMutableBufferPointer { storage in
    slots.withUnsafeMutableBufferPointer { slotBuffer in
      shardRecords.withUnsafeMutableBufferPointer { shardBuffer in
        positions.withUnsafeMutableBufferPointer { positionBuffer in
          guard var segment = CompressedSegment(
            identity: 77, storage: storage, slots: slotBuffer,
            shards: shardBuffer, shardPositions: positionBuffer)
          else { Issue.record("segment"); return }
          var table = ReclaimTestTable()
          var references: [CompressedPage] = []
          for index in 0..<48 {
            var frame = reclaimTestBuffer(4096)
            frame.data[0] = UInt8(index)
            guard let stored = segment.store(frame, tagged: false, table: &table)
            else { Issue.record("store"); return }
            references.append(stored)
          }
          let victimOccupants = references.filter { segment.storageShard(of: $0) == 0 }
          #expect(!victimOccupants.isEmpty)

          let report = executeCompactionPass(
            segment: &segment, victim: 0, target: 1, blocks: compactorPassBudget())

          #expect(report.attempted == UInt32(victimOccupants.count))
          #expect(report.moved == victimOccupants.count)
          #expect(report.failed == 0)
          #expect(report.exhaustedVictim)
          #expect(!compactionWorkRemains(report))
          #expect(segment.shardUsedBytes(0) == 0)
          #expect(segment.firstOccupant(ofShard: 0) == nil)
          for reference in victimOccupants {
            #expect(segment.references(reference) != nil)
            #expect(segment.storageShard(of: reference) == 1)
          }
          var output = reclaimTestBuffer(4096)
          #expect(segment.restore(victimOccupants[0], into: &output, tagged: false))
        }
      }
    }
  }
}

