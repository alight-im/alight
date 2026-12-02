import XCTest

@testable import TarwinNet

final class Ipv6ChainTests: XCTestCase {
  /// Insert one eight-byte Hop-by-Hop or Destination Options header after
  /// the base IPv6 header. Transport checksums do not cover extension bytes,
  /// so the fixture packet's checksum remains valid unchanged.
  private func insertExtension(_ packet: [UInt8], type: UInt8, options: [UInt8]) -> [UInt8] {
    precondition(options.count == 6)
    var out = packet
    let upper = out[6]
    out[6] = type
    let payload = Int(word(out, 4)) + 8
    out[4] = UInt8(payload >> 8)
    out[5] = UInt8(payload & 0xff)
    out.insert(contentsOf: [upper, 0] + options, at: 40)
    return out
  }

  func testTcpTransportDemuxSkipsRfc8200SkippableOption() {
    let base = wire(7, [1, 2, 3], flags: 0x18, v6: true, ack: 9)
    let packet = insertExtension(base, type: 0, options: [5, 2, 0xaa, 0xbb, 0, 0])
    guard let segment = tcpSegment(packet) else {
      return XCTFail("skippable option blocked TCP delivery")
    }
    XCTAssertEqual(segment.sequence, 7)
    XCTAssertEqual(segment.ack, 9)
    XCTAssertEqual(Array(segment.payload), [1, 2, 3])
    XCTAssertEqual(segment.sourcePort, 80)
    XCTAssertEqual(segment.destinationPort, 0x8144)
  }

  func testTcpTransportDemuxHonorsDiscardActionAndChainOrder() {
    let base = wire(7, [], flags: 0x10, v6: true)
    for type: UInt8 in [0x40, 0x80, 0xc0] {
      let packet = insertExtension(base, type: 0, options: [type, 0, 0, 0, 0, 0])
      XCTAssertNil(tcpSegment(packet), "discard-action option \(type) was delivered")
    }

    // A second Hop-by-Hop header is malformed chain order, not a skippable
    // extension. The nested header's bytes are structurally well-formed so
    // ordering is the exact failure under test.
    let first = insertExtension(base, type: 0, options: [0, 0, 0, 0, 0, 0])
    var nested = first
    nested[40] = 0  // the first header's next header: another Hop-by-Hop
    XCTAssertNil(tcpSegment(nested))
  }

  func testDestinationOptionsAloneCanPrecedeTransport() {
    let base = wire(11, [4], flags: 0x18, v6: true)
    let packet = insertExtension(base, type: 60, options: [1, 0, 1, 0, 0, 0])
    guard let segment = tcpSegment(packet) else {
      return XCTFail("destination options blocked TCP delivery")
    }
    XCTAssertEqual(segment.sequence, 11)
    XCTAssertEqual(Array(segment.payload), [4])
  }

  func testWorkerDemuxesUdpAfterDestinationOptions() {
    let local: [UInt8] = [0xfd] + Array(repeating: 0, count: 14) + [1]
    let remote: [UInt8] = [0xfd] + Array(repeating: 0, count: 14) + [2]
    let worker = NetWorker(capacity: 4, interface: 1, epoch: 1, entropy: { (3, nil) })
    XCTAssertTrue(worker.createEndpoint(koid: 90, family: 1, proto: 1))
    XCTAssertNil(
      worker.bindDatagramEndpoint(
        90, process: 7, local: local, port: 5000, packets: 2, bytes: 4096,
        entitlements: NetWorker.networkClient))
    let route = UdpRoute(
      family: .v6, source: remote, destination: local,
      sourcePort: 6000, destinationPort: 5000, hops: 64, mtu: 1500)
    guard case .packet(let base) = udpOutput(route, [9, 8, 7]) else {
      return XCTFail("no UDP packet")
    }
    let packet = insertExtension(base, type: 60, options: [5, 2, 1, 2, 0, 0])
    XCTAssertTrue(worker.deliver(packet))
    worker.runPass(at: 1)
    XCTAssertEqual(worker.readMailboxMessage(90)?.bytes, [9, 8, 7])
  }
}
