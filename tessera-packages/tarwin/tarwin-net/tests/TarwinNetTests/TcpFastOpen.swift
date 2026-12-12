import TarwinNetIPv6
import XCTest

@testable import TarwinNet

final class TcpFastOpenTests: XCTestCase {
  func testWireOptionParsesRequestAndCookieOnlyOnSyn() {
    let request = tcpSegment(wire(10, [], flags: 2, options: [34, 2, 0, 0]))!
    XCTAssertTrue(request.options.fastOpenCookieRequest)
    XCTAssertNil(request.options.fastOpenCookie)

    let cookie = tcpSegment(wire(10, [], flags: 2, options: [34, 6, 1, 2, 3, 4, 1, 1]))!
    XCTAssertFalse(cookie.options.fastOpenCookieRequest)
    XCTAssertEqual(cookie.options.fastOpenCookie, [1, 2, 3, 4])

    let sixteen = (1...16).map(UInt8.init)
    let long = tcpSegment(wire(10, [], flags: 2, options: [34, 18] + sixteen + [1, 1]))!
    XCTAssertEqual(long.options.fastOpenCookie, sixteen)

    let notSyn = tcpSegment(wire(10, [], flags: 16, options: [34, 2, 0, 0]))!
    XCTAssertFalse(notSyn.options.fastOpenCookieRequest)
  }

  func testWireOptionEncodingShape() {
    XCTAssertEqual(tcpFastOpenOption(cookie: nil), [34, 2])
    XCTAssertEqual(tcpFastOpenOption(cookie: [1, 2, 3, 4]), [34, 6, 1, 2, 3, 4])
    XCTAssertEqual(tcpFastOpenOption(cookie: (1...16).map(UInt8.init))?.count, 18)
    XCTAssertNil(tcpFastOpenOption(cookie: [1, 2, 3]))
    XCTAssertNil(tcpFastOpenOption(cookie: [1, 2, 3, 4, 5]))
    XCTAssertNil(tcpFastOpenOption(cookie: (1...18).map(UInt8.init)))
  }

  func testWireOptionIgnoresInvalidLengthsWithoutRejectingSegment() {
    for options: [UInt8] in [
      [34, 3, 0, 0],  // cookie length 1
      [34, 4, 1, 2],  // cookie length 2
      [34, 5, 1, 2, 3, 1, 1, 1],  // odd total length
      [34, 20] + [UInt8](repeating: 1, count: 18),  // beyond maximum
    ] {
      let segment = tcpSegment(wire(10, [], flags: 2, options: options))
      XCTAssertNotNil(segment)
      XCTAssertFalse(segment?.options.fastOpenCookieRequest ?? true)
      XCTAssertNil(segment?.options.fastOpenCookie)
    }
  }

  func testCookieAuthorityBindsAddressExpiryAndKey() {
    let key1 = (1...32).map(UInt8.init)
    let key2 = (33...64).map(UInt8.init)
    var current = key1
    var previous: [UInt8]?
    let authority = TcpFastOpenCookieAuthority(lifetime: 100) { (current, previous) }!
    let client: [UInt8] = [192, 0, 2, 7]
    let peer: [UInt8] = [192, 0, 2, 8]

    let cookie = authority.issue(client: client, at: 100)!
    XCTAssertEqual(cookie.count, 16)
    XCTAssertTrue(authority.valid(cookie, client: client, at: 199))
    XCTAssertFalse(authority.valid(cookie, client: client, at: 200))
    XCTAssertFalse(authority.valid(cookie, client: peer, at: 199))
    var tampered = cookie
    tampered[15] ^= 1
    XCTAssertFalse(authority.valid(tampered, client: client, at: 199))
    XCTAssertNil(authority.issue(client: [192, 0, 2], at: 100))

    current = key2
    previous = key1
    XCTAssertTrue(authority.valid(cookie, client: client, at: 199))
    let rotated = authority.issue(client: client, at: 100)!
    XCTAssertNotEqual(rotated, cookie)
    previous = nil
    XCTAssertFalse(authority.valid(cookie, client: client, at: 199))
    XCTAssertTrue(authority.valid(rotated, client: client, at: 199))
  }

  func testCookieAuthorityRejectsBadConstructionAndEmptyKeys() {
    let key = [UInt8](repeating: 7, count: 32)
    XCTAssertNil(TcpFastOpenCookieAuthority(lifetime: 0) { (key, nil) })
    let empty = TcpFastOpenCookieAuthority(lifetime: 10) { ([], nil) }!
    XCTAssertNil(empty.issue(client: [192, 0, 2, 1], at: 0))
    XCTAssertFalse(empty.valid([UInt8](repeating: 0, count: 16), client: [192, 0, 2, 1], at: 0))
    let authority = TcpFastOpenCookieAuthority(lifetime: 10) { (key, nil) }!
    XCTAssertNil(authority.issue(client: [192, 0, 2, 1], at: UInt64.max - 9))
  }
}

