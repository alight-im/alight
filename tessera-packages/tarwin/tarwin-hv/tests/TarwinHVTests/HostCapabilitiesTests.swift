import TarwinHVNested
import Testing

@testable import TarwinHV

private func evidence(
  stageTwo: Bool = true, interruptController: Bool = true, architecturalTimer: Bool = true,
  nested: Bool = false, confidential: Bool = false, isolation: Bool = false,
  addressBits: UInt64 = 48, cpuFeatures: UInt64 = .max,
  nestedArchitecture: NestedArchitecture? = nil,
  rv64VectorUnit: RVVectorUnitConfiguration? = nil, rv64ASIDBits: UInt8 = 0,
  rv64PointerMask16: Bool = false,
  arm64SVEVectorLengthBits: UInt16 = 0, arm64SMEStreamingVectorLengthBits: UInt16 = 0
) -> ProcessorVirtualizationEvidence {
  ProcessorVirtualizationEvidence(
    stageTwo: stageTwo, interruptController: interruptController,
    architecturalTimer: architecturalTimer, nested: nested, confidential: confidential,
    nestedConfidentialIsolation: isolation, addressBits: addressBits, cpuFeatures: cpuFeatures,
    nestedArchitecture: nestedArchitecture ?? (nested ? .x64VMX : nil),
    rv64VectorUnit: rv64VectorUnit, rv64ASIDBits: rv64ASIDBits,
    rv64PointerMask16: rv64PointerMask16,
    arm64SVEVectorLengthBits: arm64SVEVectorLengthBits,
    arm64SMEStreamingVectorLengthBits: arm64SMEStreamingVectorLengthBits)
}

private func compose(
  _ processors: [ProcessorVirtualizationEvidence], attestation: Bool = false
) -> GuestCapabilities {
  processors.withUnsafeBufferPointer { buffer in
    composeGuestCapabilities(processors: buffer, platformAttestation: attestation)
  }
}

@Test
func emptyEvidenceFailsClosed() {
  let capabilities = compose([], attestation: true)
  #expect(!capabilities.stageTwo && !capabilities.interruptController
    && !capabilities.architecturalTimer && !capabilities.nested && !capabilities.confidential
    && !capabilities.attestation && !capabilities.nestedConfidential
    && capabilities.addressBits == 0 && capabilities.cpuFeatures == 0)
}

@Test
func uniformProcessorsComposeTheirExactFacts() {
  let capabilities = compose(
    [evidence(nested: true, confidential: true, isolation: true, addressBits: 48, cpuFeatures: 0x1f),
     evidence(nested: true, confidential: true, isolation: true, addressBits: 48, cpuFeatures: 0x1f)],
    attestation: true)
  #expect(capabilities.stageTwo && capabilities.nested && capabilities.confidential
    && capabilities.attestation && capabilities.nestedConfidential
    && capabilities.addressBits == 48 && capabilities.cpuFeatures == 0x1f)
  #expect(capabilities.nestedArchitecture == .x64VMX)
}

@Test
func rv64VectorUnitEvidenceSurvivesOnlyAsOneUniformMachineFact() {
  let unit = RVVectorUnitConfiguration(vlenb: 16, elen: 64)!
  let uniform = compose([
    evidence(rv64VectorUnit: unit), evidence(rv64VectorUnit: unit),
  ])
  #expect(uniform.rv64VectorUnit == unit)

  // A processor without decoded evidence removes the machine-wide fact even
  // when every other processor agrees.
  #expect(compose([evidence(rv64VectorUnit: unit), evidence()]).rv64VectorUnit == nil)

  // Neither width nor element evidence can be conjuncted: the value is the
  // size and meaning of migratable architectural state, not independent
  // feature bits. Mixed evidence therefore composes no vector unit at all.
  let wider = RVVectorUnitConfiguration(vlenb: 32, elen: 64)!
  #expect(
    compose([
      evidence(rv64VectorUnit: unit), evidence(rv64VectorUnit: wider),
    ]).rv64VectorUnit == nil)
  let narrowerElements = RVVectorUnitConfiguration(vlenb: 16, elen: 32)!
  #expect(
    compose([
      evidence(rv64VectorUnit: unit), evidence(rv64VectorUnit: narrowerElements),
    ]).rv64VectorUnit == nil)
}

