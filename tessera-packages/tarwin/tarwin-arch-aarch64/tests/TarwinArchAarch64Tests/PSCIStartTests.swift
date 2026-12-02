import TarwinArchAarch64
import Testing

private func psci32(_ value: Int32) -> UInt64 {
  UInt64(UInt32(bitPattern: value))
}

private func psci64(_ value: Int64) -> UInt64 {
  UInt64(bitPattern: value)
}

@Test func psciAffinityExtractionDropsRawMPIDRControlBits() {
  // Raw MPIDR contains control/non-affinity bits outside Aff0...Aff3;
  // none are part of the PSCI affinity operand.
  let raw = UInt64(1 << 31 | 1 << 30 | 1 << 25) | 0x12 << 32 | 0x03 << 16 | 0x02 << 8 | 0x01
  #expect(armPSCIAffinityID(rawMPIDR: raw) == 0x0000_0012_0003_0201)
  #expect(armPSCIAffinityIDIsValid(armPSCIAffinityID(rawMPIDR: raw)))
  #expect(!armPSCIAffinityIDIsValid(raw))
  #expect(!armPSCIAffinityIDIsValid(1 << 40))
  #expect(!armPSCIAffinityIDIsValid(1 << 24))
}

@Test func psciVersionDecodingAdmitsTheMandatoryInterfaceAndRejectsErrors() {
  let oneOne = ArmPSCIVersion(returnWord: 0x0001_0001)
  #expect(oneOne?.major == 1)
  #expect(oneOne?.minor == 1)
  #expect(oneOne?.supportsTarwin == true)
  #expect(ArmPSCIVersion(returnWord: 0x0001_0000)?.supportsTarwin == false)
  #expect(ArmPSCIVersion(returnWord: 0x0000_0002)?.supportsTarwin == false)
  #expect(ArmPSCIVersion(returnWord: 0x0002_0000)?.supportsTarwin == true)
  // PSCI_VERSION is an SMC32/W0 result. Error-shaped low words are not
  // versions, and upper x0 bits are never version data.
  #expect(ArmPSCIVersion(returnWord: 0xffff_ffff) == nil)
  #expect(ArmPSCIVersion(returnWord: 1 << 32 | 0x0001_0001) == nil)
  #expect(ArmPSCIVersion(major: 1, minor: 1)?.rawValue == 0x0001_0001)
  #expect(ArmPSCIVersion(major: 0x8000, minor: 0) == nil)
}

@Test func psciStatusDecodingPreservesEveryArchitecturalErrorExactly() {
  #expect(armPSCIDecodeStatusReturn(0, is64Bit: false) == .success)
  #expect(armPSCIDecodeStatusReturn(0, is64Bit: true) == .success)
  let expected: [(Int32, ArmPSCIError)] = [
    (-1, .notSupported),
    (-2, .invalidParameters),
    (-3, .denied),
    (-4, .alreadyOn),
    (-5, .onPending),
    (-6, .internalFailure),
    (-7, .notPresent),
    (-8, .disabled),
    (-9, .invalidAddress),
  ]
  for (value, error) in expected {
    // PSCI §5.2.2: the same negative error is a 32-bit signed value for an
    // SMC32 function and a 64-bit signed value for an SMC64 function.
    #expect(armPSCIDecodeStatusReturn(psci32(value), is64Bit: false) == .failure(error))
    #expect(armPSCIDecodeStatusReturn(psci64(Int64(value)), is64Bit: true) == .failure(error))
    // The other width's encoding is malformed, not an alternative spelling.
    #expect(armPSCIDecodeStatusReturn(psci32(value), is64Bit: true) == nil)
    #expect(armPSCIDecodeStatusReturn(psci64(Int64(value)), is64Bit: false) == nil)
  }
  #expect(armPSCIDecodeStatusReturn(psci32(-16), is64Bit: false) == .failure(.unknown(-16)))
  #expect(armPSCIDecodeStatusReturn(psci64(-16), is64Bit: true) == .failure(.unknown(-16)))
  #expect(
    armPSCIDecodeStatusReturn(psci64(Int64(Int32.min) - 1), is64Bit: true)
      == .failure(.unknown(Int64(Int32.min) - 1)))
  // Positive words are not success/status completions for these operations,
  // and nonzero upper bits make an SMC32 firmware response malformed.
  #expect(armPSCIDecodeStatusReturn(1, is64Bit: false) == nil)
  #expect(armPSCIDecodeStatusReturn(1, is64Bit: true) == nil)
  #expect(armPSCIDecodeStatusReturn(1 << 32, is64Bit: false) == nil)
}

@Test func psciAffinityInfoDecodingHasNoInventedFourthState() {
  #expect(armPSCIDecodeAffinityInfoReturn(0, is64Bit: true) == .state(.on))
  #expect(armPSCIDecodeAffinityInfoReturn(1, is64Bit: true) == .state(.off))
  #expect(armPSCIDecodeAffinityInfoReturn(2, is64Bit: true) == .state(.onPending))
  #expect(armPSCIDecodeAffinityInfoReturn(3, is64Bit: true) == nil)
  #expect(armPSCIDecodeAffinityInfoReturn(psci64(-3), is64Bit: true) == .failure(.denied))
  #expect(armPSCIDecodeAffinityInfoReturn(psci32(-3), is64Bit: true) == nil)
  #expect(armPSCIDecodeAffinityInfoReturn(1 << 32 | 1, is64Bit: true) == nil)
}

@Test func psciFeatureDiscoverySeparatesUnsupportedFromTransportFailure() {
  // PSCI_FEATURES is itself an SMC32/W0-returning function even when it is
  // asked about an SMC64 function ID.
  #expect(armPSCIDecodeFeaturesReturn(0) == .available(bits: 0))
  #expect(armPSCIDecodeFeaturesReturn(3) == .available(bits: 3))
  #expect(armPSCIDecodeFeaturesReturn(psci32(-1)) == .notSupported)
  #expect(armPSCIDecodeFeaturesReturn(psci32(-2)) == .failure(.invalidParameters))
  #expect(armPSCIDecodeFeaturesReturn(psci32(-16)) == .failure(.unknown(-16)))
  #expect(armPSCIDecodeFeaturesReturn(psci64(-1)) == nil)
  #expect(armPSCIDecodeFeaturesReturn(1 << 32) == nil)
}

@Test func psciFunctionIDsKeepTheArchitecturalCallingConventionBitDistinct() {
  // These IDs are a wire contract. In particular CPU_ON/AFFINITY_INFO use
  // their 64-bit forms on aarch64 because affinity and entry arguments can
  // exceed 32 bits, while CPU_OFF has no 64-bit sibling.
  #expect(ArmPSCIFunctionID.version.rawValue == 0x8400_0000)
  #expect(ArmPSCIFunctionID.cpuOff.rawValue == 0x8400_0002)
  #expect(ArmPSCIFunctionID.cpuOn64.rawValue == 0xc400_0003)
  #expect(ArmPSCIFunctionID.affinityInfo64.rawValue == 0xc400_0004)
  #expect(ArmPSCIFunctionID.features.rawValue == 0x8400_000a)
  #expect(ArmPSCIFunctionID.systemReset2_64.rawValue == 0xc400_0012)
  #expect(!ArmPSCIFunctionID.cpuOn32.is64Bit)
  #expect(ArmPSCIFunctionID.cpuOn64.is64Bit)
  #expect(!ArmPSCIFunctionID.affinityInfo32.is64Bit)
  #expect(ArmPSCIFunctionID.affinityInfo64.is64Bit)
}
