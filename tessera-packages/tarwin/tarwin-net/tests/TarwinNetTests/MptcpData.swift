import TarwinNetIPv6
import XCTest

@testable import TarwinNet

final class MptcpDataTests: XCTestCase {
  // MARK: - Send plane

  func testSendSchedulesInConnectionOrderWithinLimit() {
    var plane = MpSendPlane(idsn: 1000)
    XCTAssertTrue(plane.write(Array(0..<100).map { UInt8($0) }[...]))
    var chunks: [(dsn: UInt64, n: Int)] = []
    while let (mapping, payload) = plane.schedule(subflow: 1, limit: 40) {
      chunks.append((mapping.dsn, payload.count))
      XCTAssertEqual(mapping.payloadBytes, payload.count)
      XCTAssertFalse(mapping.dataFin)
    }
    XCTAssertEqual(chunks.map(\.dsn), [1000, 1040, 1080])
    XCTAssertEqual(chunks.map(\.n), [40, 40, 20])
    XCTAssertNil(plane.schedule(subflow: 1, limit: 40))
  }

  func testSendFreesOnlyUnderBothLevelsRule() {
    var plane = MpSendPlane(idsn: 1000)
    _ = plane.write(Array(repeating: 1, count: 80)[...])
    let first = plane.schedule(subflow: 1, limit: 40)!
    let second = plane.schedule(subflow: 2, limit: 40)!
    // Data-acked but not subflow-acked: nothing frees.
    XCTAssertTrue(plane.dataAck(1080))
    XCTAssertEqual(plane.bufferedBytes, 80)
    // Subflow ack of the first chunk frees exactly its 40 bytes.
    plane.chunkSubflowAcknowledged(dsn: first.0.dsn, subflow: 1)
    XCTAssertEqual(plane.bufferedBytes, 40)
    // The reverse order frees identically: subflow ack first, then the
    // data ACK that covers it.
    plane.chunkSubflowAcknowledged(dsn: second.0.dsn, subflow: 2)
    XCTAssertEqual(plane.bufferedBytes, 0)
  }

  func testSendDataAckValidatesWirePositions() {
    var plane = MpSendPlane(idsn: 1000)
    _ = plane.write(Array(repeating: 1, count: 10)[...])
    XCTAssertFalse(plane.dataAck(1011))  // beyond written
    XCTAssertFalse(plane.dataAck(999))  // backwards
    XCTAssertFalse(plane.dataAck(1010))  // written but not assigned
    XCTAssertEqual(plane.bufferedBytes, 10)
    _ = plane.schedule(subflow: 1, limit: 10)
    plane.chunkSubflowAcknowledged(dsn: 1000, subflow: 1)
    XCTAssertTrue(plane.dataAck(1010))
    XCTAssertFalse(plane.dataAck(1005))  // backwards after advance
  }

  func testSendFinRidesLastPayloadChunk() {
    var plane = MpSendPlane(idsn: 1000)
    _ = plane.write(Array(repeating: 1, count: 50)[...])
    XCTAssertTrue(plane.writeFin())
    XCTAssertFalse(plane.write(Array(repeating: 1, count: 1)[...]))  // closed
    let first = plane.schedule(subflow: 1, limit: 40)!
    XCTAssertFalse(first.0.dataFin)
    let second = plane.schedule(subflow: 1, limit: 40)!
    XCTAssertTrue(second.0.dataFin)
    XCTAssertEqual(second.0.payloadBytes, 10)
    // RFC 8684 §3.3.3 example arithmetic: dsn 1050, 10 payload bytes
    // covering 1050–1059, fin at 1060, data-level length 11, data ACK 1061.
    XCTAssertEqual(second.0.dsn, 1040)
    XCTAssertEqual(second.0.dataLength, 11)
    XCTAssertEqual(second.0.end, 1051)
    XCTAssertTrue(plane.dataAck(1051))
  }

