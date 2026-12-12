import TarwinNetIPv6
import XCTest

@testable import TarwinNet

final class MpSchedulerTests: XCTestCase {
  private let clientKey: UInt64 = 0x1111_2222_3333_4444
  private let serverKey: UInt64 = 0xaaaa_bbbb_cccc_dddd
  private var clientIdsn: UInt64 { mptcpIdsn(clientKey, sha256: TarwinNet.sha256) &+ 1 }

  /// A capable client connection in scheduler (external mapping) mode.
  private func openExternal() -> TcpConnection? {
    let synAckBody = MpCapable(
      version: 1, flags: MpCapable.flagHmacSha256, senderKey: serverKey, receiverKey: nil,
      dataLevelLength: nil
    ).encode(role: .synAck, checksum: false)
    var options: [UInt8] = [2, 4, 5, 0xb4, 30, UInt8(2 + synAckBody.count)] + synAckBody
    while options.count % 4 != 0 { options.append(1) }
    let synAckBytes = wire(70, [], flags: 18, options: options, ack: 1001, window: 60000)
    guard let synAck = tcpSegment(synAckBytes),
      let path = TcpPath(
        local: synAck.destination, remote: synAck.source, localPort: synAck.destinationPort,
        remotePort: synAck.sourcePort, mtu: 1500),
      var c = TcpConnection(
        path: path, initialSequence: 1000, receiveBytes: 65536, retries: 3,
        multipathKey: clientKey)
    else { return nil }
    guard (c.connect(at: 0) { _ in true }), (c.input(synAck, at: 1) { _ in true }) else {
      return nil
    }
    _ = c.pump(at: 2) { _ in true }
    let confirmation = DssOption(
      dataAck: clientIdsn, dataSequence: nil, subflowSequence: nil,
      dataLevelLength: nil, checksum: nil, dataFin: false
    ).encode(ack64: true, dsn64: false)
    options = [30, UInt8(2 + confirmation.count)] + confirmation
    while options.count % 4 != 0 { options.append(1) }
    guard let ack = tcpSegment(wire(71, [], flags: 16, options: options, ack: 1001, window: 60000)),
      c.input(ack, at: 2, admit: { _ in true })
    else { return nil }
    guard c.installScheduler() else { return nil }
    return c
  }

  func testSchedulerAssignmentLandsOnWire() {
    guard var c = openExternal() else { return XCTFail("no connection") }
    var scheduler = MpScheduler(idsn: clientIdsn)
    scheduler.addSubflow(1, mss: 1000)
    scheduler.addSubflow(2, mss: 1000)
    XCTAssertTrue(scheduler.write([UInt8](repeating: 7, count: 200)[...]))
    guard let (mapping, payload) = scheduler.assignment(subflow: 1, limit: 100)
    else { return XCTFail("no assignment") }
    XCTAssertEqual(mapping.dsn, clientIdsn)
    XCTAssertEqual(mapping.payloadBytes, 100)
    XCTAssertTrue(c.assignMapping(dsn: mapping.dsn, payloadBytes: payload.count, fin: false))
    var segments: [TcpSegment] = []
    let written = c.write(payload, at: 3) {
      segments.append(tcpSegment($0)!)
      return true
    }
    XCTAssertEqual(written, 100)
    guard let first = segments.first,
      let mp = first.options.multipath.first(where: { $0.subtype == 2 }),
      let dss = DssOption.decode(mp.body, checksumNegotiated: false)
    else { return XCTFail("no DSS") }
    XCTAssertEqual(dss.dataSequence, clientIdsn)
    XCTAssertEqual(dss.subflowSequence, 1)
  }

