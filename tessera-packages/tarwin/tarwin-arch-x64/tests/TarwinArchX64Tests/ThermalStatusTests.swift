import TarwinArchX64
import Testing

/// MSR model for thermal-status tests. `deaf` MSRs keep their old value so
/// write-zero publication proof must fail rather than treating WRMSR itself
/// as evidence.
private struct ThermalStatusMachine: X64ThermalStatusRegisters {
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
    return values[number] ?? 0
  }

  mutating func writeMSR(_ number: UInt32, _ value: UInt64) {
    writes.append((msr: number, value: value))
    guard !deaf.contains(number) else { return }
    let sticky: UInt64 = number == X64ThermalStatusMSR.core ? 0xaaaa : 0x0600_0aaa
    let before = values[number] ?? 0
    // Read-only/live positions ignore the write. In write-zero-to-clear
    // sticky positions zero clears and one preserves; crucially, a one does
    // not set a sticky indication that hardware never latched.
    values[number] = (before & ~sticky) | ((before & value) & sticky)
  }
}

private let noStatusFeatures = X64ThermalInterruptFeatures(
  digitalThermalSensor: false, packageThermalManagement: false)
private let coreStatusFeatures = X64ThermalInterruptFeatures(
  digitalThermalSensor: true,
  packageThermalManagement: false,
  powerLimitNotification: true,
  hardwareControlledPerformance: true,
  thermalThresholdCount: 2)
private let bothStatusFeatures = X64ThermalInterruptFeatures(
  digitalThermalSensor: true,
  packageThermalManagement: true,
  powerLimitNotification: true,
  hardwareControlledPerformance: true,
  hardwareFeedbackInterface: true,
  directedPackageThermalInterrupt: true,
  thermalThresholdCount: 2)

@Test func coreThermalStatusDecodesEveryArchitecturalFieldExactly() throws {
  let status = try #require(X64CoreThermalStatus(msr: 0x9053_ffff))
  #expect(status.thermal)
  #expect(status.thermalLog)
  #expect(status.prochotEvent)
  #expect(status.prochotEventLog)
  #expect(status.criticalTemperature)
  #expect(status.criticalTemperatureLog)
  #expect(status.threshold0)
  #expect(status.threshold0Log)
  #expect(status.threshold1)
  #expect(status.threshold1Log)
  #expect(status.powerLimit)
  #expect(status.powerLimitLog)
  #expect(status.currentLimit)
  #expect(status.currentLimitLog)
  #expect(status.crossDomainLimit)
  #expect(status.crossDomainLimitLog)
  #expect(status.digitalReadout == 0x53)
  #expect(status.digitalReadoutResolution == 2)
  #expect(status.digitalReadoutValid)

  let idle = try #require(X64CoreThermalStatus(msr: 0))
  #expect(!idle.thermal)
  #expect(idle.digitalReadout == 0)
  #expect(!idle.digitalReadoutValid)

  #expect(X64CoreThermalStatus(msr: UInt64(1) << 23) == nil)
  #expect(X64CoreThermalStatus(msr: UInt64(1) << 24) == nil)
  #expect(X64CoreThermalStatus(msr: UInt64(1) << 32) == nil)
  #expect(X64CoreThermalStatus(msr: UInt64(1) << 27) != nil)
  #expect(X64CoreThermalStatus(msr: UInt64(1) << 30) != nil)
}

@Test func packageThermalStatusKeepsDPTIAndHFIIndicationsDistinct() throws {
  let status = try #require(X64PackageThermalStatus(msr: 0x062a_0fff))
  #expect(status.thermal)
  #expect(status.thermalLog)
  #expect(status.prochotEvent)
  #expect(status.prochotEventLog)
  #expect(status.criticalTemperature)
  #expect(status.criticalTemperatureLog)
  #expect(status.threshold0)
  #expect(status.threshold0Log)
  #expect(status.threshold1)
  #expect(status.threshold1Log)
  #expect(status.powerLimit)
  #expect(status.powerLimitLog)
  #expect(status.digitalReadout == 0x2a)
  #expect(status.dptiAcknowledgement)
  #expect(status.hardwareFeedbackUpdatePending)

  let onlyDpti = try #require(X64PackageThermalStatus(msr: UInt64(1) << 25))
  #expect(onlyDpti.dptiAcknowledgement)
  #expect(!onlyDpti.hardwareFeedbackUpdatePending)
  let onlyHfi = try #require(X64PackageThermalStatus(msr: UInt64(1) << 26))
  #expect(!onlyHfi.dptiAcknowledgement)
  #expect(onlyHfi.hardwareFeedbackUpdatePending)

  // Package status has no current/cross-domain fields at bits 12...15.
  #expect(X64PackageThermalStatus(msr: 0x1000) == nil)
  #expect(X64PackageThermalStatus(msr: UInt64(1) << 23) == nil)
  #expect(X64PackageThermalStatus(msr: UInt64(1) << 24) == nil)
  #expect(X64PackageThermalStatus(msr: UInt64(1) << 27) == nil)
  #expect(X64PackageThermalStatus(msr: UInt64(1) << 31) == nil)
  #expect(X64PackageThermalStatus(msr: UInt64(1) << 32) == nil)
}

