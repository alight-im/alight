import XCTest

@testable import TarwinNet

final class TcpAccEcnTests: XCTestCase {
  /// Prague connection whose handshake completed AccECN negotiation: the
  /// SYN/ACK carried (AE,CWR,ECE) = (0,1,0), the Not-ECT reflection.
  private func pragueOpened(synAckEcn: UInt8 = 0, synAckAce: UInt8 = 0b010) -> TcpConnection {
    let ae = synAckAce & 4 != 0
    var flags: UInt8 = 18
    if synAckAce & 2 != 0 { flags |= 0x80 }
    if synAckAce & 1 != 0 { flags |= 0x40 }
    let syn = tcpSegment(
      wire(70, [], flags: flags, options: [2, 4, 5, 0xb4], ack: 1001, window: 60000,
        ae: ae, ecn: synAckEcn))!
    let path = TcpPath(
      local: syn.destination, remote: syn.source, localPort: syn.destinationPort,
      remotePort: syn.sourcePort, mtu: 1500)!
    var c = TcpConnection(
      path: path, initialSequence: 1000, receiveBytes: 4096, retries: 3, control: .prague)!
    XCTAssertTrue(c.connect(at: 0) { _ in true })
    XCTAssertTrue(c.input(syn, at: 1) { _ in true })
    return c
  }

  func testSynRequestsAccEcnOnlyUnderPrague() {
    let path = TcpPath(
      local: [192, 0, 2, 2], remote: [192, 0, 2, 1], localPort: 80, remotePort: 33092, mtu: 1500)!
    for (law, expectEcn) in [(TcpControlLaw.cubic, false), (TcpControlLaw.prague, true)] {
      var c = TcpConnection(path: path, initialSequence: 1000, receiveBytes: 4096, control: law)!
      var emitted: [[UInt8]] = []
      XCTAssertTrue(c.connect(at: 0) { b in emitted.append(b); return true })
      let syn = tcpSegment(emitted[0])!
      XCTAssertEqual(syn.ae, expectEcn)
      XCTAssertEqual(syn.flags & 0xc0, expectEcn ? 0xc0 : 0)
      // SYNs leave Not-ECT regardless.
      XCTAssertEqual(syn.ecn, .notEct)
    }
  }

  func testNegotiationFailureKeepsClassicBehavior() {
    // SYN/ACK with no ECN bits: Table 2 row "Not ECN" — no marking, no ACE.
    var c = pragueOpened(synAckAce: 0)
    var emitted: [[UInt8]] = []
    XCTAssertTrue(c.pump(at: 2) { b in emitted.append(b); return true })
    let ack = tcpSegment(emitted[0])!
    XCTAssertFalse(ack.ae)
    XCTAssertEqual(ack.flags & 0xc0, 0)
    XCTAssertEqual(ack.ecn, .notEct)
  }

  func testHandshakeAckCarriesTable3Encoding() {
    var c = pragueOpened()
    var emitted: [[UInt8]] = []
    XCTAssertTrue(c.pump(at: 2) { b in emitted.append(b); return true })
    XCTAssertEqual(emitted.count, 1)
    let ack = tcpSegment(emitted[0])!
    // Not-ECT on the SYN/ACK encodes as 0b010: AE clear, CWR set, ECE clear.
    XCTAssertFalse(ack.ae)
    XCTAssertEqual(ack.flags & 0xc0, 0x80)
    // After the handshake encoding the counter takes over: r.cep is still
    // its initial 5, so the next pure ACK carries ACE 5 = 0b101.
    XCTAssertTrue(
      c.input(tcpSegment(wire(71, [1, 2, 3], flags: 16, ack: 1001, window: 60000))!, at: 3) {
        _ in true
      })
    var second: [[UInt8]] = []
    XCTAssertTrue(c.pump(at: 4) { b in second.append(b); return true })
    let ack2 = tcpSegment(second.last!)!
    XCTAssertTrue(ack2.ae)
    XCTAssertEqual(ack2.flags & 0xc0, 0x40)  // ACE 0b101: AE + ECE
    XCTAssertEqual(ack2.ecn, .ect1)  // L4S marks everything ECT(1)
  }

  func testCeMarkedInputAdvancesAceCounter() {
    var c = pragueOpened()
    _ = c.pump(at: 2) { _ in true }  // handshake ACK
    // Feed three CE-marked data segments.
    for i in 0..<3 {
      XCTAssertTrue(
        c.input(
          tcpSegment(
            wire(UInt32(71 + i * 3), [1, 2, 3], flags: 16, ack: 1001, window: 60000, ecn: 3))!,
          at: UInt64(3 + i)) { _ in true })
    }
    var emitted: [[UInt8]] = []
    XCTAssertTrue(c.pump(at: 8) { b in emitted.append(b); return true })
    let ack = tcpSegment(emitted.last!)!
    // r.cep 5 + 3 marks = 8 → ACE 0. Zero is a valid counter value.
    let ace = (ack.ae ? 4 : 0) | (ack.flags & 0x80 != 0 ? 2 : 0) | (ack.flags & 0x40 != 0 ? 1 : 0)
    XCTAssertEqual(ace, 0)
  }

