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
    let observedNoncopyable57 = segment.codec(operation.source) == nil
    #expect(observedNoncopyable57)
    let observedNoncopyable58 = segment.codec(operation.replacement) == .zstdLevel1Background
    #expect(observedNoncopyable58)
    // Recompression is pool maintenance, not use: the replacement remains in
    // the coldest class rather than becoming hot merely because bytes moved.
    let observedNoncopyable61 = (segment.accessAge(operation.replacement) ?? 255) <= thresholds.coldest
    #expect(observedNoncopyable61)
    var restored = reclaimTestBuffer(4096)
    let observedNoncopyable63 = segment.restore(operation.replacement, into: &restored, tagged: false)
    #expect(observedNoncopyable63)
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
          let observedNoncopyable165 = segment.shardUsedBytes(0) == 0
          #expect(observedNoncopyable165)
          let observedNoncopyable166 = segment.firstOccupant(ofShard: 0) == nil
          #expect(observedNoncopyable166)
          for reference in victimOccupants {
            let observedNoncopyable168 = segment.references(reference) != nil
            #expect(observedNoncopyable168)
            let observedNoncopyable169 = segment.storageShard(of: reference) == 1
            #expect(observedNoncopyable169)
          }
          var output = reclaimTestBuffer(4096)
          let observedNoncopyable172 = segment.restore(victimOccupants[0], into: &output, tagged: false)
          #expect(observedNoncopyable172)
        }
      }
    }
  }
}

private func makeNoiseFrame(noiseBytes: Int, seed: UInt32) -> ReclaimTestBytes {
  var frame = reclaimTestBuffer(4096)
  var state = seed | 1
  let count = noiseBytes < 4096 ? noiseBytes : 4096
  for i in 0..<count {
    state = state &* 1_664_525 &+ 1_013_904_223
    frame.data[i] = UInt8(state >> 24)
  }
  return frame
}

private func withMultiShardCompressedSegment(
  shardCount: Int, identity: UInt64, victimIndexed: Bool = false,
  targetIndexed: Bool = false,
  _ body: (inout CompressedSegment) -> Void
) {
  var backing = [UInt8](repeating: 0, count: shardCount * 4096)
  var slots = [CompressedSlot](repeating: CompressedSlot(), count: shardCount * 64)
  var shardRecords = [CompressedSegmentShard](repeating: CompressedSegmentShard(), count: shardCount)
  var positions = [Int](repeating: 0, count: shardCount)
  var victimPositions = [Int](repeating: 0, count: shardCount)
  var targetHeads = [Int](repeating: -1, count: 4097)
  backing.withUnsafeMutableBufferPointer { storage in
    slots.withUnsafeMutableBufferPointer { slotBuffer in
      shardRecords.withUnsafeMutableBufferPointer { shardBuffer in
        positions.withUnsafeMutableBufferPointer { positionBuffer in
          victimPositions.withUnsafeMutableBufferPointer { victimPositionBuffer in
            targetHeads.withUnsafeMutableBufferPointer { targetHeadBuffer in
              let victimMetadata: UnsafeMutableBufferPointer<Int>? =
                victimIndexed ? victimPositionBuffer : nil
              let targetMetadata: UnsafeMutableBufferPointer<Int>? =
                targetIndexed ? targetHeadBuffer : nil
              guard var segment = CompressedSegment(
                identity: identity, storage: storage, slots: slotBuffer,
                shards: shardBuffer, shardPositions: positionBuffer,
                victimPositions: victimMetadata, targetHeads: targetMetadata)
              else { Issue.record("segment"); return }
              body(&segment)
            }
          }
        }
      }
    }
  }
}

private func storeNoiseBlocks(
  segment: inout CompressedSegment, frame: ReclaimTestBytes, count: Int
) -> [CompressedPage] {
  var table = ReclaimTestTable()
  var references: [CompressedPage] = []
  for _ in 0..<count {
    guard let stored = segment.store(frame, tagged: false, table: &table)
    else { break }
    references.append(stored)
  }
  return references
}

