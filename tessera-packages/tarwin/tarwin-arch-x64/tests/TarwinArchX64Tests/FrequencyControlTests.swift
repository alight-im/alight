import TarwinArchX64
import Testing

/// CPU-local MSRs for the frequency-control tests. `deaf` MSRs drop writes,
/// modeling a virtual machine that accepts WRMSR but does not publish the
/// architectural control. Neighbor bits can change independently so readback
/// validation must compare only owned field bits.
private struct FrequencyMachine: X64FrequencyControlRegisters {
  var values: [UInt32: UInt64]
  var reads: [UInt32] = []
  var writes: [(msr: UInt32, value: UInt64)] = []
  var deaf: Set<UInt32> = []

  init(reset: [UInt32: UInt64] = [:], deaf: Set<UInt32> = []) {
    values = reset
    self.deaf = deaf
  }

  mutating func readMSR(_ number: UInt32) -> UInt64 {
    reads.append(number)
    return values[number, default: 0]
  }

  mutating func writeMSR(_ number: UInt32, _ value: UInt64) {
    writes.append((number, value))
    if !deaf.contains(number) { values[number] = value }
  }
}

private let intelFeatures = X64FrequencyControlFeatures(
  speedStep: true,
  hardwarePerformanceStates: true,
  frequencyFeedbackCounters: true,
  amdPStateControl: false,
  amdCollaborativePerformance: false)

private let amdFeatures = X64FrequencyControlFeatures(
  speedStep: false,
  hardwarePerformanceStates: false,
  frequencyFeedbackCounters: false,
  amdPStateControl: true,
  amdCollaborativePerformance: true)

private let amdFloorFeatures = X64FrequencyControlFeatures(
  speedStep: false,
  hardwarePerformanceStates: false,
  frequencyFeedbackCounters: true,
  amdPStateControl: true,
  amdCollaborativePerformance: true,
  amdCollaborativePerformanceFloorPriority: true)

private let amdBoostFeatures = X64FrequencyControlFeatures(
  speedStep: false,
  hardwarePerformanceStates: false,
  frequencyFeedbackCounters: false,
  amdPStateControl: true,
  amdCollaborativePerformance: false,
  amdCorePerformanceBoost: true)

private func field(
  _ msr: UInt32,
  width: UInt8,
  offset: UInt8 = 0,
  features: X64FrequencyControlFeatures = intelFeatures
) throws -> X64FrequencyControlField {
  try #require(
    X64FrequencyControlField(
      msr: msr, bitWidth: width, bitOffset: offset, features: features))
}

@Test func frequencyFeaturesDecodeOnlyTheVendorsOwnCpuids() {
  let intel = X64FrequencyControlFeatures(
    vendor: .intel,
    leaf1ECX: 1 << 7,
    leaf6EAX: 1 << 7,
    leaf6ECX: 1,
    powerEDX: 1 << 7,
    extendedEBX: 1 << 27)
  #expect(intel.speedStep)
  #expect(intel.hardwarePerformanceStates)
  #expect(intel.frequencyFeedbackCounters)
  #expect(!intel.amdPStateControl && !intel.amdCollaborativePerformance)
  #expect(!intel.amdCollaborativePerformanceFloorPriority)

  let amd = X64FrequencyControlFeatures(
    vendor: .amd,
    leaf1ECX: 1 << 7,
    leaf6EAX: 1 << 7,
    leaf6ECX: 1,
    powerEDX: (1 << 7) | (1 << 9) | (1 << 16),
    extendedEBX: 1 << 27)
  #expect(!amd.speedStep && !amd.hardwarePerformanceStates)
  // APERF/MPERF feedback is architectural hardware-coordination evidence on
  // both vendors; it is independent of the vendor-specific control registers.
  #expect(amd.frequencyFeedbackCounters)
  #expect(amd.amdPStateControl && amd.amdCollaborativePerformance)
  #expect(amd.amdCorePerformanceBoost)
  #expect(amd.amdCollaborativePerformanceFloorPriority)

  let bare = X64FrequencyControlFeatures(
    vendor: .intel, leaf1ECX: 0, leaf6EAX: 0, leaf6ECX: 0, powerEDX: 0, extendedEBX: 0)
  #expect(!bare.hasRequestMechanism)
}

@Test func machineWideFrequencyFeatureIntersectionKeepsOnlyUniversalEvidence() {
  let complete = intelFeatures
  let partial = X64FrequencyControlFeatures(
    speedStep: true,
    hardwarePerformanceStates: false,
    frequencyFeedbackCounters: true,
    amdPStateControl: false,
    amdCollaborativePerformance: false)
  let both = complete.intersected(with: partial)
  #expect(both.speedStep && both.frequencyFeedbackCounters)
  #expect(!both.hardwarePerformanceStates)

  #expect(amdFloorFeatures.intersected(with: amdFloorFeatures).amdCollaborativePerformanceFloorPriority)
  #expect(!amdFloorFeatures.intersected(with: amdFeatures).amdCollaborativePerformanceFloorPriority)
  #expect(amdBoostFeatures.intersected(with: amdBoostFeatures).amdCorePerformanceBoost)
  #expect(!amdBoostFeatures.intersected(with: amdFeatures).amdCorePerformanceBoost)
}

@Test func onlyEnumeratedArchitecturalRequestRegistersAreAdmitted() throws {
  #expect(
    X64FrequencyControlRegister(
      msr: X64FrequencyControlMSR.intelPerformanceControl, features: intelFeatures)
      == .intelPerformanceControl)
  #expect(
    X64FrequencyControlRegister(
      msr: X64FrequencyControlMSR.hardwarePerformanceRequest, features: intelFeatures)
      == .intelHardwarePerformanceRequest)
  #expect(
    X64FrequencyControlRegister(
      msr: X64FrequencyControlMSR.amdPStateControl, features: amdFeatures)
      == .amdPStateControl)
  #expect(
    X64FrequencyControlRegister(
      msr: X64FrequencyControlMSR.amdCollaborativePerformanceRequest,
      features: amdFeatures) == .amdCollaborativePerformanceRequest)
  #expect(
    X64FrequencyControlRegister(
      msr: X64FrequencyControlMSR.amdCollaborativePerformanceFloorRequest,
      features: amdFloorFeatures) == .amdCollaborativePerformanceFloorRequest)
  // Floor priority is separate positive evidence: primary CPPC alone does not
  // admit MSRC001_02B5.
  #expect(
    X64FrequencyControlRegister(
      msr: X64FrequencyControlMSR.amdCollaborativePerformanceFloorRequest,
      features: amdFeatures) == nil)

  // Vendor mismatches, status registers, measurement registers and unknown
  // addresses are never control destinations.
  #expect(
    X64FrequencyControlRegister(
      msr: X64FrequencyControlMSR.intelPerformanceControl, features: amdFeatures) == nil)
  #expect(
    X64FrequencyControlRegister(
      msr: X64FrequencyControlMSR.amdPStateControl, features: intelFeatures) == nil)
  #expect(
    X64FrequencyControlRegister(
      msr: X64FrequencyControlMSR.intelPerformanceStatus, features: intelFeatures) == nil)
  #expect(
    X64FrequencyControlRegister(
      msr: X64FrequencyControlMSR.actualFrequencyCounter, features: intelFeatures) == nil)
  #expect(X64FrequencyControlRegister(msr: 0x8000_0199, features: intelFeatures) == nil)
}

@Test func controlFieldGeometryAndMergingAreExact() throws {
  let narrow = try field(X64FrequencyControlMSR.intelPerformanceControl, width: 16)
  #expect(narrow.mask == 0xffff)
  #expect(narrow.merging(0x1400, into: 0x0000_0001_0000_2a00) == 0x0000_0001_0000_1400)
  #expect(narrow.merging(0x1_0000, into: 0) == nil)

  let high = try field(X64FrequencyControlMSR.hardwarePerformanceRequest, width: 8, offset: 16)
  #expect(high.mask == 0xff_0000)
  #expect(high.merging(0x30, into: 0x8000_ff01) == 0x8030_ff01)
  #expect(high.readback(0xff30_aa01, matches: 0x8030_ff01))

  let whole = try field(X64FrequencyControlMSR.intelPerformanceControl, width: 64)
  #expect(whole.isWholeRegister && whole.mask == .max)
  #expect(whole.merging(.max, into: 0) == .max)

  #expect(
    X64FrequencyControlField(
      msr: X64FrequencyControlMSR.intelPerformanceControl,
      bitWidth: 0, bitOffset: 0, features: intelFeatures) == nil)
  #expect(
    X64FrequencyControlField(
      msr: X64FrequencyControlMSR.intelPerformanceControl,
      bitWidth: 2, bitOffset: 63, features: intelFeatures) == nil)
  #expect(
    X64FrequencyControlField(
      msr: X64FrequencyControlMSR.intelPerformanceControl,
      bitWidth: 64, bitOffset: 1, features: intelFeatures) == nil)
}