final class TcpFastOpenHandshakeTests: XCTestCase {
  private let key = (1...32).map(UInt8.init)

  private func authority() -> TcpFastOpenCookieAuthority {
    TcpFastOpenCookieAuthority(lifetime: 1_000) { (self.key, nil) }!
  }

  private func listener(_ authority: TcpFastOpenCookieAuthority?) -> TcpListener {
    TcpListener(
      serverEntitled: true, local: [192, 0, 2, 2], port: 0x8144, interface: 5, epoch: 1,
      backlog: 2, receiveBytes: 64, fastOpen: authority)!
  }

  private func path() -> TcpPath {
    TcpPath(
      local: [192, 0, 2, 2], remote: [192, 0, 2, 1], localPort: 0x8144, remotePort: 80,
      mtu: 1500)!
  }

  private func input(
    _ l: inout TcpListener, _ p: TcpSegment, at now: UInt64 = 100,
    emitted: inout [TcpSegment]
  ) -> TcpListenInput {
    l.input(
      p, path: path(), interface: 5, epoch: 1, at: now, permit: { _ in true },
      initial: { (77, nil) }, canPromote: { true },
      emit: { _, bytes in
        emitted.append(tcpSegment(bytes)!)
        return true
      })
  }

  private func syn(
    _ sequence: UInt32, _ payload: [UInt8], cookie: [UInt8]? = nil, request: Bool = false
  ) -> TcpSegment {
    var options: [UInt8] = []
    if request { options = [34, 2, 0, 0] }
    if let cookie {
      precondition(cookie.count == 16)
      options = [34, 18] + cookie + [0, 0]
    }
    return tcpSegment(wire(sequence, payload, flags: 2, options: options, ack: 0))!
  }

  func testCookieRequestAnsweredAndRetransmissionOmitsOption() {
    let authority = authority()
    var l = listener(authority)
    var emitted: [TcpSegment] = []
    guard case .pending = input(&l, syn(500, [], request: true), emitted: &emitted)
    else { return XCTFail() }
    XCTAssertEqual(emitted.count, 1)
    XCTAssertEqual(emitted[0].flags, 18)
    XCTAssertEqual(emitted[0].ack, 501)
    let cookie = emitted[0].options.fastOpenCookie
    XCTAssertEqual(cookie?.count, 16)
    XCTAssertTrue(authority.valid(cookie!, client: path().remote, at: 100))

    l.pump(at: 100 + 1_000_000_000) { _, bytes in
      emitted.append(tcpSegment(bytes)!)
      return true
    }
    XCTAssertEqual(emitted.count, 2)
    XCTAssertNil(emitted[1].options.fastOpenCookie)
    XCTAssertFalse(emitted[1].options.fastOpenCookieRequest)
  }

  func testValidCookieAcknowledgesSynDataAndPromotionDeliversPrefix() {
    let authority = authority()
    var l = listener(authority)
    let cookie = authority.issue(client: path().remote, at: 100)!
    var emitted: [TcpSegment] = []
    guard case .established(var connection) = input(
      &l, syn(500, [1, 2, 3], cookie: cookie), emitted: &emitted)
    else { return XCTFail() }
    XCTAssertEqual(emitted.count, 1)
    XCTAssertEqual(emitted[0].ack, 504)
    XCTAssertNil(emitted[0].options.fastOpenCookie)
    XCTAssertEqual(l.pending, 0)

    // Pre-final-ACK delivery is the Fast Open server behavior: accepted
    // SYN bytes are readable as soon as the cookie authenticates the peer.
    var bytes: [UInt8] = []
    XCTAssertEqual(
      connection.read(upTo: 10) {
        bytes += $0
        return true
      }, 3)
    XCTAssertEqual(bytes, [1, 2, 3])

    // The promoted connection owns SYN/ACK retransmission; no half-open
    // listener copy remains behind to duplicate or leak that state.
    XCTAssertTrue(
      connection.pump(at: 100 + 1_000_000_000) { wire in
        emitted.append(tcpSegment(wire)!)
        return true
      })
    XCTAssertEqual(emitted.count, 2)
    XCTAssertEqual(emitted[1].flags, 18)
    XCTAssertEqual(emitted[1].sequence, 77)
    XCTAssertEqual(emitted[1].ack, 504)
    XCTAssertNil(emitted[1].options.fastOpenCookie)

    let completion = tcpSegment(wire(504, [], flags: 16, ack: 78))!
    XCTAssertTrue(connection.input(completion, at: 1_000_000_101, admit: { _ in true }))
    XCTAssertEqual(connection.state, .established)
  }

