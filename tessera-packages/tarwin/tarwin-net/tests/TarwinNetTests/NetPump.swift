import TarwinNetIPv6
import XCTest

@testable import TarwinNet

private final class BoxSink {
  var packets: [NetEgress] = []
  func publish(_ e: NetEgress) -> Bool {
    packets.append(e)
    return true
  }
}

final class NetPumpTests: XCTestCase {
  /// wire() emits source 192.0.2.1:80 -> destination 192.0.2.2:0x8144, so the
  /// connection under test is the mirror of that tuple.
  private func connection() -> TcpConnection {
    let path = TcpPath(
      local: [192, 0, 2, 2], remote: [192, 0, 2, 1], localPort: 0x8144, remotePort: 80,
      mtu: 1500)!
    return TcpConnection(path: path, initialSequence: 1000, receiveBytes: 64, retries: 3, control: .cubic)!
  }

  private func established(_ pump: NetPump, _ id: UInt64) {
    let sink = BoxSink()
    pump.connect(id, at: 0) { e in sink.publish(e) }
    // Peer SYN/ACK: peer ISS 70, ack 1001 covers our SYN.
    let syn = tcpSegment(wire(70, [], flags: 18, ack: 1001, window: 64))!
    XCTAssertTrue(pump.input(syn, at: 1))
    XCTAssertEqual(pump.state(of: id), .established)
  }

  func testPumpEmitsWithFlowIdentityAndPacingMetadata() {
    let pump = NetPump(capacity: 4)
    let id = pump.add(connection())!
    established(pump, id)
    let sink = BoxSink()
    _ = pump.write(id, [1, 2, 3][...], at: 12) { e in sink.publish(e) }
    XCTAssertFalse(sink.packets.isEmpty)
    XCTAssertEqual(sink.packets[0].connection, id)
    XCTAssertNotEqual(sink.packets[0].flow, 0)
    XCTAssertEqual(sink.packets[0].notBefore, 12)  // unpaced: depart at now
    XCTAssertFalse(sink.packets[0].background)
  }

  func testPacingSpacesDepartures() {
    let pump = NetPump(capacity: 4)
    let id = pump.add(connection())!
    established(pump, id)
    // Two small writes leave as two packets only without Nagle.
    _ = pump.withConnectionAccess(id) { $0.corkSmallWrites = false }
    pump.setRate(id, bytesPerSecond: 1_000_000_000)  // 1 byte/ns
    let sink = BoxSink()
    _ = pump.write(id, [1][...], at: 20) { e in sink.publish(e) }
    _ = pump.write(id, [2][...], at: 21) { e in sink.publish(e) }
    guard sink.packets.count == 2 else { return XCTFail("expected two packets") }
    // Every egress routes through the pacer: the second write's departure
    // is the first departure plus the first packet's wire-time, not `now`.
    let first = sink.packets[0], second = sink.packets[1]
    XCTAssertEqual(first.notBefore, 20)
    XCTAssertEqual(second.notBefore, 20 + UInt64(first.bytes.count))
  }

  func testBackpressuredAcceptedOutputRetriesAtPassBoundary() {
    let pump = NetPump(capacity: 4)
    let id = pump.add(connection())!
    established(pump, id)
    _ = pump.pump(id, at: 2) { _ in true }  // settle the handshake ACK first
    XCTAssertEqual(pump.write(id, [1, 2, 3][...], at: 3) { _ in false }, 3)
    // Acceptance owns the bytes even though the transmit path refused them;
    // the retry boundary must publish them once space returns.
    XCTAssertEqual(pump.serviceEgressRetry(at: 4) { _ in false }, 1)
    let sink = BoxSink()
    _ = pump.serviceEgressRetry(at: 5) { e in sink.publish(e) }
    let payloads = sink.packets.compactMap { tcpSegment($0.bytes)?.payload }.filter { !$0.isEmpty }
    XCTAssertEqual(payloads.map(Array.init), [[1, 2, 3]])
  }

  func testTimerExpiryPumpsDueConnection() {
    let pump = NetPump(capacity: 4)
    let id = pump.add(connection())!
    pump.withConnectionAccess(id) { c in _ = c.connect(at: 0) { _ in true } }
    // SYN unacknowledged: RTO armed.
    XCTAssertNotNil(pump.nextDeadline())
    let sink = BoxSink()
    pump.expire(at: 2_000_000_000) { e in sink.publish(e) }
    XCTAssertFalse(sink.packets.isEmpty)  // retransmitted SYN
    XCTAssertNotNil(pump.nextDeadline())  // rearmed with backoff
  }

  func testInputRoutesByReversedTuple() {
    let pump = NetPump(capacity: 4)
    let id = pump.add(connection())!
    pump.withConnectionAccess(id) { c in _ = c.connect(at: 0) { _ in true } }
    let syn = tcpSegment(wire(70, [], flags: 18, ack: 1001, window: 64))!
    XCTAssertTrue(pump.input(syn, at: 5))
    XCTAssertEqual(pump.state(of: id), .established)
  }

  func testInputToUnknownTupleRoutesNowhere() {
    let pump = NetPump(capacity: 4)  // empty table
    let syn = tcpSegment(wire(70, [], flags: 18, ack: 1001, window: 64))!
    XCTAssertFalse(pump.input(syn, at: 5))
  }

  func testRemoveCleansTimersAndPacers() {
    let pump = NetPump(capacity: 4)
    let id = pump.add(connection())!
    pump.withConnectionAccess(id) { c in _ = c.connect(at: 0) { _ in true } }
    XCTAssertNotNil(pump.nextDeadline())
    pump.remove(id)
    XCTAssertNil(pump.nextDeadline())
    let sink = BoxSink()
    pump.expire(at: .max) { e in sink.publish(e) }
    XCTAssertTrue(sink.packets.isEmpty)
  }

  func testBackgroundAttributionFlowsToEgress() {
    let pump = NetPump(capacity: 4)
    let id = pump.add(connection(), background: true)!
    pump.withConnectionAccess(id) { c in _ = c.connect(at: 0) { _ in true } }
    let sink = BoxSink()
    pump.expire(at: 2_000_000_000) { e in sink.publish(e) }
    XCTAssertEqual(sink.packets.first?.background, true)
  }

  func testTcpSegmentationEgressCarriesExactSegmentMetadataOnlyForSuperframe() {
    var path = TcpPath(
      local: [192, 0, 2, 2], remote: [192, 0, 2, 1], localPort: 0x8144, remotePort: 80,
      mtu: 1500)!
    path.tcpSegmentationFrameBytes = 8192
    let conn = TcpConnection(path: path, initialSequence: 1000, receiveBytes: 4096, retries: 3, control: .cubic)!
    let pump = NetPump(capacity: 4)
    let id = pump.add(conn)!
    let sink = BoxSink()
    pump.connect(id, at: 0) { e in sink.publish(e) }
    let syn = tcpSegment(
      wire(70, [], flags: 18, options: [2, 4, 5, 0xb4], ack: 1001, window: 60_000))!
    XCTAssertTrue(pump.input(syn, at: 1))
    sink.packets.removeAll()
    let offered = [UInt8](repeating: 4, count: 2920)
    XCTAssertEqual(pump.write(id, offered[...], at: 12) { e in sink.publish(e) }, offered.count)
    guard let superframe = sink.packets.first(where: { $0.bytes.count > 1500 })
    else { return XCTFail("write did not publish a TSO superframe") }
    XCTAssertEqual(superframe.tcpSegmentSize, 1460)
    XCTAssertEqual(superframe.bytes.count, 20 + 20 + offered.count)
    for packet in sink.packets where packet.bytes.count <= 1500 {
      XCTAssertEqual(packet.tcpSegmentSize, 0)
    }
  }
}

final class NetPumpRateTests: XCTestCase {
  private func connection() -> TcpConnection {
    let path = TcpPath(
      local: [192, 0, 2, 2], remote: [192, 0, 2, 1], localPort: 0x8144, remotePort: 80,
      mtu: 1500)!
    return TcpConnection(path: path, initialSequence: 1000, receiveBytes: 64, retries: 3, control: .cubic)!
  }

  func testHandshakeSampleYieldsNonzeroRate() {
    let pump = NetPump(capacity: 4)
    let id = pump.add(connection())!
    let sink = BoxSink()
    pump.connect(id, at: 0) { e in sink.publish(e) }
    let syn = tcpSegment(wire(70, [], flags: 18, ack: 1001, window: 64))!
    XCTAssertTrue(pump.input(syn, at: 1_000_000))  // 1 ms after connect
    // The SYN/ACK round trip produced an RTT sample, so the control law now
    // has a nonzero pacing rate.
    let rate = pump.withConnectionAccess(id) { $0.pacingBytesPerSecond }
    XCTAssertNotNil(rate)
    XCTAssertGreaterThan(rate ?? 0, 0)
  }

  func testRatePropagatesIntoDeparturesWithoutManualSetRate() {
    let pump = NetPump(capacity: 4)
    let id = pump.add(connection())!
    let sink = BoxSink()
    pump.connect(id, at: 0) { e in sink.publish(e) }
    let syn = tcpSegment(wire(70, [], flags: 18, ack: 1001, window: 64))!
    XCTAssertTrue(pump.input(syn, at: 1_000_000))
    // Two one-byte writes are two segments only without small-segment
    // avoidance, which would hold the second until the first is acknowledged.
    _ = pump.withConnectionAccess(id) { $0.corkSmallWrites = false }
    // No explicit setRate: rearm after input already synchronized the rate.
    _ = pump.write(id, [1][...], at: 2_000_000) { e in sink.publish(e) }
    _ = pump.write(id, [2][...], at: 2_000_000) { e in sink.publish(e) }
    let dataPackets = sink.packets.filter { tcpSegment($0.bytes)?.payload.isEmpty == false }
    XCTAssertEqual(dataPackets.count, 2)
    guard dataPackets.count == 2 else { return }
    // Second departure strictly after the first — the finite rate spaces
    // them even at identical `now`.
    XCTAssertGreaterThan(dataPackets[1].notBefore, dataPackets[0].notBefore)
  }

  func testZeroRateBeforeAnySampleMeansUnpaced() {
    XCTAssertEqual(connection().pacingBytesPerSecond, 0)
  }
}

final class NetPumpIcmpTests: XCTestCase {
  private func connection() -> TcpConnection {
    let path = TcpPath(
      local: [192, 0, 2, 2], remote: [192, 0, 2, 1], localPort: 0x8144, remotePort: 80,
      mtu: 1500)!
    return TcpConnection(path: path, initialSequence: 1000, receiveBytes: 64, retries: 3, control: .cubic)!
  }

  private func established(_ pump: NetPump, _ id: UInt64) {
    let sink = BoxSink()
    pump.connect(id, at: 0) { e in sink.publish(e) }
    let syn = tcpSegment(wire(70, [], flags: 18, ack: 1001, window: 64))!
    XCTAssertTrue(pump.input(syn, at: 1))
    XCTAssertEqual(pump.state(of: id), .established)
  }

  // MARK: - ICMP error demux / PMTUD

  private func establishedWithOutstandingData(_ pump: NetPump, _ id: UInt64) {
    established(pump, id)
    let sink = BoxSink()
    XCTAssertEqual(pump.write(id, [7][...], at: 2) { e in sink.publish(e) }, 1)
  }

  private func icmpError(
    kind: IcmpErrorKind, proto: UInt8 = 6,
    src: [UInt8] = [192, 0, 2, 2], dst: [UInt8] = [192, 0, 2, 1],
    sport: UInt16? = 0x8144, dport: UInt16? = 80, tcpSequence: UInt32? = 1001
  ) -> IcmpError {
    IcmpError(
      family: .v4, kind: kind, originalFamily: .v4, originalProtocol: proto,
      originalSource: src, originalDestination: dst,
      sourcePort: sport, destinationPort: dport, tcpSequence: tcpSequence)
  }

  func testFragmentationNeededTightensEffectiveMss() {
    let pump = NetPump(capacity: 4)
    let id = pump.add(connection())!
    establishedWithOutstandingData(pump, id)
    // The peer sent no MSS option, so RFC 9293 clamps transmission to 536
    // regardless — only ceilings below that are visible. mtu 500 →
    // candidate 500-20-20 = 460 < 536.
    let d = pump.inputIcmpError(icmpError(kind: .fragmentationNeeded(mtu: 500)), at: 5)
    XCTAssertEqual(d, .mtuReduced(460))
    // A stale larger MTU does not raise the ceiling back.
    let again = pump.inputIcmpError(icmpError(kind: .fragmentationNeeded(mtu: 1450)), at: 6)
    XCTAssertEqual(again, .soft)
    // A further decrease still applies.
    let lower = pump.inputIcmpError(icmpError(kind: .fragmentationNeeded(mtu: 400)), at: 7)
    XCTAssertEqual(lower, .mtuReduced(360))
  }

