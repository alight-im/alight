import TarwinNetIPv6
import XCTest

@testable import TarwinNet

final class TcpListenerTests: XCTestCase {
  let local: [UInt8] = [192, 0, 2, 2], peer: [UInt8] = [192, 0, 2, 1]
  func testAdmissionQuotaRetryAndDrain() {
    let port: UInt16 = 711
    guard
      case nil = TcpListener(
        serverEntitled: false, local: local, port: port, interface: 7, epoch: 9, backlog: 1,
        receiveBytes: 64)
    else { return XCTFail() }
    var l = TcpListener(
      serverEntitled: true, local: local, port: port, interface: 7, epoch: 9, backlog: 1,
      receiveBytes: 64)!
    var allocations = 0
    var transmissions = 0
    var canSend = false
    func inject(
      _ remote: UInt16, _ time: UInt64, epoch: UInt64 = 9, allowed: Bool = true, seq: UInt32 = 10,
      flags: UInt8 = 2, ack: UInt32 = 0
    ) -> String {
      let out = TcpPath(local: local, remote: peer, localPort: port, remotePort: remote, mtu: 1500)!
      let back = TcpPath(
        local: peer, remote: local, localPort: remote, remotePort: port, mtu: 1500)!
      let packet = tcpSegment(back.encode(seq, ack, flags, 4, [], []))!
      switch l.input(
        packet, path: out, interface: 7, epoch: epoch, at: time, permit: { _ in allowed },
        initial: {
          allocations += 1
          return (77, nil)
        }, canPromote: { true },
        emit: { _, _ in
          transmissions += 1
          return canSend
        })
      {
      case .ignored: return "ignored"
      case .pending: return "pending"
      case .full: return "full"
      case .established: return "established"
      }
    }
    XCTAssertEqual(inject(30, 1, epoch: 8), "ignored")
    XCTAssertEqual(inject(30, 1, allowed: false), "ignored")
    XCTAssertEqual(allocations, 0)
    XCTAssertEqual(inject(30, 1), "pending")
    XCTAssertEqual(inject(30, 2, seq: 11, flags: 16, ack: 78), "ignored")
    XCTAssertEqual(inject(31, 2), "full")
    canSend = true
    var echoed: [UInt32] = []
    func retry(_ now: UInt64) {
      l.pump(at: now) { _, b in
        echoed.append(tcpSegment(b)!.sequence)
        return true
      }
    }
    retry(3)
    retry(3)
    XCTAssertEqual(inject(30, 4), "pending")
    XCTAssertEqual(inject(30, 4, seq: 7, flags: 4), "ignored")
    retry(1_000_000_003)
    retry(2_000_000_003)
    retry(3_000_000_003)
    XCTAssertEqual(echoed, [77, 77, 77])
    XCTAssertEqual(transmissions, 1)
    XCTAssertEqual(allocations, 1)
    XCTAssertEqual(inject(30, 3_000_000_004, seq: 11, flags: 20, ack: 79), "ignored")
    XCTAssertEqual(l.pending, 1)
    XCTAssertEqual(inject(30, 3_000_000_005, seq: 11, flags: 20, ack: 78), "ignored")
    XCTAssertEqual(l.pending, 0)
    XCTAssertEqual(inject(31, 4_000_000_000), "pending")
    retry(64_000_000_000)
    XCTAssertEqual(l.pending, 0)
    l.close()
    XCTAssertEqual(inject(32, 65_000_000_000), "ignored")
  }
  func testNextDeadlineTracksRetryAndExpiry() {
    let port: UInt16 = 712
    var l = TcpListener(
      serverEntitled: true, local: local, port: port, interface: 7, epoch: 9, backlog: 2,
      receiveBytes: 64)!
    // Idle: no work owed.
    XCTAssertNil(l.nextDeadline)
    func inject(_ remote: UInt16, _ time: UInt64) {
      let out = TcpPath(local: local, remote: peer, localPort: port, remotePort: remote, mtu: 1500)!
      let back = TcpPath(
        local: peer, remote: local, localPort: remote, remotePort: port, mtu: 1500)!
      let packet = tcpSegment(back.encode(10, 0, 2, 4, [], []))!
      _ = l.input(
        packet, path: out, interface: 7, epoch: 9, at: time, permit: { _ in true },
        initial: { (77, nil) }, canPromote: { true }, emit: { _, _ in true })
    }
    inject(30, 1_000)
    // Admitted at t=1000: first retry one second out, expiry sixty — the
    // retry is the deadline.
    XCTAssertEqual(l.nextDeadline, 1_000 + 1_000_000_000)
    // After the retry fires the backoff doubles: pump at the deadline re-arms.
    l.pump(at: 1_000 + 1_000_000_000) { _, _ in true }
    XCTAssertEqual(l.nextDeadline, 1_000 + 3_000_000_000)
    // Expiry outlasts retries: once the entry is gone the listener is idle.
    l.pump(at: 1_000 + 60_000_000_000) { _, _ in true }
    XCTAssertNil(l.nextDeadline)
    // Closed listeners never owe work.
    inject(31, 61_000_000_000)
    XCTAssertNotNil(l.nextDeadline)
    l.close()
    XCTAssertNil(l.nextDeadline)
  }

