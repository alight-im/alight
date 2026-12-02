import TarwinArchAarch64
import Testing

@Test func scalableVectorLengthEncodingIsQuadwordsMinusOne() {
  #expect(ArmScalableVectorLength.encoding(forBits: 128) == 0)
  #expect(ArmScalableVectorLength.encoding(forBits: 256) == 1)
  #expect(ArmScalableVectorLength.encoding(forBits: 2048) == 15)
  #expect(ArmScalableVectorLength.bits(forEncoding: 0) == 128)
  #expect(ArmScalableVectorLength.bits(forEncoding: 15) == 2048)

  for invalid in [UInt16(0), 64, 129, 2176] {
    #expect(ArmScalableVectorLength.encoding(forBits: invalid) == nil)
  }
  #expect(ArmScalableVectorLength.bits(forEncoding: 16) == nil)
}

@Test func zcrLengthReplacementPreservesUnknownControlAndBoundsImplementation() throws {
  let current = UInt64(0xffff_ffff_ffff_ff00)
  let encoded = try #require(
    armZCREL2Value(current: current, vectorLengthBits: 512, maximumImplementedBits: 1024))

  #expect(encoded & ArmScalableVectorLength.fieldMask == 3)
  #expect(encoded & ~ArmScalableVectorLength.fieldMask == current)
  #expect(armScalableVectorLengthBits(controlValue: encoded) == 512)

  #expect(armZCREL2Value(current: current, vectorLengthBits: 1024, maximumImplementedBits: 1024) != nil)
  #expect(armZCREL2Value(current: current, vectorLengthBits: 1152, maximumImplementedBits: 1024) == nil)
  #expect(armZCREL2Value(current: current, vectorLengthBits: 129, maximumImplementedBits: 1024) == nil)
  #expect(armZCREL2Value(current: current, vectorLengthBits: 512, maximumImplementedBits: 2176) == nil)
}

@Test func smcrLengthReplacementPreservesCapabilityControls() throws {
  let capabilities = UInt64(3) << 30  // EZT0 and FA64 are composition-owned controls.
  let current = UInt64(0xaaaa_aaaa_aaaa_aaa0) | capabilities
  let encoded = try #require(
    armSMCREL2Value(current: current, vectorLengthBits: 2048, maximumImplementedBits: 2048))

  #expect(encoded & ArmScalableVectorLength.fieldMask == 15)
  #expect(encoded & (UInt64(3) << 30) == capabilities)
  #expect(encoded & ~ArmScalableVectorLength.fieldMask == current)
  #expect(armSMCREL2Value(current: current, vectorLengthBits: 2048, maximumImplementedBits: 1024) == nil)
}
