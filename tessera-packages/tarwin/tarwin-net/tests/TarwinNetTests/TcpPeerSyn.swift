import TarwinNetIPv6
import XCTest

@testable import TarwinNet

/// The peer's SYN held inline and its answer written in place (decision
/// NET-071).
final class TcpPeerSynTests: XCTestCase {
  private let clientIp: [UInt8] = [192, 0, 2, 1]
  private let serverIp: [UInt8] = [192, 0, 2, 2]
  private var clientPath: TcpPath {
    TcpPath(local: clientIp, remote: serverIp, localPort: 5000, remotePort: 80, mtu: 1500)!
  }
  private var serverPath: TcpPath {
    TcpPath(local: serverIp, remote: clientIp, localPort: 80, remotePort: 5000, mtu: 1500)!
  }

  /// The client's SYN, the listener's answer to it, and the client after
  /// it took that answer.
  private func handshake(
    control: TcpControlLaw, multipath: Bool, fastOpen: TcpFastOpenCookieAuthority? = nil,
    start: TcpFastOpenStart = .disabled
  ) -> (synAck: TcpSegment, cookie: [UInt8]?, state: TcpState, outcome: MpHandshake.Outcome?)? {
    var client = TcpConnection(
      path: clientPath, initialSequence: 1000, receiveBytes: 1 << 20, retries: 3,
      timestampOffset: 5, control: control, multipathKey: multipath ? 0x1111_2222_3333_4444 : nil)!
    var listener = TcpListener(
      serverEntitled: true, local: serverIp, port: 80, interface: 7, epoch: 9, backlog: 4,
      receiveBytes: 1 << 20, control: control, fastOpen: fastOpen,
      multipathKeys: multipath ? { 0xaaaa_bbbb_cccc_dddd } : nil)!
    var toServer: [[UInt8]] = []
    var toClient: [[UInt8]] = []
    guard
      client.connect(at: 0, fastOpen: start, data: ArraySlice<UInt8>(), emit: {
        toServer.append($0)
        return true
      }), let syn = toServer.first.flatMap({ tcpSegment($0) })
    else { return nil }
    let answer = listener.input(
      syn, path: serverPath, interface: 7, epoch: 9, at: 1, permit: { _ in true },
      initial: { (7000, 9) }, canPromote: { true },
      emit: { _, bytes in
        toClient.append(bytes)
        return true
      })
    guard case .pending = answer, let synAck = toClient.first.flatMap({ tcpSegment($0) }) else {
      return nil
    }
    guard client.input(synAck, at: 2, admit: { _ in true }) else { return nil }
    return (synAck, client.fastOpenCookieReceived?.bytes, client.state, client.multipathOutcome)
  }

  private func authority() -> TcpFastOpenCookieAuthority {
    TcpFastOpenCookieAuthority(lifetime: 1_000_000) { ((1...32).map(UInt8.init), nil) }!
  }

  func testOptionBytesHoldWhatTheyWereGiven() {
    for length in [0, 1, 7, 8, 16, 39, 40] {
      let bytes = (0..<length).map { UInt8(200 - $0) }
      let held = TcpOptionBytes(bytes)
      XCTAssertEqual(held?.count, length)
      XCTAssertEqual(held?.bytes, bytes)
      XCTAssertEqual(held, TcpOptionBytes(bytes))
    }
    XCTAssertNil(TcpOptionBytes([UInt8](repeating: 1, count: 41)))
    XCTAssertNotEqual(TcpOptionBytes([1, 2, 3, 4]), TcpOptionBytes([1, 2, 3, 5]))
    XCTAssertNotEqual(TcpOptionBytes([1, 2, 3, 0]), TcpOptionBytes([1, 2, 3]))
  }

  /// Every option a SYN may offer at once: the answer keeps what the
  /// handshake cannot go without and still fits a TCP header.
  func testAnswerToEveryOptionAtOnceKeepsMultipath() {
    guard let result = handshake(control: .prague, multipath: true) else {
      return XCTFail("no handshake")
    }
    XCTAssertNotNil(result.synAck.options.timestamp)
    XCTAssertTrue(result.synAck.options.sackPermitted)
    XCTAssertNotNil(result.synAck.options.scale)
    XCTAssertTrue(result.synAck.options.multipath.contains { $0.subtype == 0 })
    XCTAssertEqual(result.state, .established)
    XCTAssertEqual(result.outcome, .capable(checksum: false))
  }

