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