  func testValidCookieAllowsServerDataBeforeFinalAck() {
    let authority = authority()
    var l = listener(authority)
    let cookie = authority.issue(client: path().remote, at: 100)!
    var emitted: [TcpSegment] = []
    guard case .established(var connection) = input(
      &l, syn(500, [1, 2, 3], cookie: cookie), emitted: &emitted)
    else { return XCTFail() }

    XCTAssertEqual(connection.write([9, 8][...], at: 101) { wire in
      emitted.append(tcpSegment(wire)!)
      return true
    }, 2)
    guard let data = emitted.last else { return XCTFail("no early server data") }
    XCTAssertEqual(data.sequence, 78)
    XCTAssertEqual(Array(data.payload), [9, 8])
    XCTAssertEqual(data.flags & 0x3f, 0x18)
    XCTAssertTrue(connection.outputStateAllowed)

    // A client that has not yet received that data may still complete the
    // handshake by acknowledging only the SYN. The data flight remains
    // outstanding and retransmits under ordinary TCP reliability.
    let completion = tcpSegment(wire(504, [], flags: 16, ack: 78))!
    XCTAssertTrue(connection.input(completion, at: 102, admit: { _ in true }))
    XCTAssertEqual(connection.state, .established)
    guard let deadline = connection.nextDeadline else { return XCTFail("no data retransmission timer") }
    XCTAssertTrue(connection.pump(at: deadline) { wire in
      emitted.append(tcpSegment(wire)!)
      return true
    })
    XCTAssertEqual(emitted.last.map { Array($0.payload) }, [9, 8])
  }

  func testValidCookieFinalAckCanSettleEarlyServerData() {
    let authority = authority()
    var l = listener(authority)
    let cookie = authority.issue(client: path().remote, at: 100)!
    var emitted: [TcpSegment] = []
    guard case .established(var connection) = input(
      &l, syn(500, [1, 2, 3], cookie: cookie), emitted: &emitted)
    else { return XCTFail() }
    XCTAssertEqual(connection.write([9, 8][...], at: 101) { wire in
      emitted.append(tcpSegment(wire)!)
      return true
    }, 2)

    let completion = tcpSegment(wire(504, [], flags: 16, ack: 80))!
    XCTAssertTrue(connection.input(completion, at: 102, admit: { _ in true }))
    XCTAssertEqual(connection.state, .established)
    XCTAssertNil(connection.nextDeadline)
  }

  func testInvalidOrAbsentCookieDropsSynDataForPostHandshakeRetransmission() {
    for useInvalidCookie in [false, true] {
      let authority = authority()
      var l = listener(authority)
      let cookie: [UInt8]?
      if useInvalidCookie {
        cookie = authority.issue(client: [192, 0, 2, 9], at: 100)
      } else {
        cookie = nil
      }
      var emitted: [TcpSegment] = []
      guard case .pending = input(&l, syn(500, [9, 8, 7], cookie: cookie), emitted: &emitted)
      else { return XCTFail() }
      XCTAssertEqual(emitted.count, 1)
      XCTAssertEqual(emitted[0].ack, 501)

      // RFC 7413 fallback: data unacknowledged on SYN is retransmitted in
      // the first ACK after the handshake, at the first post-SYN sequence.
      let completion = tcpSegment(wire(501, [9, 8, 7], flags: 16, ack: 78))!
      guard case .established(var connection) = input(&l, completion, emitted: &emitted)
      else { return XCTFail() }
      var bytes: [UInt8] = []
      XCTAssertEqual(
        connection.read(upTo: 10) {
          bytes += $0
          return true
        }, 3)
      XCTAssertEqual(bytes, [9, 8, 7])
    }
  }