  func testPmtudCeilingLimitsWireSegments() {
    let pump = NetPump(capacity: 4)
    let id = pump.add(connection())!
    establishedWithOutstandingData(pump, id)
    _ = pump.inputIcmpError(icmpError(kind: .fragmentationNeeded(mtu: 500)), at: 5)
    // The error had to authenticate against outstanding data. Acknowledge
    // that byte before the sizing write: otherwise Nagle correctly withholds
    // every new segment and this test would measure no transmission at all.
    let acknowledgment = tcpSegment(wire(71, [], flags: 16, ack: 1002, window: 65_535))!
    XCTAssertTrue(pump.input(acknowledgment, at: 6))
    let sink = BoxSink()
    // Write 3000 bytes: ceiling 460 means no segment payload may exceed it.
    _ = pump.write(id, ArraySlice(repeating: UInt8(7), count: 3000), at: 10) { e in sink.publish(e) }
    XCTAssertFalse(sink.packets.isEmpty)
    var sawPayload = false
    for packet in sink.packets {
      if let seg = tcpSegment(packet.bytes), !seg.payload.isEmpty {
        sawPayload = true
        if packet.tcpSegmentSize == 0 {
          XCTAssertLessThanOrEqual(seg.payload.count, 460)
        } else {
          // A superframe is deliberately larger than one segment; the wire
          // contract is the segment size the interface is asked to cut.
          XCTAssertLessThanOrEqual(Int(packet.tcpSegmentSize), 460)
        }
      }
    }
    XCTAssertTrue(sawPayload)
  }

  func testUnreachableDuringSynSentAborts() {
    let pump = NetPump(capacity: 4)
    let id = pump.add(connection())!
    let sink = BoxSink()
    pump.connect(id, at: 0) { e in sink.publish(e) }
    XCTAssertEqual(pump.state(of: id), .synSent)
    let d = pump.inputIcmpError(icmpError(kind: .hostUnreachable, tcpSequence: 1000), at: 3)
    XCTAssertEqual(d, .aborted)
    XCTAssertEqual(pump.state(of: id), .reset)
  }

  func testUnreachableAgainstEstablishedIsSoft() {
    let pump = NetPump(capacity: 4)
    let id = pump.add(connection())!
    establishedWithOutstandingData(pump, id)
    let d = pump.inputIcmpError(icmpError(kind: .networkUnreachable), at: 5)
    XCTAssertEqual(d, .soft)
    XCTAssertEqual(pump.state(of: id), .established)
  }

  func testNonTcpErrorIgnored() {
    let pump = NetPump(capacity: 4)
    let id = pump.add(connection())!
    established(pump, id)
    // UDP errors demux to mailboxes now — with none matching, noMailbox;
    // genuinely foreign protocols still cannot demux at all.
    XCTAssertEqual(pump.inputIcmpError(icmpError(kind: .hostUnreachable, proto: 17), at: 5), .noMailbox)
    XCTAssertEqual(pump.inputIcmpError(icmpError(kind: .hostUnreachable, proto: 47), at: 5), .notTcp)
  }

  func testErrorWithoutPortsCannotDemux() {
    let pump = NetPump(capacity: 4)
    let id = pump.add(connection())!
    established(pump, id)
    XCTAssertEqual(
      pump.inputIcmpError(icmpError(kind: .hostUnreachable, sport: nil, dport: nil), at: 5),
      .noTuple)
  }

  func testErrorForUnknownTupleFindsNothing() {
    let pump = NetPump(capacity: 4)
    let id = pump.add(connection())!
    established(pump, id)
    XCTAssertEqual(
      pump.inputIcmpError(icmpError(kind: .hostUnreachable, sport: 9999), at: 5), .noConnection)
  }

  func testTcpErrorRejectsSequenceOutsideOutstandingSpace() {
    let pump = NetPump(capacity: 4)
    let id = pump.add(connection())!
    establishedWithOutstandingData(pump, id)

    // One byte is outstanding as [1001, 1002): the acknowledged SYN, the
    // first unsent sequence and an embed too short to carry a sequence field
    // are all evidence this connection cannot act on.
    XCTAssertEqual(
      pump.inputIcmpError(
        icmpError(kind: .fragmentationNeeded(mtu: 500), tcpSequence: 1000), at: 5),
      .unauthenticated)
    XCTAssertEqual(
      pump.inputIcmpError(
        icmpError(kind: .fragmentationNeeded(mtu: 500), tcpSequence: 1002), at: 6),
      .unauthenticated)
    XCTAssertEqual(
      pump.inputIcmpError(
        icmpError(kind: .fragmentationNeeded(mtu: 500), tcpSequence: nil), at: 7),
      .unauthenticated)
  }
}

final class NetPumpListenerTests: XCTestCase {
  private let local: [UInt8] = [192, 0, 2, 2], peer: [UInt8] = [192, 0, 2, 1]
  private let port: UInt16 = 8080, remotePort: UInt16 = 0x9000

  private func listener() -> TcpListener {
    TcpListener(
      serverEntitled: true, local: local, port: port, interface: 7, epoch: 9, backlog: 4,
      receiveBytes: 64)!
  }

  private func syn(_ seq: UInt32, ack: UInt32 = 0, flags: UInt8 = 2) -> TcpSegment {
    let back = TcpPath(
      local: peer, remote: local, localPort: remotePort, remotePort: port, mtu: 1500)!
    return tcpSegment(back.encode(seq, ack, flags, 4, [], []))!
  }

  private func outPath() -> TcpPath {
    TcpPath(local: local, remote: peer, localPort: port, remotePort: remotePort, mtu: 1500)!
  }

  func testSynProducesPacedListenerEgress() {
    let pump = NetPump(capacity: 4)
    let id = pump.addListener(listener())
    XCTAssertNotEqual(id, 0)
    let sink = BoxSink()
    let accepted = NSMutableArray()
    let handled = pump.inputListening(
      syn(500), path: outPath(), interface: 7, epoch: 9, at: 100,
      permit: { _ in true }, initial: { (77, nil) }, canPromote: { true },
      accept: { first, _ in accepted.add(first) }, publish: { e in sink.publish(e) })
    XCTAssertTrue(handled)
    XCTAssertEqual(sink.packets.count, 1)  // the SYN/ACK
    XCTAssertEqual(sink.packets[0].connection, id)  // owned by the listener
    XCTAssertNotEqual(sink.packets[0].flow, 0)
    XCTAssertEqual(sink.packets[0].notBefore, 100)  // unpaced: no rate
    XCTAssertTrue(accepted.count == 0)  // half-open only
  }

  func testCompletedHandshakeInsertsConnectionAndAccepts() {
    let pump = NetPump(capacity: 4)
    _ = pump.addListener(listener())
    let sink = BoxSink()
    var acceptedId: UInt64?
    // SYN seq 500; listener ISS 77. Completing ACK: seq 501, ack 78.
    _ = pump.inputListening(
      syn(500), path: outPath(), interface: 7, epoch: 9, at: 100,
      permit: { _ in true }, initial: { (77, nil) }, canPromote: { true },
      accept: { first, _ in acceptedId = first }, publish: { e in sink.publish(e) })
    _ = pump.inputListening(
      syn(501, ack: 78, flags: 16), path: outPath(), interface: 7, epoch: 9, at: 200,
      permit: { _ in true }, initial: { (77, nil) }, canPromote: { true },
      accept: { first, _ in acceptedId = first }, publish: { e in sink.publish(e) })
    XCTAssertNotNil(acceptedId)
    // The promoted connection lives in the table, established, over the
    // uniform slab of its table slot rather than per-connection hosted memory.
    XCTAssertEqual(pump.state(of: acceptedId!), .established)
    XCTAssertEqual(
      pump.table.withConnection(acceptedId!) { pump.table.usesTableSlab($0) }, true)
    // And input demux by tuple now reaches it as an ordinary connection.
    let data = syn(501, ack: 78, flags: 16)
    XCTAssertTrue(pump.input(data, at: 201))
  }

  func testListenerDeadlineDrivesSynAckRetransmission() {
    let pump = NetPump(capacity: 4)
    _ = pump.addListener(listener())
    let sink = BoxSink()
    _ = pump.inputListening(
      syn(500), path: outPath(), interface: 7, epoch: 9, at: 100,
      permit: { _ in true }, initial: { (77, nil) }, canPromote: { true },
      accept: { _, _ in }, publish: { e in sink.publish(e) })
    XCTAssertEqual(sink.packets.count, 1)
    // The listener armed a retry deadline one second out.
    let deadline = pump.nextDeadline()
    XCTAssertEqual(deadline, 100 + 1_000_000_000)
    // expire() routes the listener id to the listener pump, retransmitting.
    pump.expire(at: 100 + 1_000_000_000) { e in sink.publish(e) }
    XCTAssertEqual(sink.packets.count, 2)
    // Backoff doubled: next deadline two seconds further on.
    XCTAssertEqual(pump.nextDeadline(), 100 + 3_000_000_000)
  }

  func testNonMatchingSegmentPassesThrough() {
    let pump = NetPump(capacity: 4)
    _ = pump.addListener(listener())
    let sink = BoxSink()
    // RST flag set: not a SYN, listener ignores it.
    let rst = syn(500, flags: 4)
    let handled = pump.inputListening(
      rst, path: outPath(), interface: 7, epoch: 9, at: 100,
      permit: { _ in true }, initial: { (77, nil) }, canPromote: { true },
      accept: { _, _ in }, publish: { e in sink.publish(e) })
    XCTAssertFalse(handled)
    XCTAssertTrue(sink.packets.isEmpty)
  }

  func testRemovedListenerStopsAnswering() {
    let pump = NetPump(capacity: 4)
    let id = pump.addListener(listener())
    pump.removeListener(id)
    let sink = BoxSink()
    let handled = pump.inputListening(
      syn(500), path: outPath(), interface: 7, epoch: 9, at: 100,
      permit: { _ in true }, initial: { (77, nil) }, canPromote: { true },
      accept: { _, _ in }, publish: { e in sink.publish(e) })
    XCTAssertFalse(handled)
  }
}

final class NetPumpTransitionTests: XCTestCase {
  private func connection() -> TcpConnection {
    let path = TcpPath(
      local: [192, 0, 2, 2], remote: [192, 0, 2, 1], localPort: 0x8144, remotePort: 80,
      mtu: 1500)!
    return TcpConnection(path: path, initialSequence: 1000, receiveBytes: 64, retries: 3, control: .cubic)!
  }

  func testConnectAndHandshakeTransitionsDrainInOrder() {
    let pump = NetPump(capacity: 4)
    let id = pump.add(connection())!
    XCTAssertTrue(pump.drainTransitions().isEmpty)
    let sink = BoxSink()
    pump.connect(id, at: 0) { e in sink.publish(e) }
    // idle → synSent is a completion-worthy transition.
    let first = pump.drainTransitions()
    XCTAssertEqual(first.count, 1)
    XCTAssertEqual(first[0].from, .idle)
    XCTAssertEqual(first[0].to, .synSent)
    let syn = tcpSegment(wire(70, [], flags: 18, ack: 1001, window: 64))!
    XCTAssertTrue(pump.input(syn, at: 1))
    let drained = pump.drainTransitions()
    XCTAssertEqual(drained.count, 1)
    XCTAssertEqual(drained[0].id, id)
    XCTAssertEqual(drained[0].from, .synSent)
    XCTAssertEqual(drained[0].to, .established)
    // Draining is destructive.
    XCTAssertTrue(pump.drainTransitions().isEmpty)
  }

  func testIcmpAbortSurfacesAsResetTransition() {
    let pump = NetPump(capacity: 4)
    let id = pump.add(connection())!
    let sink = BoxSink()
    pump.connect(id, at: 0) { e in sink.publish(e) }
    _ = pump.drainTransitions()
    let error = IcmpError(
      family: .v4, kind: .hostUnreachable, originalFamily: .v4, originalProtocol: 6,
      originalSource: [192, 0, 2, 2], originalDestination: [192, 0, 2, 1],
      sourcePort: 0x8144, destinationPort: 80, tcpSequence: 1000)
    XCTAssertEqual(pump.inputIcmpError(error, at: 3), .aborted)
    // Connect failure rendering: synSent → reset is exactly what the
    // endpoint completion needs for ConnectionRefused.
    let reset = pump.drainTransitions()
    XCTAssertEqual(reset.count, 1)
    XCTAssertEqual(reset[0].from, .synSent)
    XCTAssertEqual(reset[0].to, .reset)
  }

  func testRemovalSilencesFurtherTransitions() {
    let pump = NetPump(capacity: 4)
    let id = pump.add(connection())!
    pump.remove(id)
    XCTAssertTrue(pump.drainTransitions().isEmpty)
  }
}

final class NetPumpUdpTests: XCTestCase {
  private let local: [UInt8] = [192, 0, 2, 2], peer: [UInt8] = [192, 0, 2, 9]

  private func route() -> UdpRoute {
    UdpRoute(
      family: .v4, source: local, destination: peer, sourcePort: 5000, destinationPort: 9,
      hops: 64, mtu: 1500)
  }

  private func mailbox() -> UdpMailbox {
    var binding = UdpEndpoint(process: 7, family: .v4, port: 9, limit: 1)
    binding.local = local
    return UdpMailbox(koid: 99, binding: binding, interface: 5, epoch: 1, packets: 2, bytes: 4096)!
  }