  /// With room for it the answer carries the cookie asked for; the AccECN
  /// probe, which a SYN/ACK may always go without, gives way to it.
  func testCookieIsGrantedBeforeTheAccEcnProbe() {
    for control in [TcpControlLaw.bbr, .prague] {
      guard
        let result = handshake(
          control: control, multipath: false, fastOpen: authority(), start: .requestCookie)
      else { return XCTFail("no handshake") }
      XCTAssertEqual(result.state, .established)
      XCTAssertEqual(result.cookie?.count, result.synAck.options.fastOpenCookie?.count)
      XCTAssertNotNil(result.cookie)
      XCTAssertNil(control == .prague ? result.synAck.options.accEcn : nil)
    }
  }

  /// A cookie that does not fit beside the MPTCP option is declined, and
  /// the connection is multipath all the same.
  func testCookieGivesWayToMultipath() {
    guard
      let result = handshake(
        control: .bbr, multipath: true, fastOpen: authority(), start: .requestCookie)
    else { return XCTFail("no handshake") }
    XCTAssertEqual(result.state, .established)
    XCTAssertEqual(result.outcome, .capable(checksum: false))
    XCTAssertNil(result.cookie)
  }

  /// The answer written in place is the answer handed on as an array, and
  /// a writer too short for it is left as it was.
  func testReplyIsWrittenWholeOrNotAtAll() {
    var client = TcpConnection(
      path: clientPath, initialSequence: 1000, receiveBytes: 4096, retries: 3, timestampOffset: 5)!
    var wire: [[UInt8]] = []
    XCTAssertTrue(
      client.connect(at: 0) {
        wire.append($0)
        return true
      })
    let peer = TcpPeerSyn(tcpSegment(wire[0])!)
    let whole = peer.reply(path: serverPath, sequence: 7000, capacity: 4096, stamp: 77)
    let parsed = tcpSegment(whole)
    XCTAssertEqual(parsed?.flags, 18)
    XCTAssertEqual(parsed?.sequence, 7000)
    XCTAssertEqual(parsed?.ack, 1001)
    XCTAssertEqual(parsed?.options.timestamp, 77)
    for room in [0, 20, whole.count - 1] {
      var bytes = [UInt8](repeating: 0xee, count: room)
      let written = bytes.withUnsafeMutableBytes { raw -> Int? in
        var writer = PacketWriter(raw)
        let wrote = peer.writeReply(
          path: serverPath, sequence: 7000, capacity: 4096, stamp: 77, to: &writer)
        return wrote ? writer.count : nil
      }
      XCTAssertNil(written)
      XCTAssertEqual(bytes, [UInt8](repeating: 0xee, count: room))
    }
  }

  /// Where measured output goes, so the measured work is not optimized away.
  private var sink = 0

  private func nanoseconds(_ iterations: Int, _ body: () -> Void) -> Double {
    let elapsed = ContinuousClock().measure { for _ in 0..<iterations { body() } }
    return
      (Double(elapsed.components.seconds) * 1e9 + Double(elapsed.components.attoseconds) / 1e9)
      / Double(iterations)
  }

  /// Answering a SYN in the caller's room costs no more than answering it
  /// into a new array, which is the same writing and an allocation besides.
  func testAnsweringInPlaceCostsNoMoreThanTheArrayForm() {
    var client = TcpConnection(
      path: clientPath, initialSequence: 1000, receiveBytes: 1 << 20, retries: 3, timestampOffset: 5)!
    var wire: [[UInt8]] = []
    XCTAssertTrue(
      client.connect(at: 0) {
        wire.append($0)
        return true
      })
    let peer = TcpPeerSyn(tcpSegment(wire[0])!)
    var room = [UInt8](repeating: 0, count: 128)
    var total = 0
    let iterations = 200_000
    var inPlace = Double.infinity
    var array = Double.infinity
    for _ in 0..<3 {
      inPlace = min(
        inPlace,
        nanoseconds(iterations) {
          room.withUnsafeMutableBytes { raw in
            var writer = PacketWriter(raw)
            if peer.writeReply(
              path: serverPath, sequence: 7000, capacity: 1 << 20, stamp: 77, to: &writer)
            {
              total &+= writer.count
            }
          }
        })
      array = min(
        array,
        nanoseconds(iterations) {
          total &+= peer.reply(path: serverPath, sequence: 7000, capacity: 1 << 20, stamp: 77).count
        })
    }
    sink ^= total
    XCTAssertGreaterThan(total, 0)
    print("syn/ack: \(inPlace) ns in place, \(array) ns as an array")
    XCTAssertLessThan(inPlace, array * 1.5, "in place \(inPlace) ns, as an array \(array) ns")
  }
}
