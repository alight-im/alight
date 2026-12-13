import TarwinNetIPv6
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


  private func pumpInput(
    _ packet: [UInt8], emitted: inout [[UInt8]],
    icmp6ErrorSource: (([UInt8], [UInt8]) -> [UInt8]?)? = nil,
    icmpGenerationBytes: Int = IcmpGeneration.packetByteLimit
  ) -> NetPump.WireInput {
    NetPump(capacity: 4, icmpGenerationBytes: icmpGenerationBytes).inputWire(
      packet, interface: 1, epoch: 1, mtu: 1500, at: 10,
      permit: { _ in true }, initial: { (77, nil) }, canPromote: { true },
      accept: { _, _ in }, datagramPermit: { _, _, _ in true },
      publish: { egress in emitted.append(egress.bytes); return true },
      icmp6ErrorSource: icmp6ErrorSource)
  }

  func testDiscardWithIcmpOptionEmitsParameterProblem() {
    let packet = insertExtension(
      wire(7, [], flags: 0x10, v6: true), type: 0,
      options: [0x80, 0, 0, 0, 0, 0])
    var emitted: [[UInt8]] = []
    XCTAssertEqual(pumpInput(packet, emitted: &emitted), .unsupported)
    guard emitted.count == 1 else {
      return XCTFail("expected one Parameter Problem, got \(emitted.count)")
    }
    let reply = emitted[0]
    XCTAssertEqual(reply[0] >> 4, 6)
    XCTAssertEqual(reply[6], 58)
    XCTAssertEqual(reply[40], 4)  // Parameter Problem
    XCTAssertEqual(reply[41], 2)  // unrecognized option
    XCTAssertEqual(Array(reply[44..<48]), [0, 0, 0, 42])
    XCTAssertEqual(Array(reply[8..<24]), Array(packet[24..<40]))
    XCTAssertEqual(Array(reply[24..<40]), Array(packet[8..<24]))
    XCTAssertEqual(Array(reply[48..<(48 + packet.count)]), packet)
    XCTAssertTrue(
      icmpChecksumValid(
        reply[40...], v6: true, source: Array(reply[8..<24]),
        destination: Array(reply[24..<40])))
  }

  func testParameterProblemHonorsFixedGenerationScratch() {
    let packet = insertExtension(
      wire(7, [], flags: 0x10, v6: true), type: 0,
      options: [0x80, 0, 0, 0, 0, 0])
    // The fixed error is the IPv6 and ICMP headers (48 bytes) plus the
    // whole invoking packet. Exact scratch admits it; one byte less is an
    // honest generation refusal before publication.
    let needed = 48 + packet.count
    var emitted: [[UInt8]] = []
    XCTAssertEqual(
      pumpInput(packet, emitted: &emitted, icmpGenerationBytes: needed), .unsupported)
    XCTAssertEqual(emitted.count, 1)
    XCTAssertEqual(emitted.first?.count, needed)

    emitted = []
    XCTAssertEqual(
      pumpInput(packet, emitted: &emitted, icmpGenerationBytes: needed - 1), .unsupported)
    XCTAssertTrue(emitted.isEmpty)
  }

  func testOptionDiscardActionsHonorIcmpAndMulticastRules() {
    for type: UInt8 in [0x40, 0xc0] {
      let packet = insertExtension(
        wire(7, [], flags: 0x10, v6: true), type: 0,
        options: [type, 0, 0, 0, 0, 0])
      var emitted: [[UInt8]] = []
      _ = pumpInput(packet, emitted: &emitted)
      XCTAssertEqual(emitted.count, type == 0x40 ? 0 : 1)
    }

    var multicast = insertExtension(
      wire(7, [], flags: 0x10, v6: true), type: 0,
      options: [0xc0, 0, 0, 0, 0, 0])
    multicast[24] = 0xff
    var emitted: [[UInt8]] = []
    _ = pumpInput(multicast, emitted: &emitted)
    XCTAssertEqual(emitted.count, 0)
  }


  func testMulticastIcmpOptionUsesCompositionSelectedUnicastSource() {
    var packet = insertExtension(
      wire(7, [], flags: 0x10, v6: true), type: 0,
      options: [0x80, 0, 0, 0, 0, 0])
    packet[24] = 0xff
    var emitted: [[UInt8]] = []
    _ = pumpInput(packet, emitted: &emitted)
    XCTAssertEqual(emitted.count, 0, "without address inventory the error must fail closed")

    let selected: [UInt8] = [0xfd] + Array(repeating: 0, count: 14) + [9]
    var evidence: (replyDestination: [UInt8], originalDestination: [UInt8])?
    emitted = []
    _ = pumpInput(packet, emitted: &emitted) { replyDestination, originalDestination in
      evidence = (replyDestination, originalDestination)
      return selected
    }
    guard emitted.count == 1 else { return XCTFail("no sourced multicast Parameter Problem") }
    XCTAssertEqual(evidence?.replyDestination, Array(packet[8..<24]))
    XCTAssertEqual(evidence?.originalDestination, Array(packet[24..<40]))
    XCTAssertEqual(Array(emitted[0][8..<24]), selected)
    XCTAssertNotEqual(emitted[0][8], 0xff)
  }

  func testFixedWireIcmpSourceSelectionUsesFixedAddresses() {
    var packet = insertExtension(
      wire(7, [], flags: 0x10, v6: true), type: 0,
      options: [0x80, 0, 0, 0, 0, 0])
    packet[24] = 0xff
    let selectedBytes: [UInt8] = [0xfd] + Array(repeating: 0, count: 14) + [9]
    let selected = selectedBytes.withPacketBytes { NetAddress($0)! }
    var evidence: (replyDestination: NetAddress, originalDestination: NetAddress)?
    var emitted: [[UInt8]] = []
    let result = packet.withPacketBytes { wirePacket in
      NetPump(capacity: 4).inputWire(
        wirePacket, interface: 1, epoch: 1, mtu: 1500, at: 10,
        permit: nil, initial: { (77, nil) }, canPromote: { true },
        accept: { _, _ in }, datagramPermit: { _, _, _ in true },
        publish: { egress in emitted.append(egress.bytes); return true },
        icmp6ErrorSource: { replyDestination, originalDestination in
          evidence = (replyDestination, originalDestination)
          return selected
        })
    }
    XCTAssertEqual(result, .unsupported)
    XCTAssertEqual(emitted.count, 1)
    XCTAssertEqual(evidence?.replyDestination.bytes, Array(packet[8..<24]))
    XCTAssertEqual(evidence?.originalDestination.bytes, Array(packet[24..<40]))
    XCTAssertEqual(emitted.first.map { Array($0[8..<24]) }, selectedBytes)
  }

  func testParameterProblemNeverAnswersNonUniqueSource() {
    for firstSourceByte: UInt8 in [0, 0xff] {
      var packet = insertExtension(
        wire(7, [], flags: 0x10, v6: true), type: 0,
        options: [0x80, 0, 0, 0, 0, 0])
      if firstSourceByte == 0 {
        for i in 8..<24 { packet[i] = 0 }
      } else {
        packet[8] = firstSourceByte
      }
      var emitted: [[UInt8]] = []
      _ = pumpInput(packet, emitted: &emitted)
      XCTAssertEqual(emitted.count, 0)
    }
  }


  func testParameterProblemNeverAnswersIcmpErrorBehindExtension() {
    let first = insertExtension(
      wire(7, [], flags: 0x10, v6: true), type: 0,
      options: [0x80, 0, 0, 0, 0, 0])
    var emitted: [[UInt8]] = []
    _ = pumpInput(first, emitted: &emitted)
    guard emitted.count == 1 else { return XCTFail("no initial Parameter Problem") }

    // Put the generated ICMPv6 error itself behind a Hop-by-Hop header whose
    // option would otherwise require code 2. RFC 4443's no-error-for-error
    // rule takes precedence even though the malformed option is encountered
    // before the ICMP payload.
    let offendingError = insertExtension(
      emitted[0], type: 0, options: [0x80, 0, 0, 0, 0, 0])
    emitted = []
    _ = pumpInput(offendingError, emitted: &emitted)
    XCTAssertEqual(emitted.count, 0)
  }

  func testMalformedOptionPaddingDropsWithoutParameterProblem() {
    let packet = insertExtension(
      wire(7, [], flags: 0x10, v6: true), type: 0,
      options: [1, 2, 9, 9, 0, 0])
    var emitted: [[UInt8]] = []
    XCTAssertEqual(pumpInput(packet, emitted: &emitted), .malformed)
    XCTAssertEqual(emitted.count, 0)
  }


  func testZeroSegmentsLeftRoutingHeaderIsSkipped() {
    let base = wire(13, [6], flags: 0x18, v6: true)
    // Routing type 7 is unrecognized here, but Segments Left zero means
    // RFC 8200 requires the header to be ignored like padding between
    // extension headers.
    let packet = insertExtension(base, type: 43, options: [7, 0, 0, 0, 0, 0])
    guard let segment = tcpSegment(packet) else {
      return XCTFail("zero-segments routing header blocked TCP delivery")
    }
    XCTAssertEqual(segment.sequence, 13)
    XCTAssertEqual(Array(segment.payload), [6])
  }

  func testLiveUnrecognizedRoutingTypeEmitsParameterProblem() {
    let packet = insertExtension(
      wire(13, [], flags: 0x10, v6: true), type: 43,
      options: [7, 1, 0, 0, 0, 0])
    var emitted: [[UInt8]] = []
    XCTAssertEqual(pumpInput(packet, emitted: &emitted), .unsupported)
    guard emitted.count == 1 else {
      return XCTFail("expected one routing Parameter Problem, got \(emitted.count)")
    }
    XCTAssertEqual(emitted[0][40], 4)
    XCTAssertEqual(emitted[0][41], 0)
    XCTAssertEqual(Array(emitted[0][44..<48]), [0, 0, 0, 42])
  }

  func testRepeatedDestinationOptionsRemainDeliverable() {
    let base = wire(17, [8], flags: 0x18, v6: true)
    let first = insertExtension(base, type: 60, options: [1, 0, 1, 0, 0, 0])
    let packet = insertExtension(first, type: 60, options: [5, 2, 3, 4, 0, 0])
    guard let segment = tcpSegment(packet) else {
      return XCTFail("repeated destination options blocked TCP delivery")
    }
    XCTAssertEqual(segment.sequence, 17)
    XCTAssertEqual(Array(segment.payload), [8])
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
