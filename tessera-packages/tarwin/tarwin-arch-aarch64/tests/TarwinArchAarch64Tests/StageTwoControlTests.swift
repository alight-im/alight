import TarwinArchAarch64
import Testing

private let stage2LPA2Features = ArmOptionalProcessorFeatures([.lpa2Stage2])

private func makeStage2Control(
  input: UInt8 = 36,
  output: UInt8 = 40,
  vmidBits: UInt8 = 8,
  format: ArmStage2DescriptorFormat = .bits48,
  access: Bool = false,
  dirty: Bool = false,
  features: ArmOptionalProcessorFeatures = []
) -> ArmStage2TranslationControl? {
  ArmStage2TranslationControl(
    inputAddressBits: input, outputAddressBits: output, vmidBits: vmidBits,
    format: format, hardwareAccessFlag: access, hardwareDirtyState: dirty,
    optionalFeatures: features)
}

/// Input-width geometry behavior: each width selects Tarwin's minimum-two-
/// level concatenating walk, and root indexes cover exactly the input bits
/// that lower levels do not.
@Test func stage2GeometrySelectsArchitecturalStartLevelAndRootShape() throws {
  // Tarwin keeps at least two levels even for a tiny input width so level-two
  // blocks retain the hypervisor's huge-page shape. The architectural root is
  // tiny, while backing may still be a whole pinned frame.
  let small = try #require(ArmStage2TranslationGeometry(inputAddressBits: 25))
  #expect(small.levelCount == 2 && small.startLevel == 2)
  #expect(small.rootIndexBits == 0 && small.rootTableBytes == 8)
  #expect(small.rootConcatenatedTableCount == 1)
  #expect(small.walkIndex(ipa: 0, level: 2) == 0)
  #expect(small.walkIndex(ipa: 1 << 14, level: 3) == 1)

  let concatenatedOne = try #require(ArmStage2TranslationGeometry(inputAddressBits: 26))
  #expect(concatenatedOne.levelCount == 2 && concatenatedOne.startLevel == 2)
  #expect(concatenatedOne.rootIndexBits == 1 && concatenatedOne.rootTableBytes == 16)
  #expect(concatenatedOne.walkIndex(ipa: 1 << 25, level: 2) == 1)
  #expect(concatenatedOne.walkIndex(ipa: 1 << 14, level: 3) == 1)

  let two = try #require(ArmStage2TranslationGeometry(inputAddressBits: 36))
  #expect(two.levelCount == 2 && two.startLevel == 2)
  #expect(two.rootIndexBits == 11 && two.rootTableBytes == 16384)
  #expect(two.walkIndex(ipa: 1 << 25, level: 2) == 1)
  #expect(two.walkIndex(ipa: 1 << 14, level: 3) == 1)

  let wide = try #require(ArmStage2TranslationGeometry(inputAddressBits: 51))
  #expect(wide.levelCount == 3 && wide.startLevel == 1)
  #expect(wide.rootIndexBits == 15 && wide.rootTableBytes == 262144)
  #expect(wide.rootConcatenatedTableCount == 16)
  #expect(wide.walkIndex(ipa: (UInt64(1) << 51) - 1, level: 1) == 32767)
  #expect(wide.walkIndex(ipa: UInt64(1) << 51, level: 1) == nil)
  #expect(wide.walkIndex(ipa: 0, level: 0) == nil)

  #expect(ArmStage2TranslationGeometry(inputAddressBits: 24) == nil)
  #expect(ArmStage2TranslationGeometry(inputAddressBits: 52) == nil)
}

/// Validation is fixed arithmetic across the whole architectural width
/// interval rather than a scan or a partial-width special case.
@Test func stage2GeometryValidationCoversTheWholeInputWidthInterval() {
  var valid = 0
  for bits in UInt8(0)...UInt8(64) {
    if ArmStage2TranslationGeometry(inputAddressBits: bits) != nil { valid += 1 }
  }
  #expect(valid == 27)
}