/// Best-fit evacuation packs into the fullest target that fits. When that
/// target cannot fit a block, the next-best-fit target is used rather than
/// reporting failure while packed capacity remains.
@Test func bestFitCompactionTargetUsesFullestShardThatFits() {
  withMultiShardCompressedSegment(shardCount: 3, identity: 910) { segment in
    let frame = makeNoiseFrame(noiseBytes: 256, seed: 11)
    let references = storeNoiseBlocks(segment: &segment, frame: frame, count: 12)
    let victim = 0
    let firstTargetRefs = references.filter { segment.storageShard(of: $0) == 1 }
    let secondTargetRefs = references.filter { segment.storageShard(of: $0) == 2 }
    guard !firstTargetRefs.isEmpty, !secondTargetRefs.isEmpty else {
      Issue.record("unbalanced fixed-geometry population")
      return
    }
    // Keep one occupant: already-empty shards are evacuation output, not targets.
    for reference in secondTargetRefs.dropFirst() {
      if !segment.discard(reference) { Issue.record("discard fixed block") }
    }
    guard let firstFree = segment.shardFreeBytes(1),
      let secondFree = segment.shardFreeBytes(2)
    else { Issue.record("shard accounting"); return }
    #expect(firstFree < secondFree)
    #expect(pickCompactionTarget(segment: segment, victim: victim, blockBytes: 1) == 1)
    let spills = UInt64(firstFree + 1)
    #expect(spills <= UInt64(secondFree))
    #expect(pickCompactionTarget(segment: segment, victim: victim, blockBytes: spills) == 2)
    #expect(
      pickCompactionTarget(
        segment: segment, victim: victim, blockBytes: UInt64(secondFree) + 1) == nil)
  }
}

/// Occupant-list capacity is as real as byte capacity: a full target list
/// must not attract a move merely because its packed byte tail has room. An
/// empty shard is not a target either because moving into it cannot increase
/// the number of evacuated shards.
@Test func bestFitCompactionTargetSkipsFullOccupantListsAndEmptyShards() {
  withMultiShardCompressedSegment(shardCount: 3, identity: 913) { segment in
    let frame = reclaimTestBuffer(4096, fill: 0x61)
    let references = storeNoiseBlocks(segment: &segment, frame: frame, count: 192)
    let victimRefs = references.filter { segment.storageShard(of: $0) == 0 }
    let firstTargetRefs = references.filter { segment.storageShard(of: $0) == 1 }
    let secondTargetRefs = references.filter { segment.storageShard(of: $0) == 2 }
    guard victimRefs.count == 64, firstTargetRefs.count == 64,
      secondTargetRefs.count == 64
    else {
      Issue.record("compressible population did not fill fixed occupant lists")
      return
    }
    // Keep one occupant: already-empty shards are evacuation output, not targets.
    for reference in secondTargetRefs.dropFirst() {
      if !segment.discard(reference) { Issue.record("discard fixed block") }
    }
    let observedNoncopyable291 = segment.shardOccupancyCount(1) == 64
    #expect(observedNoncopyable291)
    let observedNoncopyable292 = segment.shardOccupancyCount(2) == 1
    #expect(observedNoncopyable292)
    #expect(pickCompactionTarget(segment: segment, victim: 0, blockBytes: 1) == 2)
    if let lastSparseOccupant = secondTargetRefs.first, !segment.discard(lastSparseOccupant) {
      Issue.record("discard sparse target occupant")
    }
    let observedNoncopyable297 = segment.shardOccupancyCount(2) == 0
    #expect(observedNoncopyable297)
    #expect(pickCompactionTarget(segment: segment, victim: 0, blockBytes: 1) == nil)
  }
}

