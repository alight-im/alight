import TarwinArchX64
import Testing

/// MSR model for temperature-target tests. Writes replace the cell exactly so
/// publication checks observe the same value production wrote.
private struct TemperatureTargetMachine: X64TemperatureTargetRegisters {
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
    values[number] = value
  }
}

private let targetMSR = X64TemperatureTargetMSR.temperatureTarget

@Test func targetOnlyLayoutAcceptsOnlyTheTemperatureTargetField() throws {
  let target = try #require(X64TemperatureTarget(
    msr: 0x0064_0000, layout: .targetOnly))
  #expect(target.temperatureTargetCelsius == 100)
  #expect(target.targetOffset == nil)
  #expect(target.tccOffsetTimeWindow == nil)
  #expect(target.tccOffsetClamping == nil)
  #expect(target.temperatureControlOffset == nil)
  #expect(!target.locked)
  #expect(target.fanControlTargetCelsius == nil)
  #expect(target.hasUsableTemperatureTarget)

  #expect(X64TemperatureTarget(msr: 0x0064_0001, layout: .targetOnly) == nil)
  #expect(X64TemperatureTarget(msr: 0x0164_0000, layout: .targetOnly) == nil)
  let zero = try #require(X64TemperatureTarget(msr: 0, layout: .targetOnly))
  #expect(zero.temperatureTargetCelsius == 0)
  #expect(!zero.hasUsableTemperatureTarget)
  #expect(X64TemperatureTarget(
    msr: UInt64(1) << 32 | 0x0064_0000, layout: .targetOnly) == nil)
}

@Test func offsetLayoutsDecodeTheirExactWidthsAndReservedBoundaries() throws {
  let four = try #require(X64TemperatureTarget(
    msr: 0x0a64_0000, layout: .activationOffset4))
  #expect(four.temperatureTargetCelsius == 100)
  #expect(four.targetOffset == 10)
  #expect(four.tccOffsetTimeWindow == nil)
  #expect(four.temperatureControlOffset == nil)
  #expect(X64TemperatureTarget(msr: 0x1064_0000, layout: .activationOffset4) == nil)

  let six = try #require(X64TemperatureTarget(
    msr: 0x2a64_0000, layout: .targetOffset6))
  #expect(six.temperatureTargetCelsius == 100)
  #expect(six.targetOffset == 42)
  #expect(X64TemperatureTarget(msr: 0x4064_0000, layout: .targetOffset6) == nil)

  // Neither narrow layout admits the hybrid platform fields below bit 16 or
  // the lock position at bit 31.
  #expect(X64TemperatureTarget(msr: 0x0064_0001, layout: .activationOffset4) == nil)
  #expect(X64TemperatureTarget(msr: 0x8064_0000, layout: .targetOffset6) == nil)
}

@Test func hybridLayoutDecodesEveryPlatformControlFieldExactly() throws {
  // Window 0x66 with clamping, fan-control offset 12, target 100, activation
  // offset 9 and the whole-register lock.
  let target = try #require(X64TemperatureTarget(
    msr: 0x8964_0ce6, layout: .hybridPlatformControl))
  #expect(target.temperatureTargetCelsius == 100)
  #expect(target.targetOffset == 9)
  #expect(target.tccOffsetTimeWindow == 0x66)
  #expect(target.tccOffsetClamping == true)
  #expect(target.temperatureControlOffset == 12)
  #expect(target.locked)
  #expect(target.fanControlTargetCelsius == 88)

  let unlocked = try #require(X64TemperatureTarget(
    msr: 0x0064_0000, layout: .hybridPlatformControl))
  #expect(!unlocked.locked)
  #expect(unlocked.tccOffsetTimeWindow == 0)
  #expect(unlocked.tccOffsetClamping == false)
  #expect(unlocked.temperatureControlOffset == 0)
  #expect(unlocked.fanControlTargetCelsius == 100)

  // The hybrid layout implements the entire low word but no bit above it.
  #expect(X64TemperatureTarget(
    msr: UInt64(1) << 32 | 0x0064_0000, layout: .hybridPlatformControl) == nil)
  let hybridZero = try #require(X64TemperatureTarget(msr: 0, layout: .hybridPlatformControl))
  #expect(hybridZero.temperatureTargetCelsius == 0)
  #expect(!hybridZero.hasUsableTemperatureTarget)
}

