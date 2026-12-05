import Testing
@testable import Tarboot

@Test func uefiWholePageCountRoundsOnlyNonemptyRepresentableSizes() {
  #expect(uefiWholePageCount(bytes: 0) == nil)
  for bytes: UInt64 in [1, 4095, 4096, 4097, 8192] {
    guard let pages = uefiWholePageCount(bytes: bytes) else {
      Issue.record("representable file size has no page count")
      continue
    }
    #expect(UInt64(pages) * 4096 >= bytes)
    #expect(UInt64(pages - 1) * 4096 < bytes)
  }
  let maximumCount = UInt64(UInt.max >> 12)
  #expect(uefiWholePageCount(bytes: maximumCount * 4096) == UInt(maximumCount))
  #expect(uefiWholePageCount(bytes: maximumCount * 4096 + 1) == nil)
}

@Test func uefiHandoffAllocationAlwaysCoversTheWorstCasePinnedSplits() {
  #expect(uefiHandoffPageCount(regionCapacity: 0) == nil)
  for capacity in [1, 2, 32, 256, 4096] {
    guard let pages = uefiHandoffPageCount(regionCapacity: capacity) else {
      Issue.record("representable memory-map capacity has no handoff geometry")
      continue
    }
    let allocation = UInt(pages) * 4096
    #expect(allocation >= 8192)
    #expect(allocation - 4096 >= UInt(32 * (capacity + 8)))
  }
  #expect(uefiHandoffPageCount(regionCapacity: (Int.max - 4096) / 32 - 7) == nil)
}

@Test func loaderDataCopyOwnershipMayCrossAdjacentDescriptorsOnly() {
  let p = UInt64(4096)
  func region(_ base: UInt64, type: UInt32 = 2, attributes: UInt64 = 8) -> FirmwareRegion {
    FirmwareRegion(base: base, length: p, type: type, attributes: attributes)
  }
  func covered(_ regions: [FirmwareRegion], base: UInt64 = p, length: UInt64 = 2 * p) -> Bool {
    regions.withUnsafeBufferPointer {
      piecewiseLoaderDataCoverage(base: base, length: length, in: $0)
    }
  }

  let adjacent = [region(p), region(2 * p)]
  #expect(covered(adjacent))
  #expect(covered(adjacent, base: p, length: p))

  var hole = adjacent
  hole[1] = region(3 * p)
  #expect(!covered(hole))

  var conventional = adjacent
  conventional[1] = region(2 * p, type: 7)
  #expect(!covered(conventional))

  var readProtected = adjacent
  readProtected[1] = region(2 * p, attributes: 8 | 0x2000)
  #expect(!covered(readProtected))

  #expect(!covered(adjacent, base: p, length: 0))
  #expect(!covered(adjacent, base: UInt64.max - p + 1, length: p))
}