/// A victim evacuation does not stop when its fullest target fills: exactly
/// the blocks that fit there pack it, and the rest move to the next shard
/// with capacity, all without changing compressed-page identities.
@Test func bestFitCompactionPassSpillsWhenFullestTargetFills() {
  withMultiShardCompressedSegment(shardCount: 3, identity: 911) { segment in
    let frame = makeNoiseFrame(noiseBytes: 768, seed: 22)
    let references = storeNoiseBlocks(segment: &segment, frame: frame, count: 12)
    let victimRefs = references.filter { segment.storageShard(of: $0) == 0 }
    let firstTargetRefs = references.filter { segment.storageShard(of: $0) == 1 }
    let secondTargetRefs = references.filter { segment.storageShard(of: $0) == 2 }
    guard victimRefs.count >= 2, !firstTargetRefs.isEmpty, !secondTargetRefs.isEmpty,
      let storedBytes = victimRefs.first?.storedBytes,
      let firstFree = segment.shardFreeBytes(1)
    else {
      Issue.record("unbalanced fixed-geometry population")
      return
    }
    // Keep one occupant: already-empty shards are evacuation output, not targets.
    for reference in secondTargetRefs.dropFirst() {
      if !segment.discard(reference) { Issue.record("discard fixed block") }
    }
    let packedMoves = firstFree / Int(storedBytes)
    guard packedMoves > 0, packedMoves < victimRefs.count else {
      Issue.record("compressed geometry does not exercise target spill")
      return
    }

    let report = executeBestFitCompactionPass(
      segment: &segment, victim: 0, blocks: compactorPassBudget())

    #expect(report.attempted == victimRefs.count)
    #expect(report.moved == victimRefs.count)
    #expect(report.failed == 0)
    #expect(!report.targetExhausted)
    #expect(report.exhaustedVictim)
    let observedNoncopyable337 = segment.shardUsedBytes(0) == 0
    #expect(observedNoncopyable337)
    let packed = victimRefs.filter { segment.storageShard(of: $0) == 1 }.count
    let spilled = victimRefs.filter { segment.storageShard(of: $0) == 2 }.count
    #expect(packed == packedMoves)
    #expect(spilled == victimRefs.count - packedMoves)
    let observedNoncopyable342 = victimRefs.allSatisfy { segment.references($0) != nil }
    #expect(observedNoncopyable342)
  }
}

/// Exact free-byte target buckets are the production target-selection path:
/// one bounded move consults the bucket head rather than walking every shard
/// of a large compressed pool. The visible movement contract is unchanged.
@Test func bestFitCompactionPassUsesExactTargetIndexWhenProvisioned() {
  withMultiShardCompressedSegment(shardCount: 8, identity: 917, targetIndexed: true) { segment in
    let frame = makeNoiseFrame(noiseBytes: 256, seed: 77)
    _ = storeNoiseBlocks(segment: &segment, frame: frame, count: 24)
    guard let victimOccupancyBefore = segment.shardOccupancyCount(0),
      victimOccupancyBefore != 0
    else {
      Issue.record("fixed geometry did not populate shard zero")
      return
    }
    let targetIndexed = segment.hasEvacuationTargetIndex()
    #expect(targetIndexed)

    let report = executeBestFitCompactionPass(segment: &segment, victim: 0, blocks: 1)

    guard let victimOccupancyAfter = segment.shardOccupancyCount(0) else {
      Issue.record("victim shard disappeared")
      return
    }
    let targetShardVisits = segment.lastEvacuationTargetShardVisits
    #expect(report.attempted == 1)
    #expect(report.moved == 1)
    #expect(report.failed == 0)
    #expect(victimOccupancyAfter == victimOccupancyBefore - 1)
    #expect(targetShardVisits == 1)
  }
}

/// A zero quantum is inert even when the victim index itself is malformed:
/// bounded maintenance must never pay victim validation or selection cost for
/// work it was not asked to do.
@Test func bestFitCompactionPassWithZeroBudgetDoesNotInspectVictim() {
  withMultiShardCompressedSegment(shardCount: 2, identity: 918, targetIndexed: true) { segment in
    let report = executeBestFitCompactionPass(segment: &segment, victim: 99, blocks: 0)
    #expect(report == CompactionPassReport())
  }
}