@Test
func rv64ASIDWidthComposesToTheNarrowestValidMachineContract() {
  #expect(compose([
    evidence(rv64ASIDBits: 12), evidence(rv64ASIDBits: 9),
  ]).rv64ASIDBits == 9)
  // Absence is itself exact architecture: one ASID-less hart means no
  // machine-wide tag width can be exposed. Malformed over-wide discovery
  // evidence likewise fails closed to no field rather than widening state.
  #expect(compose([
    evidence(rv64ASIDBits: 16), evidence(rv64ASIDBits: 0),
  ]).rv64ASIDBits == 0)
  #expect(compose([evidence(rv64ASIDBits: 17)]).rv64ASIDBits == 0)
}

@Test
func aarch64ScalableVectorLengthsComposeToTheirNarrowestValidMaximum() {
  let capabilities = compose([
    evidence(arm64SVEVectorLengthBits: 512, arm64SMEStreamingVectorLengthBits: 256),
    evidence(arm64SVEVectorLengthBits: 256, arm64SMEStreamingVectorLengthBits: 512),
  ])
  #expect(capabilities.arm64SVEVectorLengthBits == 256)
  #expect(capabilities.arm64SMEStreamingVectorLengthBits == 256)

  // Zero is absence of evidence, not the architectural minimum. Malformed
  // granularity likewise fails closed rather than becoming a length the
  // control register cannot encode exactly.
  #expect(
    compose([
      evidence(arm64SVEVectorLengthBits: 512), evidence(),
    ]).arm64SVEVectorLengthBits == 0)
  #expect(
    compose([
      evidence(arm64SVEVectorLengthBits: 192),
    ]).arm64SVEVectorLengthBits == 0)
}

@Test
func aarch64VectorFeatureAdmissionRequiresCoherentLengthEvidence() {
  func host(sveBits: UInt16, smeBits: UInt16 = 0) -> GuestCapabilities {
    GuestCapabilities(
      stageTwo: true, interruptController: true, architecturalTimer: true,
      nested: false, confidential: false, attestation: false, nestedConfidential: false,
      addressBits: 40, cpuFeatures: ArmGuestFeatures.all.rawValue,
      arm64SVEVectorLengthBits: sveBits, arm64SMEStreamingVectorLengthBits: smeBits)
  }
  func configuration(_ features: ArmGuestFeatures) -> VirtualMachineConfiguration {
    VirtualMachineConfiguration(
      architecture: .aarch64, interruptController: .vGicv3Its, addressBits: 40,
      cpuFeatures: features.rawValue, nested: false, confidential: false)!
  }

  #expect(
    admitGuest(host(sveBits: 256), configuration(.sve2), true, true, 0) == .ok)
  // The independent feature conjunction can survive while the state sizing
  // evidence is absent or malformed; the complete feature still cannot be
  // admitted because its register surface would have no exact width.
  #expect(
    admitGuest(host(sveBits: 0), configuration(.sve2), true, true, 0)
      == .featureUnavailable)
  #expect(
    admitGuest(host(sveBits: 192), configuration(.sve2), true, true, 0)
      == .featureUnavailable)
  #expect(
    admitGuest(host(sveBits: 256, smeBits: 256), configuration([.sve2, .sme2]), true, true, 0)
      == .ok)
  let admitted = ArmScalableVectorConfiguration(
    admittedFeatures: [.sve2, .sme2], host: host(sveBits: 256, smeBits: 128))
  #expect(admitted?.maximumVectorLengthBits == 256 && admitted?.maximumStreamingVectorLengthBits == 128)
  #expect(
    ArmScalableVectorConfiguration(admittedFeatures: .sve2, host: host(sveBits: 0)) == nil)
  #expect(
    admitGuest(host(sveBits: 256), configuration([.sve2, .sme2]), true, true, 0)
      == .featureUnavailable)
  // A machine that does not offer the feature does not need the evidence.
  #expect(admitGuest(host(sveBits: 0), configuration(.mte2), true, true, 0) == .ok)
}

