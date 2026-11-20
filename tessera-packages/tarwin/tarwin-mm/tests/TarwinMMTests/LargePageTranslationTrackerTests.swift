@testable import TarwinMM
import Testing

private let trackerLargeSize = UInt64(2 * 1024 * 1024)
private let trackerBase = UInt64(1) << 40

private struct SplitPayload: Equatable {
  let base: UInt64
  let size: UInt64
  let kind: LargePageKind
}

private func trackerProof(_ ordinal: UInt64) -> LargePagePromotionProof {
  LargePagePromotionProof(
    base: trackerBase + ordinal * trackerLargeSize,
    kind: .x64Page2MiB,
    size: trackerLargeSize)
}

@Test func largeTranslationTrackerMergesSplitsAndRejectsOverlapExactly() {
  var storage = [LargePageTranslationSlot](repeating: LargePageTranslationSlot(), count: 3)
  storage.withUnsafeMutableBufferPointer { slots in
    var tracker = LargePageTranslationTracker(slots: slots)
    let first = trackerProof(0)
    let second = trackerProof(1)
    let third = trackerProof(2)

    let firstPromoted = tracker.promote(first, architecture: .x64)
    #expect(firstPromoted)
    #expect(tracker.liveCount() == 1)
    let inFirst = tracker.translation(at: trackerBase + 4096)
    #expect(inFirst?.base == trackerBase)
    #expect(inFirst?.size == trackerLargeSize)
    #expect(inFirst?.kind == .x64Page2MiB)
    let firstEndHit = tracker.translation(at: trackerBase + trackerLargeSize)
    #expect(firstEndHit == nil)

    // Same, overlapping and architecturally mismatched extents fail closed
    // without disturbing the active translation.
    let duplicateRejected = tracker.promote(first, architecture: .x64)
    let overlapping = LargePagePromotionProof(
      base: trackerBase + 4096, kind: .x64Page2MiB, size: trackerLargeSize)
    let overlapRejected = tracker.promote(overlapping, architecture: .x64)
    let wrongArchitectureRejected = tracker.promote(second, architecture: .aarch64)
    #expect(!duplicateRejected)
    #expect(!overlapRejected)
    #expect(!wrongArchitectureRejected)
    #expect(tracker.liveCount() == 1)

    let secondPromoted = tracker.promote(second, architecture: .x64)
    let thirdPromoted = tracker.promote(third, architecture: .x64)
    #expect(secondPromoted)
    #expect(thirdPromoted)
    #expect(tracker.liveCount() == 3)

    // A mutation touching one byte inside the first extent splits that whole
    // large translation only; adjacent extents stay active.
    var splitPayloads: [SplitPayload] = []
    let splitFirst = tracker.splitIntersecting(
      base: trackerBase + trackerLargeSize - 1, length: 1
    ) { base, size, kind in
      splitPayloads.append(SplitPayload(base: base, size: size, kind: kind))
    }
    #expect(splitFirst == 1)
    #expect(splitPayloads == [SplitPayload(base: trackerBase, size: trackerLargeSize, kind: .x64Page2MiB)])
    #expect(tracker.liveCount() == 2)
    let splitFirstHit = tracker.translation(at: trackerBase + 4096)
    let survivingSecondHit = tracker.translation(at: trackerBase + trackerLargeSize + 4096)
    #expect(splitFirstHit == nil)
    #expect(survivingSecondHit != nil)

    // A range spanning the two remaining translations splits exactly those
    // two. Removal is highest-base first because the overlap walk uses the
    // predecessor of the mutation end; both payloads are exact.
    splitPayloads.removeAll()
    let splitRest = tracker.splitIntersecting(
      base: trackerBase + trackerLargeSize, length: trackerLargeSize * 2
    ) { base, size, kind in
      splitPayloads.append(SplitPayload(base: base, size: size, kind: kind))
    }
    #expect(splitRest == 2)
    #expect(splitPayloads == [
      SplitPayload(
        base: trackerBase + trackerLargeSize * 2, size: trackerLargeSize, kind: .x64Page2MiB),
      SplitPayload(
        base: trackerBase + trackerLargeSize, size: trackerLargeSize, kind: .x64Page2MiB),
    ])
    #expect(tracker.liveCount() == 0)

    // Split slots return to the fixed free list; capacity is reused exactly.
    let firstReused = tracker.promote(first, architecture: .x64)
    let secondReused = tracker.promote(second, architecture: .x64)
    let thirdReused = tracker.promote(third, architecture: .x64)
    let exhausted = tracker.promote(trackerProof(3), architecture: .x64)
    #expect(firstReused)
    #expect(secondReused)
    #expect(thirdReused)
    #expect(!exhausted)
  }
}