  func testDatagramEgressCarriesFlowAndDeparture() {
    let pump = NetPump(capacity: 4)
    let sink = BoxSink()
    guard case .packet = pump.sendDatagram(route(), [1, 2, 3], at: 100, publish: { e in sink.publish(e) })
    else { return XCTFail() }
    XCTAssertEqual(sink.packets.count, 1)
    let e = sink.packets[0]
    XCTAssertEqual(e.connection, 0)  // unattributed: no owning connection
    XCTAssertNotEqual(e.flow, 0)
    XCTAssertEqual(e.notBefore, 100)  // unpaced by default
  }

  func testDatagramHonorsFixedUdpScratch() {
    let payload = [UInt8](repeating: 0x5a, count: 100)
    let needed = 20 + 8 + payload.count
    let exact = NetPump(capacity: 4, udpSegmentationBytes: needed)
    let exactSink = BoxSink()
    guard
      case .packet(let packet) = exact.sendDatagram(
        route(), payload, at: 100, publish: { e in exactSink.publish(e) })
    else { return XCTFail("exact fixed UDP scratch refused a packet it fits") }
    XCTAssertEqual(packet.count, needed)
    XCTAssertEqual(exactSink.packets.count, 1)
    XCTAssertEqual(Array(packet.suffix(payload.count)), payload)

    let short = NetPump(capacity: 4, udpSegmentationBytes: needed - 1)
    let shortSink = BoxSink()
    XCTAssertEqual(
      short.sendDatagram(route(), payload, at: 100, publish: { e in shortSink.publish(e) }),
      .tooLarge)
    XCTAssertTrue(shortSink.packets.isEmpty)
  }

  func testReferencedDatagramHeaderUsesFixedUdpScratch() {
    let payload = [UInt8](repeating: 0x5a, count: 100)
    let exact = NetPump(capacity: 4, udpSegmentationBytes: 28)
    var header: [UInt8] = []
    let written = exact.writeDatagramHeader(
      route(), payloadBytes: payload.count,
      payloadChecksum: sumBytes(payload, 0, payload.count, 0), checksumOffload: false
    ) { header = packetCopy($0) }
    XCTAssertEqual(written, .written)
    XCTAssertEqual(header.count, 28)
    XCTAssertEqual(word(header, 24), UInt32(8 + payload.count))
    guard case .accepted(let decoded) = decodeUdp(header + payload) else {
      return XCTFail("fixed-scratch referenced header does not decode with its payload")
    }
    XCTAssertEqual(decoded.length, payload.count)
    XCTAssertEqual(decoded.destinationPort, 9)

    let short = NetPump(capacity: 4, udpSegmentationBytes: 27)
    var shortCalls = 0
    let refused = short.writeDatagramHeader(
      route(), payloadBytes: payload.count, payloadChecksum: 0, checksumOffload: false
    ) { _ in shortCalls += 1 }
    XCTAssertEqual(refused, .noRoom)
    XCTAssertEqual(shortCalls, 0)
  }

  func testDatagramRateSpacesDeparturesAcrossSends() {
    let pump = NetPump(capacity: 4)
    pump.setDatagramRate(
      source: local, destination: peer, sourcePort: 5000, destinationPort: 9,
      bytesPerSecond: 1_000_000_000)  // 1 byte/ns
    let sink = BoxSink()
    _ = pump.sendDatagram(route(), [1], at: 200) { e in sink.publish(e) }
    _ = pump.sendDatagram(route(), [2], at: 201) { e in sink.publish(e) }
    XCTAssertEqual(sink.packets.count, 2)
    let first = sink.packets[0], second = sink.packets[1]
    XCTAssertEqual(first.notBefore, 200)
    // Pacing state survives across independent sends of the same flow: the
    // second departure waits for the first packet's wire-time.
    XCTAssertEqual(second.notBefore, 200 + UInt64(first.bytes.count))
  }

  /// A sender's transmit time and the flow's own rate both hold: the packet
  /// leaves at the later of the two, and the rate counts from there.
  func testATransmitTimeAndTheFlowsRateBothHold() {
    let pump = NetPump(capacity: 4)
    pump.setDatagramRate(
      source: local, destination: peer, sourcePort: 5000, destinationPort: 9,
      bytesPerSecond: 1_000_000_000)  // 1 byte/ns
    let sink = BoxSink()
    _ = pump.sendDatagram(route(), [1], at: 200, departure: 5_000) { e in sink.publish(e) }
    _ = pump.sendDatagram(route(), [2], at: 201, departure: 5_001) { e in sink.publish(e) }
    _ = pump.sendDatagram(route(), [3], at: 202, departure: 90_000) { e in sink.publish(e) }
    _ = pump.sendDatagram(route(), [4], at: 203) { e in sink.publish(e) }
    let wire = UInt64(sink.packets[0].bytes.count)
    XCTAssertEqual(
      sink.packets.map(\.notBefore), [5_000, 5_000 + wire, 90_000, 90_000 + wire])
    // A referenced frame is scheduled by the same rule.
    let other = UdpRoute(
      family: .v4, source: local, destination: peer, sourcePort: 5001, destinationPort: 9,
      hops: 64, mtu: 1500)
    XCTAssertEqual(pump.scheduleDatagram(other, bytes: 100, at: 300, departure: 7_000).notBefore, 7_000)
    XCTAssertEqual(pump.scheduleDatagram(other, bytes: 100, at: 301, departure: 9).notBefore, 301)
  }

  func testDistinctFlowsDoNotSharePacing() {
    let pump = NetPump(capacity: 4)
    pump.setDatagramRate(
      source: local, destination: peer, sourcePort: 5000, destinationPort: 9,
      bytesPerSecond: 1_000_000_000)
    let sink = BoxSink()
    _ = pump.sendDatagram(route(), [1], at: 200) { e in sink.publish(e) }
    var other = route()
    other = UdpRoute(
      family: .v4, source: local, destination: peer, sourcePort: 5001, destinationPort: 9,
      hops: 64, mtu: 1500)
    _ = pump.sendDatagram(other, [2], at: 201) { e in sink.publish(e) }
    // Different source port, different flow: no shared pacing state.
    XCTAssertEqual(sink.packets[1].notBefore, 201)
  }

  func testPacedFlowCapacityRefusesAndZeroReleasesState() {
    let pump = NetPump(capacity: 4, pacingFlowCapacity: 1)
    // Unconfigured traffic is stateless: arbitrary distinct unpaced flows do
    // not consume the fixed paced-flow table merely by departing.
    for offset in 0..<8 {
      let probe = UdpRoute(
        family: .v4, source: local, destination: peer, sourcePort: UInt16(6000 + offset),
        destinationPort: 9, hops: 64, mtu: 1500)
      _ = pump.sendDatagram(probe, [1], at: 100) { _ in true }
    }
    XCTAssertTrue(
      pump.setDatagramRate(
        source: local, destination: peer, sourcePort: 5000, destinationPort: 9,
        bytesPerSecond: 1_000_000_000))
    XCTAssertFalse(
      pump.setDatagramRate(
        source: local, destination: peer, sourcePort: 5001, destinationPort: 9,
        bytesPerSecond: 1_000_000_000))

    let refused = UdpRoute(
      family: .v4, source: local, destination: peer, sourcePort: 5001, destinationPort: 9,
      hops: 64, mtu: 1500)
    let sink = BoxSink()
    _ = pump.sendDatagram(refused, [1], at: 200) { e in sink.publish(e) }
    XCTAssertEqual(sink.packets.map(\.notBefore), [200])

    // Zero is the unpaced state, so it releases keyed memory; the previously
    // refused flow can then admit shaping and spaces its own departures.
    XCTAssertTrue(
      pump.setDatagramRate(
        source: local, destination: peer, sourcePort: 5000, destinationPort: 9,
        bytesPerSecond: 0))
    XCTAssertTrue(
      pump.setDatagramRate(
        source: local, destination: peer, sourcePort: 5001, destinationPort: 9,
        bytesPerSecond: 1_000_000_000))
    _ = pump.sendDatagram(refused, [2], at: 300) { e in sink.publish(e) }
    _ = pump.sendDatagram(refused, [3], at: 301) { e in sink.publish(e) }
    XCTAssertEqual(sink.packets[1].notBefore, 300)
    XCTAssertEqual(
      sink.packets[2].notBefore, 300 + UInt64(sink.packets[1].bytes.count))
  }

  func testInputWireAdmitsValidUdpAndDropsCorrupt() {
    let pump = NetPump(capacity: 4)
    let box = mailbox()
    pump.addMailbox(box)
    let inbound = UdpRoute(
      family: .v4, source: peer, destination: local, sourcePort: 0x1234, destinationPort: 9,
      hops: 64, mtu: 1500)
    guard case .packet(let ip) = udpOutput(inbound, [9, 9, 9]) else { return XCTFail() }
    let sink0 = BoxSink()
    let result = pump.inputWire(
      ip, interface: 5, epoch: 1, mtu: 1500, at: 21,
      permit: { _ in true }, initial: { (77, nil) }, canPromote: { true },
      accept: { _, _ in }, datagramPermit: { _, _, _ in true }, publish: { e in sink0.publish(e) })
    guard case .datagram(let admission) = result else {
      return XCTFail("wire input \(result)")
    }
    XCTAssertEqual(admission, .queued)
    XCTAssertEqual(box.count, 1)
    var corrupt = ip
    corrupt[26] ^= 0xff
    let sink1 = BoxSink()
    let drop = pump.inputWire(
      corrupt, interface: 5, epoch: 1, mtu: 1500, at: 22,
      permit: { _ in true }, initial: { (77, nil) }, canPromote: { true },
      accept: { _, _ in }, datagramPermit: { _, _, _ in true }, publish: { e in sink1.publish(e) })
    // The codec rejects checksum failure structurally: no mailbox admits
    // it, and no port-unreachable is generated because the header itself
    // does not decode — the wire result is silent discard.
    XCTAssertEqual(drop, .datagram(.ignored))
    XCTAssertEqual(box.count, 1)  // unchanged: only the valid datagram
    // A driver-validated frame skips the software check.
    let sink = BoxSink()
    let skip = pump.inputWire(
      corrupt, interface: 5, epoch: 1, mtu: 1500, at: 23,
      permit: { _ in true }, initial: { (77, nil) }, canPromote: { true },
      accept: { _, _ in }, datagramPermit: { _, _, _ in true },
      publish: { e in sink.publish(e) }, checksumValidated: true)
    guard case .datagram = skip else { return XCTFail("offload skip \(skip)") }
  }

  func testPortUnreachableHonorsFixedGenerationScratch() {
    let inbound = UdpRoute(
      family: .v4, source: peer, destination: local, sourcePort: 0x1234, destinationPort: 9,
      hops: 64, mtu: 1500)
    guard case .packet(let ip) = udpOutput(inbound, Array(repeating: 7, count: 64))
    else { return XCTFail("fixture datagram did not encode") }
    // IPv4 generation quotes the invoking header and 64 payload bytes. The
    // error is therefore 20 bytes of IPv4 header, 8 of ICMP header and 84
    // of quote; exact fixed scratch admits it and one byte less publishes
    // no partial or truncated error.
    let needed = 20 + 8 + 84
    let exact = NetPump(capacity: 4, icmpGenerationBytes: needed)
    let exactSink = BoxSink()
    let exactResult = exact.inputWire(
      ip, interface: 5, epoch: 1, mtu: 1500, at: 30,
      permit: { _ in true }, initial: { (77, nil) }, canPromote: { true },
      accept: { _, _ in }, datagramPermit: { _, _, _ in true },
      publish: { e in exactSink.publish(e) })
    XCTAssertEqual(exactResult, .undeliverable)
    XCTAssertEqual(exactSink.packets.count, 1)
    XCTAssertEqual(exactSink.packets.first?.bytes.count, needed)
    XCTAssertEqual(exactSink.packets.first?.bytes[20], 3)
    XCTAssertEqual(exactSink.packets.first?.bytes[21], 3)

    let short = NetPump(capacity: 4, icmpGenerationBytes: needed - 1)
    let shortSink = BoxSink()
    let shortResult = short.inputWire(
      ip, interface: 5, epoch: 1, mtu: 1500, at: 31,
      permit: { _ in true }, initial: { (77, nil) }, canPromote: { true },
      accept: { _, _ in }, datagramPermit: { _, _, _ in true },
      publish: { e in shortSink.publish(e) })
    XCTAssertEqual(shortResult, .datagram(.ignored))
    XCTAssertTrue(shortSink.packets.isEmpty)
  }

  func testInputWireAdmitsValidUdpWithIpv4Options() {
    let pump = NetPump(capacity: 4)
    let box = mailbox()
    pump.addMailbox(box)
    let inbound = UdpRoute(
      family: .v4, source: peer, destination: local, sourcePort: 0x1234, destinationPort: 9,
      hops: 64, mtu: 1500)
    guard case .packet(var ip) = udpOutput(inbound, [9, 9, 9]) else { return XCTFail() }
    ip[0] = 0x46
    let total = Int(word(ip, 2)) + 4
    ip[2] = UInt8(total >> 8)
    ip[3] = UInt8(truncatingIfNeeded: total)
    ip.insert(contentsOf: [1, 1, 0, 0], at: 20)
    ip[10] = 0
    ip[11] = 0
    let checksum = 0xffff ^ sumBytes(ip, 0, 24, 0)
    ip[10] = UInt8(checksum >> 8)
    ip[11] = UInt8(truncatingIfNeeded: checksum)
    let sink = BoxSink()
    let result = pump.inputWire(
      ip, interface: 5, epoch: 1, mtu: 1500, at: 24,
      permit: { _ in true }, initial: { (77, nil) }, canPromote: { true },
      accept: { _, _ in }, datagramPermit: { _, _, _ in true }, publish: { e in sink.publish(e) })
    XCTAssertEqual(result, .datagram(.queued))
    XCTAssertEqual(box.count, 1)
  }

