import ACPIPowerDevices
import ACPIPowerFirmware
import HIDInput
import PlatformDevices
import TarwinDeviceKit
import XCTest

/// The power-device drivers on the laptop's firmware, and how the six
/// drivers are matched to its nodes.
final class DeviceTests: XCTestCase {
  func testEachPowerDeviceIsMatchedByTheDriverForIt() async throws {
    let machine = try Machine()
    let entries = [
      ACPIBatteryDriver.manifestEntry, ACPIAdapterDriver.manifestEntry,
      ACPIPowerMeterDriver.manifestEntry, ACPIWirelessPowerCalibrationDriver.manifestEntry,
      ACPILidDriver.manifestEntry, ACPIButtonDriver.manifestEntry,
    ]
    var drivers: [String: [String]] = [:]
    for node in machine.platform.powerDevices {
      drivers[node.path] = entries.filter { entry in
        entry.matchDictionaries.contains { node.matchRank($0) != nil }
      }.map(\.name)
    }
    XCTAssertEqual(
      drivers,
      [
        Laptop.battery: [ACPIBatteryDriver.manifestEntry.name],
        Laptop.oldBattery: [ACPIBatteryDriver.manifestEntry.name],
        Laptop.adapter: [ACPIAdapterDriver.manifestEntry.name],
        Laptop.lid: [ACPILidDriver.manifestEntry.name],
        Laptop.powerButton: [ACPIButtonDriver.manifestEntry.name],
        Laptop.sleepButton: [ACPIButtonDriver.manifestEntry.name],
      ])
    // Each offers the family its endpoint is registered under.
    XCTAssertEqual(ACPIBatteryDriver.manifestEntry.familiesOffered, [BatteryFamily.familyName])
    XCTAssertEqual(ACPIAdapterDriver.manifestEntry.familiesOffered, [ChargerFamily.familyName])
    XCTAssertEqual(ACPIPowerMeterDriver.manifestEntry.familiesOffered, [PowerMeterFamily.familyName])
    XCTAssertEqual(
      ACPIWirelessPowerCalibrationDriver.manifestEntry.familiesOffered,
      [WirelessPowerCalibrationFamily.familyName])
    XCTAssertEqual(ACPILidDriver.manifestEntry.familiesOffered, [SwitchSensorFamily.familyName])
    XCTAssertEqual(ACPIButtonDriver.manifestEntry.familiesOffered, [InputFamily.familyName])
  }

  func testADriverTakesOnlyItsOwnKindOfNode() async throws {
    let machine = try Machine()
    let lid = try machine.manager(Laptop.lid)
    let battery = ACPIBatteryDriver(environment: machine.environment)
    guard case .decline = await battery.probe(node: lid.info) else {
      return XCTFail("a battery driver accepted a lid")
    }
    refused(await battery.start(context: DriverContext(backend: lid), restart: nil))
    XCTAssertNil(battery.unit)

    let own = try machine.manager(Laptop.battery)
    guard case .accept = await battery.probe(node: own.info) else {
      return XCTFail("a battery driver declined a battery")
    }
    // A device named by a compatible identity is the same device.
    let compatible = Manager(
      id: 90, properties: ["acpi.hid": .string("VEND0001"), "acpi.cid": .string("PNP0C0A")])
    guard case .accept = await battery.probe(node: compatible.info) else {
      return XCTFail("a battery driver declined a compatible battery")
    }
  }

  func testStartFailsCleanlyWithoutWhatTheDriverNeeds() async throws {
    let machine = try Machine()
    let manager = try machine.manager(Laptop.battery)

    manager.hasSlot = false
    let driver = ACPIBatteryDriver(environment: machine.environment)
    refused(await driver.start(context: DriverContext(backend: manager), restart: nil))
    manager.hasSlot = true

    manager.refuseRegistration = true
    refused(await driver.start(context: DriverContext(backend: manager), restart: nil))
    XCTAssertNil(driver.unit)
    XCTAssertTrue(manager.registered.isEmpty)
    manager.refuseRegistration = false

    // A slot that grants no firmware.
    let saved = machine.environment.methods.removeValue(forKey: manager.slotHandle)
    refused(await driver.start(context: DriverContext(backend: manager), restart: nil))
    machine.environment.methods[manager.slotHandle] = saved

    try await driver.start(context: DriverContext(backend: manager), restart: nil).get()
    refused(await driver.start(context: DriverContext(backend: manager), restart: nil))
    refused(await driver.resume())

    // A stopped driver can be started again.
    try await driver.stop(reason: .unbind).get()
    try await driver.start(context: DriverContext(backend: manager), restart: nil).get()
    XCTAssertNotNil(driver.unit)

    // A button without a ring to the input service does not start.
    let button = ACPIButtonDriver(environment: machine.environment)
    let buttonManager = try machine.manager(Laptop.powerButton)
    refused(await button.start(context: DriverContext(backend: buttonManager), restart: nil))
  }