@Test func largeTranslationTrackerStaysProbeBoundedAtScale() {
  let capacity = 1024
  var storage = [LargePageTranslationSlot](repeating: LargePageTranslationSlot(), count: capacity)
  storage.withUnsafeMutableBufferPointer { slots in
    var tracker = LargePageTranslationTracker(slots: slots)
    var maximumMutationProbes = 0

    // Insert in a permuted order so the test does not measure only a sorted
    // append fast path. Every extent remains aligned and non-overlapping.
    for step in 0..<capacity {
      let ordinal = UInt64((step * 389) % capacity)
      let promoted = tracker.promote(trackerProof(ordinal), architecture: .x64)
      #expect(promoted)
      maximumMutationProbes = max(maximumMutationProbes, tracker.lastMutationProbes)
    }
    #expect(tracker.liveCount() == capacity)
    #expect(maximumMutationProbes < 64)

    var maximumLookupProbes = 0
    for step in stride(from: 0, to: capacity, by: 37) {
      let address = trackerBase + UInt64(step) * trackerLargeSize + 4096
      let hit = tracker.translation(at: address)
      #expect(hit?.base == trackerBase + UInt64(step) * trackerLargeSize)
      maximumLookupProbes = max(maximumLookupProbes, tracker.lastLookupProbes)
    }
    #expect(maximumLookupProbes < 32)

    // Split one page in every 41st translation. Each call does work only for
    // the one overlapping translation and remains AVL-depth bounded despite
    // the large active population.
    maximumMutationProbes = 0
    var splitTotal = 0
    for step in stride(from: 0, to: capacity, by: 41) {
      let base = trackerBase + UInt64(step) * trackerLargeSize
      var visits = 0
      splitTotal += tracker.splitIntersecting(base: base + 2048, length: 4096) { _, _, _ in
        visits += 1
      }
      #expect(visits == 1)
      maximumMutationProbes = max(maximumMutationProbes, tracker.lastMutationProbes)
    }
    #expect(splitTotal == (capacity + 40) / 41)
    #expect(tracker.liveCount() == capacity - splitTotal)
    #expect(maximumMutationProbes < 80)
  }
}

@Test func largeTranslationTrackerMatchesOracleThroughRandomizedLifecycle() {
  let capacity = 256
  var storage = [LargePageTranslationSlot](repeating: LargePageTranslationSlot(), count: capacity)
  storage.withUnsafeMutableBufferPointer { slots in
    var tracker = LargePageTranslationTracker(slots: slots)
    var active = [Bool](repeating: false, count: capacity)
    var random: UInt64 = 0x9e37_79b9_7f4a_7c15

    func draw(_ upper: UInt64) -> UInt64 {
      random ^= random << 13
      random ^= random >> 7
      random ^= random << 17
      return random % upper
    }

    var maximumMutationProbes = 0
    var maximumLookupProbes = 0
    for step in 0..<1800 {
      let ordinal = Int(draw(UInt64(capacity)))
      if !active[ordinal] && draw(3) != 0 {
        let promoted = tracker.promote(trackerProof(UInt64(ordinal)), architecture: .x64)
        #expect(promoted)
        active[ordinal] = true
        maximumMutationProbes = max(maximumMutationProbes, tracker.lastMutationProbes)
      } else {
        let startOrdinal = UInt64(draw(UInt64(capacity)))
        let start = trackerBase + startOrdinal * trackerLargeSize + draw(trackerLargeSize)
        let length = UInt64(1 + draw(trackerLargeSize * 2))
        let end = start + length
        var oracleSplit = 0
        for candidate in 0..<capacity where active[candidate] {
          let candidateBase = trackerBase + UInt64(candidate) * trackerLargeSize
          let candidateEnd = candidateBase + trackerLargeSize
          if candidateBase < end && start < candidateEnd { oracleSplit += 1 }
        }
        var visited = 0
        let split = tracker.splitIntersecting(base: start, length: length) { base, size, kind in
          #expect(size == trackerLargeSize)
          #expect(kind == .x64Page2MiB)
          #expect((base - trackerBase) % trackerLargeSize == 0)
          let victim = Int((base - trackerBase) / trackerLargeSize)
          #expect(active[victim])
          active[victim] = false
          visited += 1
        }
        #expect(split == oracleSplit)
        #expect(visited == oracleSplit)
        #expect(tracker.liveCount() == active.filter { $0 }.count)
        maximumMutationProbes = max(
          maximumMutationProbes,
          tracker.lastMutationProbes / max(1, oracleSplit))
      }

      if step % 29 == 0 {
        let lookupOrdinal = Int(draw(UInt64(capacity)))
        let address = trackerBase + UInt64(lookupOrdinal) * trackerLargeSize + 4096
        let hit = tracker.translation(at: address)
        #expect((hit != nil) == active[lookupOrdinal])
        if active[lookupOrdinal] {
          #expect(hit?.base == trackerBase + UInt64(lookupOrdinal) * trackerLargeSize)
        }
        maximumLookupProbes = max(maximumLookupProbes, tracker.lastLookupProbes)
      }
    }

    for ordinal in 0..<capacity {
      let hit = tracker.translation(
        at: trackerBase + UInt64(ordinal) * trackerLargeSize + trackerLargeSize - 1)
      #expect((hit != nil) == active[ordinal])
    }
    #expect(maximumMutationProbes < 80)
    #expect(maximumLookupProbes < 32)
  }
}
