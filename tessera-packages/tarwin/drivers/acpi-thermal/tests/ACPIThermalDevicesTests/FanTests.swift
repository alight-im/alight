import ACPIPowerDevices
import ACPIThermalDevices
import ACPIThermalFirmware
import PlatformDevices
import TarwinDeviceKit
import XCTest

final class FanTests: XCTestCase {
  func testAFanSaysWhatItIsAndHowItIsSet() async throws {
    let machine = try Machine()
    let states = try await machine.fan(Desktop.fan0).information().get()
    XCTAssertEqual(states.control, .states)
    XCTAssertTrue(states.lowSpeedNotification)
    // The curve, slowest first, with the trip points firmware names.
    XCTAssertEqual(states.states.map(\.control), [0, 40, 100])
    XCTAssertEqual(states.states.map(\.tripPoint), [nil, 1, 0])
    XCTAssertEqual(states.states.map(\.revolutionsPerMinute), [0, 1800, 4200])
    XCTAssertEqual(states.states.last?.noise, 420)
    XCTAssertEqual(states.states.last?.milliwatts, 3200)

    let percent = try await machine.fan(Desktop.fan1).information().get()
    XCTAssertEqual(percent.control, .percent(step: 10))
    XCTAssertFalse(percent.lowSpeedNotification)
    XCTAssertTrue(percent.states.isEmpty)

    let power = try await machine.fan(Desktop.fan2).information().get()
    XCTAssertEqual(power.control, .power)

    let registered = try machine.manager(Desktop.fan0).registered[ThermalFamily.familyName]
    guard case .coolingDevice(let endpoint)? = registered as? ThermalImplementation else {
      return XCTFail("not registered as a cooling device")
    }
    XCTAssertEqual(try endpoint.information().get(), states)
  }

  func testAFanWithStatesIsPutInTheStateOfTheTripPointReached() async throws {
    let machine = try Machine()
    let fan = try await machine.fan(Desktop.fan0)
    try fan.setCooling(.active(tripPoint: 1, step: 1, of: 2)).get()
    XCTAssertEqual(machine[.fan0Level], 40)
    try fan.setCooling(.active(tripPoint: 0, step: 2, of: 2)).get()
    XCTAssertEqual(machine[.fan0Level], 100)
    try fan.setCooling(.off).get()
    XCTAssertEqual(machine[.fan0Level], 0)
    try fan.setCooling(.maximum).get()
    XCTAssertEqual(machine[.fan0Level], 100)
    XCTAssertEqual(machine[.fan0Sets], 4)
    XCTAssertTrue(try XCTUnwrap(fan.request) == (.maximum, true))
  }

  func testAFanSaysWhatItIsDoing() async throws {
    let machine = try Machine()
    let fan = try await machine.fan(Desktop.fan0)
    var sampled = try fan.reading().get()
    XCTAssertEqual(sampled.reading.level, 0)
    XCTAssertEqual(sampled.reading.running, false)

    // Setting it reads it back, and whoever reads the fan is told.
    let changes = machine.changes(Desktop.fan0)
    machine[.fan0Speed] = 1750
    try fan.setCooling(.active(tripPoint: 1, step: 1, of: 2)).get()
    let set = try fan.reading().get()
    XCTAssertEqual(set.reading.level, 40)
    XCTAssertEqual(set.reading.revolutionsPerMinute, 1750)
    XCTAssertEqual(set.reading.running, true)
    XCTAssertGreaterThan(set.generation, sampled.generation)
    XCTAssertEqual(machine.changes(Desktop.fan0), changes + 1)

    // Reading costs firmware nothing; refreshing asks it once.
    let evaluations = machine.evaluations(Desktop.fan0)
    _ = try fan.reading().get()
    XCTAssertEqual(machine.evaluations(Desktop.fan0), evaluations)
    machine[.fan0Speed] = 1790
    sampled = try fan.refresh().get()
    XCTAssertEqual(sampled.reading.revolutionsPerMinute, 1790)
    XCTAssertEqual(machine.evaluations(Desktop.fan0), evaluations + 1)

    // Firmware says the speed is not what it should be.
    machine[.fan0Speed] = 300
    XCTAssertEqual(try machine.raise(.fanSpeedChanged), [])
    XCTAssertEqual(try fan.reading().get().reading.revolutionsPerMinute, 300)

    // A notification ACPI does not define for a fan evaluates nothing.
    let beforeUnknown = machine.evaluations(Desktop.fan0)
    fan.notified(0x81)
    XCTAssertEqual(machine.evaluations(Desktop.fan0), beforeUnknown)
  }

