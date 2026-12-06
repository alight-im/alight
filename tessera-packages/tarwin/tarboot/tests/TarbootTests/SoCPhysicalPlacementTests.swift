import Testing

@testable import Tarboot

private func choose(
  banks: [SoCMemorySpan], reservations: [SoCMemorySpan] = [], pinned: [SoCMemorySpan] = [],
  bytes: UInt64, alignment: UInt64 = 4096, word: UInt64
) -> SoCPhysicalPlacement? {
  banks.withUnsafeBufferPointer { bankBuffer in
    reservations.withUnsafeBufferPointer { reservationBuffer in
      pinned.withUnsafeBufferPointer { pinnedBuffer in
        chooseSoCPhysicalPlacement(
          memoryBanks: bankBuffer,
          reservations: reservationBuffer,
          pinned: pinnedBuffer,
          pageSize: 4096,
          bytes: bytes,
          alignment: alignment,
          randomWord: word)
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

@Test func soCPlacementRejectsAmbiguousEvidence() {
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

@Test func soCPlacementTreatsAnUnalignedSharedBankEdgeAsInteriorMemory() {
  let p: UInt64 = 4096
  let base: UInt64 = 0x4000_0000
  let banks = [
    SoCMemorySpan(base: base, length: p + p / 2),
    SoCMemorySpan(base: base + p + p / 2, length: 2 * p + p / 2),
  ]
  // The nodes touch at base + 1.5 pages. Their contiguous physical extent is
  // four whole pages, so a two-page allocation may start on the page straddling
  // that unaligned node boundary. Three positions reject word 0; word 4 has
  // rank 1 among the accepted residue cycle.
  #expect(choose(banks: banks, bytes: 2 * p, word: 4) == .placement(base + p))
}

@Test func soCPlacementMatchesAnIndependentEnumeratorOverHostileEvidence() {
  // A deliberately simple reference implementation: merge touching memory
  // nodes, round only the outside of each contiguous bank inward, enumerate
  // every aligned start whose whole byte extent avoids every exclusion, then
  // apply the same unbiased rejection rule. The production sweep must agree
  // exactly; it must not weight or split positions by descriptive edges.
  func reference(
    banks: [SoCMemorySpan], reservations: [SoCMemorySpan], pinned: [SoCMemorySpan],
    bytes: UInt64, alignment: UInt64, word: UInt64
  ) -> SoCPhysicalPlacement? {
    var runs: [Range<UInt64>] = []
    for bank in banks {
      let end = bank.base + bank.length
      if let last = runs.indices.last, runs[last].upperBound == bank.base {
        runs[last] = runs[last].lowerBound..<end
      } else {
        runs.append(bank.base..<end)
      }
    }
    var positions: [UInt64] = []
    for run in runs {
      let start = (run.lowerBound + 4095) & ~UInt64(4095)
      let end = run.upperBound & ~UInt64(4095)
      guard start < end else { continue }
      var candidate = (start + alignment - 1) & ~(alignment - 1)
      while candidate < end, bytes <= end - candidate {
        let candidateEnd = candidate + bytes
        let excluded = (reservations + pinned).contains {
          $0.base < candidateEnd && candidate < $0.base + $0.length
        }
        if !excluded { positions.append(candidate) }
        candidate += alignment
      }
    }
    guard !positions.isEmpty else { return .unavailable }
    let total = UInt64(positions.count)
    guard word >= (0 &- total) % total else { return .drawAgain }
    return .placement(positions[Int(word % total)])
  }

  var state: UInt64 = 0x9e37_79b9_7f4a_7c15
  func random(_ bound: UInt64) -> UInt64 {
    state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
    return state % bound
  }

  for iteration in 0..<180 {
    var banks: [SoCMemorySpan] = []
    var base: UInt64 = 0x4000_0000 + random(3) * 2048
    for _ in 0..<(2 + random(4)) {
      let length = 1024 + random(9) * 1024
      banks.append(SoCMemorySpan(base: base, length: length))
      // Usually make the next node touch, sometimes leave a physical hole.
      base += length + random(3) * 1024
    }
    banks.sort { $0.base < $1.base }

    func exclusions() -> [SoCMemorySpan] {
      var spans: [SoCMemorySpan] = []
      for _ in 0..<random(4) {
        let start = banks[0].base + random(24) * 1024
        spans.append(SoCMemorySpan(base: start, length: 512 + random(5) * 1024))
      }
      spans.sort { $0.base < $1.base }
      // The production contract takes normalized lists: drop entries that
      // overlap an earlier one, keeping adjacency and cross-list overlap.
      var normalized: [SoCMemorySpan] = []
      var end: UInt64 = 0
      for span in spans where normalized.isEmpty || span.base >= end {
        normalized.append(span)
        end = span.base + span.length
      }
      return normalized
    }
    let reservations = exclusions()
    let pinned = exclusions()
    let bytes = UInt64(1 + random(5)) * 1024
    let alignment = UInt64(1) << (12 + random(2))
    let word = random(128)
    let expected = reference(
      banks: banks, reservations: reservations, pinned: pinned,
      bytes: bytes, alignment: alignment, word: word)
    #expect(
      choose(
        banks: banks, reservations: reservations, pinned: pinned,
        bytes: bytes, alignment: alignment, word: word) == expected)
  }
}

@Test func soCPlacementFragmentedInventoryBenchmark() {
  // Thousands of touching memory nodes and interleaved exclusions remain a
  // bounded linear sweep in each of the count and select passes. Repeat the
  // draw so accidental quadratic edge revisiting dominates this loose ceiling
  // long before ordinary shared-machine noise does.
  let page: UInt64 = 4096
  var banks: [SoCMemorySpan] = []
  var reservations: [SoCMemorySpan] = []
  var pinned: [SoCMemorySpan] = []
  var base: UInt64 = 0x4000_0000
  for index in 0..<2048 {
    banks.append(SoCMemorySpan(base: base, length: page))
    if index % 3 == 0 {
      reservations.append(SoCMemorySpan(base: base + 5 * page, length: page))
    } else if index % 3 == 1 {
      pinned.append(SoCMemorySpan(base: base + 5 * page, length: page))
    }
    base += 8 * page
  }
  let clock = ContinuousClock()
  var drawn = 0
  let elapsed = clock.measure {
    for word in 0..<64 {
      if case .placement = choose(
        banks: banks, reservations: reservations, pinned: pinned,
        bytes: 2 * page, word: UInt64(word))
      { drawn += 1 }
    }
  }
  #expect(drawn != 0)
  #expect(elapsed < .seconds(20))
}
