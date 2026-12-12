import TarwinNetIPv6
import XCTest

@testable import TarwinNet

final class MpPipeLayoutTests: XCTestCase {
  private let clientKey: UInt64 = 0x1111
  private let serverKey: UInt64 = 0x2222
  private var clientIdsn: UInt64 { mptcpIdsn(clientKey, sha256: TarwinNet.sha256) &+ 1 }

  private func session() -> MpSession {
    MpSession(role: .initiator, localKey: clientKey, peerKey: serverKey, entropy: 9)
  }

  private func confirmCapable(_ connection: inout TcpConnection) -> Bool {
    let body = DssOption(
      dataAck: clientIdsn, dataSequence: nil, subflowSequence: nil,
      dataLevelLength: nil, checksum: nil, dataFin: false
    ).encode(ack64: true, dsn64: false)
    var options: [UInt8] = [30, UInt8(2 + body.count)] + body
    while options.count % 4 != 0 { options.append(1) }
    guard let segment = tcpSegment(wire(71, [], flags: 16, options: options, ack: 1001, window: 60000))
    else { return false }
    return connection.input(segment, at: 2) { _ in true }
  }

  private func openExternal() -> TcpConnection? {
    let synAckBody = MpCapable(
      version: 1, flags: MpCapable.flagHmacSha256, senderKey: serverKey, receiverKey: nil,
      dataLevelLength: nil
    ).encode(role: .synAck, checksum: false)
    var options: [UInt8] = [2, 4, 5, 0xb4, 30, UInt8(2 + synAckBody.count)] + synAckBody
    while options.count % 4 != 0 { options.append(1) }
    guard let synAck = tcpSegment(wire(70, [], flags: 18, options: options, ack: 1001, window: 60000)),
      let path = TcpPath(
        local: synAck.destination, remote: synAck.source, localPort: synAck.destinationPort,
        remotePort: synAck.sourcePort, mtu: 1500),
      var connection = TcpConnection(
        path: path, initialSequence: 1000, receiveBytes: 65536, retries: 3,
        multipathKey: clientKey)
    else { return nil }
    guard (connection.connect(at: 0) { _ in true }),
      (connection.input(synAck, at: 1) { _ in true })
    else { return nil }
    _ = connection.pump(at: 2) { _ in true }
    guard confirmCapable(&connection), connection.installScheduler() else { return nil }
    return connection
  }

  func testLayoutPartitionsTheWholePipeImage() {
    guard let layout = MpPipeLayout(
      receiveBytes: 4096, sendBytes: 8192, subflows: 3, chunks: 5,
      events: 7, echoes: 2, receiveRuns: 4)
    else { return XCTFail("layout refused valid geometry") }

    let wordRanges = [
      layout.schedulerWords, layout.schedulerFlightWords, layout.schedulerEarlyWords,
      layout.receiveRunWords, layout.sessionWords, layout.integrityWords,
      layout.pendingWords, layout.factWords, layout.controlWords, layout.echoWords,
    ]
    XCTAssertEqual(wordRanges.first?.lowerBound, 0)
    for index in wordRanges.indices.dropLast() {
      XCTAssertEqual(wordRanges[index].upperBound, wordRanges[index + 1].lowerBound)
    }
    XCTAssertEqual(wordRanges.last?.upperBound, layout.wordCount)

    let byteRanges = [layout.readableBytesRange, layout.schedulerRingRange, layout.receiveBytesRange]
    XCTAssertEqual(byteRanges.first?.lowerBound, 0)
    for index in byteRanges.indices.dropLast() {
      XCTAssertEqual(byteRanges[index].upperBound, byteRanges[index + 1].lowerBound)
    }
    XCTAssertEqual(byteRanges.last?.upperBound, layout.byteCount)
    XCTAssertEqual(layout.pathCount, 3)
    XCTAssertEqual(
      layout.storageBytes,
      layout.wordCount * 8 + layout.byteCount + 3 * MemoryLayout<LiaPath>.stride)
  }

  func testPipeRunsDirectlyOverOwnerSuppliedLayoutMemory() {
    guard let layout = MpPipeLayout(
      receiveBytes: 4096, sendBytes: 8192, subflows: 2, chunks: 4,
      events: 4, echoes: 2, receiveRuns: 4)
    else { return XCTFail("layout refused valid geometry") }
    let owner = MpPipeMemoryOwner(layout: layout)
    guard var pipe = MpPipe(
      session: session(), receiveBufferLimit: 2048, layout: layout,
      words: owner.words, bytes: owner.bytes, paths: owner.paths)
    else { return XCTFail("pipe refused exact owner memory") }

    XCTAssertNil(pipe.memoryOwner)
    XCTAssertTrue(pipe.addSubflow(1, mss: 1000, first: true))
    XCTAssertTrue(pipe.addSubflow(2, mss: 1000))
    XCTAssertFalse(pipe.addSubflow(3, mss: 1000))
    XCTAssertTrue(pipe.write([UInt8](repeating: 3, count: 32)[...]))
    XCTAssertEqual(pipe.bufferedBytes, 32)
    XCTAssertFalse(pipe.setSendBufferLimit(layout.sendBytes + 1))
    XCTAssertTrue(pipe.setSendBufferLimit(layout.sendBytes))
    XCTAssertTrue(pipe.adoptReceiveBufferLimit(1024))
    XCTAssertFalse(pipe.adoptReceiveBufferLimit(8192))
  }

