import TarwinNetIPv6
import XCTest

@testable import TarwinNet

final class TcpDssTests: XCTestCase {
  private let clientKey: UInt64 = 0x1111_2222_3333_4444
  private let serverKey: UInt64 = 0xaaaa_bbbb_cccc_dddd
  private var clientIdsn: UInt64 { mptcpIdsn(clientKey, sha256: TarwinNet.sha256) &+ 1 }
  private var serverIdsn: UInt64 { mptcpIdsn(serverKey, sha256: TarwinNet.sha256) &+ 1 }

  private final class Box {
    var connection: TcpConnection?
    var captured: [[UInt8]] = []
  }
  private func mpOption(_ body: [UInt8]) -> [UInt8] {
    [30, UInt8(2 + body.count)] + body
  }
  /// Established client connection: handshake with honest server, third ACK sent.
  private func open(_ box: Box) {
    let synAckBody = MpCapable(
      version: 1, flags: MpCapable.flagHmacSha256, senderKey: serverKey, receiverKey: nil,
      dataLevelLength: nil
    ).encode(role: .synAck, checksum: false)
    var options: [UInt8] = [2, 4, 5, 0xb4]
    options += mpOption(synAckBody)
    while options.count % 4 != 0 { options.append(1) }
    let synAckBytes = wire(70, [], flags: 18, options: options, ack: 1001, window: 60000)
    let synAck = tcpSegment(synAckBytes)!
    let path = TcpPath(
      local: synAck.destination, remote: synAck.source, localPort: synAck.destinationPort,
      remotePort: synAck.sourcePort, mtu: 1500)!
    box.connection = TcpConnection(
      path: path, initialSequence: 1000, receiveBytes: 65536, retries: 3,
      multipathKey: clientKey)!
    XCTAssertTrue(box.connection?.connect(at: 0) { _ in true } == true)
    XCTAssertTrue(box.connection?.input(synAck, at: 1) { _ in true } == true)
    // absorb the handshake third ack
    _ = box.connection?.pump(at: 2) { _ in true }
    let confirmation = DssOption(
      dataAck: clientIdsn, dataSequence: nil, subflowSequence: nil,
      dataLevelLength: nil, checksum: nil, dataFin: false
    ).encode(ack64: true, dsn64: false)
    options = mpOption(confirmation)
    while options.count % 4 != 0 { options.append(1) }
    let ack = tcpSegment(wire(71, [], flags: 16, options: options, ack: 1001, window: 60000))!
    XCTAssertTrue(box.connection?.input(ack, at: 2) { _ in true } == true)
  }

  func testDataSegmentsCarryLinearMapping() {
    let box = Box()
    open(box)
    XCTAssertEqual(box.connection?.multipathOutcome, .capable(checksum: false))
    var segments: [TcpSegment] = []
    let written = box.connection?.write([UInt8](repeating: 7, count: 100)[...], at: 3) {
      segments.append(tcpSegment($0)!)
      return true
    }
    XCTAssertEqual(written, 100)
    XCTAssertFalse(segments.isEmpty)
    let first = segments[0]
    guard let mp = first.options.multipath.first(where: { $0.subtype == 2 }),
      let dss = DssOption.decode(mp.body, checksumNegotiated: false)
    else { return XCTFail("no DSS on data segment") }
    // The first payload byte is relative sequence 1, regardless of TCP ISN.
    XCTAssertEqual(dss.subflowSequence, 1)
    XCTAssertEqual(dss.dataSequence, clientIdsn)
    XCTAssertEqual(dss.dataLevelLength, UInt16(first.payload.count))
    // data ack rides along, starting at the peer idsn
    XCTAssertEqual(dss.dataAck, serverIdsn)
  }

