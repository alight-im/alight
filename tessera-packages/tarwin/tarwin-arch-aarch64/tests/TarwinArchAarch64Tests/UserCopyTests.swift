import TarwinArchAarch64
import Testing

@Test func userByteSpanValidationIsExactAndZeroLengthPerformsNoAccess() {
  let range = UInt64(1 << 32)..<UInt64(1 << 40)
  #expect(armUserByteSpanValid(address: 0, count: 0, in: range))
  #expect(armUserByteSpanValid(address: range.lowerBound, count: 1, in: range))
  #expect(armUserByteSpanValid(address: range.upperBound - 8, count: 8, in: range))
  #expect(!armUserByteSpanValid(address: range.upperBound - 8, count: 9, in: range))
  #expect(!armUserByteSpanValid(address: range.lowerBound - 1, count: 1, in: range))
  #expect(!armUserByteSpanValid(address: range.upperBound, count: 1, in: range))
  #expect(!armUserByteSpanValid(address: UInt64.max, count: 2, in: range))
  #expect(!armUserByteSpanValid(address: range.lowerBound, count: 1, in: range.lowerBound..<range.lowerBound))
}

@Test func userCopyChunkShapeRequiresCompatibleRelativeAlignment() {
  #expect(armUserCopyMayUseDoublewords(kernelAddress: 0x1000, userAddress: 0x2000))
  #expect(armUserCopyMayUseDoublewords(kernelAddress: 0x1003, userAddress: 0x2003))
  #expect(!armUserCopyMayUseDoublewords(kernelAddress: 0x1000, userAddress: 0x2001))
  #expect(armUserCopyHeadByteCount(userAddress: 0x2000) == 0)
  #expect(armUserCopyHeadByteCount(userAddress: 0x2001) == 7)
  #expect(armUserCopyHeadByteCount(userAddress: 0x2007) == 1)
}

private func completeCopyFaults() -> ArmExpectedUserCopyFaults {
  ArmExpectedUserCopyFaults(
    load8Access: 0x100, load8Fixup: 0x108,
    store8Access: 0x110, store8Fixup: 0x118,
    copyinHeadAccess: 0x200, copyinChunkAccess: 0x208,
    copyinTailAccess: 0x210, copyinByteAccess: 0x218,
    copyinFixup: 0x220,
    copyoutHeadAccess: 0x300, copyoutChunkAccess: 0x308,
    copyoutTailAccess: 0x310, copyoutByteAccess: 0x318,
    copyoutFixup: 0x320)
}

@Test func expectedUserCopyFaultsMatchOnlyExactAccessSymbols() {
  let faults = completeCopyFaults()
  #expect(faults.isComplete)
  #expect(faults.fixup(for: 0x100) == 0x108)
  #expect(faults.fixup(for: 0x110) == 0x118)
  #expect(faults.fixup(for: 0x200) == 0x220)
  #expect(faults.fixup(for: 0x208) == 0x220)
  #expect(faults.fixup(for: 0x210) == 0x220)
  #expect(faults.fixup(for: 0x218) == 0x220)
  #expect(faults.fixup(for: 0x300) == 0x320)
  #expect(faults.fixup(for: 0x308) == 0x320)
  #expect(faults.fixup(for: 0x310) == 0x320)
  #expect(faults.fixup(for: 0x318) == 0x320)
  #expect(faults.fixup(for: 0x201) == nil)
  #expect(faults.fixup(for: 0) == nil)
  #expect(ArmExpectedUserCopyFaults.empty.isComplete == false)
  #expect(ArmExpectedUserCopyFaults.empty.fixup(for: 0x200) == nil)
}

@Test func populatedUserCopyFaultWordsUseExactLinkOrderAndFailClosed() {
  let words: [UInt64] = [
    0x100, 0x108, 0x110, 0x118,
    0x200, 0x208, 0x210, 0x218, 0x220,
    0x300, 0x308, 0x310, 0x318, 0x320,
    0xdead,
  ]
  let decoded = words.withUnsafeBufferPointer { ArmExpectedUserCopyFaults(populatedWords: $0) }
  #expect(decoded == completeCopyFaults())
  #expect(decoded?.fixup(for: 0x218) == 0x220)
  #expect(decoded?.fixup(for: 0x318) == 0x320)

  let short = Array(words.prefix(ArmExpectedUserCopyFaults.populatedWordCount - 1))
  #expect(short.withUnsafeBufferPointer { ArmExpectedUserCopyFaults(populatedWords: $0) } == nil)
  var zeroed = words
  zeroed[8] = 0
  #expect(zeroed.withUnsafeBufferPointer { ArmExpectedUserCopyFaults(populatedWords: $0) } == nil)
}
