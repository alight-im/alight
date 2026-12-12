import TarwinNetIPv6
import XCTest

@testable import TarwinNet

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// A listener's backlog is what a SYN flood fills. A handshake's segments
/// must find their own half-open entry, and the listener its next deadline,
/// without reading the rest of the backlog.
final class TcpListenerScaleTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }
  private let local: [UInt8] = [192, 0, 2, 2]
  private let port: UInt16 = 443

  private func peer(_ index: Int) -> [UInt8] { [198, 51, UInt8(index >> 8), UInt8(index & 0xff)] }
  private func listener(backlog: Int, multipath: Bool = false) -> TcpListener {
    var key: UInt64 = 0x1234_5678_9abc_def0
    return TcpListener(
      serverEntitled: true, local: local, port: port, interface: 7, epoch: 9, backlog: backlog,
      receiveBytes: 4096,
      multipathKeys: multipath
        ? {
          key = key &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
          return key
        } : nil)!
  }
  /// One segment from peer `index`; returns the outcome's name and what the
  /// listener sent in answer.
  private func offer(
    _ l: inout TcpListener, _ index: Int, at now: UInt64, sequence: UInt32 = 10, flags: UInt8 = 2,
    ack: UInt32 = 0, canSend: Bool = true
  ) -> (String, [[UInt8]]) {
    let out = TcpPath(local: local, remote: peer(index), localPort: port, remotePort: 4000, mtu: 1500)!
    let back = TcpPath(local: peer(index), remote: local, localPort: 4000, remotePort: port, mtu: 1500)!
    let segment = tcpSegment(back.encode(sequence, ack, flags, 4, [], []))!
    var sent: [[UInt8]] = []
    let result = l.input(
      segment, path: out, interface: 7, epoch: 9, at: now, permit: { _ in true },
      initial: { (UInt32(1000 + index), nil) }, canPromote: { true },
      emit: { _, bytes in
        sent.append(bytes)
        return canSend
      })
    switch consume result {
    case .ignored: return ("ignored", sent)
    case .pending: return ("pending", sent)
    case .full: return ("full", sent)
    case .established: return ("established", sent)
    }
  }

  func testEveryHalfOpenKeepsItsOwnRetryExpiryAndCompletion() {
    var l = listener(backlog: 64)
    let second: UInt64 = 1_000_000_000
    // Peers arrive a millisecond apart; the transmit path takes only the
    // even ones' first SYN/ACK.
    for index in 0..<64 {
      let (result, sent) = offer(&l, index, at: UInt64(index) * 1_000_000, canSend: index % 2 == 0)
      XCTAssertEqual(result, "pending")
      XCTAssertEqual(sent.count, 1)
    }
    XCTAssertEqual(offer(&l, 99, at: 64_000_000).0, "full")
    XCTAssertEqual(l.pending, 64)
    // Unsent SYN/ACKs are due at once; the others a timeout after they left.
    XCTAssertEqual(l.nextDeadline, 1_000_000)
    var retried: [UInt32] = []
    l.pump(at: 100_000_000) { _, bytes in
      retried.append(tcpSegment(bytes)!.sequence)
      return true
    }
    XCTAssertEqual(retried, (0..<64).filter { $0 % 2 == 1 }.map { UInt32(1000 + $0) })
    XCTAssertEqual(l.nextDeadline, second)
    // At 1.031 s the even peers up to 31 have waited their timeout.
    retried = []
    l.pump(at: second + 31_000_000) { _, bytes in
      retried.append(tcpSegment(bytes)!.sequence)
      return true
    }
    XCTAssertEqual(retried, (0...31).filter { $0 % 2 == 0 }.map { UInt32(1000 + $0) })
    // A handshake completes from the middle of the backlog, and a reset
    // retires another; each frees exactly one place.
    XCTAssertEqual(offer(&l, 20, at: second + 32_000_000, sequence: 11, flags: 16, ack: 1021).0, "established")
    XCTAssertEqual(offer(&l, 41, at: second + 32_000_000, sequence: 11, flags: 4).0, "ignored")
    XCTAssertEqual(l.pending, 62)
    XCTAssertEqual(offer(&l, 100, at: second + 33_000_000).0, "pending")
    XCTAssertEqual(offer(&l, 101, at: second + 33_000_000).0, "pending")
    XCTAssertEqual(offer(&l, 102, at: second + 33_000_000).0, "full")
    // The first sixty-four expire a minute after each arrived, oldest first;
    // the two admitted later stay.
    XCTAssertEqual(offer(&l, 5, at: 60 * second + 4_000_000, sequence: 11, flags: 16, ack: 1006).0, "established")
    // Peers 0 to 4 expired, and peer 5 has just completed.
    XCTAssertEqual(l.pending, 64 - 6)
    XCTAssertEqual(offer(&l, 3, at: 60 * second + 4_000_000, sequence: 11, flags: 16, ack: 1004).0, "ignored")
    l.pump(at: 60 * second + 64_000_000) { _, _ in true }
    XCTAssertEqual(l.pending, 2)
    XCTAssertEqual(offer(&l, 100, at: 60 * second + 65_000_000, sequence: 11, flags: 16, ack: 1101).0, "established")
  }

  func testHalfOpenTokensAreReservedAndReleasedOnce() {
    var l = listener(backlog: 8, multipath: true)
    var changes: [(token: UInt32, delta: Int)] = []
    func capable(_ index: Int, at now: UInt64) -> String {
      let out = TcpPath(local: local, remote: peer(index), localPort: port, remotePort: 4000, mtu: 1500)!
      let back = TcpPath(local: peer(index), remote: local, localPort: 4000, remotePort: port, mtu: 1500)!
      let body = MpCapable(
        version: 1, flags: MpCapable.flagHmacSha256, senderKey: nil, receiverKey: nil,
        dataLevelLength: nil
      ).encode(role: .syn, checksum: false)
      let segment = tcpSegment(back.encode(10, 0, 2, 4, [30, UInt8(2 + body.count)] + body, []))!
      let result = l.input(
        segment, path: out, interface: 7, epoch: 9, at: now, permit: { _ in true },
        initial: { (77, nil) }, canPromote: { true }, emit: { _, _ in true },
        multipathTokenChange: { changes.append((token: $0, delta: $1)) })
      switch consume result {
      case .pending: return "pending"
      default: return "other"
      }
    }
    /// The changes reported since the last call.
    func drain() -> [(token: UInt32, delta: Int)] {
      defer { changes.removeAll() }
      return changes
    }
    for index in 0..<8 { XCTAssertEqual(capable(index, at: 1), "pending") }
    let reserved = drain()
    XCTAssertEqual(reserved.count, 8)
    XCTAssertTrue(reserved.allSatisfy { $0.delta == 1 })
    XCTAssertEqual(l.multipathTokens(), Set(reserved.map(\.token)))
    for event in reserved { XCTAssertTrue(l.hasMultipathToken(event.token)) }
    // A reset retires one; expiry retires the rest but for the one closing
    // the listener retires.
    let back = TcpPath(local: peer(3), remote: local, localPort: 4000, remotePort: port, mtu: 1500)!
    let out = TcpPath(local: local, remote: peer(3), localPort: port, remotePort: 4000, mtu: 1500)!
    let result = l.input(
      tcpSegment(back.encode(11, 0, 4, 4, [], []))!, path: out, interface: 7, epoch: 9, at: 2,
      permit: { _ in true }, initial: { (77, nil) }, canPromote: { true }, emit: { _, _ in true },
      multipathTokenChange: { changes.append((token: $0, delta: $1)) })
    _ = consume result
    let reset = drain()
    XCTAssertEqual(reset.count, 1)
    XCTAssertEqual(reset.first?.delta, -1)
    XCTAssertFalse(l.hasMultipathToken(reset[0].token))
    // A handshake admitted later outlives the others' expiry.
    XCTAssertEqual(capable(9, at: 30_000_000_000), "pending")
    let late = drain()
    XCTAssertEqual(late.count, 1)
    l.pump(at: 61_000_000_000, emit: { _, _ in true }) { changes.append((token: $0, delta: $1)) }
    let expired = drain()
    XCTAssertEqual(Set(expired.map(\.token)).union([reset[0].token]), Set(reserved.map(\.token)))
    XCTAssertTrue(expired.allSatisfy { $0.delta == -1 })
    XCTAssertEqual(l.multipathTokens(), Set(late.map(\.token)))
    l.close { changes.append((token: $0, delta: $1)) }
    let closed = drain()
    XCTAssertEqual(closed.map(\.token), late.map(\.token))
    XCTAssertEqual(closed.map(\.delta), [-1])
    XCTAssertTrue(l.multipathTokens().isEmpty)
  }

  /// The cost of one peer's handshake segments (a retransmitted SYN, then
  /// the deadline question the pump asks after every input) with the
  /// backlog holding `filled` other handshakes.
  private func segmentCost(filled: Int) -> Double {
    var l = listener(backlog: 1024)
    for index in 0..<filled { _ = offer(&l, index + 1, at: 1) }
    _ = offer(&l, 0, at: 1)
    let out = TcpPath(local: local, remote: peer(0), localPort: port, remotePort: 4000, mtu: 1500)!
    let back = TcpPath(local: peer(0), remote: local, localPort: 4000, remotePort: port, mtu: 1500)!
    let segment = tcpSegment(back.encode(10, 0, 2, 4, [], []))!
    let rounds = 20_000
    var failures = 0
    var deadlines: UInt64 = 0
    let start = Self.nanoseconds()
    for _ in 0..<rounds {
      let result = l.input(
        segment, path: out, interface: 7, epoch: 9, at: 2, permit: { _ in true },
        initial: { (1, nil) }, canPromote: { true }, emit: { _, _ in true })
      if case .pending = consume result {} else { failures += 1 }
      deadlines &+= l.nextDeadline ?? 0
    }
    let elapsed = Self.nanoseconds() - start
    XCTAssertEqual(failures, 0)
    XCTAssertNotEqual(deadlines, 0)
    return Double(elapsed) / Double(rounds)
  }

  func testSegmentCostDoesNotGrowWithTheBacklog() {
    _ = segmentCost(filled: 1)
    let sparse = segmentCost(filled: 1)
    let full = segmentCost(filled: 1023)
    print("listener segment: \(sparse) ns with 1 other half-open, \(full) ns with 1023")
    XCTAssertLessThanOrEqual(
      full, sparse * 3 + 2_000,
      "a handshake segment grew from \(sparse) to \(full) ns as the backlog filled")
  }
}