  func testAFanSetInPercentMovesInItsSteps() async throws {
    let machine = try Machine()
    let fan = try await machine.fan(Desktop.fan1)
    try fan.setCooling(.active(tripPoint: 0, step: 1, of: 3)).get()
    // A third, in the next step of ten up.
    XCTAssertEqual(machine[.fan1Level], 40)
    XCTAssertEqual(try fan.reading().get().reading.level, 40)
    // Firmware does not know this fan's speed: it runs if it is set to.
    XCTAssertNil(try fan.reading().get().reading.revolutionsPerMinute)
    XCTAssertEqual(try fan.reading().get().reading.running, true)
    try fan.setCooling(.active(tripPoint: 0, step: 3, of: 3)).get()
    XCTAssertEqual(machine[.fan1Level], 100)
    try fan.setCooling(.off).get()
    XCTAssertEqual(machine[.fan1Level], 0)
    XCTAssertEqual(try fan.reading().get().reading.running, false)
    try fan.setCooling(.maximum).get()
    XCTAssertEqual(machine[.fan1Level], 100)
    // A relationship-table maximum is never crossed by rounding up.
    try fan.setCooling(.activeLimited(tripPoint: 0, percentLimit: 55)).get()
    XCTAssertEqual(machine[.fan1Level], 50)
    try fan.setCooling(.activeLimited(tripPoint: 0, percentLimit: 5)).get()
    XCTAssertEqual(machine[.fan1Level], 0)
  }

  func testAFanWithNoMethodsIsSetByItsPower() async throws {
    let machine = try Machine()
    let fan = try await machine.fan(Desktop.fan2)
    let supply = try machine.manager(Desktop.fan2).supply
    // Nobody has set it: nothing says whether it runs.
    XCTAssertNil(try fan.reading().get().reading.running)
    try fan.setCooling(.active(tripPoint: 1, step: 1, of: 1)).get()
    XCTAssertEqual(supply.states.last, .on)
    XCTAssertEqual(try fan.reading().get().reading.running, true)
    try fan.setCooling(.off).get()
    XCTAssertEqual(supply.states.last, .off)
    XCTAssertEqual(try fan.reading().get().reading.running, false)
    try fan.setCooling(.maximum).get()
    XCTAssertEqual(supply.states.last, .on)

    supply.refuse = true
    refused(fan.setCooling(.off))
    XCTAssertTrue(try XCTUnwrap(fan.request) == (.off, false))
    XCTAssertEqual(try fan.reading().get().reading.running, true)
  }

  func testAFanKeepsToWhatItWasAskedAcrossSleep() async throws {
    let machine = try Machine()
    let fan = try await machine.fan(Desktop.fan0)
    try fan.setCooling(.active(tripPoint: 1, step: 1, of: 2)).get()
    try await fan.suspend(target: .standby).get()
    refused(fan.refresh())

    // Sleep leaves the fan anywhere; waking sets it again.
    machine[.fan0Level] = 0
    let sets = machine[.fan0Sets]
    try await fan.resume().get()
    XCTAssertEqual(machine[.fan0Level], 40)
    XCTAssertEqual(machine[.fan0Sets], sets + 1)

    // What is asked during sleep is done on the way out of it.
    try await fan.suspend(target: .standby).get()
    try fan.setCooling(.maximum).get()
    XCTAssertEqual(machine[.fan0Level], 40)
    XCTAssertTrue(try XCTUnwrap(fan.request) == (.maximum, false))
    try await fan.resume().get()
    XCTAssertEqual(machine[.fan0Level], 100)
    XCTAssertTrue(try XCTUnwrap(fan.request) == (.maximum, true))
    refused(await fan.resume())
    refused(await fan.suspend(target: .on))
  }

  func testAFanNobodyHasSetIsLeftAloneOnWaking() async throws {
    let machine = try Machine()
    let fan = try await machine.fan(Desktop.fan0)
    try await fan.suspend(target: .standby).get()
    try await fan.resume().get()
    XCTAssertEqual(machine[.fan0Sets], 0)
  }

  func testAFanWhoseDriverStopsIsLeftRunning() async throws {
    let machine = try Machine()
    let fan = try await machine.fan(Desktop.fan0)
    try fan.setCooling(.off).get()
    try await fan.stop(reason: .unbind).get()
    XCTAssertEqual(machine[.fan0Level], 100)
    refused(fan.setCooling(.off))
    refused(fan.reading())
    refused(fan.information())

    let power = try await machine.fan(Desktop.fan2)
    try await power.stop(reason: .shutdown).get()
    XCTAssertEqual(try machine.manager(Desktop.fan2).supply.states.last, .on)

    // A fan that is gone is not there to be set.
    let gone = try await machine.fan(Desktop.fan1)
    try await gone.stop(reason: .removed).get()
    XCTAssertEqual(machine[.fan1Level], 0)
  }

