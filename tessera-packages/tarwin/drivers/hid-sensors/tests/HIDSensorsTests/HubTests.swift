import HIDInput
import HIDSensors
import TarwinDeviceKit
import TarwinIPC
import XCTest

private let g: Float = 9.80665

final class HIDSensorLayoutTests: XCTestCase {
  func testFindsEachSensorOfAHub() throws {
    let descriptor = try HIDReportDescriptor(bytes: Fixtures.hub())
    XCTAssertTrue(HIDSensorLayout.describesSensors(descriptor))
    let layout = HIDSensorLayout(descriptor)
    XCTAssertEqual(layout.sensors.map(\.kind), [.accelerometer, .ambientLight, .rotationVector])
    XCTAssertEqual(layout.unserved, [])
    for (index, sensor) in layout.sensors.enumerated() {
      XCTAssertEqual(layout.sensor(forInputReport: sensor.inputReportID), index)
    }
    XCTAssertNil(layout.sensor(forInputReport: 9))
    XCTAssertEqual(layout.sensors[0].featureReportID, Fixtures.accelerometerReport)
    XCTAssertNil(layout.sensors[2].featureReportID)
  }

  func testAnInputDeviceIsNotASensorHub() throws {
    // HID 1.11 Appendix E.10: the boot mouse.
    let mouse: [UInt8] = [
      0x05, 0x01, 0x09, 0x02, 0xa1, 0x01, 0x09, 0x01, 0xa1, 0x00, 0x05, 0x09, 0x19, 0x01, 0x29,
      0x03, 0x15, 0x00, 0x25, 0x01, 0x95, 0x03, 0x75, 0x01, 0x81, 0x02, 0x95, 0x01, 0x75, 0x05,
      0x81, 0x01, 0x05, 0x01, 0x09, 0x30, 0x09, 0x31, 0x15, 0x81, 0x25, 0x7f, 0x75, 0x08, 0x95,
      0x02, 0x81, 0x06, 0xc0, 0xc0,
    ]
    let descriptor = try HIDReportDescriptor(bytes: mouse)
    XCTAssertFalse(HIDSensorLayout.describesSensors(descriptor))
    XCTAssertTrue(HIDSensorLayout(descriptor).sensors.isEmpty)
    XCTAssertNotNil(bringUpError(SimulatedHub(descriptor: mouse)))
  }

  func testASensorInAnUnknownUnitOrOfAnUnknownTypeIsLeftOut() throws {
    // Readings in a unit the driver has no conversion for (0x12, radians),
    // and a custom sensor (0xe1) where the orientation sensor was.
    let descriptor = try HIDReportDescriptor(
      bytes: Fixtures.hub(accelerationUnit: 0x12, lastType: 0xe1))
    let layout = HIDSensorLayout(descriptor)
    XCTAssertEqual(layout.sensors.map(\.kind), [.ambientLight])
    XCTAssertEqual(layout.unserved.map(\.type.id), [0x73, 0xe1])
    XCTAssertNil(layout.sensor(forInputReport: Fixtures.accelerometerReport))
  }

  func testTheSameReadingsInAnotherUnitScaleToTheSameSample() throws {
    // 0xe011: the usage tables' metres per second squared.
    let memory = RingMemory()
    var hub = try HIDSensorHub(
      transport: SimulatedHub(descriptor: Fixtures.hub(accelerationUnit: 0xe011)),
      writer: memory.writer())
    var consumer = memory.consumer()
    _ = try hub.configure(sensor: 0, SensorRequest(rateHz: 50)).get()
    _ = try hub.received(Fixtures.acceleration(100, 0, -250), timestampNanoseconds: 1).get()
    var record = RingRecord()
    guard case .transferred = consumer.pop(into: &record) else { return XCTFail("no sample") }
    XCTAssertEqual(SensorSample(record)?.values, [1, 0, -2.5])
  }
}

final class HIDSensorHubTests: XCTestCase {
  private func samples(_ consumer: inout RingEndpoint) -> [SensorSample] {
    var found: [SensorSample] = []
    var record = RingRecord()
    while case .transferred = consumer.pop(into: &record) {
      if let sample = SensorSample(record) { found.append(sample) } else { XCTFail("bad record") }
    }
    return found
  }