/// Control construction and decoding round-trip exact architectural meaning;
/// optional capabilities are encoded only after feature evidence.
@Test func stage2ControlRoundTripsItsBehavioralMeaning() throws {
  let control = try #require(makeStage2Control(input: 36, output: 40, vmidBits: 8))
  let decoded = try #require(ArmStage2TranslationControl(rawValue: control.rawValue))
  #expect(decoded == control)
  #expect(control.rawValue & 0x3f == 28)  // T0SZ names 36 input bits.
  #expect((control.rawValue >> 6) & 3 == 1)  // SL0 starts the two-level walk at L2.
  #expect(control.rawValue & (1 << 31) != 0)  // architecturally required RES1.
  // Parity with the existing hypervisor composition's 36-bit-input,
  // 40-bit-output, two-level VTCR prototype proves the general encoder did
  // not drift from the regime already running in tarwin-hv.
  #expect(control.rawValue == 0x8002_b55c)

  let vmid16 = ArmOptionalProcessorFeatures([.vmid16])
  let wide = try #require(
    makeStage2Control(input: 47, output: 48, vmidBits: 16, features: vmid16))
  #expect(ArmStage2TranslationControl(rawValue: wide.rawValue)?.vmidBits == 16)
  #expect(wide.rawValue & (1 << 19) != 0)

  let updateFeatures = ArmOptionalProcessorFeatures([.hardwareAccessFlag, .hardwareDirtyState])
  let dirty = try #require(
    makeStage2Control(access: true, dirty: true, features: updateFeatures))
  #expect(dirty.rawValue & (3 << 21) == (3 << 21))
  #expect(makeStage2Control(vmidBits: 16) == nil)
  #expect(makeStage2Control(access: true) == nil)
  #expect(makeStage2Control(dirty: true, features: updateFeatures) == nil)
}

/// The LPA2 DS bit and 52-bit output selection require stage-two LPA2
/// machine evidence; a 48-bit descriptor regime cannot advertise a wider
/// output merely because the VTCR.PS encoding exists.
@Test func stage2ControlOutputWidthIsTiedToDescriptorFormatAndFeatureEvidence() throws {
  let wide = try #require(
    makeStage2Control(
      output: 52, format: .bits52, features: stage2LPA2Features))
  #expect(wide.format == .bits52)
  #expect(wide.rawValue & (UInt64(1) << 32) != 0)
  #expect(ArmStage2TranslationControl(rawValue: wide.rawValue) == wide)
  #expect(makeStage2Control(output: 52, format: .bits48, features: stage2LPA2Features) == nil)
  #expect(makeStage2Control(output: 52, format: .bits52) == nil)
}

/// VTTBR construction places the VMID above the root, honors width-dependent
/// initial-table alignment, and refuses output addresses that cannot complete
/// the architectural initial table.
@Test func stage2VTTBRUsesVMIDWidthAndGeometryDependentRootAlignment() throws {
  let control = try #require(makeStage2Control(input: 36, output: 40, vmidBits: 8))
  let value = try #require(armStage2VTTBRValue(physicalRoot: 0x4000, vmid: 0xa5, control: control))
  #expect(value >> 48 == 0xa5)
  #expect(value & 0xffff == 0x4000)
  let decoded = try #require(armStage2VTTBRDecode(value, control: control))
  #expect(decoded.physicalRoot == 0x4000 && decoded.vmid == 0xa5)

  #expect(armStage2VTTBRValue(physicalRoot: 0x8001, vmid: 1, control: control) == nil)
  #expect(armStage2VTTBRValue(physicalRoot: 0x4000, vmid: 0x100, control: control) == nil)
  #expect(armStage2VTTBRDecode(value | 1, control: control) == nil)

  let small = try #require(makeStage2Control(input: 26, output: 40, vmidBits: 8))
  #expect(armStage2VTTBRValue(physicalRoot: 0x4010, vmid: 7, control: small) != nil)
  #expect(armStage2VTTBRValue(physicalRoot: 0x4008, vmid: 7, control: small) == nil)

  // Width 51 is valid only in the LPA2 input regime; width 52 is outside the
  // 16 KiB stage-two concatenation architecture even when 52-bit output is
  // implemented.
  #expect(makeStage2Control(input: 51, format: .bits52, features: stage2LPA2Features) != nil)
  #expect(makeStage2Control(input: 51, format: .bits48, features: stage2LPA2Features) == nil)
  #expect(makeStage2Control(input: 52, format: .bits52, features: stage2LPA2Features) == nil)

  // The output limit is the first non-representable byte, not merely a root
  // base that happens to be below it.
  #expect(armStage2VTTBRValue(physicalRoot: (UInt64(1) << 40) - 0x4000, vmid: 0, control: control) != nil)
  #expect(armStage2VTTBRValue(physicalRoot: (UInt64(1) << 40) - 0x2000, vmid: 0, control: control) == nil)
}

