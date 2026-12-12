import Testing

@testable import TarwinArchRv64

@Test func rv64GuestFeatureWordsUseTheExactClosedMask() {
  #expect(RV64GuestFeatures(word: 0) == RV64GuestFeatures(rawValue: 0))
  #expect(RV64GuestFeatures(word: RV64GuestFeatures.all.rawValue) == .all)
  #expect(RV64GuestFeatures(word: RV64GuestFeatures.sv57.rawValue) == .sv57)
  #expect(RV64GuestFeatures(word: RV64GuestFeatures.smmtt.rawValue) == .smmtt)
  #expect(RV64GuestFeatures(word: RV64GuestFeatures.hardwareEntropy.rawValue) == .hardwareEntropy)
  #expect(RV64GuestFeatures(word: RV64GuestFeatures.vectorCrypto.rawValue) == .vectorCrypto)
  #expect(RV64GuestFeatures(word: RV64GuestFeatures.svvptc.rawValue) == .svvptc)
  #expect(RV64GuestFeatures(word: 1 << 5) == nil)
  #expect(RV64GuestFeatures(word: RV64GuestFeatures.all.rawValue | 1 << 63) == nil)
}

@Test func rv64GuestFeatureAdmissionDistinguishesMalformedAndAbsentEvidence() {
  let host = RV64GuestFeatures(rawValue: RV64GuestFeatures.sv57.rawValue)
  #expect(RV64GuestFeatures.admit(word: 0, host: host) == .admitted(RV64GuestFeatures(rawValue: 0)))
  #expect(RV64GuestFeatures.admit(word: RV64GuestFeatures.sv57.rawValue, host: host) == .admitted(.sv57))
  #expect(
    RV64GuestFeatures.admit(word: RV64GuestFeatures.vectorCrypto.rawValue, host: host)
      == .featureUnavailable)
  #expect(RV64GuestFeatures.admit(word: 1 << 5, host: .all) == .invalid)
  #expect(RV64GuestFeatures.admit(word: 1 << 62, host: .all) == .invalid)
}


@Test func rv64GuestMachineEvidenceRequiresTheUniformVectorUnit() {
  let missing = RV64GuestFeatureMachineEvidence(hostFeatures: .all, vectorUnit: nil)
  #expect(missing.admit(word: 0) == .featureUnavailable)
  #expect(missing.admit(word: RV64GuestFeatures.vectorCrypto.rawValue) == .featureUnavailable)
  #expect(missing.admit(word: 1 << 62) == .invalid)

  let vector = Rv64GuestVectorCapabilities(vectorLengthBytes: 16)
  #expect(vector != nil)
  let present = RV64GuestFeatureMachineEvidence(hostFeatures: .all, vectorUnit: vector)
  #expect(present.admit(word: 0) == .admitted(RV64GuestFeatures(rawValue: 0)))
  #expect(present.admit(word: RV64GuestFeatures.vectorCrypto.rawValue) == .admitted(.vectorCrypto))
  let partial = RV64GuestFeatureMachineEvidence(
    hostFeatures: RV64GuestFeatures(rawValue: RV64GuestFeatures.sv57.rawValue), vectorUnit: vector)
  #expect(partial.admit(word: RV64GuestFeatures.vectorCrypto.rawValue) == .featureUnavailable)
}


@Test func rv64GuestProcessorEvidenceComposesOnlyUniformVectorState() {
  let vector16 = Rv64GuestVectorCapabilities(vectorLengthBytes: 16)
  let vector32 = Rv64GuestVectorCapabilities(vectorLengthBytes: 32)
  #expect(vector16 != nil)
  #expect(vector32 != nil)
  let first = RV64GuestProcessorFeatureEvidence(
    word: RV64GuestFeatures.all.rawValue, vectorUnit: vector16)
  let same = RV64GuestProcessorFeatureEvidence(
    word: RV64GuestFeatures.sv57.rawValue, vectorUnit: vector16)
  let wider = RV64GuestProcessorFeatureEvidence(
    word: RV64GuestFeatures.all.rawValue, vectorUnit: vector32)
  #expect(first != nil)
  #expect(same != nil)
  #expect(wider != nil)
  #expect(RV64GuestProcessorFeatureEvidence(word: 1 << 62, vectorUnit: vector16) == nil)
  let empty: [RV64GuestProcessorFeatureEvidence] = []
  empty.withUnsafeBufferPointer { buffer in
    #expect(RV64GuestFeatureMachineEvidence.compose(processors: buffer) == nil)
  }
  if let first, let same {
    [first, same].withUnsafeBufferPointer { buffer in
      let machine = RV64GuestFeatureMachineEvidence.compose(processors: buffer)
      #expect(machine?.hostFeatures == RV64GuestFeatures(rawValue: RV64GuestFeatures.sv57.rawValue))
      #expect(machine?.vectorUnit == vector16)
    }
  }
  if let first, let wider {
    [first, wider].withUnsafeBufferPointer { buffer in
      let machine = RV64GuestFeatureMachineEvidence.compose(processors: buffer)
      #expect(machine?.vectorUnit == nil)
      #expect(machine?.admit(word: 0) == .featureUnavailable)
    }
  }
}