  func testBringUpSwitchesEverySensorOffAndReadsWhatEachDeclares() throws {
    let hub = try HIDSensorHub(transport: SimulatedHub(), writer: RingMemory().writer())
    // The firmware left the accelerometer and the light sensor reporting.
    XCTAssertEqual(hub.transport.reporting, 0)
    XCTAssertEqual(hub.transport.power, 5)
    XCTAssertEqual(hub.transport.lightReporting, 0)

    XCTAssertEqual(hub.sensors.map(\.index), [0, 1, 2])
    let accelerometer = hub.sensors[0]
    XCTAssertEqual(accelerometer.maximum, 16 * g, accuracy: 1e-3)
    XCTAssertEqual(accelerometer.minimum, -16 * g, accuracy: 1e-3)
    XCTAssertEqual(accelerometer.resolution, 0.01 * g, accuracy: 1e-6)
    XCTAssertEqual(accelerometer.minimumIntervalMicroseconds, 4000)
    XCTAssertGreaterThan(accelerometer.maximumReportLatencyNanoseconds, 0)
    XCTAssertFalse(accelerometer.wakeCapable)
    // The light sensor's reporting state can be "all events, wake".
    XCTAssertTrue(hub.sensors[1].wakeCapable)
    XCTAssertEqual(hub.sensors[1].maximumReportLatencyNanoseconds, 0)
    XCTAssertEqual(hub.sensors[1].maximum, 6553.5, accuracy: 1e-2)
    // No properties: the range is the reading's own.
    XCTAssertEqual(hub.sensors[2].maximum, 1, accuracy: 1e-6)
    XCTAssertEqual(hub.sensors[2].maximumIntervalMicroseconds, 0)
    for index in hub.sensors.indices {
      XCTAssertEqual(try hub.setting(sensor: index).get(), .off)
    }
  }

  func testConfigureSetsTheSensorAndReportsWhatItTook() throws {
    var hub = try HIDSensorHub(transport: SimulatedHub(), writer: RingMemory().writer())
    // 100 Hz is 10 ms; this sensor only does multiples of 4 ms.
    let setting = try hub.configure(
      sensor: 0, SensorRequest(rateHz: 100, maxReportLatencyNanoseconds: 5_000_000_000)
    ).get()
    XCTAssertEqual(setting.intervalMicroseconds, 12_000)
    XCTAssertEqual(setting.reportLatencyNanoseconds, 2_000_000_000)
    XCTAssertTrue(setting.enabled)
    XCTAssertEqual(try hub.setting(sensor: 0).get(), setting)
    XCTAssertEqual(hub.transport.reporting, 1)
    XCTAssertEqual(hub.transport.power, 1)
    XCTAssertEqual(hub.transport.intervalMilliseconds, 12)
    // Every sample, not only those that moved a quarter of a g.
    XCTAssertEqual(hub.transport.sensitivity, 0)
    // What the driver does not own is as it was.
    let report = hub.transport.features[Fixtures.accelerometerReport]!
    XCTAssertEqual(Array(report[15...]), Fixtures.little(1600, bytes: 2)
      + Fixtures.little(-1600, bytes: 2) + Fixtures.little(1, bytes: 2))

    // Faster than the sensor can go: its fastest.
    XCTAssertEqual(
      try hub.configure(sensor: 0, SensorRequest(rateHz: 100_000)).get().intervalMicroseconds,
      4000)

    XCTAssertEqual(try hub.configure(sensor: 0, .off).get(), .off)
    XCTAssertEqual(hub.transport.reporting, 0)
    XCTAssertEqual(hub.transport.power, 5)
  }

  func testConfigureRefusesWhatTheHubCannotDo() throws {
    var hub = try HIDSensorHub(transport: SimulatedHub(), writer: RingMemory().writer())
    let writes = hub.transport.writes
    XCTAssertThrowsError(try hub.configure(sensor: 3, SensorRequest(rateHz: 10)).get())
    XCTAssertThrowsError(try hub.configure(sensor: -1, SensorRequest(rateHz: 10)).get())
    XCTAssertThrowsError(try hub.setting(sensor: 3).get())
    // The accelerometer cannot report while the system sleeps.
    XCTAssertThrowsError(try hub.configure(sensor: 0, SensorRequest(rateHz: 10, wake: true)).get())
    XCTAssertEqual(hub.transport.writes, writes)
    XCTAssertEqual(try hub.setting(sensor: 0).get(), .off)
  }