/// Capacity exhaustion is exact evidence rather than a hidden retry loop:
/// every victim occupant is attempted once, none moves while no target fits,
/// the scan still reports that it reached the victim-list end, and failed
/// occupants remain for a later pass after memory pressure or recompression
/// changes pool capacity.
@Test func bestFitCompactionPassReportsTargetExhaustionWithoutRetries() {
  withMultiShardCompressedSegment(shardCount: 2, identity: 912) { segment in
    let frame = makeNoiseFrame(noiseBytes: 768, seed: 33)
    let references = storeNoiseBlocks(segment: &segment, frame: frame, count: 128)
    let victimRefs = references.filter { segment.storageShard(of: $0) == 0 }
    guard let storedBytes = victimRefs.first?.storedBytes,
      let firstFree = segment.shardFreeBytes(0),
      let secondFree = segment.shardFreeBytes(1),
      !victimRefs.isEmpty
    else { Issue.record("population"); return }
    // The fill loop stopped only when neither packed tail could accept this
    // frame shape, so there is genuinely no evacuation target.
    #expect(UInt64(firstFree) < storedBytes)
    #expect(UInt64(secondFree) < storedBytes)
    let victimBytesBefore = segment.shardUsedBytes(0)

    let report = executeBestFitCompactionPass(
      segment: &segment, victim: 0, blocks: compactorPassBudget())

    #expect(report.attempted == victimRefs.count)
    #expect(report.moved == 0)
    #expect(report.failed == victimRefs.count)
    #expect(report.targetExhausted)
    #expect(report.exhaustedVictim)
    #expect(compactionWorkRemains(report))
    let observedNoncopyable417 = segment.shardUsedBytes(0) == victimBytesBefore
    #expect(observedNoncopyable417)
  }
}


/// Leave exactly two occupants in shard zero, keep shard one heavily occupied
/// and leave shard two empty for later placement evidence. The shape makes
/// shard zero the only honest evacuation victim while movement always has an
/// occupied destination in shard one.
private func fragmentShardZeroForEvacuation(
  segment: inout CompressedSegment, references: [CompressedPage]
) -> [CompressedPage] {
  let shardOneOccupants = references.filter { segment.storageShard(of: $0) == 1 }
  guard shardOneOccupants.count >= 4 else {
    Issue.record("fixed geometry did not populate shard one")
    return []
  }
  for reference in references {
    if let shard = segment.storageShard(of: reference), shard != 1,
      !segment.discard(reference)
    {
      Issue.record("discard non-victim occupant")
    }
  }
  var victimOccupants: [CompressedPage] = []
  for reference in shardOneOccupants.prefix(2) {
    guard segment.moveCompressedBlock(reference, toShard: 0) else {
      Issue.record("move victim occupant into shard zero")
      return []
    }
    victimOccupants.append(reference)
  }
  // Shard one remains heavily occupied, but leaves room for both victim
  // blocks because empty shard two is evidence capacity rather than a target.
  for reference in shardOneOccupants.dropFirst(2).prefix(2) {
    if !segment.discard(reference) { Issue.record("discard target-headroom occupant") }
  }
  guard let victimUsed = segment.shardUsedBytes(0), victimUsed <= 2048 else {
    Issue.record("fragmented shard zero is not evacuation eligible")
    return []
  }
  return victimOccupants
}

/// Victim-heap selection is the production path: one bounded quantum starts
/// the emptiest occupied shard, continuation keeps that victim instead of
/// reselecting, and the next quantum finishes it without changing block
/// identities.
@Test func evacuationPassUsesVictimHeapAndContinuesSameVictimAcrossQuanta() {
  withMultiShardCompressedSegment(shardCount: 3, identity: 914, victimIndexed: true) { segment in
    let frame = makeNoiseFrame(noiseBytes: 256, seed: 44)
    let references = storeNoiseBlocks(segment: &segment, frame: frame, count: 48)
    let victimRefs = fragmentShardZeroForEvacuation(segment: &segment, references: references)
    guard victimRefs.count == 2 else { return }
    let victimIndexed = segment.hasEvacuationVictimIndex()
    #expect(victimIndexed)

    let first = executeEvacuationCompactionPass(segment: &segment, blocks: 1)

    #expect(first.victimSelected)
    #expect(first.victim == 0)
    #expect(first.victimSelectionUsedIndex)
    #expect(first.victimSelectionShardsExamined == 0)
    #expect(first.movement.attempted == 1)
    #expect(first.movement.moved == 1)
    #expect(first.movement.failed == 0)
    #expect(first.continuationVictim == 0)
    let observedNoncopyable484 = segment.shardOccupancyCount(2) == 0
    #expect(observedNoncopyable484)

    // A smaller newer occupant now makes shard two the victim a fresh
    // selection would choose. Continuing the first evacuation must still
    // finish shard zero rather than chasing that newer fragmentation.
    var continuationTable = ReclaimTestTable()
    let smallFrame = reclaimTestBuffer(4096, fill: 0x5c)
    guard let small = segment.store(smallFrame, tagged: false, table: &continuationTable)
    else { Issue.record("small continuation distractor"); return }
    let observedNoncopyable493 = segment.storageShard(of: small) == 2
    #expect(observedNoncopyable493)
    #expect(selectCompressedPoolEvacuationVictim(segment: segment).victim == 2)

    let second = executeEvacuationCompactionPass(
      segment: &segment, blocks: compactorPassBudget(), continuingVictim: first.continuationVictim)

    #expect(second.victimSelected)
    #expect(second.victim == 0)
    #expect(!second.victimMissing)
    #expect(second.movement.attempted == 1)
    #expect(second.movement.moved == 1)
    #expect(second.movement.exhaustedVictim)
    #expect(second.continuationVictim == -1)
    let observedNoncopyable506 = segment.shardUsedBytes(0) == 0
    #expect(observedNoncopyable506)
    let observedNoncopyable507 = segment.firstOccupant(ofShard: 0) == nil
    #expect(observedNoncopyable507)
    for reference in victimRefs {
      let observedNoncopyable509 = segment.references(reference) != nil
      #expect(observedNoncopyable509)
      let observedNoncopyable510 = segment.storageShard(of: reference) != 0
      #expect(observedNoncopyable510)
    }
  }
}

