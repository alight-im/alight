import HIDInput
import TarwinIPC
import XCTest

/// Measures the per-report path (check against the descriptor, write to the
/// ring, reassemble) and descriptor parsing. Prints rates; the only
/// assertion is that cost does not grow with how many reports came before.
final class ThroughputTests: XCTestCase {
  private func seconds(_ body: () -> Void) -> Double {
    let clock = ContinuousClock()
    let elapsed = clock.measure(body)
    return Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) * 1e-18
  }

  func testReportPathAndDescriptorParsing() throws {
    let memory = RingMemory(stride: 64, count: 4096)
    var device = try HIDInputDevice(
      transport: ScriptedDevice(descriptor: Fixtures.pen), writer: memory.writer())
    var consumer = memory.consumer()
    var reader = InputReportReader(stride: 64)
    let report: [UInt8] = [1, 0b11, 0xfe, 0xff, 0x01, 0x80, 0xbc, 0x0a]
    var record = RingRecord()
    var arrived = 0
    func run(_ count: Int) -> Double {
      seconds {
        for stamp in 0..<count {
          _ = device.received(report, timestampNanoseconds: UInt64(stamp))
          while case .transferred = consumer.pop(into: &record) {
            if reader.accept(record) != nil { arrived += 1 }
          }
        }
      }
    }
    _ = run(20_000)
    let early = run(200_000)
    _ = run(1_000_000)
    let late = run(200_000)
    XCTAssertEqual(arrived, 1_420_000)
    print(
      "input report path: \(Int(200_000 / late)) reports/s (\(Int(late / 200_000 * 1e9)) ns each)")
    XCTAssertLessThan(late, early * 3 + 0.05, "per-report cost grew with history")

    var fields = 0
    let parse = seconds {
      for _ in 0..<20_000 {
        fields += (try? HIDReportDescriptor(bytes: Fixtures.pen))?.fields.count ?? 0
      }
    }
    XCTAssertGreaterThan(fields, 0)
    print("descriptor parse: \(Int(parse / 20_000 * 1e9)) ns per \(Fixtures.pen.count)-byte descriptor")
    withExtendedLifetime(memory) {}
  }
}