  func testAReportBecomesASampleOnlyWhenItIsOne() throws {
    let memory = RingMemory()
    var hub = try HIDSensorHub(transport: SimulatedHub(), writer: memory.writer(hub: 7))
    var consumer = memory.consumer()

    // Nobody asked: a sensor that reports anyway is not passed on.
    XCTAssertEqual(
      hub.received(Fixtures.acceleration(100, 0, 0), timestampNanoseconds: 10).failure, .disabled)
    _ = try hub.configure(sensor: 0, SensorRequest(rateHz: 50)).get()
    _ = try hub.configure(sensor: 1, SensorRequest(rateHz: 1)).get()
    _ = try hub.configure(sensor: 2, SensorRequest(rateHz: 50)).get()

    XCTAssertNil(hub.received(Fixtures.acceleration(100, -50, 0), timestampNanoseconds: 20).failure)
    XCTAssertNil(hub.received(Fixtures.illuminance(3215), timestampNanoseconds: 30).failure)
    let half = Fixtures.little(5000, bytes: 2)
    XCTAssertNil(
      hub.received(
        [Fixtures.orientationReport] + half + half + half + half, timestampNanoseconds: 40
      ).failure)

    // Not ready (state 2), a null reading (-32768 is outside the range), a
    // short report, a report nobody declared.
    XCTAssertEqual(
      hub.received(Fixtures.acceleration(1, 1, 1, state: 2), timestampNanoseconds: 50).failure,
      .notReady)
    XCTAssertEqual(
      hub.received(Fixtures.acceleration(1, -32768, 1), timestampNanoseconds: 50).failure,
      .noValue)
    if case .malformed = hub.received([1, 1, 0], timestampNanoseconds: 50).failure {
    } else {
      XCTFail("a short report was taken")
    }
    if case .malformed = hub.received([9, 0, 0], timestampNanoseconds: 50).failure {
    } else {
      XCTFail("an undeclared report was taken")
    }

    let found = samples(&consumer)
    XCTAssertEqual(found.map(\.kind), [.accelerometer, .ambientLight, .rotationVector])
    XCTAssertEqual(found.map(\.sensor), [0, 1, 2])
    XCTAssertEqual(found.map(\.hub), [7, 7, 7])
    XCTAssertEqual(found.map(\.sequence), [0, 1, 2])
    XCTAssertEqual(found.map(\.followsLoss), [false, false, false])
    XCTAssertEqual(found[0].values.count, 3)
    XCTAssertEqual(found[0].values[0], g, accuracy: 1e-5)
    XCTAssertEqual(found[0].values[1], -g / 2, accuracy: 1e-5)
    XCTAssertEqual(found[0].values[2], 0)
    XCTAssertEqual(found[1].values.count, 1)
    XCTAssertEqual(found[1].values[0], 321.5, accuracy: 1e-3)
    XCTAssertEqual(found[1].timestampNanoseconds, 30)
    XCTAssertEqual(found[2].values.count, 4)
    for value in found[2].values { XCTAssertEqual(value, 0.5, accuracy: 1e-6) }
    XCTAssertEqual(hub.counters.delivered, 3)
    XCTAssertEqual(hub.counters.malformed, 2)
    XCTAssertEqual(hub.counters.ignored, 3)
  }

