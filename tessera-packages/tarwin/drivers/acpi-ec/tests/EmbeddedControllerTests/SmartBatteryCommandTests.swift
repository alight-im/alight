import EmbeddedController
import EmbeddedControllerSimulation
import TarwinDeviceKit
import XCTest

/// Typed Smart Battery commands against the same host register model the
/// raw SMBus tests use. These tests check command numbers, byte order,
/// decoding and error preservation, not merely that some bytes moved.
final class SmartBatteryCommandTests: XCTestCase {
  private struct Machine {
    var bench: Bench
    let bus: EmbeddedControllerSMBus
  }

  private func machine() async throws -> Machine {
    let bench = Bench()
    try await bench.start()
    bench.model.attachSMBusHost(offset: 0x20, query: 0x30)
    let bus = EmbeddedControllerSMBus(
      endpoint: try bench.endpoint, clock: bench.model, offset: 0x20, query: 0x30)
    return Machine(bench: bench, bus: bus)
  }

  private func install(
    _ device: SimulatedSMBusDevice, address: SmartBatteryAddress, machine: Machine
  ) {
    machine.bench.model.setSMBusDevice(device, address: address.rawValue, host: 0x20)
  }

  func testBatteryWordCommandsUseExactCommandsOrderAndDecoding() async throws {
    let machine = try await machine()
    var device = SimulatedSMBusDevice()
    device.words[SmartBatteryCommand.batteryMode] = 0x8283
    device.words[SmartBatteryCommand.temperature] = 0x0ba2
    device.words[SmartBatteryCommand.current] = 0xff38
    device.words[SmartBatteryCommand.specificationInfo] = 0x2131
    device.words[SmartBatteryCommand.manufactureDate] = 0x4aad
    device.words[SmartBatteryCommand.batteryStatus] = 0x88f7
    device.words[SmartBatteryCommand.remainingCapacity] = 2345
    install(device, address: .battery, machine: machine)
    let battery = SmartBatterySMBusClient(bus: machine.bus, address: .battery)

    let mode = try battery.batteryMode().get()
    XCTAssertTrue(mode.internalChargeController)
    XCTAssertTrue(mode.primaryBatterySupport)
    XCTAssertTrue(mode.conditionCycle)
    XCTAssertTrue(mode.capacityInPowerUnits)
    XCTAssertFalse(mode.charger)
    XCTAssertEqual(try battery.temperature().get(), 0x0ba2)
    XCTAssertEqual(try battery.current().get(), -200)
    XCTAssertEqual(try battery.remainingCapacity().get(), 2345)

    let specification = try battery.specificationInfo().get()
    XCTAssertEqual(specification.revision, 1)
    XCTAssertEqual(specification.version, 3)
    XCTAssertEqual(specification.voltageScaleExponent, 1)
    XCTAssertEqual(specification.currentScaleExponent, 2)

    let date = try battery.manufactureDate().get()
    XCTAssertEqual(date.day, 13)
    XCTAssertEqual(date.month, 5)
    XCTAssertEqual(date.year, 2017)

    let status = try battery.batteryStatus().get()
    XCTAssertEqual(status.error, .unknownError)
    XCTAssertTrue(status.fullyDischarged)
    XCTAssertTrue(status.fullyCharged)
    XCTAssertTrue(status.discharging)
    XCTAssertTrue(status.initialized)
    XCTAssertTrue(status.terminateDischarge)
    XCTAssertTrue(status.overCharged)
    XCTAssertFalse(status.remainingCapacityAlarm)
    XCTAssertEqual(machine.bench.model.findings, [])
  }

