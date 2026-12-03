import HIDInput
import HIDSensors
import HIDSensorsSimulation
import I2CBus
import I2CHID
import I2CHIDSimulation
import TarwinDeviceKit
import TarwinIPC
import XCTest

/// A sensor hub behind HID over I2C: the driver finds out what the device
/// is from its report descriptor and serves it to the sensor service.
final class SensorHubTests: XCTestCase {
  private struct Bench {
    let model: SimulatedI2CHIDDevice
    let environment: DriverTests.Environment
    let manager: DriverTests.Manager
    let driver: I2CHIDDriver

    init(_ configuration: SimulatedI2CHIDConfiguration = Fixtures.sensorHubDevice()) {
      model = SimulatedI2CHIDDevice(configuration)
      environment = DriverTests.Environment(model: model)
      manager = DriverTests.Manager(
        properties: ["acpi.hid": .string("SMO91D0"), "acpi.cid": .string("PNP0C50")], bus: model)
      driver = I2CHIDDriver(environment: environment, port: 70, key: 71)
    }
    func start() async -> Result<Void, DriverError> {
      await driver.start(context: DriverContext(backend: manager), restart: nil)
    }
    @discardableResult func pump() -> Int {
      var deliveries = 0
      while model.interruptAsserted, deliveries < 4096 {
        let before = environment.line.completions
        driver.interruptDelivered()
        deliveries += 1
        if environment.line.completions == before { break }
      }
      return deliveries
    }
    /// The accelerometer's feature report as the device holds it.
    var accelerometer: (reporting: UInt8, power: UInt8, intervalMilliseconds: Int) {
      let report = model.stored(type: 3, reportID: SensorHubFixture.accelerometerReport) ?? []
      guard report.count >= 7 else { return (0xff, 0xff, -1) }
      return (report[1], report[2], (0..<4).reduce(0) { $0 | Int(report[3 + $1]) << (8 * $1) })
    }
    var lightReporting: UInt8 {
      model.stored(type: 3, reportID: SensorHubFixture.lightReport)?[1] ?? 0xff
    }
  }

  /// A consumer per call would start at the ring's beginning each time, so
  /// tests that read twice keep one.
  private final class Reader {
    var consumer: RingEndpoint
    init(_ memory: RingMemory) { consumer = memory.consumer() }
    func samples() -> [SensorSample] {
      var found: [SensorSample] = []
      var record = RingRecord()
      while case .transferred = consumer.pop(into: &record) {
        if let sample = SensorSample(record) { found.append(sample) }
      }
      return found
    }
  }

