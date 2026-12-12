import TarwinNetIPv6
import XCTest

@testable import TarwinNet

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

final class RawInputTests: XCTestCase {
  private func v4Packet(payload: [UInt8] = [1, 2, 3]) -> [UInt8] {
    let route = RawRoute(
      family: .v4, source: [192, 0, 2, 1], destination: [192, 0, 2, 2],
      transportProtocol: 99, hops: 64, mtu: 1500)
    guard case .packet(let packet) = rawOutput(route, payload) else {
      fatalError("raw output rejected the fixture")
    }
    return packet
  }

  func testRawPacketViewReadsV4InPlaceAndExcludesLinkPadding() {
    let wire = v4Packet()
    let padded = wire + [UInt8](repeating: 0, count: 37)
    padded.withPacketBytes { bytes in
      guard let view = rawPacketView(bytes) else { return XCTFail("raw v4 packet did not parse") }
      XCTAssertEqual(view.family, .v4)
      XCTAssertEqual(view.header, 20)
      XCTAssertEqual(view.end, wire.count)
      XCTAssertEqual(view.transportProtocol, 99)
      XCTAssertEqual(view.source, NetAddress(v4: 0xc000_0201))
      XCTAssertEqual(view.destination, NetAddress(v4: 0xc000_0202))
      guard let payload = view.payload(in: bytes) else { return XCTFail("payload outside the packet") }
      XCTAssertEqual(payload.count, 3)
      XCTAssertEqual(payload[0], 1)
      XCTAssertEqual(payload[1], 2)
      XCTAssertEqual(payload[2], 3)
    }
  }

  func testRawPacketViewSkipsV6ExtensionHeadersInPlace() {
    let source: [UInt8] = [0x20, 0x01, 0x0d, 0xb8] + [UInt8](repeating: 0, count: 11) + [1]
    let destination: [UInt8] = [0x20, 0x01, 0x0d, 0xb8] + [UInt8](repeating: 0, count: 11) + [2]
    let route = RawRoute(
      family: .v6, source: source, destination: destination,
      transportProtocol: 58, hops: 64, mtu: 1500)
    let message: [UInt8] = [128, 0, 0, 0, 0x12, 0x34, 0, 1]
    guard case .packet(let base) = icmpOutput(route, message) else {
      return XCTFail("icmp v6 output rejected the fixture")
    }
    var packet = base
    packet[6] = 60
    let payloadLength = Int(word(packet, 4)) + 8
    packet[4] = UInt8(payloadLength >> 8)
    packet[5] = UInt8(payloadLength & 0xff)
    packet.insert(contentsOf: [58, 0, 0, 0, 0, 0, 0, 0], at: 40)
    packet.withPacketBytes { bytes in
      guard let view = rawPacketView(bytes) else { return XCTFail("extension chain did not parse") }
      XCTAssertEqual(view.family, .v6)
      XCTAssertEqual(view.transportProtocol, 58)
      XCTAssertEqual(view.header, 48)
      XCTAssertEqual(view.end, packet.count)
      XCTAssertEqual(view.source.bytes, source)
      XCTAssertEqual(view.destination.bytes, destination)
      guard let payload = view.payload(in: bytes) else { return XCTFail("payload outside the packet") }
      XCTAssertEqual(packetCopy(payload), Array(base[40...]))
    }
  }

  func testArrayFormKeepsTheHostedAddressSpelling() {
    let wire = v4Packet()
    guard let view = ipPayloadView(wire) else { return XCTFail("array form did not parse") }
    XCTAssertEqual(view.source, [192, 0, 2, 1])
    XCTAssertEqual(view.destination, [192, 0, 2, 2])
    XCTAssertEqual(Array(wire[view.header..<view.end]), [1, 2, 3])
  }
}

/// Header parsing never scans the transport payload or trailing link
/// padding; its cost is independent of packet size.
final class RawInputBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var time = timespec()
    clock_gettime(CLOCK_MONOTONIC, &time)
    return UInt64(time.tv_sec) * 1_000_000_000 + UInt64(time.tv_nsec)
  }

  func testParseCostDoesNotGrowWithPacketSize() {
    let route = RawRoute(
      family: .v4, source: [192, 0, 2, 1], destination: [192, 0, 2, 2],
      transportProtocol: 99, hops: 64, mtu: 9000)
    guard case .packet(let small) = rawOutput(route, [1]) else {
      return XCTFail("small fixture")
    }
    guard case .packet(let largeWire) = rawOutput(route, [UInt8](repeating: 7, count: 4096)) else {
      return XCTFail("large fixture")
    }
    let large = largeWire + [UInt8](repeating: 0, count: 4096)
    // Measure and compare only elapsed time; the parser results themselves
    // are behavior-tested above. Keeping the result in a volatile-looking
    // integer prevents the optimizer from removing the loop.
    func measureCost(_ packet: [UInt8]) -> UInt64 {
      packet.withPacketBytes { bytes in
        var best = UInt64.max
        var held: UInt64 = 0
        for _ in 0..<5 {
          let start = Self.nanoseconds()
          for _ in 0..<100_000 {
            if let view = rawPacketView(bytes) { held &+= UInt64(view.end) }
          }
          best = min(best, Self.nanoseconds() - start)
        }
        XCTAssertNotEqual(held, 0)
        return best
      }
    }
    let short = measureCost(small)
    let long = measureCost(large)
    print("raw-input short=\(short)ns long=\(long)ns")
    XCTAssertLessThanOrEqual(
      long, short * 8, "header parsing grew from \(short) to \(long) ns with packet size")
  }
}
