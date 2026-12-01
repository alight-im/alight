@testable import TarwinMM
import Testing

private func withContiguousTestSpace(
  pageSlots: Int,
  reserve: (Int) -> Bool,
  objectCount: Int = 8,
  pageCapacity: Int = 4,
  _ body: (borrowing MemoryObjectSpace, UnsafeMutablePointer<MemoryObjectSpaceIndex>) -> Void
) {
  var objectSlots = [MemoryObjectRecord](repeating: MemoryObjectRecord(), count: objectCount)
  var entrySlots = [MemoryObjectPage](repeating: MemoryObjectPage(), count: objectCount * pageCapacity)
  var pageMetadata = [MemoryPageSlot](repeating: MemoryPageSlot(), count: pageSlots)
  var memoryIndex = MemoryObjectSpaceIndex()
  var reserveWords = [UInt64](repeating: 0, count: (pageSlots + 63) / 64)
  for page in 0..<pageSlots where reserve(page) {
    reserveWords[page / 64] |= UInt64(1) << UInt64(page % 64)
  }
  var physicalWords = [UInt64](repeating: 0, count: (pageSlots + 63) / 64)
  let backing = UnsafeMutableRawPointer.allocate(byteCount: pageSlots * 4096, alignment: 4096)
  defer { backing.deallocate() }
  objectSlots.withUnsafeMutableBufferPointer { objects in
    entrySlots.withUnsafeMutableBufferPointer { entries in
      pageMetadata.withUnsafeMutableBufferPointer { pages in
        reserveWords.withUnsafeBufferPointer { reserveMap in
          physicalWords.withUnsafeBufferPointer { physicalMap in
            let bytes = UnsafeMutableRawBufferPointer(start: backing, count: pageSlots * 4096)
            guard let space = MemoryObjectSpace(
              objects: objects, entries: entries, pages: pages, bytes: bytes,
              index: &memoryIndex, pageCapacity: pageCapacity, pageSize: 4096,
              contiguousReserve: reserveMap, physicalMemory: physicalMap)
            else {
              Issue.record("contiguous test space")
              return
            }
            body(space, &memoryIndex)
          }
        }
      }
    }
  }
}

@Test func contiguousAllocationIndexLowerBoundsFragmentedReserveAtScale() {
  // 256 isolated one-page free runs would cost a linear allocator hundreds of
  // frame inspections. The length/address AVL must answer through tree depth;
  // 2^8 nodes have a height no greater than this small bound even after
  // lower-bound descent overshoots the deepest leaf by one probe.
  withContiguousTestSpace(pageSlots: 512, reserve: { $0 % 2 == 0 }, objectCount: 1, pageCapacity: 1) {
    space, memoryIndex in
    #expect(memoryIndex.pointee.contiguousFreeRoot >= 0)
    let probes = space.contiguousAllocationProbeCount(1)
    let missingProbes = space.contiguousAllocationProbeCount(2)
    #expect(probes > 0)
    #expect(probes <= 11)
    #expect(missingProbes > 0)
    #expect(missingProbes <= 11)
  }
}

@Test func contiguousFreeRunsSplitMergeAndReallocateWithoutScanning() {
  withContiguousTestSpace(pageSlots: 48, reserve: { (8..<40).contains($0) }) { space, _ in
    guard let first = space.create(kind: .contiguous, pages: 2),
      let second = space.create(kind: .contiguous, pages: 2),
      let wide = space.create(kind: .contiguous, pages: 4)
    else {
      Issue.record("initial contiguous creates")
      return
    }
    #expect(space.info(first)?.physicalBase == UInt64(8 * 4096))
    #expect(space.info(second)?.physicalBase == UInt64(10 * 4096))
    #expect(space.info(wide)?.physicalBase == UInt64(12 * 4096))

    // Release the second object before the first. The second release must
    // merge through the hole in constant time and recreate one four-page run.
    let secondDestroyed = space.destroy(second)
    let firstDestroyed = space.destroy(first)
    #expect(secondDestroyed)
    #expect(firstDestroyed)
    guard let merged = space.create(kind: .contiguous, pages: 4) else {
      Issue.record("merged contiguous create")
      return
    }
    #expect(space.info(merged)?.physicalBase == UInt64(8 * 4096))
    let mergedDestroyed = space.destroy(merged)
    let wideDestroyed = space.destroy(wide)
    #expect(mergedDestroyed)
    #expect(wideDestroyed)

    // Once every allocation is gone the entire original reserve extent is
    // available as one coalesced run again.
    guard let whole = space.create(kind: .contiguous, pages: 4) else {
      Issue.record("post-coalesce contiguous create")
      return
    }
    #expect(space.info(whole)?.physicalBase == UInt64(8 * 4096))
    let wholeDestroyed = space.destroy(whole)
    #expect(wholeDestroyed)
  }
}
