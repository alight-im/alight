import ACPIPowerDevices
import ACPIPowerFirmware
import PlatformDevices
import TarwinDeviceKit
import XCTest

/// The battery driver on firmware compiled by ACPICA's compiler and run by
/// the platform's interpreter.
final class BatteryTests: XCTestCase {
  private func endpoint(_ machine: Machine, _ path: String = Laptop.battery) throws
    -> any BatteryEndpoint
  {
    let registered = try machine.manager(path).registered[BatteryFamily.familyName]
    return try XCTUnwrap(registered as? any BatteryEndpoint)
  }

  func testADischargingBatteryIsReportedInWhatItsClientsUse() async throws {
    let machine = try Machine()
    _ = try await machine.battery()
    let battery = try endpoint(machine)
    let reading = try battery.reading().get().reading
    XCTAssertTrue(reading.present)
    XCTAssertEqual(reading.state, .discharging)
    XCTAssertFalse(reading.critical)
    XCTAssertEqual(reading.percent, 50)
    XCTAssertEqual(reading.remainingMilliwattHours, 22500)
    XCTAssertEqual(reading.fullMilliwattHours, 45000)
    XCTAssertEqual(reading.designMilliwattHours, 50000)
    XCTAssertEqual(reading.milliwatts, 15000)
    XCTAssertEqual(reading.millivolts, 11400)
    // 15 W at 11.4 V.
    XCTAssertEqual(Double(try XCTUnwrap(reading.milliamperes)), 1315.8, accuracy: 1)
    XCTAssertEqual(reading.healthPercent, 90)
    XCTAssertEqual(reading.cycleCount, 312)
    // Half of 45 Wh at 15 W is an hour and a half.
    XCTAssertEqual(reading.secondsToEmpty, 5400)
    XCTAssertNil(reading.secondsToFull)

    let information = try XCTUnwrap(try battery.information().get())
    XCTAssertEqual(information.unit, .energy)
    XCTAssertEqual(information.revision, 0)
    XCTAssertTrue(information.rechargeable)
    XCTAssertEqual(information.capacityGranularity1, 10)
    XCTAssertEqual(information.capacityGranularity2, 10)
    XCTAssertEqual(information.measurementAccuracy, 95000)
    XCTAssertEqual(information.maximumSamplingMilliseconds, 1000)
    XCTAssertEqual(information.minimumSamplingMilliseconds, 250)
    XCTAssertEqual(information.maximumAveragingMilliseconds, 60000)
    XCTAssertEqual(information.minimumAveragingMilliseconds, 1000)
    XCTAssertNil(information.swappingCapability)
    // Firmware pads its strings.
    XCTAssertEqual(information.model, "TW-4S1P")
    XCTAssertEqual(information.serial, "000117")
    XCTAssertEqual(information.chemistry, "LION")
    XCTAssertEqual(information.manufacturer, "Tarwin Cells")
  }

  func testAStatusNotificationIsANewReadingOnlyWhenSomethingChanged() async throws {
    let machine = try Machine()
    _ = try await machine.battery()
    let battery = try endpoint(machine)
    let first = try battery.reading().get()
    let signalled = machine.changes(Laptop.battery)

    // Firmware notifies and nothing is different: clients are not woken.
    XCTAssertEqual(try machine.raise(.batteryStatus), [])
    let same = try battery.reading().get()
    XCTAssertEqual(same.generation, first.generation)
    XCTAssertGreaterThan(same.timestampNanoseconds, first.timestampNanoseconds)
    XCTAssertEqual(machine.changes(Laptop.battery), signalled)

    machine[.remaining] = 9000
    // Until firmware says so the driver does not look.
    XCTAssertEqual(try battery.reading().get().reading.percent, 50)
    try machine.raise(.batteryStatus)
    let next = try battery.reading().get()
    XCTAssertEqual(next.reading.percent, 20)
    XCTAssertGreaterThan(next.generation, first.generation)
    XCTAssertEqual(machine.changes(Laptop.battery), signalled + 1)

    // A client that cannot wait asks.
    machine[.remaining] = 4500
    XCTAssertEqual(try battery.refresh().get().reading.percent, 10)
    XCTAssertEqual(machine.changes(Laptop.battery), signalled + 2)
  }