  func testAHubIsServedToTheSensorServiceAndNotAsAnInputDevice() async throws {
    let bench = Bench()
    try await bench.start().get()
    XCTAssertEqual(bench.model.findings, [])
    XCTAssertNil(bench.manager.registered)
    XCTAssertTrue(bench.environment.listeners.isEmpty)
    let hub = try XCTUnwrap(bench.manager.hub)
    XCTAssertEqual(hub.family, SensorsFamily.familyName)
    XCTAssertEqual(hub.node.rawValue, 9)
    XCTAssertEqual(hub.endpoint.sensors.map(\.kind), [.accelerometer, .ambientLight, .rotationVector])
    XCTAssertTrue(hub.endpoint.sensors[0].wakeCapable)
    XCTAssertFalse(hub.endpoint.sensors[2].wakeCapable)
    XCTAssertEqual(bench.manager.properties["hid.usagePage"], .u64(0x20))
    // The manifest says so too.
    XCTAssertTrue(I2CHIDDriver.manifestEntry.familiesOffered.contains(SensorsFamily.familyName))

    // What the firmware left reporting is switched off until asked for.
    XCTAssertEqual(bench.accelerometer.reporting, 0)
    XCTAssertEqual(bench.lightReporting, 0)
    bench.model.input(SensorHubFixture.acceleration(100, 0, 0))
    let completed = bench.environment.line.completions
    XCTAssertEqual(bench.pump(), 1)
    XCTAssertEqual(bench.environment.line.completions, completed + 1)
    let reader = Reader(try XCTUnwrap(bench.environment.sensorRings.last))
    XCTAssertEqual(reader.samples().count, 0)

    // The sensor service asks the accelerometer for samples.
    let setting = try hub.endpoint.configure(sensor: 0, SensorRequest(rateHz: 50)).get()
    XCTAssertTrue(setting.enabled)
    XCTAssertEqual(setting.intervalMicroseconds, 20_000)
    XCTAssertEqual(try hub.endpoint.setting(sensor: 0).get(), setting)
    XCTAssertEqual(bench.accelerometer.intervalMilliseconds, 20)
    XCTAssertNotEqual(bench.accelerometer.reporting, 0)
    XCTAssertThrowsError(try hub.endpoint.configure(sensor: 7, SensorRequest(rateHz: 1)).get())

    bench.model.advance(milliseconds: 20)
    bench.model.input(SensorHubFixture.acceleration(100, 0, -250, milliseconds: 20))
    bench.model.input(SensorHubFixture.illuminance(3000))
    XCTAssertEqual(bench.pump(), 2)
    let samples = reader.samples()
    XCTAssertEqual(samples.count, 1)
    XCTAssertEqual(samples.first?.kind, .accelerometer)
    XCTAssertEqual(samples.first?.sensor, 0)
    let values = samples.first?.values ?? []
    XCTAssertEqual(values.count, 3)
    if values.count == 3 {
      XCTAssertEqual(values[0], 9.80665, accuracy: 1e-4)
      XCTAssertEqual(values[1], 0)
      XCTAssertEqual(values[2], -2.5 * 9.80665, accuracy: 1e-4)
    }
    XCTAssertEqual(bench.environment.sensorSignals, 1)
    XCTAssertEqual(bench.environment.signals, 0)
    XCTAssertFalse(bench.model.interruptAsserted)
    XCTAssertEqual(bench.model.findings, [])
  }

  func testAnInputDeviceStillGoesToTheInputService() async throws {
    let bench = Bench(Fixtures.touchpadDevice())
    try await bench.start().get()
    XCTAssertNil(bench.manager.hub)
    XCTAssertEqual(bench.manager.registered?.family, "Input")
    XCTAssertTrue(bench.environment.sensorRings.isEmpty)
  }

  func testAHubWithoutARingOrAFamilyIsLeftQuiet() async throws {
    let ringless = Bench()
    ringless.environment.refuseStreams = true
    var result = await ringless.start()
    XCTAssertThrowsError(try result.get())
    XCTAssertNil(ringless.manager.hub)

    let refused = Bench()
    refused.manager.refuseRegistration = true
    result = await refused.start()
    XCTAssertThrowsError(try result.get())
    XCTAssertNil(refused.manager.hub)
    XCTAssertTrue(refused.model.asleep)
    XCTAssertEqual(refused.accelerometer.reporting, 0)
    XCTAssertEqual(refused.model.findings, [])
  }

  func testSleepWithoutAWakeSensorSwitchesEverythingOffAndResumePutsItBack() async throws {
    let bench = Bench()
    try await bench.start().get()
    let hub = try XCTUnwrap(bench.manager.hub).endpoint
    _ = try hub.configure(sensor: 0, SensorRequest(rateHz: 50)).get()
    _ = try hub.configure(sensor: 1, SensorRequest(rateHz: 1)).get()
    let reader = Reader(try XCTUnwrap(bench.environment.sensorRings.last))

    try await bench.driver.suspend(target: .standby).get()
    XCTAssertTrue(bench.model.asleep)
    XCTAssertEqual(bench.accelerometer.reporting, 0)
    XCTAssertEqual(bench.lightReporting, 0)
    // Nothing is asked of a sleeping hub.
    let before = bench.model.transactions
    XCTAssertThrowsError(try hub.configure(sensor: 0, SensorRequest(rateHz: 10)).get())
    XCTAssertEqual(bench.model.transactions, before)

    try await bench.driver.resume().get()
    XCTAssertFalse(bench.model.asleep)
    XCTAssertNotEqual(bench.accelerometer.reporting, 0)
    XCTAssertEqual(bench.accelerometer.intervalMilliseconds, 20)
    XCTAssertNotEqual(bench.lightReporting, 0)
    bench.model.input(SensorHubFixture.illuminance(1234))
    XCTAssertEqual(bench.pump(), 1)
    let samples = reader.samples()
    XCTAssertEqual(samples.map(\.kind), [.ambientLight])
    XCTAssertEqual(samples.first?.values.first ?? 0, 123.4, accuracy: 1e-3)
    XCTAssertEqual(bench.model.findings, [])
  }

