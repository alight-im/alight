import Testing

@testable import TarwinMMHosted

private func makeIndex(_ count: Int) -> HostedRangeIndex<Int> {
  let index = HostedRangeIndex<Int>()
  let primeStride = 37
  for ordinal in 0..<count {
    let shuffled = (ordinal * primeStride) % count
    let base = UInt64(shuffled) * 0x2000
    #expect(index.insert(base..<(base + 0x1000), element: shuffled))
  }
  return index
}

@Test func rangeIndexPreservesNonOverlappingIntervalSemantics() {
  let count = 511
  let index = makeIndex(count)
  #expect(index.count == count)
  #expect(index.find(containing: 37 * 0x2000 + 0x800) == 37)
  #expect(index.find(containing: 37 * 0x2000 + 0x1000) == nil)
  #expect(index.overlaps(37 * 0x2000 - 1..<(37 * 0x2000 + 1)))
  #expect(!index.overlaps(37 * 0x2000 + 0x1000..<(37 * 0x2000 + 0x2000)))
  #expect(!index.insert(37 * 0x2000 + 0x800..<(37 * 0x2000 + 0x1800), element: -1))
  #expect(index.count == count)

  var order: [UInt64] = []
  index.forEach { range, _ in order.append(range.lowerBound) }
  #expect(order == order.sorted())
  let overlapping = index.elementsOverlapping(
    10 * 0x2000 + 0x800..<(14 * 0x2000 + 0x200))
  #expect(overlapping.map(\.element) == [10, 11, 12, 13, 14])

  for ordinal in stride(from: 0, to: count, by: 3) {
    let base = UInt64(ordinal) * 0x2000
    #expect(index.remove(base: base) == ordinal)
  }
  #expect(index.count == count - (count + 2) / 3)
  #expect(index.find(containing: 0x800) == nil)
  #expect(index.find(containing: 0x2000 + 0x800) == 1)
}

@Test func rangeIndexPointLookupDepthDoesNotFollowPopulation() {
  let small = makeIndex(256)
  _ = small.find(containing: 255 * 0x2000 + 0x800)
  let smallProbes = small.lastFindProbes
  let large = makeIndex(4096)
  _ = large.find(containing: 4095 * 0x2000 + 0x800)
  let largeProbes = large.lastFindProbes

  // AVL height grows by four levels over this sixteen-fold population
  // increase. The wider allowance absorbs insertion-order shape without
  // permitting a population-proportional scan.
  #expect(largeProbes <= smallProbes + 8)
  #expect(largeProbes < 32)
}
