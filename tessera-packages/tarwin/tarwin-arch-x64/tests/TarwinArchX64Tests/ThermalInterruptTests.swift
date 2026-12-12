import TarwinArchX64
import Testing

/// MSR model for thermal-control tests. `deaf` MSRs keep their old value so
/// exact publication proof must fail rather than treating WRMSR as evidence.
private struct ThermalMachine: X64ThermalInterruptRegisters {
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
    if !deaf.contains(number) { values[number] = value }
  }
}

private func threshold(_ enabled: Bool, _ value: UInt8) throws -> X64ThermalThresholdControl {
  try #require(X64ThermalThresholdControl(enabled: enabled, value: value))
}

private let noThermalFeatures = X64ThermalInterruptFeatures(
  digitalThermalSensor: false, packageThermalManagement: false)
private let coreThermalFeatures = X64ThermalInterruptFeatures(
  digitalThermalSensor: true, packageThermalManagement: false, thermalThresholdCount: 2)
private let bothThermalFeatures = X64ThermalInterruptFeatures(
  digitalThermalSensor: true,
  packageThermalManagement: true,
  powerLimitNotification: true,
  hardwareControlledPerformance: true,
  hardwareFeedbackInterface: true,
  directedPackageThermalInterrupt: true,
  thermalThresholdCount: 2)

@Test func thermalInterruptFeaturesDecodeCpuidAndIntersectExactly() {
  let decoded = X64ThermalInterruptFeatures(
    leaf6EAX: 1 | (1 << 4) | (1 << 6) | (1 << 7) | (1 << 19) | (1 << 24),
    leaf6EBX: 2 | 0xf0)
  #expect(decoded.digitalThermalSensor)
  #expect(decoded.powerLimitNotification)
  #expect(decoded.packageThermalManagement)
  #expect(decoded.hardwareControlledPerformance)
  #expect(decoded.hardwareFeedbackInterface)
  #expect(decoded.directedPackageThermalInterrupt)
  #expect(decoded.thermalThresholdCount == 2)
  #expect(!X64ThermalInterruptFeatures(leaf6EAX: 1, leaf6EBX: 2).packageThermalManagement)
  #expect(!X64ThermalInterruptFeatures(leaf6EAX: 1 << 6, leaf6EBX: 2).digitalThermalSensor)
  #expect(decoded.machineWide(with: coreThermalFeatures) == coreThermalFeatures)
  #expect(!decoded.machineWide(with: coreThermalFeatures).powerLimitNotification)
  #expect(coreThermalFeatures.machineWide(with: noThermalFeatures) == noThermalFeatures)
}

@Test func thermalInterruptControlEncodesArchitecturalBitsExactly() throws {
  let threshold0 = try threshold(true, 0x7f)
  let threshold1 = try threshold(false, 2)
  #expect(threshold0.positioned(shift: 8) == 0xff00)
  #expect(threshold1.positioned(shift: 16) == 0x2_0000)
  #expect(X64ThermalThresholdControl(enabled: true, value: 128) == nil)

  let control = X64ThermalInterruptControl(
    highTemperature: true,
    lowTemperature: true,
    prochotEvent: true,
    forceprEvent: true,
    criticalTemperature: true,
    threshold0: threshold0,
    threshold1: threshold1,
    powerLimitNotification: true,
    mechanismNotification: true)
  #expect(control.encoded == 0x302_ff1f)
  #expect(X64ThermalInterruptControl(msr: control.encoded) == control)
  #expect(X64ThermalInterruptControl.disabled.encoded == 0)
  #expect(X64ThermalInterruptControl(msr: 0) == .disabled)

  let dormantThreshold = X64ThermalInterruptControl(
    threshold0: try threshold(false, 3),
    threshold1: try threshold(false, 0))
  #expect(dormantThreshold.encoded == 0x300)
  #expect(X64ThermalInterruptControl(msr: 0x300) == dormantThreshold)

  #expect(X64ThermalInterruptControl(msr: 4)?.prochotEvent == true)
  #expect(X64ThermalInterruptControl(msr: 8)?.forceprEvent == true)
  #expect(X64ThermalInterruptControl(msr: 0x10)?.criticalTemperature == true)
  #expect(X64ThermalInterruptControl(msr: 8, register: .package) == nil)
  #expect(X64ThermalInterruptControl(msr: 4, register: .package)?.prochotEvent == true)
  #expect(X64ThermalInterruptControl(msr: 0x20) == nil)
  #expect(X64ThermalInterruptControl(msr: 0x80) == nil)
  #expect(X64ThermalInterruptControl(msr: UInt64(1) << 26) == nil)
  #expect(X64ThermalInterruptControl(msr: UInt64(1) << 63) == nil)
}