  func testChargingFullAndHeldBelowFullAreToldApart() async throws {
    let machine = try Machine()
    _ = try await machine.battery()
    let battery = try endpoint(machine)

    machine[.state] = 2
    machine[.rate] = 22500
    machine[.remaining] = 33750
    var reading = try battery.refresh().get().reading
    XCTAssertEqual(reading.state, .charging)
    XCTAssertEqual(reading.percent, 75)
    // A quarter of 45 Wh at 22.5 W is half an hour.
    XCTAssertEqual(reading.secondsToFull, 1800)
    XCTAssertNil(reading.secondsToEmpty)

    machine[.state] = 0
    machine[.rate] = 0
    machine[.remaining] = 45000
    reading = try battery.refresh().get().reading
    XCTAssertEqual(reading.state, .full)
    XCTAssertEqual(reading.percent, 100)
    XCTAssertNil(reading.secondsToFull)

    // On external power and neither charging nor full: a charge limit.
    machine[.remaining] = 36000
    reading = try battery.refresh().get().reading
    XCTAssertEqual(reading.state, .notCharging)
    XCTAssertEqual(reading.percent, 80)
    XCTAssertFalse(reading.chargeLimiting)

    // ACPI's bit 3 says firmware itself is holding the battery there.
    machine[.state] = 8
    reading = try battery.refresh().get().reading
    XCTAssertEqual(reading.state, .notCharging)
    XCTAssertTrue(reading.chargeLimiting)

    machine[.state] = 5
    machine[.remaining] = 1000
    reading = try battery.refresh().get().reading
    XCTAssertEqual(reading.state, .discharging)
    XCTAssertTrue(reading.critical)

    // Firmware that claims both at once has said nothing.
    machine[.state] = 3
    XCTAssertThrowsError(try battery.refresh().get())
    XCTAssertEqual(try battery.reading().get().reading.state, .unknown)
  }

  func testWhatFirmwareDoesNotKnowIsNotInvented() async throws {
    let machine = try Machine()
    _ = try await machine.battery()
    let battery = try endpoint(machine)

    machine[.rate] = 0xffff_ffff
    var reading = try battery.refresh().get().reading
    XCTAssertEqual(reading.percent, 50)
    XCTAssertNil(reading.milliwatts)
    XCTAssertNil(reading.milliamperes)
    XCTAssertNil(reading.secondsToEmpty)

    machine[.remaining] = 0xffff_ffff
    reading = try battery.refresh().get().reading
    XCTAssertNil(reading.percent)
    XCTAssertNil(reading.remainingMilliwattHours)
    XCTAssertEqual(reading.state, .discharging)

    // More than a full charge is a full charge.
    machine[.remaining] = 46000
    XCTAssertEqual(try battery.refresh().get().reading.percent, 100)

    // Some firmware gives the rate of a discharging battery as negative.
    machine[.remaining] = 22500
    machine[.rate] = 0xffff_c568  // -15000
    reading = try battery.refresh().get().reading
    XCTAssertEqual(reading.milliwatts, 15000)
    XCTAssertEqual(reading.secondsToEmpty, 5400)

    // A battery that never learned its full charge is measured by design.
    machine[.fullCapacity] = 0xffff_ffff
    try machine.raise(.batteryInformation)
    reading = try battery.reading().get().reading
    XCTAssertEqual(reading.percent, 45)
    XCTAssertNil(reading.healthPercent)
  }

  func testABatteryTakenOutAndPutBack() async throws {
    let machine = try Machine()
    _ = try await machine.battery()
    let battery = try endpoint(machine)

    machine[.batteryPresent] = 0
    try machine.raise(.batteryInformation)
    XCTAssertEqual(try battery.reading().get().reading, .absent)
    XCTAssertNil(try battery.information().get())

    // Another battery, and firmware that only says its status changed.
    machine[.batteryPresent] = 1
    machine[.designCapacity] = 80000
    machine[.fullCapacity] = 80000
    machine[.remaining] = 20000
    try machine.raise(.batteryStatus)
    let reading = try battery.reading().get().reading
    XCTAssertTrue(reading.present)
    XCTAssertEqual(reading.percent, 25)
    XCTAssertEqual(try battery.information().get()?.designCapacity, 80000)
  }