  func testFreshTimestampEnablesCeFeedbackOnDuplicateAck() {
    let synAckOptions = [2, 4, 5, 0xb4] + tcpTimestamp(50, echo: 100)
    let syn = tcpSegment(
      wire(70, [], flags: 18, options: synAckOptions, ack: 1001, window: 60000))!
    let path = TcpPath(
      local: syn.destination, remote: syn.source, localPort: syn.destinationPort,
      remotePort: syn.sourcePort, mtu: 1500)!
    var c = TcpConnection(
      path: path, initialSequence: 1000, receiveBytes: 4096, retries: 3,
      timestampOffset: 100, control: .prague)!
    XCTAssertTrue(c.connect(at: 0) { _ in true })
    // No ECN bits on the SYN/ACK would disable AccECN; use the Table 2
    // Not-ECT reflection (CWR alone) with timestamps negotiated.
    let flags: UInt8 = 18 | 0x80
    let stampedSyn = tcpSegment(
      wire(70, [], flags: flags, options: synAckOptions, ack: 1001, window: 60000))!
    XCTAssertTrue(c.input(stampedSyn, at: 1) { _ in true })
    _ = c.pump(at: 2) { _ in true }

    var emitted = 0
    func emitCounting(_ b: [UInt8]) -> Bool { emitted += 1; return true }
    XCTAssertEqual(
      c.write([UInt8](repeating: 7, count: 1448)[...], at: 2_000_000, emit: emitCounting), 1448)
    XCTAssertEqual(
      c.write([UInt8](repeating: 7, count: 1448)[...], at: 3_000_000, emit: emitCounting), 1448)

    func ack(_ echo: UInt32, ace: UInt8) -> TcpSegment {
      let flags: UInt8 = 16 | (ace & 2 != 0 ? 0x80 : 0) | (ace & 1 != 0 ? 0x40 : 0)
      return tcpSegment(
        wire(
          71, [], flags: flags, options: tcpTimestamp(200, echo: echo), ack: 1001 + 1448,
          window: 60000, ae: ace & 4 != 0))!
    }
    XCTAssertTrue(c.input(ack(102, ace: 5), at: 3_000_000) { _ in true })
    let before = c.congestionBytes
    XCTAssertTrue(c.input(ack(102, ace: 6), at: 4_000_000) { _ in true })
    XCTAssertEqual(c.congestionBytes, before)
    XCTAssertTrue(c.input(ack(103, ace: 6), at: 5_000_000) { _ in true })
    XCTAssertLessThan(c.congestionBytes, before)
  }

  func testCeFeedbackShrinksPragueWindow() {
    var c = pragueOpened()
    _ = c.pump(at: 2) { _ in true }
    // Grow the window with clean acknowledgments first.
    var sent = 0
    func emitCounting(_ b: [UInt8]) -> Bool { sent += 1; return true }
    var buffered = 0
    while c.write([UInt8](repeating: 7, count: 1460)[...], at: 3, emit: emitCounting) > 0 {
      buffered += 1460
    }
    XCTAssertEqual(buffered, 2920)
    // Acknowledge the first segment with ACE reporting one CE mark:
    // sender s.cep 5, ACE 6 → delta 1 → first CE initializes alpha to 1.
    let ace: UInt8 = 6
    let flags: UInt8 = 16 | (ace & 2 != 0 ? 0x80 : 0) | (ace & 1 != 0 ? 0x40 : 0)
    XCTAssertTrue(
      c.input(
        tcpSegment(
          wire(71, [], flags: flags, ack: 1001 + 1460, window: 60000, ae: ace & 4 != 0))!,
        at: 10) { _ in true })
    // alpha = 1 on first feedback: reduction cwnd/2 accrues, one segment
    // deducts immediately. Window 2 segs + slow growth − 1 seg deduction.
    let bytes = c.congestionBytes
    XCTAssertLessThan(bytes, 3 * 1460)
  }

  private static let listenLocal: [UInt8] = [192, 0, 2, 2]
  private static let listenPeer: [UInt8] = [192, 0, 2, 1]
  private func listenerSyn(ae: Bool = true, flags: UInt8 = 2) -> (TcpPath, TcpSegment) {
    let back = TcpPath(
      local: Self.listenPeer, remote: Self.listenLocal, localPort: 30, remotePort: 711, mtu: 1500)!
    return (
      TcpPath(local: Self.listenLocal, remote: Self.listenPeer, localPort: 711, remotePort: 30,
        mtu: 1500)!,
      tcpSegment(back.encode(70, 0, flags, 4096, [], [], ae: ae))!
    )
  }
  private func makeListener(_ control: TcpControlLaw) -> TcpListener {
    TcpListener(
      serverEntitled: true, local: Self.listenLocal, port: 711, interface: 7, epoch: 9, backlog: 4,
      receiveBytes: 4096, control: control)!
  }

