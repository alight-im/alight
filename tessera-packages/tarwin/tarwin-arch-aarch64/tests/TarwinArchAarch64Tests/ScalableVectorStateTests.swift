import TarwinArchAarch64
import Testing

@Test func sveStateLayoutOrdersEveryRegisterRegionWithoutOverlap() throws {
  for length in [UInt64(16), 32, 64, 256] {
    let zBytes = try #require(ArmSVEStateLayout.zBytes(vectorLengthBytes: length))
    let predicateBytes = try #require(ArmSVEStateLayout.predicateBytes(vectorLengthBytes: length))
    let predicates = try #require(ArmSVEStateLayout.predicatesOffset(vectorLengthBytes: length))
    let ffr = try #require(ArmSVEStateLayout.ffrOffset(vectorLengthBytes: length))
    let size = try #require(ArmSVEStateLayout.size(vectorLengthBytes: length))

    #expect(zBytes == length * 32)
    #expect(predicateBytes == length / 8)
    #expect(predicates == ArmSVEStateLayout.z0Offset + Int(zBytes))
    #expect(ffr == predicates + 16 * Int(predicateBytes))
    #expect(size == ffr + Int(predicateBytes))
    #expect(ArmSVEStateLayout.z0Offset >= ArmSVEStateLayout.headerBytes)
  }
}

@Test func sveStateLayoutRejectsInvalidLengthsAndStorageShapes() throws {
  for invalid in [UInt64(0), 8, 17, 272, UInt64.max - 15] {
    #expect(!ArmSVEStateLayout.validVectorLengthBytes(invalid))
    #expect(ArmSVEStateLayout.size(vectorLengthBytes: invalid) == nil)
  }

  let length = UInt64(16)
  let size = try #require(ArmSVEStateLayout.size(vectorLengthBytes: length))
  #expect(ArmSVEStateLayout.validStorage(address: 0x1000, count: size, vectorLengthBytes: length))
  #expect(!ArmSVEStateLayout.validStorage(address: 0, count: size, vectorLengthBytes: length))
  #expect(!ArmSVEStateLayout.validStorage(address: 0x1008, count: size, vectorLengthBytes: length))
  #expect(!ArmSVEStateLayout.validStorage(address: 0x1000, count: size - 1, vectorLengthBytes: length))
}

@Test func streamingSVEStateLayoutHasNoFFRTail() throws {
  for length in [UInt64(16), 32, 64, 256] {
    let zBytes = try #require(ArmStreamingSVEStateLayout.zBytes(vectorLengthBytes: length))
    let predicateBytes = try #require(ArmStreamingSVEStateLayout.predicateBytes(vectorLengthBytes: length))
    let predicates = try #require(ArmStreamingSVEStateLayout.predicatesOffset(vectorLengthBytes: length))
    let size = try #require(ArmStreamingSVEStateLayout.size(vectorLengthBytes: length))

    #expect(predicates == ArmStreamingSVEStateLayout.z0Offset + Int(zBytes))
    #expect(size == predicates + 16 * Int(predicateBytes))
    #expect(size == 64 + 34 * Int(length))
  }

  let length = UInt64(16)
  let size = try #require(ArmStreamingSVEStateLayout.size(vectorLengthBytes: length))
  #expect(ArmStreamingSVEStateLayout.validStorage(address: 0x2000, count: size, vectorLengthBytes: length))
  #expect(!ArmStreamingSVEStateLayout.validStorage(address: 0x2008, count: size, vectorLengthBytes: length))
  #expect(!ArmStreamingSVEStateLayout.validStorage(address: 0x2000, count: size - 1, vectorLengthBytes: length))
  #expect(ArmStreamingSVEStateLayout.size(vectorLengthBytes: 17) == nil)
}

@Test func smeZAStateLayoutCoversSquareMatrixAndZT0() throws {
  for length in [UInt64(16), 32, 64, 256] {
    let zaBytes = try #require(ArmSMEZAStateLayout.zaBytes(vectorLengthBytes: length))
    let zt0 = try #require(ArmSMEZAStateLayout.zt0Offset(vectorLengthBytes: length))
    let size = try #require(ArmSMEZAStateLayout.size(vectorLengthBytes: length))

    #expect(zaBytes == length * length)
    #expect(zt0 == ArmSMEZAStateLayout.zaOffset + Int(zaBytes))
    #expect(size == zt0 + ArmSMEZAStateLayout.zt0Bytes)
    #expect(size == 128 + Int(length * length))
  }

  let length = UInt64(16)
  let size = try #require(ArmSMEZAStateLayout.size(vectorLengthBytes: length))
  #expect(size == 384)
  #expect(ArmSMEZAStateLayout.validStorage(address: 0x3000, count: size, vectorLengthBytes: length))
  #expect(!ArmSMEZAStateLayout.validStorage(address: 0x3008, count: size, vectorLengthBytes: length))
  #expect(!ArmSMEZAStateLayout.validStorage(address: 0x3000, count: size - 1, vectorLengthBytes: length))
  #expect(ArmSMEZAStateLayout.size(vectorLengthBytes: 17) == nil)
}

@Test func smeControlStateIsExactAndStreamingPolicyIsExplicit() throws {
  #expect(ArmSMEStatusControl.exactly(0) == [])
  #expect(ArmSMEStatusControl.exactly(1) == [.streamingMode])
  #expect(ArmSMEStatusControl.exactly(2) == [.za])
  #expect(ArmSMEStatusControl.exactly(3) == [.streamingMode, .za])
  #expect(ArmSMEStatusControl.exactly(4) == nil)
  #expect(ArmSMEStatusControl.exactly(UInt64(1) << 63) == nil)

  let unrelated = UInt64(1) << 5
  let current = unrelated | ArmSMEStreamingControl.fa64Mask | 0xf
  let smcr = try #require(ArmSMEStreamingControl.tarwinSMCRValue(
    current: current, vectorLengthBits: 256, maximumImplementedBits: 2048))
  #expect(!ArmSMEStreamingControl.fa64Enabled(smcr))
  #expect(ArmSMEStreamingControl.zt0Enabled(smcr))
  #expect(smcr & unrelated != 0)
  #expect(armScalableVectorLengthBits(controlValue: smcr) == 256)
  #expect(ArmSMEStreamingControl.tarwinSMCRValue(
    current: current, vectorLengthBits: 4096, maximumImplementedBits: 2048) == nil)
}
