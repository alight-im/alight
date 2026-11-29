import TarwinArchRv64
import Testing

@Test func instructionCacheRangeRefusesEmptyAndOverflowingRanges() {
  #expect(RvInstructionCacheRange(base: 0x1000, byteCount: 0) == nil)
  #expect(RvInstructionCacheRange(base: UInt64.max, byteCount: 1) != nil)
  #expect(RvInstructionCacheRange(base: UInt64.max, byteCount: 2) == nil)
  #expect(!rvInstructionCacheRangeValid(base: 0x1000, byteCount: 0))
  #expect(!rvInstructionCacheRangeValid(base: UInt64.max, byteCount: 2))
  #expect(rvInstructionCacheRangeValid(base: 0x1000, byteCount: 4))
}

@Test func remoteInstructionFenceMasksFollowTheSBIHartListContract() {
  let first = RvRemoteInstructionFenceHarts(mask: 1, base: 9)
  #expect(first?.mask == 1)
  #expect(first?.base == 9)

  let sparse = RvRemoteInstructionFenceHarts(mask: (1 << 3) | (1 << 17), base: 40)
  #expect(sparse?.mask == (1 << 3) | (1 << 17))
  #expect(sparse?.base == 40)

  #expect(RvRemoteInstructionFenceHarts(mask: 0, base: 9) == nil)
  #expect(RvRemoteInstructionFenceHarts(mask: 1, base: UInt64.max) == nil)
}

@Test func remoteInstructionFenceMasksRejectOverflowingHartIDsOnly() {
  // Bit 63 names base + 63. The largest representable hart ID is valid;
  // one base higher makes that same bit overflow the hart-ID word.
  #expect(RvRemoteInstructionFenceHarts(mask: 1 << 63, base: UInt64.max - 63) != nil)
  #expect(RvRemoteInstructionFenceHarts(mask: 1 << 63, base: UInt64.max - 62) == nil)
  #expect(RvRemoteInstructionFenceHarts(mask: 1, base: UInt64.max - 1) != nil)
}

@Test func everyHartUsesTheArchitecturalBroadcastEncoding() {
  #expect(RvRemoteInstructionFenceHarts.everyHart.base == UInt64.max)
  #expect(RvRemoteInstructionFenceHarts.everyHart.mask == 0)
}