@Test func thermalStatusReadsAreFeatureAndShapeValidated() {
  var absent = ThermalStatusMachine()
  #expect(x64ReadCoreThermalStatus(features: noStatusFeatures, registers: &absent) == nil)
  #expect(x64ReadPackageThermalStatus(features: noStatusFeatures, registers: &absent) == nil)
  #expect(absent.reads.isEmpty)

  var machine = ThermalStatusMachine(reset: [
    X64ThermalStatusMSR.core: 0x9053_ffff,
    X64ThermalStatusMSR.package: 0x062a_0fff,
  ])
  #expect(x64ReadCoreThermalStatus(features: coreStatusFeatures, registers: &machine) != nil)
  #expect(x64ReadPackageThermalStatus(features: bothStatusFeatures, registers: &machine) != nil)
  #expect(machine.reads == [X64ThermalStatusMSR.core, X64ThermalStatusMSR.package])

  var reserved = ThermalStatusMachine(reset: [X64ThermalStatusMSR.core: UInt64(1) << 24])
  #expect(x64ReadCoreThermalStatus(features: coreStatusFeatures, registers: &reserved) == nil)

  let noThresholds = X64ThermalInterruptFeatures(
    digitalThermalSensor: true,
    packageThermalManagement: false,
    powerLimitNotification: true,
    thermalThresholdCount: 0)
  var thresholdEvidence = ThermalStatusMachine(reset: [X64ThermalStatusMSR.core: 0x40])
  #expect(x64ReadCoreThermalStatus(features: noThresholds, registers: &thresholdEvidence) == nil)

  let noPower = X64ThermalInterruptFeatures(
    digitalThermalSensor: true,
    packageThermalManagement: false,
    powerLimitNotification: false,
    thermalThresholdCount: 2)
  var powerEvidence = ThermalStatusMachine(reset: [X64ThermalStatusMSR.core: 0x400])
  #expect(x64ReadCoreThermalStatus(features: noPower, registers: &powerEvidence) == nil)

  let tooManyThresholds = X64ThermalInterruptFeatures(
    digitalThermalSensor: true,
    packageThermalManagement: false,
    powerLimitNotification: true,
    thermalThresholdCount: 3)
  var clean = ThermalStatusMachine()
  #expect(x64ReadCoreThermalStatus(features: tooManyThresholds, registers: &clean) == nil)

  let noHWP = X64ThermalInterruptFeatures(
    digitalThermalSensor: true,
    packageThermalManagement: false,
    powerLimitNotification: true,
    thermalThresholdCount: 2)
  var currentEvidence = ThermalStatusMachine(reset: [X64ThermalStatusMSR.core: 0x1000])
  #expect(x64ReadCoreThermalStatus(features: noHWP, registers: &currentEvidence) == nil)

  let packageWithoutExtensions = X64ThermalInterruptFeatures(
    digitalThermalSensor: true,
    packageThermalManagement: true,
    powerLimitNotification: true,
    thermalThresholdCount: 2)
  var dptiEvidence = ThermalStatusMachine(reset: [
    X64ThermalStatusMSR.package: UInt64(1) << 25
  ])
  #expect(
    x64ReadPackageThermalStatus(features: packageWithoutExtensions, registers: &dptiEvidence) == nil)
  var hfiEvidence = ThermalStatusMachine(reset: [
    X64ThermalStatusMSR.package: UInt64(1) << 26
  ])
  #expect(
    x64ReadPackageThermalStatus(features: packageWithoutExtensions, registers: &hfiEvidence) == nil)
}