  func testNonLinearMappingOnSecondWrite() {
    guard var c = openExternal() else { return XCTFail("no connection") }
    var scheduler = MpScheduler(idsn: clientIdsn)
    scheduler.addSubflow(1, mss: 1000)
    scheduler.addSubflow(2, mss: 1000)
    XCTAssertTrue(scheduler.write([UInt8](repeating: 7, count: 300)[...]))
    _ = scheduler.assignment(subflow: 2, limit: 200)
    guard let (mapping, payload) = scheduler.assignment(subflow: 1, limit: 100)
    else { return XCTFail() }
    XCTAssertEqual(mapping.dsn, clientIdsn &+ 200)
    XCTAssertTrue(c.assignMapping(dsn: mapping.dsn, payloadBytes: payload.count, fin: false))
    var emitted: TcpSegment?
    _ = c.write(payload, at: 3) {
      emitted = tcpSegment($0)
      return true
    }
    guard let emitted,
      let mp = emitted.options.multipath.first(where: { $0.subtype == 2 }),
      let dss = DssOption.decode(mp.body, checksumNegotiated: false)
    else { return XCTFail() }
    XCTAssertEqual(dss.dataSequence, clientIdsn &+ 200)
    XCTAssertEqual(dss.subflowSequence, 1)
  }

  func testRetransmissionRebindsSameNonLinearMapping() {
    guard var c = openExternal() else { return XCTFail("no connection") }
    var scheduler = MpScheduler(idsn: clientIdsn)
    scheduler.addSubflow(1, mss: 1000)
    scheduler.addSubflow(2, mss: 1000)
    XCTAssertTrue(scheduler.write([UInt8](repeating: 7, count: 100)[...]))
    guard let (mapping, payload) = scheduler.assignment(subflow: 1, limit: 100)
    else { return XCTFail() }
    XCTAssertTrue(c.assignMapping(dsn: mapping.dsn, payloadBytes: payload.count, fin: false))
    var first: TcpSegment?
    _ = c.write(payload, at: 3) {
      first = tcpSegment($0)
      return true
    }
    var second: TcpSegment?
    _ = c.pump(at: 5_000_000_000) {
      second = tcpSegment($0)
      return true
    }
    guard let first, let second else { return XCTFail("no retransmission") }
    func mappingOf(_ s: TcpSegment) -> (UInt64?, UInt32?) {
      guard let mp = s.options.multipath.first(where: { $0.subtype == 2 }),
        let dss = DssOption.decode(mp.body, checksumNegotiated: false)
      else { return (nil, nil) }
      return (dss.dataSequence, dss.subflowSequence)
    }
    XCTAssertEqual(mappingOf(first).0, mappingOf(second).0)
    XCTAssertEqual(mappingOf(first).1, mappingOf(second).1)
  }

  func testWindowAssignmentFavorsCoupledRoom() {
    var scheduler = MpScheduler(idsn: clientIdsn)
    scheduler.addSubflow(1, mss: 1000)
    scheduler.addSubflow(2, mss: 1000)
    XCTAssertTrue(scheduler.write([UInt8](repeating: 7, count: 5000)[...]))
    // both subflows open at 2 segments (2000 bytes) — fill the first
    guard let first = scheduler.windowAssignment(limit: 2000) else { return XCTFail() }
    XCTAssertEqual(first.payload.count, 2000)
    // second fills the other subflow entirely
    guard let second = scheduler.windowAssignment(limit: 2000) else { return XCTFail() }
    XCTAssertNotEqual(first.subflow, second.subflow)
    // both full: no third assignment until acknowledgments
    XCTAssertNil(scheduler.windowAssignment(limit: 1000))
    // ack one chunk on subflow of first assignment: room reopens there
    scheduler.chunkAcknowledged(dsn: first.mapping.dsn, subflow: first.subflow)
    scheduler.subflowAcknowledged(first.subflow, bytes: 1000)
    guard let third = scheduler.windowAssignment(limit: 1000) else { return XCTFail() }
    XCTAssertEqual(third.subflow, first.subflow)
  }

  func testCoupledIncreaseRespectsRttRatio() {
    var scheduler = MpScheduler(idsn: clientIdsn)
    scheduler.addSubflow(1, mss: 1000)
    scheduler.addSubflow(2, mss: 1000)
    // subflow 1 fast, subflow 2 slow: alpha couples toward the fast path
    scheduler.subflowRtt(1, nanoseconds: 10_000_000)
    scheduler.subflowRtt(2, nanoseconds: 100_000_000)
    // grow both out of slow start into congestion avoidance
    for _ in 0..<8 {
      scheduler.subflowAcknowledged(1, bytes: 1000)
      scheduler.subflowAcknowledged(2, bytes: 1000)
    }
    guard let c1 = scheduler.coupledCwnd(1), let c2 = scheduler.coupledCwnd(2)
    else { return XCTFail() }
    // coupled increase: windows grow, and alpha stays positive
    XCTAssertGreaterThan(c1, 2000)
    XCTAssertGreaterThan(c2, 2000)
    XCTAssertGreaterThan(scheduler.scaledAlpha, 0)
  }