@Test func desiredAndMaximumFieldsOfOneRegisterPublishTogether() throws {
  let desired = try field(X64FrequencyControlMSR.hardwarePerformanceRequest, width: 8, offset: 16)
  let maximum = try field(X64FrequencyControlMSR.hardwarePerformanceRequest, width: 8, offset: 8)
  var machine = FrequencyMachine(reset: [
    X64FrequencyControlMSR.hardwarePerformanceRequest: 0x8000_ff01
  ])
  let outcome = x64WriteFrequencyControl(
    0x30,
    target: X64FrequencyControlTarget(desired: desired, maximum: maximum),
    registers: &machine)
  #expect(outcome == .written)
  #expect(machine.writes.count == 1)
  #expect(machine.values[X64FrequencyControlMSR.hardwarePerformanceRequest] == 0x8030_3001)
}

@Test func maximumInASeparateRegisterIsWrittenBeforeDesired() throws {
  let desired = try field(
    X64FrequencyControlMSR.amdCollaborativePerformanceRequest,
    width: 8, offset: 16, features: amdFeatures)
  let maximum = try field(
    X64FrequencyControlMSR.amdPStateControl,
    width: 8, features: amdFeatures)
  var machine = FrequencyMachine()
  #expect(
    x64WriteFrequencyControl(
      0x44,
      target: X64FrequencyControlTarget(desired: desired, maximum: maximum),
      registers: &machine) == .written)
  #expect(
    machine.writes.map { $0.msr } == [
      X64FrequencyControlMSR.amdPStateControl,
      X64FrequencyControlMSR.amdCollaborativePerformanceRequest,
    ])
  #expect(machine.values[X64FrequencyControlMSR.amdPStateControl] == 0x44)
  #expect(machine.values[X64FrequencyControlMSR.amdCollaborativePerformanceRequest] == 0x44_0000)
}

@Test func invalidFrequencyWritesTouchNoMachineRegister() throws {
  let desired = try field(X64FrequencyControlMSR.intelPerformanceControl, width: 16)
  var machine = FrequencyMachine()
  #expect(
    x64WriteFrequencyControl(
      0x1_0000,
      target: X64FrequencyControlTarget(desired: desired),
      registers: &machine) == .refusedBeforeAccess)
  #expect(machine.reads.isEmpty && machine.writes.isEmpty)

  let overlappingMaximum = try field(X64FrequencyControlMSR.intelPerformanceControl, width: 16)
  #expect(
    x64WriteFrequencyControl(
      1,
      target: X64FrequencyControlTarget(desired: desired, maximum: overlappingMaximum),
      registers: &machine) == .refusedBeforeAccess)
  #expect(machine.reads.isEmpty && machine.writes.isEmpty)

  #expect(
    x64WriteFrequencyControl(
      1,
      target: X64FrequencyControlTarget(desired: nil),
      registers: &machine) == .refusedBeforeAccess)
  #expect(machine.reads.isEmpty && machine.writes.isEmpty)
}

@Test func publicationFailureIsDistinguishedFromValidationFailure() throws {
  let desired = try field(X64FrequencyControlMSR.hardwarePerformanceRequest, width: 8, offset: 16)
  let maximum = try field(X64FrequencyControlMSR.hardwarePerformanceRequest, width: 8, offset: 8)
  var combinedDeaf = FrequencyMachine(deaf: [X64FrequencyControlMSR.hardwarePerformanceRequest])
  #expect(
    x64WriteFrequencyControl(
      0x30,
      target: X64FrequencyControlTarget(desired: desired, maximum: maximum),
      registers: &combinedDeaf) == .combinedPublicationFailed)
  #expect(combinedDeaf.writes.count == 1)

  let amdDesired = try field(
    X64FrequencyControlMSR.amdCollaborativePerformanceRequest,
    width: 8, offset: 16, features: amdFeatures)
  let amdMaximum = try field(
    X64FrequencyControlMSR.amdPStateControl,
    width: 8, features: amdFeatures)
  var desiredDeaf = FrequencyMachine(deaf: [X64FrequencyControlMSR.amdCollaborativePerformanceRequest])
  #expect(
    x64WriteFrequencyControl(
      0x44,
      target: X64FrequencyControlTarget(desired: amdDesired, maximum: amdMaximum),
      registers: &desiredDeaf) == .desiredPublicationFailedAfterMaximumWrite)
  #expect(
    desiredDeaf.writes.map { $0.msr } == [
      X64FrequencyControlMSR.amdPStateControl,
      X64FrequencyControlMSR.amdCollaborativePerformanceRequest,
    ])
  #expect(desiredDeaf.values[X64FrequencyControlMSR.amdPStateControl] == 0x44)
}

@Test func wholeRegisterFieldsWriteWithoutARead() throws {
  let whole = try field(X64FrequencyControlMSR.intelPerformanceControl, width: 64)
  var machine = FrequencyMachine()
  #expect(
    x64WriteFrequencyControl(
      0x1e00,
      target: X64FrequencyControlTarget(desired: whole),
      registers: &machine) == .written)
  #expect(machine.reads == [X64FrequencyControlMSR.intelPerformanceControl])
  #expect(machine.writes.count == 1)
}

@Test func speedStepEnablementPreservesUnrelatedBitsAndHonorsFirmwareLockout() {
  #expect(x64SpeedStepControlState(miscEnable: X64SpeedStepControl.enableBit) == .enabled)
  #expect(x64SpeedStepControlState(miscEnable: X64SpeedStepControl.lockBit) == .lockedOff)
  #expect(x64SpeedStepControlState(miscEnable: 0) == .disabledUnlocked)

  var machine = FrequencyMachine(reset: [X64FrequencyControlMSR.intelMiscEnable: 5])
  #expect(x64EnableSpeedStep(features: intelFeatures, registers: &machine) == .enabled)
  #expect(machine.values[X64FrequencyControlMSR.intelMiscEnable] == 5 | X64SpeedStepControl.enableBit)
  #expect(x64EnableSpeedStep(features: intelFeatures, registers: &machine) == .alreadyEnabled)
  #expect(machine.writes.count == 1)

  var locked = FrequencyMachine(reset: [
    X64FrequencyControlMSR.intelMiscEnable: X64SpeedStepControl.lockBit | 5
  ])
  #expect(x64EnableSpeedStep(features: intelFeatures, registers: &locked) == .lockedOff)
  #expect(locked.writes.isEmpty)

  var unavailable = FrequencyMachine()
  #expect(x64EnableSpeedStep(features: amdFeatures, registers: &unavailable) == .unavailable)
  #expect(unavailable.reads.isEmpty && unavailable.writes.isEmpty)

  var deaf = FrequencyMachine(reset: [X64FrequencyControlMSR.intelMiscEnable: 0], deaf: [
    X64FrequencyControlMSR.intelMiscEnable
  ])
  #expect(x64EnableSpeedStep(features: intelFeatures, registers: &deaf) == .publicationFailed)
}

@Test func amdCoreBoostUsesInvertedControlBitAndPreservesHardwareConfiguration() {
  let bit = X64AMDCorePerformanceBoostControl.disableBit
  var machine = FrequencyMachine(reset: [X64FrequencyControlMSR.amdHardwareConfiguration: 5])
  #expect(
    x64SetAMDCorePerformanceBoost(
      enabled: false, features: amdBoostFeatures, registers: &machine) == .disabled)
  #expect(machine.values[X64FrequencyControlMSR.amdHardwareConfiguration] == 5 | bit)
  #expect(
    x64SetAMDCorePerformanceBoost(
      enabled: false, features: amdBoostFeatures, registers: &machine) == .alreadyDisabled)
  #expect(
    x64SetAMDCorePerformanceBoost(
      enabled: true, features: amdBoostFeatures, registers: &machine) == .enabled)
  #expect(machine.values[X64FrequencyControlMSR.amdHardwareConfiguration] == 5)
  #expect(
    x64SetAMDCorePerformanceBoost(
      enabled: true, features: amdBoostFeatures, registers: &machine) == .alreadyEnabled)
  #expect(machine.writes.count == 2)

  var unavailable = FrequencyMachine()
  #expect(
    x64SetAMDCorePerformanceBoost(
      enabled: false, features: intelFeatures, registers: &unavailable) == .unavailable)
  #expect(unavailable.reads.isEmpty && unavailable.writes.isEmpty)

  var deaf = FrequencyMachine(deaf: [X64FrequencyControlMSR.amdHardwareConfiguration])
  #expect(
    x64SetAMDCorePerformanceBoost(
      enabled: false, features: amdBoostFeatures, registers: &deaf) == .publicationFailed)
}