  func testListenerNegotiatesServerSide() {
    var l = makeListener(.prague)
    let (out, syn) = listenerSyn(flags: 2 | 0xc0)
    var emitted: [[UInt8]] = []
    let result = l.input(
      syn, path: out, interface: 7, epoch: 9, at: 0, permit: { _ in true },
      initial: { (1000, nil) }, canPromote: { true },
      emit: { _, b in emitted.append(b); return true })
    guard case .pending = result else { return XCTFail() }
    XCTAssertEqual(emitted.count, 1)
    let synAck = tcpSegment(emitted[0])!
    // Table 2: a Not-ECT SYN with ACE 0b111 reflects as (AE,CWR,ECE) = (0,1,0).
    XCTAssertFalse(synAck.ae)
    XCTAssertEqual(synAck.flags & 0xc0, 0x80)
  }

  func testListenerWithoutPragueNeverConfirms() {
    var l = makeListener(.cubic)
    let (out, syn) = listenerSyn(flags: 2 | 0xc0)
    var emitted: [[UInt8]] = []
    let result = l.input(
      syn, path: out, interface: 7, epoch: 9, at: 0, permit: { _ in true },
      initial: { (1000, nil) }, canPromote: { true },
      emit: { _, b in emitted.append(b); return true })
    guard case .pending = result else { return XCTFail() }
    XCTAssertEqual(emitted.count, 1)
    let synAck = tcpSegment(emitted[0])!
    XCTAssertFalse(synAck.ae)
    XCTAssertEqual(synAck.flags & 0xc0, 0)
  }

  func testPromotedConnectionKeepsAccurateEcn() {
    var l = makeListener(.prague)
    let (out, syn) = listenerSyn(flags: 2 | 0xc0)
    var emitted: [[UInt8]] = []
    _ = l.input(
      syn, path: out, interface: 7, epoch: 9, at: 0, permit: { _ in true },
      initial: { (1000, nil) }, canPromote: { true },
      emit: { _, b in emitted.append(b); return true })
    // The third ACK completes the handshake: ack 1001, seq 71.
    let back = TcpPath(
      local: out.remote, remote: out.local, localPort: out.remotePort,
      remotePort: out.localPort, mtu: 1500)!
    let ack = tcpSegment(back.encode(71, 1001, 16, 4096, [], [], ae: true))!
    switch l.input(
      ack, path: out, interface: 7, epoch: 9, at: 1, permit: { _ in true },
      initial: { (1000, nil) }, canPromote: { true },
      emit: { _, b in emitted.append(b); return true })
    {
    case .established(var c):
      // A CE-marked data segment must move the ACE counter on the reply.
      XCTAssertTrue(
        c.input(
          tcpSegment(back.encode(71, 1001, 16, 4096, [], [9, 9], ae: true, mark: .ce))!, at: 2) {
            _ in true
          })
      var out2: [[UInt8]] = []
      XCTAssertTrue(c.pump(at: 3) { b in out2.append(b); return true })
      let reply = tcpSegment(out2.last!)!
      // r.cep 5 + 1 = 6 → ACE 0b110: AE + CWR.
      XCTAssertTrue(reply.ae)
      XCTAssertEqual(reply.flags & 0xc0, 0x80)
      XCTAssertEqual(reply.ecn, .ect1)
    default: XCTFail()
    }
  }

  func testHandshakeAceConsumedOnPromotion() {
    // Regression: the handshake inference must fire on the completing ACK
    // even though it never advances una — otherwise the flag survives and
    // the first data ACK is misdecoded as a Table 4 reflection.
    var l = makeListener(.prague)
    let (out, syn) = listenerSyn(flags: 2 | 0xc0)
    var emitted: [[UInt8]] = []
    _ = l.input(
      syn, path: out, interface: 7, epoch: 9, at: 0, permit: { _ in true },
      initial: { (1000, nil) }, canPromote: { true },
      emit: { _, b in emitted.append(b); return true })
    let back = TcpPath(
      local: out.remote, remote: out.local, localPort: out.remotePort,
      remotePort: out.localPort, mtu: 1500)!
    // A pure completing ACK; the encoding bits are irrelevant to what is
    // being tested — consumption of the inference state.
    let ack = tcpSegment(back.encode(71, 1001, 16, 4096, [], [], ae: true))!
    switch l.input(
      ack, path: out, interface: 7, epoch: 9, at: 1, permit: { _ in true },
      initial: { (1000, nil) }, canPromote: { true },
      emit: { _, b in emitted.append(b); return true })
    {
    case .established(let c):
      XCTAssertFalse(c.expectHandshakeAce)
    default: XCTFail()
    }
  }
}