  func testCongestionCollapseThenRecovery() {
    var scheduler = MpScheduler(idsn: clientIdsn)
    scheduler.addSubflow(1, mss: 1000)
    scheduler.addSubflow(2, mss: 1000)
    for _ in 0..<8 { scheduler.subflowAcknowledged(1, bytes: 1000) }
    scheduler.subflowCongestion(1)
    // inflation on recovery entry: window above the halved threshold
    guard let inflated = scheduler.coupledCwnd(1) else { return XCTFail() }
    scheduler.subflowRecoveryEnd(1)
    guard let deflated = scheduler.coupledCwnd(1) else { return XCTFail() }
    XCTAssertGreaterThan(inflated, deflated)
    scheduler.subflowTimeout(1)
    XCTAssertEqual(scheduler.coupledCwnd(1), 1000)
  }

  func testBackupSubflowYieldsToPrimary() {
    var scheduler = MpScheduler(idsn: clientIdsn)
    scheduler.addSubflow(1, mss: 1000)
    scheduler.addSubflow(2, mss: 1000)
    scheduler.setBackup(2, true)
    XCTAssertTrue(scheduler.write([UInt8](repeating: 7, count: 5000)[...]))
    // primary preferred even though backup has identical room
    guard let first = scheduler.windowAssignment(limit: 2000) else { return XCTFail() }
    XCTAssertEqual(first.subflow, 1)
    // fill the primary; only then does the backup carry data
    guard let second = scheduler.windowAssignment(limit: 2000) else { return XCTFail() }
    XCTAssertEqual(second.subflow, 2)
    // both full: nothing more
    XCTAssertNil(scheduler.windowAssignment(limit: 1000))
    // unmarking backup re-admits it to parity
    scheduler.chunkAcknowledged(dsn: first.mapping.dsn, subflow: 1)
    scheduler.subflowAcknowledged(1, bytes: 2000)
    scheduler.setBackup(2, false)
    XCTAssertFalse(scheduler.isBackup(2))
  }

  func testTcpRstEmissionCarriesReason() {
    guard var c = openExternal() else { return XCTFail("no connection") }
    var emitted: TcpSegment?
    XCTAssertTrue(c.sendTcpRst(transient: true, reason: MpTcpRst.reasonLackOfResources, at: 3) {
      emitted = tcpSegment($0)
      return true
    })
    guard let emitted,
      let mp = emitted.options.multipath.first(where: { $0.subtype == 8 }),
      let rst = MpTcpRst.decode(mp.body)
    else { return XCTFail("no mp_tcprst on wire") }
    XCTAssertTrue(rst.transient)
    XCTAssertEqual(rst.reason, MpTcpRst.reasonLackOfResources)
  }

  func testInboundTcpRstSurfaces() {
    guard var c = openExternal() else { return XCTFail("no connection") }
    let body = MpTcpRst(transient: false, reason: MpTcpRst.reasonAdministrativelyProhibited).encode()
    var options: [UInt8] = [30, UInt8(2 + body.count)] + body
    while options.count % 4 != 0 { options.append(1) }
    let segment = tcpSegment(
      wire(71, [], flags: 16, options: options, ack: 1001, window: 60000))!
    XCTAssertTrue(c.input(segment, at: 5) { _ in true })
    let events = c.drainTcpRst()
    XCTAssertEqual(events.count, 1)
    XCTAssertFalse(events[0].transient)
    XCTAssertEqual(events[0].reason, MpTcpRst.reasonAdministrativelyProhibited)
    XCTAssertTrue(c.drainTcpRst().isEmpty)
  }

