import TarwinNetIPv6
import XCTest

@testable import TarwinNet

final class AccEcnTests: XCTestCase {
  func testNegotiationTable2ClientDecode() {
    XCTAssertEqual(clientModeAccEcn(0b010), .accurate(synMark: .notEct))
    XCTAssertEqual(clientModeAccEcn(0b011), .accurate(synMark: .ect1))
    XCTAssertEqual(clientModeAccEcn(0b100), .accurate(synMark: .ect0))
    XCTAssertEqual(clientModeAccEcn(0b110), .accurate(synMark: .ce))
    XCTAssertEqual(clientModeAccEcn(0b001), .classic)
    XCTAssertEqual(clientModeAccEcn(0b000), .notEcn)
    XCTAssertEqual(clientModeAccEcn(0b111), .broken)
    XCTAssertEqual(clientModeAccEcn(0b101), .broken)
  }
  private func clientModeAccEcn(_ ace: UInt8) -> AccEcnMode {
    AccEcnNegotiation.clientMode(synAckAce: ace)
  }

  func testServerAnswerReflectsSynMark() {
    XCTAssertEqual(AccEcnNegotiation.serverAnswer(synAce: 0b111, synMark: .notEct, accurate: true), 0b010)
    XCTAssertEqual(AccEcnNegotiation.serverAnswer(synAce: 0b111, synMark: .ect1, accurate: true), 0b011)
    XCTAssertEqual(AccEcnNegotiation.serverAnswer(synAce: 0b111, synMark: .ect0, accurate: true), 0b100)
    XCTAssertEqual(AccEcnNegotiation.serverAnswer(synAce: 0b111, synMark: .ce, accurate: true), 0b110)
    // Classic RFC 3168 client gets the classic answer; non-ECN gets none.
    XCTAssertEqual(AccEcnNegotiation.serverAnswer(synAce: 0b011, synMark: .notEct, accurate: true), 0b001)
    XCTAssertEqual(AccEcnNegotiation.serverAnswer(synAce: 0b000, synMark: .notEct, accurate: true), 0b000)
    // A server without AccECN never emits the confirming combinations.
    let answer = AccEcnNegotiation.serverAnswer(synAce: 0b111, synMark: .ect0, accurate: false)
    XCTAssertFalse([0b010, 0b011, 0b100, 0b110].contains(answer))
  }

  func testAceValueBitLayout() {
    // AE is the most significant of the three bits, ECE the least.
    XCTAssertEqual(aceValue(ae: true, cwr: true, ece: true), 0b111)
    XCTAssertEqual(aceValue(ae: true, cwr: false, ece: false), 0b100)
    XCTAssertEqual(aceValue(ae: false, cwr: true, ece: false), 0b010)
    XCTAssertEqual(aceValue(ae: false, cwr: false, ece: true), 0b001)
  }

  func testReceiverCountsAndWrapsModuloEight() {
    var r = AccEcnReceiver()
    XCTAssertEqual(r.cep, 5)
    XCTAssertEqual(r.ace, 5)
    r.cePacket()
    r.cePacket()
    r.cePacket()  // cep 8 — wraps the 3-bit field to 0
    XCTAssertEqual(r.cep, 8)
    XCTAssertEqual(r.ace, 0)
  }

  func testReceiverSynAckCeIncrementsOnceOnly() {
    var r = AccEcnReceiver()
    r.ceSynAck()
    XCTAssertEqual(r.cep, 6)
    r.ceSynAck()
    r.ceSynAck()
    XCTAssertEqual(r.cep, 6)
    // Normal counting continues afterwards.
    r.cePacket()
    XCTAssertEqual(r.cep, 7)
  }

  func testSenderDecodeMinimumIncrement() {
    var s = AccEcnSender()
    // Receiver at cep 6 sends ACE 6; one new CE mark reported.
    let delta = s.decode(ace: 6, newlyAckedBytes: 1460, newlyAckedTime: false, mss: 1460)
    XCTAssertEqual(delta, 1)
    XCTAssertEqual(s.cep, 6)
  }

  func testSenderDecodeWrapsAroundEight() {
    var s = AccEcnSender()
    s.cep = 5
    // Receiver sends ACE 1 — minimum increment is 4 (5→6→7→0→1).
    let delta = s.decode(ace: 1, newlyAckedBytes: 4 * 1460, newlyAckedTime: false, mss: 1460)
    XCTAssertEqual(delta, 4)
    XCTAssertEqual(s.cep, 9)
  }

  func testSenderDecodeSafetyAlgorithmRfcExample() {
    var s = AccEcnSender()
    // RFC 9768 A.2.1 example: 9 full-sized segments, minimum increment 2 —
    // safe to assume exactly 2 marks.
    s.cep = 6  // so ACE 0 means minimum increment 2
    let nine = s.decode(ace: 0, newlyAckedBytes: 9 * 1460, newlyAckedTime: false, mss: 1460)
    XCTAssertEqual(nine, 2)
    // But with 10 full-sized segments the wrap must be assumed: 10 marks.
    var t = AccEcnSender()
    t.cep = 6
    let ten = t.decode(ace: 0, newlyAckedBytes: 10 * 1460, newlyAckedTime: false, mss: 1460)
    XCTAssertEqual(ten, 10)
  }

