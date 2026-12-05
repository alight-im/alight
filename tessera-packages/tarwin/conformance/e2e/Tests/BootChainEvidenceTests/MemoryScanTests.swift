import BootChainEvidence
import Testing

/// Behavioral tests of the evaluator's QEMU memory-read span arithmetic.
@Suite struct MemoryScanTests {
  @Test func aScanIsPageAlignedAndClippedInsideMemory() {
    let base: UInt64 = 0x4000_0000
    let end: UInt64 = 0x4001_0000
    let span = KernelMemoryScan.range(
      start: base + 0x1001, count: 0x2000, memoryBase: base, memoryEnd: end, granule: 4096)
    #expect(span?.offset == base + 0x1000)
    #expect(span?.length == 0x2001)
  }

  @Test func anUnboundedCountStopsAtTheEndOfMemory() {
    let base: UInt64 = 0x8000_0000
    let end: UInt64 = 0x8000_6000
    let span = KernelMemoryScan.range(
      start: base + 0x1000, count: .max, memoryBase: base, memoryEnd: end, granule: 4096)
    #expect(span?.offset == base + 0x1000)
    #expect(span?.length == 0x5000)
  }

  @Test func onlyThePartOfAWindowInsideMemoryIsRead() {
    let base: UInt64 = 0x4000_0000
    let end: UInt64 = 0x4001_0000
    #expect(
      KernelMemoryScan.range(
        start: base - 0x2000, count: 0x1000, memoryBase: base, memoryEnd: end, granule: 4096) == nil)
    let span = KernelMemoryScan.range(
      start: base - 0x2000, count: 0x2800, memoryBase: base, memoryEnd: end, granule: 4096)
    #expect(span?.offset == base)
    #expect(span?.length == 0x800)
  }

  @Test func aHighHalfWindowCannotOverflowAddressArithmetic() {
    let end: UInt64 = 0xffff_ffff_ffff_0000
    let start = end - 0x1000
    let span = KernelMemoryScan.range(
      start: start, count: 2 << 20, memoryBase: 0, memoryEnd: end, granule: 4096)
    #expect(span?.offset == start)
    #expect(span?.length == 0x1000)
  }

  @Test func emptyOrOutsideSpansReadNothing() {
    let base: UInt64 = 0x4000_0000
    let end: UInt64 = 0x4001_0000
    #expect(
      KernelMemoryScan.range(start: base, count: 0, memoryBase: base, memoryEnd: end, granule: 4096)
        == nil)
    #expect(
      KernelMemoryScan.range(
        start: end, count: 4096, memoryBase: base, memoryEnd: end, granule: 4096) == nil)
    #expect(
      KernelMemoryScan.range(
        start: base, count: 4096, memoryBase: base + 1, memoryEnd: end, granule: 4096) == nil)
  }
}