  /// A session takes a subflow's reports one at a time, oldest first, and a
  /// session that no longer wants them drops them all at once (NET-075).
  func testEventsAreTakenOneAtATimeAndDiscardedTogether() {
    guard var c = openExternal() else { return XCTFail("no connection") }
    func deliver(_ reason: UInt8) {
      let body = MpTcpRst(transient: true, reason: reason).encode()
      var options: [UInt8] = [30, UInt8(2 + body.count)] + body
      while options.count % 4 != 0 { options.append(1) }
      let segment = tcpSegment(wire(71, [], flags: 16, options: options, ack: 1001, window: 60000))!
      XCTAssertTrue(c.input(segment, at: 5) { _ in true })
    }
    // The fixed reset ring holds four undrained reports; composition
    // drains after every input pass, so more than that is a session that
    // has stopped reading, and the refusal drops the newest.
    let reasons = [UInt8](arrayLiteral: 0, 1, 2, 3)
    for reason in reasons { deliver(reason) }
    var taken: [UInt8] = []
    while let reset = c.takeTcpRst() {
      XCTAssertTrue(reset.transient)
      taken.append(reset.reason)
    }
    XCTAssertEqual(taken, reasons)
    XCTAssertNil(c.takeTcpRst())
    for reason in reasons { deliver(reason) }
    deliver(4)
    deliver(5)
    var held: [UInt8] = []
    while let reset = c.takeTcpRst() { held.append(reset.reason) }
    XCTAssertEqual(held, reasons)
    for reason in reasons { deliver(reason) }
    c.discardMultipathEvents()
    XCTAssertNil(c.takeTcpRst())
    XCTAssertNil(c.takeMultipathAckFact())
    XCTAssertNil(c.takeMultipathInbound())
    XCTAssertNil(c.takeMultipathDataAckCandidate())
    deliver(3)
    XCTAssertEqual(c.takeTcpRst()?.reason, 3)
  }

  /// A report costs the same to receive and take however many reports the
  /// subflow already holds for its session.
  func testTakingAnEventCostDoesNotGrowWithEventsHeld() {
    func nanoseconds() -> UInt64 {
      var t = timespec()
      clock_gettime(CLOCK_MONOTONIC, &t)
      return UInt64(t.tv_sec) * 1_000_000_000 + UInt64(t.tv_nsec)
    }
    let body = MpTcpRst(transient: true, reason: 1).encode()
    var options: [UInt8] = [30, UInt8(2 + body.count)] + body
    while options.count % 4 != 0 { options.append(1) }
    let segment = tcpSegment(wire(71, [], flags: 16, options: options, ack: 1001, window: 60000))!
    func cost(_ held: Int) -> Double {
      guard var c = openExternal() else { return .infinity }
      for _ in 0..<held { precondition(c.input(segment, at: 5) { _ in true }) }
      let rounds = 20_000
      var best = Double.infinity
      for _ in 0..<5 {
        var taken = 0
        let start = nanoseconds()
        for _ in 0..<rounds {
          _ = c.input(segment, at: 5) { _ in true }
          if c.takeTcpRst() != nil { taken += 1 }
        }
        best = min(best, Double(nanoseconds() - start) / Double(rounds))
        precondition(taken == rounds)
      }
      var left = 0
      while c.takeTcpRst() != nil { left += 1 }
      precondition(left == held)
      return best
    }
    // The fixed ring holds four undrained resets; cost is constant in
    // what is held because the storage never grows. Three preloaded is
    // the steadiest state the receive-take cycle can hold at the cap.
    let small = cost(1)
    let large = cost(3)
    print("subflow event receive and take: \(small) ns at 1 held, \(large) ns at 3 held")
    XCTAssertLessThan(large, small * 8)
  }

