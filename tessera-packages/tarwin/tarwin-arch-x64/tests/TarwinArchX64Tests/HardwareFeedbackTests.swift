import TarwinArchX64
import Testing

/// CPU/package MSR model for the hardware-feedback tests. `deaf` registers
/// retain their prior value so exact readback proof must fail there.
private struct FeedbackMachine: X64HardwareFeedbackRegisters {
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
    if number == X64HardwareFeedbackMSR.packageThermalStatus {
      let sticky = UInt64(0x0600_0aaa)
      let before = values[number] ?? 0
      values[number] = (before & ~sticky) | ((before & value) & sticky)
    } else {
      values[number] = value
    }
  }
}

private let absentFeedbackFeatures = X64HardwareFeedbackFeatures(
  hardwareFeedbackInterface: false, threadDirector: false)
private let hfiFeatures = X64HardwareFeedbackFeatures(
  hardwareFeedbackInterface: true, threadDirector: false)
private let threadDirectorFeatures = X64HardwareFeedbackFeatures(
  hardwareFeedbackInterface: false, threadDirector: true)
private let hfiAndThreadDirectorFeatures = X64HardwareFeedbackFeatures(
  hardwareFeedbackInterface: true, threadDirector: true)
private let hfiThermalFeatures = X64ThermalInterruptFeatures(
  digitalThermalSensor: true,
  packageThermalManagement: true,
  powerLimitNotification: true,
  hardwareFeedbackInterface: true,
  thermalThresholdCount: 2)

@Test func hardwareFeedbackFeaturesDecodeExactlyAndIntersectMachineWide() {
  let both = X64HardwareFeedbackFeatures(leaf6EAX: 1 << 19 | 1 << 23)
  #expect(both.hardwareFeedbackInterface)
  #expect(both.threadDirector)
  #expect(!X64HardwareFeedbackFeatures(leaf6EAX: 1 << 19).threadDirector)
  #expect(!X64HardwareFeedbackFeatures(leaf6EAX: 1 << 23).hardwareFeedbackInterface)
  #expect(!X64HardwareFeedbackFeatures(leaf6EAX: 0).hardwareFeedbackInterface)

  let hfiOnly = X64HardwareFeedbackFeatures(
    hardwareFeedbackInterface: true, threadDirector: false)
  let threadOnly = X64HardwareFeedbackFeatures(
    hardwareFeedbackInterface: false, threadDirector: true)
  #expect(both.machineWide(with: hfiOnly) == hfiOnly)
  #expect(both.machineWide(with: threadOnly) == threadOnly)
  #expect(hfiOnly.machineWide(with: threadOnly) == absentFeedbackFeatures)
}