/// VTCR decoding is fail-closed machine evidence: bits for mechanisms the
/// architecture package does not synthesize are not silently ignored.
@Test func stage2ControlDecoderRejectsForeignOrReservedMechanisms() throws {
  let control = try #require(makeStage2Control())
  for bit in [UInt64(20), UInt64(23), UInt64(30), UInt64(33), UInt64(34), UInt64(35), UInt64(38), UInt64(40), UInt64(41), UInt64(63)] {
    #expect(ArmStage2TranslationControl(rawValue: control.rawValue | (1 << bit)) == nil)
  }
  // Permission indirection and overlay are produced mechanisms rather than
  // foreign bits; the overlay is malformed without the indirection it
  // extends, exactly as the architecture pairs them.
  #expect(ArmStage2TranslationControl(rawValue: control.rawValue | (1 << 36))?.permissionIndirection == true)
  #expect(ArmStage2TranslationControl(rawValue: control.rawValue | (1 << 37)) == nil)
  #expect(
    ArmStage2TranslationControl(rawValue: control.rawValue | (1 << 36) | (1 << 37))?
      .permissionOverlay == true)
  // Hardware dirty state without architecturally required access update is
  // not a coherent control value.
  let withoutAccess = (control.rawValue & ~(UInt64(1) << 21)) | (UInt64(1) << 22)
  #expect(ArmStage2TranslationControl(rawValue: withoutAccess) == nil)
}

/// VMID feature discovery preserves exact width evidence and intersects it
/// machine-wide instead of widening a heterogeneous machine by optimism.
@Test func processorFeatureDiscoveryReportsExactVMIDWidthMachineWide() throws {
  func snapshot(vmidEncoding: UInt64) -> [UInt64] {
    var words = [UInt64](repeating: 0, count: 17)
    // The mandatory EL2/AArch64 feature bits are irrelevant to this VMID
    // decoding test, which constructs the per-CPU evidence type directly.
    words[7] = vmidEncoding << 4
    return words
  }
  let eight = snapshot(vmidEncoding: 0).withUnsafeBufferPointer { ArmProcessorFeatures($0)! }
  let sixteen = snapshot(vmidEncoding: 2).withUnsafeBufferPointer { ArmProcessorFeatures($0)! }
  let reserved = snapshot(vmidEncoding: 1).withUnsafeBufferPointer { ArmProcessorFeatures($0)! }
  #expect(eight.vmidBits == 8 && !eight.optionalFeatures.contains(.vmid16))
  #expect(sixteen.vmidBits == 16 && sixteen.optionalFeatures.contains(.vmid16))
  #expect(reserved.vmidBits == 0 && !reserved.optionalFeatures.contains(.vmid16))

  var machine = ArmProcessorSetFeatures()
  machine.insert(sixteen)
  machine.insert(eight)
  #expect(machine.minimumVMIDBits == 8)

  var malformed = ArmProcessorSetFeatures()
  malformed.insert(reserved)
  #expect(!malformed.supportsTarwin)
}
