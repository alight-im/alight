import Testing
import TarwinArchX64

private let validBasic: UInt64 = (UInt64(1) << 55) | (UInt64(6) << 50) | (UInt64(4096) << 32) | 42

@Test func vmxFeatureControlAdmissionIsColdStartExact() {
  #expect(x64VMXFeatureControlAdmission(0) == .requiresLockAndEnable)
  #expect(x64VMXFeatureControlAdmission(1 << 2) == .requiresLockAndEnable)
  #expect(x64VMXFeatureControlAdmission(1) == .lockedOff)
  #expect(x64VMXFeatureControlAdmission(1 | (1 << 2)) == .admitted)
  #expect(x64VMXFeatureControlAdmission(1 | (1 << 1) | (1 << 2)) == .admitted)
}

@Test func vmxFeatureControlActivationWritePreservesUnrelatedOwnership() {
  let smxAndOtherBits = (UInt64(1) << 1) | (UInt64(1) << 8) | (UInt64(1) << 17)
  #expect(x64VMXFeatureControlActivationWrite(smxAndOtherBits) == smxAndOtherBits | 5)
  #expect(x64VMXFeatureControlActivationWrite(1) == nil)
  #expect(x64VMXFeatureControlActivationWrite(1 | (1 << 2)) == nil)
}

@Test func vmxRevisionMasksShadowCapabilityBit() {
  #expect(x64VMXRevisionIdentifier(basic: 0x1234_5678) == 0x1234_5678)
  #expect(x64VMXRevisionIdentifier(basic: 0x8000_0000) == 0)
  #expect(x64VMXRevisionIdentifier(basic: 0xffff_ffff_9234_5678) == 0x1234_5678)
  #expect(x64VMXRevisionIdentifier(basic: 0xffff_ffff_ffff_ffff) == 0x7fff_ffff)
  #expect(X64VMXRegionEvidence(basic: validBasic, hostAddressBits: 40)?.supportsVMCSShadowing == false)
  #expect(
    X64VMXRegionEvidence(basic: validBasic | (UInt64(1) << 31), hostAddressBits: 40)?
      .supportsVMCSShadowing == true)
}

@Test func vmxBasicEvidenceRequiresWritableRegionFacts() {
  let evidence = X64VMXRegionEvidence(basic: validBasic, hostAddressBits: 40)
  #expect(evidence?.revision == 42)
  #expect(evidence?.vmxRegionBytes == 4096)
  #expect(evidence?.physicalAddressBits == 40)

  #expect(X64VMXRegionEvidence(basic: validBasic & ~(UInt64(6) << 50), hostAddressBits: 40) == nil)
  #expect(X64VMXRegionEvidence(basic: validBasic & ~(UInt64(1) << 55), hostAddressBits: 40) == nil)
  #expect(X64VMXRegionEvidence(basic: validBasic & ~(UInt64(4096) << 32), hostAddressBits: 40) == nil)
  #expect(X64VMXRegionEvidence(basic: validBasic + (UInt64(1) << 32), hostAddressBits: 40) == nil)
  #expect(X64VMXRegionEvidence(basic: validBasic, hostAddressBits: 31) == nil)
  #expect(X64VMXRegionEvidence(basic: validBasic, hostAddressBits: 53) == nil)
}

@Test func vmxBasicBit48NarrowsOnlyVmxRegionWidth() {
  let narrowBasic = validBasic | (UInt64(1) << 48)
  #expect(X64VMXRegionEvidence(basic: narrowBasic, hostAddressBits: 48)?.physicalAddressBits == 32)
  #expect(x64VMXRegionValid(
    physical: (UInt64(1) << 32) - 4096, bytes: 4096, basic: narrowBasic, hostAddressBits: 48))
  #expect(!x64VMXRegionValid(
    physical: UInt64(1) << 32, bytes: 4096, basic: narrowBasic, hostAddressBits: 48))
  #expect(x64VMXRegionValid(
    physical: (UInt64(1) << 48) - 4096, bytes: 4096, basic: validBasic, hostAddressBits: 48))
  #expect(!x64VMXRegionValid(
    physical: (UInt64(1) << 48) - 4096, bytes: 4096, basic: narrowBasic, hostAddressBits: 48))

  // VMX_BASIC's width restriction does not apply to AMD's independent
  // VM_HSAVE_PA activation surface.
  #expect(x64SVMHostStateValid(physical: (UInt64(1) << 48) - 4096, hostAddressBits: 48))
}

@Test func vmxRegionValidationCoversAddressWidthScaleAndEdges() {
  for width in UInt8(32)...UInt8(52) {
    let limit = UInt64(1) << width
    #expect(x64VMXRegionValid(physical: 4096, bytes: 4096, basic: validBasic, hostAddressBits: width))
    #expect(x64VMXRegionValid(
      physical: limit - 4096, bytes: 4096, basic: validBasic, hostAddressBits: width))
    #expect(!x64VMXRegionValid(
      physical: limit, bytes: 4096, basic: validBasic, hostAddressBits: width))
    #expect(!x64VMXRegionValid(
      physical: limit - 2048, bytes: 4096, basic: validBasic, hostAddressBits: width))
  }
  #expect(!x64VMXRegionValid(physical: 4096, bytes: 4095, basic: validBasic, hostAddressBits: 48))
  #expect(!x64VMXRegionValid(physical: 4096, bytes: 8192, basic: validBasic, hostAddressBits: 48))
  #expect(!x64VMXRegionValid(physical: 0, bytes: 4096, basic: validBasic, hostAddressBits: 48))
  #expect(!x64VMXRegionValid(physical: 2048, bytes: 4096, basic: validBasic, hostAddressBits: 48))
}

@Test func svmHostStateHasExactPageDiscipline() {
  #expect(x64SVMHostStateValid(physical: 0x20_0000, hostAddressBits: 48))
  #expect(!x64SVMHostStateValid(physical: 0x20_0800, hostAddressBits: 48))
  #expect(!x64SVMHostStateValid(physical: 0, hostAddressBits: 48))
  #expect(!x64SVMHostStateValid(physical: UInt64(1) << 48, hostAddressBits: 48))
  #expect(!x64SVMHostStateValid(physical: 4096, hostAddressBits: 31))
  #expect(!x64SVMHostStateValid(physical: 4096, hostAddressBits: 53))
}

@Test func vmxInstructionResultKeepsArchitecturalEncoding() {
  #expect(X64VMXInstructionResult(rawValue: 0) == .success)
  #expect(X64VMXInstructionResult(rawValue: 1) == .invalid)
  #expect(X64VMXInstructionResult(rawValue: 2) == .error)
  #expect(X64VMXInstructionResult(rawValue: 3) == nil)
}