@Test func hardwareFeedbackTableGeometryUsesExactCpuidShape() throws {
  func leaf(
    capabilities: UInt32, encodedPages: UInt32 = 0, row: UInt32 = 0, extra: UInt32 = 0
  ) -> UInt32 {
    capabilities | encodedPages << 8 | row << 16 | extra
  }

  let hfi = try #require(
    X64HardwareFeedbackTableGeometry(leaf6EDX: leaf(capabilities: 3)))
  #expect(hfi.performance)
  #expect(hfi.energyEfficiency)
  #expect(hfi.classCount == 1)
  #expect(hfi.capabilityCount == 2)
  #expect(hfi.classCapabilityBytes == 2)
  #expect(hfi.tablePages == 1)
  #expect(hfi.tableBytes == 4_096)
  #expect(hfi.headerBytes == 8)
  #expect(hfi.rowStride == 8)
  #expect(hfi.timestampOffset == 0)
  #expect(hfi.headerOffset == 8)
  #expect(hfi.dataOffset == 16)
  #expect(hfi.column(of: .performance) == 0)
  #expect(hfi.column(of: .energyEfficiency) == 1)
  #expect(hfi.headerOffset(of: .performance) == 8)
  #expect(hfi.headerOffset(of: .energyEfficiency) == 9)
  #expect(hfi.rowOffset(of: .performance) == 16)
  #expect(hfi.rowOffset(of: .energyEfficiency) == 17)

  let both = try #require(
    X64HardwareFeedbackTableGeometry(leaf6EDX: leaf(capabilities: 3, encodedPages: 1, row: 10)))
  #expect(both.tablePages == 2)
  #expect(both.tableBytes == 8_192)
  #expect(both.headerBytes == 8)
  #expect(both.rowStride == 8)
  #expect(both.headerOffset(of: .energyEfficiency) == 9)
  #expect(both.rowOffset(of: .performance) == 96)
  #expect(both.rowOffset(of: .energyEfficiency) == 97)

  // Five Thread Director classes make the class/capability array ten bytes.
  // Architecture rounds it to sixteen in both the global header and each row;
  // class two starts four bytes into that unrounded ten-byte array.
  let multiClass = try #require(
    X64HardwareFeedbackTableGeometry(
      leaf6EDX: leaf(capabilities: 3, row: 3), leaf6ECX: 5 << 8, threadDirector: true))
  #expect(multiClass.classCount == 5)
  #expect(multiClass.classCapabilityBytes == 10)
  #expect(multiClass.headerBytes == 16)
  #expect(multiClass.dataOffset == 24)
  #expect(multiClass.rowStride == 16)
  #expect(multiClass.headerOffset(of: .performance, inClass: 2) == 12)
  #expect(multiClass.headerOffset(of: .energyEfficiency, inClass: 2) == 13)
  #expect(multiClass.rowOffset(of: .performance, inClass: 2) == 76)
  #expect(multiClass.rowOffset(of: .energyEfficiency, inClass: 2) == 77)
  #expect(multiClass.rowOffset(of: .performance, inClass: 5) == nil)
  #expect(multiClass.headerOffset(of: .performance, inClass: 5) == nil)

  // One HFI page leaves 4,080 row bytes after the timestamp and rounded
  // header: 510 complete eight-byte rows, numbered zero through 509.
  #expect(X64HardwareFeedbackTableGeometry(leaf6EDX: leaf(capabilities: 3, row: 509)) != nil)
  #expect(X64HardwareFeedbackTableGeometry(leaf6EDX: leaf(capabilities: 3, row: 510)) == nil)
  #expect(
    X64HardwareFeedbackTableGeometry(
      leaf6EDX: leaf(capabilities: 3, row: 253), leaf6ECX: 5 << 8, threadDirector: true) != nil)
  #expect(
    X64HardwareFeedbackTableGeometry(
      leaf6EDX: leaf(capabilities: 3, row: 254), leaf6ECX: 5 << 8, threadDirector: true) == nil)
  #expect(
    X64HardwareFeedbackTableGeometry(
      leaf6EDX: leaf(capabilities: 3), leaf6ECX: 0, threadDirector: true) == nil)
  // EDX bits zero and one always enumerate together; either one alone is not
  // architectural HFI evidence.
  #expect(X64HardwareFeedbackTableGeometry(leaf6EDX: leaf(capabilities: 1)) == nil)
  #expect(X64HardwareFeedbackTableGeometry(leaf6EDX: leaf(capabilities: 2)) == nil)
  #expect(X64HardwareFeedbackTableGeometry(leaf6EDX: leaf(capabilities: 0)) == nil)
  #expect(X64HardwareFeedbackTableGeometry(leaf6EDX: leaf(capabilities: 4)) == nil)
  #expect(X64HardwareFeedbackTableGeometry(leaf6EDX: leaf(capabilities: 3, extra: 1 << 12)) == nil)
}

@Test func hardwareFeedbackTablePointerEncodesAndRejectsExactly() throws {
  let valid = try #require(
    X64HardwareFeedbackTablePointer(valid: true, physicalAddress: 0x1234_5000))
  #expect(valid.encoded == 0x1234_5001)
  #expect(X64HardwareFeedbackTablePointer(msr: 0x1234_5001) == valid)
  let invalid = try #require(
    X64HardwareFeedbackTablePointer(valid: false, physicalAddress: 0x1234_5000))
  #expect(invalid.encoded == 0x1234_5000)
  #expect(X64HardwareFeedbackTablePointer(msr: 0x1234_5000) == invalid)
  #expect(X64HardwareFeedbackTablePointer(valid: true, physicalAddress: 0x1234_5001) == nil)
  #expect(X64HardwareFeedbackTablePointer(msr: 0x1234_5002) == nil)
  #expect(X64HardwareFeedbackTablePointer(msr: 0x1234_5801) == nil)
}