@Test func rv64GuestHostDerivationCarriesOnlyGuestGroups() {
  #expect(RV64GuestFeatures.host(RvOptionalProcessorFeatures(rawValue: 0)).rawValue == 0)

  let all = RvOptionalProcessorFeatures(rawValue:
    RvOptionalProcessorFeatures.sv57.rawValue
      | RvOptionalProcessorFeatures.smmtt.rawValue
      | RvOptionalProcessorFeatures.hardwareEntropy.rawValue
      | RvOptionalProcessorFeatures.vectorCrypto.rawValue
      | RvOptionalProcessorFeatures.svvptc.rawValue)
  #expect(RV64GuestFeatures.host(all) == .all)

  // Kernel and machine-control evidence is never a guest feature group.
  let control = RvOptionalProcessorFeatures(rawValue:
    RvOptionalProcessorFeatures.hardwareAccessDirtyUpdate.rawValue
      | RvOptionalProcessorFeatures.qualityOfServiceIdentifiers.rawValue
      | RvOptionalProcessorFeatures.extendedSoftwarePageTableBits.rawValue)
  #expect(RV64GuestFeatures.host(control).rawValue == 0)

  // A mixed word keeps exactly its guest groups.
  let mixed = RvOptionalProcessorFeatures(rawValue:
    RvOptionalProcessorFeatures.sv57.rawValue
      | RvOptionalProcessorFeatures.hardwareAccessDirtyUpdate.rawValue)
  #expect(RV64GuestFeatures.host(mixed) == .sv57)
  #expect(RV64GuestFeatures(word: RV64GuestFeatures.host(mixed).rawValue) != nil)
}

@Test func rv64GuestProcessorEvidenceDerivationRetainsTheVectorUnit() {
  let vector = Rv64GuestVectorCapabilities(vectorLengthBytes: 32)
  #expect(vector != nil)
  let evidence = RV64GuestFeatures.processorEvidence(
    host: RvOptionalProcessorFeatures(rawValue: RvOptionalProcessorFeatures.vectorCrypto.rawValue),
    vectorUnit: vector)
  #expect(evidence != nil)
  #expect(evidence?.features == .vectorCrypto)
  #expect(evidence?.vectorUnit == vector)

  let absent = RV64GuestFeatures.processorEvidence(
    host: RvOptionalProcessorFeatures(rawValue: 0), vectorUnit: nil)
  #expect(absent != nil)
  #expect(absent?.features.rawValue == 0)
  #expect(absent?.vectorUnit == nil)
}

@Test func rv64GuestFeatureProjectionBindsSystemStateCapabilitiesExactly() {
  let withSv57 = RV64GuestFeatures(rawValue: RV64GuestFeatures.sv57.rawValue)
  guard let wide = withSv57.systemCapabilities(
    guestPhysicalBits: 44, asidBits: 9, counterOverflowDelegated: true)
  else {
    Issue.record("coherent rv64 system capabilities refused")
    return
  }
  #expect(wide.guestPhysicalBits == 44)
  #expect(wide.asidBits == 9)
  #expect(wide.sv57)
  #expect(wide.counterOverflowDelegated)

  guard let narrow = RV64GuestFeatures(rawValue: 0).systemCapabilities(
    guestPhysicalBits: 44, asidBits: 0, counterOverflowDelegated: false)
  else {
    Issue.record("empty rv64 system capabilities refused")
    return
  }
  #expect(!narrow.sv57)
  #expect(!narrow.counterOverflowDelegated)

  // Width and delegation remain separate machine facts, while bits outside
  // the implemented create word are malformed rather than silently dropped.
  #expect(withSv57.systemCapabilities(
    guestPhysicalBits: 31, asidBits: 9, counterOverflowDelegated: true) == nil)
  #expect(withSv57.systemCapabilities(
    guestPhysicalBits: 44, asidBits: 17, counterOverflowDelegated: true) == nil)
  #expect(RV64GuestFeatures(rawValue: 1 << 5).systemCapabilities(
    guestPhysicalBits: 44, asidBits: 9, counterOverflowDelegated: true) == nil)
}