@Test func hwpCapabilitiesAndRequestWordsRoundTripExactly() throws {
  let capabilities = try #require(
    X64HardwarePerformanceCapabilities(msr: 0x1220_2a40))
  #expect(capabilities.highestPerformance == 0x40)
  #expect(capabilities.guaranteedPerformance == 0x2a)
  #expect(capabilities.mostEfficientPerformance == 0x20)
  #expect(capabilities.lowestPerformance == 0x12)
  #expect(X64HardwarePerformanceCapabilities(msr: UInt64(1) << 32) == nil)

  let request = X64HardwarePerformanceRequest(
    minimumPerformance: 0x12,
    maximumPerformance: 0x34,
    desiredPerformance: 0x2a,
    energyPerformancePreference: 0x80)
  #expect(request.encoded == 0x802a_3412)
  #expect(X64HardwarePerformanceRequest(msr: request.encoded) == request)
}

@Test func hwpCapabilitiesReadIsPositiveEvidenceAndRejectsReservedState() throws {
  var machine = FrequencyMachine(reset: [
    X64FrequencyControlMSR.hardwarePerformanceCapabilities: 0x402a_2012
  ])
  let capabilities = try #require(
    x64ReadHardwarePerformanceCapabilities(features: intelFeatures, registers: &machine))
  #expect(capabilities.highestPerformance == 0x12)
  #expect(capabilities.guaranteedPerformance == 0x20)
  #expect(capabilities.mostEfficientPerformance == 0x2a)
  #expect(capabilities.lowestPerformance == 0x40)
  #expect(machine.reads == [X64FrequencyControlMSR.hardwarePerformanceCapabilities])

  machine.values[X64FrequencyControlMSR.hardwarePerformanceCapabilities] = UInt64(1) << 32
  #expect(x64ReadHardwarePerformanceCapabilities(features: intelFeatures, registers: &machine) == nil)

  var unavailable = FrequencyMachine()
  #expect(x64ReadHardwarePerformanceCapabilities(features: amdFeatures, registers: &unavailable) == nil)
  #expect(unavailable.reads.isEmpty)
}

@Test func hwpRequestPublicationPreservesOnlyLegitimateUpperControlState() {
  var machine = FrequencyMachine(reset: [
    X64FrequencyControlMSR.hardwarePerformanceRequest: 0x8800_0555_00ff_ff01
  ])
  let request = X64HardwarePerformanceRequest(
    minimumPerformance: 1, maximumPerformance: 2, desiredPerformance: 3,
    energyPerformancePreference: 4)
  #expect(
    x64WriteHardwarePerformanceRequest(
      request, features: fullIntelFeatures, registers: &machine) == .written)
  #expect(
    machine.values[X64FrequencyControlMSR.hardwarePerformanceRequest]
      == 0x8800_0555_0403_0201)

  var unavailable = FrequencyMachine()
  #expect(
    x64WriteHardwarePerformanceRequest(
      request, features: amdFeatures, registers: &unavailable) == .unavailable)
  #expect(unavailable.reads.isEmpty && unavailable.writes.isEmpty)

  var noPreference = FrequencyMachine()
  #expect(
    x64WriteHardwarePerformanceRequest(
      request, features: intelFeatures, registers: &noPreference)
      == .energyPerformancePreferenceUnavailable)
  #expect(noPreference.reads.isEmpty && noPreference.writes.isEmpty)

  var malformedReserved = FrequencyMachine(reset: [
    X64FrequencyControlMSR.hardwarePerformanceRequest: UInt64(1) << 43
  ])
  #expect(
    x64WriteHardwarePerformanceRequest(
      request, features: fullIntelFeatures, registers: &malformedReserved) == .malformed)
  #expect(malformedReserved.writes.isEmpty)
  var unsupportedValidBit = FrequencyMachine(reset: [
    X64FrequencyControlMSR.hardwarePerformanceRequest: UInt64(1) << 59
  ])
  #expect(
    x64WriteHardwarePerformanceRequest(
      X64HardwarePerformanceRequest(
        minimumPerformance: 1, maximumPerformance: 2, desiredPerformance: 0,
        energyPerformancePreference: 0),
      features: intelFeatures, registers: &unsupportedValidBit) == .malformed)
  #expect(unsupportedValidBit.writes.isEmpty)

  var deaf = FrequencyMachine(deaf: [X64FrequencyControlMSR.hardwarePerformanceRequest])
  #expect(
    x64WriteHardwarePerformanceRequest(
      request, features: fullIntelFeatures, registers: &deaf) == .publicationFailed)
}

@Test func amdCPPCCapabilitiesAndRequestWordsUseTheirArchitecturalByteOrder() throws {
  let capabilities = try #require(
    X64AMDCollaborativePerformanceCapabilities(msr: 0x07_402a_2012))
  #expect(capabilities.lowestPerformance == 0x12)
  #expect(capabilities.lowestNonlinearPerformance == 0x20)
  #expect(capabilities.nominalPerformance == 0x2a)
  #expect(capabilities.highestPerformance == 0x40)
  #expect(capabilities.floorPerformanceCount == 7)
  #expect(capabilities.hasUsablePerformanceScale)
  let denseFloorCount = try #require(
    X64AMDCollaborativePerformanceCapabilities(msr: 0xff_0000_0000 | 0x402a_2012))
  #expect(denseFloorCount.floorPerformanceCount == 0xff)
  #expect(X64AMDCollaborativePerformanceCapabilities(msr: UInt64(1) << 40) == nil)

  let zeroScale = try #require(X64AMDCollaborativePerformanceCapabilities(msr: 0))
  #expect(!zeroScale.hasUsablePerformanceScale)

  let request = X64AMDCollaborativePerformanceRequest(
    maximumPerformance: 0x40,
    minimumPerformance: 0x12,
    desiredPerformance: 0x2a,
    energyPerformancePreference: 0x80)
  // AMD orders these bytes differently from Intel HWP: maximum, minimum,
  // desired, then energy-performance preference.
  #expect(request.encoded == 0x802a_1240)
  #expect(X64AMDCollaborativePerformanceRequest(msr: request.encoded) == request)
}

@Test func amdCPPCReadsArePositiveEvidenceOperations() throws {
  var machine = FrequencyMachine(reset: [
    X64FrequencyControlMSR.amdCollaborativePerformanceCapabilities1: 0x07_402a_2012,
    X64FrequencyControlMSR.amdCollaborativePerformanceRequest: 0xaa55_0000_802a_1240,
  ])
  let capabilities = try #require(
    x64ReadAMDCollaborativePerformanceCapabilities(features: amdFeatures, registers: &machine))
  #expect(capabilities.highestPerformance == 0x40)
  #expect(
    x64ReadAMDCollaborativePerformanceRequest(features: amdFeatures, registers: &machine)
      == X64AMDCollaborativePerformanceRequest(
        maximumPerformance: 0x40, minimumPerformance: 0x12,
        desiredPerformance: 0x2a, energyPerformancePreference: 0x80))
  #expect(
    machine.reads == [
      X64FrequencyControlMSR.amdCollaborativePerformanceCapabilities1,
      X64FrequencyControlMSR.amdCollaborativePerformanceRequest,
    ])

  var unavailable = FrequencyMachine()
  #expect(
    x64ReadAMDCollaborativePerformanceCapabilities(features: intelFeatures, registers: &unavailable)
      == nil)
  #expect(
    x64ReadAMDCollaborativePerformanceRequest(features: intelFeatures, registers: &unavailable)
      == nil)
  #expect(unavailable.reads.isEmpty)

  var malformed = FrequencyMachine(reset: [
    X64FrequencyControlMSR.amdCollaborativePerformanceCapabilities1: UInt64(1) << 40
  ])
  #expect(
    x64ReadAMDCollaborativePerformanceCapabilities(features: amdFeatures, registers: &malformed)
      == nil)
}

