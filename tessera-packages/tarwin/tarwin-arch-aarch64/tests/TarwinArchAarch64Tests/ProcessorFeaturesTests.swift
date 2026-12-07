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
  v[7] |= 2  // FEAT_HAFDBS access flag and dirty state
  v[8] |= 2 << 24  // FEAT_NV2
  v[13] |= 1  // SVE2
  v[15] |= 1  // FEAT_TCR2
  v[15] |= 1 << 8  // FEAT_S1PIE
  v[15] |= 1 << 16  // FEAT_S1POE
  v[3] |= 2 << 56  // FEAT_TLBIRANGE
  v[3] |= 1 << 60  // FEAT_RNG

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
  #expect(decoded.optionalFeatures.contains(.translationControl2))
  #expect(decoded.optionalFeatures.contains(.stage1PermissionIndirection))
  #expect(decoded.optionalFeatures.contains(.stage1PermissionOverlay))
  #expect(decoded.optionalFeatures.contains(.tlbiRange))
  #expect(decoded.optionalFeatures.contains(.hardwareAccessFlag))
  #expect(decoded.optionalFeatures.contains(.hardwareDirtyState))
  #expect(decoded.rasVersion == 2)
  #expect(decoded.randomNumberGenerator)

  var fractionalRAS = v
  fractionalRAS[1] &= ~(15 << 28)
  fractionalRAS[1] |= 1 << 28  // base FEAT_RAS
  fractionalRAS[2] |= 1 << 12  // RAS_frac: FEAT_RASv1p1
  let normalized = try #require(fractionalRAS.withUnsafeBufferPointer { ArmProcessorFeatures($0) })
  #expect(normalized.rasVersion == 2)

  var rasV2 = v
  rasV2[1] &= ~(15 << 28)
  rasV2[1] |= 3 << 28
  let version2 = try #require(rasV2.withUnsafeBufferPointer { ArmProcessorFeatures($0) })
  #expect(version2.rasVersion == 3)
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

  var tlbiOSOnly = v
  tlbiOSOnly[3] &= ~(15 << 56)
  tlbiOSOnly[3] |= 1 << 56
  let noRange = try #require(tlbiOSOnly.withUnsafeBufferPointer { ArmProcessorFeatures($0) })
  #expect(!noRange.optionalFeatures.contains(.tlbiRange))

  var accessOnly = v
  accessOnly[7] &= ~UInt64(15)
  accessOnly[7] |= 1
  let accessDecoded = try #require(accessOnly.withUnsafeBufferPointer { ArmProcessorFeatures($0) })
  #expect(accessDecoded.optionalFeatures.contains(.hardwareAccessFlag))
  #expect(!accessDecoded.optionalFeatures.contains(.hardwareDirtyState))

  var tableAccessEncoding = v
  tableAccessEncoding[7] &= ~UInt64(15)
  tableAccessEncoding[7] |= 3
  let tableAccessDecoded = try #require(
    tableAccessEncoding.withUnsafeBufferPointer { ArmProcessorFeatures($0) })
  #expect(tableAccessDecoded.optionalFeatures.contains(.hardwareAccessFlag))
  #expect(tableAccessDecoded.optionalFeatures.contains(.hardwareDirtyState))
  #expect(tableAccessDecoded.optionalFeatures.contains(.hardwareTableAccessFlag))
  #expect(!tableAccessDecoded.optionalFeatures.contains(.hardwareDirtyBitmap))

  var dirtyBitmapEncoding = v
  dirtyBitmapEncoding[7] &= ~UInt64(15)
  dirtyBitmapEncoding[7] |= 4
  let dirtyBitmapDecoded = try #require(
    dirtyBitmapEncoding.withUnsafeBufferPointer { ArmProcessorFeatures($0) })
  #expect(dirtyBitmapDecoded.optionalFeatures.contains(.hardwareAccessFlag))
  #expect(dirtyBitmapDecoded.optionalFeatures.contains(.hardwareDirtyState))
  #expect(dirtyBitmapDecoded.optionalFeatures.contains(.hardwareTableAccessFlag))
  #expect(dirtyBitmapDecoded.optionalFeatures.contains(.hardwareDirtyBitmap))

  var reservedOverlay = v
  reservedOverlay[15] &= ~(15 << 16)
  reservedOverlay[15] |= 2 << 16
  let noOverlay = try #require(reservedOverlay.withUnsafeBufferPointer { ArmProcessorFeatures($0) })
  #expect(!noOverlay.optionalFeatures.contains(.stage1PermissionOverlay))
}

