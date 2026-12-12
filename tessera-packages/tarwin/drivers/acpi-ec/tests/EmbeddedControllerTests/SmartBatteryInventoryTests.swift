import EmbeddedController
import EmbeddedControllerSimulation
import TarwinDeviceKit
import XCTest

/// Fixed-address smart-battery subsystem inventory against the SMBus host
/// model. These tests check evidence classification: no device answer is not
/// a broken device, a partial sample is not absence, and one endpoint never
/// suppresses another endpoint's answer.
final class SmartBatteryInventoryTests: XCTestCase {
  private struct Machine {
    var bench: Bench
    let probe: SmartBatteryInventoryProbe
  }

  private func machine(packetErrorChecking: Bool = false) async throws -> Machine {
    let bench = Bench()
    try await bench.start()
    bench.model.attachSMBusHost(offset: 0x20, query: 0x30)
    let bus = EmbeddedControllerSMBus(
      endpoint: try bench.endpoint, clock: bench.model, offset: 0x20, query: 0x30)
    return Machine(
      bench: bench,
      probe: SmartBatteryInventoryProbe(
        bus: bus, usesPacketErrorChecking: packetErrorChecking))
  }

  private func install(
    _ device: SimulatedSMBusDevice, address: SmartBatteryAddress, machine: Machine
  ) {
    machine.bench.model.setSMBusDevice(device, address: address.rawValue, host: 0x20)
  }

  private func batteryDevice() -> SimulatedSMBusDevice {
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
    return device
  }

  private func chargerDevice() -> SimulatedSMBusDevice {
    var device = SimulatedSMBusDevice()
    device.words[SmartBatteryChargerCommand.chargerSpecificationInfo] = 0x0011
    device.words[SmartBatteryChargerCommand.chargerStatus] = 0xc010
    return device
  }

  private func managerDevice() -> SimulatedSMBusDevice {
    var device = SimulatedSMBusDevice()
    device.words[SmartBatteryManagerCommand.state] = 0x2005
    device.words[SmartBatteryManagerCommand.information] = 0x008f
    return device
  }

  func testInventoryProbesEveryReservedEndpointIndependently() async throws {
    let machine = try await machine()
    install(chargerDevice(), address: .charger, machine: machine)
    install(managerDevice(), address: .systemManagerOrSelector, machine: machine)
    install(batteryDevice(), address: .battery, machine: machine)

    let inventory = machine.probe.inventory()
    let charger = try XCTUnwrap(inventory.charger.sample)
    XCTAssertTrue(charger.status.acPowerPresent)
    XCTAssertTrue(charger.status.batteryPresent)
    let manager = try XCTUnwrap(inventory.managerOrSelector.sample)
    XCTAssertEqual(manager.information.supportedBatteryMask, 0x0f)
    XCTAssertEqual(manager.state.batteryPresenceMask, 0x05)
    XCTAssertEqual(manager.state.selectedBatteryMask, 0x02)
    let battery = try XCTUnwrap(inventory.selectedBattery.sample)
    XCTAssertEqual(battery.deviceName, Array("pack".utf8))
    XCTAssertEqual(battery.serialNumber, 0x1234)

    XCTAssertEqual(inventory.supportedBatteryMask, 0x0f)
    XCTAssertEqual(inventory.presentBatteryMask, 0x05)
    XCTAssertEqual(inventory.selectedBatteryMask, 0x02)
    XCTAssertEqual(inventory.controlDeviceKind, .systemManager(packetErrorChecking: false))
    XCTAssertEqual(machine.bench.model.findings, [])
  }

  func testNoAcknowledgeIsDistinctFromAPresentButUnreadableEndpoint() async throws {
    let machine = try await machine()
    install(SimulatedSMBusDevice(), address: .charger, machine: machine)

    let inventory = machine.probe.inventory()
    guard case .unreadable(let chargerFailure) = inventory.charger else {
      return XCTFail("a present charger missing its first word is not absent")
    }
    XCTAssertEqual(chargerFailure.command, SmartBatteryChargerCommand.chargerSpecificationInfo)
    XCTAssertEqual(chargerFailure.error, .deviceStatus(ECSMBusStatus.deviceError))
    XCTAssertEqual(inventory.managerOrSelector, .addressNotAcknowledged)
    XCTAssertEqual(inventory.selectedBattery, .addressNotAcknowledged)
    XCTAssertNil(inventory.supportedBatteryMask)
    XCTAssertNil(inventory.presentBatteryMask)
    XCTAssertNil(inventory.selectedBatteryMask)
    XCTAssertEqual(machine.bench.model.findings, [])
  }

  func testAPartialBatterySampleIsUnreadableRatherThanAbsence() async throws {
    let machine = try await machine()
    var device = batteryDevice()
    device.blocks.removeValue(forKey: SmartBatteryCommand.deviceName)
    install(device, address: .battery, machine: machine)

    let inventory = machine.probe.inventory()
    guard case .unreadable(let failure) = inventory.selectedBattery else {
      return XCTFail("a battery that answered commands before failing was reclassified absent")
    }
    XCTAssertEqual(failure.command, SmartBatteryCommand.deviceName)
    XCTAssertEqual(failure.error, .deviceStatus(ECSMBusStatus.deviceError))
    XCTAssertEqual(machine.bench.model.findings, [])
  }

  func testPacketCheckingUnsupportedByTheEndpointIsUnreadableEvidence() async throws {
    let machine = try await machine(packetErrorChecking: true)
    var device = batteryDevice()
    device.supportsPEC = false
    install(device, address: .battery, machine: machine)

    let inventory = machine.probe.inventory()
    guard case .unreadable(let failure) = inventory.selectedBattery else {
      return XCTFail("an unsupported packet-checking protocol became absence")
    }
    XCTAssertEqual(failure.command, SmartBatteryCommand.remainingCapacityAlarm)
    XCTAssertEqual(failure.error, .deviceStatus(ECSMBusStatus.unsupportedProtocol))

    device.supportsPEC = true
    install(device, address: .battery, machine: machine)
    XCTAssertNotNil(machine.probe.inventory().selectedBattery.sample)
    XCTAssertEqual(machine.bench.model.findings, [])
  }
}