  func testABatteryThatIsNotThereWhenTheDriverStarts() async throws {
    let machine = try Machine()
    machine[.batteryPresent] = 0
    _ = try await machine.battery()
    let battery = try endpoint(machine)
    XCTAssertEqual(try battery.reading().get().reading, .absent)
    XCTAssertEqual(try battery.refresh().get().reading, .absent)
    // With no battery there is no capacity to take a level of.
    XCTAssertThrowsError(try battery.setAlert(atPercent: 10).get())
  }

  func testInformationIsReadAgainOnlyWhenFirmwareSaysItChanged() async throws {
    let machine = try Machine()
    _ = try await machine.battery()
    let battery = try endpoint(machine)

    machine[.fullCapacity] = 30000
    try machine.raise(.batteryStatus)
    XCTAssertEqual(try battery.reading().get().reading.percent, 50)
    try machine.raise(.batteryInformation)
    XCTAssertEqual(try battery.reading().get().reading.percent, 75)
    XCTAssertEqual(try battery.reading().get().reading.healthPercent, 60)
  }

  func testABatteryCountedInMilliamperesByTheOlderMethod() async throws {
    let machine = try Machine()
    _ = try await machine.battery(Laptop.oldBattery)
    let battery = try endpoint(machine, Laptop.oldBattery)
    let information = try XCTUnwrap(try battery.information().get())
    XCTAssertEqual(information.unit, .charge)
    XCTAssertNil(information.cycleCount)
    XCTAssertEqual(information.model, "OLD")
    XCTAssertEqual(information.serial, "")

    let reading = try battery.reading().get().reading
    XCTAssertEqual(reading.state, .charging)
    XCTAssertEqual(reading.percent, 50)
    XCTAssertEqual(reading.milliamperes, 1800)
    // 1800 mAh of a 7.6 V battery; 1.8 A at the 8 V it is charged at.
    XCTAssertEqual(reading.remainingMilliwattHours, 13680)
    XCTAssertEqual(reading.milliwatts, 14400)
    XCTAssertEqual(reading.secondsToFull, 3600)
    XCTAssertEqual(reading.healthPercent, 90)
    // It has no trip point.
    XCTAssertThrowsError(try battery.setAlert(atPercent: 10).get())
  }

  func testFirmwareThatAnswersWronglyReadsAsUnknownNotAsBefore() async throws {
    let machine = try Machine()
    _ = try await machine.battery()
    let battery = try endpoint(machine)
    let journal = try machine.manager(Laptop.battery).journal

    // `_BST` returns an integer.
    machine[.fault] = 2
    XCTAssertThrowsError(try battery.refresh().get())
    var reading = try battery.reading().get().reading
    XCTAssertTrue(reading.present)
    XCTAssertEqual(reading.state, .unknown)
    XCTAssertNil(reading.percent)

    // `_BST` stops with a fatal error; a notification has nobody to tell
    // but the log.
    machine[.fault] = 3
    let before = journal.errors
    try machine.raise(.batteryStatus)
    XCTAssertGreaterThan(journal.errors, before)
    XCTAssertNil(try battery.reading().get().reading.percent)

    // Once firmware answers again, so does the battery, with everything
    // read afresh.
    machine[.fault] = 0
    machine[.fullCapacity] = 30000
    try machine.raise(.batteryStatus)
    reading = try battery.reading().get().reading
    XCTAssertEqual(reading.percent, 75)

    // Reserved `_BST` state bits are malformed too, not harmless truthy
    // state. The battery recovers when firmware answers exactly again.
    machine[.state] = 0x10
    XCTAssertThrowsError(try battery.refresh().get())
    machine[.state] = 1
    XCTAssertEqual(try battery.refresh().get().reading.percent, 75)

    // Quantities above the defined positive range are malformed too; only
    // exactly all ones is ACPI's unknown marker.
    machine[.remaining] = 0x8000_0000
    XCTAssertThrowsError(try battery.refresh().get())
    machine[.remaining] = 22500
    XCTAssertEqual(try battery.refresh().get().reading.percent, 75)
  }

