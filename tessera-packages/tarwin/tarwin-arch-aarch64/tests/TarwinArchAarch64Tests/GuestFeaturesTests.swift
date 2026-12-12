import Testing

@testable import TarwinArchAarch64

@Test func armGuestFeatureWordsUseExactDependencyClosure() {
  #expect(ArmGuestFeatures(word: 0) == ArmGuestFeatures(rawValue: 0))
  #expect(ArmGuestFeatures(word: ArmGuestFeatures.all.rawValue) == .all)
  #expect(ArmGuestFeatures(word: ArmGuestFeatures.mte3.rawValue) == nil)
  #expect(
    ArmGuestFeatures(
      word: ArmGuestFeatures.mte2.rawValue | ArmGuestFeatures.mte3.rawValue) != nil)
  #expect(ArmGuestFeatures(word: ArmGuestFeatures.sme2.rawValue) == nil)
  #expect(
    ArmGuestFeatures(
      word: ArmGuestFeatures.sve2.rawValue | ArmGuestFeatures.sme2.rawValue) != nil)
  #expect(ArmGuestFeatures(word: 1 << 6) == nil)
  #expect(ArmGuestFeatures(word: 1 << 7) == nil)
  #expect(ArmGuestFeatures(word: ArmGuestFeatures.lpa2.rawValue) == .lpa2)
  #expect(ArmGuestFeatures(word: 1 << 5) == nil)
  #expect(ArmGuestFeatures(word: 1 << 8) == nil)
  #expect(ArmGuestFeatures(word: 1 << 9) == nil)
  #expect(ArmGuestFeatures(word: ArmGuestFeatures.all.rawValue | 1 << 63) == nil)
}

@Test func armGuestFeatureAdmissionDistinguishesMalformedAndAbsentEvidence() {
  let host = ArmGuestFeatures(rawValue: ArmGuestFeatures.mte2.rawValue)
  #expect(ArmGuestFeatures.admit(word: 0, host: host) == .admitted(ArmGuestFeatures(rawValue: 0)))
  #expect(ArmGuestFeatures.admit(word: ArmGuestFeatures.mte2.rawValue, host: host) == .admitted(.mte2))
  #expect(ArmGuestFeatures.admit(word: ArmGuestFeatures.fpac.rawValue, host: host) == .featureUnavailable)
  #expect(ArmGuestFeatures.admit(word: ArmGuestFeatures.mte3.rawValue, host: .all) == .invalid)
  #expect(ArmGuestFeatures.admit(word: 1 << 62, host: .all) == .invalid)
}


@Test func armGuestMachineEvidenceRequiresLazyStateLengthsOnlyWhenSelected() {
  let none = ArmGuestFeatureMachineEvidence(
    hostFeatures: .all, sveVectorLengthBits: 0, smeStreamingVectorLengthBits: 0)
  #expect(none.admit(word: ArmGuestFeatures.mte2.rawValue) == .admitted(.mte2))
  #expect(none.admit(word: ArmGuestFeatures.sve2.rawValue) == .featureUnavailable)
  #expect(
    none.admit(word: ArmGuestFeatures.sve2.rawValue | ArmGuestFeatures.sme2.rawValue)
      == .featureUnavailable)
  #expect(none.admit(word: 1 << 62) == .invalid)

  let sveOnly = ArmGuestFeatureMachineEvidence(
    hostFeatures: .all, sveVectorLengthBits: 128, smeStreamingVectorLengthBits: 0)
  #expect(sveOnly.admit(word: ArmGuestFeatures.sve2.rawValue) == .admitted(.sve2))
  #expect(
    sveOnly.admit(word: ArmGuestFeatures.sve2.rawValue | ArmGuestFeatures.sme2.rawValue)
      == .featureUnavailable)

  let both = ArmGuestFeatureMachineEvidence(
    hostFeatures: .all, sveVectorLengthBits: 256, smeStreamingVectorLengthBits: 128)
  #expect(
    both.admit(word: ArmGuestFeatures.sve2.rawValue | ArmGuestFeatures.sme2.rawValue)
      == .admitted(ArmGuestFeatures(rawValue: ArmGuestFeatures.sve2.rawValue | ArmGuestFeatures.sme2.rawValue)))
  let malformedLength = ArmGuestFeatureMachineEvidence(
    hostFeatures: .all, sveVectorLengthBits: 96, smeStreamingVectorLengthBits: 128)
  #expect(malformedLength.admit(word: ArmGuestFeatures.sve2.rawValue) == .featureUnavailable)
  #expect(malformedLength.admit(word: ArmGuestFeatures.mte2.rawValue) == .admitted(.mte2))
}