@Test func coreThermalLogConsumptionUsesExactWriteZeroMask() {
  var absent = ThermalStatusMachine()
  #expect(
    x64ClearCoreThermalLogs(
      .thermal, features: noStatusFeatures, registers: &absent) == .unavailable)
  #expect(absent.reads.isEmpty)

  let before = UInt64(0x8000_0000) | 0x53_0000 | 0x8a8a
  var machine = ThermalStatusMachine(reset: [X64ThermalStatusMSR.core: before])
  let selection: X64CoreThermalLogSelection = [.thermal, .powerLimit]
  #expect(
    x64ClearCoreThermalLogs(selection, features: coreStatusFeatures, registers: &machine)
      == .cleared)
  #expect(machine.writes.count == 1)
  #expect(machine.writes[0].msr == X64ThermalStatusMSR.core)
  #expect(machine.writes[0].value == 0xa8a8)
  #expect(machine.values[X64ThermalStatusMSR.core] == before & ~(0x2 | 0x800))
  #expect(machine.values[X64ThermalStatusMSR.core]! & 0x8 != 0)

  #expect(
    x64ClearCoreThermalLogs(selection, features: coreStatusFeatures, registers: &machine)
      == .alreadyClear)
  #expect(machine.writes.count == 1)

  var malformed = ThermalStatusMachine(reset: [X64ThermalStatusMSR.core: UInt64(1) << 24])
  #expect(
    x64ClearCoreThermalLogs(
      .thermal, features: coreStatusFeatures, registers: &malformed) == .malformed)
  #expect(malformed.writes.isEmpty)

  var deaf = ThermalStatusMachine(
    reset: [X64ThermalStatusMSR.core: 2],
    deaf: [X64ThermalStatusMSR.core])
  #expect(
    x64ClearCoreThermalLogs(
      .thermal, features: coreStatusFeatures, registers: &deaf) == .publicationFailed)
}

@Test func packageThermalLogConsumptionPreservesUnselectedIndications() {
  let hfi = UInt64(1) << 26
  let dpti = UInt64(1) << 25
  let before = hfi | dpti | 0x2 | 0x800 | 0x20
  var machine = ThermalStatusMachine(reset: [X64ThermalStatusMSR.package: before])

  let selection: X64PackageThermalLogSelection = [.thermal, .dptiAcknowledgement]
  #expect(
    x64ClearPackageThermalLogs(selection, features: bothStatusFeatures, registers: &machine)
      == .cleared)
  let expected = before & ~(0x2 | dpti)
  #expect(machine.writes.last?.value == 0x0400_0aa8)
  #expect(machine.values[X64ThermalStatusMSR.package] == expected)
  #expect(machine.values[X64ThermalStatusMSR.package]! & hfi != 0)
  #expect(machine.values[X64ThermalStatusMSR.package]! & 0x20 != 0)

  #expect(
    x64ClearPackageThermalLogs(
      .hardwareFeedbackUpdate, features: bothStatusFeatures, registers: &machine)
      == .cleared)
  #expect(machine.values[X64ThermalStatusMSR.package]! & hfi == 0)

  var coreOnly = ThermalStatusMachine(reset: [X64ThermalStatusMSR.package: 2])
  #expect(
    x64ClearPackageThermalLogs(
      .thermal, features: coreStatusFeatures, registers: &coreOnly) == .unavailable)
  #expect(coreOnly.reads.isEmpty)

  let dptiOnlyFeatures = X64ThermalInterruptFeatures(
    digitalThermalSensor: false,
    packageThermalManagement: false,
    directedPackageThermalInterrupt: true,
    thermalThresholdCount: 0)
  var dptiOnly = ThermalStatusMachine(reset: [X64ThermalStatusMSR.package: dpti])
  #expect(
    x64ClearPackageThermalLogs(
      .dptiAcknowledgement, features: dptiOnlyFeatures, registers: &dptiOnly) == .cleared)
  #expect(dptiOnly.writes.last?.value == 0)
  #expect(dptiOnly.values[X64ThermalStatusMSR.package] == 0)
  var baseOnly = ThermalStatusMachine(reset: [X64ThermalStatusMSR.package: 2])
  #expect(
    x64ClearPackageThermalLogs(
      .thermal, features: dptiOnlyFeatures, registers: &baseOnly) == .unavailable)
  #expect(baseOnly.reads.isEmpty)

  let noPower = X64ThermalInterruptFeatures(
    digitalThermalSensor: true,
    packageThermalManagement: true,
    powerLimitNotification: false,
    thermalThresholdCount: 2)
  var powerSelection = ThermalStatusMachine(reset: [X64ThermalStatusMSR.package: 0])
  #expect(
    x64ClearPackageThermalLogs(
      .powerLimit, features: noPower, registers: &powerSelection) == .unavailable)
  #expect(powerSelection.reads.isEmpty)

  var malformed = ThermalStatusMachine(reset: [X64ThermalStatusMSR.package: 0x1000])
  #expect(
    x64ClearPackageThermalLogs(
      .thermal, features: bothStatusFeatures, registers: &malformed) == .malformed)
  #expect(malformed.writes.isEmpty)
}
