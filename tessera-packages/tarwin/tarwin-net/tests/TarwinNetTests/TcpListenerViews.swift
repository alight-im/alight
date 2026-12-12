import TarwinNetIPv6
import XCTest

@testable import TarwinNet

/// A listener takes each segment as a view of its packet and hands each
/// answer on as a view (decision NET-074); the array forms wrap that.
final class TcpListenerViewTests: XCTestCase {
  private let port: UInt16 = 443

  private func listener(_ local: [UInt8], backlog: Int = 8) -> TcpListener {
    TcpListener(
      serverEntitled: true, local: NetAddress(local)!, port: port, interface: 7, epoch: 9,
      backlog: backlog, receiveBytes: 4096)!
  }

  /// Offer `packet` in its view form; the outcome's name, the connection
  /// when one was established, and every answer copied as it was handed on.
  private func offer(
    _ l: inout TcpListener, _ packet: [UInt8], path: TcpPath, at now: UInt64, canSend: Bool = true
  ) -> (String, [[UInt8]]) {
    var sent: [[UInt8]] = []
    var name = ""
    packet.withUnsafeBytes { raw in
      let view = PacketBytes(raw)
      guard let wire = parseTcpSegment(view), let arrival = TcpArrival(wire, of: view) else {
        name = "unparsed"
        return
      }
      let result = l.input(
        arrival, path: path, interface: 7, epoch: 9, at: now,
        permit: { (_: TcpArrival) in true }, initial: { (5000, 77) }, canPromote: { true },
        emit: { (_: TcpPath, wire: PacketBytes) in
          sent.append(packetCopy(wire))
          return canSend
        })
      switch consume result {
      case .ignored: name = "ignored"
      case .pending: name = "pending"
      case .full: name = "full"
      case .established: name = "established"
      }
    }
    return (name, sent)
  }

  private func handshake(local: [UInt8], peer: [UInt8]) {
    let out = TcpPath(local: local, remote: peer, localPort: port, remotePort: 4000, mtu: 1500)!
    let back = TcpPath(local: peer, remote: local, localPort: 4000, remotePort: port, mtu: 1500)!
    // MSS 1200, SACK permitted, timestamps, window scale 3.
    let options: [UInt8] = [2, 4, 4, 176, 4, 2, 8, 10, 0, 0, 0, 9, 0, 0, 0, 0, 3, 3, 3, 0]
    let syn = back.encode(10, 0, 2, 4, options, [])
    var viewed = listener(local)
    var arrayed = listener(local)

    let (name, answers) = offer(&viewed, syn, path: out, at: 1_000_000)
    XCTAssertEqual(name, "pending")
    XCTAssertEqual(answers.count, 1)
    // The answer is a whole packet: it parses with its checksum checked and
    // acknowledges the SYN.
    let answer = tcpSegment(answers[0])
    XCTAssertEqual(answer.map { $0.flags & 0x12 }, 0x12)
    XCTAssertEqual(answer?.ack, 11)
    XCTAssertEqual(answer?.sequence, 5000)
    XCTAssertEqual(answer?.source, local)
    XCTAssertEqual(answer?.destination, peer)

    // The array form puts the same bytes on the wire.
    var arrayAnswers: [[UInt8]] = []
    let result = arrayed.input(
      tcpSegment(syn)!, path: out, interface: 7, epoch: 9, at: 1_000_000, permit: { _ in true },
      initial: { (5000, 77) }, canPromote: { true },
      emit: { _, bytes in
        arrayAnswers.append(bytes)
        return true
      })
    _ = consume result
    XCTAssertEqual(arrayAnswers, answers)

    // A SYN sent again after the retry time is answered again from the
    // half-open entry, and the pump offers the same answer when it is due.
    let (again, repeated) = offer(&viewed, syn, path: out, at: 2_000_000_000)
    XCTAssertEqual(again, "pending")
    XCTAssertEqual(repeated.count, 1)
    XCTAssertEqual(tcpSegment(repeated[0])?.ack, 11)
    var pumped: [[UInt8]] = []
    viewed.pump(
      at: 20_000_000_000,
      emit: { (_: TcpPath, wire: PacketBytes) in
        pumped.append(packetCopy(wire))
        return true
      })
    XCTAssertEqual(pumped.count, 1)
    XCTAssertEqual(tcpSegment(pumped[0])?.sequence, 5000)

    // The final acknowledgment, with data, establishes the connection.
    let echo = tcpSegment(answers[0])?.options.timestamp ?? 0
    let ackOptions: [UInt8] =
      [1, 1, 8, 10, 0, 0, 0, 10] + [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: echo >> $0) }
    let ack = back.encode(11, 5001, 16, 4, ackOptions, [1, 2, 3])
    XCTAssertEqual(offer(&viewed, ack, path: out, at: 21_000_000_000).0, "established")
    XCTAssertEqual(viewed.pending, 0)
  }

  func testHandshakeThroughViewsOverIpv4() {
    handshake(local: [192, 0, 2, 2], peer: [198, 51, 100, 7])
  }

  func testHandshakeThroughViewsOverIpv6() {
    var local = [UInt8](repeating: 0, count: 16)
    local[0] = 0x20
    local[1] = 0x01
    local[15] = 2
    var peer = local
    peer[15] = 9
    handshake(local: local, peer: peer)
  }

  /// A segment for another local address is not this listener's, and a
  /// listener on the unspecified address takes any.
  func testLocalAddressSelectsTheListener() {
    let local: [UInt8] = [192, 0, 2, 2], other: [UInt8] = [192, 0, 2, 3], peer: [UInt8] = [198, 51, 100, 7]
    let out = TcpPath(local: other, remote: peer, localPort: port, remotePort: 4000, mtu: 1500)!
    let back = TcpPath(local: peer, remote: other, localPort: 4000, remotePort: port, mtu: 1500)!
    let syn = back.encode(10, 0, 2, 4, [], [])
    var exact = listener(local)
    XCTAssertEqual(offer(&exact, syn, path: out, at: 1).0, "ignored")
    var any = listener([0, 0, 0, 0])
    XCTAssertEqual(offer(&any, syn, path: out, at: 1).0, "pending")
  }

  /// An answer the transmit path refuses is not lost: the half-open entry
  /// stays and the pump offers the answer until it is taken.
  func testRefusedAnswerIsOfferedAgain() {
    let local: [UInt8] = [192, 0, 2, 2], peer: [UInt8] = [198, 51, 100, 7]
    let out = TcpPath(local: local, remote: peer, localPort: port, remotePort: 4000, mtu: 1500)!
    let back = TcpPath(local: peer, remote: local, localPort: 4000, remotePort: port, mtu: 1500)!
    var l = listener(local)
    let (name, refused) = offer(&l, back.encode(10, 0, 2, 4, [], []), path: out, at: 1, canSend: false)
    XCTAssertEqual(name, "pending")
    XCTAssertEqual(refused.count, 1)
    XCTAssertEqual(l.nextDeadline, 1)
    var offered: [[UInt8]] = []
    l.pump(
      at: 2,
      emit: { (_: TcpPath, wire: PacketBytes) in
        offered.append(packetCopy(wire))
        return true
      })
    XCTAssertEqual(offered, refused)
    // Taken, it is not offered again before its retry time.
    l.pump(
      at: 3,
      emit: { (_: TcpPath, _: PacketBytes) in
        XCTFail("offered before its retry time")
        return true
      })
  }
}
