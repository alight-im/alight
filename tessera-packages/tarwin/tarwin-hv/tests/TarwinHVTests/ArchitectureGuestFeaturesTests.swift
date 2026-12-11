import Testing

@testable import TarwinHV

@Test func armGuestFeatureAdmissionSeparatesMalformedClosureFromHostAbsence() throws {
  let host = ArmGuestFeatures(rawValue: ArmGuestFeatures.mte2.rawValue
    | ArmGuestFeatures.sve2.rawValue | ArmGuestFeatures.lpa2.rawValue)

  #expect(ArmGuestFeatures(word: ArmGuestFeatures.mte3.rawValue) == nil)
  #expect(ArmGuestFeatures(word: ArmGuestFeatures.sme2.rawValue) == nil)
  #expect(ArmGuestFeatures(word: 1 << 6) == nil)
  #expect(ArmGuestFeatures(word: 1 << 7) == nil)
  #expect(ArmGuestFeatures(word: 1 << 63) == nil)
  #expect(ArmGuestFeatures.admit(word: ArmGuestFeatures.mte3.rawValue, host: host) == .failure(.invalid))
  #expect(ArmGuestFeatures.admit(word: ArmGuestFeatures.mte2.rawValue, host: host) == .success(.mte2))
  #expect(ArmGuestFeatures.admit(word: ArmGuestFeatures.guardedControlStack.rawValue, host: host) == .failure(.featureUnavailable))

  let matrix = try #require(ArmGuestFeatures(word: ArmGuestFeatures.sve2.rawValue | ArmGuestFeatures.sme2.rawValue))
  #expect(matrix.contains(.sve2) && matrix.contains(.sme2))
}

@Test func rvGuestFeatureAdmissionAcceptsIndependentOptionalGroups() throws {
  let host = RVGuestFeatures(rawValue: RVGuestFeatures.sv57.rawValue
    | RVGuestFeatures.vectorCrypto.rawValue | RVGuestFeatures.svvptc.rawValue)

  #expect(RVGuestFeatures(word: 1 << 5) == nil)
  #expect(RVGuestFeatures.admit(word: RVGuestFeatures.vectorCrypto.rawValue, host: host) == .success(.vectorCrypto))
  #expect(RVGuestFeatures.admit(word: RVGuestFeatures.hardwareEntropy.rawValue, host: host) == .failure(.featureUnavailable))
  #expect(
    RVGuestFeatures.admit(
      word: RVGuestFeatures.sv57.rawValue | RVGuestFeatures.svvptc.rawValue,
      host: host) == .success([.sv57, .svvptc]))
}

@Test func machineAdmissionRejectsMalformedArchitectureFeatureWordsBeforeHostChecks() throws {
  let host = GuestCapabilities(
    stageTwo: true, interruptController: true, architecturalTimer: true,
    nested: true, confidential: true, attestation: true, nestedConfidential: true,
    addressBits: 48, cpuFeatures: UInt64.max, nestedArchitecture: .aarch64)
  let malformed = try #require(VirtualMachineConfiguration(
    architecture: .aarch64, interruptController: .vGicv3Its, addressBits: 48,
    cpuFeatures: ArmGuestFeatures.mte3.rawValue, nested: false, confidential: false))
  #expect(admitGuest(host, malformed, true, true, 0) == .invalid)

  let wellFormed = try #require(VirtualMachineConfiguration(
    architecture: .rv64, interruptController: .aiaImsic, addressBits: 48,
    cpuFeatures: RVGuestFeatures.vectorCrypto.rawValue, nested: false, confidential: false))
  let vectorUnit = try #require(RVVectorUnitConfiguration(vlenb: 16, elen: 64))
  let rvHostWithoutVectorCrypto = GuestCapabilities(
    stageTwo: true, interruptController: true, architecturalTimer: true,
    nested: false, confidential: false, attestation: false, nestedConfidential: false,
    addressBits: 48, cpuFeatures: RVGuestFeatures.sv57.rawValue,
    nestedArchitecture: .rv64, rv64VectorUnit: vectorUnit)
  #expect(admitGuest(rvHostWithoutVectorCrypto, wellFormed, true, true, 0) == .featureUnavailable)
  let rvHostWithVectorCrypto = GuestCapabilities(
    stageTwo: true, interruptController: true, architecturalTimer: true,
    nested: false, confidential: false, attestation: false, nestedConfidential: false,
    addressBits: 48, cpuFeatures: RVGuestFeatures.vectorCrypto.rawValue,
    nestedArchitecture: .rv64, rv64VectorUnit: vectorUnit)
  #expect(admitGuest(rvHostWithVectorCrypto, wellFormed, true, true, 0) == .ok)

  // The optional crypto closure is not the mandatory vector unit's machine
  // evidence. Without one uniform VLEN/ELEN fact the rv64 stopped-state
  // layout itself is undefined, so admission is unavailable evidence even
  // though the requested feature bits are present.
  let rvHostWithoutVectorUnitEvidence = GuestCapabilities(
    stageTwo: true, interruptController: true, architecturalTimer: true,
    nested: false, confidential: false, attestation: false, nestedConfidential: false,
    addressBits: 48, cpuFeatures: RVGuestFeatures.vectorCrypto.rawValue,
    nestedArchitecture: .rv64)
  #expect(
    admitGuest(rvHostWithoutVectorUnitEvidence, wellFormed, true, true, 0) == .featureUnavailable)

  // Conversely the mandatory vector unit needs no optional feature-group
  // bit at all: with uniform machine evidence, an empty rv64 create word is
  // a complete rv64.base guest.
  let baseOnly = try #require(VirtualMachineConfiguration(
    architecture: .rv64, interruptController: .aiaImsic, addressBits: 48,
    cpuFeatures: 0, nested: false, confidential: false))
  #expect(admitGuest(rvHostWithVectorCrypto, baseOnly, true, true, 0) == .ok)
}
