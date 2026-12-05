import Testing

@testable import Tarboot

private func choose(
  banks: [SoCMemorySpan], reservations: [SoCMemorySpan] = [], pinned: [SoCMemorySpan] = [],
  bytes: UInt64, alignment: UInt64 = 4096, word: UInt64, cutCount: Int = 64
) -> SoCPhysicalPlacement? {
  var cuts = [UInt64](repeating: 0, count: cutCount)
  return banks.withUnsafeBufferPointer { bankBuffer in
    reservations.withUnsafeBufferPointer { reservationBuffer in
      pinned.withUnsafeBufferPointer { pinnedBuffer in
        cuts.withUnsafeMutableBufferPointer { cutBuffer in
          chooseSoCPhysicalPlacement(
            memoryBanks: bankBuffer,
            reservations: reservationBuffer,
            pinned: pinnedBuffer,
            pageSize: 4096,
            bytes: bytes,
            alignment: alignment,
            randomWord: word,
            cuts: cutBuffer)
        }
      }
    }
  }
}

private func rejectionThreshold(_ count: UInt64) -> UInt64 {
  (0 &- count) % count
}

@Test func soCPlacementChoosesEveryAlignedPositionUniformly() {
  let base: UInt64 = 0x4000_0000
  let banks = [SoCMemorySpan(base: base, length: 16 * 4096)]
  for rank in 0..<16 {
    #expect(choose(
      banks: banks, bytes: 4096, word: UInt64(rank))
      == .placement(base + UInt64(rank) * 4096))
  }
}

@Test func soCPlacementWeightsBanksByAvailableStartsNotDescriptors() {
  let low: UInt64 = 0x4000_0000
  let high: UInt64 = 0x8000_0000
  let banks = [
    SoCMemorySpan(base: low, length: 2 * 4096),
    SoCMemorySpan(base: high, length: 6 * 4096),
  ]
  #expect(choose(banks: banks, bytes: 4096, word: 0) == .placement(low))
  #expect(choose(banks: banks, bytes: 4096, word: 1) == .placement(low + 4096))
  #expect(choose(banks: banks, bytes: 4096, word: 2) == .placement(high))
  #expect(choose(banks: banks, bytes: 4096, word: 7) == .placement(high + 5 * 4096))
}

@Test func soCPlacementNeverCrossesAReservationOrPinnedExtent() {
  let base: UInt64 = 0x4000_0000
  let banks = [SoCMemorySpan(base: base, length: 8 * 4096)]
  let reservations = [SoCMemorySpan(base: base + 3 * 4096, length: 4096)]
  let pinned = [SoCMemorySpan(base: base + 5 * 4096, length: 4096)]
  let candidates = [
    base, base + 4096, base + 2 * 4096, base + 4 * 4096,
    base + 6 * 4096, base + 7 * 4096,
  ]
  // Six positions reject words below 2^64 mod 6 = 4. Adding one full
  // residue cycle keeps every accepted word outside the rejection tail while
  // preserving its rank.
  for rank in 0..<6 {
    #expect(choose(
      banks: banks, reservations: reservations, pinned: pinned,
      bytes: 4096, word: UInt64(rank + 6))
      == .placement(candidates[rank]))
  }
}

@Test func soCPlacementCountsOnlyExtentsThatFitInsideAFreeFragment() {
  let base: UInt64 = 0x4000_0000
  let banks = [SoCMemorySpan(base: base, length: 4 * 4096)]
  let pinned = [SoCMemorySpan(base: base + 2 * 4096, length: 4096)]
  // Two 4-KiB extents fit before the pin only at base; the one-page fragment
  // after the pin contributes no position.
  #expect(choose(
    banks: banks, pinned: pinned, bytes: 2 * 4096, word: 0) == .placement(base))
  #expect(choose(
    banks: banks, pinned: pinned, bytes: 5 * 4096, word: 0) == .unavailable)
}