  func testBatteryWritesAndBlocksPreserveSmartBatteryShapes() async throws {
    let machine = try await machine()
    var device = SimulatedSMBusDevice()
    device.blocks[SmartBatteryCommand.manufacturerName] = Array("SBS".utf8) + [0, 0]
    device.blocks[SmartBatteryCommand.deviceName] = Array("pack".utf8)
    device.blocks[SmartBatteryCommand.deviceChemistry] = Array("LION".utf8)
    device.blocks[SmartBatteryCommand.manufacturerData] = [1, 2, 3, 4]
    install(device, address: .battery, machine: machine)
    let battery = SmartBatterySMBusClient(bus: machine.bus, address: .battery)

    XCTAssertEqual(try battery.manufacturerNameBytes().get(), Array("SBS".utf8) + [0, 0])
    XCTAssertEqual(try battery.deviceNameBytes().get(), Array("pack".utf8))
    XCTAssertEqual(try battery.deviceChemistryBytes().get(), Array("LION".utf8))
    XCTAssertEqual(try battery.manufacturerData().get(), [1, 2, 3, 4])

    try battery.writeRemainingCapacityAlarm(0x1234).get()
    try battery.writeAtRate(-300).get()
    try battery.writeBatteryMode(SmartBatteryMode(rawValue: 0x8000)).get()
    let written = machine.bench.model.smbusDevice(address: 0x0b, host: 0x20)
    XCTAssertEqual(written?.words[SmartBatteryCommand.remainingCapacityAlarm], 0x1234)
    XCTAssertEqual(written?.words[SmartBatteryCommand.atRate], UInt16(bitPattern: Int16(-300)))
    XCTAssertEqual(written?.words[SmartBatteryCommand.batteryMode], 0x8000)
    XCTAssertEqual(machine.bench.model.findings, [])
  }

  func testChargerCommandsExposeExactControlAndStatusEvidence() async throws {
    let machine = try await machine()
    var device = SimulatedSMBusDevice()
    device.words[SmartBatteryChargerCommand.chargerSpecificationInfo] = 0x0013
    device.words[SmartBatteryChargerCommand.chargerStatus] = 0xe010
    device.words[SmartBatteryChargerCommand.selectorState] = 0x2105
    device.words[SmartBatteryChargerCommand.selectorPresets] = 0x0105
    device.words[SmartBatteryChargerCommand.selectorInformation] = 0x0113
    install(device, address: .charger, machine: machine)
    let charger = SmartBatterySMBusClient(bus: machine.bus, address: .charger)

    let specification = try charger.chargerSpecificationInfo().get()
    XCTAssertEqual(specification.specification, 3)
    XCTAssertTrue(specification.selectorSupport)
    XCTAssertTrue(specification.declaresPacketErrorChecking)
    XCTAssertEqual(specification.reservedBits, 0)
    let status = try charger.chargerStatus().get()
    XCTAssertTrue(status.level2Charging)
    XCTAssertTrue(status.powerFail)
    XCTAssertTrue(status.batteryPresent)
    XCTAssertTrue(status.acPowerPresent)

    let selectorState = try charger.chargerSelectorState().get()
    XCTAssertEqual(selectorState.batteryPresenceMask, 0x05)
    XCTAssertEqual(selectorState.chargingBatteryMask, 0)
    XCTAssertEqual(selectorState.poweringBatteryMask, 1)
    XCTAssertEqual(selectorState.selectedBatteryMask, 2)
    let presets = try charger.chargerSelectorPresets().get()
    XCTAssertEqual(presets.useNextBatteryMask, 1)
    XCTAssertEqual(presets.okToUseBatteryMask, 5)
    let selectorInformation = try charger.chargerSelectorInformation().get()
    XCTAssertEqual(selectorInformation.supportedBatteryMask, 3)
    XCTAssertEqual(selectorInformation.revisionCode, 1)
    XCTAssertTrue(selectorInformation.chargingIndicator)

    try charger.writeChargerMode(SmartBatteryChargerMode(rawValue: 0x000f)).get()
    try charger.writeChargerChargingCurrent(1800).get()
    try charger.writeChargerChargingVoltage(13_050).get()
    try charger.writeChargerAlarmWarning(800).get()
    try charger.writeChargerSelectorPresets(SmartBatterySelectorPresets(rawValue: 0x020f)).get()
    let written = machine.bench.model.smbusDevice(address: 0x09, host: 0x20)
    XCTAssertEqual(written?.words[SmartBatteryChargerCommand.chargerMode], 0x000f)
    XCTAssertEqual(written?.words[SmartBatteryChargerCommand.chargingCurrent], 1800)
    XCTAssertEqual(written?.words[SmartBatteryChargerCommand.chargingVoltage], 13_050)
    XCTAssertEqual(written?.words[SmartBatteryChargerCommand.alarmWarning], 800)
    XCTAssertEqual(written?.words[SmartBatteryChargerCommand.selectorPresets], 0x020f)

    func writtenSelectorState() -> UInt16? {
      machine.bench.model.smbusDevice(address: 0x09, host: 0x20)?.words[
        SmartBatteryChargerCommand.selectorState]
    }
    try charger.selectChargerSelectorBatteryForCommunication(slot: 1).get()
    XCTAssertEqual(writtenSelectorState(), 0x1fff)
    try charger.deselectChargerSelectorBatteryForCommunication().get()
    XCTAssertEqual(writtenSelectorState(), 0x0fff)
    try charger.selectChargerSelectorBatteryForPower(slot: 3).get()
    XCTAssertEqual(writtenSelectorState(), 0x44ff)
    try charger.selectChargerSelectorACPower().get()
    XCTAssertEqual(writtenSelectorState(), 0xf0ff)
    try charger.selectChargerSelectorChargingBattery(slot: 4).get()
    XCTAssertEqual(writtenSelectorState(), 0xff8f)
    try charger.selectChargerSelectorChargingBattery(slot: nil).get()
    XCTAssertEqual(writtenSelectorState(), 0xff0f)
    XCTAssertEqual(machine.bench.model.findings, [])
  }

