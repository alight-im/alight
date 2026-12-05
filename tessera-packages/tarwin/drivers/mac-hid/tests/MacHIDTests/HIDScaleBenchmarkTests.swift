import XCTest
import HostedDeviceWire
import MacHIDDriver

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// The input ring and the driver translation sit on the host event path: every
/// macOS mouse motion, scroll and key event crosses them. Once the ring's slots
/// are allocated, a report round trip must cost the same after arbitrary
/// history: monotonic positions and slot reuse must never trigger a scan,
/// allocation or compaction.
final class HIDScaleBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  private func assertConstantCost(
    _ label: String, iterations: Int, batch: Int, operation: () -> Void,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    var batchTimes: [UInt64] = []
    var start = Self.nanoseconds()
    for iteration in 0..<iterations {
      operation()
      if (iteration + 1) % batch == 0 {
        let end = Self.nanoseconds()
        batchTimes.append(end - start)
        start = end
      }
    }
    XCTAssertEqual(batchTimes.count, iterations / batch, file: file, line: line)
    // Drop the first warm-up batch, then compare the least noisy batch in each
    // half. Positive interference from the shared host must not become a false
    // scale failure; a genuine history-dependent scan raises both minima.
    let half = batchTimes.count / 2
    guard batchTimes.count > 2, let first = batchTimes[1..<half].min(),
      let second = batchTimes[half...].min()
    else {
      XCTFail("not enough batches for \(label)", file: file, line: line)
      return
    }
    let perOperation = Double(second) / Double(batch)
    print("\(label): \(perOperation) ns per operation")
    print("\(label) batch times (ns per \(batch)): \(batchTimes)")
    XCTAssertLessThanOrEqual(
      second, first * 3,
      "\(label) minimum batch cost grew from \(first) to \(second) ns over \(iterations) iterations",
      file: file, line: line)
    XCTAssertLessThan(perOperation, 200_000, file: file, line: line)
  }

  func testRingPushPopCostDoesNotGrowAtScale() {
    let ring = InputRing(capacity: 64)!
    var report = InputReportRecord()
    report.deviceId = 2
    report.reportLength = 9
    assertConstantCost("input ring push+pop", iterations: 400_000, batch: 10_000) {
      if ring.push(report) { _ = ring.pop() }
    }
  }

  func testDriverTranslationCostDoesNotGrowAtScale() {
    let (host, channel) = LoopbackChannel.pair()
    host.close()
    let ring = InputRing(capacity: 64)!
    let driver = MacHIDDriver(channel: channel, ring: ring)
    // One pointer frame carrying scroll data exercises the remainder
    // accumulation and both the relative and absolute report paths.
    var bytes = [UInt8](repeating: 0, count: 32 + 17)
    bytes.withUnsafeMutableBytes { out in
      let encoded = withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 17) { payload in
        payload.initialize(repeating: 0)
        let p = UnsafeMutableRawBufferPointer(payload)
        p[0] = 1
        Wire.write(3, to: p, at: 1, width: 2)
        Wire.write(UInt64(UInt16(bitPattern: -2)), to: p, at: 3, width: 2)
        Wire.write(UInt64(UInt32(bitPattern: Int32(12_288))), to: p, at: 5, width: 4)
        Wire.write(UInt64(UInt32(bitPattern: Int32(-8_192))), to: p, at: 9, width: 4)
        Wire.write(32_768, to: p, at: 13, width: 2)
        Wire.write(16_384, to: p, at: 15, width: 2)
        return FrameView.encode(
          family: 1, kind: HIDKind.pointer, sequence: 1, timestampNs: 1,
          payload: UnsafeRawBufferPointer(p), into: out)
      }
      XCTAssertEqual(encoded, 32 + 17)
    }
    var popped = 0
    assertConstantCost("driver pointer translation", iterations: 100_000, batch: 5_000) {
      bytes.withUnsafeBytes { driver.receive($0) }
      while ring.pop() != nil { popped &+= 1 }
    }
    XCTAssertGreaterThan(popped, 0)
    withExtendedLifetime(host) {}
  }
}