  func testBatchedSamplesArePlacedByTheSensorsOwnClock() throws {
    let memory = RingMemory()
    var hub = try HIDSensorHub(transport: SimulatedHub(), writer: memory.writer())
    var consumer = memory.consumer()
    _ = try hub.configure(
      sensor: 0, SensorRequest(rateHz: 100, maxReportLatencyNanoseconds: 1_000_000_000)
    ).get()
    let second: UInt64 = 1_000_000_000
    let millisecond: UInt64 = 1_000_000
    // The first batch: nothing ties the sensor's clock to the system's yet,
    // so its newest sample is taken to be from the moment it arrived.
    for stamp in [7000, 7012, 7024] {
      _ = hub.received(
        Fixtures.acceleration(0, 0, 100, milliseconds: stamp), timestampNanoseconds: 50 * second)
    }
    // The second batch arrives a millisecond after its newest sample was
    // taken: each is placed where the sensor's stamps say it was.
    let arrival = 50 * second + 37 * millisecond
    for stamp in [7036, 7048, 7060] {
      _ = hub.received(
        Fixtures.acceleration(0, 0, 100, milliseconds: stamp), timestampNanoseconds: arrival)
    }
    let first = samples(&consumer).map(\.timestampNanoseconds)
    XCTAssertEqual(
      Array(first[3...]),
      [50 * second + 12 * millisecond, 50 * second + 24 * millisecond, arrival - millisecond])
    XCTAssertEqual(first, first.sorted())
    XCTAssertTrue(first.allSatisfy { $0 <= arrival })

    // The sensor's clock starts again (a reset, a counter that wrapped):
    // samples are never placed in the future or before earlier ones.
    let later = 60 * second
    for stamp in [3, 15] {
      _ = hub.received(
        Fixtures.acceleration(0, 0, 100, milliseconds: stamp), timestampNanoseconds: later)
    }
    _ = hub.received(
      Fixtures.acceleration(0, 0, 100, milliseconds: 27), timestampNanoseconds: later + 20 * millisecond)
    let after = samples(&consumer).map(\.timestampNanoseconds)
    XCTAssertEqual(after, after.sorted())
    XCTAssertEqual(after.last, later + 12 * millisecond)
    XCTAssertTrue(after.allSatisfy { $0 >= later && $0 <= later + 20 * millisecond })
  }

  /// A sensor's clock that goes back soon after the system started would
  /// place a sample before the system's clock began.
  func testASensorClockThatGoesBackEarlyInTheSystemsLifeIsPlacedByArrival() throws {
    let memory = RingMemory()
    var hub = try HIDSensorHub(transport: SimulatedHub(), writer: memory.writer())
    var consumer = memory.consumer()
    _ = try hub.configure(sensor: 0, SensorRequest(rateHz: 100)).get()
    XCTAssertNil(
      hub.received(Fixtures.acceleration(0, 0, 100, milliseconds: 500), timestampNanoseconds: 10)
        .failure)
    XCTAssertNil(
      hub.received(Fixtures.acceleration(0, 0, 100, milliseconds: 3), timestampNanoseconds: 20)
        .failure)
    XCTAssertEqual(samples(&consumer).map(\.timestampNanoseconds), [10, 20])
  }

  func testAFullRingDropsTheNewestSampleAndMarksTheLoss() throws {
    let memory = RingMemory()
    var hub = try HIDSensorHub(transport: SimulatedHub(), writer: memory.writer())
    var consumer = memory.consumer()
    _ = try hub.configure(sensor: 1, SensorRequest(rateHz: 10)).get()
    var refused = 0
    for value in 0..<100 {
      if hub.received(Fixtures.illuminance(value), timestampNanoseconds: UInt64(value)).failure
        == .dropped
      {
        refused += 1
      }
    }
    XCTAssertGreaterThan(refused, 0)
    let kept = samples(&consumer)
    XCTAssertEqual(kept.count + refused, 100)
    XCTAssertEqual(kept.map(\.sequence), Array(0..<UInt32(kept.count)))
    XCTAssertTrue(kept.allSatisfy { !$0.followsLoss })
    XCTAssertNil(hub.received(Fixtures.illuminance(77), timestampNanoseconds: 100).failure)
    let next = samples(&consumer)
    XCTAssertEqual(next.map(\.followsLoss), [true])
    XCTAssertEqual(next.map(\.sequence), [100])
    XCTAssertEqual(hub.counters.dropped, UInt64(refused))
    XCTAssertNil(hub.received(Fixtures.illuminance(78), timestampNanoseconds: 101).failure)
    XCTAssertEqual(samples(&consumer).map(\.followsLoss), [false])
  }