  func testManagerCommandsReadAndWriteExactStateWords() async throws {
    let machine = try await machine()
    var device = SimulatedSMBusDevice()
    device.words[SmartBatteryManagerCommand.information] = 0x928b
    device.words[SmartBatteryManagerCommand.stateContinuation] = 0x0f57
    device.words[SmartBatteryManagerCommand.state] = 0x3125
    install(device, address: .systemManagerOrSelector, machine: machine)
    let manager = SmartBatterySMBusClient(bus: machine.bus, address: .systemManagerOrSelector)

    let information = try manager.systemManagerInformation().get()
    XCTAssertEqual(information.supportedBatteryMask, 0x0b)
    XCTAssertEqual(information.revisionCode, 8)
    XCTAssertEqual(information.voltageScaleExponent, 2)
    XCTAssertEqual(information.currentScaleExponent, 9)
    XCTAssertFalse(information.declaresPacketErrorChecking)

    let continuation = try manager.systemManagerStateContinuation().get()
    XCTAssertTrue(continuation.acPowerPresent)
    XCTAssertTrue(continuation.powerNotGood)
    XCTAssertTrue(continuation.calibrationRequestSupported)
    XCTAssertTrue(continuation.chargingInhibited)
    XCTAssertFalse(continuation.chargerPowerOnResetBit)
    XCTAssertTrue(continuation.calibrationActive)
    XCTAssertEqual(continuation.calibrationBatteryMask, 0x0f)
    XCTAssertEqual(continuation.reservedBits, 0)

    let commonInformation = try manager.managerInformation().get()
    XCTAssertEqual(commonInformation.supportedBatteryMask, 0x0b)
    XCTAssertEqual(commonInformation.revisionCode, 8)
    let state = try manager.managerState().get()
    XCTAssertEqual(state.batteryPresenceMask, 0x05)
    XCTAssertEqual(state.chargingBatteryMask, 0x02)
    XCTAssertEqual(state.poweringBatteryMask, 0x01)
    XCTAssertEqual(state.selectedBatteryMask, 0x03)
    XCTAssertFalse(state.compositeBatterySelected)
    try manager.writeManagerState(SmartBatterySystemState(rawValue: 0x2005)).get()
    XCTAssertEqual(
      machine.bench.model.smbusDevice(address: 0x0a, host: 0x20)?.words[
        SmartBatteryManagerCommand.state],
      0x2005)
    XCTAssertEqual(machine.bench.model.findings, [])
  }

  func testManagerAndSelectorSelectionWritesUseTheirDifferentExactMasks() async throws {
    let machine = try await machine()
    install(SimulatedSMBusDevice(), address: .systemManagerOrSelector, machine: machine)
    let manager = SmartBatterySMBusClient(bus: machine.bus, address: .systemManagerOrSelector)
    func writtenState() -> UInt16? {
      machine.bench.model.smbusDevice(address: 0x0a, host: 0x20)?.words[
        SmartBatteryManagerCommand.state]
    }

    try manager.selectSystemManagerBattery(slot: 1).get()
    XCTAssertEqual(writtenState(), 0x1000)
    try manager.selectSystemManagerCompositeBattery().get()
    XCTAssertEqual(writtenState(), 0xf000)
    try manager.selectSelectorBatteryForCommunication(slot: 2).get()
    XCTAssertEqual(writtenState(), 0x2fff)
    try manager.selectSelectorBatteryForPower(slot: 3).get()
    XCTAssertEqual(writtenState(), 0x44ff)
    try manager.selectSelectorACPower().get()
    XCTAssertEqual(writtenState(), 0xf0ff)
    try manager.selectSelectorChargingBattery(slot: 4).get()
    XCTAssertEqual(writtenState(), 0xff8f)
    try manager.selectSelectorChargingBattery(slot: nil).get()
    XCTAssertEqual(writtenState(), 0xff0f)
    XCTAssertEqual(machine.bench.model.findings, [])
  }

