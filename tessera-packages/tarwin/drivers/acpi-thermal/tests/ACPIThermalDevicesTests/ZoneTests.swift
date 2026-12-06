import ACPIPowerDevices
import ACPIThermalDevices
import ACPIThermalFirmware
import PlatformDevices
import TarwinDeviceKit
import XCTest

final class ZoneTests: XCTestCase {
  func testThePlatformFindsTheZonesAndTheFans() throws {
    let machine = try Machine()
    XCTAssertEqual(machine.platform.thermalZones.map(\.path), [Desktop.processor, Desktop.skin])
    XCTAssertEqual(
      Set(machine.platform.fans.map(\.path)), [Desktop.fan0, Desktop.fan1, Desktop.fan2])
    // Two zones are two different nodes to the manager.
    let zones = machine.platform.thermalZones.map(\.description)
    XCTAssertNotEqual(zones[0].busLocalAddress, zones[1].busLocalAddress)
  }

  func testEachDriverTakesItsOwnKindOfNodeOnly() async throws {
    let machine = try Machine()
    let zone = ACPIThermalZoneDriver(environment: machine.environment)
    let fan = ACPIFanDriver(environment: machine.environment)
    let zoneNode = try machine.manager(Desktop.processor).info
    let fanNode = try machine.manager(Desktop.fan0).info
    guard case .accept = await zone.probe(node: zoneNode) else { return XCTFail() }
    guard case .accept = await fan.probe(node: fanNode) else { return XCTFail() }
    guard case .decline = await zone.probe(node: fanNode) else { return XCTFail() }
    guard case .decline = await fan.probe(node: zoneNode) else { return XCTFail() }
    refused(await zone.start(context: try machine.manager(Desktop.fan0).context, restart: nil))
    refused(await fan.start(context: try machine.manager(Desktop.processor).context, restart: nil))
  }

  func testAZoneReadsItsTemperatureAndTripPoints() async throws {
    let machine = try Machine()
    let zone = try await machine.zone()
    let sampled = try zone.reading().get()
    let reading = sampled.reading
    // What the firmware table says, in the kernel's units.
    XCTAssertEqual(reading.millidegrees, celsius(45))
    XCTAssertEqual(reading.trips.critical, celsius(105))
    XCTAssertEqual(reading.trips.hot, celsius(100))
    XCTAssertEqual(reading.trips.passive, celsius(80))
    XCTAssertEqual(
      reading.trips.active,
      [
        ThermalActiveTrip(
          number: 0, millidegrees: celsius(70), devices: [Desktop.fan0, Desktop.fan1]),
        ThermalActiveTrip(
          number: 1, millidegrees: celsius(60), devices: [Desktop.fan0, Desktop.fan2]),
      ])
    XCTAssertFalse(reading.passive || reading.hot || reading.critical)
    // It is registered as a zone of the Thermal family.
    let registered = try machine.manager(Desktop.processor).registered[ThermalFamily.familyName]
    guard case .zone(let endpoint)? = registered as? ThermalImplementation else {
      return XCTFail("not registered as a zone")
    }
    XCTAssertEqual(try endpoint.reading().get(), sampled)
  }

  func testAZoneWithNoActiveCoolingAndNoPolling() async throws {
    let machine = try Machine()
    let zone = try await machine.zone(Desktop.skin)
    let reading = try zone.reading().get().reading
    XCTAssertEqual(reading.millidegrees, celsius(30))
    XCTAssertEqual(reading.trips.critical, celsius(70))
    XCTAssertNil(reading.trips.hot)
    XCTAssertNil(reading.trips.passive)
    XCTAssertTrue(reading.trips.active.isEmpty)
    XCTAssertTrue(reading.cooling.isEmpty)
    XCTAssertEqual(reading.pollingMilliseconds, 0)
    XCTAssertNil(machine.poll(Desktop.skin))
  }