  func testPartialAcceptanceAcknowledgesPrefixAndLaterRetransmitsSuffix() {
    let authority = authority()
    var l = TcpListener(
      serverEntitled: true, local: [192, 0, 2, 2], port: 0x8144, interface: 5, epoch: 1,
      backlog: 2, receiveBytes: 2, fastOpen: authority)!
    let cookie = authority.issue(client: path().remote, at: 100)!
    var emitted: [TcpSegment] = []
    guard case .established(var connection) = input(
      &l, syn(500, [1, 2, 3], cookie: cookie), emitted: &emitted)
    else { return XCTFail() }
    XCTAssertEqual(emitted[0].ack, 503)

    // The two-byte receive window is full before the final ACK, so the
    // suffix arriving with that ACK is flow-controlled rather than lost.
    XCTAssertEqual(connection.readable, 2)
    let completion = tcpSegment(wire(503, [3], flags: 16, ack: 78))!
    XCTAssertTrue(connection.input(completion, at: 101, admit: { _ in true }))
    XCTAssertEqual(connection.state, .established)
    var bytes: [UInt8] = []
    XCTAssertEqual(
      connection.read(upTo: 10) {
        bytes += $0
        return true
      }, 2)
    XCTAssertEqual(bytes, [1, 2])
    let retransmission = tcpSegment(wire(503, [3], flags: 16, ack: 78))!
    XCTAssertTrue(connection.input(retransmission, at: 102, admit: { _ in true }))
    bytes = []
    XCTAssertEqual(
      connection.read(upTo: 10) {
        bytes += $0
        return true
      }, 1)
    XCTAssertEqual(bytes, [3])
  }
}

final class TcpFastOpenActiveTests: XCTestCase {
  private let cookie = (1...16).map(UInt8.init)

  private func connection() -> TcpConnection {
    TcpConnection(
      path: TcpPath(
        local: [192, 0, 2, 2], remote: [192, 0, 2, 1], localPort: 33092, remotePort: 80,
        mtu: 1500)!,
      initialSequence: 100, receiveBytes: 64)!
  }

  private func synAck(_ ack: UInt32, cookie: [UInt8]? = nil, mss: UInt16 = 8) -> TcpSegment {
    var options: [UInt8] = [2, 4, UInt8(mss >> 8), UInt8(truncatingIfNeeded: mss), 4, 2, 1, 1]
    if let cookie {
      options += [34, 18] + cookie + [0, 0]
    }
    return tcpSegment(wire(500, [], flags: 18, options: options, ack: ack, window: 64))!
  }

  private func input(_ c: inout TcpConnection, _ p: TcpSegment, at now: UInt64 = 1) {
    XCTAssertTrue(c.input(p, at: now) { _ in true })
  }

  func testCookieRequestSynAndCookieLearning() {
    var c = connection()
    var emitted: [TcpSegment] = []
    XCTAssertTrue(
      c.connect(at: 0, fastOpen: .requestCookie, data: ArraySlice<UInt8>()) { bytes in
        emitted.append(tcpSegment(bytes)!)
        return true
      })
    XCTAssertEqual(emitted.count, 1)
    XCTAssertTrue(emitted[0].options.fastOpenCookieRequest)
    XCTAssertTrue(emitted[0].payload.isEmpty)

    input(&c, synAck(101, cookie: cookie))
    XCTAssertEqual(c.state, .established)
    XCTAssertEqual(c.fastOpenCookieReceived?.bytes, cookie)
  }

  func testValidCookieSynDataFullyAcknowledged() {
    var c = connection()
    var emitted: [TcpSegment] = []
    XCTAssertFalse(c.connect(at: 0, fastOpen: .cookie(cookie), data: [1, 2, 3][...]) { _ in false })
    XCTAssertEqual(c.bytesSent, 0)
    XCTAssertTrue(
      c.connect(at: 0, fastOpen: .cookie(cookie), data: [1, 2, 3][...]) { bytes in
        emitted.append(tcpSegment(bytes)!)
        return true
      })
    XCTAssertEqual(c.bytesSent, 3)
    XCTAssertEqual(emitted.count, 1)
    XCTAssertEqual(emitted[0].options.fastOpenCookie, cookie)
    XCTAssertEqual(Array(emitted[0].payload), [1, 2, 3])

    input(&c, synAck(104))
    XCTAssertEqual(c.state, .established)
    XCTAssertEqual(c.fastOpenAcceptedBytes, 3)
    XCTAssertEqual(c.bytesSent, 3)
    XCTAssertEqual(c.unacknowledged, 0)
    XCTAssertTrue(
      c.pump(at: 1) { bytes in
        emitted.append(tcpSegment(bytes)!)
        return true
      })
    XCTAssertTrue(emitted.last!.payload.isEmpty)
    XCTAssertEqual(emitted.last?.flags, 16)
  }

