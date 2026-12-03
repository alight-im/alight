import HIDInput
import HIDSensors
import TarwinIPC
import XCTest

/// Measures the per-report path (check against the descriptor, scale,
/// place in time, write to the ring, decode on the other side), bring-up
/// and configuration. Prints rates; the only assertion is that the cost of
/// a report does not grow with how many came before.
final class ThroughputTests: XCTestCase {
  private func seconds(_ body: () -> Void) -> Double {
    let clock = ContinuousClock()
    let elapsed = clock.measure(body)
    return Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) * 1e-18
  }

  func testSamplePathBringUpAndConfiguration() throws {
    let memory = RingMemory(count: 4096)
    var hub = try HIDSensorHub(transport: SimulatedHub(), writer: memory.writer())
    _ = try hub.configure(sensor: 0, SensorRequest(rateHz: 250)).get()
    var consumer = memory.consumer()
    var record = RingRecord()
    var arrived = 0
    var stamp = 0
    func run(_ count: Int) -> Double {
      seconds {
        for _ in 0..<count {
          stamp += 4
          _ = hub.received(
            Fixtures.acceleration(stamp & 0x3ff, -5, 98, milliseconds: stamp),
            timestampNanoseconds: UInt64(stamp) * 1_000_000 + 1_000_000_000)
          while case .transferred = consumer.pop(into: &record) {
            if SensorSample(record) != nil { arrived += 1 }
          }
        }
      }
    }
    _ = run(20_000)
    let early = run(200_000)
    _ = run(1_000_000)
    let late = run(200_000)
    XCTAssertEqual(arrived, 1_420_000)
    print("sample path: \(Int(200_000 / late)) reports/s (\(Int(late / 200_000 * 1e9)) ns each)")
    XCTAssertLessThan(late, early * 3 + 0.05, "a report costs more as history grows")

    let configurations = 20_000
    let configuring = seconds {
      for round in 0..<configurations {
        _ = hub.configure(sensor: round % 3, SensorRequest(rateHz: UInt32(1 + round % 200)))
      }
    }
    print("configure: \(Int(configuring / Double(configurations) * 1e9)) ns each")

    let bytes = Fixtures.hub()
    let bringUps = 2_000
    let bringingUp = seconds {
      for _ in 0..<bringUps {
        _ = try? HIDSensorHub(
          transport: SimulatedHub(descriptor: bytes), writer: RingMemory().writer())
      }
    }
    print(
      "bring-up (\(bytes.count)-byte descriptor, 3 sensors): "
        + "\(Int(bringingUp / Double(bringUps) * 1e6)) µs each")
  }
}
