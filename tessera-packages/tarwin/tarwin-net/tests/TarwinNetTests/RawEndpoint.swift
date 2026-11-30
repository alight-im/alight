import XCTest
@testable import TarwinNet

final class RawEndpointTests: XCTestCase {
  func testRawOutputBuildsChecksummedV4Packet() {
    let route = RawRoute(
      family: .v4, source: [192, 0, 2, 1], destination: [192, 0, 2, 2],
      transportProtocol: 99, hops: 64, mtu: 1500)
    guard case .packet(let packet) = rawOutput(route, [1, 2, 3]) else {
      return XCTFail("raw output rejected valid packet")
    }
    XCTAssertEqual(packet.count, 23)
    XCTAssertEqual(packet[0], 0x45)
    XCTAssertEqual(packet[9], 99)
    XCTAssertEqual(Array(packet[12..<16]), [192, 0, 2, 1])
    XCTAssertEqual(Array(packet[16..<20]), [192, 0, 2, 2])
    XCTAssertEqual(Array(packet[20...]), [1, 2, 3])
    XCTAssertEqual(sumBytes(packet, 0, 20, 0), 0xffff)
  }

  func testIcmpOutputOwnsChecksumAndRawViewParsesIt() {
    let route = RawRoute(
      family: .v4, source: [127, 0, 0, 1], destination: [127, 0, 0, 1],
      transportProtocol: 1, hops: 64, mtu: 1500)
    // Type 8 echo request, code 0, checksum bytes deliberately garbage:
    // they are kernel-owned at this endpoint layer.
    guard case .packet(let packet) = icmpOutput(route, [8, 0, 0xaa, 0xbb, 0, 1, 0, 2]) else {
      return XCTFail("icmp output rejected valid message")
    }
    guard let view = ipPayloadView(packet) else { return XCTFail("raw packet did not parse") }
    XCTAssertEqual(view.transportProtocol, 1)
    XCTAssertEqual(view.header, 20)
    XCTAssertEqual(view.end, packet.count)
    let message = packet[view.header..<view.end]
    XCTAssertTrue(icmpChecksumValid(message, v6: false, source: view.source, destination: view.destination))
    XCTAssertEqual(Array(message.prefix(2)), [8, 0])
  }

  func testRawMailboxBudgetAndReceiveCounters() {
    guard let mailbox = RawMailbox(
      koid: 1, process: 2, kind: .raw, family: .v4, local: [127, 0, 0, 1],
      protocolNumber: 99, interface: 1, epoch: 1, packets: 1, bytes: 3)
    else { return XCTFail("mailbox init") }
    XCTAssertTrue(mailbox.enqueue([1, 2, 3], source: [127, 0, 0, 1], sourcePort: 99, at: 10))
    XCTAssertFalse(mailbox.enqueue([4], source: [127, 0, 0, 1], sourcePort: 99, at: 11))
    XCTAssertEqual(mailbox.count, 1)
    XCTAssertEqual(mailbox.bytesQueued, 3)
    mailbox.dequeue(deliveredBytes: 2)
    XCTAssertEqual(mailbox.bytesReceived, 2)
    XCTAssertEqual(mailbox.count, 0)
    XCTAssertEqual(mailbox.bytesQueued, 0)
  }

  func testRawIcmpTapKeepsWireChecksumWhileIcmpEndpointOwnsIt() {
    let pump = NetPump(capacity: 4)
    guard
      let raw = RawMailbox(
        koid: 11, process: 21, kind: .raw, family: .v4, local: [192, 0, 2, 2],
        protocolNumber: 1, interface: 5, epoch: 9, packets: 8, bytes: 4096),
      let icmp = RawMailbox(
        koid: 12, process: 22, kind: .icmp, family: .v4, local: [192, 0, 2, 2],
        protocolNumber: 0, interface: 5, epoch: 9, packets: 8, bytes: 4096)
    else { return XCTFail("mailbox init") }
    pump.addRawMailbox(raw)
    pump.addRawMailbox(icmp)
    let route = RawRoute(
      family: .v4, source: [192, 0, 2, 1], destination: [192, 0, 2, 2],
      transportProtocol: 1, hops: 64, mtu: 1500)
    guard case .packet(let valid) = icmpOutput(route, [8, 0, 0, 0, 0, 1, 0, 2])
    else { return XCTFail("icmp output") }
    func input(_ packet: [UInt8], at now: UInt64) {
      _ = pump.inputWire(
        packet, interface: 5, epoch: 9, mtu: 1500, at: now,
        permit: { _ in true }, initial: { (77, nil) }, canPromote: { true },
        accept: { _, _ in }, datagramPermit: { _, _, _ in true }, publish: { _ in true })
    }
    input(valid, at: 10)
    XCTAssertEqual(raw.count, 1)
    XCTAssertEqual(icmp.count, 1)
    let wireMessage = Array(valid[20...])
    XCTAssertEqual(raw.message(at: 0).bytes, wireMessage)
    XCTAssertNotEqual(Array(wireMessage[2..<4]), [0, 0])
    XCTAssertEqual(Array(icmp.message(at: 0).bytes[2..<4]), [0, 0])

    var invalid = valid
    invalid[22] ^= 0xff
    input(invalid, at: 11)
    XCTAssertEqual(raw.count, 2, "raw transport payloads are wire-exact even when ICMP rejects them")
    XCTAssertEqual(icmp.count, 1, "ICMP endpoints receive only checksum-valid messages")
    XCTAssertEqual(raw.message(at: 1).bytes, Array(invalid[20...]))
  }

  func testIcmpV6ChecksumUsesPseudoHeader() {
    let source: [UInt8] = [0x20, 0x01, 0x0d, 0xb8] + [UInt8](repeating: 0, count: 11) + [1]
    let destination: [UInt8] = [0x20, 0x01, 0x0d, 0xb8] + [UInt8](repeating: 0, count: 11) + [2]
    let route = RawRoute(
      family: .v6, source: source, destination: destination,
      transportProtocol: 58, hops: 64, mtu: 1500)
    let message: [UInt8] = [128, 0, 0, 0, 0x12, 0x34, 0, 1, 9, 8, 7]
    guard case .packet(let packet) = icmpOutput(route, message) else {
      return XCTFail("icmp v6 output rejected valid message")
    }
    guard let view = ipPayloadView(packet) else { return XCTFail("v6 packet did not parse") }
    XCTAssertEqual(view.family, .v6)
    XCTAssertEqual(view.transportProtocol, 58)
    XCTAssertEqual(packet.count, 40 + message.count)
    XCTAssertTrue(
      icmpChecksumValid(
        packet[view.header..<view.end], v6: true,
        source: view.source, destination: view.destination))
  }
}