  func testAWakeSensorKeepsTheHubOnThroughSleepAndItsSampleIsServedOnResume() async throws {
    let bench = Bench()
    try await bench.start().get()
    let hub = try XCTUnwrap(bench.manager.hub).endpoint
    // The orientation sensor cannot wake the system: asking is refused.
    XCTAssertThrowsError(try hub.configure(sensor: 2, SensorRequest(rateHz: 1, wake: true)).get())
    _ = try hub.configure(sensor: 0, SensorRequest(rateHz: 10, wake: true)).get()
    _ = try hub.configure(sensor: 1, SensorRequest(rateHz: 1)).get()
    let awake = bench.accelerometer
    let reader = Reader(try XCTUnwrap(bench.environment.sensorRings.last))

    try await bench.driver.suspend(target: .standby).get()
    // The device is not put in its sleep state: the accelerometer reports
    // on, in the power state that lets it wake the system; the light
    // sensor is off.
    XCTAssertFalse(bench.model.asleep)
    XCTAssertEqual(bench.accelerometer.reporting, awake.reporting)
    XCTAssertNotEqual(bench.accelerometer.power, awake.power)
    XCTAssertEqual(bench.lightReporting, 0)

    // The motion that wakes the system: delivered, left masked, not read.
    bench.model.input(SensorHubFixture.acceleration(0, 0, 100))
    let completed = bench.environment.line.completions
    let before = bench.model.transactions
    XCTAssertEqual(bench.pump(), 1)
    XCTAssertEqual(bench.environment.line.completions, completed)
    XCTAssertEqual(bench.model.transactions, before)
    XCTAssertEqual(reader.samples().count, 0)

    try await bench.driver.resume().get()
    XCTAssertEqual(bench.environment.line.completions, completed + 1)
    XCTAssertEqual(reader.samples().map(\.kind), [.accelerometer])
    XCTAssertEqual(bench.accelerometer.power, awake.power)
    XCTAssertNotEqual(bench.lightReporting, 0)
    XCTAssertEqual(bench.model.findings, [])
  }

  func testAHubThatResetsItselfGetsEveryRequestAgain() async throws {
    let bench = Bench()
    try await bench.start().get()
    let hub = try XCTUnwrap(bench.manager.hub).endpoint
    _ = try hub.configure(sensor: 0, SensorRequest(rateHz: 50)).get()
    bench.model.resetItself()
    // As the firmware leaves it: the accelerometer every 50 ms, the light
    // sensor reporting though nobody asked.
    XCTAssertEqual(bench.accelerometer.intervalMilliseconds, 50)
    XCTAssertEqual(bench.lightReporting, 1)
    XCTAssertEqual(bench.pump(), 1)
    XCTAssertEqual(bench.accelerometer.intervalMilliseconds, 20)
    XCTAssertNotEqual(bench.accelerometer.reporting, 0)
    XCTAssertEqual(bench.lightReporting, 0)
    XCTAssertEqual(bench.model.findings, [])
  }