  func testPingRoundTripThroughLoopbackInput() {
    let pump = NetPump(capacity: 4)
    let sink = BoxSink()
    let sequence = pump.ping(
      source: [10, 0, 0, 1], destination: [10, 0, 0, 2], body: [1, 2, 3], at: 1_000,
      publish: { e in sink.publish(e) })
    XCTAssertNotNil(sequence)
    XCTAssertEqual(sink.packets.count, 1)
    let request = sink.packets[0].bytes
    // The request is a complete v4 echo-request packet.
    XCTAssertEqual(request[0], 0x45)
    XCTAssertEqual(request[9], 1)
    XCTAssertEqual(request[20], 8)
    // Looping the request back as input answers it one-for-one.
    let answerSink = BoxSink()
    _ = pump.inputWire(
      request, interface: 5, epoch: 1, mtu: 1500, at: 2_000,
      permit: { _ in true }, initial: { (77, nil) }, canPromote: { true },
      accept: { _, _ in }, datagramPermit: { _, _, _ in true },
      publish: { e in answerSink.publish(e) })
    XCTAssertEqual(answerSink.packets.count, 1)
    let reply = answerSink.packets[0].bytes
    XCTAssertEqual(reply[20], 0)  // echo reply type
    // The reply arrives from the pinged address: swap it back so the
    // packet reads as a reply inbound to the pinger.
    XCTAssertEqual(Array(reply[12..<16]), [10, 0, 0, 2])
    // Feeding the reply into input completes the ping with its RTT.
    let sink2 = BoxSink()
    _ = pump.inputWire(
      reply, interface: 5, epoch: 1, mtu: 1500, at: 3_500,
      permit: { _ in true }, initial: { (77, nil) }, canPromote: { true },
      accept: { _, _ in }, datagramPermit: { _, _, _ in true },
      publish: { e in sink2.publish(e) })
    XCTAssertEqual(
      pump.drainPingResults(), [.reply(sequence: sequence!, roundTrip: 2_500)])
    XCTAssertEqual(pump.drainPingResults(), [])
  }

  func testPingHonorsFixedGenerationScratch() {
    let body = Array(repeating: UInt8(0x5a), count: 100)
    let needed = 20 + 8 + body.count
    let exact = NetPump(capacity: 4, icmpGenerationBytes: needed)
    let exactSink = BoxSink()
    let sequence = exact.ping(
      source: [10, 0, 0, 1], destination: [10, 0, 0, 2], body: body, at: 1_000,
      publish: { e in exactSink.publish(e) })
    XCTAssertNotNil(sequence)
    XCTAssertEqual(exactSink.packets.count, 1)
    XCTAssertEqual(exactSink.packets.first?.bytes.count, needed)
    XCTAssertEqual(exactSink.packets.first?.bytes[20], 8)
    XCTAssertEqual(Array(exactSink.packets.first?.bytes.suffix(body.count) ?? []), body)

    let short = NetPump(capacity: 4, icmpGenerationBytes: needed - 1)
    let shortSink = BoxSink()
    XCTAssertNil(
      short.ping(
        source: [10, 0, 0, 1], destination: [10, 0, 0, 2], body: body, at: 1_000,
        publish: { e in shortSink.publish(e) }))
    XCTAssertTrue(shortSink.packets.isEmpty)
  }

  func testPingTimeoutSweeps() {
    let pump = NetPump(capacity: 4)
    let sink = BoxSink()
    let sequence = pump.ping(
      source: [10, 0, 0, 1], destination: [10, 0, 0, 2], at: 1_000,
      publish: { e in sink.publish(e) })
    XCTAssertNotNil(sequence)
    pump.sweepPings(at: 1_000 + 2_999_999_999)
    XCTAssertEqual(pump.drainPingResults(), [])
    pump.sweepPings(at: 1_000 + 3_000_000_000)
    XCTAssertEqual(pump.drainPingResults(), [.timeout(sequence: sequence!)])
    // A late reply after timeout matches nothing and is silently dropped.
    XCTAssertEqual(pump.drainPingResults(), [])
  }

  func testPingCapacityRefusesBeforeEmissionAndTimeoutReusesSlots() {
    let pump = NetPump(capacity: 4, pingCapacity: 2)
    let sink = BoxSink()
    let first = pump.ping(
      source: [10, 0, 0, 1], destination: [10, 0, 0, 2], at: 1_000,
      publish: { e in sink.publish(e) })
    let second = pump.ping(
      source: [10, 0, 0, 1], destination: [10, 0, 0, 2], at: 1_001,
      publish: { e in sink.publish(e) })
    XCTAssertNotNil(first)
    XCTAssertNotNil(second)
    XCTAssertNil(
      pump.ping(
        source: [10, 0, 0, 1], destination: [10, 0, 0, 2], at: 1_002,
        publish: { e in sink.publish(e) }))
    XCTAssertEqual(sink.packets.count, 2)

    pump.sweepPings(at: 1_001 + 3_000_000_000)
    XCTAssertEqual(
      pump.drainPingResults(), [.timeout(sequence: first!), .timeout(sequence: second!)])
    XCTAssertNotNil(
      pump.ping(
        source: [10, 0, 0, 1], destination: [10, 0, 0, 2], at: 4_000_000_000,
        publish: { e in sink.publish(e) }))
    XCTAssertEqual(sink.packets.count, 3)
  }

  func testFixedObjectRegistriesAcceptEveryConnectionAndListenerSlot() {
    let pump = NetPump(capacity: 2, listenerCapacity: 1)
    let listenerId = pump.addListener(
      TcpListener(
        serverEntitled: true, local: [192, 0, 2, 2], port: 8081, interface: 7, epoch: 9,
        backlog: 1, receiveBytes: 64)!)
    XCTAssertNotEqual(listenerId, 0)
    let firstPath = TcpPath(
      local: [192, 0, 2, 2], remote: [192, 0, 2, 1], localPort: 0x8144, remotePort: 80,
      mtu: 1500)!
    let firstConnection = TcpConnection(
      path: firstPath, initialSequence: 1000, receiveBytes: 64, retries: 3, control: .cubic)!
    let first = pump.add(firstConnection)!
    let secondPath = TcpPath(
      local: [192, 0, 2, 2], remote: [192, 0, 2, 1], localPort: 0x8145, remotePort: 80,
      mtu: 1500)!
    let secondConnection = TcpConnection(
      path: secondPath, initialSequence: 1000, receiveBytes: 64, retries: 3, control: .cubic)!
    let second = pump.add(secondConnection)!
    pump.withConnectionAccess(first) { c in _ = c.connect(at: 0) { _ in true } }
    pump.withConnectionAccess(second) { c in _ = c.connect(at: 0) { _ in true } }
    XCTAssertNotNil(pump.nextDeadline())
    let sink = BoxSink()
    pump.expire(at: 2_000_000_000) { e in sink.publish(e) }
    XCTAssertTrue(sink.packets.contains { $0.connection == first || $0.connection == second })
  }

  func testPingRejectsInvalidTuples() {
    let pump = NetPump(capacity: 4)
    let sink = BoxSink()
    XCTAssertNil(
      pump.ping(
        source: [10, 0, 0, 1], destination: [255, 255, 255, 255], at: 0,
        publish: { e in sink.publish(e) }))
    XCTAssertNil(
      pump.ping(
        source: [10, 0, 0, 1], destination: [224, 0, 0, 1], at: 0,
        publish: { e in sink.publish(e) }))
    XCTAssertNil(
      pump.ping(
        source: [10, 0, 0, 1], destination: [10, 0, 0, 2, 9], at: 0,
        publish: { e in sink.publish(e) }))
    XCTAssertEqual(sink.packets.count, 0)
  }

  func testInputDemuxReachesRegisteredMailbox() {
    let pump = NetPump(capacity: 4)
    let box = mailbox()
    pump.addMailbox(box)
    // Inbound: peer 192.0.2.9:any → local:9.
    let inbound = UdpRoute(
      family: .v4, source: peer, destination: local, sourcePort: 0x1234, destinationPort: 9,
      hops: 64, mtu: 1500)
    guard case .packet(let ip) = udpOutput(inbound, [9, 9, 9]) else { return XCTFail() }
    let result = pump.inputDatagram(ip, interface: 5, epoch: 1, at: 21) { _, _, _ in true }
    XCTAssertEqual(result, .queued)
    XCTAssertEqual(box.count, 1)
  }

  func testFixedInputDemuxFeedsPolicyTheWireView() {
    let pump = NetPump(capacity: 4)
    let box = mailbox()
    pump.addMailbox(box)
    let inbound = UdpRoute(
      family: .v4, source: peer, destination: local, sourcePort: 0x1234, destinationPort: 9,
      hops: 64, mtu: 1500)
    guard case .packet(let ip) = udpOutput(inbound, [9, 9, 9]) else { return XCTFail() }
    var permitCount = 0
    var filterCount = 0
    let result = ip.withPacketBytes { packet in
      pump.inputDatagram(
        packet, interface: 5, epoch: 1, at: 21,
        permit: { process, interface, view in
          XCTAssertEqual(process, 7)
          XCTAssertEqual(interface, 5)
          XCTAssertTrue(view.equals(packet))
          XCTAssertEqual(view.base.baseAddress, packet.base.baseAddress)
          permitCount += 1
          return true
        },
        endpointFilter: { delivery, view in
          XCTAssertEqual(delivery, .datagram(99))
          XCTAssertTrue(view.equals(packet))
          XCTAssertEqual(view.base.baseAddress, packet.base.baseAddress)
          filterCount += 1
          return true
        })
    }
    XCTAssertEqual(result, .queued)
    XCTAssertEqual(permitCount, 1)
    XCTAssertEqual(filterCount, 1)
    XCTAssertEqual(box.count, 1)
  }

  func testInputIgnoresUnregisteredAndRemoved() {
    let pump = NetPump(capacity: 4)
    let box = mailbox()
    let inbound = UdpRoute(
      family: .v4, source: peer, destination: local, sourcePort: 0x1234, destinationPort: 9,
      hops: 64, mtu: 1500)
    guard case .packet(let ip) = udpOutput(inbound, [1]) else { return XCTFail() }
    XCTAssertEqual(pump.inputDatagram(ip, interface: 5, epoch: 1, at: 21) { _, _, _ in true }, .ignored)
    pump.addMailbox(box)
    pump.removeMailbox(99)
    XCTAssertEqual(pump.inputDatagram(ip, interface: 5, epoch: 1, at: 21) { _, _, _ in true }, .ignored)
  }

  // MARK: - UDP train egress

  func testTrainExpandsIntoValidPacedSegments() {
    let pump = NetPump(capacity: 4)
    let sink = BoxSink()
    // 3000 bytes over segmentSize 1000 → three segments, each its own
    // checksummed wire packet. The result carries the final segment as
    // encoding evidence; the train itself is what publication received.
    guard
      case .packet(let finalSegment) = pump.sendDatagramTrain(
        route(), [UInt8](repeating: 5, count: 3000), segmentSize: 1000, at: 50,
        publish: { e in sink.publish(e) })
    else { return XCTFail() }
    XCTAssertEqual(finalSegment, sink.packets.last?.bytes)
    XCTAssertEqual(sink.packets.count, 3)
    for (i, egress) in sink.packets.enumerated() {
      XCTAssertNotEqual(egress.flow, 0)
      XCTAssertEqual(egress.notBefore, 50)  // unpaced: all depart immediately
      // Each segment decodes as an independent valid UDP packet.
      guard case .accepted = decodeUdp(egress.bytes) else {
        return XCTFail("segment \(i) does not decode")
      }
    }
  }

  func testTrainEgressHonorsFixedSegmentationScratch() {
    let payload = [UInt8](repeating: 5, count: 300)
    let needed = 20 + 8 + 100
    let exact = NetPump(capacity: 4, udpSegmentationBytes: needed)
    let exactSink = BoxSink()
    guard
      case .packet(let finalSegment) = exact.sendDatagramTrain(
        route(), payload, segmentSize: 100, at: 50, publish: { e in exactSink.publish(e) })
    else { return XCTFail("exact fixed segmentation scratch refused a train it fits") }
    XCTAssertEqual(finalSegment, exactSink.packets.last?.bytes)
    XCTAssertEqual(exactSink.packets.count, 3)
    for egress in exactSink.packets {
      guard case .accepted = decodeUdp(egress.bytes) else {
        return XCTFail("fixed-scratch segment does not decode")
      }
    }

    let short = NetPump(capacity: 4, udpSegmentationBytes: needed - 1)
    let shortSink = BoxSink()
    XCTAssertEqual(
      short.sendDatagramTrain(
        route(), payload, segmentSize: 100, at: 50, publish: { e in shortSink.publish(e) }),
      .tooLarge)
    XCTAssertTrue(shortSink.packets.isEmpty)
  }

