import HIDInput
import HIDSensors
import TarwinIPC
import XCTest

// The sensors of `Fixtures.wearable`: a linear accelerometer, a pedometer,
// a hinge, a temperature sensor, a step detector and a heart-rate sensor,
// end to end through the driver and the ring.

final class HIDSensorWearableTests: XCTestCase {
  private func samples(_ consumer: inout RingEndpoint) -> [SensorSample] {
    var found: [SensorSample] = []
    var record = RingRecord()
    while case .transferred = consumer.pop(into: &record) {
      if let sample = SensorSample(record) { found.append(sample) } else { XCTFail("bad record") }
    }
    return found
  }

  private func hub(
    temperatureUnit: Int64 = 0x0100_0100, heartRateUnit: Int64 = 0, memory: RingMemory
  ) throws -> HIDSensorHub<SimulatedHub> {
    try HIDSensorHub(
      transport: SimulatedHub(
        descriptor: Fixtures.wearable(
          temperatureUnit: temperatureUnit, heartRateUnit: heartRateUnit)),
      writer: memory.writer())
  }

  func testFindsTheNewKindsOfSensors() throws {
    let descriptor = try HIDReportDescriptor(bytes: Fixtures.wearable())
    XCTAssertTrue(HIDSensorLayout.describesSensors(descriptor))
    let layout = HIDSensorLayout(descriptor)
    XCTAssertEqual(
      layout.sensors.map(\.kind),
      [.linearAcceleration, .stepCounter, .hinge, .temperature, .stepDetector, .heartRate])
    XCTAssertEqual(layout.unserved, [])
    XCTAssertEqual(layout.sensors.map(\.inputReportID), [4, 5, 6, 7, 8, 9])
    XCTAssertEqual(
      layout.sensors.map { $0.featureReportID == nil }, [true, true, true, true, true, true])
  }

  func testNewKindsBecomeSamplesInTheUnitsOfTheirKind() throws {
    let memory = RingMemory()
    var hub = try self.hub(memory: memory)
    var consumer = memory.consumer()
    for index in 0..<6 { _ = try hub.configure(sensor: index, SensorRequest(rateHz: 10)).get() }

    let x = Fixtures.little(100, bytes: 2)
    let y = Fixtures.little(0, bytes: 2)
    let z = Fixtures.little(-250, bytes: 2)
    XCTAssertNil(hub.received([4] + x + y + z, timestampNanoseconds: 1).failure)
    XCTAssertNil(
      hub.received([5] + Fixtures.little(12345, bytes: 4), timestampNanoseconds: 2).failure)
    XCTAssertNil(
      hub.received([6] + Fixtures.little(900, bytes: 2), timestampNanoseconds: 3).failure)
    XCTAssertNil(
      hub.received([7] + Fixtures.little(29315, bytes: 2), timestampNanoseconds: 4).failure)
    XCTAssertNil(
      hub.received([8] + Fixtures.little(2, bytes: 1), timestampNanoseconds: 5).failure)
    XCTAssertNil(
      hub.received([9] + Fixtures.little(63, bytes: 2), timestampNanoseconds: 6).failure)

    let found = samples(&consumer)
    XCTAssertEqual(
      found.map(\.kind),
      [.linearAcceleration, .stepCounter, .hinge, .temperature, .stepDetector, .heartRate])
    XCTAssertEqual(found[0].values[0], 9.80665, accuracy: 1e-4)
    XCTAssertEqual(found[0].values[1], 0)
    XCTAssertEqual(found[0].values[2], -2.5 * 9.80665, accuracy: 1e-3)
    XCTAssertEqual(found[1].values, [12345])
    // Ninety degrees of hinge are half a pi of radians.
    XCTAssertEqual(found[2].values[0], Float.pi / 2, accuracy: 1e-5)
    // 293.15 kelvin are twenty degrees Celsius.
    XCTAssertEqual(found[3].values[0], 20, accuracy: 1e-2)
    XCTAssertEqual(found[4].values, [1])
    XCTAssertEqual(found[5].values, [63])
  }

  func testAStepTypeOutsideTheSelectorsIsNotAStep() throws {
    let memory = RingMemory()
    var hub = try self.hub(memory: memory)
    _ = try hub.configure(sensor: 4, SensorRequest(rateHz: 10)).get()
    XCTAssertEqual(
      hub.received([8, 3], timestampNanoseconds: 1).failure, .noValue)
  }

  func testATemperatureInFahrenheitScalesToCelsius() throws {
    let memory = RingMemory()
    var hub = try self.hub(temperatureUnit: 0x0300_0100, memory: memory)
    var consumer = memory.consumer()
    _ = try hub.configure(sensor: 3, SensorRequest(rateHz: 1)).get()
    // 68.00 degrees Fahrenheit are twenty degrees Celsius.
    XCTAssertNil(
      hub.received([7] + Fixtures.little(6800, bytes: 2), timestampNanoseconds: 1).failure)
    let found = samples(&consumer)
    XCTAssertEqual(found.map(\.kind), [.temperature])
    XCTAssertEqual(found[0].values[0], 20, accuracy: 1e-2)
  }

  func testAStepCountInAUnitThatIsNotACountIsNotServed() throws {
    var d = DescriptorWriter()
    d.usagePage(0x20)
    d.usage(0x01)
    d.collection(0x01)
    d.reportID(1)
    d.usage(0xb4)
    d.collection(0x00)
    d.usage(0x594)
    d.range(0, 0x7fff_ffff)
    d.size(32)
    d.unit(0x11)
    d.input()
    d.end()
    d.end()
    let layout = HIDSensorLayout(try HIDReportDescriptor(bytes: d.bytes))
    XCTAssertTrue(layout.sensors.isEmpty)
    XCTAssertEqual(layout.unserved.map(\.type.id), [0xb4])
    XCTAssertNotNil(bringUpError(SimulatedHub(descriptor: d.bytes)))
  }