@Test func amdCPPCFloorPublicationRequiresSeparateEvidenceAndPreservesUpperState() {
  var machine = FrequencyMachine(reset: [
    X64FrequencyControlMSR.amdCollaborativePerformanceFloorRequest: 0xaa55_0000_00ff_ff01
  ])
  #expect(
    x64WriteAMDCollaborativePerformanceFloor(
      0x2a, features: amdFloorFeatures, registers: &machine) == .written)
  #expect(
    machine.values[X64FrequencyControlMSR.amdCollaborativePerformanceFloorRequest]
      == 0xaa55_0000_00ff_ff2a)
  #expect(
    x64ReadAMDCollaborativePerformanceFloor(features: amdFloorFeatures, registers: &machine)
      == 0x2a)

  var noFloorEvidence = FrequencyMachine()
  #expect(
    x64WriteAMDCollaborativePerformanceFloor(
      0x2a, features: amdFeatures, registers: &noFloorEvidence) == .unavailable)
  #expect(
    x64ReadAMDCollaborativePerformanceFloor(features: amdFeatures, registers: &noFloorEvidence)
      == nil)
  #expect(noFloorEvidence.reads.isEmpty && noFloorEvidence.writes.isEmpty)

  var deaf = FrequencyMachine(deaf: [
    X64FrequencyControlMSR.amdCollaborativePerformanceFloorRequest
  ])
  #expect(
    x64WriteAMDCollaborativePerformanceFloor(
      0x2a, features: amdFloorFeatures, registers: &deaf) == .publicationFailed)
}

@Test func amdCPPCEnablementAndRequestPublicationAreExactlyProven() {
  var enabled = FrequencyMachine(reset: [
    X64FrequencyControlMSR.amdCollaborativePerformanceEnable: 6,
    X64FrequencyControlMSR.amdCollaborativePerformanceRequest: 0xaa55_0000_00ff_ff01,
  ])
  #expect(
    x64EnableAMDCollaborativePerformance(features: amdFeatures, registers: &enabled)
      == .enabled)
  #expect(enabled.values[X64FrequencyControlMSR.amdCollaborativePerformanceEnable] == 7)
  #expect(
    x64EnableAMDCollaborativePerformance(features: amdFeatures, registers: &enabled)
      == .alreadyEnabled)
  #expect(enabled.writes.count == 1)

  let request = X64AMDCollaborativePerformanceRequest(
    maximumPerformance: 0x40, minimumPerformance: 0x12,
    desiredPerformance: 0x2a, energyPerformancePreference: 0x80)
  #expect(
    x64WriteAMDCollaborativePerformanceRequest(
      request, features: amdFeatures, registers: &enabled) == .written)
  #expect(
    enabled.values[X64FrequencyControlMSR.amdCollaborativePerformanceRequest]
      == 0xaa55_0000_802a_1240)

  var unavailable = FrequencyMachine()
  #expect(
    x64EnableAMDCollaborativePerformance(features: intelFeatures, registers: &unavailable)
      == .unavailable)
  #expect(
    x64WriteAMDCollaborativePerformanceRequest(
      request, features: intelFeatures, registers: &unavailable) == .unavailable)
  #expect(unavailable.reads.isEmpty && unavailable.writes.isEmpty)

  var deafEnable = FrequencyMachine(deaf: [
    X64FrequencyControlMSR.amdCollaborativePerformanceEnable
  ])
  #expect(
    x64EnableAMDCollaborativePerformance(features: amdFeatures, registers: &deafEnable)
      == .publicationFailed)

  var deafRequest = FrequencyMachine(deaf: [
    X64FrequencyControlMSR.amdCollaborativePerformanceRequest
  ])
  #expect(
    x64WriteAMDCollaborativePerformanceRequest(
      request, features: amdFeatures, registers: &deafRequest) == .publicationFailed)
}

@Test func frequencyCounterDeltasAndRatiosUseArchitecturalWrappingArithmetic() throws {
  let before = X64FrequencyCounterSnapshot(actual: .max - 9, reference: .max - 19)
  let after = X64FrequencyCounterSnapshot(actual: 6, reference: 9)
  let delta = try #require(after.delta(since: before))
  // APERF advanced 16 counts across one architectural wrap while MPERF
  // advanced 29: .max - 19 through zero and then to 9.
  #expect(delta.actual == 16)
  #expect(delta.reference == 29)

  #expect(
    x64ScaledFrequencyRatio(actualDelta: 3, referenceDelta: 4, scale: 1_000_000) == 750_000)
  #expect(
    x64ScaledFrequencyRatio(actualDelta: 1, referenceDelta: 3, scale: 1_000_000) == 333_333)
  #expect(x64ScaledFrequencyRatio(actualDelta: 1, referenceDelta: 0, scale: 1) == nil)
  #expect(x64ScaledFrequencyRatio(actualDelta: 1, referenceDelta: 1, scale: 0) == nil)
  #expect(
    x64FrequencyRatio(
      from: X64FrequencyCounterSnapshot(actual: 0, reference: 0),
      to: X64FrequencyCounterSnapshot(actual: 0, reference: 0),
      scale: 1_000_000) == nil)
}

@Test func scaledFrequencyRatioRefusesOverflowRatherThanClamping() {
  #expect(
    x64ScaledFrequencyRatio(
      actualDelta: .max, referenceDelta: 1, scale: 2) == nil)
  #expect(
    x64ScaledFrequencyRatio(
      actualDelta: .max / 2 + 1, referenceDelta: 1, scale: 2) == nil)
  #expect(
    x64ScaledFrequencyRatio(
      actualDelta: .max / 2, referenceDelta: 1, scale: 2) == UInt64.max - 1)
}

@Test func frequencyCounterReadRequiresPositiveEvidence() {
  var machine = FrequencyMachine(reset: [
    X64FrequencyControlMSR.actualFrequencyCounter: 22,
    X64FrequencyControlMSR.maximumFrequencyCounter: 44,
  ])
  #expect(x64ReadFrequencyCounters(admitted: false, registers: &machine) == nil)
  #expect(machine.reads.isEmpty)
  #expect(
    x64ReadFrequencyCounters(admitted: true, registers: &machine)
      == X64FrequencyCounterSnapshot(actual: 22, reference: 44))
}

@Test func frequencyControlOperationsRemainConstantCostAcrossProcessorScale() throws {
  // Exercise the exact write path at Tarwin's processor ceiling. Each CPU is
  // represented by independent register state, so shared-write shortcuts or
  // accidental cross-CPU mutation would be visible in the resulting masks.
  var written = 0
  for cpu in 0..<4_096 {
    var machine = FrequencyMachine(reset: [
      X64FrequencyControlMSR.hardwarePerformanceRequest: UInt64(cpu) << 32
    ])
    let desired = try field(
      X64FrequencyControlMSR.hardwarePerformanceRequest, width: 8, offset: 16)
    let maximum = try field(
      X64FrequencyControlMSR.hardwarePerformanceRequest, width: 8, offset: 8)
    #expect(
      x64WriteFrequencyControl(
        UInt64(cpu & 0xff),
        target: X64FrequencyControlTarget(desired: desired, maximum: maximum),
        registers: &machine) == .written)
    #expect(machine.writes.count == 1)
    written += 1
  }
  #expect(written == 4_096)
}

private let fullIntelFeatures = X64FrequencyControlFeatures(
  speedStep: true,
  hardwarePerformanceStates: true,
  frequencyFeedbackCounters: true,
  amdPStateControl: false,
  amdCollaborativePerformance: false,
  hardwarePerformanceInterrupt: true,
  hardwarePerformanceActivityWindow: true,
  hardwarePerformanceEnergyPerformancePreference: true,
  hardwarePerformancePackageRequest: true,
  hardwarePerformanceHighestChange: true,
  hardwarePerformancePECIOverride: true,
  flexibleHardwarePerformance: true,
  fastHardwarePerformanceRequest: true,
  hardwarePerformanceRequestIgnoresIdle: true,
  hardwarePerformanceControl: true,
  energyPerformanceBias: true,
  hardwareDutyCycle: true,
  softwareClockModulation: true)