  func testFirstDataRepeatsCapableUntilDataAck() {
    for required in [false, true] {
      let synAckBody = MpCapable(
        version: 1, flags: MpCapable.flagHmacSha256 | (required ? MpCapable.flagChecksum : 0),
        senderKey: serverKey, receiverKey: nil, dataLevelLength: nil
      ).encode(role: .synAck, checksum: false)
      var options: [UInt8] = [2, 4, 5, 0xb4] + mpOption(synAckBody)
      while options.count % 4 != 0 { options.append(1) }
      let synAck = tcpSegment(wire(70, [], flags: 18, options: options, ack: 1001, window: 60000))!
      let path = TcpPath(
        local: synAck.destination, remote: synAck.source, localPort: synAck.destinationPort,
        remotePort: synAck.sourcePort, mtu: 1500)!
      var connection = TcpConnection(
        path: path, initialSequence: 1000, receiveBytes: 65536,
        multipathKey: clientKey, multipathRequireChecksum: required)!
      XCTAssertTrue(connection.connect(at: 0) { _ in true })
      XCTAssertTrue(connection.input(synAck, at: 1) { _ in true })
      // Simulate loss of the pure third ACK.
      XCTAssertTrue(connection.pump(at: 2) { _ in true })
      let payload: [UInt8] = [1, 2, 3]
      XCTAssertEqual(connection.write(payload[...], at: 3) { _ in false }, 0)
      var first: [UInt8] = []
      XCTAssertEqual(connection.write(payload[...], at: 4) { first = $0; return true }, 3)
      guard let segment = tcpSegment(first),
        let option = segment.options.multipath.first(where: { $0.subtype == 0 }),
        let capable = MpCapable.decode(option.body)
      else { return XCTFail("missing first-data MP_CAPABLE") }
      XCTAssertEqual(capable.senderKey, clientKey)
      XCTAssertEqual(capable.receiverKey, serverKey)
      XCTAssertEqual(capable.dataLevelLength, 3)
      XCTAssertEqual(capable.dataChecksum, required
        ? mpDssChecksum(dsn: clientIdsn, subflowSequence: 1, dataLevelLength: 3, payload: payload)
        : nil)
      XCTAssertFalse(segment.options.multipath.contains { $0.subtype == 2 })
      var retransmitted: [UInt8] = []
      XCTAssertTrue(connection.pump(at: 5_000_000_000) { retransmitted = $0; return true })
      guard let retry = tcpSegment(retransmitted),
        let retryOption = retry.options.multipath.first(where: { $0.subtype == 0 })
      else { return XCTFail("missing retransmitted MP_CAPABLE") }
      XCTAssertEqual(Array(retryOption.body), Array(option.body))
      XCTAssertEqual(Array(retry.payload), payload)

      let dataAck = DssOption(
        dataAck: clientIdsn &+ 3, dataSequence: nil, subflowSequence: nil,
        dataLevelLength: nil, checksum: nil, dataFin: false
      ).encode(ack64: true, dsn64: false)
      options = mpOption(dataAck)
      while options.count % 4 != 0 { options.append(1) }
      let ack = tcpSegment(wire(71, [], flags: 16, options: options, ack: 1004, window: 60000))!
      XCTAssertTrue(connection.input(ack, at: 5_000_000_001) { _ in true })
      var subsequent: [UInt8] = []
      XCTAssertEqual(connection.write([4][...], at: 5_000_000_002) { subsequent = $0; return true }, 1)
      guard let second = tcpSegment(subsequent) else { return XCTFail("missing second data") }
      XCTAssertTrue(second.options.multipath.contains { $0.subtype == 2 })
      XCTAssertFalse(second.options.multipath.contains { $0.subtype == 0 })
    }
  }

  func testMappingAdvancesWithSubflowSequence() {
    let box = Box()
    open(box)
    // Mapping sequencing is under test, not Nagle's small-write inhibition.
    box.connection?.corkSmallWrites = false
    var segments: [TcpSegment] = []
    _ = box.connection?.write([UInt8](repeating: 7, count: 100)[...], at: 3) {
      segments.append(tcpSegment($0)!)
      return true
    }
    _ = box.connection?.write([UInt8](repeating: 8, count: 100)[...], at: 4) {
      segments.append(tcpSegment($0)!)
      return true
    }
    XCTAssertEqual(segments.count, 2)
    guard let second = segments.last,
      let mp = second.options.multipath.first(where: { $0.subtype == 2 }),
      let dss = DssOption.decode(mp.body, checksumNegotiated: false)
    else { return XCTFail() }
    XCTAssertEqual(dss.dataSequence, clientIdsn &+ 100)
    XCTAssertEqual(dss.subflowSequence, 101)
  }