  func testTheAdapterFollowsExternalPower() async throws {
    let machine = try Machine()
    let driver = ACPIAdapterDriver(environment: machine.environment)
    let adapter: any ChargerEndpoint = try await machine.start(driver, at: Laptop.adapter)
    XCTAssertEqual(try adapter.reading().get().reading.online, false)
    let signalled = machine.changes(Laptop.adapter)

    _ = try await machine.battery()
    machine[.adapterOnline] = 1
    machine[.state] = 2
    // One event, two devices notified: each driver gets its own.
    XCTAssertEqual(try machine.raise(.adapter), [])
    XCTAssertEqual(try adapter.reading().get().reading.online, true)
    XCTAssertEqual(machine.changes(Laptop.adapter), signalled + 1)
    let battery = try XCTUnwrap(
      machine.managers[Laptop.battery]?.registered[BatteryFamily.familyName]
        as? any BatteryEndpoint)
    XCTAssertEqual(try battery.reading().get().reading.state, .charging)

    machine[.adapterOnline] = 0
    XCTAssertEqual(try adapter.refresh().get().reading.online, false)
    // A plain ACPI adapter cannot limit the charge.
    refused(adapter.setChargeLimit(percent: 80))

    try await driver.suspend(target: .standby).get()
    machine[.adapterOnline] = 1
    try await driver.resume().get()
    XCTAssertEqual(try adapter.reading().get().reading.online, true)
  }

  func testTheLidFollowsTheSwitch() async throws {
    let machine = try Machine()
    let driver = ACPILidDriver(environment: machine.environment)
    let lid: any LidSwitchEndpoint = try await machine.start(driver, at: Laptop.lid)
    XCTAssertEqual(try lid.reading().get().reading.open, true)
    let first = try lid.reading().get().generation

    machine[.lidOpen] = 0
    try machine.raise(.lid)
    XCTAssertEqual(try lid.reading().get().reading.open, false)
    XCTAssertGreaterThan(try lid.reading().get().generation, first)
    XCTAssertEqual(machine.changes(Laptop.lid), 2)

    // Opened while the machine slept: that is what woke it.
    try await driver.suspend(target: .off).get()
    machine[.lidOpen] = 1
    try machine.raise(.lid)
    XCTAssertEqual(try lid.reading().get().reading.open, false)
    try await driver.resume().get()
    XCTAssertEqual(try lid.reading().get().reading.open, true)
    XCTAssertEqual(machine.changes(Laptop.lid), 3)

    try await driver.stop(reason: .shutdown).get()
    refused(lid.reading())
  }

  func testADeviceWhoseMethodIsMissingOrWrongIsUnknown() async throws {
    let environment = Environment()
    let manager = Manager(id: 5, properties: ["acpi.hid": .string("PNP0C0D")])
    let firmware = Scripted([:])
    environment.methods[manager.slotHandle] = firmware
    let driver = ACPILidDriver(environment: environment)
    try await driver.start(context: DriverContext(backend: manager), restart: nil).get()
    let lid: any LidSwitchEndpoint = try XCTUnwrap(driver.unit)
    XCTAssertNil(try lid.reading().get().reading.open)
    refused(lid.refresh())

    firmware.objects["_LID"] = .success(.text(Array("open".utf8)))
    refused(lid.refresh())
    XCTAssertNil(try lid.reading().get().reading.open)

    firmware.objects["_LID"] = .success(.integer(0xffff_ffff_ffff_ffff))
    XCTAssertEqual(try lid.refresh().get().reading.open, true)
  }

  // MARK: Buttons

  private struct Button: ~Copyable {
    let driver: ACPIButtonDriver
    var listener: Listener
    let endpoint: any InputDeviceEndpoint
    let slot: DeviceSlotHandle
  }

  private func button(_ machine: Machine, _ path: String, ring: UInt32 = 64) async throws -> Button
  {
    let listener = Listener(count: ring)
    let manager = try machine.manager(path)
    machine.environment.rings[manager.slotHandle] = listener.memory
    let driver = ACPIButtonDriver(environment: machine.environment)
    try await machine.start(driver, at: path)
    let endpoint = try XCTUnwrap(
      manager.registered[InputFamily.familyName] as? any InputDeviceEndpoint)
    return Button(
      driver: driver, listener: listener, endpoint: endpoint, slot: manager.slotHandle)
  }

  /// The System Control usages a report asserts, by the device's own
  /// descriptor.
  private func usages(_ event: InputEvent, _ endpoint: any InputDeviceEndpoint) throws
    -> Set<UInt16>
  {
    let descriptor = try HIDReportDescriptor(bytes: endpoint.reportDescriptor)
    let report = try HIDReport(event.report, kind: event.kind, descriptor: descriptor)
    var down: Set<UInt16> = []
    report.forEachControl(in: descriptor) { usage, value, _ in
      if value != 0, usage.page == 1 { down.insert(usage.id) }
    }
    return down
  }