@Test func intelHwpCpuidEvidenceDecodesOptionalMachineSurfaces() {
  let decoded = X64FrequencyControlFeatures(
    vendor: .intel,
    leaf1ECX: 1 << 7,
    leaf6EAX: (1 << 7) | (1 << 8) | (1 << 9) | (1 << 10) | (1 << 11) | (1 << 13)
      | (1 << 15) | (1 << 16) | (1 << 17) | (1 << 18) | (1 << 20) | (1 << 22),
    leaf6ECX: 1 | (1 << 3),
    powerEDX: .max,
    extendedEBX: .max,
    leaf1EDX: 1 << 22)
  #expect(decoded.speedStep)
  #expect(decoded.hardwarePerformanceStates)
  #expect(decoded.hardwarePerformanceInterrupt)
  #expect(decoded.hardwarePerformanceActivityWindow)
  #expect(decoded.hardwarePerformanceEnergyPerformancePreference)
  #expect(decoded.hardwarePerformancePackageRequest)
  #expect(decoded.hardwarePerformanceHighestChange)
  #expect(decoded.hardwarePerformancePECIOverride)
  #expect(decoded.flexibleHardwarePerformance)
  #expect(decoded.fastHardwarePerformanceRequest)
  #expect(decoded.hardwarePerformanceRequestIgnoresIdle)
  #expect(decoded.hardwarePerformanceControl)
  #expect(decoded.energyPerformanceBias)
  #expect(decoded.hardwareDutyCycle)
  #expect(decoded.softwareClockModulation)
  #expect(!decoded.amdPStateControl && !decoded.amdCollaborativePerformance)

  let absent = X64FrequencyControlFeatures(
    vendor: .intel, leaf1ECX: 0, leaf6EAX: 0, leaf6ECX: 0, powerEDX: 0, extendedEBX: 0)
  #expect(!absent.hardwarePerformanceInterrupt)
  #expect(!absent.hardwarePerformanceActivityWindow)
  #expect(!absent.hardwarePerformancePackageRequest)
  #expect(!absent.hardwarePerformanceHighestChange)
  #expect(!absent.hardwarePerformancePECIOverride)
  #expect(!absent.flexibleHardwarePerformance)
  #expect(!absent.fastHardwarePerformanceRequest)
  #expect(!absent.hardwarePerformanceRequestIgnoresIdle)
  #expect(!absent.hardwarePerformanceControl)
  #expect(!absent.energyPerformanceBias)
  #expect(!absent.hardwareDutyCycle)
  #expect(!absent.softwareClockModulation)
}

@Test func machineWideHwpEvidenceIntersectsEveryOptionalSurface() {
  let partial = X64FrequencyControlFeatures(
    speedStep: true,
    hardwarePerformanceStates: true,
    frequencyFeedbackCounters: true,
    amdPStateControl: false,
    amdCollaborativePerformance: false,
    hardwarePerformanceInterrupt: true,
    hardwarePerformanceActivityWindow: false,
    hardwarePerformanceEnergyPerformancePreference: false,
    hardwarePerformancePackageRequest: false,
    fastHardwarePerformanceRequest: true,
    hardwarePerformanceControl: false,
    energyPerformanceBias: true,
    hardwareDutyCycle: false,
    softwareClockModulation: true)
  let both = fullIntelFeatures.intersected(with: partial)
  #expect(both.hardwarePerformanceInterrupt)
  #expect(!both.hardwarePerformanceActivityWindow)
  #expect(!both.hardwarePerformanceEnergyPerformancePreference)
  #expect(!both.hardwarePerformancePackageRequest)
  #expect(!both.hardwarePerformanceHighestChange)
  #expect(!both.hardwarePerformancePECIOverride)
  #expect(!both.flexibleHardwarePerformance)
  #expect(both.fastHardwarePerformanceRequest)
  #expect(!both.hardwarePerformanceRequestIgnoresIdle)
  #expect(!both.hardwarePerformanceControl)
  let universal = fullIntelFeatures.intersected(with: fullIntelFeatures)
  #expect(universal.hardwarePerformanceHighestChange)
  #expect(universal.hardwarePerformancePECIOverride)
  #expect(universal.flexibleHardwarePerformance)
  #expect(universal.hardwarePerformanceRequestIgnoresIdle)
  #expect(both.energyPerformanceBias)
  #expect(!both.hardwareDutyCycle)
  #expect(both.softwareClockModulation)
}

@Test func architecturalInitialHwpRequestIsTheDocumentedMachineHandoff() {
  let initial = X64HardwarePerformanceRequest.architecturalInitial
  #expect(initial.minimumPerformance == 1)
  #expect(initial.maximumPerformance == 0xff)
  #expect(initial.desiredPerformance == 0)
  #expect(initial.energyPerformancePreference == 0x80)
  #expect(initial.encoded == 0x8000_ff01)
}

@Test func hardwarePerformanceEnableIsEvidenceGatedWriteOncePublication() {
  var machine = FrequencyMachine()
  #expect(
    x64EnableHardwarePerformance(features: amdFeatures, registers: &machine) == .unavailable)
  #expect(machine.reads.isEmpty && machine.writes.isEmpty)

  #expect(
    x64EnableHardwarePerformance(features: fullIntelFeatures, registers: &machine) == .enabled)
  #expect(machine.values[X64FrequencyControlMSR.hardwarePerformanceEnable] == 1)
  #expect(
    x64EnableHardwarePerformance(features: fullIntelFeatures, registers: &machine)
      == .alreadyEnabled)

  var malformed = FrequencyMachine(reset: [
    X64FrequencyControlMSR.hardwarePerformanceEnable: 0x8000_0000
  ])
  #expect(
    x64EnableHardwarePerformance(features: fullIntelFeatures, registers: &malformed) == .malformed)
  #expect(malformed.values[X64FrequencyControlMSR.hardwarePerformanceEnable] == 0x8000_0000)
  #expect(malformed.writes.isEmpty)

  var deaf = FrequencyMachine(deaf: [X64FrequencyControlMSR.hardwarePerformanceEnable])
  #expect(
    x64EnableHardwarePerformance(features: fullIntelFeatures, registers: &deaf)
      == .publicationFailed)
}

@Test func packageHwpRequestPublicationRequiresBothBaseAndPackageEvidence() {
  let request = X64HardwarePerformanceRequest(
    minimumPerformance: 2, maximumPerformance: 0xf0, desiredPerformance: 0,
    energyPerformancePreference: 0x40)
  let control = X64HardwarePerformancePackageRequestControl(performance: request)
  var machine = FrequencyMachine(reset: [
    X64FrequencyControlMSR.hardwarePerformancePackageRequest: 0x155_0000_0000
  ])
  #expect(
    x64WriteHardwarePerformancePackageRequest(
      control, features: intelFeatures, registers: &machine) == .unavailable)
  #expect(machine.writes.isEmpty)
  #expect(
    x64WriteHardwarePerformancePackageRequest(
      control, features: fullIntelFeatures, registers: &machine) == .written)
  #expect(
    machine.values[X64FrequencyControlMSR.hardwarePerformancePackageRequest]
      == 0x155_4000_f002)

  let window = X64HardwarePerformanceActivityWindow(rawValue: 0x2a5)
  let windowed = X64HardwarePerformancePackageRequestControl(
    performance: request, activityWindow: window)
  #expect(
    x64WriteHardwarePerformancePackageRequest(
      windowed, features: fullIntelFeatures, registers: &machine) == .written)
  #expect(
    machine.values[X64FrequencyControlMSR.hardwarePerformancePackageRequest]
      == 0x2a5_4000_f002)
  #expect(
    x64ReadHardwarePerformancePackageRequest(features: fullIntelFeatures, registers: &machine)
      == windowed)

  let noWindowFeature = X64FrequencyControlFeatures(
    speedStep: true,
    hardwarePerformanceStates: true,
    frequencyFeedbackCounters: true,
    amdPStateControl: false,
    amdCollaborativePerformance: false,
    hardwarePerformanceEnergyPerformancePreference: true,
    hardwarePerformancePackageRequest: true)
  #expect(
    x64WriteHardwarePerformancePackageRequest(
      windowed, features: noWindowFeature, registers: &machine)
      == .activityWindowUnavailable)
  #expect(x64ReadHardwarePerformancePackageRequest(features: noWindowFeature, registers: &machine) == nil)
  machine.values[X64FrequencyControlMSR.hardwarePerformancePackageRequest] = 0
  #expect(
    x64ReadHardwarePerformancePackageRequest(features: noWindowFeature, registers: &machine)
      == X64HardwarePerformancePackageRequestControl(
        performance: X64HardwarePerformanceRequest(
          minimumPerformance: 0, maximumPerformance: 0, desiredPerformance: 0,
          energyPerformancePreference: 0)))
  var unavailableReader = FrequencyMachine()
  #expect(x64ReadHardwarePerformancePackageRequest(features: intelFeatures, registers: &unavailableReader) == nil)
  #expect(unavailableReader.reads.isEmpty)

  var malformed = FrequencyMachine(reset: [
    X64FrequencyControlMSR.hardwarePerformancePackageRequest: UInt64(1) << 42
  ])
  #expect(
    x64WriteHardwarePerformancePackageRequest(
      control, features: fullIntelFeatures, registers: &malformed) == .malformed)
  #expect(malformed.writes.isEmpty)

  var deaf = FrequencyMachine(deaf: [
    X64FrequencyControlMSR.hardwarePerformancePackageRequest
  ])
  #expect(
    x64WriteHardwarePerformancePackageRequest(
      control, features: fullIntelFeatures, registers: &deaf) == .publicationFailed)
}