  func testSenderIgnoresSupersededAck() {
    var s = AccEcnSender()
    XCTAssertNil(s.decode(ace: 7, newlyAckedBytes: 0, newlyAckedTime: false, mss: 1460))
    XCTAssertEqual(s.cep, 5)
  }

  func testServerHandshakeTable4() {
    var s = AccEcnSender()
    XCTAssertEqual(s.serverHandshake(ace: 0b010), .some(.notEct))
    XCTAssertEqual(s.cep, 5)
    XCTAssertEqual(s.serverHandshake(ace: 0b011), .some(.ect1))
    XCTAssertEqual(s.serverHandshake(ace: 0b100), .some(.ect0))
    XCTAssertEqual(s.serverHandshake(ace: 0b110), .some(.ce))
    XCTAssertEqual(s.cep, 6)
    // Zeroed ACE disables CE feedback.
    XCTAssertEqual(s.serverHandshake(ace: 0b000), .some(nil))
  }

  func testHandshakeEncodingMatchesTable3() {
    XCTAssertEqual(accEcnHandshakeAce(.notEct), 0b010)
    XCTAssertEqual(accEcnHandshakeAce(.ect1), 0b011)
    XCTAssertEqual(accEcnHandshakeAce(.ect0), 0b100)
    XCTAssertEqual(accEcnHandshakeAce(.ce), 0b110)
  }

  func testIpEcnExtractionBothFamilies() {
    var v4 = [UInt8](repeating: 0, count: 20)
    v4[0] = 0x45
    v4[1] = 0x02  // ECT(0)
    XCTAssertEqual(ipEcn(v4), .ect0)
    v4[1] = 0x03
    XCTAssertEqual(ipEcn(v4), .ce)
    v4[1] = 0xfc  // low two bits zero: Not-ECT despite the rest
    XCTAssertEqual(ipEcn(v4), .notEct)
    var v6 = [UInt8](repeating: 0, count: 40)
    v6[0] = 0x60
    v6[1] = 0x30  // traffic class bits 6-7 set: CE
    XCTAssertEqual(ipEcn(v6), .ce)
    v6[1] = 0x20  // bit 6 only: ECT(0)
    XCTAssertEqual(ipEcn(v6), .ect0)
    v6[1] = 0xc0  // top bits are diffserv, not ECN
    XCTAssertEqual(ipEcn(v6), .notEct)
    XCTAssertNil(ipEcn([]))
    XCTAssertNil(ipEcn([0x45]))
  }
  func testByteReceiverCountsPayloadByCodepointAndNotControlPackets() {
    var r = AccEcnByteReceiver()
    XCTAssertEqual(r.e0b, 1)
    XCTAssertEqual(r.ceb, 0)
    XCTAssertEqual(r.e1b, 1)
    r.data(.ect0, bytes: 100)
    r.data(.ce, bytes: 40)
    r.data(.ect1, bytes: 7)
    r.data(.ce, bytes: 0)  // control packets never alter byte counters
    XCTAssertEqual(r.e0b, 101)
    XCTAssertEqual(r.ceb, 40)
    XCTAssertEqual(r.e1b, 8)
  }

  func testAccEcnOptionWireRoundTripBothOrdersThroughTcpSegment() {
    let path = TcpPath(
      local: [192, 0, 2, 1], remote: [198, 51, 100, 2], localPort: 1234, remotePort: 443,
      mtu: 1500)!
    for order: UInt8 in [0, 1] {
      let raw = accEcnOptionBytes(order: order, e0b: 0x010203, ceb: 0x040506, e1b: 0x070809)
      XCTAssertEqual(raw.count, 11)
      let frame = path.encode(10, 20, 0x10, 4096, raw, [], ae: false)
      guard let segment = tcpSegment(frame), let parsed = segment.options.accEcn
      else { return XCTFail("AccECN option did not parse") }
      XCTAssertEqual(parsed.order, order)
      XCTAssertEqual(parsed.e0b, 0x010203)
      XCTAssertEqual(parsed.ceb, 0x040506)
      XCTAssertEqual(parsed.e1b, 0x070809)
    }
  }

  func testByteSenderDecodesModuloCountersAndIgnoresSupersededAcks() {
    var s = AccEcnByteSender()
    let option = AccEcnOption(order: 0, e0b: 2, ceb: 1460, e1b: 1)
    guard let delta = s.decode(option, newlyAckedBytes: 1460, newlyAckedTime: false)
    else { return XCTFail("fresh option rejected") }
    XCTAssertEqual(delta.e0Bytes, 1)
    XCTAssertEqual(delta.ceBytes, 1460)
    XCTAssertEqual(delta.e1Bytes, 0)
    XCTAssertEqual(s.ceb, 1460)
    XCTAssertNil(s.decode(option, newlyAckedBytes: 0, newlyAckedTime: false))

    // RFC 9768 Appendix A.1's example: local low bits 1, wire field 1461,
    // modulo-2^24 forward difference 1460 even across the 24-bit wrap.
    var wrapped = AccEcnByteSender()
    wrapped.ceb = 33_554_433
    let wrap = wrapped.decode(
      AccEcnOption(order: 0, e0b: nil, ceb: 1461, e1b: nil),
      newlyAckedBytes: 0, newlyAckedTime: true)
    XCTAssertEqual(wrap?.ceBytes, 1460)
    XCTAssertEqual(wrapped.ceb, 33_555_893)
  }

}