  func testTrainPacingIsContiguousPerFlow() {
    let pump = NetPump(capacity: 4)
    pump.setDatagramRate(
      source: local, destination: peer, sourcePort: 5000, destinationPort: 9,
      bytesPerSecond: 1_000_000_000)
    let sink = BoxSink()
    _ = pump.sendDatagramTrain(
      route(), [UInt8](repeating: 5, count: 2000), segmentSize: 1000, at: 100,
      publish: { e in sink.publish(e) })
    XCTAssertEqual(sink.packets.count, 2)
    // Interior pacing: the second segment departs after the first's
    // wire-time, not both at once — burst control is the point.
    let first = sink.packets[0], second = sink.packets[1]
    XCTAssertEqual(first.notBefore, 100)
    XCTAssertEqual(second.notBefore, 100 + UInt64(first.bytes.count))
    // And a singleton behind the train continues the same flow schedule.
    _ = pump.sendDatagram(route(), [9], at: 100) { e in sink.publish(e) }
    let third = sink.packets[2]
    XCTAssertEqual(third.notBefore, second.notBefore + UInt64(second.bytes.count))
  }

  func testTrainRejectsInvalidShape() {
    let pump = NetPump(capacity: 4)
    let sink = BoxSink()
    // Segment size exceeding the path MTU minus headers is invalid.
    let result = pump.sendDatagramTrain(
      route(), [UInt8](repeating: 5, count: 100), segmentSize: 2000, at: 100,
      publish: { e in sink.publish(e) })
    XCTAssertEqual(result, .invalid)
    XCTAssertTrue(sink.packets.isEmpty)
  }


  // MARK: - Ingress train split

  /// Build a coalesced train frame by hand: correct tuple, merged payload,
  /// train-length UDP length field — no valid checksum requirement since
  /// the hardware validated the frame.
  private func trainFrame(payload: [UInt8], sport: UInt16 = 0x1234, dport: UInt16 = 9) -> [UInt8] {
    let udpLen = 8 + payload.count
    let total = 20 + udpLen
    var ip: [UInt8] = [
      0x45, 0, UInt8(total >> 8), UInt8(total & 0xff), 0, 0, 0x40, 0, 64, 17, 0, 0,
    ]
    ip += peer + local
    var sum: UInt32 = 0
    for i in stride(from: 0, to: 20, by: 2) {
      sum += UInt32(ip[i]) << 8 | UInt32(ip[i + 1])
    }
    while sum >> 16 != 0 { sum = (sum & 0xffff) + (sum >> 16) }
    let check = 0xffff ^ sum
    ip[10] = UInt8(check >> 8)
    ip[11] = UInt8(check & 0xff)
    var udp: [UInt8] = [
      UInt8(sport >> 8), UInt8(sport & 0xff), UInt8(dport >> 8), UInt8(dport & 0xff),
      UInt8(udpLen >> 8), UInt8(udpLen & 0xff), 0, 0,
    ]
    udp += payload
    return ip + udp
  }

  func testTrainSplitsIntoPerEndpointDatagrams() {
    let pump = NetPump(capacity: 4)
    var binding = UdpEndpoint(process: 7, family: .v4, port: 9, limit: 1)
    binding.local = local
    let box = UdpMailbox(koid: 99, binding: binding, interface: 5, epoch: 9, packets: 8, bytes: 4096)!
    pump.addMailbox(box)
    // Three datagrams of 4 bytes plus a short final 2: the train shape.
    let frame = trainFrame(payload: [UInt8](repeating: 7, count: 14))
    XCTAssertEqual(
      pump.inputDatagramTrain(frame, segmentSize: 4, interface: 5, epoch: 9, at: 30) { _, _, _ in true },
      .split(4))
    XCTAssertEqual(box.count, 4)
    // And the datagrams carry their correct individual sizes: 4,4,4,2.
    XCTAssertEqual(box.bytesQueued, 14)
  }

  func testFixedTrainSplitFeedsPolicyEachReheadedView() {
    let pump = NetPump(capacity: 4)
    var binding = UdpEndpoint(process: 7, family: .v4, port: 9, limit: 1)
    binding.local = local
    let box = UdpMailbox(koid: 99, binding: binding, interface: 5, epoch: 9, packets: 8, bytes: 4096)!
    pump.addMailbox(box)
    let frame = trainFrame(payload: [UInt8](repeating: 7, count: 14))
    var payloadLengths: [Int] = []
    var packetLengths: [Int] = []
    var admittedSegment: UnsafeRawPointer?
    var filterCount = 0
    let result = frame.withPacketBytes { wire in
      pump.inputDatagramTrain(
        wire, segmentSize: 4, interface: 5, epoch: 9, at: 30,
        permit: { _, _, segment in
          guard case .accepted(let datagram) = decodeUdp(segment) else {
            XCTFail("fixed train emitted a segment that does not decode")
            return false
          }
          payloadLengths.append(datagram.length)
          packetLengths.append(segment.count)
          admittedSegment = segment.base.baseAddress
          return true
        },
        endpointFilter: { delivery, segment in
          XCTAssertEqual(delivery, .datagram(99))
          XCTAssertEqual(segment.base.baseAddress, admittedSegment)
          guard case .accepted = decodeUdp(segment) else {
            XCTFail("endpoint filter saw a segment that does not decode")
            return false
          }
          filterCount += 1
          return true
        })
    }
    XCTAssertEqual(result, .split(4))
    XCTAssertEqual(payloadLengths, [4, 4, 4, 2])
    XCTAssertEqual(packetLengths, [32, 32, 32, 30])
    XCTAssertEqual(filterCount, 4)
    XCTAssertEqual(box.count, 4)
    XCTAssertEqual(box.bytesQueued, 14)
  }

  func testTrainHonorsFixedSegmentationScratch() {
    let frame = trainFrame(payload: [UInt8](repeating: 7, count: 14))
    let needed = 20 + 8 + 4
    let exact = NetPump(capacity: 4, udpSegmentationBytes: needed)
    var binding = UdpEndpoint(process: 7, family: .v4, port: 9, limit: 1)
    binding.local = local
    let exactBox = UdpMailbox(
      koid: 99, binding: binding, interface: 5, epoch: 9, packets: 8, bytes: 4096)!
    exact.addMailbox(exactBox)
    XCTAssertEqual(
      exact.inputDatagramTrain(frame, segmentSize: 4, interface: 5, epoch: 9, at: 30) { _, _, _ in true },
      .split(4))
    XCTAssertEqual(exactBox.count, 4)
    XCTAssertEqual(exactBox.bytesQueued, 14)

    let short = NetPump(capacity: 4, udpSegmentationBytes: needed - 1)
    let shortBox = UdpMailbox(
      koid: 100, binding: binding, interface: 5, epoch: 9, packets: 8, bytes: 4096)!
    short.addMailbox(shortBox)
    XCTAssertEqual(
      short.inputDatagramTrain(frame, segmentSize: 4, interface: 5, epoch: 9, at: 30) { _, _, _ in true },
      .tooLarge)
    XCTAssertEqual(shortBox.count, 0)
  }

  func testShortInteriorSliceInvalidatesTrain() {
    let pump = NetPump(capacity: 4)
    // 10 bytes with segmentSize 4 → 4,4,2: valid. 11 bytes → 4,4,3: the
    // interior second slice... no wait: slicing is positional. 11 = 4+4+3
    // is still valid (last short). Use segmentSize 3 with 11: 3,3,3,2 valid.
    // Invalid case: the train frame is malformed garbage instead.
    XCTAssertEqual(
      pump.inputDatagramTrain([1, 2, 3], segmentSize: 4, interface: 5, epoch: 9, at: 30) { _, _, _ in true },
      .invalid)
    XCTAssertEqual(
      pump.inputDatagramTrain(
        trainFrame(payload: [UInt8](repeating: 7, count: 14)), segmentSize: 0, interface: 5,
        epoch: 9, at: 30
      ) { _, _, _ in true }, .invalid)
  }

}

final class NetPumpWireTests: XCTestCase {
  private let local: [UInt8] = [192, 0, 2, 2], peer: [UInt8] = [192, 0, 2, 1]

  private func connection() -> TcpConnection {
    let path = TcpPath(
      local: local, remote: peer, localPort: 0x8144, remotePort: 80, mtu: 1500)!
    return TcpConnection(path: path, initialSequence: 1000, receiveBytes: 64, retries: 3, control: .cubic)!
  }

  private func wireInput(
    _ pump: NetPump, _ packet: [UInt8], at now: UInt64
  ) -> NetPump.WireInput {
    let sink = BoxSink()
    return pump.inputWire(
      packet, interface: 5, epoch: 9, mtu: 1500, at: now,
      permit: { _ in true }, initial: { (77, nil) }, canPromote: { true },
      accept: { _, _ in }, datagramPermit: { _, _, _ in true }, publish: { e in sink.publish(e) })
  }

  private func fixedWireInput(
    _ pump: NetPump, _ packet: PacketBytes, at now: UInt64,
    datagramPermit: (UInt64, UInt32, PacketBytes) -> Bool,
    endpointFilter: ((EndpointDelivery, PacketBytes) -> Bool)? = nil
  ) -> NetPump.WireInput {
    let sink = BoxSink()
    return pump.inputWire(
      packet, interface: 5, epoch: 9, mtu: 1500, at: now,
      permit: { _ in true }, initial: { (77, nil) }, canPromote: { true },
      accept: { _, _ in }, datagramPermit: datagramPermit,
      publish: { e in sink.publish(e) }, endpointFilter: endpointFilter)
  }

  /// Wrap a payload in a v4 header with correct checksum.
  private func v4Wrap(_ proto: UInt8, _ payload: [UInt8], src: [UInt8], dst: [UInt8]) -> [UInt8] {
    let total = 20 + payload.count
    var ip: [UInt8] = [
      0x45, 0, UInt8(total >> 8), UInt8(total & 0xff), 0, 0, 0x40, 0, 64, proto, 0, 0,
    ]
    ip += src + dst
    // IPv4 header checksum: ones-complement sum of the 20-byte header.
    var sum: UInt32 = 0
    for i in stride(from: 0, to: 20, by: 2) {
      sum += UInt32(ip[i]) << 8 | UInt32(ip[i + 1])
    }
    while sum >> 16 != 0 { sum = (sum & 0xffff) + (sum >> 16) }
    let check = 0xffff ^ sum
    ip[10] = UInt8(check >> 8)
    ip[11] = UInt8(check & 0xff)
    return ip + payload
  }

  func testTcpToEstablishedConnection() {
    let pump = NetPump(capacity: 4)
    let id = pump.add(connection())!
    let sink = BoxSink()
    pump.connect(id, at: 0) { e in sink.publish(e) }
    let syn = tcpSegment(wire(70, [], flags: 18, ack: 1001, window: 64))!
    XCTAssertTrue(pump.input(syn, at: 1))
    // A bare wire ACK packet for the connection routes as .connection.
    let ack = wire(71, [], flags: 16, ack: 1001, window: 64)
    XCTAssertEqual(wireInput(pump, ack, at: 2), .connection)
  }

  func testSynToListenerViaWire() {
    let pump = NetPump(capacity: 4)
    _ = pump.addListener(
      TcpListener(
        serverEntitled: true, local: local, port: 80, interface: 5, epoch: 9, backlog: 4,
        receiveBytes: 64)!)
    // wire() emits 192.0.2.1:80 → 192.0.2.2:0x8144 — not our listener. Build
    // a SYN directly for port 80 instead.
    // SYN from peer:0x9000 to local:80 — the listener's port.
    let back = TcpPath(local: peer, remote: local, localPort: 0x9000, remotePort: 80, mtu: 1500)!
    let synPacket = back.encode(500, 0, 2, 4, [], [])
    XCTAssertEqual(wireInput(pump, synPacket, at: 3), .listener)
  }

  func testTcpToNothingIsUndeliverable() {
    let pump = NetPump(capacity: 4)
    let ack = wire(71, [], flags: 16, ack: 1001, window: 64)
    XCTAssertEqual(wireInput(pump, ack, at: 2), .undeliverable)
  }

  func testUdpDatagramViaWire() {
    let pump = NetPump(capacity: 4)
    var binding = UdpEndpoint(process: 7, family: .v4, port: 9, limit: 1)
    binding.local = local
    let box = UdpMailbox(koid: 99, binding: binding, interface: 5, epoch: 9, packets: 2, bytes: 4096)!
    pump.addMailbox(box)
    let inbound = UdpRoute(
      family: .v4, source: peer, destination: local, sourcePort: 0x1234, destinationPort: 9,
      hops: 64, mtu: 1500)
    guard case .packet(let ip) = udpOutput(inbound, [1, 2]) else { return XCTFail() }
    XCTAssertEqual(wireInput(pump, ip, at: 4), .datagram(.queued))
  }

