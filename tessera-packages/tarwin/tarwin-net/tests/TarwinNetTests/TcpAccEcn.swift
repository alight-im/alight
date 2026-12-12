import TarwinNetIPv6
import XCTest

@testable import TarwinNet

final class TcpAccEcnTests: XCTestCase {
  /// Prague connection whose handshake completed AccECN negotiation: the
  /// SYN/ACK carried (AE,CWR,ECE) = (0,1,0), the Not-ECT reflection.
  private func pragueOpened(
    synAckEcn: UInt8 = 0, synAckAce: UInt8 = 0b010, extraSynAckOptions: [UInt8] = []
  ) -> TcpConnection {
    let ae = synAckAce & 4 != 0
    var flags: UInt8 = 18
    if synAckAce & 2 != 0 { flags |= 0x80 }
    if synAckAce & 1 != 0 { flags |= 0x40 }
    let syn = tcpSegment(
      wire(70, [], flags: flags, options: [2, 4, 5, 0xb4] + extraSynAckOptions, ack: 1001, window: 60000,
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
      c.write([UInt8](repeating: 7, count: 1436)[...], at: 2_000_000, emit: emitCounting), 1436)
    XCTAssertEqual(
      c.write([UInt8](repeating: 7, count: 1448)[...], at: 3_000_000, emit: emitCounting), 1448)

    func ack(_ echo: UInt32, ace: UInt8) -> TcpSegment {
      let flags: UInt8 = 16 | (ace & 2 != 0 ? 0x80 : 0) | (ace & 1 != 0 ? 0x40 : 0)
      return tcpSegment(
        wire(
          71, [], flags: flags, options: tcpTimestamp(200, echo: echo), ack: 1001 + 1436,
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
    // Congestion-law growth is under test, not Nagle admission inhibition.
    c.corkSmallWrites = false
    _ = c.pump(at: 2) { _ in true }
    // Grow the window with clean acknowledgments first.
    var sent = 0
    func emitCounting(_ b: [UInt8]) -> Bool { sent += 1; return true }
    var buffered = 0
    while true {
      let n = c.write([UInt8](repeating: 7, count: 1460)[...], at: 3, emit: emitCounting)
      guard n > 0 else { break }
      buffered += n
    }
    XCTAssertEqual(buffered, 2920)
    // Acknowledge the first segment with ACE reporting one CE mark:
    // sender s.cep 5, ACE 6 → delta 1 → first CE initializes alpha to 1.
    let ace: UInt8 = 6
    let flags: UInt8 = 16 | (ace & 2 != 0 ? 0x80 : 0) | (ace & 1 != 0 ? 0x40 : 0)
    XCTAssertTrue(
      c.input(
        tcpSegment(
          wire(71, [], flags: flags, ack: 1001 + 1448, window: 60000, ae: ace & 4 != 0))!,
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
  func testSynAckAndFeedbackAcksCarryAccEcnByteCounters() {
    var l = makeListener(.prague)
    let (out, syn) = listenerSyn(flags: 2 | 0xc0)
    var emitted: [[UInt8]] = []
    _ = l.input(
      syn, path: out, interface: 7, epoch: 9, at: 0, permit: { _ in true },
      initial: { (1000, nil) }, canPromote: { true },
      emit: { _, b in emitted.append(b); return true })
    let synAck = tcpSegment(emitted[0])!
    // RFC 9768 §3.2.3.2.1 path-traversal probe: initial counters are
    // EE0B=1, ECEB=0, EE1B=1 in order-0 wire order.
    XCTAssertEqual(synAck.options.accEcn, AccEcnOption(order: 0, e0b: 1, ceb: 0, e1b: 1))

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
      XCTAssertTrue(
        c.input(
          tcpSegment(back.encode(71, 1001, 16, 4096, [], [9, 9, 9], ae: true, mark: .ce))!,
          at: 2) { _ in true })
      var out2: [[UInt8]] = []
      XCTAssertTrue(c.pump(at: 3) { b in out2.append(b); return true })
      let reply = tcpSegment(out2.last!)!
      XCTAssertEqual(reply.options.accEcn?.ceb, 3)
      XCTAssertEqual(reply.options.accEcn?.e0b, 1)
      XCTAssertEqual(reply.options.accEcn?.e1b, 1)
    default: XCTFail()
    }
  }

  func testAccEcnOptionSuppliesExactCongestedBytesToPrague() {
    func openedWritten(initialOptions: [UInt8] = []) -> TcpConnection {
      var c = pragueOpened(extraSynAckOptions: initialOptions)
      _ = c.pump(at: 2) { _ in true }
      func emitCounting(_ b: [UInt8]) -> Bool { true }
      XCTAssertEqual(
        c.write([UInt8](repeating: 7, count: 1460)[...], at: 3, emit: emitCounting), 1448)
      return c
    }
    func ackWithOption(_ option: [UInt8]?) -> TcpSegment {
      // ACE 5 is no new packet mark. The byte option can still report CE
      // bytes when earlier feedback was lost and is repeated on this ACK.
      let ace: UInt8 = 5
      let flags: UInt8 = 16 | (ace & 2 != 0 ? 0x80 : 0) | (ace & 1 != 0 ? 0x40 : 0)
      let padded: [UInt8] = option.map { $0 + [0] } ?? []  // length 11 -> one zero padding octet
      return tcpSegment(
        wire(71, [], flags: flags, options: padded, ack: 1001 + 1448, window: 60000,
          ae: ace & 4 != 0))!
    }
    var plain = openedWritten()
    XCTAssertTrue(plain.input(ackWithOption(nil), at: 4) { _ in true })
    var exact = openedWritten()
    let option = accEcnOptionBytes(order: 0, e0b: 1, ceb: 100, e1b: 1)
    XCTAssertTrue(exact.input(ackWithOption(option), at: 4) { _ in true })
    // ACE alone reports no new CE packet, but ECEB=100 is exact positive
    // byte feedback and must reach the Prague control law.
    XCTAssertLessThan(exact.congestionBytes, plain.congestionBytes)
  }

  func testFirstDataRepeatsAccEcnPathProbeWithinMtu() {
    var c = pragueOpened()
    var handshake: [[UInt8]] = []
    XCTAssertTrue(c.pump(at: 2) { b in handshake.append(b); return true })
    XCTAssertNotNil(tcpSegment(handshake[0])?.options.accEcn)

    var emitted: [[UInt8]] = []
    XCTAssertEqual(
      c.write([UInt8](repeating: 7, count: 1460)[...], at: 3, emit: { b in
        emitted.append(b)
        return true
      }), 1448)
    guard let first = emitted.compactMap({ tcpSegment($0) }).first(where: { !$0.payload.isEmpty })
    else { return XCTFail("write emitted no data") }
    XCTAssertNotNil(first.options.accEcn)
    // The probe costs one padded 12-byte option slot, so a 1460-byte MSS
    // leaves 1448 payload bytes inside the 1500-byte path MTU.
    XCTAssertEqual(first.payload.count, 1448)
    XCTAssertEqual(emitted[0].count, 1500)
  }

  func testFirstDataProbeRetransmissionOmitsAccEcnOption() {
    var c = pragueOpened()
    _ = c.pump(at: 2) { _ in true }
    var emitted: [[UInt8]] = []
    XCTAssertEqual(
      c.write([UInt8](repeating: 7, count: 1460)[...], at: 3, emit: { b in
        emitted.append(b)
        return true
      }), 1448)
    XCTAssertNotNil(tcpSegment(emitted[0])?.options.accEcn)
    // Make byte feedback pending before loss recovery. The retransmission
    // still must not carry an AccECN option: RFC 9768 treats loss of the
    // first probe data segment as possible middlebox option blocking.
    XCTAssertTrue(
      c.input(tcpSegment(wire(71, [1], flags: 16, ack: 1001, window: 60000, ecn: 3))!, at: 4) {
        _ in true
      })

    var retransmitted: [[UInt8]] = []
    XCTAssertTrue(c.pump(at: 1_000_000_010) { b in retransmitted.append(b); return true })
    guard let retry = retransmitted.compactMap({ tcpSegment($0) }).first(where: { !$0.payload.isEmpty })
    else { return XCTFail("loss recovery emitted no data retransmission") }
    XCTAssertEqual(retry.sequence, 1001)
    XCTAssertNil(retry.options.accEcn)
  }

  func testZeroedInitialByteCounterDisablesOptionFeedback() {
    func openedWritten(initialOptions: [UInt8] = []) -> TcpConnection {
      var c = pragueOpened(extraSynAckOptions: initialOptions)
      _ = c.pump(at: 2) { _ in true }
      func emitCounting(_ b: [UInt8]) -> Bool { true }
      XCTAssertEqual(
        c.write([UInt8](repeating: 7, count: 1460)[...], at: 3, emit: emitCounting), 1448)
      return c
    }
    func ack(options: [UInt8]) -> TcpSegment {
      let ace: UInt8 = 5
      let flags: UInt8 = 16 | (ace & 2 != 0 ? 0x80 : 0) | (ace & 1 != 0 ? 0x40 : 0)
      return tcpSegment(
        wire(71, [], flags: flags, options: options, ack: 1001 + 1448, window: 60000, ae: true))!
    }
    var plain = openedWritten()
    XCTAssertTrue(plain.input(ack(options: []), at: 4) { _ in true })
    var zeroed = openedWritten(initialOptions: accEcnOptionBytes(order: 0, e0b: 0, ceb: 0, e1b: 1) + [0])
    // EE0B is incorrectly zeroed in the initial option even though ECEB
    // reports bytes. RFC 9768 §3.2.3.2.4 makes the sender ignore the option
    // stream and fall back to conservative ACE-only interpretation.
    let bad = accEcnOptionBytes(order: 0, e0b: 0, ceb: 100, e1b: 1) + [0]
    XCTAssertTrue(zeroed.input(ack(options: bad), at: 4) { _ in true })
    XCTAssertEqual(zeroed.congestionBytes, plain.congestionBytes)
  }

  func testCeBytesWithoutCePacketFeedbackDisablesEcnCapableSending() {
    var c = pragueOpened()
    _ = c.pump(at: 2) { _ in true }
    func emitCounting(_ b: [UInt8]) -> Bool { true }
    XCTAssertEqual(
      c.write([UInt8](repeating: 7, count: 1460)[...], at: 3, emit: emitCounting), 1448)
    let ace: UInt8 = 5  // no CE packet increment
    let flags: UInt8 = 16 | (ace & 2 != 0 ? 0x80 : 0) | (ace & 1 != 0 ? 0x40 : 0)
    let option = accEcnOptionBytes(order: 0, e0b: 1, ceb: 100, e1b: 1) + [0]
    XCTAssertTrue(
      c.input(
        tcpSegment(
          wire(71, [], flags: flags, options: option, ack: 1001 + 1448, window: 60000,
            ae: ace & 4 != 0))!, at: 4) { _ in true })

    var emitted: [[UInt8]] = []
    XCTAssertEqual(
      c.write([9][...], at: 5, emit: { b in emitted.append(b); return true }), 1)
    let segment = tcpSegment(emitted[0])!
    XCTAssertEqual(segment.ecn, .notEct)
  }

}
