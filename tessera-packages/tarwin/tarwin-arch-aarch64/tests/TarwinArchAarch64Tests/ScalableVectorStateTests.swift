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
