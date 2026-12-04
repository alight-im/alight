import Tarboot
import Testing

@Test func kernelVirtualBaseIsTheFixedUpperHalfUniformPositionSet() {
  let alignment: UInt64 = 1 << 21
  let slots: UInt64 = 1 << 18
  let start: UInt64 = 0xffff_8000_0000_0000
  let end = start + slots * alignment
  let bytes = alignment

  // The position count is fixed at 2^18: upper entropy bits do not enlarge or
  // bias the set, and the lowest and highest positions are both reachable.
  #expect(chooseKernelVirtualBase(region: start..<end, bytes: bytes, alignment: alignment, word: 0) == start)
  #expect(
    chooseKernelVirtualBase(region: start..<end, bytes: bytes, alignment: alignment, word: slots - 1)
      == start + (slots - 1) * alignment)
  #expect(
    chooseKernelVirtualBase(region: start..<end, bytes: bytes, alignment: alignment, word: 1)
      == chooseKernelVirtualBase(
        region: start..<end, bytes: bytes, alignment: alignment, word: 1 + slots))

  // A lower-half region, a misaligned region, or a region too short for the
  // complete image at every one of the fixed positions has no narrower draw.
  #expect(chooseKernelVirtualBase(region: 0..<end, bytes: bytes, alignment: alignment, word: 0) == nil)
  #expect(
    chooseKernelVirtualBase(region: (start + 1)..<end, bytes: bytes, alignment: alignment, word: 0)
      == nil)
  #expect(
    chooseKernelVirtualBase(region: start..<(end - 1), bytes: bytes, alignment: alignment, word: 0)
      == nil)
}

private func physicalPlacement(
  bytes: UInt64, word: UInt64
) -> SoCPhysicalPlacement? {
  let page: UInt64 = 4096
  let banks = [SoCMemorySpan(base: 0, length: 16 * page)]
  let reservations = [SoCMemorySpan(base: 4 * page, length: 4 * page)]
  let pinned = [SoCMemorySpan(base: 12 * page, length: page)]
  var cuts = [UInt64](repeating: 0, count: 16)
  return banks.withUnsafeBufferPointer { memory in
    reservations.withUnsafeBufferPointer { reserved in
      pinned.withUnsafeBufferPointer { pins in
        cuts.withUnsafeMutableBufferPointer { scratch in
          chooseSoCPhysicalPlacement(
            memoryBanks: memory, reservations: reserved, pinned: pins,
            pageSize: page, bytes: bytes, alignment: page, randomWord: word, cuts: scratch)
        }
      }
    }
  }
}

@Test func physicalPlacementWeightsEveryUsableAlignedPositionEqually() {
  let page: UInt64 = 4096

  // The free positions are 0,1,2,3,8,9,10,11,13,14,15 pages: eleven total.
  // For eleven positions the first five 64-bit words fall in the rejection
  // tail. They must be redrawn rather than folded into a biased modulo index.
  for word in 0..<UInt64(5) {
    #expect(physicalPlacement(bytes: page, word: word) == .drawAgain)
  }
  // Accepted words use the full word modulo the position count. Ranks walk
  // every free aligned start in address order, not merely the first position
  // of each free descriptor.
  #expect(physicalPlacement(bytes: page, word: 11) == .placement(0))
  #expect(physicalPlacement(bytes: page, word: 12) == .placement(page))
  #expect(physicalPlacement(bytes: page, word: 13) == .placement(2 * page))
  #expect(physicalPlacement(bytes: page, word: 20) == .placement(14 * page))

  // Multi-page extents remove positions only at segment tails. For a two-page
  // extent the usable ranks end at page 14 rather than treating each bank or
  // exclusion as one equally weighted object.
  #expect(physicalPlacement(bytes: 2 * page, word: 0) == .placement(0))
  #expect(physicalPlacement(bytes: 2 * page, word: 7) == .placement(14 * page))
}
