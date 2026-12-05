import XCTest
import HostedDeviceWire
import MacHIDDriver
@testable import MacHIDCapture
import AppKit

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

  /// Builds one validly encoded family-1 frame of the given kind with a
  /// deterministic nonzero payload of the exact size the driver requires.
  private func makeFrame(kind: UInt16, payloadSize: Int, flags: UInt16 = 0) -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: 32 + payloadSize)
    bytes.withUnsafeMutableBytes { out in
      let encoded = withUnsafeTemporaryAllocation(of: UInt8.self, capacity: payloadSize) { payload in
        payload.initialize(repeating: 0)
        let p = UnsafeMutableRawBufferPointer(payload)
        for i in 0..<payloadSize { p[i] = UInt8(truncatingIfNeeded: i &+ 1) }
        return FrameView.encode(
          family: 1, kind: kind, flags: flags, sequence: 1, timestampNs: 1,
          payload: UnsafeRawBufferPointer(p), into: out)
      }
      XCTAssertEqual(encoded, 32 + payloadSize)
    }
    return bytes
  }

  private func translationDriver() -> (MacHIDDriver, InputRing, LoopbackChannel) {
    let (host, channel) = LoopbackChannel.pair()
    host.close()
    let ring = InputRing(capacity: 64)!
    return (MacHIDDriver(channel: channel, ring: ring), ring, host)
  }

  /// Every keyboard event crosses the same receive path as pointer input;
  /// translation of one frame must never scan or allocate with history.
  func testKeyboardTranslationCostDoesNotGrowAtScale() {
    let (driver, ring, host) = translationDriver()
    let bytes = makeFrame(kind: HIDKind.keyboard, payloadSize: 8)
    var popped = 0
    assertConstantCost("driver keyboard translation", iterations: 100_000, batch: 5_000) {
      bytes.withUnsafeBytes { driver.receive($0) }
      while ring.pop() != nil { popped &+= 1 }
    }
    XCTAssertEqual(popped, 100_000)
    withExtendedLifetime(host) {}
  }

  /// Tablet input rides the same hot path while a pen stream is active.
  func testTabletTranslationCostDoesNotGrowAtScale() {
    let (driver, ring, host) = translationDriver()
    let bytes = makeFrame(kind: HIDKind.tablet, payloadSize: 13)
    var popped = 0
    assertConstantCost("driver tablet translation", iterations: 100_000, batch: 5_000) {
      bytes.withUnsafeBytes { driver.receive($0) }
      while ring.pop() != nil { popped &+= 1 }
    }
    XCTAssertEqual(popped, 100_000)
    withExtendedLifetime(host) {}
  }

  /// Gesture frames arrive in dense began/changed/ended streams during a
  /// trackpad gesture; each one is one fixed-size translation.
  func testGestureTranslationCostDoesNotGrowAtScale() {
    let (driver, ring, host) = translationDriver()
    let bytes = makeFrame(kind: HIDKind.gesture, payloadSize: 17)
    var popped = 0
    assertConstantCost("driver gesture translation", iterations: 100_000, batch: 5_000) {
      bytes.withUnsafeBytes { driver.receive($0) }
      while ring.pop() != nil { popped &+= 1 }
    }
    XCTAssertEqual(popped, 100_000)
    withExtendedLifetime(host) {}
  }

  /// Consumer-control frames share the receive path with every other kind.
  func testConsumerTranslationCostDoesNotGrowAtScale() {
    let (driver, ring, host) = translationDriver()
    let bytes = makeFrame(kind: HIDKind.consumer, payloadSize: 2)
    var popped = 0
    assertConstantCost("driver consumer translation", iterations: 100_000, batch: 5_000) {
      bytes.withUnsafeBytes { driver.receive($0) }
      while ring.pop() != nil { popped &+= 1 }
    }
    XCTAssertEqual(popped, 100_000)
    withExtendedLifetime(host) {}
  }

  /// Ten simultaneous indirect contacts are the fixed upper edge of the
  /// trackpad report. Host touch tracking, wire encoding, driver translation
  /// and ring publication must remain fixed-cost across long event history.
  @MainActor func testTouchTranslationCostDoesNotGrowAtScale() {
    let (host, endpoint) = LoopbackChannel.pair()
    let ring = InputRing(capacity: 64)!
    let driver = MacHIDDriver(channel: endpoint, ring: ring)
    let translator = HIDEventTranslator(channel: host)
    translator.setFocused(true)
    var samples: [HIDTouchSample] = []
    for index in 0..<10 {
      let identity: any NSCopying & NSObjectProtocol = NSString(string: "touch-\(index)")
      samples.append(HIDTouchSample(
        identity: identity, x: Double(index) / 10, y: Double(9 - index) / 10,
        phase: .moved, resting: false))
    }
    translator.touchReport(samples, time: 1)
    XCTAssertNotNil(ring.pop())
    var popped = 0
    assertConstantCost("end-to-end ten-contact touch translation", iterations: 20_000, batch: 2_000) {
      translator.touchReport(samples, time: 1)
      while ring.pop() != nil { popped &+= 1 }
    }
    XCTAssertEqual(popped, 20_000)
    withExtendedLifetime((driver, host)) {}
  }

  /// Driver reception of one maximum-size touch frame is a fixed copy, never
  /// a scan of prior contacts or report history.
  func testTouchDriverTranslationCostDoesNotGrowAtScale() {
    let (driver, ring, host) = translationDriver()
    let bytes = makeFrame(kind: HIDKind.touch, payloadSize: 53)
    var popped = 0
    assertConstantCost("driver touch translation", iterations: 100_000, batch: 5_000) {
      bytes.withUnsafeBytes { driver.receive($0) }
      while ring.pop() != nil { popped &+= 1 }
    }
    XCTAssertEqual(popped, 100_000)
    withExtendedLifetime(host) {}
  }

  /// Rejecting malformed input is part of the receive path under a hostile or
  /// corrupted peer: refusal must cost the same no matter how much valid or
  /// invalid traffic came before, and must never emit a report.
  func testMalformedFrameRejectionCostDoesNotGrowAtScale() {
    let (driver, ring, host) = translationDriver()
    var truncated = makeFrame(kind: HIDKind.pointer, payloadSize: 17)
    truncated.removeLast()
    let wrongSize = makeFrame(kind: HIDKind.keyboard, payloadSize: 7)
    var badMagic = makeFrame(kind: HIDKind.keyboard, payloadSize: 8)
    badMagic[0] ^= 0xff
    let unknownKind = makeFrame(kind: 0x40, payloadSize: 8)
    var popped = 0
    assertConstantCost("driver malformed rejection", iterations: 100_000, batch: 5_000) {
      truncated.withUnsafeBytes { driver.receive($0) }
      wrongSize.withUnsafeBytes { driver.receive($0) }
      badMagic.withUnsafeBytes { driver.receive($0) }
      unknownKind.withUnsafeBytes { driver.receive($0) }
      while ring.pop() != nil { popped &+= 1 }
    }
    XCTAssertEqual(popped, 0)
    withExtendedLifetime(host) {}
  }

  /// A ring at capacity drops new records and counts them. Input storms must
  /// never make a drop cost more than the first one: the overflow path is
  /// exactly where a scan or compaction would hide.
  func testRingOverflowDropCostDoesNotGrowAtScale() {
    let ring = InputRing(capacity: 64)!
    var report = InputReportRecord()
    report.deviceId = 2
    report.reportLength = 9
    for _ in 0..<64 { XCTAssertTrue(ring.push(report)) }
    let before = ring.overruns
    assertConstantCost("input ring overflow drop", iterations: 400_000, batch: 10_000) {
      _ = ring.push(report)
    }
    XCTAssertEqual(ring.overruns, before &+ 400_000)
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