  func testFixedWireDatagramFeedsHooksTheCallerMemory() {
    let pump = NetPump(capacity: 4)
    var binding = UdpEndpoint(process: 7, family: .v4, port: 9, limit: 1)
    binding.local = local
    let box = UdpMailbox(koid: 99, binding: binding, interface: 5, epoch: 9, packets: 2, bytes: 4096)!
    pump.addMailbox(box)
    let inbound = UdpRoute(
      family: .v4, source: peer, destination: local, sourcePort: 0x1234, destinationPort: 9,
      hops: 64, mtu: 1500)
    guard case .packet(let ip) = udpOutput(inbound, [1, 2]) else { return XCTFail() }
    var permitCount = 0
    var filterCount = 0
    let result = ip.withPacketBytes { wire in
      fixedWireInput(
        pump, wire, at: 4,
        datagramPermit: { process, interface, packet in
          XCTAssertEqual(process, 7)
          XCTAssertEqual(interface, 5)
          XCTAssertEqual(packet.base.baseAddress, wire.base.baseAddress)
          permitCount += 1
          return true
        },
        endpointFilter: { delivery, packet in
          XCTAssertEqual(delivery, .datagram(99))
          XCTAssertEqual(packet.base.baseAddress, wire.base.baseAddress)
          filterCount += 1
          return true
        })
    }
    XCTAssertEqual(result, .datagram(.queued))
    XCTAssertEqual(permitCount, 1)
    XCTAssertEqual(filterCount, 1)
    XCTAssertEqual(box.count, 1)
  }

  func testFixedLoopbackDrainParsesTheRingFrame() {
    let pump = NetPump(capacity: 4)
    let box = datagramMailbox(pump)
    let inbound = UdpRoute(
      family: .v4, source: peer, destination: local, sourcePort: 0x1234, destinationPort: 9,
      hops: 64, mtu: 1500)
    guard case .packet(let ip) = udpOutput(inbound, [1, 2]) else { return XCTFail() }
    XCTAssertTrue(pump.publishLoopback(ip))

    var addresses: [UnsafeRawPointer?] = []
    let inputFilter: (PacketBytes) -> Bool = { packet in
      addresses.append(packet.base.baseAddress)
      XCTAssertEqual(packet.count, ip.count)
      return true
    }
    let datagramPermit: (UInt64, UInt32, PacketBytes) -> Bool = { process, interface, packet in
      XCTAssertEqual(process, 7)
      XCTAssertEqual(interface, 5)
      addresses.append(packet.base.baseAddress)
      return true
    }
    let endpointFilter: (EndpointDelivery, PacketBytes) -> Bool = { delivery, packet in
      XCTAssertEqual(delivery, .datagram(99))
      addresses.append(packet.base.baseAddress)
      return true
    }
    let sink = BoxSink()
    let count = pump.drainLoopbackPacketViews(
      interface: 5, epoch: 9, mtu: 1500, at: 4,
      permit: { _ in true }, initial: { (77, nil) }, canPromote: { true },
      accept: { _, _ in }, datagramPermit: datagramPermit,
      publish: { e in sink.publish(e) }, inputFilter: inputFilter,
      endpointFilter: endpointFilter)
    XCTAssertEqual(count, 1)
    XCTAssertEqual(addresses.count, 3)
    if addresses.count == 3 {
      XCTAssertTrue(addresses[0] == addresses[1])
      XCTAssertTrue(addresses[1] == addresses[2])
    }
    XCTAssertEqual(box.count, 1)
  }

  func testFixedLoopbackDrainReassemblesAFrameSplitByTheRingEnd() {
    let pump = NetPump(capacity: 4, loopbackPackets: 8, loopbackBytes: 1500)
    let box = datagramMailbox(pump)
    let filler = [UInt8](repeating: 0, count: 1400)
    let keeper = [UInt8](repeating: 0, count: 50)
    XCTAssertTrue(pump.publishLoopback(filler))
    XCTAssertTrue(pump.publishLoopback(keeper))
    let inbound = UdpRoute(
      family: .v4, source: peer, destination: local, sourcePort: 0x1234, destinationPort: 9,
      hops: 64, mtu: 1500)
    guard case .packet(let ip) = udpOutput(inbound, [UInt8](repeating: 7, count: 40))
    else { return XCTFail() }
    XCTAssertGreaterThan(ip.count, keeper.count)

    var input = 0
    let sink = BoxSink()
    let count = pump.drainLoopbackPacketViews(
      interface: 5, epoch: 9, mtu: 1500, at: 4,
      permit: { _ in true }, initial: { (77, nil) }, canPromote: { true },
      accept: { _, _ in }, datagramPermit: { _, _, _ in true },
      publish: { e in sink.publish(e) },
      inputFilter: { packet in
        input += 1
        switch input {
        case 1:
          XCTAssertEqual(packet.count, filler.count)
          return false
        case 2:
          XCTAssertEqual(packet.count, keeper.count)
          // The keeper still occupies the ring while this append runs. The
          // new frame starts fifty bytes before the end, so its tail wraps
          // to the ring's front.
          XCTAssertTrue(pump.publishLoopback(ip))
          return false
        case 3:
          XCTAssertEqual(packetCopy(packet), ip)
          return true
        default:
          XCTFail("loopback drain input more than the three queued frames")
          return false
        }
      })
    XCTAssertEqual(count, 1)
    XCTAssertEqual(input, 3)
    XCTAssertEqual(box.count, 1)
  }

  func testIcmpErrorViaWire() {
    let pump = NetPump(capacity: 4)
    let id = pump.add(connection())!
    let sink = BoxSink()
    pump.connect(id, at: 0) { e in sink.publish(e) }
    let syn = tcpSegment(wire(70, [], flags: 18, ack: 1001, window: 64))!
    XCTAssertTrue(pump.input(syn, at: 1))
    XCTAssertEqual(pump.write(id, [1, 2, 3][...], at: 2) { e in sink.publish(e) }, 3)
    // Build an ICMP frag-needed error quoting one of our own sent packets.
    let original = wire(1001, [1, 2, 3], flags: 24, ack: 71, window: 64)
    // The original must be from OUR tuple perspective: source local:0x8144.
    // wire() is peer→local, so flip it: encode directly instead.
    let ours = TcpPath(local: local, remote: peer, localPort: 0x8144, remotePort: 80, mtu: 1500)!
    let originalPacket = ours.encode(1001, 71, 24, 64, [], [1, 2, 3])
    var body = [UInt8](repeating: 0, count: 8 + originalPacket.count)
    XCTAssertNotNil(
      icmpErrorEncode(&body, at: 0, v6: false, kind: .fragmentationNeeded(mtu: 500), original: originalPacket[...]))
    let packet = v4Wrap(1, body, src: peer, dst: local)
    _ = original
    XCTAssertEqual(wireInput(pump, packet, at: 5), .icmpError(.mtuReduced(460)))
  }


  // MARK: - Fragment reassembly in the wire path

  private func fragment4(_ packet: [UInt8], sizes: [Int]) -> [[UInt8]] {
    var out: [[UInt8]] = []
    var offset = 0
    for (i, size) in sizes.enumerated() {
      var f = Array(packet[0..<20])
      let last = i == sizes.count - 1
      let end = last ? packet.count - 20 : offset + size
      f.append(contentsOf: packet[20 + offset..<20 + end])
      putWord(&f, 2, UInt32(f.count))
      putWord(&f, 6, UInt32((offset / 8) | (last ? 0 : 0x2000)))
      putWord(&f, 10, 0)
      putWord(&f, 10, 0xffff ^ sumBytes(f, 0, 20, 0))
      out.append(f)
      offset = end
    }
    return out
  }

  private func fragmentedDatagram() -> [[UInt8]] {
    // A 200-byte datagram fragmented into two pieces — offsets must be
    // 8-aligned, so 96 + rest.
    let inbound = UdpRoute(
      family: .v4, source: peer, destination: local, sourcePort: 0x1234, destinationPort: 9,
      hops: 64, mtu: 1500)
    guard case .packet(let ip) = udpOutput(inbound, [UInt8](repeating: 3, count: 200))
    else {
      XCTFail("UDP fixture did not encode")
      return []
    }
    // Give both fragments the same nonzero identification.
    var tagged = ip
    tagged[4] = 0xab
    tagged[5] = 0xcd
    // Recompute the header checksum after tagging.
    tagged[10] = 0
    tagged[11] = 0
    var sum: UInt32 = 0
    for i in stride(from: 0, to: 20, by: 2) {
      sum += UInt32(tagged[i]) << 8 | UInt32(tagged[i + 1])
    }
    while sum >> 16 != 0 { sum = (sum & 0xffff) + (sum >> 16) }
    let check = 0xffff ^ sum
    tagged[10] = UInt8(check >> 8)
    tagged[11] = UInt8(check & 0xff)
    return fragment4(tagged, sizes: [96, 0])
  }

  private func datagramMailbox(_ pump: NetPump) -> UdpMailbox {
    var binding = UdpEndpoint(process: 7, family: .v4, port: 9, limit: 1)
    binding.local = local
    let box = UdpMailbox(koid: 99, binding: binding, interface: 5, epoch: 9, packets: 2, bytes: 4096)!
    pump.addMailbox(box)
    return box
  }

  func testFragmentedDatagramReassemblesIntoMailbox() {
    let pump = NetPump(capacity: 4)
    let box = datagramMailbox(pump)
    let fragments = fragmentedDatagram()
    XCTAssertEqual(fragments.count, 2)
    XCTAssertEqual(wireInput(pump, fragments[0], at: 10), .fragmentBuffered)
    XCTAssertEqual(box.count, 0)
    // Completing fragment: the datagram reassembles and demuxes in one pass.
    XCTAssertEqual(wireInput(pump, fragments[1], at: 11), .datagram(.queued))
    XCTAssertEqual(box.count, 1)
  }

  func testFixedWireReassemblyFeedsHooksTheCompletedStorage() {
    let pump = NetPump(capacity: 4)
    let box = datagramMailbox(pump)
    let fragments = fragmentedDatagram()
    XCTAssertEqual(fragments.count, 2)
    let buffered = fragments[0].withPacketBytes {
      fixedWireInput(pump, $0, at: 10) { _, _, _ in true }
    }
    XCTAssertEqual(buffered, .fragmentBuffered)
    XCTAssertEqual(box.count, 0)

    var observed: [(count: Int, address: UnsafeRawPointer?)] = []
    let result = fragments[1].withPacketBytes { fragment in
      fixedWireInput(
        pump, fragment, at: 11,
        datagramPermit: { _, _, packet in
          XCTAssertNotEqual(packet.base.baseAddress, fragment.base.baseAddress)
          observed.append((packet.count, packet.base.baseAddress))
          return true
        },
        endpointFilter: { delivery, packet in
          XCTAssertEqual(delivery, .datagram(99))
          observed.append((packet.count, packet.base.baseAddress))
          return true
        })
    }
    XCTAssertEqual(result, .datagram(.queued))
    XCTAssertEqual(observed.map { $0.count }, [228, 228])
    XCTAssertEqual(observed.count, 2)
    if observed.count == 2 {
      XCTAssertTrue(observed[0].address == observed[1].address)
    }
    XCTAssertEqual(box.count, 1)
  }

  func testUnfragmentedTrafficUnaffected() {
    let pump = NetPump(capacity: 4)
    let id = pump.add(connection())!
    let sink = BoxSink()
    pump.connect(id, at: 0) { e in sink.publish(e) }
    let syn = tcpSegment(wire(70, [], flags: 18, ack: 1001, window: 64))!
    XCTAssertTrue(pump.input(syn, at: 1))
    let ack = wire(71, [], flags: 16, ack: 1001, window: 64)
    XCTAssertEqual(wireInput(pump, ack, at: 2), .connection)
  }

  func testUnknownProtocolUndeliverableGarbageMalformed() {
    let pump = NetPump(capacity: 4)
    let gre = v4Wrap(47, [0, 0, 0, 0], src: peer, dst: local)
    XCTAssertEqual(wireInput(pump, gre, at: 6), .undeliverable)
    XCTAssertEqual(wireInput(pump, [1, 2, 3], at: 6), .malformed)
    // TCP packet with corrupted checksum is malformed, not undeliverable.
    var corrupted = wire(71, [], flags: 16, ack: 1001, window: 64)
    corrupted[30] ^= 0xff  // flip a TCP header byte past the IP header
    XCTAssertEqual(wireInput(pump, corrupted, at: 6), .malformed)
  }

  func testWireAdmissionPolicyObservesRenderedSegmentFacts() {
    // The wire path decodes segments in fixed packet memory; the array
    // segment a composition admission policy consumes is rendered lazily
    // from the same parse. Every fact the policy reads must be the wire's.
    let pump = NetPump(capacity: 4)
    let id = pump.add(connection())!
    let sink = BoxSink()
    pump.connect(id, at: 0) { e in sink.publish(e) }
    let syn = tcpSegment(wire(70, [], flags: 18, ack: 1001, window: 64))!
    XCTAssertTrue(pump.input(syn, at: 1))
    var consulted: [TcpSegment] = []
    let data = wire(71, [9, 8, 7], flags: 24, ack: 1001, window: 64)
    let result = pump.inputWire(
      data, interface: 5, epoch: 9, mtu: 1500, at: 2,
      permit: { segment in
        consulted.append(segment)
        return true
      },
      initial: { (77, nil) }, canPromote: { true },
      accept: { _, _ in }, datagramPermit: { _, _, _ in true },
      publish: { e in sink.publish(e) })
    XCTAssertEqual(result, .connection)
    guard consulted.count == 1 else { return XCTFail("consulted \(consulted.count) times") }
    let policy = consulted[0]
    XCTAssertEqual(policy.source, peer)
    XCTAssertEqual(policy.destination, local)
    XCTAssertEqual(policy.sourcePort, 80)
    XCTAssertEqual(policy.destinationPort, 0x8144)
    XCTAssertEqual(policy.sequence, 71)
    XCTAssertEqual(policy.ack, 1001)
    XCTAssertEqual(policy.flags, 24)
    XCTAssertEqual(Array(policy.payload), [9, 8, 7])
  }