  func testRelativeSequenceAcrossTcpWrap() {
    let synAckBody = MpCapable(
      version: 1, flags: MpCapable.flagHmacSha256, senderKey: serverKey,
      receiverKey: nil, dataLevelLength: nil
    ).encode(role: .synAck, checksum: false)
    var options = [UInt8](arrayLiteral: 2, 4, 5, 0xb4) + mpOption(synAckBody)
    while options.count % 4 != 0 { options.append(1) }
    let synAck = tcpSegment(
      wire(UInt32.max, [], flags: 18, options: options, ack: 0, window: 60000))!
    let path = TcpPath(
      local: synAck.destination, remote: synAck.source, localPort: synAck.destinationPort,
      remotePort: synAck.sourcePort, mtu: 1500)!
    var connection = TcpConnection(
      path: path, initialSequence: UInt32.max, receiveBytes: 65536, retries: 3,
      multipathKey: clientKey)!
    XCTAssertTrue(connection.connect(at: 0) { _ in true })
    XCTAssertTrue(connection.input(synAck, at: 1) { _ in true })
    _ = connection.pump(at: 2) { _ in true }
    let confirmation = DssOption(
      dataAck: clientIdsn, dataSequence: nil, subflowSequence: nil,
      dataLevelLength: nil, checksum: nil, dataFin: false
    ).encode(ack64: true, dsn64: false)
    options = mpOption(confirmation)
    while options.count % 4 != 0 { options.append(1) }
    let confirmed = tcpSegment(wire(0, [], flags: 16, options: options, ack: 0, window: 60000))!
    XCTAssertTrue(connection.input(confirmed, at: 2) { _ in true })
    var transmitted: [UInt8] = []
    XCTAssertEqual(connection.write([1, 2, 3][...], at: 3) { transmitted = $0; return true }, 3)
    guard let segment = tcpSegment(transmitted),
      let option = segment.options.multipath.first(where: { $0.subtype == 2 }),
      let mapping = DssOption.decode(option.body, checksumNegotiated: false)
    else { return XCTFail("missing mapping") }
    XCTAssertEqual(segment.sequence, 0)
    XCTAssertEqual(mapping.subflowSequence, 1)

    let peerMapping = DssOption(
      dataAck: nil, dataSequence: serverIdsn, subflowSequence: 1,
      dataLevelLength: 3, checksum: nil, dataFin: false
    ).encode(ack64: false, dsn64: true)
    options = mpOption(peerMapping)
    while options.count % 4 != 0 { options.append(1) }
    let inbound = tcpSegment(wire(0, [4, 5, 6], flags: 16, options: options, ack: 0, window: 60000))!
    XCTAssertTrue(connection.input(inbound, at: 4) { _ in true })
    XCTAssertEqual(connection.multipathDataAckSent, serverIdsn &+ 3)
  }

  func testIncomingMappingAdvancesDataAck() {
    let box = Box()
    open(box)
    // server sends 50 bytes at its first data position with linear DSS:
    // TCP sequence 71 is relative subflow sequence 1.
    let dss = DssOption(
      dataAck: clientIdsn, dataSequence: serverIdsn, subflowSequence: 1,
      dataLevelLength: 50, checksum: nil, dataFin: false)
    let body = dss.encode(ack64: false, dsn64: false)
    var options = mpOption(body)
    while options.count % 4 != 0 { options.append(1) }
    let payload = [UInt8](repeating: 9, count: 50)
    let segment = tcpSegment(wire(71, payload, flags: 16, options: options, ack: 1001, window: 60000))!
    XCTAssertTrue(box.connection?.input(segment, at: 5) { _ in true } == true)
    XCTAssertEqual(box.connection?.multipathDataAckSent, serverIdsn &+ 50)
    // the peer's data ack of our first byte positions is captured
    XCTAssertEqual(box.connection?.multipathDataAcked, clientIdsn)
  }

  func testNonLinearMappingIgnored() {
    let box = Box()
    open(box)
    // mapping with wrong ssn (not the segment's sequence) is ignored
    let dss = DssOption(
      dataAck: clientIdsn, dataSequence: serverIdsn, subflowSequence: 999,
      dataLevelLength: 50, checksum: nil, dataFin: false)
    let body = dss.encode(ack64: false, dsn64: false)
    var options = mpOption(body)
    while options.count % 4 != 0 { options.append(1) }
    let segment = tcpSegment(
      wire(71, [UInt8](repeating: 9, count: 50), flags: 16, options: options, ack: 1001, window: 60000))!
    XCTAssertTrue(box.connection?.input(segment, at: 5) { _ in true } == true)
    XCTAssertEqual(box.connection?.multipathDataAckSent, serverIdsn)
  }

