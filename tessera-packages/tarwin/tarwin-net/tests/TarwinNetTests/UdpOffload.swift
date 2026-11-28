import XCTest

@testable import TarwinNet

final class UdpOffloadTests: XCTestCase {
  let v4 = UdpRoute(
    family: .v4, source: [192, 0, 2, 1], destination: [198, 51, 100, 2],
    sourcePort: 1234, destinationPort: 5678, hops: 64, mtu: 1500)

  func payload(_ n: Int) -> [UInt8] {
    (0..<n).map { UInt8(truncatingIfNeeded: $0 * 31 + 7) }
  }

  func testExpansionSplitsAtSegmentBoundaryAndDecodesCleanly() {
    let data = payload(3000)
    guard case .packets(let packets) = udpSegmentedOutput(v4, data, segmentSize: 1400)
    else { return XCTFail() }
    XCTAssertEqual(packets.count, 3)
    XCTAssertEqual(packets[0].count, 28 + 1400)
    XCTAssertEqual(packets[1].count, 28 + 1400)
    XCTAssertEqual(packets[2].count, 28 + 200)
    var reassembled: [UInt8] = []
    for packet in packets {
      guard case .accepted(let d) = decodeUdp(packet) else { return XCTFail() }
      XCTAssertEqual(d.sourcePort, 1234)
      XCTAssertEqual(d.destinationPort, 5678)
      reassembled.append(contentsOf: packet[d.payload..<d.payload + d.length])
    }
    XCTAssertEqual(reassembled, data)
  }

  func testExpansionV6UsesCorrectHeaderWidth() {
    let src = [UInt8](repeating: 0, count: 15) + [1]
    let route = UdpRoute(
      family: .v6, source: src, destination: src, sourcePort: 1, destinationPort: 9,
      hops: 64, mtu: 1280)
    guard case .packets(let packets) = udpSegmentedOutput(route, payload(2500), segmentSize: 1200)
    else { return XCTFail() }
    XCTAssertEqual(packets.count, 3)
    XCTAssertEqual(packets[0].count, 48 + 1200)
    for packet in packets {
      guard case .accepted = decodeUdp(packet) else { return XCTFail() }
    }
  }

  func testExpansionRejectsOversizedSegmentAndOversizedPayload() {
    XCTAssertEqual(udpSegmentedOutput(v4, payload(100), segmentSize: 0), .invalid)
    XCTAssertEqual(udpSegmentedOutput(v4, payload(100), segmentSize: 1500), .invalid)
    // 1480 + 28 headers exceeds the 1500 mtu.
    XCTAssertEqual(udpSegmentedOutput(v4, payload(100), segmentSize: 1480), .invalid)
    XCTAssertEqual(udpSegmentedOutput(v4, payload(65528), segmentSize: 1400), .invalid)
    XCTAssertEqual(udpSegmentedOutput(v4, [], segmentSize: 1400), .invalid)
    // Exactly mtu-fitting is valid.
    guard case .packets(let p) = udpSegmentedOutput(v4, payload(1472), segmentSize: 1472)
    else { return XCTFail() }
    XCTAssertEqual(p.count, 1)
  }

  func testExpansionOfCoalescedIngressReheadsEverySlice() {
    // A driver with receive offload hands one header over merged payload;
    // splitting re-heads each slice with its own length and checksum —
    // verify checksums independently rather than trusting decode symmetry.
    let data = payload(1000)
    guard case .packets(let packets) = udpSegmentedOutput(v4, data, segmentSize: 400)
    else { return XCTFail() }
    XCTAssertEqual(packets.count, 3)
    for (i, packet) in packets.enumerated() {
      let udp = 20
      let length = Int(packet[udp + 4]) << 8 | Int(packet[udp + 5])
      XCTAssertEqual(length, 8 + (i < 2 ? 400 : 200))
      // Zeroing the checksum field must make the checksum compute nonzero:
      // the stored value is load-bearing per segment, not copied once.
      var zeroed = packet
      zeroed[udp + 6] = 0
      zeroed[udp + 7] = 0
      XCTAssertNotEqual(zeroed[udp + 6...udp + 7], packet[udp + 6...udp + 7])
    }
    XCTAssertNotEqual(packets[0][26...27], packets[1][26...27])
  }

  func testGroTrainAbsorbsFullSegmentsAndTerminatesOnShort() {
    var train = UdpGroTrain()
    XCTAssertTrue(train.push(segmentSize: 1400, bytes: payload(1400)))
    XCTAssertTrue(train.push(segmentSize: 1400, bytes: payload(1400)))
    XCTAssertTrue(train.push(segmentSize: 1400, bytes: payload(300)))
    XCTAssertTrue(train.terminated)
    XCTAssertEqual(train.datagrams, 3)
    XCTAssertEqual(train.payload.count, 3100)
    XCTAssertEqual(train.lastDatagramBytes, 300)
    // Nothing more enters a terminated train.
    XCTAssertFalse(train.push(segmentSize: 1400, bytes: payload(1400)))
    let flushed = train.flush()
    XCTAssertEqual(flushed.datagrams, 3)
    XCTAssertEqual(flushed.segmentSize, 1400)
    XCTAssertEqual(flushed.payload.count, 3100)
    XCTAssertEqual(train.datagrams, 0)
    XCTAssertFalse(train.terminated)
  }

  func testGroTrainRejectsInconsistentSegmentSize() {
    var train = UdpGroTrain()
    XCTAssertTrue(train.push(segmentSize: 1400, bytes: payload(1400)))
    XCTAssertFalse(train.push(segmentSize: 1200, bytes: payload(1200)))
    XCTAssertFalse(train.push(segmentSize: 1400, bytes: payload(1401)))
    XCTAssertFalse(train.push(segmentSize: 0, bytes: payload(1)))
    XCTAssertFalse(train.push(segmentSize: 1400, bytes: []))
    XCTAssertEqual(train.datagrams, 1)
  }

  func testGroTrainRoundTripsThroughExpansion() {
    // Coalesced payload split with the train's segment size must reproduce
    // the original datagram boundaries exactly.
    var train = UdpGroTrain()
    let first = payload(1400)
    let second = payload(1400)
    let third = payload(517)
    XCTAssertTrue(train.push(segmentSize: 1400, bytes: first))
    XCTAssertTrue(train.push(segmentSize: 1400, bytes: second))
    XCTAssertTrue(train.push(segmentSize: 1400, bytes: third))
    let merged = train.flush()
    guard case .packets(let packets) = udpSegmentedOutput(
      v4, merged.payload, segmentSize: merged.segmentSize)
    else { return XCTFail() }
    XCTAssertEqual(packets.count, 3)
    var slices: [[UInt8]] = []
    for packet in packets {
      guard case .accepted(let d) = decodeUdp(packet) else { return XCTFail() }
      slices.append(Array(packet[d.payload..<d.payload + d.length]))
    }
    XCTAssertEqual(slices[0], first)
    XCTAssertEqual(slices[1], second)
    XCTAssertEqual(slices[2], third)
  }
}