  func testSelectorCommandsDecodePresetsAndInformationSeparatelyFromManagerWords() async throws {
    let machine = try await machine()
    var device = SimulatedSMBusDevice()
    device.words[SmartBatterySelectorCommand.presets] = 0x0205
    device.words[SmartBatterySelectorCommand.information] = 0x0113
    install(device, address: .systemManagerOrSelector, machine: machine)
    let selector = SmartBatterySMBusClient(bus: machine.bus, address: .systemManagerOrSelector)

    let presets = try selector.selectorPresets().get()
    XCTAssertEqual(presets.useNextBatteryMask, 0x02)
    XCTAssertEqual(presets.okToUseBatteryMask, 0x05)
    XCTAssertEqual(presets.reservedBits, 0)
    let information = try selector.selectorInformation().get()
    XCTAssertEqual(information.supportedBatteryMask, 0x03)
    XCTAssertEqual(information.revisionCode, 1)
    XCTAssertTrue(information.chargingIndicator)
    XCTAssertEqual(information.reservedBits, 0)

    try selector.writeSelectorPresets(SmartBatterySelectorPresets(rawValue: 0x010f)).get()
    XCTAssertEqual(
      machine.bench.model.smbusDevice(address: 0x0a, host: 0x20)?.words[
        SmartBatterySelectorCommand.presets],
      0x010f)
    XCTAssertEqual(machine.bench.model.findings, [])
  }

  private func probingBattery(machine: Machine) -> SimulatedSMBusDevice {
    var device = SimulatedSMBusDevice()
    device.words[SmartBatteryCommand.remainingCapacityAlarm] = 500
    device.words[SmartBatteryCommand.remainingTimeAlarm] = 20
    device.words[SmartBatteryCommand.batteryMode] = 0x8000
    device.words[SmartBatteryCommand.fullChargeCapacity] = 4_200
    device.words[SmartBatteryCommand.cycleCount] = 91
    device.words[SmartBatteryCommand.designCapacity] = 4_800
    device.words[SmartBatteryCommand.designVoltage] = 11_100
    device.words[SmartBatteryCommand.specificationInfo] = 0x2131
    device.words[SmartBatteryCommand.manufactureDate] = 0x4aad
    device.words[SmartBatteryCommand.serialNumber] = 0x1234
    device.blocks[SmartBatteryCommand.manufacturerName] = Array("maker".utf8)
    device.blocks[SmartBatteryCommand.deviceName] = Array("pack".utf8)
    device.blocks[SmartBatteryCommand.deviceChemistry] = Array("LION".utf8)
    device.words[SmartBatteryCommand.temperature] = 2_990
    device.words[SmartBatteryCommand.voltage] = 11_842
    device.words[SmartBatteryCommand.current] = UInt16(bitPattern: Int16(-300))
    device.words[SmartBatteryCommand.averageCurrent] = UInt16(bitPattern: Int16(-250))
    device.words[SmartBatteryCommand.remainingCapacity] = 2_345
    device.words[SmartBatteryCommand.relativeStateOfCharge] = 56
    device.words[SmartBatteryCommand.batteryStatus] = 0x00c0
    return device
  }