  func testAHeartRateInAnOverriddenUnitIsNotServed() throws {
    // The sensor usages do not allow a heart rate's unit to be overridden:
    // a field that names one is not a measurement the driver may guess at.
    let descriptor = try HIDReportDescriptor(bytes: Fixtures.wearable(heartRateUnit: 0x01f0))
    let layout = HIDSensorLayout(descriptor)
    XCTAssertEqual(layout.unserved.map(\.type.id), [0x16])
  }

  func testAHingeInRadiansIsNotScaled() throws {
    var d = DescriptorWriter()
    d.usagePage(0x20)
    d.usage(0x01)
    d.collection(0x01)
    d.reportID(1)
    d.usage(0xe4)
    d.collection(0x00)
    d.usage(0x5e1)
    d.range(0, 6283)
    d.size(16)
    d.unit(0x12, exponent: -3)
    d.input()
    d.end()
    d.end()
    let memory = RingMemory()
    var hub = try HIDSensorHub(
      transport: SimulatedHub(descriptor: d.bytes), writer: memory.writer())
    var consumer = memory.consumer()
    _ = try hub.configure(sensor: 0, SensorRequest(rateHz: 5)).get()
    // 3.141 radians, in thousandths as the field carries them.
    XCTAssertNil(
      hub.received([1] + Fixtures.little(3141, bytes: 2), timestampNanoseconds: 1).failure)
    let found = samples(&consumer)
    XCTAssertEqual(found.map(\.kind), [.hinge])
    XCTAssertEqual(found[0].values[0], Float.pi, accuracy: 1e-3)
  }
}

final class HIDSensorOrientationAndMotionTests: XCTestCase {
  private func samples(_ consumer: inout RingEndpoint) -> [SensorSample] {
    var found: [SensorSample] = []
    var record = RingRecord()
    while case .transferred = consumer.pop(into: &record) {
      if let sample = SensorSample(record) { found.append(sample) } else { XCTFail("bad record") }
    }
    return found
  }

  func testFindsAnInclinometerAndAMotionDetector() throws {
    let descriptor = try HIDReportDescriptor(bytes: Fixtures.motionOrientation())
    XCTAssertTrue(HIDSensorLayout.describesSensors(descriptor))
    let layout = HIDSensorLayout(descriptor)
    XCTAssertEqual(layout.sensors.map(\.kind), [.orientation, .significant])
    XCTAssertEqual(layout.unserved, [])
    XCTAssertEqual(
      layout.sensors.map(\.inputReportID), [Fixtures.inclinometerReport, Fixtures.motionReport])
  }

  func testTiltBecomesOrientationInRadians() throws {
    let memory = RingMemory()
    var hub = try HIDSensorHub(
      transport: SimulatedHub(descriptor: Fixtures.motionOrientation()), writer: memory.writer())
    var consumer = memory.consumer()
    XCTAssertEqual(hub.sensors.map(\.kind), [.orientation, .significant])
    XCTAssertEqual(hub.sensors[0].minimum, -Float.pi, accuracy: 1e-5)
    XCTAssertEqual(hub.sensors[0].maximum, Float.pi, accuracy: 1e-5)
    _ = try hub.configure(sensor: 0, SensorRequest(rateHz: 20)).get()
    XCTAssertNil(hub.received(Fixtures.tilt(900, -450, 1800), timestampNanoseconds: 1).failure)
    let found = samples(&consumer)
    XCTAssertEqual(found.map(\.kind), [.orientation])
    XCTAssertEqual(found[0].values.count, 3)
    XCTAssertEqual(found[0].values[0], Float.pi / 2, accuracy: 1e-5)
    XCTAssertEqual(found[0].values[1], -Float.pi / 4, accuracy: 1e-5)
    XCTAssertEqual(found[0].values[2], Float.pi, accuracy: 1e-5)
  }

  func testOnlyTrueMotionIsTheSignificantMotionTrigger() throws {
    let memory = RingMemory()
    var hub = try HIDSensorHub(
      transport: SimulatedHub(descriptor: Fixtures.motionOrientation()), writer: memory.writer())
    var consumer = memory.consumer()
    _ = try hub.configure(sensor: 1, SensorRequest(rateHz: 1)).get()
    XCTAssertEqual(hub.received(Fixtures.motion(false), timestampNanoseconds: 1).failure, .noValue)
    XCTAssertNil(hub.received(Fixtures.motion(true), timestampNanoseconds: 2).failure)
    XCTAssertEqual(hub.received(Fixtures.motion(false), timestampNanoseconds: 3).failure, .noValue)
    XCTAssertNil(hub.received(Fixtures.motion(true), timestampNanoseconds: 4).failure)
    let found = samples(&consumer)
    XCTAssertEqual(found.map(\.kind), [.significant, .significant])
    XCTAssertEqual(found.map(\.values), [[1], [1]])
    XCTAssertEqual(found.map(\.timestampNanoseconds), [2, 4])
  }

  func testAMotionDetectorWithoutItsStateIsNotServed() throws {
    var d = DescriptorWriter()
    d.usagePage(0x20)
    d.usage(0x01)
    d.collection(0x01)
    d.reportID(1)
    d.usage(0x77)
    d.collection(0x00)
    d.usage(0x45f)
    d.range(0, 100)
    d.size(8)
    d.unit(0x17)
    d.input()
    d.end()
    d.end()
    let layout = HIDSensorLayout(try HIDReportDescriptor(bytes: d.bytes))
    XCTAssertTrue(layout.sensors.isEmpty)
    XCTAssertEqual(layout.unserved.map(\.type.id), [0x77])
  }
}