/// Pools built before victim-heap metadata existed use the fixed-geometry
/// compatibility scan. The scan selects the same victim and its record count
/// proves compressed-block population is not part of the cost.
@Test func evacuationPassFallsBackToBoundedVictimScanWithoutIndex() {
  withMultiShardCompressedSegment(shardCount: 3, identity: 915) { segment in
    let frame = makeNoiseFrame(noiseBytes: 256, seed: 55)
    let references = storeNoiseBlocks(segment: &segment, frame: frame, count: 48)
    let victimRefs = fragmentShardZeroForEvacuation(segment: &segment, references: references)
    guard victimRefs.count == 2 else { return }
    let victimIndexed = segment.hasEvacuationVictimIndex()
    #expect(!victimIndexed)

    let selection = selectCompressedPoolEvacuationVictim(segment: segment)
    #expect(selection.victim == 0)
    #expect(!selection.usedVictimIndex)
    #expect(selection.shardsExamined == 3)

    let report = executeEvacuationCompactionPass(
      segment: &segment, blocks: compactorPassBudget())

    #expect(report.victimSelected)
    #expect(report.victim == 0)
    #expect(!report.victimSelectionUsedIndex)
    #expect(report.victimSelectionShardsExamined == 3)
    #expect(report.movement.attempted == 2)
    #expect(report.movement.moved == 2)
    #expect(report.movement.failed == 0)
    #expect(report.movement.exhaustedVictim)
    #expect(report.continuationVictim == -1)
    let observedNoncopyable544 = segment.shardUsedBytes(0) == 0
    #expect(observedNoncopyable544)
  }
}

/// A one-shard compressed pool may have a low-utilization occupant, but it
/// has nowhere that occupant can evacuate to. Selection must report no victim
/// rather than spending a pass proving that its only shard cannot be a target.
@Test func evacuationVictimSelectionRefusesOneShardGeometry() {
  var backing = [UInt8](repeating: 0, count: 4096)
  var slots = [CompressedSlot](repeating: CompressedSlot(), count: 64)
  backing.withUnsafeMutableBufferPointer { storage in
    slots.withUnsafeMutableBufferPointer { slotBuffer in
      guard var segment = CompressedSegment(identity: 916, storage: storage, slots: slotBuffer)
      else { Issue.record("segment"); return }
      var table = ReclaimTestTable()
      let frame = makeNoiseFrame(noiseBytes: 256, seed: 66)
      let observedNoncopyable560 = segment.store(frame, tagged: false, table: &table) != nil
      #expect(observedNoncopyable560)

      let selection = selectCompressedPoolEvacuationVictim(segment: segment)
      #expect(selection.victim == nil)
      #expect(selection.shardsExamined == 0)

      let report = executeEvacuationCompactionPass(
        segment: &segment, blocks: compactorPassBudget(), continuingVictim: 99)
      #expect(report.victimMissing)
      #expect(report.movement.attempted == 0)
    }
  }
}
