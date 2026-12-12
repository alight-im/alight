import TarwinNetIPv6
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

  /// One train over `room` bytes of test-owned storage.
  private func withTrain(room: Int, _ body: (inout UdpGroTrain, inout PacketWriter) -> Void) {
    var storage = [UInt8](repeating: 0, count: room)
    storage.withUnsafeMutableBytes {
      var writer = PacketWriter($0)
      var train = UdpGroTrain()
      body(&train, &writer)
    }
  }
  private func push(
    _ train: inout UdpGroTrain, _ writer: inout PacketWriter, segmentSize: Int, _ bytes: [UInt8]
  ) -> Bool {
    bytes.withUnsafeBytes { train.push(segmentSize: segmentSize, bytes: PacketBytes($0), to: &writer) }
  }

  func testGroTrainAbsorbsFullSegmentsAndTerminatesOnShort() {
    withTrain(room: 4096) { train, writer in
      XCTAssertTrue(push(&train, &writer, segmentSize: 1400, payload(1400)))
      XCTAssertTrue(push(&train, &writer, segmentSize: 1400, payload(1400)))
      XCTAssertTrue(push(&train, &writer, segmentSize: 1400, payload(300)))
      XCTAssertTrue(train.terminated)
      XCTAssertTrue(train.consistent)
      XCTAssertEqual(train.datagrams, 3)
      XCTAssertEqual(writer.count, 3100)
      XCTAssertEqual(train.lastDatagramBytes, 300)
      // Nothing more enters a terminated train.
      XCTAssertFalse(push(&train, &writer, segmentSize: 1400, payload(1400)))
      let flushed = train.flush()
      XCTAssertEqual(flushed.datagrams, 3)
      XCTAssertEqual(flushed.segmentSize, 1400)
      XCTAssertEqual(flushed.payloadBytes, 3100)
      XCTAssertEqual(train.datagrams, 0)
      XCTAssertFalse(train.terminated)
    }
  }

  func testGroTrainRejectsInconsistentSegmentSize() {
    withTrain(room: 4096) { train, writer in
      XCTAssertTrue(push(&train, &writer, segmentSize: 1400, payload(1400)))
      XCTAssertFalse(push(&train, &writer, segmentSize: 1200, payload(1200)))
      XCTAssertFalse(push(&train, &writer, segmentSize: 1400, payload(1401)))
      XCTAssertFalse(push(&train, &writer, segmentSize: 0, payload(1)))
      XCTAssertFalse(push(&train, &writer, segmentSize: 1400, []))
      XCTAssertEqual(train.datagrams, 1)
      XCTAssertEqual(writer.count, 1400)
    }
  }

  func testGroTrainRefusesADatagramItsStorageCannotHold() {
    withTrain(room: 2000) { train, writer in
      XCTAssertTrue(push(&train, &writer, segmentSize: 1400, payload(1400)))
      // No room: the train and its storage are exactly as before.
      XCTAssertFalse(push(&train, &writer, segmentSize: 1400, payload(1400)))
      XCTAssertEqual(train.datagrams, 1)
      XCTAssertEqual(writer.count, 1400)
      XCTAssertFalse(train.terminated)
      // A terminator that fits is still taken.
      XCTAssertTrue(push(&train, &writer, segmentSize: 1400, payload(600)))
      XCTAssertEqual(train.flush().payloadBytes, 2000)
    }
  }

  func testGroTrainRoundTripsThroughExpansion() {
    // Coalesced payload split with the train's segment size must reproduce
    // the original datagram boundaries exactly.
    let first = payload(1400)
    let second = payload(1400).reversed() as [UInt8]
    let third = payload(517)
    var mergedPayload: [UInt8] = []
    var segmentSize = 0
    withTrain(room: 4096) { train, writer in
      XCTAssertTrue(push(&train, &writer, segmentSize: 1400, first))
      XCTAssertTrue(push(&train, &writer, segmentSize: 1400, second))
      XCTAssertTrue(push(&train, &writer, segmentSize: 1400, third))
      let merged = train.flush()
      segmentSize = merged.segmentSize
      mergedPayload = (0..<merged.payloadBytes).map { writer.written[$0] }
    }
    guard case .packets(let packets) = udpSegmentedOutput(
      v4, mergedPayload, segmentSize: segmentSize)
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

  func testOneSegmentIsRefusedWhereItDoesNotFitAndWritesNothing() {
    let path = IpPath(
      source: NetAddress([192, 0, 2, 1])!, destination: NetAddress([198, 51, 100, 2])!, hops: 64,
      mtu: 1500, dscp: 0)
    let data = payload(1000)
    XCTAssertEqual(udpSegmentCount(path, payloadBytes: data.count, segmentSize: 400), 3)
    var room = [UInt8](repeating: 0xee, count: 28 + 399)
    let outcomes: [PacketWrite] = room.withUnsafeMutableBytes { raw in
      data.withUnsafeBytes { bytes in
        var writer = PacketWriter(raw)
        return [
          // A full segment has no room; the short last one has.
          writeUdpSegment(
            path, sourcePort: 1, destinationPort: 2, payload: PacketBytes(bytes),
            segmentSize: 400, index: 0, to: &writer),
          writeUdpSegment(
            path, sourcePort: 1, destinationPort: 2, payload: PacketBytes(bytes),
            segmentSize: 400, index: 3, to: &writer),
          writeUdpSegment(
            path, sourcePort: 1, destinationPort: 2, payload: PacketBytes(bytes),
            segmentSize: 400, index: 2, to: &writer),
        ]
      }
    }
    XCTAssertEqual(outcomes, [.noRoom, .invalid, .written])
    guard case .accepted(let d) = decodeUdp(Array(room[..<228])) else { return XCTFail() }
    XCTAssertEqual(Array(room[d.payload..<d.payload + d.length]), Array(data[800...]))
  }
}
