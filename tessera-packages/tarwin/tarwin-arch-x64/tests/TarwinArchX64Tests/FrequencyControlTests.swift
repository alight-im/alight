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

  let amd = X64FrequencyControlFeatures(
    vendor: .amd,
    leaf1ECX: 1 << 7,
    leaf6EAX: 1 << 7,
    leaf6ECX: 1,
    powerEDX: 1 << 7,
    extendedEBX: 1 << 27)
  #expect(!amd.speedStep && !amd.hardwarePerformanceStates)
  #expect(!amd.frequencyFeedbackCounters)
  #expect(amd.amdPStateControl && amd.amdCollaborativePerformance)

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

@Test func hwpRequestPublicationPreservesUpperControlState() {
  var machine = FrequencyMachine(reset: [
    X64FrequencyControlMSR.hardwarePerformanceRequest: 0xaa55_0000_00ff_ff01
  ])
  let request = X64HardwarePerformanceRequest(
    minimumPerformance: 1, maximumPerformance: 2, desiredPerformance: 3,
    energyPerformancePreference: 4)
  #expect(
    x64WriteHardwarePerformanceRequest(
      request, features: intelFeatures, registers: &machine) == .written)
  #expect(
    machine.values[X64FrequencyControlMSR.hardwarePerformanceRequest]
      == 0xaa55_0000_0403_0201)

  var unavailable = FrequencyMachine()
  #expect(
    x64WriteHardwarePerformanceRequest(
      request, features: amdFeatures, registers: &unavailable) == .unavailable)
  #expect(unavailable.reads.isEmpty && unavailable.writes.isEmpty)

  var deaf = FrequencyMachine(deaf: [X64FrequencyControlMSR.hardwarePerformanceRequest])
  #expect(
    x64WriteHardwarePerformanceRequest(
      request, features: intelFeatures, registers: &deaf) == .publicationFailed)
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
      actualDelta: .max / 2, referenceDelta: 1, scale: 2) == .max - 1)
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
