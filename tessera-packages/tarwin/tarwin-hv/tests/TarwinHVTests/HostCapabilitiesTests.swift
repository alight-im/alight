import TarwinHVNested
import Testing

@testable import TarwinHV

private func evidence(
  stageTwo: Bool = true, interruptController: Bool = true, architecturalTimer: Bool = true,
  nested: Bool = false, confidential: Bool = false, isolation: Bool = false,
  addressBits: UInt64 = 48, cpuFeatures: UInt64 = .max,
  nestedArchitecture: NestedArchitecture? = nil
) -> ProcessorVirtualizationEvidence {
  ProcessorVirtualizationEvidence(
    stageTwo: stageTwo, interruptController: interruptController,
    architecturalTimer: architecturalTimer, nested: nested, confidential: confidential,
    nestedConfidentialIsolation: isolation, addressBits: addressBits, cpuFeatures: cpuFeatures,
    nestedArchitecture: nestedArchitecture ?? (nested ? .x64VMX : nil))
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