@Test func hardwareFeedbackTablePublicationIsOrderedAndExactlyProven() throws {
  let pointer = try #require(
    X64HardwareFeedbackTablePointer(valid: true, physicalAddress: 0x2000_0000))

  var unavailable = FeedbackMachine()
  #expect(
    x64WriteHardwareFeedbackTablePointer(
      pointer, features: absentFeedbackFeatures, registers: &unavailable) == .unavailable)
  #expect(unavailable.reads.isEmpty)
  #expect(unavailable.writes.isEmpty)

  var enabled = FeedbackMachine(reset: [
    X64HardwareFeedbackMSR.hardwareFeedbackConfiguration: 1
  ])
  #expect(
    x64WriteHardwareFeedbackTablePointer(
      pointer, features: hfiFeatures, registers: &enabled) == .writerNotDisabled)
  #expect(enabled.writes.isEmpty)

  var malformedConfiguration = FeedbackMachine(reset: [
    X64HardwareFeedbackMSR.hardwareFeedbackConfiguration: 2
  ])
  #expect(
    x64WriteHardwareFeedbackTablePointer(
      pointer, features: hfiFeatures, registers: &malformedConfiguration) == .writerNotDisabled)
  #expect(malformedConfiguration.writes.isEmpty)

  var machine = FeedbackMachine()
  #expect(
    x64WriteHardwareFeedbackTablePointer(
      pointer, features: hfiFeatures, registers: &machine) == .written)
  #expect(machine.values[X64HardwareFeedbackMSR.hardwareFeedbackPointer] == 0x2000_0001)
  #expect(x64ReadHardwareFeedbackTablePointer(features: hfiFeatures, registers: &machine) == pointer)

  var deaf = FeedbackMachine(deaf: [X64HardwareFeedbackMSR.hardwareFeedbackPointer])
  #expect(
    x64WriteHardwareFeedbackTablePointer(
      pointer, features: hfiFeatures, registers: &deaf) == .publicationFailed)
}