@Test func armGuestProcessorEvidenceComposesExactMachineWideMinima() {
  let all = ArmGuestFeatures.all.rawValue
  let noSME = all & ~ArmGuestFeatures.sme2.rawValue
  let first = ArmGuestProcessorFeatureEvidence(
    word: all, sveVectorLengthBits: 512, smeStreamingVectorLengthBits: 256)
  let second = ArmGuestProcessorFeatureEvidence(
    word: noSME, sveVectorLengthBits: 256, smeStreamingVectorLengthBits: 0)
  #expect(first != nil)
  #expect(second != nil)
  #expect(ArmGuestProcessorFeatureEvidence(word: 1 << 62, sveVectorLengthBits: 128, smeStreamingVectorLengthBits: 128) == nil)
  let empty: [ArmGuestProcessorFeatureEvidence] = []
  empty.withUnsafeBufferPointer { buffer in
    #expect(ArmGuestFeatureMachineEvidence.compose(processors: buffer) == nil)
  }
  if let first, let second {
    [first, second].withUnsafeBufferPointer { buffer in
      let machine = ArmGuestFeatureMachineEvidence.compose(processors: buffer)
      #expect(machine?.hostFeatures.rawValue == noSME)
      #expect(machine?.sveVectorLengthBits == 256)
      #expect(machine?.smeStreamingVectorLengthBits == 0)
      #expect(machine?.admit(word: ArmGuestFeatures.sve2.rawValue) == .admitted(.sve2))
    }
  }
}

@Test func armGuestHostDerivationCarriesOnlyCompleteGroups() {
  #expect(ArmGuestFeatures.host(ArmOptionalProcessorFeatures(rawValue: 0)).rawValue == 0)

  let complete = ArmOptionalProcessorFeatures(rawValue:
    ArmOptionalProcessorFeatures.mte2.rawValue
      | ArmOptionalProcessorFeatures.mte3.rawValue
      | ArmOptionalProcessorFeatures.gcs.rawValue
      | ArmOptionalProcessorFeatures.fpac.rawValue
      | ArmOptionalProcessorFeatures.epan.rawValue
      | ArmOptionalProcessorFeatures.lpa2Stage1.rawValue
      | ArmOptionalProcessorFeatures.lpa2Stage2.rawValue
      | ArmOptionalProcessorFeatures.sve2.rawValue
      | ArmOptionalProcessorFeatures.sme2.rawValue)
  #expect(ArmGuestFeatures.host(complete) == .all)

  // Machine-control evidence is never a guest feature group.
  let machineControl = ArmOptionalProcessorFeatures(rawValue:
    ArmOptionalProcessorFeatures.gicv4_1.rawValue
      | ArmOptionalProcessorFeatures.nv2.rawValue
      | ArmOptionalProcessorFeatures.rme.rawValue
      | ArmOptionalProcessorFeatures.translationControl2.rawValue
      | ArmOptionalProcessorFeatures.stage1PermissionOverlay.rawValue)
  #expect(ArmGuestFeatures.host(machineControl).rawValue == 0)
}

@Test func armGuestHostDerivationDropsIncompleteDependencies() {
  // Half of the LPA2 pair is untrue evidence for the pair.
  let stage1Only = ArmOptionalProcessorFeatures(rawValue:
    ArmOptionalProcessorFeatures.lpa2Stage1.rawValue)
  #expect(!ArmGuestFeatures.host(stage1Only).contains(.lpa2))
  let stage2Only = ArmOptionalProcessorFeatures(rawValue:
    ArmOptionalProcessorFeatures.lpa2Stage2.rawValue)
  #expect(!ArmGuestFeatures.host(stage2Only).contains(.lpa2))

  // A dependent group without its dependency is dropped, not repaired.
  let mte3Orphan = ArmOptionalProcessorFeatures(rawValue:
    ArmOptionalProcessorFeatures.mte3.rawValue)
  #expect(ArmGuestFeatures.host(mte3Orphan).rawValue == 0)
  let sme2Orphan = ArmOptionalProcessorFeatures(rawValue:
    ArmOptionalProcessorFeatures.sme2.rawValue)
  #expect(ArmGuestFeatures.host(sme2Orphan).rawValue == 0)
  let sve2Only = ArmOptionalProcessorFeatures(rawValue:
    ArmOptionalProcessorFeatures.sve2.rawValue)
  #expect(ArmGuestFeatures.host(sve2Only) == .sve2)

  // The derived word is always a coherent machine-creation encoding.
  let malformed = ArmOptionalProcessorFeatures(rawValue:
    ArmOptionalProcessorFeatures.mte3.rawValue
      | ArmOptionalProcessorFeatures.sme2.rawValue)
  #expect(ArmGuestFeatures(word: ArmGuestFeatures.host(malformed).rawValue) != nil)
}