@Test
func rv64PointerMask16EvidenceIsMachineWideConjunction() {
  #expect(compose([
    evidence(rv64PointerMask16: true), evidence(rv64PointerMask16: true),
  ]).rv64PointerMask16)
  // PMLEN=16 is optional behavior rather than architectural state width, so
  // one unproven processor simply removes that mode machine-wide; unlike a
  // vector-width mismatch this does not make rv64 vector evidence itself
  // malformed.
  #expect(!compose([
    evidence(rv64PointerMask16: true), evidence(),
  ]).rv64PointerMask16)
}

@Test
func heterogeneousProcessorsIntersectToTheWeakest() {
  let capabilities = compose([
    evidence(nested: true, confidential: true, isolation: true, addressBits: 48,
             cpuFeatures: 0b1111),
    evidence(nested: false, confidential: true, isolation: true, addressBits: 52,
             cpuFeatures: 0b0110),
    evidence(nested: true, confidential: false, isolation: true, addressBits: 40,
             cpuFeatures: 0b0101),
  ])
  // A vCPU may land on any processor: nested and confidential vanish, the
  // address width is the minimum and the feature word the conjunction.
  #expect(!capabilities.nested && !capabilities.confidential && !capabilities.nestedConfidential)
  #expect(capabilities.addressBits == 40 && capabilities.cpuFeatures == 0b0100)
  #expect(capabilities.stageTwo && capabilities.interruptController
    && capabilities.architecturalTimer)
}

@Test
func missingBaselineOnOneProcessorRemovesItMachineWide() {
  let capabilities = compose([evidence(), evidence(stageTwo: false)])
  #expect(!capabilities.stageTwo)
  let admitted = admitGuest(
    capabilities, 36, 0, false, false, true, true, 0)
  #expect(admitted == HvError.featureUnavailable)
}

@Test
func combinationIsolationRequiresBothModes() {
  // Independent isolation evidence with only one mode present is not the
  // combination capability (HV-002).
  let nestedOnly = compose([evidence(nested: true, isolation: true)])
  #expect(!nestedOnly.nestedConfidential && nestedOnly.nested)
  let confidentialOnly = compose([evidence(confidential: true, isolation: true)])
  #expect(!confidentialOnly.nestedConfidential && confidentialOnly.confidential)
  let both = compose([evidence(nested: true, confidential: true, isolation: true)])
  #expect(both.nestedConfidential)
}

@Test
func attestationIsThePlatformFactNotProcessorEvidence() {
  let without = compose([evidence(confidential: true)], attestation: false)
  #expect(without.confidential && !without.attestation)
  // Admission still refuses a confidential guest without the attestation
  // root, exactly as HV-002 requires, so the honest hardware fact is safe.
  #expect(
    admitGuest(without, 36, 0, false, true, true, true, 0) == HvError.featureUnavailable)
  let with = compose([evidence(confidential: true)], attestation: true)
  #expect(
    admitGuest(with, 36, 0, false, true, true, true, 0) == HvError.ok)
}

@Test
func zeroAddressWidthEvidenceFailsClosed() {
  let capabilities = compose([evidence(addressBits: 48), evidence(addressBits: 0)])
  #expect(capabilities.addressBits == 0)
  #expect(admitGuest(capabilities, 1, 0, false, false, true, true, 0) == HvError.featureUnavailable)
}

@Test
func mixedNestedArchitecturesAreNotAMachineWideCapability() {
  let capabilities = compose([
    evidence(nested: true, nestedArchitecture: .x64VMX),
    evidence(nested: true, nestedArchitecture: .x64SVM),
  ])
  #expect(!capabilities.nested && capabilities.nestedArchitecture == nil)
}

@Test
func unclassifiedNestedEvidenceFailsClosed() {
  let raw = ProcessorVirtualizationEvidence(
    stageTwo: true, interruptController: true, architecturalTimer: true,
    nested: true, confidential: false, nestedConfidentialIsolation: false,
    addressBits: 48, cpuFeatures: .max)
  let capabilities = compose([raw, raw])
  #expect(!capabilities.nested && capabilities.nestedArchitecture == nil)
}

private let vmxFeatureControl: UInt64 = 5
private let vmxTrueBasic = UInt64(1) << 55
private let vmxSecondaryActivation = UInt64(1) << 63
private let vmcsShadowing = UInt64(1) << 46