@Test func hardwareFeedbackWriterRequiresValidTableAndPublishesExactly() {
  #expect(X64HardwareFeedbackWriterControl.disabled.encoded == 0)
  #expect(X64HardwareFeedbackWriterControl.hardwareFeedback.encoded == 1)
  #expect(X64HardwareFeedbackWriterControl.hardwareFeedbackAndThreadDirector.encoded == 3)
  #expect(X64HardwareFeedbackWriterControl(msr: 0) == .disabled)
  #expect(X64HardwareFeedbackWriterControl(msr: 1) == .hardwareFeedback)
  #expect(X64HardwareFeedbackWriterControl(msr: 3) == .hardwareFeedbackAndThreadDirector)
  #expect(X64HardwareFeedbackWriterControl(msr: 2) == nil)
  #expect(X64HardwareFeedbackWriterControl(msr: 4) == nil)
  #expect(
    X64HardwareFeedbackWriterControl(hardwareFeedbackInterface: false, threadDirector: true) == nil)
  #expect(
    X64HardwareFeedbackWriterControl(hardwareFeedbackInterface: true, threadDirector: true)
      == .hardwareFeedbackAndThreadDirector)

  var machine = FeedbackMachine()
  #expect(
    x64WriteHardwareFeedbackWriter(
      .hardwareFeedback, features: absentFeedbackFeatures, registers: &machine) == .unavailable)
  #expect(machine.reads.isEmpty)
  #expect(
    x64WriteHardwareFeedbackWriter(
      .hardwareFeedback, features: hfiFeatures, registers: &machine) == .tableUnavailable)
  #expect(machine.writes.isEmpty)

  machine.values[X64HardwareFeedbackMSR.hardwareFeedbackPointer] = 0x4000_0001
  #expect(
    x64WriteHardwareFeedbackWriter(
      .hardwareFeedback, features: hfiFeatures, registers: &machine) == .written)
  #expect(machine.values[X64HardwareFeedbackMSR.hardwareFeedbackConfiguration] == 1)
  #expect(
    x64ReadHardwareFeedbackWriter(features: hfiFeatures, registers: &machine)
      == .hardwareFeedback)
  #expect(
    x64WriteHardwareFeedbackWriter(
      .disabled, features: hfiFeatures, registers: &machine) == .written)
  #expect(machine.values[X64HardwareFeedbackMSR.hardwareFeedbackConfiguration] == 0)
  #expect(x64ReadHardwareFeedbackWriter(features: hfiFeatures, registers: &machine) == .disabled)

  #expect(
    x64WriteHardwareFeedbackWriter(
      .hardwareFeedbackAndThreadDirector, features: hfiFeatures, registers: &machine)
      == .unavailable)
  #expect(
    x64WriteHardwareFeedbackWriter(
      .hardwareFeedbackAndThreadDirector, features: hfiAndThreadDirectorFeatures,
      registers: &machine) == .written)
  #expect(machine.values[X64HardwareFeedbackMSR.hardwareFeedbackConfiguration] == 3)
  #expect(
    x64ReadHardwareFeedbackWriter(features: hfiFeatures, registers: &machine)
      == .hardwareFeedbackAndThreadDirector)

  machine.values[X64HardwareFeedbackMSR.hardwareFeedbackConfiguration] = 2
  #expect(x64ReadHardwareFeedbackWriter(features: hfiFeatures, registers: &machine) == nil)
  machine.values[X64HardwareFeedbackMSR.hardwareFeedbackConfiguration] = 4
  #expect(x64ReadHardwareFeedbackWriter(features: hfiFeatures, registers: &machine) == nil)
  #expect(x64ReadHardwareFeedbackWriter(features: absentFeedbackFeatures, registers: &machine) == nil)

  var deaf = FeedbackMachine(
    reset: [X64HardwareFeedbackMSR.hardwareFeedbackPointer: 0x4000_0001],
    deaf: [X64HardwareFeedbackMSR.hardwareFeedbackConfiguration])
  #expect(
    x64WriteHardwareFeedbackWriter(
      .hardwareFeedback, features: hfiFeatures, registers: &deaf) == .publicationFailed)
}

@Test func hardwareFeedbackDrainUsesBoundedPackageAcknowledgement() {
  var machine = FeedbackMachine()
  #expect(
    x64DrainHardwareFeedbackUpdates(
      features: absentFeedbackFeatures, pollLimit: 4, registers: &machine) == .unavailable)
  #expect(machine.reads.isEmpty)

  #expect(
    x64DrainHardwareFeedbackUpdates(
      features: hfiFeatures, pollLimit: 4, registers: &machine) == .inactive)
  #expect(!machine.reads.contains(X64HardwareFeedbackMSR.packageThermalStatus))

  machine.values[X64HardwareFeedbackMSR.hardwareFeedbackPointer] = 1
  machine.values[X64HardwareFeedbackMSR.packageThermalStatus] = UInt64(1) << 26
  #expect(
    x64DrainHardwareFeedbackUpdates(
      features: hfiFeatures, pollLimit: 4, registers: &machine) == .drained)

  machine.values[X64HardwareFeedbackMSR.packageThermalStatus] = 0
  #expect(
    x64DrainHardwareFeedbackUpdates(
      features: hfiFeatures, pollLimit: 2, registers: &machine) == .notDrained)
  let thermalReads = machine.reads.filter { $0 == X64HardwareFeedbackMSR.packageThermalStatus }
  #expect(thermalReads.count == 3)

  var enabledOnly = FeedbackMachine(reset: [
    X64HardwareFeedbackMSR.hardwareFeedbackConfiguration: 1,
    X64HardwareFeedbackMSR.hardwareFeedbackPointer: 1,
    X64HardwareFeedbackMSR.packageThermalStatus: UInt64(1) << 26,
  ])
  #expect(
    x64DrainHardwareFeedbackUpdates(
      features: hfiFeatures, pollLimit: 1, registers: &enabledOnly) == .writerNotDisabled)
}

