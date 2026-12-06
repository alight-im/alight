import Testing
@testable import Tarboot

@Test func fullVirtualEntropyOrNoPlacement() throws {
  let align: UInt64 = 1 << 21
  let slots: UInt64 = 1 << 18
  let start: UInt64 = 0xffff_8000_0000_0000
  let end = start + (slots - 1) * align + 4096
  for word: UInt64 in [0, 1, slots - 1, slots, .max] {
    #expect(chooseKernelVirtualBase(region: start..<end, bytes: 4096, alignment: align, word: word) == start + word % slots * align)
  }
  #expect(chooseKernelVirtualBase(region: start..<(end-1), bytes: 4096, alignment: align, word: 0) == nil)
  #expect(chooseKernelVirtualBase(region: start..<end, bytes: .max, alignment: align, word: 0) == nil)
  #expect(chooseKernelVirtualBase(region: (start+1)..<end, bytes: 4096, alignment: align, word: 0) == nil)
  #expect(chooseKernelVirtualBase(region: 0..<end, bytes: 4096, alignment: align, word: 0) == nil)
}

@Test func weightedPhysicalSlotsExcludeReservedAndWrappingExtents() {
  let p: UInt64 = 4096
  func region(_ base: UInt64, _ pages: UInt64, type: UInt32 = 7, attrs: UInt64 = 8) -> FirmwareRegion {
    FirmwareRegion(base: base*p, length: pages*p, type: type, attributes: attrs)
  }
  let map = [region(0,3), region(3,6,type: 2), region(9,4,attrs: 8 | (1<<18)), region(13,5),
    region(20,1,attrs: 0), region(21,2,attrs: 8 | (1<<63))]
  map.withUnsafeBufferPointer { entries in
    for (rank, expected): (UInt64, UInt64) in [(0,1),(1,2),(2,13),(3,14),(4,15),(5,16),(6,17)] {
      #expect(physicalBase(entries, bytes: p, alignment: p, word: 7+rank) == expected*p)
    }
    for (word, expected): (UInt64, UInt64) in [(2,14), (3,16)] {
      #expect(physicalBase(entries, bytes: 2*p, alignment: 2*p, word: word) == expected*p)
    }
    #expect(physicalBase(entries, bytes: 6*p, alignment: p, word: .max) == nil)
  }
  #expect(unbiasedRank(0, count: 3) == nil)
  #expect(unbiasedRank(1, count: 3) == 1)
  #expect(unbiasedRank(0, count: 0) == nil)
  #expect(CandidateSpan(FirmwareRegion(base: .max-4095, length: 4096, type: 7, attributes: 8), bytes: p, alignment: p) == nil)
}

@Test func physicalPlacementCoalescesAdjacentUnallocatedMemoryWithoutLosingBoundaries() {
  let p: UInt64 = 4096
  func region(_ base: UInt64, _ pages: UInt64, type: UInt32 = 7, attrs: UInt64 = 8) -> FirmwareRegion {
    FirmwareRegion(base: base * p, length: pages * p, type: type, attributes: attrs)
  }

  // Two adjacent one-page conventional descriptors are one two-position
  // extent for a two-page kernel reservation. Splitting them at the firmware
  // descriptor edge would make that same physical memory unplaceable.
  let adjacent = [region(4, 1), region(5, 1)]
  adjacent.withUnsafeBufferPointer { entries in
    #expect(physicalBase(entries, bytes: 2 * p, alignment: p, word: 0) == 4 * p)
  }

  // Four adjacent pages have three two-page positions; rank, not descriptor
  // membership, chooses among them. A loader-data interruption or an attribute
  // change still terminates the contiguous free extent.
  let fragmented = [
    region(8, 1), region(9, 1), region(10, 1), region(11, 1),
    region(12, 2, type: 2),
    region(14, 1), region(15, 1, attrs: 8 | (1 << 18)), region(16, 1),
  ]
  fragmented.withUnsafeBufferPointer { entries in
    #expect(physicalBase(entries, bytes: 2 * p, alignment: p, word: 0) == 8 * p)
    #expect(physicalBase(entries, bytes: 2 * p, alignment: p, word: 1) == 9 * p)
    #expect(physicalBase(entries, bytes: 2 * p, alignment: p, word: 2) == 10 * p)
    #expect(physicalBase(entries, bytes: 3 * p, alignment: p, word: 0) == 8 * p)
    #expect(physicalBase(entries, bytes: 3 * p, alignment: p, word: 1) == 9 * p)
    #expect(physicalBase(entries, bytes: 4 * p, alignment: p, word: 0) == 8 * p)
    #expect(physicalBase(entries, bytes: 5 * p, alignment: p, word: 0) == nil)
  }
}

@Test func physicalPlacementDescriptorWalkBenchmark() {
  // Thousands of firmware descriptors remain one bounded pass in each of the
  // count and select phases. Alternating one-page free and allocated fragments
  // is the hostile descriptor shape: the walk must not become quadratic in
  // the number of edges it coalesces or closes.
  let p: UInt64 = 4096
  var entries: [FirmwareRegion] = []
  for index in 0..<4096 {
    let base = UInt64(index * 2) * p
    entries.append(FirmwareRegion(base: base, length: p, type: 7, attributes: 8))
    entries.append(FirmwareRegion(base: base + p, length: p, type: 2, attributes: 8))
  }
  let clock = ContinuousClock()
  var placed = 0
  let elapsed = clock.measure {
    entries.withUnsafeBufferPointer { regions in
      for word in 0..<64 {
        if physicalBase(regions, bytes: p, alignment: p, word: UInt64(word)) != nil { placed += 1 }
      }
    }
  }
  #expect(placed == 64)
  #expect(elapsed < .seconds(20))
}