@Test func thermalInterruptPublicationUsesCorrectCoreAndPackageRegisters() throws {
  let control = X64ThermalInterruptControl(
    highTemperature: true,
    threshold0: try threshold(true, 7),
    threshold1: try threshold(false, 0))

  var unavailable = ThermalMachine()
  #expect(
    x64WriteThermalInterruptControl(
      control, to: .core, features: noThermalFeatures, registers: &unavailable)
      == .unavailable)
  #expect(unavailable.writes.isEmpty)
  #expect(
    x64WriteThermalInterruptControl(
      control, to: .package, features: coreThermalFeatures, registers: &unavailable)
      == .unavailable)
  #expect(unavailable.writes.isEmpty)

  var machine = ThermalMachine()
  #expect(
    x64WriteThermalInterruptControl(
      control, to: .core, features: bothThermalFeatures, registers: &machine) == .written)
  #expect(machine.writes.last?.msr == 0x19b)
  #expect(machine.values[0x19b] == control.encoded)
  #expect(x64ReadThermalInterruptControl(.core, features: bothThermalFeatures, registers: &machine) == control)
  #expect(x64ReadThermalInterruptControl(.package, features: bothThermalFeatures, registers: &machine) == .disabled)

  #expect(
    x64WriteThermalInterruptControl(
      .disabled, to: .package, features: bothThermalFeatures, registers: &machine) == .written)
  #expect(machine.writes.last?.msr == 0x1b2)
  #expect(machine.values[0x1b2] == 0)

  var malformed = ThermalMachine(reset: [0x19b: 0x20])
  #expect(x64ReadThermalInterruptControl(.core, features: bothThermalFeatures, registers: &malformed) == nil)
  #expect(x64ReadThermalInterruptControl(.package, features: coreThermalFeatures, registers: &malformed) == nil)

  let forcepr = X64ThermalInterruptControl(
    forceprEvent: true,
    threshold0: try threshold(false, 0),
    threshold1: try threshold(false, 0))
  #expect(
    x64WriteThermalInterruptControl(
      forcepr, to: .core, features: bothThermalFeatures, registers: &machine) == .written)
  #expect(
    x64WriteThermalInterruptControl(
      forcepr, to: .package, features: bothThermalFeatures, registers: &machine)
      == .invalidForRegister)
  let powerOnly = X64ThermalInterruptControl(
    threshold0: try threshold(false, 0),
    threshold1: try threshold(false, 0),
    powerLimitNotification: true)
  #expect(
    x64WriteThermalInterruptControl(
      powerOnly, to: .core, features: coreThermalFeatures, registers: &machine) == .unavailable)
  let oneThresholdFeatures = X64ThermalInterruptFeatures(
    digitalThermalSensor: true,
    packageThermalManagement: false,
    powerLimitNotification: true,
    thermalThresholdCount: 1)
  let firstOnly = X64ThermalInterruptControl(
    threshold0: try threshold(true, 1),
    threshold1: try threshold(false, 0))
  #expect(
    x64WriteThermalInterruptControl(
      firstOnly, to: .core, features: oneThresholdFeatures, registers: &machine) == .written)
  let secondOnly = X64ThermalInterruptControl(
    threshold0: try threshold(false, 0),
    threshold1: try threshold(true, 1))
  #expect(
    x64WriteThermalInterruptControl(
      secondOnly, to: .core, features: oneThresholdFeatures, registers: &machine) == .unavailable)

  var deaf = ThermalMachine(deaf: [0x1b2])
  #expect(
    x64WriteThermalInterruptControl(
      control, to: .package, features: bothThermalFeatures, registers: &deaf)
      == .publicationFailed)
}

@Test func thermalMechanismNotificationIsExactSharedBitWithDistinctMeaning() throws {
  let packageHfiNotification = X64ThermalInterruptControl(
    threshold0: try threshold(false, 0),
    threshold1: try threshold(false, 0),
    mechanismNotification: true)
  #expect(packageHfiNotification.encoded == UInt64(1) << 25)
  #expect(X64ThermalInterruptControl(msr: UInt64(1) << 25) == packageHfiNotification)

  var machine = ThermalMachine()
  let packageWithoutHFI = X64ThermalInterruptFeatures(
    digitalThermalSensor: true,
    packageThermalManagement: true,
    powerLimitNotification: true,
    directedPackageThermalInterrupt: true,
    thermalThresholdCount: 2)
  #expect(
    x64WriteThermalInterruptControl(
      packageHfiNotification,
      to: .package,
      features: packageWithoutHFI,
      registers: &machine) == .unavailable)
  #expect(machine.writes.isEmpty)
  #expect(
    x64WriteThermalInterruptControl(
      packageHfiNotification,
      to: .package,
      features: bothThermalFeatures,
      registers: &machine) == .written)
  #expect(machine.values[0x1b2] == UInt64(1) << 25)

  #expect(
    x64WriteThermalInterruptControl(
      packageHfiNotification,
      to: .core,
      features: packageWithoutHFI,
      registers: &machine) == .written)
  #expect(machine.values[0x19b] == UInt64(1) << 25)
  let coreWithoutDPTI = X64ThermalInterruptFeatures(
    digitalThermalSensor: true,
    packageThermalManagement: false,
    powerLimitNotification: true,
    hardwareFeedbackInterface: true,
    thermalThresholdCount: 2)
  #expect(
    x64WriteThermalInterruptControl(
      packageHfiNotification,
      to: .core,
      features: coreWithoutDPTI,
      registers: &machine) == .unavailable)

  machine.values[0x1b2] = UInt64(1) << 24 | 2
  let decoded = try #require(
    x64ReadThermalInterruptControl(
      .package, features: bothThermalFeatures, registers: &machine))
  #expect(decoded.powerLimitNotification)
  #expect(decoded.lowTemperature)
  #expect(!decoded.mechanismNotification)
}