@Test func hardwareFeedbackUpdateConsumptionClearsOnlyTheArchitecturalHfiBit() {
  var machine = FeedbackMachine(reset: [
    X64HardwareFeedbackMSR.packageThermalStatus: (UInt64(1) << 26) | 0x55
  ])
  #expect(x64ReadHardwareFeedbackUpdatePending(features: absentFeedbackFeatures, registers: &machine) == nil)
  #expect(machine.reads.isEmpty)
  #expect(
    x64ClearHardwareFeedbackUpdatePending(
      features: absentFeedbackFeatures, thermalFeatures: hfiThermalFeatures, registers: &machine)
      == .unavailable)
  #expect(machine.writes.isEmpty)

  #expect(x64ReadHardwareFeedbackUpdatePending(features: hfiFeatures, registers: &machine) == true)
  #expect(
    x64ClearHardwareFeedbackUpdatePending(
      features: hfiFeatures, thermalFeatures: hfiThermalFeatures, registers: &machine) == .cleared)
  #expect(machine.values[X64HardwareFeedbackMSR.packageThermalStatus] == 0x55)
  #expect(machine.writes.count == 1)
  #expect(machine.writes[0].value == 0xaaa)
  #expect(x64ReadHardwareFeedbackUpdatePending(features: hfiFeatures, registers: &machine) == false)
  #expect(
    x64ClearHardwareFeedbackUpdatePending(
      features: hfiFeatures, thermalFeatures: hfiThermalFeatures, registers: &machine)
      == .alreadyClear)
  #expect(machine.writes.count == 1)

  let hfiOnlyThermalFeatures = X64ThermalInterruptFeatures(
    digitalThermalSensor: false,
    packageThermalManagement: false,
    hardwareFeedbackInterface: true,
    thermalThresholdCount: 0)
  var hfiOnly = FeedbackMachine(reset: [
    X64HardwareFeedbackMSR.packageThermalStatus: UInt64(1) << 26
  ])
  #expect(
    x64ClearHardwareFeedbackUpdatePending(
      features: hfiFeatures, thermalFeatures: hfiOnlyThermalFeatures, registers: &hfiOnly)
      == .cleared)
  #expect(hfiOnly.writes.last?.value == 0)
  #expect(hfiOnly.values[X64HardwareFeedbackMSR.packageThermalStatus] == 0)

  var unimplementedPackageEvidence = FeedbackMachine(reset: [
    X64HardwareFeedbackMSR.packageThermalStatus: (UInt64(1) << 26) | 1
  ])
  #expect(
    x64ClearHardwareFeedbackUpdatePending(
      features: hfiFeatures,
      thermalFeatures: hfiOnlyThermalFeatures,
      registers: &unimplementedPackageEvidence) == .malformed)
  #expect(unimplementedPackageEvidence.writes.isEmpty)

  var deaf = FeedbackMachine(
    reset: [X64HardwareFeedbackMSR.packageThermalStatus: UInt64(1) << 26],
    deaf: [X64HardwareFeedbackMSR.packageThermalStatus])
  #expect(
    x64ClearHardwareFeedbackUpdatePending(
      features: hfiFeatures, thermalFeatures: hfiThermalFeatures, registers: &deaf)
      == .publicationFailed)
}

