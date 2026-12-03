import HIDInput
import HIDSensors
import TarwinIPC
import XCTest

final class SensorSampleTests: XCTestCase {
  private func record(_ memory: RingMemory, _ change: (inout RingRecord) -> Void) -> RingRecord {
    var writer = memory.writer(hub: 3)
    var consumer = memory.consumer()
    var values = InlineArray<4, Float>(repeating: 0)
    values[0] = 1.5
    values[1] = -2
    values[2] = 0.25
    _ = writer.deliver(
      sensor: 5, kind: .gyroscope, values: values, timestampNanoseconds: 0x1_2345_6789)
    var record = RingRecord()
    _ = consumer.pop(into: &record)
    change(&record)
    return record
  }

  func testASampleSurvivesTheRing() throws {
    let sample = try XCTUnwrap(SensorSample(record(RingMemory()) { _ in }))
    XCTAssertEqual(sample.hub, 3)
    XCTAssertEqual(sample.sensor, 5)
    XCTAssertEqual(sample.kind, .gyroscope)
    XCTAssertEqual(sample.values, [1.5, -2, 0.25])
    XCTAssertEqual(sample.timestampNanoseconds, 0x1_2345_6789)
  }

  func testARecordThatIsNotASampleIsRefused() {
    // A value that is not a number.
    XCTAssertNil(SensorSample(record(RingMemory()) { $0.words[5] = Float.nan.bitPattern }))
    XCTAssertNil(SensorSample(record(RingMemory()) { $0.words[4] = Float.infinity.bitPattern }))
    // A fourth value on a three-value kind.
    XCTAssertNil(SensorSample(record(RingMemory()) { $0.words[7] = 1 }))
    // A kind the service does not have, a count that is not the kind's, a
    // reserved bit.
    XCTAssertNil(SensorSample(record(RingMemory()) { $0.words[3] |= 0x1f << 20 }))
    XCTAssertNil(SensorSample(record(RingMemory()) { $0.words[3] ^= 1 << 25 }))
    XCTAssertNil(SensorSample(record(RingMemory()) { $0.words[3] |= 1 << 30 }))
  }

  func testNoRecordCrashesTheReader() {
    var random = Lehmer(state: 99)
    var taken = 0
    for _ in 0..<200_000 {
      var record = RingRecord()
      for word in 0..<8 { record.words[word] = UInt32(truncatingIfNeeded: random.next()) }
      // Half the time, a plausible header over random values.
      if random.below(2) == 0 { record.words[3] = UInt32(random.below(17)) << 20 | 3 << 25 }
      if let sample = SensorSample(record) {
        taken += 1
        XCTAssertEqual(sample.values.count, sample.kind.format.valueCount)
        XCTAssertTrue(sample.values.allSatisfy(\.isFinite))
      }
    }
    XCTAssertGreaterThan(taken, 0)
  }
}

final class HostileHubTests: XCTestCase {
  /// A device is not trusted (DeviceKit.md 2.4): whatever descriptor and
  /// reports it sends, the driver neither crashes nor writes a record that
  /// is not a sample.
  func testNoDescriptorOrReportBreaksTheDriver() throws {
    var random = Lehmer(state: 2024)
    let good = Fixtures.hub()
    var broughtUp = 0
    for _ in 0..<3000 {
      var bytes = good
      for _ in 0..<(1 + random.below(4)) {
        bytes[random.below(bytes.count)] = UInt8(truncatingIfNeeded: random.next())
      }
      if random.below(8) == 0 { bytes.removeLast(random.below(bytes.count)) }
      let memory = RingMemory()
      var device = SimulatedHub(descriptor: bytes)
      // The feature reports are whatever the device says they are, too.
      if random.below(2) == 0 {
        for id in device.features.keys {
          device.features[id] = device.features[id]!.map { _ in
            UInt8(truncatingIfNeeded: random.next())
          }
          device.features[id]![0] = id
        }
      }
      guard var hub = try? HIDSensorHub(transport: device, writer: memory.writer()) else {
        continue
      }
      broughtUp += 1
      XCTAssertLessThanOrEqual(hub.sensors.count, HIDSensorLayout.sensorLimit)
      for index in hub.sensors.indices {
        let info = hub.sensors[index]
        XCTAssertLessThanOrEqual(
          info.minimumIntervalMicroseconds, info.maximumIntervalMicroseconds)
        _ = hub.configure(
          sensor: index,
          SensorRequest(
            rateHz: UInt32(truncatingIfNeeded: random.next()),
            maxReportLatencyNanoseconds: random.next() << 20, wake: random.below(2) == 0))
      }
      var consumer = memory.consumer()
      var record = RingRecord()
      for stamp in 0..<40 {
        var report = [UInt8](repeating: 0, count: 1 + random.below(14))
        for index in report.indices { report[index] = UInt8(truncatingIfNeeded: random.next()) }
        report[0] = UInt8(1 + random.below(3))
        _ = hub.received(report, timestampNanoseconds: random.next() << UInt64(stamp))
        while case .transferred = consumer.pop(into: &record) {
          XCTAssertNotNil(SensorSample(record))
        }
      }
      _ = hub.suspend()
      _ = hub.resume()
      _ = hub.quiesce()
    }
    XCTAssertGreaterThan(broughtUp, 100)
  }
}