  func testShorteningUnpublishedMappingReturnsTailAndFin() {
    var plane = MpSendPlane(idsn: UInt64.max - 1)
    XCTAssertTrue(plane.write([1, 2, 3][...]))
    XCTAssertTrue(plane.writeFin())
    guard let (original, _) = plane.schedule(subflow: 1, limit: 3),
      let shortened = plane.shortenUnsent(original, to: 1)
    else { return XCTFail("no assignment") }
    XCTAssertFalse(shortened.dataFin)
    XCTAssertEqual(shortened.payloadBytes, 1)
    XCTAssertFalse(plane.dataAck(2))
    guard let (tail, bytes) = plane.schedule(subflow: 1, limit: 10)
    else { return XCTFail("tail was lost") }
    XCTAssertEqual(tail.dsn, UInt64.max)
    XCTAssertEqual(Array(bytes), [2, 3])
    XCTAssertTrue(tail.dataFin)
    XCTAssertEqual(tail.end, 2)
    XCTAssertTrue(plane.dataAck(2))
  }

  func testSendFinStandsAloneWhenDataAlreadyScheduled() {
    var plane = MpSendPlane(idsn: 1000)
    _ = plane.write(Array(repeating: 1, count: 40)[...])
    let data = plane.schedule(subflow: 1, limit: 40)!
    XCTAssertFalse(data.0.dataFin)
    XCTAssertTrue(plane.writeFin())
    let fin = plane.schedule(subflow: 1, limit: 40)!
    XCTAssertTrue(fin.0.dataFin)
    XCTAssertEqual(fin.0.payloadBytes, 0)
    XCTAssertEqual(fin.1.count, 0)
    XCTAssertEqual(fin.0.dsn, 1040)  // the fin position itself
    XCTAssertNil(plane.schedule(subflow: 1, limit: 40))
  }

  func testSubflowFailureReturnsDataAheadOfVirgin() {
    var plane = MpSendPlane(idsn: 1000)
    _ = plane.write(Array(0..<120).map { UInt8($0) }[...])
    let a = plane.schedule(subflow: 1, limit: 40)!
    let b = plane.schedule(subflow: 2, limit: 40)!
    XCTAssertEqual(Array(a.1), Array(0..<40).map { UInt8($0) })
    XCTAssertEqual(Array(b.1), Array(40..<80).map { UInt8($0) })
    // Subflow 2 fails: its bytes must reschedule ahead of the virgin 80–119.
    plane.subflowFailed(2)
    let c = plane.schedule(subflow: 3, limit: 40)!
    XCTAssertEqual(c.0.dsn, b.0.dsn)
    XCTAssertEqual(Array(c.1), Array(b.1))
    let d = plane.schedule(subflow: 3, limit: 40)!
    XCTAssertEqual(d.0.dsn, 1080)
    XCTAssertNil(plane.schedule(subflow: 3, limit: 40))
    // Subflow 1's chunk is untouched by another subflow's failure.
    XCTAssertTrue(plane.dataAck(1080))
    XCTAssertEqual(plane.bufferedBytes, 120)
    plane.chunkSubflowAcknowledged(dsn: a.0.dsn, subflow: 1)
    plane.chunkSubflowAcknowledged(dsn: c.0.dsn, subflow: 3)
    plane.chunkSubflowAcknowledged(dsn: d.0.dsn, subflow: 3)
    XCTAssertEqual(plane.bufferedBytes, 40)
  }

  func testFailedSubflowDoesNotResurrectDataAckedBytes() {
    var plane = MpSendPlane(idsn: 1000)
    _ = plane.write(Array(repeating: 1, count: 80)[...])
    let a = plane.schedule(subflow: 1, limit: 40)!
    _ = plane.schedule(subflow: 2, limit: 40)
    // Everything data-acked; subflow 1 never acknowledges at subflow
    // level, then fails. Its bytes are settled — nothing returns.
    XCTAssertTrue(plane.dataAck(1080))
    plane.chunkSubflowAcknowledged(dsn: a.0.dsn, subflow: 1)
    XCTAssertEqual(plane.bufferedBytes, 40)
    plane.subflowFailed(2)
    XCTAssertNil(plane.schedule(subflow: 3, limit: 40))
  }

