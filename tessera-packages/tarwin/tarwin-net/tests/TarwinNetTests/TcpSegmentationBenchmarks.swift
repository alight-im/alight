import TarwinNetIPv6
import XCTest

@testable import TarwinNet

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// TCP software expansion is the tunnel-capture fallback for TSO. It must
/// remain linear in payload bytes: doubling a superframe may double the
/// work, but must not scan or copy the payload more than once per segment.
final class TcpSegmentationBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  private func measure(payloadBytes: Int, iterations: Int) -> UInt64 {
    let path = TcpPath(
      local: [192, 0, 2, 2], remote: [192, 0, 2, 1], localPort: 0x8144, remotePort: 80,
      mtu: 1500)!
    let payload = [UInt8](repeating: 0x5a, count: payloadBytes)
    let frame = path.encode(100, 700, 0x18, 60_000, [], payload, segmentedChecksumSeed: true)
    var expansions = 0
    let start = Self.nanoseconds()
    for _ in 0..<iterations {
      guard let segments = tcpSoftwareSegments(frame, segmentSize: 1460), let first = segments.first
      else { XCTFail("benchmark fixture did not expand"); break }
      if !first.isEmpty { expansions += 1 }
    }
    XCTAssertEqual(expansions, iterations)
    return Self.nanoseconds() - start
  }

  func testSoftwareExpansionCostIsLinearInPayloadBytes() {
    let iterations = 500
    let smallBytes = 1460 * 8
    let largeBytes = smallBytes * 2
    let small = measure(payloadBytes: smallBytes, iterations: iterations)
    let large = measure(payloadBytes: largeBytes, iterations: iterations)
    let smallPerByte = Double(small) / Double(iterations * smallBytes)
    let largePerByte = Double(large) / Double(iterations * largeBytes)
    print(
      "tcp software expansion: \(smallPerByte) ns/byte at \(smallBytes), "
        + "\(largePerByte) ns/byte at \(largeBytes)")
    XCTAssertLessThan(
      largePerByte, smallPerByte * 3,
      "expansion cost grew superlinearly: \(smallPerByte) to \(largePerByte) ns/byte")
  }
}