@Test func temperatureTargetReadUsesOnlyAdmittedLayoutEvidence() {
  var noLayout = TemperatureTargetMachine(reset: [targetMSR: 0x0064_0000])
  #expect(x64ReadTemperatureTarget(layout: nil, registers: &noLayout) == nil)
  #expect(noLayout.reads.isEmpty)

  var machine = TemperatureTargetMachine(reset: [targetMSR: 0x2a64_0000])
  let target = x64ReadTemperatureTarget(layout: .targetOffset6, registers: &machine)
  #expect(target?.temperatureTargetCelsius == 100)
  #expect(target?.targetOffset == 42)
  #expect(machine.reads == [targetMSR])

  var wrongShape = TemperatureTargetMachine(reset: [targetMSR: 0x2a64_0000])
  #expect(x64ReadTemperatureTarget(layout: .activationOffset4, registers: &wrongShape) == nil)
  #expect(wrongShape.reads == [targetMSR])
}

@Test func platformInfoWritePermissionIsExactlyBit30() {
  #expect(!x64PlatformInfoPermitsTemperatureTargetOffsetWrites(0))
  #expect(x64PlatformInfoPermitsTemperatureTargetOffsetWrites(UInt64(1) << 30))
  #expect(!x64PlatformInfoPermitsTemperatureTargetOffsetWrites(UInt64(1) << 29))
  #expect(!x64PlatformInfoPermitsTemperatureTargetOffsetWrites(UInt64(1) << 31))
}

@Test func temperatureTargetOffsetWriteValidatesBeforeWriting() {
  var noField = TemperatureTargetMachine(reset: [targetMSR: 0x0064_0000])
  #expect(x64WriteTemperatureTargetOffset(
    3, layout: .targetOnly, platformInfoPermitsOffsetWrites: true,
    registers: &noField) == .unavailable)
  #expect(noField.reads.isEmpty)
  #expect(noField.writes.isEmpty)

  var tooWide = TemperatureTargetMachine(reset: [targetMSR: 0x0064_0000])
  #expect(x64WriteTemperatureTargetOffset(
    16, layout: .activationOffset4, platformInfoPermitsOffsetWrites: true,
    registers: &tooWide) == .unavailable)
  #expect(tooWide.reads.isEmpty)

  var noPermission = TemperatureTargetMachine(reset: [targetMSR: 0x0064_0000])
  #expect(x64WriteTemperatureTargetOffset(
    3, layout: .activationOffset4, platformInfoPermitsOffsetWrites: false,
    registers: &noPermission) == .unavailable)
  #expect(noPermission.reads.isEmpty)

  // The six-bit table does not make platform-info bit 30 a write condition.
  var sixBit = TemperatureTargetMachine(reset: [targetMSR: 0x0064_0000])
  #expect(x64WriteTemperatureTargetOffset(
    3, layout: .targetOffset6, platformInfoPermitsOffsetWrites: false,
    registers: &sixBit) == .written)
  #expect(sixBit.writes.last?.value == 0x0364_0000)
}