@Test func peciHwpOverrideInfoIsReadOnlyExactMachineEvidence() {
  let image = (UInt64(1) << 63) | (UInt64(1) << 60) | UInt64(0x40) << 24
    | UInt64(0xe0) << 8 | 3
  let decoded = X64HardwarePerformancePECIRequestInfo(msr: image)
  #expect(
    decoded == X64HardwarePerformancePECIRequestInfo(
      minimumPerformance: 3, maximumPerformance: 0xe0,
      energyPerformancePreference: 0x40,
      minimumOverride: true, maximumOverride: false,
      energyPerformancePreferenceOverride: true))
  #expect(X64HardwarePerformancePECIRequestInfo(msr: image | 0x0001_0000) == nil)
  #expect(
    X64HardwarePerformancePECIRequestInfo(msr: image | (UInt64(1) << 32)) == nil)
  #expect(
    X64HardwarePerformancePECIRequestInfo(msr: image | (UInt64(1) << 61)) == nil)

  var machine = FrequencyMachine(reset: [
    X64FrequencyControlMSR.hardwarePerformancePECIRequestInfo: image
  ])
  #expect(x64ReadHardwarePerformancePECIRequestInfo(features: intelFeatures, registers: &machine) == nil)
  #expect(machine.reads.isEmpty)
  #expect(x64ReadHardwarePerformancePECIRequestInfo(features: fullIntelFeatures, registers: &machine) == decoded)

  machine.values[X64FrequencyControlMSR.hardwarePerformancePECIRequestInfo] = UInt64(1) << 61
  #expect(x64ReadHardwarePerformancePECIRequestInfo(features: fullIntelFeatures, registers: &machine) == nil)
}

@Test func hwpInterruptControlIsExactAndRejectsReservedMachineState() {
  let both = X64HardwarePerformanceInterruptControl(
    guaranteedPerformanceChange: true, minimumExcursion: true)
  #expect(both.encoded == 3)
  #expect(X64HardwarePerformanceInterruptControl(msr: 3) == both)
  #expect(
    X64HardwarePerformanceInterruptControl(msr: 4)
      == X64HardwarePerformanceInterruptControl(
        guaranteedPerformanceChange: false, minimumExcursion: false,
        highestPerformanceChange: true))
  #expect(X64HardwarePerformanceInterruptControl(msr: 0x10) == nil)

  var machine = FrequencyMachine()
  #expect(x64ReadHardwarePerformanceInterruptControl(features: intelFeatures, registers: &machine) == nil)
  #expect(machine.reads.isEmpty)
  #expect(
    x64WriteHardwarePerformanceInterruptControl(
      both, features: intelFeatures, registers: &machine) == .unavailable)
  #expect(machine.writes.isEmpty)

  #expect(
    x64WriteHardwarePerformanceInterruptControl(
      both, features: fullIntelFeatures, registers: &machine) == .written)
  #expect(machine.values[X64FrequencyControlMSR.hardwarePerformanceInterrupt] == 3)
  #expect(x64ReadHardwarePerformanceInterruptControl(features: fullIntelFeatures, registers: &machine) == both)

  var malformed = FrequencyMachine(reset: [
    X64FrequencyControlMSR.hardwarePerformanceInterrupt: 0x1_0000_0000
  ])
  #expect(x64ReadHardwarePerformanceInterruptControl(features: fullIntelFeatures, registers: &malformed) == nil)

  let conditional = X64HardwarePerformanceInterruptControl(
    guaranteedPerformanceChange: false, minimumExcursion: false,
    highestPerformanceChange: true, peciOverride: true)
  #expect(conditional.encoded == 12)
  #expect(
    x64WriteHardwarePerformanceInterruptControl(
      conditional, features: fullIntelFeatures, registers: &machine) == .written)
  #expect(machine.values[X64FrequencyControlMSR.hardwarePerformanceInterrupt] == 12)

  let noConditionalEvidence = X64FrequencyControlFeatures(
    speedStep: true,
    hardwarePerformanceStates: true,
    frequencyFeedbackCounters: true,
    amdPStateControl: false,
    amdCollaborativePerformance: false,
    hardwarePerformanceInterrupt: true)
  #expect(
    x64WriteHardwarePerformanceInterruptControl(
      conditional, features: noConditionalEvidence, registers: &machine) == .unavailable)
}

@Test func hwpFeedbackReadAndClearUseExactArchitecturalHandshake() {
  var machine = FrequencyMachine(reset: [
    X64FrequencyControlMSR.hardwarePerformanceStatus: 0x35
  ])
  #expect(x64ReadHardwarePerformanceFeedback(features: amdFeatures, registers: &machine) == nil)
  #expect(machine.reads.isEmpty)
  #expect(!x64ClearHardwarePerformanceFeedback(features: amdFeatures, registers: &machine))
  #expect(machine.writes.isEmpty)

  #expect(
    x64ReadHardwarePerformanceFeedback(features: fullIntelFeatures, registers: &machine)
      == X64HardwarePerformanceFeedbackState(
        guaranteedPerformanceChange: true, minimumExcursion: true,
        peciOverrideEntry: true, peciOverrideExit: true))
  machine.values[X64FrequencyControlMSR.hardwarePerformanceStatus] = 0x55
  #expect(x64ReadHardwarePerformanceFeedback(features: fullIntelFeatures, registers: &machine) == nil)
  #expect(x64ClearHardwarePerformanceFeedback(features: fullIntelFeatures, registers: &machine))
  #expect(machine.writes.count == 1)
  #expect(machine.writes[0].msr == X64FrequencyControlMSR.hardwarePerformanceStatus)
  #expect(machine.writes[0].value == 0)
  #expect(machine.values[X64FrequencyControlMSR.hardwarePerformanceStatus] == 0)
}

@Test func hwpPackagePolarityRequiresFeatureAndWriteOnceEnableAccess() {
  var machine = FrequencyMachine()
  #expect(
    x64WriteHardwarePerformancePackageControlPolarity(
      reversed: true, features: intelFeatures, registers: &machine) == .unavailable)
  #expect(machine.reads.isEmpty)
  #expect(
    x64WriteHardwarePerformancePackageControlPolarity(
      reversed: true, features: fullIntelFeatures, registers: &machine)
      == .inaccessibleUntilHardwarePerformanceEnabled)

  machine.values[X64FrequencyControlMSR.hardwarePerformanceEnable] = 1
  machine.values[X64FrequencyControlMSR.hardwarePerformanceControl] = 0x100
  #expect(
    x64WriteHardwarePerformancePackageControlPolarity(
      reversed: true, features: fullIntelFeatures, registers: &machine) == .written)
  #expect(machine.values[X64FrequencyControlMSR.hardwarePerformanceControl] == 0x101)
  #expect(
    x64WriteHardwarePerformancePackageControlPolarity(
      reversed: false, features: fullIntelFeatures, registers: &machine) == .written)
  #expect(machine.values[X64FrequencyControlMSR.hardwarePerformanceControl] == 0x100)

  var deaf = FrequencyMachine(reset: [
    X64FrequencyControlMSR.hardwarePerformanceEnable: 1
  ], deaf: [X64FrequencyControlMSR.hardwarePerformanceControl])
  #expect(
    x64WriteHardwarePerformancePackageControlPolarity(
      reversed: true, features: fullIntelFeatures, registers: &deaf) == .publicationFailed)
}