  func testReadingCostsNoEvaluationAndRefreshAsksForTheTemperatureOnly() async throws {
    let machine = try Machine()
    let zone = try await machine.zone()
    let afterStart = machine.evaluations(Desktop.processor)
    let first = try zone.reading().get()
    _ = try zone.reading().get()
    XCTAssertEqual(machine.evaluations(Desktop.processor), afterStart)

    machine.degrees(52)
    let second = try zone.refresh().get()
    XCTAssertEqual(machine.evaluations(Desktop.processor), afterStart + 1)
    XCTAssertEqual(second.reading.millidegrees, celsius(52))
    XCTAssertGreaterThan(second.generation, first.generation)
    XCTAssertGreaterThan(second.timestampNanoseconds, first.timestampNanoseconds)

    // The same temperature again is a newer reading, not a change.
    let changes = machine.changes(Desktop.processor)
    let third = try zone.refresh().get()
    XCTAssertEqual(third.generation, second.generation)
    XCTAssertGreaterThan(third.timestampNanoseconds, second.timestampNanoseconds)
    XCTAssertEqual(machine.changes(Desktop.processor), changes)
  }

  func testATemperatureNotificationReadsTheTemperature() async throws {
    let machine = try Machine()
    let zone = try await machine.zone()
    let changes = machine.changes(Desktop.processor)
    let evaluations = machine.evaluations(Desktop.processor)
    machine.degrees(85)
    machine[.active0] = Desktop.tenthsOfKelvin(90)  // not notified: not read
    XCTAssertEqual(try machine.raise(.temperatureChanged), [])
    let reading = try zone.reading().get().reading
    XCTAssertEqual(reading.millidegrees, celsius(85))
    XCTAssertEqual(reading.trips.active.first?.millidegrees, celsius(70))
    XCTAssertTrue(reading.passive)
    XCTAssertFalse(reading.hot)
    XCTAssertEqual(machine.changes(Desktop.processor), changes + 1)
    XCTAssertEqual(machine.evaluations(Desktop.processor), evaluations + 1)
  }

  func testATripPointNotificationReadsTheTripPoints() async throws {
    let machine = try Machine()
    let zone = try await machine.zone()
    machine[.active0] = Desktop.tenthsOfKelvin(90)
    machine[.critical] = Desktop.tenthsOfKelvin(110)
    try machine.raise(.tripPointsChanged)
    var reading = try zone.reading().get().reading
    XCTAssertEqual(reading.trips.active.first?.millidegrees, celsius(90))
    XCTAssertEqual(reading.trips.critical, celsius(110))

    machine[.active1] = Desktop.tenthsOfKelvin(50)
    try machine.raise(.deviceListsChanged)
    reading = try zone.reading().get().reading
    XCTAssertEqual(reading.trips.active.last?.millidegrees, celsius(50))
  }

  func testTheTripPointsReached() async throws {
    let machine = try Machine()
    let zone = try await machine.zone()
    machine.degrees(100)
    var reading = try zone.refresh().get().reading
    XCTAssertTrue(reading.passive && reading.hot)
    XCTAssertFalse(reading.critical)
    machine.degrees(105)
    reading = try zone.refresh().get().reading
    XCTAssertTrue(reading.critical)
    // Below freezing is a temperature like any other.
    machine[.temperature] = 2632
    reading = try zone.refresh().get().reading
    XCTAssertEqual(reading.millidegrees, -9950)
    XCTAssertFalse(reading.passive)
  }

  func testAZoneIsPolledAsOftenAsFirmwareAsks() async throws {
    let machine = try Machine()
    let zone = try await machine.zone()
    let period = try zone.reading().get().reading.pollingMilliseconds
    XCTAssertGreaterThan(period, 0)
    XCTAssertEqual(machine.poll(Desktop.processor), period)

    // Each poll reads the temperature and asks for the next one.
    machine.degrees(47)
    let requests = machine.environment.pollRequests
    let evaluations = machine.evaluations(Desktop.processor)
    zone.poll()
    XCTAssertEqual(try zone.reading().get().reading.millidegrees, celsius(47))
    XCTAssertEqual(machine.environment.pollRequests, requests + 1)
    XCTAssertEqual(machine.poll(Desktop.processor), period)
    XCTAssertEqual(machine.evaluations(Desktop.processor), evaluations + 1)

    // A notification does not disturb the polling that is set.
    try machine.raise(.temperatureChanged)
    XCTAssertEqual(machine.environment.pollRequests, requests + 1)
  }