  func testAFanFirmwareFailsToSetSaysSo() async throws {
    let machine = try Machine()
    let fan = try await machine.fan(Desktop.fan0)
    machine[.fault] = Desktop.Fault.fanSetFails.rawValue
    refused(fan.setCooling(.maximum))
    XCTAssertTrue(try XCTUnwrap(fan.request) == (.maximum, false))
    XCTAssertEqual(machine[.fan0Level], 0)
    XCTAssertGreaterThan(try machine.manager(Desktop.fan0).journal.errors, 0)
    machine[.fault] = 0
    try fan.setCooling(.maximum).get()
    XCTAssertEqual(machine[.fan0Level], 100)
  }

  func testAFanThatCannotBeReadCanStillBeSet() async throws {
    let machine = try Machine()
    let fan = try await machine.fan(Desktop.fan0)
    machine[.fault] = Desktop.Fault.fanStatusMalformed.rawValue
    refused(fan.refresh())
    let reading = try fan.reading().get().reading
    XCTAssertNil(reading.level)
    XCTAssertNil(reading.running)
    try fan.setCooling(.maximum).get()
    XCTAssertEqual(machine[.fan0Level], 100)
    machine[.fault] = 0
    XCTAssertEqual(try fan.refresh().get().reading.level, 100)
  }

  func testWhatMalformedFirmwareSaysOfAFanIsRefused() async throws {
    func start(_ objects: [String: Result<ACPIObject, DriverError>]) async
      -> (ACPIFanDriver, Result<Void, DriverError>, Scripted)
    {
      let environment = Environment()
      let manager = Manager(id: 7, properties: ["acpi.hid": .string("PNP0C0B")])
      let methods = Scripted(objects)
      environment.methods[manager.handle] = methods
      let driver = ACPIFanDriver(environment: environment)
      return (driver, await driver.start(context: manager.context, restart: nil), methods)
    }
    let set: Result<ACPIObject, DriverError> = .success(.none)
    let state: ACPIObject = .package([1, 2, 3, 4, 5].map { .integer($0) })
    let information: Result<ACPIObject, DriverError> = .success(
      .package([.integer(0), .integer(0), .integer(0), .integer(0)]))
    let curve: Result<ACPIObject, DriverError> = .success(.package([.integer(0), state]))
    let status: Result<ACPIObject, DriverError> = .success(
      .package([.integer(0), .integer(0), .integer(0)]))
    func advanced(
      fif: Result<ACPIObject, DriverError> = information,
      fps: Result<ACPIObject, DriverError> = curve
    ) -> [String: Result<ACPIObject, DriverError>] {
      ["_FIF": fif, "_FPS": fps, "_FSL": set, "_FST": status]
    }
    let duplicateTrip: ACPIObject = .package([.integer(0), state, state])
    let reservedTrip: ACPIObject = .package([
      .integer(0),
      .package([.integer(1), .integer(10), .integer(3), .integer(4), .integer(5)]),
    ])
    let badFineStep: ACPIObject = .package([.integer(0), .integer(1), .integer(10), .integer(0)])
    let badFineControl: ACPIObject = .package([
      .integer(0),
      .package([.integer(101), .integer(0xffffffff), .integer(3), .integer(4), .integer(5)]),
    ])
    let fineInformation: Result<ACPIObject, DriverError> = .success(
      .package([.integer(0), .integer(1), .integer(1), .integer(0)]))
    let malformed: [[String: Result<ACPIObject, DriverError>]] = [
      ["_FIF": .success(.integer(1)), "_FSL": set],
      ["_FIF": .success(.package([.integer(0), .integer(1)])), "_FSL": set],
      ["_FPS": .success(.package([])), "_FSL": set],
      ["_FPS": .success(.package([.integer(0), .integer(7)])), "_FSL": set],
      ["_FPS": .success(.package([.integer(0), .package([.integer(1)])])), "_FSL": set],
      [
        "_FPS": .success(
          .package([.integer(0)] + Array(repeating: state, count: ThermalLimits.fanStates + 1))),
        "_FSL": set,
      ],
      ["_FIF": .failure(.deviceNotResponding)],
      advanced(fif: .success(.package([.integer(1), .integer(0), .integer(0), .integer(0)]))),
      advanced(fps: .success(.package([.integer(1), state]))),
      advanced(fps: .success(duplicateTrip)),
      advanced(fps: .success(reservedTrip)),
      advanced(fif: .success(badFineStep), fps: .success(.package([.integer(0)]))),
      advanced(fif: fineInformation, fps: .success(badFineControl)),
    ]
    for objects in malformed { refused(await start(objects).1) }

    // A curve with nothing to set it by is still the fan's curve; the fan
    // is set by power.
    let (driver, started, methods) = await start(["_FPS": .success(.package([.integer(0), state]))])
    try started.get()
    XCTAssertEqual(try driver.information().get().control, .power)
    XCTAssertEqual(try driver.information().get().states.count, 1)
    try driver.setCooling(.maximum).get()
    XCTAssertNil(methods.last("_FSL"))

    // ACPI permits advanced control only when all four advanced methods
    // exist. A partial one is ACPI 1.0 power control even when `_FSL` is
    // present.
    var partial = advanced()
    partial.removeValue(forKey: "_FST")
    let (partialDriver, partialStarted, partialMethods) = await start(partial)
    try partialStarted.get()
    XCTAssertEqual(try partialDriver.information().get().control, .power)
    try partialDriver.setCooling(.maximum).get()
    XCTAssertNil(partialMethods.last("_FSL"))
  }