@Test func armGuestProcessorEvidenceDerivationRetainsExactLengths() {
  let features = ArmOptionalProcessorFeatures(rawValue:
    ArmOptionalProcessorFeatures.sve2.rawValue
      | ArmOptionalProcessorFeatures.sme2.rawValue)
  let evidence = ArmGuestFeatures.processorEvidence(
    host: features, sveVectorLengthBits: 256, smeStreamingVectorLengthBits: 128)
  #expect(evidence != nil)
  #expect(evidence?.features.rawValue == ArmGuestFeatures.sve2.rawValue | ArmGuestFeatures.sme2.rawValue)
  #expect(evidence?.sveVectorLengthBits == 256)
  #expect(evidence?.smeStreamingVectorLengthBits == 128)

  // Malformed local length evidence is retained exactly for composition to
  // zero out rather than being normalized here.
  let odd = ArmGuestFeatures.processorEvidence(
    host: features, sveVectorLengthBits: 96, smeStreamingVectorLengthBits: 0)
  #expect(odd?.sveVectorLengthBits == 96)
}

@Test func armGuestFeatureProjectionBindsSystemStateCapabilitiesExactly() {
  let selection = ArmGuestFeatures(rawValue:
    ArmGuestFeatures.mte2.rawValue
      | ArmGuestFeatures.guardedControlStack.rawValue
      | ArmGuestFeatures.fpac.rawValue
      | ArmGuestFeatures.epan.rawValue
      | ArmGuestFeatures.lpa2.rawValue
      | ArmGuestFeatures.sve2.rawValue
      | ArmGuestFeatures.sme2.rawValue)
  guard let projected = selection.systemStateFeatures else {
    Issue.record("coherent aarch64 guest feature projection refused")
    return
  }
  let expected = ArmOptionalProcessorFeatures(rawValue:
    ArmOptionalProcessorFeatures.mte2.rawValue
      | ArmOptionalProcessorFeatures.gcs.rawValue
      | ArmOptionalProcessorFeatures.fpac.rawValue
      | ArmOptionalProcessorFeatures.epan.rawValue
      | ArmOptionalProcessorFeatures.lpa2Stage1.rawValue
      | ArmOptionalProcessorFeatures.lpa2Stage2.rawValue
      | ArmOptionalProcessorFeatures.sve2.rawValue
      | ArmOptionalProcessorFeatures.sme2.rawValue)
  #expect(projected == expected)
  // Projection is the exact inverse of host derivation inside the guest
  // closure: machine-control evidence does not appear and no selected group
  // is widened.
  #expect(ArmGuestFeatures.host(projected) == selection)

  guard let capabilities = selection.systemCapabilities(guestPhysicalBits: 48, asidBits: 16)
  else {
    Issue.record("coherent aarch64 system capabilities refused")
    return
  }
  #expect(capabilities.guestPhysicalBits == 48)
  #expect(capabilities.asidBits == 16)
  #expect(capabilities.features == projected)
  #expect(selection.systemCapabilities(guestPhysicalBits: 31, asidBits: 16) == nil)
  #expect(selection.systemCapabilities(guestPhysicalBits: 48, asidBits: 9) == nil)

  // Raw values outside the create-word dependency closure never become a
  // partial system-state contract.
  #expect(ArmGuestFeatures(rawValue: ArmGuestFeatures.mte3.rawValue).systemStateFeatures == nil)
  #expect(ArmGuestFeatures(rawValue: 1 << 5).systemCapabilities(guestPhysicalBits: 48, asidBits: 16) == nil)
}