@Test func energyPerformanceBiasIsAValidatedFourBitMachinePreference() throws {
  #expect(X64EnergyPerformanceBias(policy: 15)?.encoded == 15)
  #expect(X64EnergyPerformanceBias(policy: 16) == nil)
  #expect(X64EnergyPerformanceBias(msr: 7)?.policy == 7)
  #expect(X64EnergyPerformanceBias(msr: 0x10) == nil)

  var machine = FrequencyMachine()
  #expect(x64ReadEnergyPerformanceBias(features: intelFeatures, registers: &machine) == nil)
  #expect(machine.reads.isEmpty)
  let bias = try #require(X64EnergyPerformanceBias(policy: 9))
  #expect(x64WriteEnergyPerformanceBias(bias, features: intelFeatures, registers: &machine) == .unavailable)
  #expect(machine.writes.isEmpty)
  #expect(x64WriteEnergyPerformanceBias(bias, features: fullIntelFeatures, registers: &machine) == .written)
  #expect(machine.values[X64FrequencyControlMSR.energyPerformanceBias] == 9)
  #expect(x64ReadEnergyPerformanceBias(features: fullIntelFeatures, registers: &machine) == bias)

  var malformed = FrequencyMachine(reset: [
    X64FrequencyControlMSR.energyPerformanceBias: 0x100
  ])
  #expect(x64ReadEnergyPerformanceBias(features: fullIntelFeatures, registers: &malformed) == nil)
}

@Test func fastHwpWriteDrainObservesTheWriteOnceEnableAndBoundedStatus() {
  var unavailable = FrequencyMachine()
  #expect(
    x64DrainHardwarePerformanceFastWrites(
      features: intelFeatures, pollLimit: 4, registers: &unavailable) == .unavailable)
  #expect(
    x64DrainHardwarePerformanceFastWrites(
      features: fullIntelFeatures, pollLimit: 0, registers: &unavailable) == .unavailable)

  var inactive = FrequencyMachine()
  #expect(
    x64DrainHardwarePerformanceFastWrites(
      features: fullIntelFeatures, pollLimit: 4, registers: &inactive) == .inactive)
  #expect(inactive.reads == [X64FrequencyControlMSR.fastUncoreMSRsControl])

  var drained = FrequencyMachine(reset: [
    X64FrequencyControlMSR.fastUncoreMSRsControl: 1,
    X64FrequencyControlMSR.fastUncoreMSRsStatus: 0,
  ])
  #expect(
    x64DrainHardwarePerformanceFastWrites(
      features: fullIntelFeatures, pollLimit: 4, registers: &drained) == .drained)
  #expect(
    drained.reads == [
      X64FrequencyControlMSR.fastUncoreMSRsControl,
      X64FrequencyControlMSR.fastUncoreMSRsStatus,
    ])

  var busy = FrequencyMachine(reset: [
    X64FrequencyControlMSR.fastUncoreMSRsControl: 1,
    X64FrequencyControlMSR.fastUncoreMSRsStatus: 1,
  ])
  #expect(
    x64DrainHardwarePerformanceFastWrites(
      features: fullIntelFeatures, pollLimit: 3, registers: &busy) == .notDrained)
  #expect(busy.reads.count == 4)

  var malformedControl = FrequencyMachine(reset: [
    X64FrequencyControlMSR.fastUncoreMSRsControl: 2
  ])
  #expect(
    x64DrainHardwarePerformanceFastWrites(
      features: fullIntelFeatures, pollLimit: 3, registers: &malformedControl) == .malformed)
  #expect(malformedControl.reads == [X64FrequencyControlMSR.fastUncoreMSRsControl])

  var malformedStatus = FrequencyMachine(reset: [
    X64FrequencyControlMSR.fastUncoreMSRsControl: 1,
    X64FrequencyControlMSR.fastUncoreMSRsStatus: 2,
  ])
  #expect(
    x64DrainHardwarePerformanceFastWrites(
      features: fullIntelFeatures, pollLimit: 3, registers: &malformedStatus) == .malformed)
}


@Test func flexibleHwpValidFieldsEncodeTheExactArchitecturalOverrides() {
  #expect(X64HardwarePerformanceValidFields.none.encoded == 0)
  #expect(X64HardwarePerformanceValidFields.none.isEmpty)
  #expect(X64HardwarePerformanceValidFields.all.encoded == UInt64(0x1f) << 59)
  #expect(
    X64HardwarePerformanceValidFields(
      activityWindow: true, energyPerformancePreference: false,
      desiredPerformance: true, maximumPerformance: false, minimumPerformance: true)
      .encoded == (UInt64(1) << 59) | (UInt64(1) << 61) | (UInt64(1) << 63))
  #expect(X64HardwarePerformanceValidFields(msr: UInt64(0x1f) << 59) == .all)
  #expect(X64HardwarePerformanceValidFields(msr: UInt64(0x20) << 59) == .none)
}

@Test func extendedHwpRequestPublishesActivityWindowAndPackageControlExactly() throws {
  #expect(X64HardwarePerformanceActivityWindow(rawValue: 1_023)?.positioned == 0x3ff_0000_0000)
  #expect(X64HardwarePerformanceActivityWindow(rawValue: 1_024) == nil)
  let window = try #require(X64HardwarePerformanceActivityWindow(rawValue: 0x155))
  let performance = X64HardwarePerformanceRequest(
    minimumPerformance: 3, maximumPerformance: 0xe0, desiredPerformance: 0x40,
    energyPerformancePreference: 0x20)
  let request = X64HardwarePerformanceControlRequest(
    performance: performance, activityWindow: window, packageControl: true)

  var machine = FrequencyMachine(reset: [
    X64FrequencyControlMSR.hardwarePerformanceRequest: 0x8000_0000_0000_0000 | 0x2aa_0000_0000
  ])
  #expect(
    x64WriteHardwarePerformanceControlRequest(
      request, features: intelFeatures, registers: &machine) == .activityWindowUnavailable)
  #expect(machine.writes.isEmpty)

  let noWindowFeature = X64FrequencyControlFeatures(
    speedStep: true,
    hardwarePerformanceStates: true,
    frequencyFeedbackCounters: true,
    amdPStateControl: false,
    amdCollaborativePerformance: false,
    hardwarePerformanceEnergyPerformancePreference: true)
  #expect(
    x64WriteHardwarePerformanceControlRequest(
      request, features: noWindowFeature, registers: &machine) == .activityWindowUnavailable)
  #expect(machine.writes.isEmpty)

  #expect(
    x64WriteHardwarePerformanceControlRequest(
      request, features: fullIntelFeatures, registers: &machine) == .written)
  let written = machine.values[X64FrequencyControlMSR.hardwarePerformanceRequest] ?? 0
  #expect(written & 0xffff_ffff == 0x2040_e003)
  #expect((written >> 32) & 0x3ff == 0x155)
  #expect(written & (UInt64(1) << 42) != 0)
  // Flexible valid bits are part of the exact complete publication. Their
  // reset state derives every field from the package request.
  #expect(written & (UInt64(0x1f) << 59) == 0)
  #expect(X64HardwarePerformanceControlRequest(msr: written) == request)

  var preservedWindow = FrequencyMachine(reset: [
    X64FrequencyControlMSR.hardwarePerformanceRequest: 0x2aa_0000_0000
  ])
  let noWindowRequest = X64HardwarePerformanceControlRequest(
    performance: performance, activityWindow: nil, packageControl: false)
  let windowedNoFlexible = X64FrequencyControlFeatures(
    speedStep: true,
    hardwarePerformanceStates: true,
    frequencyFeedbackCounters: true,
    amdPStateControl: false,
    amdCollaborativePerformance: false,
    hardwarePerformanceActivityWindow: true,
    hardwarePerformanceEnergyPerformancePreference: true)
  #expect(
    x64WriteHardwarePerformanceControlRequest(
      noWindowRequest, features: windowedNoFlexible, registers: &preservedWindow) == .written)
  var unsupportedWindow = FrequencyMachine(reset: [
    X64FrequencyControlMSR.hardwarePerformanceRequest: 0x2aa_0000_0000
  ])
  #expect(
    x64WriteHardwarePerformanceControlRequest(
      noWindowRequest, features: noWindowFeature, registers: &unsupportedWindow) == .malformed)
  #expect(unsupportedWindow.writes.isEmpty)
  let preserved = preservedWindow.values[X64FrequencyControlMSR.hardwarePerformanceRequest] ?? 0
  #expect((preserved >> 32) & 0x3ff == 0x2aa)
  #expect(preserved & (UInt64(1) << 42) == 0)

  var deaf = FrequencyMachine(deaf: [X64FrequencyControlMSR.hardwarePerformanceRequest])
  #expect(
    x64WriteHardwarePerformanceControlRequest(
      request, features: fullIntelFeatures, registers: &deaf) == .publicationFailed)

  let overriding = X64HardwarePerformanceControlRequest(
    performance: performance, activityWindow: window, packageControl: true,
    validFields: X64HardwarePerformanceValidFields(
      desiredPerformance: true, minimumPerformance: true))
  var overrideMachine = FrequencyMachine()
  #expect(
    x64WriteHardwarePerformanceControlRequest(
      overriding, features: noWindowFeature, registers: &overrideMachine)
      == .activityWindowUnavailable)
  let inflexible = X64FrequencyControlFeatures(
    speedStep: true,
    hardwarePerformanceStates: true,
    frequencyFeedbackCounters: true,
    amdPStateControl: false,
    amdCollaborativePerformance: false,
    hardwarePerformanceActivityWindow: true)
  #expect(
    x64WriteHardwarePerformanceControlRequest(
      overriding, features: inflexible, registers: &overrideMachine)
      == .validFieldsUnavailable)
  #expect(overrideMachine.writes.isEmpty)
  #expect(
    x64WriteHardwarePerformanceControlRequest(
      overriding, features: fullIntelFeatures, registers: &overrideMachine) == .written)
  let overrideWritten = overrideMachine.values[X64FrequencyControlMSR.hardwarePerformanceRequest] ?? 0
  #expect(
    overrideWritten & (UInt64(0x1f) << 59)
      == (UInt64(1) << 61) | (UInt64(1) << 63))
  #expect(X64HardwarePerformanceControlRequest(msr: overrideWritten) == overriding)
}