private func vmxEvidence(
  featureControl: UInt64 = vmxFeatureControl,
  basic: UInt64 = vmxTrueBasic,
  primary: UInt64 = vmxSecondaryActivation,
  secondary: UInt64 = vmcsShadowing
) -> NestedArchitecture? {
  NestedControlArchitectureEvidence.x64VMX(
    vmx: true, featureControl: featureControl, basic: basic,
    primaryControls: primary, secondaryControls: secondary)
}

@Test
func aarch64NestedEvidenceIsExactlyNV2() {
  #expect(
    NestedControlArchitectureEvidence.aarch64(nv2: true) == .aarch64
      && NestedControlArchitectureEvidence.aarch64(nv2: false) == nil)
}

@Test
func vmxNestedEvidenceIsVmcsShadowing() {
  #expect(vmxEvidence() == .x64VMX)
}

@Test
func vmxNestedEvidenceFailsClosedWithoutEveryControlFact() {
  #expect(
    vmxEvidence(featureControl: 1) == nil
      && vmxEvidence(basic: 0) == nil
      && vmxEvidence(primary: 0) == nil
      && vmxEvidence(secondary: 0) == nil
      && NestedControlArchitectureEvidence.x64VMX(
        vmx: false, featureControl: vmxFeatureControl, basic: vmxTrueBasic,
        primaryControls: vmxSecondaryActivation, secondaryControls: vmcsShadowing) == nil)
}

@Test
func svmNestedEvidenceIsTheExactSVMClosure() {
  #expect(
    NestedControlArchitectureEvidence.x64SVM(
      svm: true, vmCR: 0, asidCount: 2,
      featuresEDX: UInt64(SVMControls.requiredFeatures)) == .x64SVM)
}

@Test
func svmNestedEvidenceFailsClosedWhenUnavailableOrPartial() {
  let required = UInt64(SVMControls.requiredFeatures)
  let missingNestedPaging = required & ~UInt64(SVMControls.np)
  #expect(
    NestedControlArchitectureEvidence.x64SVM(
      svm: false, vmCR: 0, asidCount: 2, featuresEDX: required) == nil
      && NestedControlArchitectureEvidence.x64SVM(
        svm: true, vmCR: 1 << 4, asidCount: 2, featuresEDX: required) == nil
      && NestedControlArchitectureEvidence.x64SVM(
        svm: true, vmCR: 0, asidCount: 1, featuresEDX: required) == nil
      && NestedControlArchitectureEvidence.x64SVM(
        svm: true, vmCR: 0, asidCount: 2, featuresEDX: missingNestedPaging) == nil)
}

@Test
func contradictoryOrAbsentX64NestedEvidenceIsUnclassified() {
  func combined(vmx: Bool, svm: Bool) -> NestedArchitecture? {
    NestedControlArchitectureEvidence.x64(
      vmx: vmx, featureControl: vmxFeatureControl, basic: vmxTrueBasic,
      primaryControls: vmxSecondaryActivation, secondaryControls: vmcsShadowing,
      svm: svm, vmCR: 0, asidCount: 2,
      svmFeaturesEDX: UInt64(SVMControls.requiredFeatures))
  }
  #expect(
    combined(vmx: true, svm: false) == .x64VMX
      && combined(vmx: false, svm: true) == .x64SVM
      && combined(vmx: true, svm: true) == nil
      && combined(vmx: false, svm: false) == nil)
}

@Test
func rv64NestedEvidenceRequiresTheCompleteAugmentedHClosure() {
  let complete = NestedControlArchitectureEvidence.RV64NestedHFactSet(
    hypervisor: true, shcounterenw: true, shvstvala: true, shtvala: true,
    shvstvecd: true, shvsatpa: true, shgatpa: true)
  let missingOne = NestedControlArchitectureEvidence.RV64NestedHFactSet(
    hypervisor: true, shcounterenw: true, shvstvala: true, shtvala: true,
    shvstvecd: true, shvsatpa: true, shgatpa: false)
  #expect(
    NestedControlArchitectureEvidence.rv64(complete) == .rv64
      && NestedControlArchitectureEvidence.rv64(missingOne) == nil)
}