  func testPromotionFactoryRefusalLeavesHandshakeRetryable() {
    let port: UInt16 = 713
    let storage = TcpListener.storageWords(backlog: 1)!
    let halfOpenStorage = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: storage.halfOpen)
    let joinResetStorage = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: storage.joinReset)
    var l = TcpListener(
      serverEntitled: true, local: NetAddress(local)!, port: port, interface: 7, epoch: 9,
      backlog: 1, receiveBytes: 64,
      halfOpenStorage: halfOpenStorage, halfOpenKey: (1, 2),
      joinResetStorage: joinResetStorage, joinResetKey: (3, 4), ownsStorage: true)!
    let out = TcpPath(local: local, remote: peer, localPort: port, remotePort: 30, mtu: 1500)!
    let back = TcpPath(local: peer, remote: local, localPort: 30, remotePort: port, mtu: 1500)!
    func feed(_ packet: TcpSegment, promotionMemory: Bool) -> TcpListenInput {
      var result: TcpListenInput?
      packet.withArrival { arrival in
        result = l.inputPromoting(
          arrival, path: out, interface: 7, epoch: 9, at: 1, permit: { _ in true },
          initial: { (77, nil) }, canPromote: { true }, emit: { _, _ in true },
          makeConnection: {
            path, localNext, peer, payload, capacity, timestampOffset, now, control,
            multipathResponder, multipathJoinResponder, earlySynReceived in
            guard promotionMemory else { return nil }
            return TcpConnection(
              accepted: path, localNext: localNext, peer: peer, payload: payload,
              capacity: capacity, timestampOffset: timestampOffset, now: now, control: control,
              multipathResponder: multipathResponder,
              multipathJoinResponder: multipathJoinResponder,
              earlySynReceived: earlySynReceived)
          })
      }
      return result.take()!
    }
    let syn = tcpSegment(back.encode(10, 0, 2, 4, [], []))!
    let third = tcpSegment(back.encode(11, 78, 16, 4, [], []))!
    guard case .pending = feed(syn, promotionMemory: false) else { return XCTFail() }
    guard case .ignored = feed(third, promotionMemory: false) else { return XCTFail() }
    XCTAssertEqual(l.pending, 1)
    guard case .established = feed(third, promotionMemory: true) else { return XCTFail() }
    XCTAssertEqual(l.pending, 0)
  }

  func testFastOpenPromotionRefusalEmitsNoSynAck() {
    let port: UInt16 = 0x8144
    let key = (1...32).map(UInt8.init)
    let authority = TcpFastOpenCookieAuthority(lifetime: 1_000) { (key, nil) }!
    let cookie = authority.issue(client: peer, at: 0)!
    var l = TcpListener(
      serverEntitled: true, local: local, port: port, interface: 7, epoch: 9, backlog: 1,
      receiveBytes: 64, fastOpen: authority)!
    let out = TcpPath(local: local, remote: peer, localPort: port, remotePort: 80, mtu: 1500)!
    var transmissions = 0
    func feed(_ packet: TcpSegment, promotionMemory: Bool) -> TcpListenInput {
      var result: TcpListenInput?
      packet.withArrival { arrival in
        result = l.inputPromoting(
          arrival, path: out, interface: 7, epoch: 9, at: 1, permit: { _ in true },
          initial: { (77, nil) }, canPromote: { true },
          emit: { _, _ in
            transmissions += 1
            return true
          },
          makeConnection: {
            path, localNext, peer, payload, capacity, timestampOffset, now, control,
            multipathResponder, multipathJoinResponder, earlySynReceived in
            guard promotionMemory else { return nil }
            return TcpConnection(
              accepted: path, localNext: localNext, peer: peer, payload: payload,
              capacity: capacity, timestampOffset: timestampOffset, now: now, control: control,
              multipathResponder: multipathResponder,
              multipathJoinResponder: multipathJoinResponder,
              earlySynReceived: earlySynReceived)
          })
      }
      return result.take()!
    }
    let syn = tcpSegment(
      wire(10, [1, 2, 3], flags: 2, options: [34, 18] + cookie + [0, 0], ack: 0))!
    guard case .ignored = feed(syn, promotionMemory: false) else { return XCTFail() }
    XCTAssertEqual(transmissions, 0)
    XCTAssertEqual(l.pending, 0)
    guard case .established(let c) = feed(syn, promotionMemory: true) else { return XCTFail() }
    XCTAssertEqual(transmissions, 1)
    XCTAssertEqual(c.readable, 3)
  }

  func testThirdAckPromotionDataAndFinAfterPaws() {
    for v6 in [false, true] {
      let opts: [UInt8] = [2, 4, 0x04, 0x00, 4, 2, 3, 3, 3, 1, 8, 10, 0, 0, 0, 7, 0, 0, 0, 0]
      let syn = tcpSegment(wire(.max, [], flags: 2, options: opts, v6: v6))!
      let r = TcpPath(
        local: syn.destination, remote: syn.source, localPort: syn.destinationPort,
        remotePort: syn.sourcePort, mtu: 1500)!
      var l = TcpListener(
        serverEntitled: true, local: r.local, port: r.localPort, interface: 5, epoch: 1, backlog: 2,
        receiveBytes: 131070)!
      var last: TcpSegment?
      var room = true
      func feed(_ p: TcpSegment) -> TcpListenInput {
        l.input(
          p, path: r, interface: 5, epoch: 1, at: 0, permit: { _ in true }, initial: { (.max, 55) },
          canPromote: { room },
          emit: { _, b in
            last = tcpSegment(b)
            return true
          })
      }
      guard case .pending = feed(syn) else { return XCTFail() }
      XCTAssertEqual(last?.flags, 18)
      XCTAssertEqual(last?.options.timestampEcho, 7)
      XCTAssertEqual(last?.options.scale, 1)
      XCTAssertEqual(last?.window, 65535)
      func third(_ ts: UInt8, _ ack: UInt32 = 0, _ seq: UInt32 = 0) -> TcpSegment {
        tcpSegment(
          wire(
            seq, [0, 255], flags: 17, options: [1, 1, 8, 10, 0, 0, 0, ts, 0, 0, 0, 55],
            v6: v6, ack: ack, window: 2))!
      }
      guard case .ignored = feed(third(8, 1)), case .ignored = feed(third(6)),
        case .ignored = feed(third(8, 0, 1))
      else { return XCTFail() }
      room = false
      guard case .full = feed(third(8)) else { return XCTFail() }
      XCTAssertEqual(l.pending, 1)
      room = true
      guard case .established(var c) = feed(third(8)) else { return XCTFail() }
      XCTAssertEqual(l.pending, 0)
      XCTAssertEqual(c.state, .closeWait)
      XCTAssertEqual(c.read(upTo: 9) { Array($0) == [0, 255] }, 2)
      XCTAssertTrue(c.endOfInput)
      // The sixteen-byte usable window is below both the peer MSS and half
      // the maximum window this scaling handshake showed. Sender SWS first
      // refuses the exact write as retryable backpressure; the RFC 9293
      // override makes the same offer admissible by the end of its conforming
      // one-second range.
      XCTAssertEqual(
        c.write(Array(repeating: 17, count: 32)[...], at: 1) { b in
          last = tcpSegment(b)
          return true
        }, 0)
      XCTAssertEqual(
        c.write(Array(repeating: 17, count: 32)[...], at: 1_000_000_001) { b in
          last = tcpSegment(b)
          return true
        }, 16)
      XCTAssertEqual(last?.options.timestampEcho, 8)
      XCTAssertEqual(last?.ack, 3)
    }
  }
}