@Test func hardwareFeedbackTableRemovalIsOrderedAndExact() {
  var enabled = FeedbackMachine(reset: [
    X64HardwareFeedbackMSR.hardwareFeedbackConfiguration: 1,
    X64HardwareFeedbackMSR.hardwareFeedbackPointer: 0x1001,
  ])
  #expect(
    x64ClearHardwareFeedbackTablePointer(features: hfiFeatures, registers: &enabled)
      == .writerNotDisabled)
  #expect(enabled.writes.isEmpty)

  var machine = FeedbackMachine(reset: [
    X64HardwareFeedbackMSR.hardwareFeedbackPointer: 0x1001
  ])
  #expect(
    x64ClearHardwareFeedbackTablePointer(features: hfiFeatures, registers: &machine) == .cleared)
  #expect(machine.values[X64HardwareFeedbackMSR.hardwareFeedbackPointer] == 0)
  #expect(machine.writes.last?.msr == X64HardwareFeedbackMSR.hardwareFeedbackPointer)
  #expect(machine.writes.last?.value == 0)

  var malformedConfiguration = FeedbackMachine(reset: [
    X64HardwareFeedbackMSR.hardwareFeedbackConfiguration: 2
  ])
  #expect(
    x64ClearHardwareFeedbackTablePointer(
      features: hfiFeatures, registers: &malformedConfiguration) == .writerNotDisabled)

  var deaf = FeedbackMachine(
    reset: [X64HardwareFeedbackMSR.hardwareFeedbackPointer: 0x1001],
    deaf: [X64HardwareFeedbackMSR.hardwareFeedbackPointer])
  #expect(
    x64ClearHardwareFeedbackTablePointer(features: hfiFeatures, registers: &deaf)
      == .publicationFailed)
  #expect(
    x64ClearHardwareFeedbackTablePointer(features: absentFeedbackFeatures, registers: &deaf)
      == .unavailable)
}

@Test func threadDirectorControlPublishesExactZeroOrOne() {
  var machine = FeedbackMachine()
  #expect(
    x64WriteThreadDirectorControl(
      enabled: true, features: absentFeedbackFeatures, registers: &machine) == .unavailable)
  #expect(machine.writes.isEmpty)
  #expect(
    x64WriteThreadDirectorControl(
      enabled: true, features: hfiFeatures, registers: &machine) == .unavailable)
  #expect(machine.writes.isEmpty)

  #expect(
    x64WriteThreadDirectorControl(
      enabled: true, features: threadDirectorFeatures, registers: &machine) == .written)
  #expect(machine.values[X64HardwareFeedbackMSR.threadDirectorConfiguration] == 1)
  #expect(
    x64WriteThreadDirectorControl(
      enabled: false, features: threadDirectorFeatures, registers: &machine) == .written)
  #expect(machine.values[X64HardwareFeedbackMSR.threadDirectorConfiguration] == 0)

  var deaf = FeedbackMachine(deaf: [X64HardwareFeedbackMSR.threadDirectorConfiguration])
  #expect(
    x64WriteThreadDirectorControl(
      enabled: true, features: threadDirectorFeatures, registers: &deaf) == .publicationFailed)
}

@Test func threadDirectorRuntimeFeedbackDecodesValidityAndClassExactly() {
  #expect(X64ThreadDirectorFeedback(msr: 0) == X64ThreadDirectorFeedback(valid: false, classID: 0))
  #expect(
    X64ThreadDirectorFeedback(msr: UInt64(1) << 63 | 0x2a)
      == X64ThreadDirectorFeedback(valid: true, classID: 0x2a))
  #expect(X64ThreadDirectorFeedback(msr: 0x100) == nil)
  #expect(X64ThreadDirectorFeedback(msr: UInt64(1) << 62) == nil)

  var machine = FeedbackMachine(reset: [
    X64HardwareFeedbackMSR.threadFeedbackCharacteristics: UInt64(1) << 63 | 7
  ])
  #expect(x64ReadThreadDirectorFeedback(features: absentFeedbackFeatures, registers: &machine) == nil)
  #expect(machine.reads.isEmpty)
  #expect(x64ReadThreadDirectorFeedback(features: hfiFeatures, registers: &machine) == nil)
  #expect(machine.reads.isEmpty)
  #expect(
    x64ReadThreadDirectorFeedback(features: threadDirectorFeatures, registers: &machine)
      == X64ThreadDirectorFeedback(valid: true, classID: 7))

  machine.values[X64HardwareFeedbackMSR.threadFeedbackCharacteristics] = 0x100
  #expect(x64ReadThreadDirectorFeedback(features: threadDirectorFeatures, registers: &machine) == nil)
}