  func testTheOlderInformationMethodStandsInForABrokenExtendedOne() async throws {
    let machine = try Machine()
    machine[.fault] = 1
    _ = try await machine.battery()
    let battery = try endpoint(machine)
    XCTAssertEqual(try battery.reading().get().reading.percent, 50)
    let information = try XCTUnwrap(try battery.information().get())
    XCTAssertEqual(information.model, "TW-4S1P")
    XCTAssertNil(information.cycleCount)
  }

  func testAnAlertLevelIsATripPointKeptArmed() async throws {
    let machine = try Machine()
    _ = try await machine.battery()
    let battery = try endpoint(machine)
    XCTAssertEqual(machine[.tripPointsSet], 0)

    try battery.setAlert(atPercent: 20).get()
    XCTAssertEqual(machine[.tripPoint], 9000)
    // A trip point fires once; each reading arms it again.
    let armed = machine[.tripPointsSet]
    machine[.remaining] = 8900
    try machine.raise(.batteryStatus)
    XCTAssertEqual(machine[.tripPoint], 9000)
    XCTAssertGreaterThan(machine[.tripPointsSet], armed)

    // The level follows the capacity.
    machine[.fullCapacity] = 40000
    try machine.raise(.batteryInformation)
    XCTAssertEqual(machine[.tripPoint], 8000)

    XCTAssertThrowsError(try battery.setAlert(atPercent: 101).get())
    XCTAssertEqual(machine[.tripPoint], 8000)

    try battery.setAlert(atPercent: nil).get()
    XCTAssertEqual(machine[.tripPoint], 0)
    let cleared = machine[.tripPointsSet]
    try machine.raise(.batteryStatus)
    XCTAssertEqual(machine[.tripPointsSet], cleared)
  }

  func testWhatHappensAsleepIsSeenOnResume() async throws {
    let machine = try Machine()
    let driver = try await machine.battery()
    let battery = try endpoint(machine)
    let before = try battery.reading().get()

    refused(await driver.suspend(target: .on))
    try await driver.suspend(target: .standby).get()
    refused(await driver.suspend(target: .standby))
    let asleep = machine.evaluations(Laptop.battery)
    machine[.remaining] = 4500
    machine[.batteryPresent] = 1
    try machine.raise(.batteryStatus)
    // Firmware is not run for a device that is suspended.
    XCTAssertEqual(machine.evaluations(Laptop.battery), asleep)
    XCTAssertThrowsError(try battery.refresh().get())
    XCTAssertEqual(try battery.reading().get(), before)

    try await driver.resume().get()
    XCTAssertEqual(try battery.reading().get().reading.percent, 10)
    refused(await driver.resume())
  }

  func testAStoppedDriverAnswersNothingAndRunsNoFirmware() async throws {
    let machine = try Machine()
    let driver = try await machine.battery()
    let battery = try endpoint(machine)
    XCTAssertFalse(driver.diagnostics(topic: "state").isEmpty)
    try await driver.stop(reason: .removed).get()

    let stopped = machine.evaluations(Laptop.battery)
    try machine.raise(.batteryStatus)
    XCTAssertEqual(machine.evaluations(Laptop.battery), stopped)
    XCTAssertThrowsError(try battery.reading().get()) { XCTAssertEqual($0 as? DriverError, .deviceRemoved) }
    XCTAssertThrowsError(try battery.refresh().get())
    XCTAssertThrowsError(try battery.information().get())
    XCTAssertThrowsError(try battery.setAlert(atPercent: 5).get())
    refused(await driver.suspend(target: .standby))
    XCTAssertEqual(driver.diagnostics(topic: "state"), "")
  }

  func testADriverStartsWhileFirmwareCannotAnswerYet() async throws {
    // A battery behind an embedded controller that is not up answers
    // nothing until it is.
    let machine = try Machine()
    machine[.fault] = 3
    _ = try await machine.battery()
    let battery = try endpoint(machine)
    XCTAssertNil(try battery.reading().get().reading.percent)
    machine[.fault] = 0
    try machine.raise(.batteryStatus)
    XCTAssertEqual(try battery.reading().get().reading.percent, 50)
  }
}