@Test func temperatureTargetOffsetWritePreservesEveryNeighboringBit() {
  let before = UInt64(0x8964_0ce6)
  var machine = TemperatureTargetMachine(reset: [targetMSR: before])
  #expect(x64WriteTemperatureTargetOffset(
    5, layout: .hybridPlatformControl, platformInfoPermitsOffsetWrites: true,
    registers: &machine) == .locked)
  #expect(machine.writes.isEmpty)

  let unlocked = before & ~(UInt64(1) << 31)
  var writable = TemperatureTargetMachine(reset: [targetMSR: unlocked])
  #expect(x64WriteTemperatureTargetOffset(
    5, layout: .hybridPlatformControl, platformInfoPermitsOffsetWrites: true,
    registers: &writable) == .written)
  #expect(writable.writes.count == 1)
  #expect(writable.writes[0].msr == targetMSR)
  #expect(writable.writes[0].value == 0x0564_0ce6)
  #expect(writable.values[targetMSR] == 0x0564_0ce6)

  #expect(x64WriteTemperatureTargetOffset(
    5, layout: .hybridPlatformControl, platformInfoPermitsOffsetWrites: true,
    registers: &writable) == .alreadyPresent)
  #expect(writable.writes.count == 1)

  var malformed = TemperatureTargetMachine(reset: [targetMSR: UInt64(1) << 40])
  #expect(x64WriteTemperatureTargetOffset(
    5, layout: .hybridPlatformControl, platformInfoPermitsOffsetWrites: true,
    registers: &malformed) == .malformed)
  #expect(malformed.writes.isEmpty)

  var deaf = TemperatureTargetMachine(
    reset: [targetMSR: unlocked], deaf: [targetMSR])
  #expect(x64WriteTemperatureTargetOffset(
    5, layout: .hybridPlatformControl, platformInfoPermitsOffsetWrites: true,
    registers: &deaf) == .publicationFailed)
  #expect(deaf.writes.count == 1)
}

@Test func hybridTimeWindowWriteIsExactAndLockAware() {
  var wrongLayout = TemperatureTargetMachine(reset: [targetMSR: 0x0064_0000])
  #expect(x64WriteHybridTCCOffsetTimeWindow(
    0x66, clamping: true, layout: .targetOffset6,
    registers: &wrongLayout) == .unavailable)
  #expect(wrongLayout.reads.isEmpty)

  var tooWide = TemperatureTargetMachine(reset: [targetMSR: 0x0064_0000])
  #expect(x64WriteHybridTCCOffsetTimeWindow(
    0x80, clamping: false, layout: .hybridPlatformControl,
    registers: &tooWide) == .unavailable)
  #expect(tooWide.reads.isEmpty)

  let before = UInt64(0x0964_0c00)
  var machine = TemperatureTargetMachine(reset: [targetMSR: before])
  #expect(x64WriteHybridTCCOffsetTimeWindow(
    0x66, clamping: true, layout: .hybridPlatformControl,
    registers: &machine) == .written)
  #expect(machine.writes.last?.value == 0x0964_0ce6)
  #expect(machine.values[targetMSR] == 0x0964_0ce6)

  #expect(x64WriteHybridTCCOffsetTimeWindow(
    0x66, clamping: true, layout: .hybridPlatformControl,
    registers: &machine) == .alreadyPresent)
  #expect(machine.writes.count == 1)

  var locked = TemperatureTargetMachine(reset: [targetMSR: before | (UInt64(1) << 31)])
  #expect(x64WriteHybridTCCOffsetTimeWindow(
    0x66, clamping: true, layout: .hybridPlatformControl,
    registers: &locked) == .locked)
  #expect(locked.writes.isEmpty)

  var malformed = TemperatureTargetMachine(reset: [targetMSR: UInt64(1) << 32])
  #expect(x64WriteHybridTCCOffsetTimeWindow(
    0x66, clamping: true, layout: .hybridPlatformControl,
    registers: &malformed) == .malformed)
  #expect(malformed.writes.isEmpty)

  var deaf = TemperatureTargetMachine(reset: [targetMSR: before], deaf: [targetMSR])
  #expect(x64WriteHybridTCCOffsetTimeWindow(
    0x66, clamping: true, layout: .hybridPlatformControl,
    registers: &deaf) == .publicationFailed)
}