  func testSleepKeepsOnlyTheSensorsAskedToWake() throws {
    let memory = RingMemory()
    var hub = try HIDSensorHub(transport: SimulatedHub(), writer: memory.writer())
    var consumer = memory.consumer()
    _ = try hub.configure(sensor: 0, SensorRequest(rateHz: 100)).get()
    let light = try hub.configure(sensor: 1, SensorRequest(rateHz: 2, wake: true)).get()
    XCTAssertTrue(light.wake)
    XCTAssertEqual(hub.transport.lightReporting, 4)

    try hub.suspend().get()
    XCTAssertThrowsError(try hub.suspend().get())
    XCTAssertEqual(hub.transport.reporting, 0)
    XCTAssertEqual(hub.transport.power, 5)
    XCTAssertEqual(hub.transport.lightReporting, 4)
    XCTAssertThrowsError(try hub.configure(sensor: 0, SensorRequest(rateHz: 10)).get())
    XCTAssertEqual(
      hub.received(Fixtures.acceleration(1, 1, 1), timestampNanoseconds: 1).failure, .disabled)
    XCTAssertNil(hub.received(Fixtures.illuminance(5), timestampNanoseconds: 2).failure)

    try hub.resume().get()
    XCTAssertThrowsError(try hub.resume().get())
    XCTAssertEqual(hub.transport.reporting, 1)
    XCTAssertEqual(hub.transport.power, 1)
    XCTAssertEqual(hub.transport.intervalMilliseconds, 12)
    XCTAssertNil(hub.received(Fixtures.acceleration(1, 1, 1), timestampNanoseconds: 3).failure)
    XCTAssertEqual(samples(&consumer).map(\.sensor), [1, 0])

    try hub.quiesce().get()
    XCTAssertEqual(hub.transport.reporting, 0)
    XCTAssertEqual(hub.transport.lightReporting, 0)
    XCTAssertEqual(
      hub.received(Fixtures.illuminance(5), timestampNanoseconds: 4).failure, .disabled)
  }

  func testRestorePutsTheRequestsBackAfterTheDeviceLostThem() throws {
    var hub = try HIDSensorHub(transport: SimulatedHub(), writer: RingMemory().writer())
    let before = try hub.configure(sensor: 0, SensorRequest(rateHz: 100)).get()
    // A reset: the firmware's defaults are back.
    hub.withTransport { $0.features = SimulatedHub().features }
    try hub.restore().get()
    XCTAssertEqual(hub.transport.intervalMilliseconds, 12)
    XCTAssertEqual(hub.transport.sensitivity, 0)
    XCTAssertEqual(hub.transport.lightReporting, 0)
    XCTAssertEqual(try hub.setting(sensor: 0).get(), before)
  }

  func testBringUpFailsClosed() throws {
    var removed = SimulatedHub()
    removed.removed = true
    var wrong = SimulatedHub()
    wrong.declaredLength = wrong.descriptor.count + 1
    var truncated = SimulatedHub()
    truncated.descriptor.removeLast(3)
    XCTAssertEqual(bringUpError(removed), .deviceRemoved)
    XCTAssertNotNil(bringUpError(wrong))
    XCTAssertNotNil(bringUpError(truncated))
    XCTAssertNil(bringUpError(SimulatedHub()))
  }

  func testAHubWhoseFeatureReportsCannotBeReadStillServes() throws {
    let memory = RingMemory()
    var device = SimulatedHub()
    device.cannotBeRead = true
    var hub = try HIDSensorHub(transport: device, writer: memory.writer())
    // The range is the one the reading's field declares.
    XCTAssertEqual(hub.sensors[0].maximum, 327.67 * g, accuracy: 1e-1)
    XCTAssertEqual(hub.transport.reporting, 0)
    let setting = try hub.configure(sensor: 0, SensorRequest(rateHz: 100)).get()
    XCTAssertEqual(hub.transport.reporting, 1)
    XCTAssertEqual(hub.transport.intervalMilliseconds, 12)
    // What was asked for stands in for what the sensor cannot be asked.
    XCTAssertEqual(setting.intervalMicroseconds, 10_000)
    XCTAssertNil(hub.received(Fixtures.acceleration(1, 1, 1), timestampNanoseconds: 3).failure)
  }
}

func bringUpError(_ device: SimulatedHub) -> DriverError? {
  do {
    _ = try HIDSensorHub(transport: device, writer: RingMemory().writer())
    return nil
  } catch {
    return error
  }
}

extension Result {
  var failure: Failure? {
    if case .failure(let error) = self { return error }
    return nil
  }
}