  func testFailedSubflowReschedulesTcpAckedDataAndFin() {
    var plane = MpSendPlane(idsn: 1000)
    XCTAssertTrue(plane.write([1, 2, 3, 4]))
    XCTAssertTrue(plane.writeFin())
    let original = plane.schedule(subflow: 1, limit: 4)!
    plane.chunkSubflowAcknowledged(dsn: original.0.dsn, subflow: 1)
    XCTAssertTrue(plane.dataAck(1002))
    plane.subflowFailed(1)
    guard let retry = plane.schedule(subflow: 2, limit: 4) else {
      return XCTFail("TCP-acknowledged data must be reinjected")
    }
    XCTAssertEqual(retry.0.dsn, 1002)
    XCTAssertEqual(Array(retry.1), [3, 4])
    XCTAssertTrue(retry.0.dataFin)
    XCTAssertNil(plane.schedule(subflow: 2, limit: 4))
  }

  func testFailedSubflowReschedulesAcrossDsnWrap() {
    var plane = MpSendPlane(idsn: UInt64.max - 1)
    XCTAssertTrue(plane.write([1, 2, 3, 4]))
    let original = plane.schedule(subflow: 1, limit: 4)!
    plane.chunkSubflowAcknowledged(dsn: original.0.dsn, subflow: 1)
    XCTAssertTrue(plane.dataAck(0))
    plane.subflowFailed(1)
    guard let retry = plane.schedule(subflow: 2, limit: 4) else {
      return XCTFail("unacknowledged suffix must be reinjected")
    }
    XCTAssertEqual(retry.0.dsn, 0)
    XCTAssertEqual(Array(retry.1), [3, 4])
  }

  func testSendUnacknowledgedTipTracksSettlement() {
    var plane = MpSendPlane(idsn: 1000)
    XCTAssertNil(plane.unacknowledgedTip)
    _ = plane.write(Array(repeating: 1, count: 10)[...])
    XCTAssertEqual(plane.unacknowledgedTip, 1000)
    _ = plane.schedule(subflow: 1, limit: 10)
    plane.chunkSubflowAcknowledged(dsn: 1000, subflow: 1)
    XCTAssertTrue(plane.dataAck(1010))
    XCTAssertNil(plane.unacknowledgedTip)
  }

  func testSendNothingIsUnacknowledgedOnceTheFinSettles() {
    var plane = MpSendPlane(idsn: 1000)
    _ = plane.write([1, 2, 3])
    XCTAssertTrue(plane.writeFin())
    guard let (mapping, _) = plane.schedule(subflow: 1, limit: 10) else {
      return XCTFail("the data and its fin are owed")
    }
    XCTAssertTrue(mapping.dataFin)
    XCTAssertEqual(plane.unacknowledgedTip, 1000)
    plane.chunkSubflowAcknowledged(dsn: mapping.dsn, subflow: 1)
    XCTAssertTrue(plane.dataAck(mapping.end))
    XCTAssertNil(plane.unacknowledgedTip)
    XCTAssertEqual(plane.nextDataSequence, mapping.end)
  }

  // MARK: - Receive plane

  private func collect(
    _ plane: inout MpReceivePlane, dsn: UInt64, _ bytes: [UInt8], fin: Bool = false,
    capacity: Int = 64
  ) -> (delivered: [UInt8], ack: UInt64, completed: Bool) {
    var out: [UInt8] = []
    let done = plane.receive(dsn: dsn, payload: bytes[...], dataFin: fin, capacity: capacity) {
      out.append(contentsOf: $0)
    }
    return (out, plane.dataAck, done)
  }

  func testReceiveInOrderDeliversImmediately() {
    var plane = MpReceivePlane(idsn: 1000)
    let r = collect(&plane, dsn: 1000, [1, 2, 3])
    XCTAssertEqual(r.delivered, [1, 2, 3])
    XCTAssertEqual(r.ack, 1003)
    XCTAssertFalse(r.completed)
  }