  func testRetransmissionCarriesSameMapping() {
    let box = Box()
    open(box)
    var first: TcpSegment?
    _ = box.connection?.write([UInt8](repeating: 7, count: 100)[...], at: 3) {
      first = tcpSegment($0)
      return true
    }
    // force retransmission: pump past the rto without any ack
    var second: TcpSegment?
    _ = box.connection?.pump(at: 5_000_000_000) {
      second = tcpSegment($0)
      return true
    }
    guard let first, let second else { return XCTFail("no retransmission") }
    func mapping(_ s: TcpSegment) -> DssOption? {
      guard let mp = s.options.multipath.first(where: { $0.subtype == 2 }) else { return nil }
      return DssOption.decode(mp.body, checksumNegotiated: false)
    }
    XCTAssertEqual(mapping(first)?.dataSequence, mapping(second)?.dataSequence)
    XCTAssertEqual(mapping(first)?.subflowSequence, mapping(second)?.subflowSequence)
  }

  func testFinCarriesDataFinMapping() {
    let box = Box()
    open(box)
    var fin: TcpSegment?
    _ = box.connection?.finish(at: 3) {
      fin = tcpSegment($0)
      return true
    }
    // close may not emit immediately if nothing is written; pump to flush
    if fin == nil {
      _ = box.connection?.pump(at: 4) {
        if fin == nil { fin = tcpSegment($0) }
        return true
      }
    }
    guard let fin, fin.flags & 1 != 0 else { return XCTFail("no fin emitted") }
    guard let mp = fin.options.multipath.first(where: { $0.subtype == 2 }),
      let dss = DssOption.decode(mp.body, checksumNegotiated: false)
    else { return XCTFail("no DSS on fin") }
    XCTAssertTrue(dss.dataFin)
    // length covers just the fin position when no payload rides along
    XCTAssertEqual(dss.dataLevelLength, UInt16(fin.payload.count) + 1)
  }

  func testIncomingDataFinConsumesPosition() {
    let box = Box()
    open(box)
    let dss = DssOption(
      dataAck: clientIdsn, dataSequence: serverIdsn, subflowSequence: 1,
      dataLevelLength: 51, checksum: nil, dataFin: true)
    let body = dss.encode(ack64: false, dsn64: false)
    var options = mpOption(body)
    while options.count % 4 != 0 { options.append(1) }
    // 50 payload bytes + FIN: the fin occupies the 51st position
    let segment = tcpSegment(
      wire(71, [UInt8](repeating: 9, count: 50), flags: 17, options: options, ack: 1001, window: 60000))!
    XCTAssertTrue(box.connection?.input(segment, at: 5) { _ in true } == true)
    XCTAssertEqual(box.connection?.multipathDataAckSent, serverIdsn &+ 51)
    XCTAssertTrue(box.connection?.multipathPeerFinished == true)
  }

  func testPlainTcpCarriesNoDss() {
    // no multipath key: ordinary connection has no DSS anywhere
    let synAckBytes = wire(70, [], flags: 18, options: [2, 4, 5, 0xb4], ack: 1001, window: 60000)
    let synAck = tcpSegment(synAckBytes)!
    let path = TcpPath(
      local: synAck.destination, remote: synAck.source, localPort: synAck.destinationPort,
      remotePort: synAck.sourcePort, mtu: 1500)!
    var c = TcpConnection(path: path, initialSequence: 1000, receiveBytes: 65536, retries: 3)!
    XCTAssertTrue(c.connect(at: 0) { _ in true })
    XCTAssertTrue(c.input(synAck, at: 1) { _ in true })
    var captured: TcpSegment?
    _ = c.write([UInt8](repeating: 7, count: 100)[...], at: 3) {
      captured = tcpSegment($0)
      return true
    }
    XCTAssertNotNil(captured)
    XCTAssertTrue(captured?.options.multipath.isEmpty == true)
  }
}

extension TcpDssTests {
  // NOTE: regression for data-fin mapping arithmetic is in the fileprivate
  // helpers below; the semantic tests live in the main suite.
}