  func testOwnerPipeAndHostedPipeEmitTheSameFirstDataMapping() {
    guard var hostedConnection = openExternal(), var ownerConnection = openExternal(),
      let layout = MpPipeLayout(
        receiveBytes: 4096, sendBytes: 8192, subflows: 2, chunks: 4,
        events: 4, echoes: 2, receiveRuns: 4)
    else { return XCTFail("fixture refused valid geometry") }
    var hosted = MpPipe(session: session(), receiveBufferLimit: 1 << 20)
    let owner = MpPipeMemoryOwner(layout: layout)
    guard var direct = MpPipe(
      session: session(), receiveBufferLimit: 2048, layout: layout,
      words: owner.words, bytes: owner.bytes, paths: owner.paths)
    else { return XCTFail("pipe refused exact owner memory") }

    XCTAssertTrue(hosted.addSubflow(1, mss: 1000, first: true))
    XCTAssertTrue(direct.addSubflow(1, mss: 1000, first: true))
    let payload = [UInt8](repeating: 7, count: 50)
    XCTAssertTrue(hosted.write(payload[...]))
    XCTAssertTrue(direct.write(payload[...]))

    var hostedWire: [UInt8] = []
    var directWire: [UInt8] = []
    let hostedMoved = hosted.service(subflow: 1, connection: &hostedConnection, at: 3, limit: 1000) {
      hostedWire = $0
      return true
    }
    let directMoved = direct.service(subflow: 1, connection: &ownerConnection, at: 3, limit: 1000) {
      directWire = $0
      return true
    }
    XCTAssertEqual(hostedMoved, 50)
    XCTAssertEqual(directMoved, 50)
    XCTAssertEqual(hostedWire, directWire)

    guard let segment = tcpSegment(directWire),
      let option = segment.options.multipath.first(where: { $0.subtype == 2 }),
      let dss = DssOption.decode(option.body, checksumNegotiated: false)
    else { return XCTFail("owner-memory pipe emitted no DSS mapping") }
    XCTAssertEqual(dss.dataSequence, clientIdsn)
    XCTAssertEqual(dss.dataLevelLength, 50)
    XCTAssertEqual(Array(segment.payload), payload)
  }

  func testLayoutMemoryPreservesBackupMarksAcrossItsWholeSubflowScale() {
    guard let layout = MpPipeLayout(
      receiveBytes: 1024, sendBytes: 1024, subflows: 4, chunks: 4,
      events: 4, echoes: 2, receiveRuns: 2)
    else { return XCTFail("layout refused valid geometry") }
    let owner = MpPipeMemoryOwner(layout: layout)
    guard var pipe = MpPipe(
      session: session(), receiveBufferLimit: 1024, layout: layout,
      words: owner.words, bytes: owner.bytes, paths: owner.paths)
    else { return XCTFail("pipe refused exact owner memory") }

    for id: UInt64 in 1...4 { pipe.setBackup(id, id % 2 == 0) }
    for id: UInt64 in 1...4 { XCTAssertTrue(pipe.addSubflow(id, mss: 1000, first: id == 1)) }
    XCTAssertFalse(pipe.addSubflow(5, mss: 1000))
    for id: UInt64 in 1...4 {
      XCTAssertTrue(pipe.hasSubflow(id))
      XCTAssertEqual(pipe.isBackup(id), id % 2 == 0)
    }

    XCTAssertTrue(pipe.write([UInt8](repeating: 5, count: layout.sendBytes)[...]))
    XCTAssertEqual(pipe.bufferedBytes, layout.sendBytes)
    XCTAssertEqual(pipe.sendBufferRemaining, 0)
    XCTAssertFalse(pipe.write([6][...]))
  }

  func testLayoutRejectsGeometryItsMechanismsCannotFormat() {
    XCTAssertNil(MpPipeLayout(receiveBytes: 0))
    XCTAssertNil(MpPipeLayout(receiveBytes: 1024, subflows: 0))
    XCTAssertNil(MpPipeLayout(receiveBytes: 1024, chunks: 0))
    XCTAssertNil(MpPipeLayout(receiveBytes: 1024, events: 0))
    XCTAssertNil(MpPipeLayout(receiveBytes: 1024, echoes: 0))
    XCTAssertNil(MpPipeLayout(receiveBytes: 1024, receiveRuns: 0))
  }
}