  func testProbeReadsIdentityAndPresentStateSamplesWithExactScaling() async throws {
    let machine = try await machine()
    install(probingBattery(machine: machine), address: .battery, machine: machine)
    let probe = SmartBatteryProbe(
      client: SmartBatterySMBusClient(bus: machine.bus, address: .battery))

    let identity = try probe.identity()
    XCTAssertEqual(identity.remainingCapacityAlarm, 500)
    XCTAssertEqual(identity.remainingTimeAlarm, 20)
    XCTAssertTrue(identity.mode.capacityInPowerUnits)
    XCTAssertEqual(identity.fullChargeCapacity, 4_200)
    XCTAssertEqual(identity.cycleCount, 91)
    XCTAssertEqual(identity.designCapacity, 4_800)
    XCTAssertEqual(identity.designVoltage, 11_100)
    XCTAssertEqual(identity.specification.version, 3)
    XCTAssertEqual(identity.manufactureDate, SmartBatteryManufactureDate(rawValue: 0x4aad))
    XCTAssertEqual(identity.serialNumber, 0x1234)
    XCTAssertEqual(identity.manufacturerName, Array("maker".utf8))
    XCTAssertEqual(identity.deviceName, Array("pack".utf8))
    XCTAssertEqual(identity.deviceChemistry, Array("LION".utf8))
    XCTAssertEqual(identity.voltageScale.multiplier, 10)
    XCTAssertEqual(identity.currentScale.multiplier, 100)
    XCTAssertEqual(identity.capacityMultiplier, 1_000)
    XCTAssertEqual(identity.scaledCapacity(identity.remainingCapacityAlarm), 500_000)
    XCTAssertEqual(identity.scaledVoltage(identity.designVoltage), 111_000)
    XCTAssertEqual(identity.scaledCurrentMagnitude(300), 30_000)

    let state = try probe.state()
    XCTAssertEqual(state.temperatureDeciKelvin, 2_990)
    XCTAssertEqual(state.voltage, 11_842)
    XCTAssertEqual(state.current, -300)
    XCTAssertEqual(state.averageCurrent, -250)
    XCTAssertEqual(state.currentMagnitude, 300)
    XCTAssertEqual(state.averageCurrentMagnitude, 250)
    XCTAssertEqual(state.remainingCapacity, 2_345)
    XCTAssertEqual(state.relativeStateOfCharge, 56)
    XCTAssertTrue(state.status.discharging)
    XCTAssertTrue(state.status.initialized)
    XCTAssertEqual(machine.bench.model.findings, [])
  }

  func testProbeFailureNamesTheExactCommandThatFailed() async throws {
    let machine = try await machine()
    var device = probingBattery(machine: machine)
    device.blocks.removeValue(forKey: SmartBatteryCommand.deviceName)
    install(device, address: .battery, machine: machine)
    let probe = SmartBatteryProbe(
      client: SmartBatterySMBusClient(bus: machine.bus, address: .battery))

    do {
      _ = try probe.identity()
      XCTFail("a missing device-name block must fail the identity sample")
    } catch {
      XCTAssertEqual(error.command, SmartBatteryCommand.deviceName)
      XCTAssertEqual(error.error, .deviceStatus(ECSMBusStatus.deviceError))
    }

    device.blocks[SmartBatteryCommand.deviceName] = Array("pack".utf8)
    device.words.removeValue(forKey: SmartBatteryCommand.batteryStatus)
    install(device, address: .battery, machine: machine)
    do {
      _ = try probe.state()
      XCTFail("a missing battery-status word must fail the state sample")
    } catch {
      XCTAssertEqual(error.command, SmartBatteryCommand.batteryStatus)
      XCTAssertEqual(error.error, .deviceStatus(ECSMBusStatus.deviceError))
    }
  }

  func testCurrentMagnitudeRepresentsInt16MinimumExactly() {
    let state = SmartBatteryStateSample(
      temperatureDeciKelvin: 0, voltage: 0, current: Int16.min, averageCurrent: Int16.min,
      remainingCapacity: 0, relativeStateOfCharge: 0,
      status: SmartBatteryStatus(rawValue: 0))
    XCTAssertEqual(state.currentMagnitude, 0x8000)
    XCTAssertEqual(state.averageCurrentMagnitude, 0x8000)
  }

  func testProbeReadsCompleteChargerAndManagerSamples() async throws {
    let machine = try await machine()
    var chargerDevice = SimulatedSMBusDevice()
    chargerDevice.words[SmartBatteryChargerCommand.chargerSpecificationInfo] = 0x0011
    chargerDevice.words[SmartBatteryChargerCommand.chargerStatus] = 0xc010
    chargerDevice.words[SmartBatteryChargerCommand.selectorState] = 0x2105
    chargerDevice.words[SmartBatteryChargerCommand.selectorPresets] = 0x0105
    chargerDevice.words[SmartBatteryChargerCommand.selectorInformation] = 0x0113
    install(chargerDevice, address: .charger, machine: machine)
    let chargerProbe = SmartBatteryProbe(
      client: SmartBatterySMBusClient(bus: machine.bus, address: .charger))

    let charger = try chargerProbe.charger()
    XCTAssertEqual(charger.specification.specification, 1)
    XCTAssertTrue(charger.specification.selectorSupport)
    XCTAssertTrue(charger.status.level2Charging)
    XCTAssertTrue(charger.status.batteryPresent)
    XCTAssertTrue(charger.status.acPowerPresent)
    XCTAssertFalse(charger.status.powerFail)
    let chargerSelector = try chargerProbe.chargerSelector()
    XCTAssertEqual(chargerSelector.state.poweringBatteryMask, 1)
    XCTAssertEqual(chargerSelector.presets?.useNextBatteryMask, 1)
    XCTAssertEqual(chargerSelector.information.supportedBatteryMask, 3)

    var managerDevice = SimulatedSMBusDevice()
    managerDevice.words[SmartBatteryManagerCommand.state] = 0x2005
    managerDevice.words[SmartBatteryManagerCommand.information] = 0x000f
    install(managerDevice, address: .systemManagerOrSelector, machine: machine)
    let managerProbe = SmartBatteryProbe(
      client: SmartBatterySMBusClient(bus: machine.bus, address: .systemManagerOrSelector))
    let manager = try managerProbe.manager()
    XCTAssertEqual(manager.state.batteryPresenceMask, 0x05)
    XCTAssertEqual(manager.state.selectedBatteryMask, 0x02)
    XCTAssertEqual(manager.information.supportedBatteryMask, 0x0f)
    XCTAssertEqual(machine.bench.model.findings, [])
  }