@Test func soCPlacementRejectsModuloBiasAndAcceptsAFreshWord() {
  let base: UInt64 = 0x4000_0000
  let banks = [SoCMemorySpan(base: base, length: 3 * 4096)]
  #expect(rejectionThreshold(3) == 1)
  #expect(choose(banks: banks, bytes: 4096, word: 0) == .drawAgain)
  // Words 3...5 are outside the rejection tail and have modulo ranks 0...2.
  // Rejection changes which words are usable, not their modulo ranks.
  #expect(choose(banks: banks, bytes: 4096, word: 3) == .placement(base))
  #expect(choose(banks: banks, bytes: 4096, word: 4) == .placement(base + 4096))
  #expect(choose(banks: banks, bytes: 4096, word: 5) == .placement(base + 2 * 4096))
}

@Test func soCPlacementRoundsTheFirstStartUpWithoutRoundingUsableMemoryOutward() {
  let base: UInt64 = 0x4000_0100
  let banks = [SoCMemorySpan(base: base, length: 2 * 4096)]
  #expect(choose(banks: banks, bytes: 4096, word: 0) == .placement(0x4000_1000))
  // The trailing partial alignment granule is not usable for another page.
  #expect(choose(banks: banks, bytes: 4096, word: 1) == .placement(0x4000_1000))
}

@Test func soCPlacementRejectsAmbiguousEvidenceAndInsufficientScratch() {
  let base: UInt64 = 0x4000_0000
  let valid = [SoCMemorySpan(base: base, length: 8 * 4096)]
  let unsorted = [
    SoCMemorySpan(base: base + 4 * 4096, length: 4096),
    SoCMemorySpan(base: base + 2 * 4096, length: 4096),
  ]
  let overlapping = [
    SoCMemorySpan(base: base + 2 * 4096, length: 2 * 4096),
    SoCMemorySpan(base: base + 3 * 4096, length: 4096),
  ]
  #expect(choose(banks: valid, pinned: unsorted, bytes: 4096, word: 0) == nil)
  #expect(choose(banks: valid, reservations: overlapping, bytes: 4096, word: 0) == nil)
  #expect(choose(banks: [], bytes: 4096, word: 0) == nil)
  #expect(choose(banks: valid, bytes: 0, word: 0) == nil)
  #expect(choose(banks: valid, bytes: 4096, alignment: 2048, word: 0) == nil)
  #expect(choose(
    banks: valid,
    reservations: [SoCMemorySpan(base: base + 4096, length: 4096)],
    bytes: 4096, word: 0, cutCount: 3) == nil)
}

@Test func soCPlacementTreatsAdjacentBanksAsOneContiguousExtent() {
  let p: UInt64 = 4096
  let base: UInt64 = 0x4000_0000
  let banks = [
    SoCMemorySpan(base: base, length: 2 * p),
    SoCMemorySpan(base: base + 2 * p, length: 4 * p),
  ]
  // The merged six-page extent has four aligned three-page positions. In
  // particular, the positions crossing the node boundary at base + 2 pages
  // are suitable physical memory and must remain in the uniform draw.
  #expect(choose(banks: banks, bytes: 3 * p, word: 6) == .placement(base + 2 * p))
  #expect(choose(banks: banks, bytes: 3 * p, word: 7) == .placement(base + 3 * p))
}

@Test func soCPlacementKeepsUnalignedAdjacentBankEdgesOutOfTheDraw() {
  let p: UInt64 = 4096
  let base: UInt64 = 0x4000_0000
  let banks = [
    SoCMemorySpan(base: base, length: p + p / 2),
    SoCMemorySpan(base: base + p + p / 2, length: 2 * p + p / 2),
  ]
  // The two nodes touch at base + 1.5 pages, so inward rounding leaves the
  // whole second page outside the publishable memory map. The usable positions
  // are base, base + 2 pages and base + 3 pages; with three positions, words
  // 3...5 are outside the rejection tail and select those positions in order.
  #expect(choose(banks: banks, bytes: p, word: 3) == .placement(base))
  #expect(choose(banks: banks, bytes: p, word: 4) == .placement(base + 2 * p))
  #expect(choose(banks: banks, bytes: p, word: 5) == .placement(base + 3 * p))
}