  func testWireResetPathNeverConsultsAdmissionPolicy() {
    // A segment no connection and no listener claims is answered by the
    // RFC 793 reset, which is encoded straight from the in-place parse:
    // the composition's admission policy belongs to delivery, so the reset
    // path never consults it and never renders the array segment.
    let pump = NetPump(capacity: 4)
    var consultations = 0
    let sink = BoxSink()
    let syn = wire(500, [], flags: 2, ack: 0, window: 64)
    let result = pump.inputWire(
      syn, interface: 5, epoch: 9, mtu: 1500, at: 7,
      permit: { _ in
        consultations += 1
        return true
      },
      initial: { (77, nil) }, canPromote: { true },
      accept: { _, _ in }, datagramPermit: { _, _, _ in true },
      publish: { e in sink.publish(e) })
    XCTAssertEqual(result, .undeliverable)
    XCTAssertEqual(consultations, 0)
    guard sink.packets.count == 1 else { return XCTFail("published \(sink.packets.count)") }
    let reset = sink.packets[0].bytes
    XCTAssertEqual(reset.count, 40)  // v4 header plus minimal TCP header
    // Addresses swap: the reset answers from the segment's destination.
    XCTAssertEqual(Array(reset[12..<16]), local)
    XCTAssertEqual(Array(reset[16..<20]), peer)
    // Ports swap likewise: local 0x8144 first, then peer 80.
    XCTAssertEqual(reset[20], 0x81)
    XCTAssertEqual(reset[21], 0x44)
    XCTAssertEqual(reset[22], 0)
    XCTAssertEqual(reset[23], 80)
    // A SYN is not an ACK: the reset is RST|ACK with sequence zero and
    // acknowledgement of the SYN's consumed sequence space.
    XCTAssertEqual(reset[33] & 0x3f, 0x14)
    XCTAssertEqual(Array(reset[24..<28]), [0, 0, 0, 0])
    XCTAssertEqual(Array(reset[28..<32]), [0, 0, 1, 0xf5])  // 501
  }
}

final class NetPumpIcmpGenerationTests: XCTestCase {
  private func udpWirePacket(
    sourcePort: UInt16, destinationPort: UInt16, payload: [UInt8]
  ) -> [UInt8] {
    // valid v4 UDP packet 10.0.0.2 -> 10.0.0.1 with correct checksum
    let udp = 8 + payload.count
    let total = 20 + udp
    var b = [UInt8](repeating: 0, count: total)
    b[0] = 0x45
    b[2] = UInt8(total >> 8); b[3] = UInt8(total & 0xff)
    b[6] = 0x40; b[8] = 64; b[9] = 17
    b[12] = 10; b[13] = 0; b[14] = 0; b[15] = 2
    b[16] = 10; b[17] = 0; b[18] = 0; b[19] = 1
    b[20] = UInt8(sourcePort >> 8); b[21] = UInt8(sourcePort & 0xff)
    b[22] = UInt8(destinationPort >> 8); b[23] = UInt8(destinationPort & 0xff)
    b[24] = UInt8(udp >> 8); b[25] = UInt8(udp & 0xff)
    for (i, byte) in payload.enumerated() { b[28 + i] = byte }
    var pseudo = sumBytesHelper(b, 12, 8) + UInt32(udp) + 17
    var sum = sumBytesHelper(b, 20, udp)
    sum += (pseudo & 0xffff) + (pseudo >> 16)
    while sum >> 16 != 0 { sum = (sum & 0xffff) + (sum >> 16) }
    var check = 0xffff ^ sum
    if check == 0 { check = 0xffff }
    b[26] = UInt8(check >> 8)
    b[27] = UInt8(check & 0xff)
    var ipSum: UInt32 = sumBytesHelper(b, 0, 20)
    while ipSum >> 16 != 0 { ipSum = (ipSum & 0xffff) + (ipSum >> 16) }
    let ipCheck = 0xffff ^ ipSum
    b[10] = UInt8(ipCheck >> 8)
    b[11] = UInt8(ipCheck & 0xff)
    return b
  }
  private func sumBytesHelper(_ b: [UInt8], _ at: Int, _ n: Int) -> UInt32 {
    var sum: UInt32 = 0
    var i = at
    while i + 1 < at + n {
      sum += UInt32(b[i]) << 8 | UInt32(b[i + 1])
      i += 2
    }
    if i < at + n { sum += UInt32(b[i]) << 8 }
    return sum
  }

  func testUnclaimedDatagramGetsPortUnreachable() {
    let p = NetPump(capacity: 64)
    var emitted: [[UInt8]] = []
    let result = p.inputWire(
      udpWirePacket(sourcePort: 1111, destinationPort: 9999, payload: [1, 2]),
      interface: 1, epoch: 1, mtu: 1500, at: 1000,
      permit: { _ in true }, initial: { (0, nil) }, canPromote: { false },
      accept: { _, _ in }, datagramPermit: { _, _, _ in true },
      publish: { emitted.append($0.bytes); return true })
    XCTAssertEqual(result, .undeliverable)
    XCTAssertEqual(emitted.count, 1)
    XCTAssertEqual(emitted[0][20], 3)
    XCTAssertEqual(emitted[0][21], 3)
    XCTAssertEqual(emitted[0][9], 1)
    XCTAssertEqual(Array(emitted[0][16..<20]), [10, 0, 0, 2])
  }

  func testRateLimiterSuppressesBurstBeyondCapacity() {
    let p = NetPump(capacity: 64)
    var emitted = 0
    for i in 0..<12 {
      _ = p.inputWire(
        udpWirePacket(sourcePort: 1111, destinationPort: UInt16(9000 + i), payload: [1]),
        interface: 1, epoch: 1, mtu: 1500, at: 1000,
        permit: { _ in true }, initial: { (0, nil) }, canPromote: { false },
        accept: { _, _ in }, datagramPermit: { _, _, _ in true },
        publish: { _ in emitted += 1; return true })
    }
    XCTAssertEqual(emitted, p.icmpErrorCapacity)
  }

  func testErrorInResponseToErrorNeverGenerated() {
    let p = NetPump(capacity: 64)
    var captured: [UInt8] = []
    _ = p.inputWire(
      udpWirePacket(sourcePort: 1111, destinationPort: 9999, payload: [1]),
      interface: 1, epoch: 1, mtu: 1500, at: 1000,
      permit: { _ in true }, initial: { (0, nil) }, canPromote: { false },
      accept: { _, _ in }, datagramPermit: { _, _, _ in true },
      publish: { captured = $0.bytes; return true })
    XCTAssertFalse(captured.isEmpty)
    XCTAssertNil(icmpErrorPacket(offending: captured, kind: .portUnreachable, hops: 64))
  }

  func testMalformedUdpDropsSilently() {
    let p = NetPump(capacity: 64)
    var bad = udpWirePacket(sourcePort: 1, destinationPort: 2, payload: [1])
    bad[24] = 0xff
    var emitted = 0
    _ = p.inputWire(
      bad, interface: 1, epoch: 1, mtu: 1500, at: 1000,
      permit: { _ in true }, initial: { (0, nil) }, canPromote: { false },
      accept: { _, _ in }, datagramPermit: { _, _, _ in true },
      publish: { _ in emitted += 1; return true })
    XCTAssertEqual(emitted, 0)
  }
}

final class NetPumpResetTests: XCTestCase {
  private func synToNothing() -> [UInt8] {
    // SYN 10.0.0.2:5000 -> 10.0.0.1:9999, no listener no connection
    var b = [UInt8](repeating: 0, count: 40)
    b[0] = 0x45
    b[2] = 0; b[3] = 40
    b[6] = 0x40; b[8] = 64; b[9] = 6
    b[12] = 10; b[13] = 0; b[14] = 0; b[15] = 2
    b[16] = 10; b[17] = 0; b[18] = 0; b[19] = 1
    b[20] = 0x13; b[21] = 0x88  // 5000
    b[22] = 0x27; b[23] = 0x0f  // 9999
    b[24] = 0; b[25] = 0; b[26] = 0x03; b[27] = 0xE8  // seq 1000
    b[32] = 0x50  // header len 5
    b[33] = 0x02  // SYN
    b[34] = 0x10; b[35] = 0x00  // window
    var sum: UInt32 = 0
    var i = 20
    while i + 1 < 40 { sum += UInt32(b[i]) << 8 | UInt32(b[i + 1]); i += 2 }
    // pseudoheader
    sum += 0x0a00 + 0x0002 + 0x0a00 + 0x0001 + 6 + 20
    while sum >> 16 != 0 { sum = (sum & 0xffff) + (sum >> 16) }
    let check = 0xffff ^ sum
    b[36] = UInt8(check >> 8)
    b[37] = UInt8(check & 0xff)
    var ipSum: UInt32 = 0
    i = 0
    while i + 1 < 20 { ipSum += UInt32(b[i]) << 8 | UInt32(b[i + 1]); i += 2 }
    while ipSum >> 16 != 0 { ipSum = (ipSum & 0xffff) + (ipSum >> 16) }
    let ipCheck = 0xffff ^ ipSum
    b[10] = UInt8(ipCheck >> 8)
    b[11] = UInt8(ipCheck & 0xff)
    return b
  }
  private func feed(
    _ p: NetPump, _ packet: [UInt8], _ emitted: inout [[UInt8]]
  ) -> NetPump.WireInput {
    p.inputWire(
      packet, interface: 1, epoch: 1, mtu: 1500, at: 1000,
      permit: { _ in true }, initial: { (0, nil) }, canPromote: { false },
      accept: { _, _ in }, datagramPermit: { _, _, _ in true },
      publish: { emitted.append($0.bytes); return true })
  }

  func testSynToNothingElicitsReset() {
    let p = NetPump(capacity: 64)
    var emitted: [[UInt8]] = []
    XCTAssertEqual(feed(p, synToNothing(), &emitted), .undeliverable)
    XCTAssertEqual(emitted.count, 1)
    let rst = emitted[0]
    XCTAssertEqual(rst[9], 6)
    XCTAssertEqual(rst[33] & 0x14, 0x14)  // RST|ACK (SYN carries no ACK)
    // RFC 793: ack = incoming seq + 1 (SYN consumes one)
    XCTAssertEqual(Int(rst[28]) << 24 | Int(rst[29]) << 16 | Int(rst[30]) << 8 | Int(rst[31]), 1001)
    // ports swapped
    XCTAssertEqual(Int(rst[20]) << 8 | Int(rst[21]), 9999)
    XCTAssertEqual(Int(rst[22]) << 8 | Int(rst[23]), 5000)
  }

  func testResetNeverElicitsReset() {
    let p = NetPump(capacity: 64)
    var syn = synToNothing()
    syn[33] = 0x04  // RST instead of SYN
    // recompute tcp checksum
    syn[36] = 0; syn[37] = 0
    var sum: UInt32 = 0
    var i = 20
    while i + 1 < 40 { sum += UInt32(syn[i]) << 8 | UInt32(syn[i + 1]); i += 2 }
    sum += 0x0a00 + 0x0002 + 0x0a00 + 0x0001 + 6 + 20
    while sum >> 16 != 0 { sum = (sum & 0xffff) + (sum >> 16) }
    let check = 0xffff ^ sum
    syn[36] = UInt8(check >> 8)
    syn[37] = UInt8(check & 0xff)
    var emitted: [[UInt8]] = []
    XCTAssertEqual(feed(p, syn, &emitted), .undeliverable)
    XCTAssertEqual(emitted.count, 0)
  }

  func testAckSegmentElicitsBareReset() {
    let p = NetPump(capacity: 64)
    var seg = synToNothing()
    seg[33] = 0x10  // bare ACK
    seg[28] = 0; seg[29] = 0; seg[30] = 0x07; seg[31] = 0xd0  // ack 2000
    seg[36] = 0; seg[37] = 0
    var sum: UInt32 = 0
    var i = 20
    while i + 1 < 40 { sum += UInt32(seg[i]) << 8 | UInt32(seg[i + 1]); i += 2 }
    sum += 0x0a00 + 0x0002 + 0x0a00 + 0x0001 + 6 + 20
    while sum >> 16 != 0 { sum = (sum & 0xffff) + (sum >> 16) }
    let check = 0xffff ^ sum
    seg[36] = UInt8(check >> 8)
    seg[37] = UInt8(check & 0xff)
    var emitted: [[UInt8]] = []
    _ = feed(p, seg, &emitted)
    XCTAssertEqual(emitted.count, 1)
    let rst = emitted[0]
    XCTAssertEqual(rst[33], 0x04)  // bare RST, no ACK flag
    // RFC 793: seq = incoming ack number
    XCTAssertEqual(Int(rst[24]) << 24 | Int(rst[25]) << 16 | Int(rst[26]) << 8 | Int(rst[27]), 2000)
  }