  func testAFanWithNoStateForATripPointClimbsItsCurveInEqualParts() async throws {
    func curve(_ controls: [UInt64], speeds: Bool = true) throws -> FanInformation {
      let environment = Environment()
      let manager = Manager(id: 7, properties: ["acpi.hid": .string("PNP0C0B")])
      environment.methods[manager.handle] = Scripted([
        "_FIF": .success(.package([.integer(0), .integer(0), .integer(0), .integer(0)])),
        "_FSL": .success(.none),
        "_FST": .success(.package([.integer(0), .integer(0), .integer(0)])),
        "_FPS": .success(
          .package(
            [.integer(0)]
              + controls.enumerated().map { index, control in
                .package([
                  .integer(control), .integer(0xFFFF_FFFF),
                  .integer(speeds ? UInt64(5000 - index * 100) : 0xFFFF_FFFF), .integer(0),
                  .integer(0),
                ])
              })),
      ])
      let driver = ACPIFanDriver(environment: environment)
      let done = expectation(description: "started")
      nonisolated(unsafe) var result: Result<Void, DriverError>?
      Task {
        result = await driver.start(context: manager.context, restart: nil)
        done.fulfill()
      }
      wait(for: [done], timeout: 10)
      try XCTUnwrap(result).get()
      return try driver.information().get()
    }
    // Firmware lists the fastest first here: the curve is by speed.
    let fan = try curve([9, 7, 5, 3, 1])
    XCTAssertEqual(fan.states.map(\.control), [1, 3, 5, 7, 9])
    XCTAssertEqual(fan.level(for: .off), 0)
    XCTAssertEqual(fan.level(for: .maximum), 9)
    XCTAssertEqual(fan.level(for: .active(tripPoint: 1, step: 1, of: 2)), 5)
    XCTAssertEqual(fan.level(for: .active(tripPoint: 0, step: 2, of: 2)), 9)
    XCTAssertEqual(fan.level(for: .active(tripPoint: 3, step: 1, of: 4)), 3)
    // Opaque control values are scaled along firmware's ordered curve.
    XCTAssertEqual(fan.level(for: .activeLimited(tripPoint: 0, percentLimit: 0)), 0)
    XCTAssertEqual(fan.level(for: .activeLimited(tripPoint: 0, percentLimit: 49)), 3)
    XCTAssertEqual(fan.level(for: .activeLimited(tripPoint: 0, percentLimit: 50)), 5)
    XCTAssertEqual(fan.level(for: .activeLimited(tripPoint: 0, percentLimit: 100)), 9)
    // More trip points than states: one reached never leaves the fan off,
    // and more reached never slow it down.
    var last: UInt32 = 0
    for step in UInt8(1)...10 {
      let level = try XCTUnwrap(fan.level(for: .active(tripPoint: 10 - step, step: step, of: 10)))
      XCTAssertGreaterThan(level, 1)
      XCTAssertGreaterThanOrEqual(level, last)
      last = level
    }
    XCTAssertEqual(last, 9)
    // With no speeds, the control values order the curve.
    XCTAssertEqual(try curve([30, 10, 20], speeds: false).states.map(\.control), [10, 20, 30])
    // One state is all the fan has.
    XCTAssertEqual(try curve([4]).level(for: .active(tripPoint: 0, step: 1, of: 3)), 4)
  }
}