@Test func hwpControlRequestReadOmitsUnsupportedControlsAndRejectsReservedState() throws {
  let performance = X64HardwarePerformanceRequest(
    minimumPerformance: 1, maximumPerformance: 2, desiredPerformance: 3,
    energyPerformancePreference: 4)
  let valid = X64HardwarePerformanceValidFields(activityWindow: true, minimumPerformance: true)
  let completeMSR = performance.encoded
    | (UInt64(0x155) << 32)
    | (UInt64(1) << 42)
    | valid.encoded
  var machine = FrequencyMachine(reset: [
    X64FrequencyControlMSR.hardwarePerformanceRequest: completeMSR
  ])
  let complete = try #require(
    x64ReadHardwarePerformanceControlRequest(features: fullIntelFeatures, registers: &machine))
  #expect(complete.performance == performance)
  #expect(complete.activityWindow?.rawValue == 0x155)
  #expect(complete.packageControl)
  #expect(complete.validFields == valid)

  machine.values[X64FrequencyControlMSR.hardwarePerformanceRequest] = 0
  let baseline = try #require(
    x64ReadHardwarePerformanceControlRequest(features: intelFeatures, registers: &machine))
  #expect(baseline.activityWindow == nil)
  #expect(baseline.validFields == .none)
  #expect(!baseline.packageControl)

  machine.values[X64FrequencyControlMSR.hardwarePerformanceRequest] = UInt64(1) << 43
  #expect(x64ReadHardwarePerformanceControlRequest(features: fullIntelFeatures, registers: &machine) == nil)
  machine.values[X64FrequencyControlMSR.hardwarePerformanceRequest] = UInt64(1) << 24
  #expect(x64ReadHardwarePerformanceControlRequest(features: intelFeatures, registers: &machine) == nil)

  var unavailable = FrequencyMachine()
  #expect(x64ReadHardwarePerformanceControlRequest(features: amdFeatures, registers: &unavailable) == nil)
  #expect(unavailable.reads.isEmpty)
}

@Test func hardwareDutyCycleUsesExactArchitecturalPackageAndThreadControls() {
  var machine = FrequencyMachine()
  #expect(x64ReadHardwareDutyCyclePackageControl(features: intelFeatures, registers: &machine) == nil)
  #expect(x64ReadHardwareDutyCycleThreadControl(features: intelFeatures, registers: &machine) == nil)
  #expect(
    x64WriteHardwareDutyCyclePackageControl(
      enabled: true, features: intelFeatures, registers: &machine) == .unavailable)
  #expect(
    x64WriteHardwareDutyCycleThreadControl(
      allowed: false, features: intelFeatures, registers: &machine) == .unavailable)
  #expect(machine.reads.isEmpty && machine.writes.isEmpty)

  #expect(
    x64WriteHardwareDutyCycleThreadControl(
      allowed: false, features: fullIntelFeatures, registers: &machine) == .written)
  #expect(machine.values[X64FrequencyControlMSR.hardwareDutyCycleThreadControl] == 0)
  #expect(x64ReadHardwareDutyCycleThreadControl(features: fullIntelFeatures, registers: &machine) == false)
  #expect(
    x64WriteHardwareDutyCycleThreadControl(
      allowed: true, features: fullIntelFeatures, registers: &machine) == .written)
  #expect(machine.values[X64FrequencyControlMSR.hardwareDutyCycleThreadControl] == 1)

  #expect(
    x64WriteHardwareDutyCyclePackageControl(
      enabled: true, features: fullIntelFeatures, registers: &machine) == .written)
  #expect(machine.values[X64FrequencyControlMSR.packageHardwareDutyCycleControl] == 1)
  #expect(x64ReadHardwareDutyCyclePackageControl(features: fullIntelFeatures, registers: &machine) == true)
  #expect(
    x64WriteHardwareDutyCyclePackageControl(
      enabled: false, features: fullIntelFeatures, registers: &machine) == .written)
  #expect(machine.values[X64FrequencyControlMSR.packageHardwareDutyCycleControl] == 0)

  machine.values[X64FrequencyControlMSR.hardwareDutyCycleThreadStall] = 0x1234_5678_9abc_def0
  #expect(
    x64ReadHardwareDutyCycleThreadStall(features: fullIntelFeatures, registers: &machine)
      == 0x1234_5678_9abc_def0)
  #expect(x64ReadHardwareDutyCycleThreadStall(features: intelFeatures, registers: &machine) == nil)

  var deafPackage = FrequencyMachine(deaf: [
    X64FrequencyControlMSR.packageHardwareDutyCycleControl
  ])
  #expect(
    x64WriteHardwareDutyCyclePackageControl(
      enabled: true, features: fullIntelFeatures, registers: &deafPackage) == .publicationFailed)
}

@Test func softwareClockModulationEncodesLegacyDutyControlExactly() throws {
  let maximum = try #require(X64SoftwareClockModulationControl(dutyCycle: 7))
  #expect(maximum.encoded == 0x1e)
  let disabled = X64SoftwareClockModulationControl.disabled
  #expect(disabled.encoded == 0)
  #expect(X64SoftwareClockModulationControl(dutyCycle: 0) == nil)
  #expect(X64SoftwareClockModulationControl(dutyCycle: 8) == nil)
  #expect(X64SoftwareClockModulationControl(msr: 0x1e) == maximum)
  #expect(X64SoftwareClockModulationControl(msr: 0) == disabled)
  #expect(X64SoftwareClockModulationControl(msr: 0x10) == nil)
  #expect(X64SoftwareClockModulationControl(msr: 1) == nil)
  #expect(X64SoftwareClockModulationControl(msr: 0x20) == nil)

  var machine = FrequencyMachine()
  #expect(x64ReadSoftwareClockModulation(features: intelFeatures, registers: &machine) == nil)
  #expect(machine.reads.isEmpty)
  #expect(
    x64WriteSoftwareClockModulation(
      maximum, features: intelFeatures, registers: &machine) == .unavailable)
  #expect(machine.writes.isEmpty)

  #expect(
    x64WriteSoftwareClockModulation(
      maximum, features: fullIntelFeatures, registers: &machine) == .written)
  #expect(machine.values[X64FrequencyControlMSR.clockModulation] == 0x1e)
  #expect(x64ReadSoftwareClockModulation(features: fullIntelFeatures, registers: &machine) == maximum)
  #expect(
    x64WriteSoftwareClockModulation(
      disabled, features: fullIntelFeatures, registers: &machine) == .written)
  #expect(machine.values[X64FrequencyControlMSR.clockModulation] == 0)

  var malformed = FrequencyMachine(reset: [X64FrequencyControlMSR.clockModulation: 0x21])
  #expect(x64ReadSoftwareClockModulation(features: fullIntelFeatures, registers: &malformed) == nil)
  var deaf = FrequencyMachine(deaf: [X64FrequencyControlMSR.clockModulation])
  #expect(
    x64WriteSoftwareClockModulation(
      maximum, features: fullIntelFeatures, registers: &deaf) == .publicationFailed)
}