  func testSleepStopsThePollingAndWakingReadsEverything() async throws {
    let machine = try Machine()
    let zone = try await machine.zone()
    refused(await zone.suspend(target: .on))
    try await zone.suspend(target: .standby).get()
    XCTAssertNil(machine.poll(Desktop.processor))
    refused(await zone.suspend(target: .standby))

    // Asleep, firmware is not asked anything; the last reading stands.
    let evaluations = machine.evaluations(Desktop.processor)
    machine.degrees(75)
    machine[.passive] = Desktop.tenthsOfKelvin(85)
    try machine.raise(.temperatureChanged)
    zone.poll()
    refused(zone.refresh())
    XCTAssertEqual(machine.evaluations(Desktop.processor), evaluations)
    XCTAssertEqual(try zone.reading().get().reading.millidegrees, celsius(45))
    XCTAssertNil(machine.poll(Desktop.processor))

    try await zone.resume().get()
    let reading = try zone.reading().get().reading
    XCTAssertEqual(reading.millidegrees, celsius(75))
    XCTAssertEqual(reading.trips.passive, celsius(85))
    XCTAssertEqual(machine.poll(Desktop.processor), reading.pollingMilliseconds)
    refused(await zone.resume())
  }

  func testAZoneFirmwareFailsToReadHasNoTemperatureAndAsksForEverything() async throws {
    let machine = try Machine()
    let zone = try await machine.zone()
    let errors = try machine.manager(Desktop.processor).journal.errors
    machine[.fault] = Desktop.Fault.temperatureFails.rawValue
    refused(zone.refresh())
    let reading = try zone.reading().get().reading
    XCTAssertNil(reading.millidegrees)
    XCTAssertFalse(reading.critical)
    // The devices it was known to have are asked for all they have.
    XCTAssertEqual(
      reading.cooling,
      [Desktop.fan0, Desktop.fan1, Desktop.fan2].map {
        CoolingAssignment(device: $0, request: .maximum)
      })
    XCTAssertGreaterThan(try machine.manager(Desktop.processor).journal.errors, errors)
    // Polling goes on, and the zone reads again once firmware answers.
    zone.poll()
    XCTAssertNotNil(machine.poll(Desktop.processor))
    machine[.fault] = 0
    zone.poll()
    XCTAssertEqual(try zone.reading().get().reading.millidegrees, celsius(45))
  }

  func testAZoneThatDoesNotAnswerAtStartStillStarts() async throws {
    let machine = try Machine()
    machine[.fault] = Desktop.Fault.temperatureFails.rawValue
    let zone = try await machine.zone()
    XCTAssertNil(try zone.reading().get().reading.millidegrees)
    machine[.fault] = 0
    XCTAssertEqual(try zone.refresh().get().reading.millidegrees, celsius(45))
    // The trip points were read on the way.
    XCTAssertEqual(try zone.reading().get().reading.trips.active.count, 2)
  }

  func testStoppingEndsThePollingAndTheReadings() async throws {
    let machine = try Machine()
    let zone = try await machine.zone()
    try await zone.stop(reason: .unbind).get()
    XCTAssertNil(machine.poll(Desktop.processor))
    refused(zone.reading())
    refused(zone.refresh())
    let evaluations = machine.evaluations(Desktop.processor)
    zone.poll()
    zone.notified(0x80)
    XCTAssertEqual(machine.evaluations(Desktop.processor), evaluations)
    XCTAssertNil(machine.poll(Desktop.processor))
    refused(await zone.start(context: try machine.manager(Desktop.processor).context, restart: nil))
  }

