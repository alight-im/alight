import XCTest

@testable import TarwinNet

final class TcpMptcpTests: XCTestCase {
  private let responderKey: UInt64 = 0xaaaa_bbbb_cccc_dddd
  private func mpSynAck() -> [UInt8] {
    // SYN/ACK with MSS + MP_CAPABLE (responder key)
    let body = MpCapable(
      version: 1, flags: MpCapable.flagHmacSha256, senderKey: responderKey, receiverKey: nil,
      dataLevelLength: nil
    ).encode(role: .synAck, checksum: false)
    var options: [UInt8] = [2, 4, 5, 0xb4]
    options += [30, UInt8(2 + body.count)] + body
    // pad to 4-byte alignment: 4 + 12 = 16 already aligned
    return wire(70, [], flags: 18, options: options, ack: 1001, window: 60000)
  }
  private final class Box {
    var connection: TcpConnection?
    var synOut: [UInt8] = []
  }
  private func open(_ box: Box, multipathKey: UInt64?) {
    let synAckBytes = mpSynAck()
    let synAck = tcpSegment(synAckBytes)!
    let path = TcpPath(
      local: synAck.destination, remote: synAck.source, localPort: synAck.destinationPort,
      remotePort: synAck.sourcePort, mtu: 1500)!
    box.connection = TcpConnection(
      path: path, initialSequence: 1000, receiveBytes: 4096, retries: 3,
      multipathKey: multipathKey)!
    XCTAssertTrue(box.connection?.connect(at: 0) { box.synOut = $0; return true } == true)
    XCTAssertTrue(box.connection?.input(synAck, at: 1) { _ in true } == true)
  }

  func testSynCarriesMpCapableWhenNegotiating() {
    let box = Box()
    open(box, multipathKey: 0x1111_2222_3333_4444)
    guard let syn = tcpSegment(box.synOut) else { return XCTFail("syn decode") }
    XCTAssertEqual(syn.options.multipath.count, 1)
    XCTAssertEqual(syn.options.multipath[0].subtype, 0)
    let capable = MpCapable.decode(syn.options.multipath[0].body)
    XCTAssertEqual(capable?.version, 1)
    XCTAssertNotNil(capable)
  }

  func testHandshakeNegotiatesAndThirdAckCarriesBothKeys() {
    let box = Box()
    open(box, multipathKey: 0x1111_2222_3333_4444)
    guard box.connection != nil else { return XCTFail() }
    XCTAssertEqual(box.connection?.multipathOutcome, .capable(checksum: false))
    // the pure ACK completing the handshake carries the negotiated option
    var ackOut: [UInt8] = []
    XCTAssertTrue(box.connection?.pump(at: 2) { ackOut = $0; return true } == true)
    guard !ackOut.isEmpty, let ack = tcpSegment(ackOut) else {
      return XCTFail("no handshake ack emitted")
    }
    let mp = ack.options.multipath.first(where: { $0.subtype == 0 })
    XCTAssertNotNil(mp)
    guard let body = mp?.body, let capable = MpCapable.decode(body) else {
      return XCTFail("no MP_CAPABLE in third ack")
    }
    XCTAssertEqual(capable.senderKey, 0x1111_2222_3333_4444)
    XCTAssertEqual(capable.receiverKey, responderKey)
    // exactly one such option, exactly once: a later pure ack carries none
    var later: [[UInt8]] = []
    _ = box.connection?.pump(at: 3) { later.append($0); return true }
    for bytes in later {
      if let seg = tcpSegment(bytes) {
        XCTAssertTrue(seg.options.multipath.isEmpty)
      }
    }
  }

  func testNoMultipathKeyNoOptionsAnywhere() {
    let box = Box()
    open(box, multipathKey: nil)
    guard box.connection != nil else { return XCTFail() }
    guard let syn = tcpSegment(box.synOut) else { return XCTFail() }
    XCTAssertTrue(syn.options.multipath.isEmpty)
    XCTAssertNil(box.connection?.multipathOutcome)
    var ackOut: [UInt8] = []
    _ = box.connection?.pump(at: 2) { ackOut = $0; return true }
    if !ackOut.isEmpty, let ack = tcpSegment(ackOut) {
      XCTAssertTrue(ack.options.multipath.isEmpty)
    }
  }

  func testPlainSynAckAnswerFallsBackSilently() {
    // responder answers without MP_CAPABLE: fallback, connection still works
    let synAckBytes = wire(70, [], flags: 18, options: [2, 4, 5, 0xb4], ack: 1001, window: 60000)
    let synAck = tcpSegment(synAckBytes)!
    let path = TcpPath(
      local: synAck.destination, remote: synAck.source, localPort: synAck.destinationPort,
      remotePort: synAck.sourcePort, mtu: 1500)!
    var c = TcpConnection(
      path: path, initialSequence: 1000, receiveBytes: 4096, retries: 3,
      multipathKey: 0x1111_2222_3333_4444)!
    XCTAssertTrue(c.connect(at: 0) { _ in true })
    XCTAssertTrue(c.input(synAck, at: 1) { _ in true })
    XCTAssertEqual(c.multipathOutcome, .fallback)
    // data still flows as plain TCP
    var sent = 0
    let n = c.write([UInt8](repeating: 7, count: 1460)[...], at: 2) { _ in sent += 1; return true }
    XCTAssertEqual(n, 1460)
    XCTAssertEqual(sent, 1)
  }
}