  func testRejectedSynDataRetransmitsInFirstAckDataSegment() {
    var c = connection()
    var emitted: [TcpSegment] = []
    XCTAssertTrue(
      c.connect(at: 0, fastOpen: .cookie(cookie), data: [1, 2, 3][...]) { bytes in
        emitted.append(tcpSegment(bytes)!)
        return true
      })
    input(&c, synAck(101))
    XCTAssertEqual(c.state, .established)
    XCTAssertEqual(c.fastOpenAcceptedBytes, 0)
    XCTAssertEqual(c.unacknowledged, 3)
    XCTAssertTrue(
      c.pump(at: 1) { bytes in
        emitted.append(tcpSegment(bytes)!)
        return true
      })
    XCTAssertEqual(emitted.last?.sequence, 101)
    XCTAssertEqual(emitted.last?.flags, 0x18)
    XCTAssertEqual(Array(emitted.last!.payload), [1, 2, 3])
  }

  func testPartiallyAcknowledgedSynDataRetransmitsOnlySuffix() {
    var c = connection()
    var emitted: [TcpSegment] = []
    XCTAssertTrue(
      c.connect(at: 0, fastOpen: .cookie(cookie), data: [1, 2, 3][...]) { bytes in
        emitted.append(tcpSegment(bytes)!)
        return true
      })
    input(&c, synAck(102))
    XCTAssertEqual(c.fastOpenAcceptedBytes, 1)
    XCTAssertEqual(c.unacknowledged, 2)
    XCTAssertTrue(
      c.pump(at: 1) { bytes in
        emitted.append(tcpSegment(bytes)!)
        return true
      })
    XCTAssertEqual(emitted.last?.sequence, 102)
    XCTAssertEqual(Array(emitted.last!.payload), [2, 3])
  }

  func testLargeUnacknowledgedSuffixSegmentsWithinServerMss() {
    var c = connection()
    var emitted: [TcpSegment] = []
    let payload = (0..<536).map { UInt8(truncatingIfNeeded: $0) }
    XCTAssertTrue(
      c.connect(at: 0, fastOpen: .cookie(cookie), data: payload[...]) { bytes in
        emitted.append(tcpSegment(bytes)!)
        return true
      })
    XCTAssertEqual(emitted[0].payload.count, 536)

    // The server advertises MSS 512 and acknowledges only the SYN. RFC 7413
    // puts the unacknowledged suffix after SND.UNA in the first ACK; because
    // that sequence range is already committed, segmentation continues into
    // the following packet rather than waiting for loss recovery.
    input(&c, synAck(101, mss: 512), at: 1)
    emitted.removeAll()
    XCTAssertTrue(
      c.pump(at: 1) { bytes in
        emitted.append(tcpSegment(bytes)!)
        return true
      })
    let frames = emitted.filter { $0.flags & 0x3f == 0x18 }
    XCTAssertEqual(frames.map { $0.sequence }, [101, 613])
    XCTAssertEqual(frames.map { $0.payload.count }, [512, 24])
    XCTAssertEqual(frames.last.map { Array($0.payload) }, Array(payload[512..<536]))
  }

  func testSynRetransmissionOmitsFastOpenButPreservesFallbackData() {
    var c = connection()
    var emitted: [TcpSegment] = []
    XCTAssertTrue(
      c.connect(at: 0, fastOpen: .cookie(cookie), data: [1, 2, 3][...]) { bytes in
        emitted.append(tcpSegment(bytes)!)
        return true
      })
    XCTAssertTrue(
      c.pump(at: 1_000_000_000) { bytes in
        emitted.append(tcpSegment(bytes)!)
        return true
      })
    XCTAssertEqual(emitted.last?.sequence, 100)
    XCTAssertEqual(emitted.last?.flags, 2)
    XCTAssertTrue(emitted.last!.payload.isEmpty)
    XCTAssertNil(emitted.last?.options.fastOpenCookie)
    XCTAssertFalse(emitted.last!.options.fastOpenCookieRequest)

    input(&c, synAck(101), at: 1_000_000_001)
    XCTAssertTrue(
      c.pump(at: 1_000_000_001) { bytes in
        emitted.append(tcpSegment(bytes)!)
        return true
      })
    XCTAssertEqual(emitted.last?.sequence, 101)
    XCTAssertEqual(Array(emitted.last!.payload), [1, 2, 3])
  }

  func testRejectsInvalidActiveFastOpenShapes() {
    var c = connection()
    XCTAssertFalse(
      c.connect(at: 0, fastOpen: .requestCookie, data: [1][...]) { _ in true })
    c = connection()
    XCTAssertFalse(
      c.connect(at: 0, fastOpen: .cookie([1, 2, 3]), data: [1][...]) { _ in true })
    c = connection()
    XCTAssertFalse(
      c.connect(
        at: 0, fastOpen: .cookie(cookie), data: Array(repeating: 0, count: 537)[...]
      ) { _ in true })
    XCTAssertEqual(c.state, .idle)
  }
}