  func testWhatMalformedFirmwareSaysIsRefused() async throws {
    func start(_ objects: [String: Result<ACPIObject, DriverError>]) async
      -> (ACPIThermalZoneDriver, Result<Void, DriverError>, Environment)
    {
      let environment = Environment()
      let manager = Manager(
        id: 7, properties: [ThermalZoneNode.propertyKey: .string(ThermalZoneNode.propertyValue)])
      environment.methods[manager.handle] = Scripted(objects)
      let driver = ACPIThermalZoneDriver(environment: environment)
      return (driver, await driver.start(context: manager.context, restart: nil), environment)
    }
    // No temperature: not a zone anyone can read.
    refused(await start(["_CRT": .success(.integer(3782))]).1)

    // A zone whose answers are not what ACPI defines starts, without a
    // temperature, and says why when asked.
    let malformed: [[String: Result<ACPIObject, DriverError>]] = [
      ["_TMP": .success(.text(Array("warm".utf8)))],
      ["_TMP": .success(.integer(1 << 40))],
      ["_TMP": .success(.integer(3000)), "_CRT": .success(.buffer([1]))],
      ["_TMP": .success(.integer(3000)), "_TZP": .success(.integer(1 << 40))],
      [
        "_TMP": .success(.integer(3000)), "_AC0": .success(.integer(3300)),
        "_AL0": .success(.package([.integer(4)])),
      ],
      [
        "_TMP": .success(.integer(3000)), "_AC0": .success(.integer(3300)),
        "_AL0": .success(
          .package(
            (0...ThermalLimits.devicesPerTripPoint).map { .reference("\\_SB_.F\($0)") })),
      ],
      // Relative temperatures have no scale without the critical reference.
      ["_TMP": .success(.integer(3000)), "_RTV": .success(.integer(1))],
      // A zone name is exact UTF-8, never replacement text.
      [
        "_TMP": .success(.integer(3000)), "_CRT": .success(.integer(3732)),
        "_RTV": .success(.integer(1)), "_STR": .success(.text([0xff])),
      ],
    ]
    for objects in malformed {
      let (driver, started, _) = await start(objects)
      try started.get()
      XCTAssertNil(try driver.reading().get().reading.millidegrees)
      refused(driver.refresh())
    }

    // An active trip point with no device list is a trip point all the same.
    let (driver, started, _) = await start([
      "_TMP": .success(.integer(3400)), "_AC3": .success(.integer(3300)),
    ])
    try started.get()
    let reading = try driver.reading().get().reading
    XCTAssertEqual(reading.trips.active.map(\.number), [3])
    XCTAssertTrue(reading.cooling.isEmpty)
  }

  func testRelativeTemperaturesAndTheZoneNameAreConvertedExactly() async throws {
    let environment = Environment()
    let manager = Manager(
      id: 7, properties: [ThermalZoneNode.propertyKey: .string(ThermalZoneNode.propertyValue)])
    let methods = Scripted([
      // Critical is 100.05°C. Every other interface is tenths of a degree
      // below it because `_RTV` is nonzero.
      "_CRT": .success(.integer(3732)),
      "_RTV": .success(.integer(1)),
      "_TMP": .success(.integer(100)),
      "_HOT": .success(.integer(50)),
      "_PSV": .success(.integer(100)),
      "_AC0": .success(.integer(150)),
      "_AL0": .success(.package([.reference("\\_SB_.FAN0")])),
      "_STR": .success(.text(Array("CPU zone".utf8) + [0, 0x41])),
    ])
    environment.methods[manager.handle] = methods
    let driver = ACPIThermalZoneDriver(environment: environment)
    try await driver.start(context: manager.context, restart: nil).get()
    let first = try driver.reading().get().reading
    XCTAssertTrue(first.trips.relativeTemperatures)
    XCTAssertEqual(first.trips.name, "CPU zone")
    XCTAssertEqual(first.trips.critical, 100_050)
    XCTAssertEqual(first.millidegrees, 90_050)
    XCTAssertEqual(first.trips.hot, 95_050)
    XCTAssertEqual(first.trips.passive, 90_050)
    XCTAssertEqual(first.trips.active.first?.millidegrees, 85_050)
    XCTAssertEqual(first.cooling.map(\.device), ["\\_SB_.FAN0"])

    // A negative offset is a temperature above critical: ten tenths here.
    methods.objects["_TMP"] = .success(.integer(UInt64(bitPattern: Int64(-10))))
    let hot = try driver.refresh().get().reading
    XCTAssertEqual(hot.millidegrees, 101_050)
    XCTAssertTrue(hot.critical)
    XCTAssertEqual(
      hot.cooling,
      [CoolingAssignment(device: "\\_SB_.FAN0", request: .active(tripPoint: 0, step: 1, of: 1))])
  }

  func testRegistrationRefusedFailsTheStart() async throws {
    let machine = try Machine()
    try machine.manager(Desktop.processor).refuseRegistration = true
    let driver = ACPIThermalZoneDriver(environment: machine.environment)
    refused(await driver.start(context: try machine.manager(Desktop.processor).context, restart: nil))
    refused(driver.reading())
  }
}