  func testStoppingSwitchesTheSensorsOffAndARemovedHubAnswersSo() async throws {
    let bench = Bench()
    try await bench.start().get()
    let hub = try XCTUnwrap(bench.manager.hub).endpoint
    _ = try hub.configure(sensor: 0, SensorRequest(rateHz: 50, wake: true)).get()
    // Stopped while the system sleeps with the hub left on for its sensor.
    try await bench.driver.suspend(target: .standby).get()
    XCTAssertFalse(bench.model.asleep)
    try await bench.driver.stop(reason: .unbind).get()
    XCTAssertEqual(bench.accelerometer.reporting, 0)
    XCTAssertTrue(bench.model.asleep)
    XCTAssertEqual(bench.model.findings, [])
    XCTAssertThrowsError(try hub.configure(sensor: 0, SensorRequest(rateHz: 1)).get()) {
      XCTAssertEqual($0 as? DriverError, .deviceRemoved)
    }

    let gone = Bench()
    try await gone.start().get()
    let endpoint = try XCTUnwrap(gone.manager.hub).endpoint
    gone.model.remove()
    XCTAssertThrowsError(try endpoint.configure(sensor: 0, SensorRequest(rateHz: 50)).get()) {
      XCTAssertEqual($0 as? DriverError, .deviceRemoved)
    }
    let before = gone.model.transactions
    XCTAssertThrowsError(try endpoint.configure(sensor: 0, SensorRequest(rateHz: 50)).get())
    XCTAssertEqual(gone.model.transactions, before)
    try await gone.driver.stop(reason: .removed).get()
  }

  /// A hub whose answers are damaged on the wire: the driver neither traps
  /// nor puts anything on the ring that is not a sample.
  func testAHubThatLiesNeverPutsANonSampleOnTheRing() async throws {
    for seed in 0..<40 {
      let bench = Bench()
      let salt = UInt64(seed)
      bench.model.tamper { write, answer in
        var generator = Lehmer(state: salt &* 0x9e37_79b9 &+ UInt64(write.count) &+ UInt64(answer.count))
        var changed = answer
        for index in changed.indices where generator.next() % 5 == 0 {
          changed[index] = UInt8(truncatingIfNeeded: generator.next())
        }
        return changed
      }
      guard case .success = await bench.start(), let hub = bench.manager.hub?.endpoint else {
        continue
      }
      for index in hub.sensors.indices { _ = hub.configure(sensor: index, SensorRequest(rateHz: 50)) }
      guard let memory = bench.environment.sensorRings.last else { continue }
      var consumer = memory.consumer()
      for round in 0..<60 {
        bench.model.input(SensorHubFixture.acceleration(round, -round, 7, milliseconds: round))
        bench.model.input(SensorHubFixture.illuminance(round))
        bench.pump()
        var record = RingRecord()
        while case .transferred = consumer.pop(into: &record) {
          XCTAssertNotNil(SensorSample(record), "seed \(seed)")
        }
      }
      _ = await bench.driver.stop(reason: .unbind)
    }
  }

  // MARK: Cost

  /// One sample costs one bus transaction, however many came before.
  func testSampleCostStaysFlat() async throws {
    let bench = Bench()
    try await bench.start().get()
    let hub = try XCTUnwrap(bench.manager.hub).endpoint
    _ = try hub.configure(sensor: 0, SensorRequest(rateHz: 200)).get()
    let reader = Reader(try XCTUnwrap(bench.environment.sensorRings.last))
    var delivered = 0
    func cost(_ reports: Int) -> (transactions: Int, seconds: Double) {
      let before = bench.model.transactions
      let clock = ContinuousClock()
      let start = clock.now
      for index in 0..<reports {
        bench.model.input(SensorHubFixture.acceleration(index % 1000, 7, -3, milliseconds: index * 5))
        bench.driver.interruptDelivered()
        if index % 16 == 15 { delivered += reader.samples().count }
      }
      let elapsed = clock.now - start
      let seconds =
        Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) * 1e-18
      return (bench.model.transactions - before, seconds)
    }
    let small = cost(1000)
    let large = cost(100_000)
    delivered += reader.samples().count
    XCTAssertEqual(small.transactions, 1000)
    XCTAssertEqual(large.transactions, 100_000)
    XCTAssertEqual(delivered, 101_000)
    print("i2c-hid: \(Int(large.seconds / 100_000 * 1e9)) ns per sensor sample over 100000 samples")
  }
}