@Test func hybridFanControlOffsetWritePreservesTheRestOfTheRegister() {
  var wrongLayout = TemperatureTargetMachine(reset: [targetMSR: 0x0064_0000])
  #expect(x64WriteHybridTemperatureControlOffset(
    12, layout: .activationOffset4, registers: &wrongLayout) == .unavailable)
  #expect(wrongLayout.reads.isEmpty)

  let before = UInt64(0x0964_0066)
  var machine = TemperatureTargetMachine(reset: [targetMSR: before])
  #expect(x64WriteHybridTemperatureControlOffset(
    12, layout: .hybridPlatformControl, registers: &machine) == .written)
  #expect(machine.writes.last?.value == 0x0964_0c66)
  #expect(machine.values[targetMSR] == 0x0964_0c66)

  #expect(x64WriteHybridTemperatureControlOffset(
    12, layout: .hybridPlatformControl, registers: &machine) == .alreadyPresent)
  #expect(machine.writes.count == 1)

  var locked = TemperatureTargetMachine(reset: [targetMSR: before | (UInt64(1) << 31)])
  #expect(x64WriteHybridTemperatureControlOffset(
    12, layout: .hybridPlatformControl, registers: &locked) == .locked)
  #expect(locked.writes.isEmpty)

  var malformed = TemperatureTargetMachine(reset: [targetMSR: UInt64(1) << 32])
  #expect(x64WriteHybridTemperatureControlOffset(
    12, layout: .hybridPlatformControl, registers: &malformed) == .malformed)
  #expect(malformed.writes.isEmpty)

  var deaf = TemperatureTargetMachine(reset: [targetMSR: before], deaf: [targetMSR])
  #expect(x64WriteHybridTemperatureControlOffset(
    12, layout: .hybridPlatformControl, registers: &deaf) == .publicationFailed)
}

@Test func digitalTemperatureConversionUsesDownwardArchitecturalEncoding() throws {
  #expect(x64DigitalTemperatureCelsius(activationCelsius: 100, digitalEncoding: 0) == 100)
  #expect(x64DigitalTemperatureCelsius(activationCelsius: 100, digitalEncoding: 1) == 99)
  #expect(x64DigitalTemperatureCelsius(activationCelsius: 100, digitalEncoding: 127) == -27)
  #expect(x64DigitalTemperatureCelsius(activationCelsius: 100, digitalEncoding: 128) == nil)
  #expect(x64ThermalThresholdCelsius(activationCelsius: 90, thresholdEncoding: 15) == 75)

  let validCore = try #require(X64CoreThermalStatus(msr: 0x800a_0000))
  #expect(x64CoreTemperatureCelsius(activationCelsius: 100, status: validCore) == 90)
  let invalidCore = try #require(X64CoreThermalStatus(msr: 0x000a_0000))
  #expect(x64CoreTemperatureCelsius(activationCelsius: 100, status: invalidCore) == nil)

  // Package status has no readout-valid bit; bit 31 is reserved and the
  // well-formed sample's digital readout is always usable.
  let package = try #require(X64PackageThermalStatus(msr: 0x000a_0000))
  #expect(x64PackageTemperatureCelsius(activationCelsius: 100, status: package) == 90)
}

@Test func digitalTemperatureOrderingFollowsHotnessRatherThanNumericOrder() {
  #expect(x64CompareDigitalTemperatures(0, 1) == .hotter)
  #expect(x64CompareDigitalTemperatures(8, 8) == .same)
  #expect(x64CompareDigitalTemperatures(20, 7) == .cooler)
  #expect(x64CompareDigitalTemperatures(0x80, 0) == nil)
  #expect(x64CompareDigitalTemperatures(0, 0x80) == nil)

  // A lower live encoding is a higher temperature. Live 7 has reached a
  // threshold encoded as 8, while live 9 remains cooler than that threshold.
  #expect(x64DigitalTemperatureReached(liveEncoding: 7, thresholdEncoding: 8) == true)
  #expect(x64DigitalTemperatureReached(liveEncoding: 8, thresholdEncoding: 8) == true)
  #expect(x64DigitalTemperatureReached(liveEncoding: 9, thresholdEncoding: 8) == false)
  #expect(x64DigitalTemperatureReached(liveEncoding: 0x80, thresholdEncoding: 8) == nil)
}