  func testAddAddrRoundTrips() {
    guard var c = openExternal() else { return XCTFail("no connection") }
    // emit an ADD_ADDR for a secondary v4 address with HMAC proof
    let hmac = mpAddAddrHmac(
      ownKey: clientKey, peerKey: serverKey, addressId: 2, address: [198, 51, 100, 5],
      port: nil, sha256: TarwinNet.sha256)
    let addr = MpAddAddr(
      echoing: false, addressId: 2, address: [198, 51, 100, 5], port: nil, truncatedHmac: hmac)!
    var emitted: TcpSegment?
    XCTAssertTrue(c.sendMultipathControl(body: addr.encode(), at: 4) {
      emitted = tcpSegment($0)
      return true
    })
    guard let emitted,
      let mp = emitted.options.multipath.first(where: { $0.subtype == 3 }),
      let decoded = MpAddAddr.decode(mp.body)
    else { return XCTFail("no add_addr on wire") }
    XCTAssertEqual(decoded.addressId, 2)
    XCTAssertEqual(decoded.address, [198, 51, 100, 5])
    XCTAssertEqual(decoded.truncatedHmac, hmac)
    // inbound echo: drains as a control event
    let echo = MpAddAddr(
      echoing: true, addressId: 2, address: [198, 51, 100, 5], port: nil, truncatedHmac: [])!
    var options: [UInt8] = [30, UInt8(2 + echo.encode().count)] + echo.encode()
    while options.count % 4 != 0 { options.append(1) }
    let segment = tcpSegment(wire(71, [], flags: 16, options: options, ack: 1001, window: 60000))!
    XCTAssertTrue(c.input(segment, at: 5) { _ in true })
    let events = c.drainMultipathControl()
    XCTAssertEqual(events.count, 1)
    XCTAssertEqual(events[0].subtype, 3)
    XCTAssertNotNil(MpAddAddr.decode(events[0].body[...]))
    XCTAssertTrue(c.drainMultipathControl().isEmpty)
  }

  func testPrioAndFastCloseSurface() {
    guard var c = openExternal() else { return XCTFail("no connection") }
    let prio = MpPrio(backup: true).encode()
    var options: [UInt8] = []
    for body in [prio, MpRemoveAddr(addressIds: [4, 5])!.encode()] {
      options += [30, UInt8(2 + body.count)] + body
    }
    while options.count % 4 != 0 { options.append(1) }
    let segment = tcpSegment(wire(71, [], flags: 16, options: options, ack: 1001, window: 60000))!
    XCTAssertTrue(c.input(segment, at: 5) { _ in true })
    let events = c.drainMultipathControl()
    XCTAssertEqual(events.count, 2)
    XCTAssertEqual(events[0].subtype, 5)
    XCTAssertEqual(events[1].subtype, 4)
    XCTAssertEqual(MpRemoveAddr.decode(events[1].body[...])?.addressIds, [4, 5])
  }

  func testInboundNonLinearMappingSurfaces() {
    guard var c = openExternal() else { return XCTFail("no connection") }
    // peer schedules nonlinearly: subflow seq 71 carries connection
    // position idsn+500 — session mode must surface it, not reject it
    let serverIdsn = mptcpIdsn(serverKey, sha256: TarwinNet.sha256) &+ 1
    let dss = DssOption(
      dataAck: nil, dataSequence: serverIdsn &+ 500, subflowSequence: 1,
      dataLevelLength: 50, checksum: nil, dataFin: false)
    let body = dss.encode(ack64: false, dsn64: false)
    var options: [UInt8] = [30, UInt8(2 + body.count)] + body
    while options.count % 4 != 0 { options.append(1) }
    let segment = tcpSegment(
      wire(71, [UInt8](repeating: 9, count: 50), flags: 16, options: options, ack: 1001, window: 60000))!
    XCTAssertTrue(c.input(segment, at: 5) { _ in true })
    let events = c.drainMultipathInbound()
    XCTAssertEqual(events.count, 1)
    XCTAssertEqual(events[0].ssn, 1)
    XCTAssertEqual(events[0].length, 50)
    // low-32 wire value expands against the acknowledgment reference
    XCTAssertEqual(events[0].dsn, serverIdsn &+ 500)
    XCTAssertTrue(c.drainMultipathInbound().isEmpty)
  }

  func testDataAckOverrideReachesWire() {
    guard var c = openExternal() else { return XCTFail("no connection") }
    let serverIdsn = mptcpIdsn(serverKey, sha256: TarwinNet.sha256) &+ 1
    c.overrideDataAck(serverIdsn &+ 750)
    var emitted: TcpSegment?
    _ = c.write([UInt8](repeating: 1, count: 10)[...], at: 3) {
      emitted = tcpSegment($0)
      return true
    }
    // note: write without assignment — external mode emits no mapping,
    // but the data ack rides regardless
    guard let emitted,
      let mp = emitted.options.multipath.first(where: { $0.subtype == 2 }),
      let dss = DssOption.decode(mp.body, checksumNegotiated: false)
    else { return XCTFail("no dss") }
    XCTAssertEqual(dss.dataAck, serverIdsn &+ 750)
  }