@Test func processorSetIntersectsOptionalFeaturesAndRejectsAnyMandatoryMiss() throws {
  func snapshot(mandatory: Bool, optionalWord: UInt64, mte: UInt64, asid: UInt64,
    physical: UInt64, ras: UInt64, rng: UInt64 = 1, mmfr3: UInt64 = 0
  ) -> [UInt64] {
    var raw = [UInt64](repeating: 0, count: 17)
    raw[0] = 8
    raw[9] = 24_000_000
    if mandatory {
      for (index, shift, value) in [
        (1, 16, 1), (1, 20, 1), (1, 8, 1), (1, 24, 1), (2, 4, 1), (2, 0, 1),
        (3, 16, 1), (3, 20, 2), (3, 28, 1), (3, 44, 1), (3, 52, 2), (4, 4, 1),
        (4, 20, 2), (4, 12, 1), (4, 16, 1), (4, 32, 1), (4, 36, 1), (6, 20, 1),
        (7, 8, 1), (7, 20, 2), (8, 32, 1),
      ] {
        raw[index] |= UInt64(value) << shift
      }
    }
    raw[1] |= optionalWord | ras << 28
    raw[2] |= mte << 8
    raw[3] |= rng << 60
    raw[6] |= asid << 4 | physical
    raw[15] |= mmfr3
    return raw
  }

  let first = try #require(
    snapshot(mandatory: true, optionalWord: 3 << 24, mte: 3, asid: 2, physical: 6, ras: 2)
      .withUnsafeBufferPointer { ArmProcessorFeatures($0) })
  var secondRASSnapshot = snapshot(
    mandatory: true, optionalWord: 1 << 24, mte: 2, asid: 0, physical: 5, ras: 1)
  // The second implementer encodes the same FEAT_RASv1p1 error-record
  // architecture through the original RAS value plus RAS_frac.
  secondRASSnapshot[2] |= 1 << 12
  let second = try #require(
    secondRASSnapshot.withUnsafeBufferPointer { ArmProcessorFeatures($0) })
  var set = ArmProcessorSetFeatures()
  #expect(!set.supportsTarwin)
  set.insert(first)
  set.insert(second)

  #expect(set.supportsTarwin)
  #expect(set.cpuCount == 2)
  #expect(set.commonOptionalFeatures.contains(.mte2))
  #expect(!set.commonOptionalFeatures.contains(.mte3))
  #expect(!set.commonOptionalFeatures.contains(.gicv4_1))
  #expect(set.featureIsMachineWide(.mte2))
  #expect(!set.featureIsMachineWide(.mte3))
  #expect(set.minimumASIDBits == 8)
  #expect(set.minimumPhysicalAddressBits == 48)
  #expect(set.uniformRASVersion == 2)
  #expect(set.randomNumberGeneratorOnEveryCPU)

  let noRNG = try #require(
    snapshot(mandatory: true, optionalWord: 1 << 24, mte: 2, asid: 0, physical: 5, ras: 2, rng: 0)
      .withUnsafeBufferPointer { ArmProcessorFeatures($0) })
  var mixedRNG = ArmProcessorSetFeatures()
  mixedRNG.insert(first)
  mixedRNG.insert(noRNG)
  #expect(mixedRNG.supportsTarwin)
  #expect(!mixedRNG.randomNumberGeneratorOnEveryCPU)

  let overlayed = try #require(
    snapshot(
      mandatory: true, optionalWord: 1 << 24, mte: 2, asid: 2, physical: 6, ras: 2,
      mmfr3: 1 << 16
    ).withUnsafeBufferPointer { ArmProcessorFeatures($0) })
  var overlaySet = ArmProcessorSetFeatures()
  overlaySet.insert(overlayed)
  #expect(overlaySet.featureIsMachineWide(.stage1PermissionOverlay))
  overlaySet.insert(second)
  #expect(!overlaySet.featureIsMachineWide(.stage1PermissionOverlay))

  let reservedASID = try #require(
    snapshot(mandatory: true, optionalWord: 3 << 24, mte: 3, asid: 1, physical: 6, ras: 2)
      .withUnsafeBufferPointer { ArmProcessorFeatures($0) })
  #expect(reservedASID.asidBits == 0)
  var invalidASIDSet = ArmProcessorSetFeatures()
  invalidASIDSet.insert(reservedASID)
  #expect(!invalidASIDSet.supportsTarwin)

  let weak = try #require(
    snapshot(mandatory: false, optionalWord: 3 << 24, mte: 3, asid: 2, physical: 6, ras: 2)
      .withUnsafeBufferPointer { ArmProcessorFeatures($0) })
  set.insert(weak)
  #expect(!set.supportsTarwin)
  #expect(!set.featureIsMachineWide(.mte2))
}
