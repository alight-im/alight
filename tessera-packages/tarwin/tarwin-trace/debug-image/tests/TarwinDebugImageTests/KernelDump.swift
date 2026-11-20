import Testing

@testable import TarwinDebugImage

private func dumpExtent(_ index: UInt64) -> DumpExtent? {
  if index == 0 { return DumpExtent(base: 100, bytes: 3) }
  if index == 1 { return DumpExtent(base: 200, bytes: 2) }
  return nil
}
private func overlappingExtent(_ index: UInt64) -> DumpExtent? {
  if index == 0 { return DumpExtent(base: 100, bytes: 3) }
  if index == 1 { return DumpExtent(base: 102, bytes: 2) }
  return nil
}
private func memoryByte(_ base: UInt64, _ offset: UInt64) -> UInt8 {
  UInt8((base + offset) & 255)
}

@Test
func kernelDumpIsCommittedOnlyAfterEveryExtentAndChecksum() {
  var storage = [UInt8](repeating: 0, count: 69)
  var writes = 0
  var flushes = 0
  let written = writeKernelDump(
    debugImage: true, capacity: 69, extentCount: 2, extent: dumpExtent,
    readMemory: memoryByte,
    write: {
      storage[Int($0)] = $1
      writes += 1
    },
    flush: { flushes += 1 })
  #expect(written)
  #expect(validKernelDumpBytes(69, { storage[Int($0)] }) == 5)
  #expect(storage[0] == KernelDumpLayout.committed)
  #expect(storage[4] == 2 && storage[8] == 5)
  #expect(storage[32] == 100 && storage[40] == 3 && storage[48] == 200 && storage[56] == 2)
  #expect(Array(storage[64..<69]) == [100, 101, 102, 200, 201])
  #expect(flushes == 4)
  storage[68] ^= 1
  #expect(validKernelDumpBytes(69, { storage[Int($0)] }) == 0)
}

@Test
func dumpPreflightRejectsReleaseOverlapAndInsufficientPartitionWithoutWriting() {
  let storage = [UInt8](repeating: 42, count: 69)
  var writes = 0
  func attempt(
    _ debug: Bool, _ capacity: UInt64, _ count: UInt64,
    _ extents: (UInt64) -> DumpExtent?
  ) -> Bool {
    writeKernelDump(
      debugImage: debug, capacity: capacity, extentCount: count, extent: extents,
      readMemory: memoryByte,
      write: { _, _ in writes += 1 }, flush: {})
  }
  #expect(!attempt(false, 69, 2, dumpExtent))
  #expect(!attempt(true, 68, 2, dumpExtent))
  #expect(!attempt(true, 69, 2, overlappingExtent))
  #expect(!attempt(true, 69, 0, dumpExtent))
  #expect(writes == 0 && storage.allSatisfy { $0 == 42 })
}