  func testLinearModeSurfacesNoEvents() {
    // ordinary first-subflow connection: linear plane, no event surface
    let synAckBody = MpCapable(
      version: 1, flags: MpCapable.flagHmacSha256, senderKey: serverKey, receiverKey: nil,
      dataLevelLength: nil
    ).encode(role: .synAck, checksum: false)
    var options: [UInt8] = [2, 4, 5, 0xb4, 30, UInt8(2 + synAckBody.count)] + synAckBody
    while options.count % 4 != 0 { options.append(1) }
    let synAckBytes = wire(70, [], flags: 18, options: options, ack: 1001, window: 60000)
    guard let synAck = tcpSegment(synAckBytes),
      let path = TcpPath(
        local: synAck.destination, remote: synAck.source, localPort: synAck.destinationPort,
        remotePort: synAck.sourcePort, mtu: 1500),
      var c = TcpConnection(
        path: path, initialSequence: 1000, receiveBytes: 65536, retries: 3,
        multipathKey: clientKey)
    else { return XCTFail() }
    XCTAssertTrue(c.connect(at: 0) { _ in true })
    XCTAssertTrue(c.input(synAck, at: 1) { _ in true })
    let serverIdsn = mptcpIdsn(serverKey, sha256: TarwinNet.sha256) &+ 1
    let dss = DssOption(
      dataAck: nil, dataSequence: serverIdsn, subflowSequence: 1,
      dataLevelLength: 50, checksum: nil, dataFin: false)
    let body = dss.encode(ack64: false, dsn64: false)
    var optBytes: [UInt8] = [30, UInt8(2 + body.count)] + body
    while optBytes.count % 4 != 0 { optBytes.append(1) }
    let segment = tcpSegment(
      wire(71, [UInt8](repeating: 9, count: 50), flags: 16, options: optBytes, ack: 1001, window: 60000))!
    XCTAssertTrue(c.input(segment, at: 5) { _ in true })
    XCTAssertTrue(c.drainMultipathInbound().isEmpty)
    XCTAssertEqual(c.multipathDataAckSent, serverIdsn &+ 50)
  }

  func testDataAckFreesSchedulerBuffer() {
    var scheduler = MpScheduler(idsn: clientIdsn)
    scheduler.addSubflow(1, mss: 1000)
    scheduler.addSubflow(2, mss: 1000)
    XCTAssertTrue(scheduler.write([UInt8](repeating: 7, count: 100)[...]))
    guard let (mapping, _) = scheduler.assignment(subflow: 1, limit: 100) else { return XCTFail() }
    XCTAssertEqual(scheduler.bufferedBytes, 100)
    scheduler.chunkAcknowledged(dsn: mapping.dsn, subflow: 1)
    XCTAssertEqual(scheduler.bufferedBytes, 100)
    XCTAssertTrue(scheduler.dataAck(clientIdsn &+ 100))
    XCTAssertEqual(scheduler.bufferedBytes, 0)
    XCTAssertNil(scheduler.unacknowledgedTip)
  }

  func testFailedSubflowReturnsDataSchedulable() {
    var scheduler = MpScheduler(idsn: clientIdsn)
    scheduler.addSubflow(1, mss: 1000)
    scheduler.addSubflow(2, mss: 1000)
    XCTAssertTrue(scheduler.write([UInt8](repeating: 7, count: 200)[...]))
    guard let first = scheduler.assignment(subflow: 1, limit: 100) else { return XCTFail() }
    XCTAssertEqual(first.mapping.dsn, clientIdsn)
    _ = scheduler.assignment(subflow: 2, limit: 100)
    scheduler.subflowFailed(1)
    guard let again = scheduler.assignment(subflow: 2, limit: 100) else { return XCTFail() }
    XCTAssertEqual(again.mapping.dsn, clientIdsn)
  }
}