  func testProbeKeepsManagerContinuationAndSelectorPresetsDistinctAtCommand02() async throws {
    let machine = try await machine()
    var device = SimulatedSMBusDevice()
    device.words[SmartBatteryManagerCommand.state] = 0x1001
    device.words[SmartBatteryManagerCommand.stateContinuation] = 0x0155
    device.words[SmartBatteryManagerCommand.information] = 0x0091
    install(device, address: .systemManagerOrSelector, machine: machine)
    let probe = SmartBatteryProbe(
      client: SmartBatterySMBusClient(bus: machine.bus, address: .systemManagerOrSelector))

    let manager = try probe.systemManager()
    XCTAssertEqual(manager.state.selectedBatteryMask, 1)
    XCTAssertTrue(manager.continuation.acPowerPresent)
    XCTAssertTrue(manager.continuation.chargingInhibited)
    XCTAssertEqual(manager.continuation.calibrationBatteryMask, 1)
    XCTAssertEqual(manager.information.revisionCode, 9)
    XCTAssertTrue(manager.information.declaresPacketErrorChecking)

    device.words[SmartBatterySelectorCommand.presets] = 0x0103
    device.words[SmartBatterySelectorCommand.information] = 0x0011
    install(device, address: .systemManagerOrSelector, machine: machine)
    let selector = try probe.selector()
    XCTAssertEqual(selector.presets?.useNextBatteryMask, 1)
    XCTAssertEqual(selector.presets?.okToUseBatteryMask, 3)
    XCTAssertEqual(selector.information.revisionCode, 1)
    XCTAssertFalse(selector.information.chargingIndicator)

    device.words.removeValue(forKey: SmartBatterySelectorCommand.presets)
    install(device, address: .systemManagerOrSelector, machine: machine)
    XCTAssertNil(try probe.selector().presets)
    XCTAssertEqual(machine.bench.model.findings, [])
  }

  func testNonzeroSMBusStatusIsPreservedAsADeviceAnswer() async throws {
    let machine = try await machine()
    var device = SimulatedSMBusDevice()
    device.supportsPEC = false
    install(device, address: .battery, machine: machine)
    let battery = SmartBatterySMBusClient(
      bus: machine.bus, address: .battery, usesPacketErrorChecking: true)

    XCTAssertEqual(battery.voltage(), .failure(.deviceStatus(ECSMBusStatus.unsupportedProtocol)))

    device.supportsPEC = true
    device.words[SmartBatteryCommand.voltage] = 11_800
    install(device, address: .battery, machine: machine)
    XCTAssertEqual(try battery.voltage().get(), 11_800)
    XCTAssertEqual(machine.bench.model.findings, [])
  }

  func testMissingDeviceAndMissingCommandKeepTheirDistinctStatuses() async throws {
    let machine = try await machine()
    install(SimulatedSMBusDevice(), address: .battery, machine: machine)
    let battery = SmartBatterySMBusClient(bus: machine.bus, address: .battery)
    let charger = SmartBatterySMBusClient(bus: machine.bus, address: .charger)

    XCTAssertEqual(battery.voltage(), .failure(.deviceStatus(ECSMBusStatus.deviceError)))
    XCTAssertEqual(charger.voltage(), .failure(.deviceStatus(ECSMBusStatus.addressNotAcknowledged)))
    XCTAssertEqual(machine.bench.model.findings, [])
  }
}