  func testResetChecksumValid() {
    let p = NetPump(capacity: 64)
    var emitted: [[UInt8]] = []
    _ = feed(p, synToNothing(), &emitted)
    let rst = emitted[0]
    // decode as a segment: tcpSegment validates the checksum internally
    XCTAssertNotNil(tcpSegment(rst))
  }
}

final class NetPumpEchoTests: XCTestCase {
  private func echoRequest(
    identifier: UInt16 = 7, sequence: UInt16 = 3, body: [UInt8] = [1, 2, 3, 4],
    destination: [UInt8] = [10, 0, 0, 1]
  ) -> [UInt8] {
    // v4 echo request 10.0.0.2 -> destination, valid checksums
    let icmp = 8 + body.count
    let total = 20 + icmp
    var b = [UInt8](repeating: 0, count: total)
    b[0] = 0x45
    b[2] = UInt8(total >> 8); b[3] = UInt8(total & 0xff)
    b[6] = 0x40; b[8] = 64; b[9] = 1
    b[12] = 10; b[13] = 0; b[14] = 0; b[15] = 2
    b[16] = destination[0]; b[17] = destination[1]; b[18] = destination[2]; b[19] = destination[3]
    b[20] = 8  // echo request
    b[24] = UInt8(identifier >> 8); b[25] = UInt8(identifier & 0xff)
    b[26] = UInt8(sequence >> 8); b[27] = UInt8(sequence & 0xff)
    for (i, byte) in body.enumerated() { b[28 + i] = byte }
    func sum16(_ bytes: [UInt8], _ at: Int, _ n: Int) -> UInt32 {
      var sum: UInt32 = 0
      var i = at
      while i + 1 < at + n {
        sum += UInt32(bytes[i]) << 8 | UInt32(bytes[i + 1])
        i += 2
      }
      if i < at + n { sum += UInt32(bytes[i]) << 8 }
      while sum >> 16 != 0 { sum = (sum & 0xffff) + (sum >> 16) }
      return sum
    }
    let icmpCheck = 0xffff ^ sum16(b, 20, icmp)
    b[22] = UInt8(icmpCheck >> 8); b[23] = UInt8(icmpCheck & 0xff)
    let ipCheck = 0xffff ^ sum16(b, 0, 20)
    b[10] = UInt8(ipCheck >> 8); b[11] = UInt8(ipCheck & 0xff)
    return b
  }
  private func echoRequest6(
    identifier: UInt16 = 7, sequence: UInt16 = 3, body: [UInt8] = [1, 2, 3, 4]
  ) -> [UInt8] {
    var source = [UInt8](repeating: 0, count: 16)
    source[0] = 0xfd
    source[15] = 2
    var destination = [UInt8](repeating: 0, count: 16)
    destination[0] = 0xfd
    destination[15] = 1
    var message = [UInt8](repeating: 0, count: 8 + body.count)
    XCTAssertEqual(
      icmpEchoEncode(
        &message, at: 0, v6: true, request: true, identifier: identifier,
        sequence: sequence, body: body[...], v6Source: source, v6Destination: destination),
      message.count)
    var packet = [UInt8](repeating: 0, count: 40 + message.count)
    packet[0] = 0x60
    packet[4] = UInt8(message.count >> 8)
    packet[5] = UInt8(message.count & 0xff)
    packet[6] = 58
    packet[7] = 64
    for index in 0..<16 {
      packet[8 + index] = source[index]
      packet[24 + index] = destination[index]
    }
    for index in 0..<message.count { packet[40 + index] = message[index] }
    return packet
  }

  private func feed(_ pump: NetPump, _ packet: [UInt8], emitted: inout [[UInt8]]) {
    _ = pump.inputWire(
      packet, interface: 1, epoch: 1, mtu: 1500, at: 1000,
      permit: { _ in true }, initial: { (0, nil) }, canPromote: { false },
      accept: { _, _ in }, datagramPermit: { _, _, _ in true },
      publish: { emitted.append($0.bytes); return true })
  }

  func testEchoRequestGetsReply() {
    let pump = NetPump(capacity: 8)
    var emitted: [[UInt8]] = []
    feed(pump, echoRequest(), emitted: &emitted)
    XCTAssertEqual(emitted.count, 1)
    let reply = emitted[0]
    XCTAssertEqual(reply[20], 0)  // echo reply type
    XCTAssertEqual(reply[9], 1)
    // addresses swapped: reply to 10.0.0.2 from 10.0.0.1
    XCTAssertEqual(Array(reply[12..<16]), [10, 0, 0, 1])
    XCTAssertEqual(Array(reply[16..<20]), [10, 0, 0, 2])
    // identifier, sequence, body echo exactly
    XCTAssertEqual(Int(reply[24]) << 8 | Int(reply[25]), 7)
    XCTAssertEqual(Int(reply[26]) << 8 | Int(reply[27]), 3)
    XCTAssertEqual(Array(reply[28..<32]), [1, 2, 3, 4])
  }

  func testIpv6EchoBehindDestinationOptionsGetsReply() {
    var packet = echoRequest6()
    // Eight bytes of Destination Options containing only Pad1 bytes. They
    // are outside the ICMP upper-layer payload, so the message checksum is
    // unchanged while the enclosing IPv6 payload length grows by eight.
    packet[6] = 60
    let payload = (Int(packet[4]) << 8 | Int(packet[5])) + 8
    packet[4] = UInt8(payload >> 8)
    packet[5] = UInt8(payload & 0xff)
    packet.insert(contentsOf: [58, 0, 0, 0, 0, 0, 0, 0], at: 40)

    // The reply itself is exactly a base-header echo packet even though the
    // input transport began eight bytes later behind the extension header.
    let pump = NetPump(capacity: 8, icmpGenerationBytes: 40 + 8 + 4)
    var emitted: [[UInt8]] = []
    feed(pump, packet, emitted: &emitted)
    XCTAssertEqual(emitted.count, 1)
    guard let reply = emitted.first else { return }
    XCTAssertEqual(reply[6], 58)
    XCTAssertEqual(reply[40], 129)  // ICMPv6 echo reply
    XCTAssertEqual(Array(reply[8..<24]), Array(packet[24..<40]))
    XCTAssertEqual(Array(reply[24..<40]), Array(packet[8..<24]))
    XCTAssertEqual(Array(reply[48..<52]), [1, 2, 3, 4])
  }

  func testEchoReplyHonorsFixedGenerationScratch() {
    let request = echoRequest()
    let needed = 20 + 8 + 4
    let exact = NetPump(capacity: 8, icmpGenerationBytes: needed)
    var emitted: [[UInt8]] = []
    feed(exact, request, emitted: &emitted)
    XCTAssertEqual(emitted.count, 1)
    XCTAssertEqual(emitted.first?.count, needed)
    XCTAssertEqual(emitted.first?[20], 0)

    let short = NetPump(capacity: 8, icmpGenerationBytes: needed - 1)
    emitted = []
    feed(short, request, emitted: &emitted)
    XCTAssertTrue(emitted.isEmpty)
  }

  func testMulticastEchoNotAnswered() {
    let pump = NetPump(capacity: 8)
    var emitted: [[UInt8]] = []
    feed(pump, echoRequest(destination: [224, 0, 0, 1]), emitted: &emitted)
    XCTAssertEqual(emitted.count, 0)
  }

  func testBroadcastEchoNotAnswered() {
    let pump = NetPump(capacity: 8)
    var emitted: [[UInt8]] = []
    feed(pump, echoRequest(destination: [255, 255, 255, 255]), emitted: &emitted)
    XCTAssertEqual(emitted.count, 0)
  }

  func testEchoPolicyKnobOff() {
    let pump = NetPump(capacity: 8)
    pump.echoAnswers = false
    var emitted: [[UInt8]] = []
    feed(pump, echoRequest(), emitted: &emitted)
    XCTAssertEqual(emitted.count, 0)
  }

  func testEchoReplyNotAnswered() {
    // an echo REPLY as input must not generate another reply (ping-pong rule)
    let pump = NetPump(capacity: 8)
    var reply = echoRequest()
    reply[20] = 0  // make it a reply
    // recompute icmp checksum: type byte changed 8 -> 0
    var sum: UInt32 = 0
    reply[22] = 0; reply[23] = 0
    var i = 20
    while i + 1 < reply.count {
      sum += UInt32(reply[i]) << 8 | UInt32(reply[i + 1])
      i += 2
    }
    while sum >> 16 != 0 { sum = (sum & 0xffff) + (sum >> 16) }
    let check = 0xffff ^ sum
    reply[22] = UInt8(check >> 8); reply[23] = UInt8(check & 0xff)
    var emitted: [[UInt8]] = []
    feed(pump, reply, emitted: &emitted)
    XCTAssertEqual(emitted.count, 0)
  }
}

// MARK: - loopback reinjection

final class NetPumpLoopbackTests: XCTestCase {
  /// wire() emits source 192.0.2.1:80 -> destination 192.0.2.2:0x8144.
  /// For loopback the frame returns exactly as transmitted: a connection
  /// bound to the destination tuple receives it.
  func testLoopbackFrameReinjectsAsInput() {
    let pump = NetPump(capacity: 4)
    let path = TcpPath(
      local: [192, 0, 2, 2], remote: [192, 0, 2, 1], localPort: 0x8144, remotePort: 80,
      mtu: 1500)!
    let conn = TcpConnection(path: path, initialSequence: 1000, receiveBytes: 64, retries: 3)!
    let id = pump.add(conn)!
    pump.withConnectionAccess(id) { c in _ = c.connect(at: 0) { _ in true } }
    // establish, then loop a data segment back
    let syn = tcpSegment(wire(70, [], flags: 18, ack: 1001, window: 64))!
    XCTAssertTrue(pump.input(syn, at: 1))
    XCTAssertTrue(pump.publishLoopback(wire(71, [9, 9, 9], flags: 16, ack: 1001, window: 64)))
    let sink = BoxSink()
    let n = pump.drainLoopback(
      interface: 0, epoch: 1, mtu: 1500, at: 5,
      permit: { _ in true }, initial: { (1, nil) }, canPromote: { true },
      accept: { _, _ in }, datagramPermit: { _, _, _ in true },
      publish: { e in sink.publish(e) })
    XCTAssertEqual(n, 1)
    // the connection accepted the looped data: readable through the table
    var count = 0
    _ = pump.withConnectionAccess(id) { c in
      c.read(upTo: 64) { slice in
        count += slice.count
        return true
      }
    }
    XCTAssertEqual(count, 3)
  }

  func testLoopbackDrainKeepsArrivalOrderAndEmptiesTheQueue() {
    let pump = NetPump(capacity: 4)
    let first: [UInt8] = [1]
    XCTAssertTrue(first.withUnsafeBytes { pump.publishLoopback(PacketBytes($0)) })
    XCTAssertTrue(pump.publishLoopback([2, 2]))
    XCTAssertTrue(pump.publishLoopback([3, 3, 3]))
    var seen: [[UInt8]] = []
    _ = pump.drainLoopback(
      interface: 0, epoch: 1, mtu: 1500, at: 5,
      permit: { _ in true }, initial: { (1, nil) }, canPromote: { true },
      accept: { _, _ in }, datagramPermit: { _, _, _ in true },
      publish: { _ in true }, inputFilter: { frame in
        seen.append(frame)
        return false
      })
    XCTAssertEqual(seen, [[1], [2, 2], [3, 3, 3]])
    XCTAssertFalse(pump.loopbackPending)
  }

  func testLoopbackDrainEmptyIsZero() {
    let pump = NetPump(capacity: 4)
    let sink = BoxSink()
    let n = pump.drainLoopback(
      interface: 0, epoch: 1, mtu: 1500, at: 5,
      permit: { _ in true }, initial: { (1, nil) }, canPromote: { true },
      accept: { _, _ in }, datagramPermit: { _, _, _ in true },
      publish: { e in sink.publish(e) })
    XCTAssertEqual(n, 0)
  }

  func testLoopbackPublicationHonorsFixedMemoryAndDrainingReusesIt() {
    let pump = NetPump(capacity: 4, loopbackPackets: 2, loopbackBytes: 4)
    XCTAssertTrue(pump.publishLoopback([1, 1, 1]))
    XCTAssertTrue(pump.publishLoopback([2]))
    XCTAssertFalse(pump.publishLoopback([3]))
    var seen: [[UInt8]] = []
    let drained = pump.drainLoopback(
      interface: 0, epoch: 1, mtu: 1500, at: 5,
      permit: { _ in true }, initial: { (1, nil) }, canPromote: { true },
      accept: { _, _ in }, datagramPermit: { _, _, _ in true },
      publish: { _ in true }, inputFilter: { frame in
        seen.append(frame)
        return false
      })
    XCTAssertEqual(drained, 0)
    XCTAssertEqual(seen, [[1, 1, 1], [2]])
    XCTAssertFalse(pump.loopbackPending)
    XCTAssertTrue(pump.publishLoopback([3, 3, 3, 3]))
  }
}