  func testAPressIsASystemControlKeyPressedAndReleased() async throws {
    let machine = try Machine()
    var power = try await button(machine, Laptop.powerButton)
    var sleep = try await button(machine, Laptop.sleepButton)
    XCTAssertTrue(power.listener.events().isEmpty)

    XCTAssertEqual(try machine.raise(.powerButton), [])
    var events = power.listener.events()
    XCTAssertEqual(events.count, 2)
    // System Power Down, then nothing held.
    XCTAssertEqual(try usages(events[0], power.endpoint), [0x81])
    XCTAssertEqual(try usages(events[1], power.endpoint), [])
    XCTAssertTrue(events.allSatisfy { $0.kind == .input && !$0.followsLoss })
    XCTAssertLessThan(events[0].sequence, events[1].sequence)
    XCTAssertEqual(machine.environment.inputSignals[power.slot], 1)
    XCTAssertTrue(sleep.listener.events().isEmpty)

    try machine.raise(.sleepButton)
    events = sleep.listener.events()
    XCTAssertEqual(try events.map { try usages($0, sleep.endpoint) }, [[0x82], []])
    XCTAssertTrue(power.listener.events().isEmpty)

    // The button's state can be asked for: firmware reports presses, so
    // nothing is ever held. It takes no report.
    let state = try power.endpoint.read(.input, reportID: 0).get()
    let descriptor = try HIDReportDescriptor(bytes: power.endpoint.reportDescriptor)
    let report = try HIDReport(state, kind: .input, descriptor: descriptor)
    var held = 0
    report.forEachControl(in: descriptor) { _, value, _ in if value != 0 { held += 1 } }
    XCTAssertEqual(held, 0)
    refused(power.endpoint.read(.feature, reportID: 0))
    refused(power.endpoint.send([1], kind: .output))
  }

  func testAButtonThatWokeTheMachineSaysSoOnceItIsAwake() async throws {
    let machine = try Machine()
    var power = try await button(machine, Laptop.powerButton)

    // Awake, firmware's wake notification is a wake key.
    try machine.raise(.powerButtonWake)
    XCTAssertEqual(
      try power.listener.events().map { try usages($0, power.endpoint) }, [[0x83], []])

    // Pressed during sleep: nothing reaches a sleeping input service, and
    // the press is not a request to power down once the machine is up.
    try await power.driver.suspend(target: .standby).get()
    try machine.raise(.powerButton)
    XCTAssertTrue(power.listener.events().isEmpty)
    try await power.driver.resume().get()
    XCTAssertEqual(
      try power.listener.events().map { try usages($0, power.endpoint) }, [[0x83], []])

    // A resume the button had no part in says nothing.
    try await power.driver.suspend(target: .standby).get()
    try await power.driver.resume().get()
    XCTAssertTrue(power.listener.events().isEmpty)

    try await power.driver.stop(reason: .unbind).get()
    try machine.raise(.powerButton)
    XCTAssertTrue(power.listener.events().isEmpty)
    refused(power.endpoint.read(.input, reportID: 0))
  }

  func testPressesNobodyReadsAreDroppedAndTheLossIsMarked() async throws {
    let machine = try Machine()
    var power = try await button(machine, Laptop.powerButton)
    for _ in 0..<100 { try machine.raise(.powerButton) }
    let kept = power.listener.events()
    XCTAssertLessThan(kept.count, 200)
    XCTAssertFalse(kept.isEmpty)
    // The reader is caught up: the next press arrives, marked as
    // following a loss.
    try machine.raise(.powerButton)
    let next = power.listener.events()
    XCTAssertEqual(next.count, 2)
    XCTAssertTrue(next[0].followsLoss)
    XCTAssertEqual(try usages(next[0], power.endpoint), [0x81])
    XCTAssertEqual(try usages(next[1], power.endpoint), [])
  }

  func testNotificationsOfDevicesWithoutADriverHereArePassedOn() async throws {
    let machine = try Machine()
    XCTAssertEqual(
      try machine.raise(.lid), [.notified(path: Laptop.lid, value: 0x80)])
    XCTAssertEqual(try machine.raise(.powerButtonWake), [.wake(path: Laptop.powerButton)])
    let driver = ACPILidDriver(environment: machine.environment)
    try await machine.start(driver, at: Laptop.lid)
    XCTAssertEqual(try machine.raise(.lid), [])
    machine.routes.detach(Laptop.lid)
    XCTAssertEqual(try machine.raise(.lid), [.notified(path: Laptop.lid, value: 0x80)])
  }
}