  func testReceiveOutOfOrderHoldsUntilGapFills() {
    var plane = MpReceivePlane(idsn: 1000)
    var r = collect(&plane, dsn: 1003, [4, 5])
    XCTAssertEqual(r.delivered, [])
    XCTAssertEqual(r.ack, 1000)
    r = collect(&plane, dsn: 1000, [1, 2, 3])
    XCTAssertEqual(r.delivered, [1, 2, 3, 4, 5])
    XCTAssertEqual(r.ack, 1005)
  }

  func testDiscardHeldAcrossWrapDropsSuffixAndFin() {
    var plane = MpReceivePlane(idsn: UInt64.max - 2)
    _ = collect(&plane, dsn: UInt64.max, [3, 4], fin: true)
    plane.discardHeld(from: 0)
    let prefix = collect(&plane, dsn: UInt64.max - 2, [1, 2])
    XCTAssertEqual(prefix.delivered, [1, 2, 3])
    XCTAssertEqual(prefix.ack, 0)
    XCTAssertFalse(prefix.completed)
    let retry = collect(&plane, dsn: 0, [4], fin: true)
    XCTAssertEqual(retry.delivered, [4])
    XCTAssertEqual(retry.ack, 2)
    XCTAssertTrue(retry.completed)
  }

  func testReceiveOverlapFirstCopyWins() {
    var plane = MpReceivePlane(idsn: 1000)
    // The same sequence space arrives on two subflows with different
    // content — a retransmission collision. First copy wins outright.
    var r = collect(&plane, dsn: 1000, [1, 2, 3, 4])
    XCTAssertEqual(r.delivered, [1, 2, 3, 4])
    r = collect(&plane, dsn: 1000, [9, 9, 9, 9])
    XCTAssertEqual(r.delivered, [])
    XCTAssertEqual(r.ack, 1004)
    // Partial overlap ahead of the tip: only the new suffix delivers.
    r = collect(&plane, dsn: 1002, [77, 77, 5, 6])
    XCTAssertEqual(r.delivered, [5, 6])
    XCTAssertEqual(r.ack, 1006)
  }

  func testReceiveDuplicateAheadOfTipDiscardsOverlapWithHeld() {
    var plane = MpReceivePlane(idsn: 1000)
    // Two copies of the same out-of-order range; only one delivery when
    // the gap fills.
    _ = collect(&plane, dsn: 1002, [3, 4])
    _ = collect(&plane, dsn: 1002, [3, 4])
    let r = collect(&plane, dsn: 1000, [1, 2])
    XCTAssertEqual(r.delivered, [1, 2, 3, 4])
    XCTAssertEqual(r.ack, 1004)
  }

  func testReceiveFinConsumesOnePosition() {
    var plane = MpReceivePlane(idsn: 1000)
    // Attached: 3 payload bytes at 1000–1002, fin at 1003, ACK 1004.
    let r = collect(&plane, dsn: 1000, [1, 2, 3], fin: true)
    XCTAssertEqual(r.delivered, [1, 2, 3])
    XCTAssertEqual(r.ack, 1004)
    XCTAssertTrue(r.completed)
  }

  func testReceiveStandaloneFinAndOutOfOrderFin() {
    var plane = MpReceivePlane(idsn: 1000)
    // Fin arrives before its data: held, then completed by the gap fill.
    var r = collect(&plane, dsn: 1002, [], fin: true)
    XCTAssertFalse(r.completed)
    XCTAssertEqual(r.ack, 1000)
    r = collect(&plane, dsn: 1000, [1, 2])
    XCTAssertEqual(r.delivered, [1, 2])
    XCTAssertTrue(r.completed)
    XCTAssertEqual(r.ack, 1003)
  }

  func testReceiveCapacityDropsExcessHolding() {
    var plane = MpReceivePlane(idsn: 1000)
    // Capacity 4: the 6-byte out-of-order segment is dropped entirely.
    _ = collect(&plane, dsn: 1002, [9, 9, 9, 9, 9, 9], capacity: 4)
    let r = collect(&plane, dsn: 1000, [1, 2], capacity: 4)
    XCTAssertEqual(r.delivered, [1, 2])
    XCTAssertEqual(r.ack, 1002)
  }
}
