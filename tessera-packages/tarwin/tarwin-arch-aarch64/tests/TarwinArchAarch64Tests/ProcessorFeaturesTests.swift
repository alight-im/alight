import TarwinArchAarch64
import Testing

@Test func registerAdmissionRequiresEveryNamedFeatureAndEL2() throws {
  // Index, low bit, value in one minimal accepted hardware snapshot.
  let fields = [
    (1, 16, 1), (1, 20, 1), (1, 8, 1), (1, 24, 1), (2, 4, 1), (2, 0, 1),
    (3, 16, 1), (3, 20, 2), (3, 28, 1), (3, 44, 1), (3, 52, 2), (4, 4, 1), (4, 20, 2),
    (4, 12, 1), (4, 16, 1), (4, 32, 1), (4, 36, 1), (6, 20, 1), (7, 8, 1), (7, 20, 2), (8, 32, 1),
  ]
  var v = [UInt64](repeating: 0, count: 12)
  v[0] = 8
  v[9] = 62_500_000
  for (i, shift, value) in fields { v[i] |= UInt64(value) << shift }
  func accept(_ raw: [UInt64]) -> Bool {
    raw.withUnsafeBufferPointer { ArmProcessorFeatures($0)?.w0Registers == true }
  }
  #expect(accept(v))
  for (i, shift, _) in fields {
    var missing = v
    missing[i] &= ~(15 << shift)
    #expect(!accept(missing))
    missing[i] |= 15 << shift
    #expect(!accept(missing))
  }
  var el1 = v
  el1[0] = 4
  #expect(!accept(el1))
  var noTimer = v
  noTimer[9] = 0
  #expect(!accept(noTimer))
  #expect(!accept(Array(v.prefix(11))))
}

@Test func optionalFeatureDecodingUsesExactArchitecturalFields() throws {
  var v = [UInt64](repeating: 0, count: 17)
  v[1] |= 3 << 24  // GICv4.1
  v[1] |= 2 << 28  // RASv1p1
  v[1] |= 1 << 32  // SVE
  v[1] |= 1 << 52  // RME
  v[2] |= 3 << 8  // MTE3, which includes MTE2
  v[2] |= 2 << 24  // SME2
  v[2] |= 1 << 44  // GCS
  v[4] |= 4 << 4  // FPAC in APA
  v[6] |= 6  // 52-bit physical addresses
  v[6] |= 2 << 4  // 16-bit ASIDs
  v[6] |= 2 << 20  // stage-one 16 KiB granule with LPA2
  v[6] |= 3 << 32  // stage-two 16 KiB granule with LPA2
  v[7] |= 3 << 20  // PAN3/EPAN
  v[8] |= 2 << 24  // FEAT_NV2
  v[13] |= 1  // SVE2

  let decoded = try #require(v.withUnsafeBufferPointer { ArmProcessorFeatures($0) })
  #expect(decoded.optionalFeatures.contains(.mte2))
  #expect(decoded.optionalFeatures.contains(.mte3))
  #expect(decoded.optionalFeatures.contains(.gcs))
  #expect(decoded.optionalFeatures.contains(.fpac))
  #expect(decoded.optionalFeatures.contains(.epan))
  #expect(decoded.optionalFeatures.contains(.gicv4_1))
  #expect(decoded.optionalFeatures.lpa2)
  #expect(decoded.optionalFeatures.contains(.nv2))
  #expect(decoded.optionalFeatures.contains(.rme))
  #expect(decoded.optionalFeatures.contains(.sve2))
  #expect(decoded.optionalFeatures.contains(.sme2))
  #expect(decoded.rasVersion == 2)
  #expect(decoded.asidBits == 16)
  #expect(decoded.physicalAddressBits == 52)

  var noStage2LPA2 = v
  noStage2LPA2[6] &= ~(15 << 32)
  let partial = try #require(noStage2LPA2.withUnsafeBufferPointer { ArmProcessorFeatures($0) })
  #expect(partial.optionalFeatures.contains(.lpa2Stage1))
  #expect(!partial.optionalFeatures.lpa2)

  var pauthLROnly = v
  pauthLROnly[4] &= ~(15 << 4)
  pauthLROnly[4] |= 6 << 4
  let noFPAC = try #require(pauthLROnly.withUnsafeBufferPointer { ArmProcessorFeatures($0) })
  #expect(!noFPAC.optionalFeatures.contains(.fpac))

  var nv2p1Only = v
  nv2p1Only[16] |= 2 << 20
  let noNV2 = try #require(nv2p1Only.withUnsafeBufferPointer { ArmProcessorFeatures($0) })
  #expect(!noNV2.optionalFeatures.contains(.nv2))
}
