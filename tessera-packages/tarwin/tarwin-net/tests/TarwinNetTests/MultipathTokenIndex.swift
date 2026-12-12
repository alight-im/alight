import TarwinNetIPv6
import XCTest

@testable import TarwinNet

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// MP_CAPABLE token uniqueness is on the input fast path whenever a listener
/// draws responder key material. It must be an indexed lookup, never a scan
/// of unrelated connections, sessions or listeners.
final class MultipathTokenIndexTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var time = timespec()
    clock_gettime(CLOCK_MONOTONIC, &time)
    return UInt64(time.tv_sec) * 1_000_000_000 + UInt64(time.tv_nsec)
  }

  private let server: [UInt8] = [192, 0, 2, 2]
  private let client: [UInt8] = [192, 0, 2, 1]

  private func path(remotePort: UInt16 = 5000, localPort: UInt16 = 80) -> TcpPath {
    TcpPath(local: server, remote: client, localPort: localPort, remotePort: remotePort, mtu: 1500)!
  }

  private func capableSynFrame(remotePort: UInt16 = 5000) -> [UInt8] {
    let body = MpCapable(
      version: 1, flags: MpCapable.flagHmacSha256, senderKey: nil, receiverKey: nil,
      dataLevelLength: nil
    ).encode(role: .syn, checksum: false)
    var options: [UInt8] = [30, UInt8(body.count + 2)] + body
    while options.count % 4 != 0 { options.append(1) }
    let wirePath = TcpPath(
      local: client, remote: server, localPort: remotePort, remotePort: 80, mtu: 1500)!
    return wirePath.encode(100, 0, 2, 4096, options, [])
  }

  @discardableResult
  private func admitCapableSyn(
    _ pump: NetPump, remotePort: UInt16 = 5000, at now: UInt64 = 0
  ) -> [UInt8]? {
    guard let segment = tcpSegment(capableSynFrame(remotePort: remotePort)) else {
      XCTFail("MP_CAPABLE SYN fixture did not decode")
      return nil
    }
    var reply: [UInt8]?
    XCTAssertTrue(
      pump.inputListening(
        segment, path: path(remotePort: remotePort), interface: 1, epoch: 1, at: now,
        permit: { _ in true }, initial: { (1000, nil) }, canPromote: { false },
        accept: { _, _ in },
        publish: { egress in
          reply = egress.bytes
          return true
        }))
    return reply
  }

  func testHalfOpenTokenReservationExpiresWithTheListenerEntry() {
    let pump = NetPump(capacity: 4)
    let key: UInt64 = 0x1111_2222_3333_4444
    let token = mptcpToken(key, sha256: sha256)
    let listenerId = pump.addListener(
      TcpListener(
        serverEntitled: true, local: server, port: 80, interface: 1, epoch: 1,
        backlog: 4, receiveBytes: 4096, multipathKeys: { key })!)
    admitCapableSyn(pump)
    XCTAssertTrue(pump.multipathTokenInUse(token), "admission did not reserve the half-open token")

    XCTAssertTrue(pump.pumpListener(listenerId, at: 61_000_000_000) { _ in true })
    XCTAssertFalse(pump.multipathTokenInUse(token), "expired half-open state leaked its token")
  }

  func testRemovingListenerReleasesHalfOpenTokenReservations() {
    let pump = NetPump(capacity: 4)
    let key: UInt64 = 0x5555_6666_7777_8888
    let token = mptcpToken(key, sha256: sha256)
    let listenerId = pump.addListener(
      TcpListener(
        serverEntitled: true, local: server, port: 80, interface: 1, epoch: 1,
        backlog: 4, receiveBytes: 4096, multipathKeys: { key })!)
    admitCapableSyn(pump)
    XCTAssertTrue(pump.multipathTokenInUse(token))

    pump.removeListener(listenerId)
    XCTAssertFalse(pump.multipathTokenInUse(token), "listener removal leaked its half-open token")
  }

  func testHalfOpenTokenAllowanceFallsBackAndReusesReleasedSlots() {
    // Mandatory geometry is one connection token plus one session token;
    // the third slot is exactly one half-open allowance.
    let pump = NetPump(capacity: 1, sessionCapacity: 1, multipathTokenCapacity: 3)
    var key: UInt64 = 0x2468_ace0_1357_9bdf
    let listenerId = pump.addListener(
      TcpListener(
        serverEntitled: true, local: server, port: 80, interface: 1, epoch: 1,
        backlog: 4, receiveBytes: 4096,
        multipathKeys: {
          defer { key &+= 0x9e37_79b9 }
          return key
        })!)

    guard let firstReply = admitCapableSyn(pump, remotePort: 5000),
      let firstAnswer = tcpSegment(firstReply)
    else { return XCTFail("first MP_CAPABLE admission emitted no decodable answer") }
    XCTAssertTrue(
      firstAnswer.options.multipath.contains { $0.0 == 0 },
      "the first half-open negotiation fits the token allowance")

    guard let secondReply = admitCapableSyn(pump, remotePort: 5001),
      let secondAnswer = tcpSegment(secondReply)
    else { return XCTFail("second MP_CAPABLE admission emitted no decodable answer") }
    XCTAssertFalse(
      secondAnswer.options.multipath.contains { $0.0 == 0 },
      "half-open pressure beyond fixed token memory must fall back to plain TCP, not grow the index")

    var drawn: UInt64 = 0x1000
    XCTAssertNotNil(
      pump.freshMultipathKey {
        drawn &+= 0x9e37_79b9
        return drawn
      }, "half-open pressure must not consume mandatory live-connection token headroom")

    _ = pump.pumpListener(listenerId, at: 61_000_000_000) { _ in true }
    guard let thirdReply = admitCapableSyn(pump, remotePort: 5002, at: 61_000_000_001),
      let thirdAnswer = tcpSegment(thirdReply)
    else { return XCTFail("post-expiry MP_CAPABLE admission emitted no decodable answer") }
    XCTAssertTrue(
      thirdAnswer.options.multipath.contains { $0.0 == 0 },
      "expiring the half-open reservation must release its fixed token slot")
  }

  func testConnectionAndSessionTokenReservationLifecycles() {
    let pump = NetPump(capacity: 4)
    let connectionKey: UInt64 = 0x9999_aaaa_bbbb_cccc
    let connectionToken = mptcpToken(connectionKey, sha256: sha256)
    let activePath = TcpPath(
      local: client, remote: server, localPort: 5000, remotePort: 80, mtu: 1500)!
    let connectionId = pump.add(
      TcpConnection(
        path: activePath, initialSequence: 1000, receiveBytes: 4096,
        multipathKey: connectionKey)!)!
    XCTAssertFalse(pump.multipathTokenInUse(connectionToken), "an idle connection has not reserved wire state")
    XCTAssertTrue(pump.connect(connectionId, at: 0) { _ in true })
    XCTAssertTrue(pump.multipathTokenInUse(connectionToken), "active MP_CAPABLE connect did not reserve its token")
    pump.remove(connectionId)
    XCTAssertFalse(pump.multipathTokenInUse(connectionToken), "connection removal leaked its token")

    let sessionKey: UInt64 = 0xdddd_eeee_ffff_0001
    let sessionToken = mptcpToken(sessionKey, sha256: sha256)
    let sessionId = pump.addSession(
      MpSession(role: .responder, localKey: sessionKey, peerKey: 77, entropy: 99))
    XCTAssertTrue(pump.multipathTokenInUse(sessionToken), "a session must remain joinable across break-before-make")
    pump.removeSession(sessionId)
    XCTAssertFalse(pump.multipathTokenInUse(sessionToken), "session removal leaked its token")
  }


  func testActiveFallbackReleasesConnectionToken() {
    let pump = NetPump(capacity: 4)
    let key: UInt64 = 0x1111_2222_3333_4444
    let token = mptcpToken(key, sha256: sha256)
    // A plain SYN/ACK is wire-valid fallback evidence: no MP_CAPABLE answer.
    let synAckBytes = wire(70, [], flags: 18, options: [2, 4, 5, 0xb4], ack: 1001, window: 60000)
    guard let synAck = tcpSegment(synAckBytes) else { return XCTFail("SYN/ACK fixture did not decode") }
    let activePath = TcpPath(
      local: synAck.destination, remote: synAck.source,
      localPort: synAck.destinationPort, remotePort: synAck.sourcePort, mtu: 1500)!
    let id = pump.add(
      TcpConnection(
        path: activePath, initialSequence: 1000, receiveBytes: 4096,
        multipathKey: key)!)!
    XCTAssertTrue(pump.connect(id, at: 0) { _ in true })
    XCTAssertTrue(pump.multipathTokenInUse(token))

    XCTAssertTrue(pump.input(synAck, at: 1))
    XCTAssertEqual(pump.state(of: id), .established)
    XCTAssertFalse(
      pump.multipathTokenInUse(token),
      "fallback still works as plain TCP, but must not reserve multipath join state")
  }

  func testTokenLookupCostDoesNotScanUnrelatedTransportState() {
    let pump = NetPump(capacity: 1_100)

    func populate(from start: UInt64, to end: UInt64) {
      for index in start..<end {
        let remotePort = UInt16(20_000 + (index % 20_000))
        let localPort = UInt16(30_000 + (index % 20_000))
        let activePath = TcpPath(
          local: client, remote: server, localPort: localPort, remotePort: remotePort, mtu: 1500)!
        let key = 0x1000_0000_0000_0000 &+ index &* 0x9e37_79b9
        guard
          let id = pump.add(
            TcpConnection(
              path: activePath, initialSequence: 1000, receiveBytes: 64,
              multipathKey: key)!)
        else { XCTFail("connection table unexpectedly full"); return }
        XCTAssertTrue(pump.connect(id, at: index) { _ in true })
        _ = pump.addSession(
          MpSession(role: .initiator, localKey: key &+ 1, peerKey: key &+ 2, entropy: key &+ 3))
      }
    }

    let probeToken = mptcpToken(0xdead_beef, sha256: sha256)
    func measure() -> UInt64 {
      let iterations = 100_000
      let start = Self.nanoseconds()
      var observed = 0
      for _ in 0..<iterations {
        if pump.multipathTokenInUse(probeToken) { observed += 1 }
      }
      XCTAssertEqual(observed, 0)
      return Self.nanoseconds() - start
    }

    populate(from: 0, to: 128)
    let sparse = measure()
    populate(from: 128, to: 512)
    let dense = measure()
    let perLookup = Double(dense) / 100_000
    print(
      "multipath token indexed lookup: \(perLookup) ns per lookup "
        + "(sparse batch \(sparse), dense batch \(dense))")
    XCTAssertLessThanOrEqual(
      dense, sparse * 3,
      "token lookup grew from \(sparse) to \(dense) ns as unrelated state filled")
    XCTAssertLessThan(perLookup, 20_000, "token lookup exceeded the constant-time bound")
  }

  func testJoinKeyPairLookupCostDoesNotScanUnrelatedSessions() {
    let pump = NetPump(capacity: 1)
    func populate(from start: UInt64, to end: UInt64) {
      for index in start..<end {
        _ = pump.addSession(
          MpSession(role: .initiator, localKey: index &* 4 &+ 1, peerKey: index &* 4 &+ 2,
            entropy: index &* 4 &+ 3))
      }
    }
    func measure() -> UInt64 {
      let iterations = 100_000
      let start = Self.nanoseconds()
      var observed = 0
      for _ in 0..<iterations {
        observed += pump.sessionIds(forJoinKeys: 0xdead_beef, peerKey: 0xbad_cafe).count
      }
      XCTAssertEqual(observed, 0)
      return Self.nanoseconds() - start
    }

    populate(from: 0, to: 128)
    let sparse = measure()
    populate(from: 128, to: 512)
    let dense = measure()
    let perLookup = Double(dense) / 100_000
    print(
      "multipath join key-pair indexed lookup: \(perLookup) ns per lookup "
        + "(sparse batch \(sparse), dense batch \(dense))")
    XCTAssertLessThanOrEqual(
      dense, sparse * 3,
      "join key-pair lookup grew from \(sparse) to \(dense) ns as unrelated sessions filled")
    XCTAssertLessThan(perLookup, 20_000, "join key-pair lookup exceeded the constant-time bound")
  }


}
