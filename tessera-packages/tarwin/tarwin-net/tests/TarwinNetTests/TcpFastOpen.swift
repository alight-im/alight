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
    guard case .pending = input(&l, syn(500, [1, 2, 3], cookie: cookie), emitted: &emitted)
    else { return XCTFail() }
    XCTAssertEqual(emitted.count, 1)
    XCTAssertEqual(emitted[0].ack, 504)
    XCTAssertNil(emitted[0].options.fastOpenCookie)

    let completion = tcpSegment(wire(504, [], flags: 16, ack: 78))!
    guard case .established(var connection) = input(&l, completion, emitted: &emitted)
    else { return XCTFail() }
    var bytes: [UInt8] = []
    XCTAssertEqual(
      connection.read(upTo: 10) {
        bytes += $0
        return true
      }, 3)
    XCTAssertEqual(bytes, [1, 2, 3])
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
    guard case .pending = input(&l, syn(500, [1, 2, 3], cookie: cookie), emitted: &emitted)
    else { return XCTFail() }
    XCTAssertEqual(emitted[0].ack, 503)

    let completion = tcpSegment(wire(503, [3], flags: 16, ack: 78))!
    guard case .established(var connection) = input(&l, completion, emitted: &emitted)
    else { return XCTFail() }
    var bytes: [UInt8] = []
    // The two-byte receive window is full of accepted SYN data, so the
    // suffix in the completing ACK is flow-controlled rather than lost.
    XCTAssertEqual(
      connection.read(upTo: 10) {
        bytes += $0
        return true
      }, 2)
    XCTAssertEqual(bytes, [1, 2])
    let retransmission = tcpSegment(wire(503, [3], flags: 16, ack: 78))!
    XCTAssertTrue(connection.input(retransmission, at: 101, admit: { _ in true }))
    bytes = []
    XCTAssertEqual(
      connection.read(upTo: 10) {
        bytes += $0
        return true
      }, 1)
    XCTAssertEqual(bytes, [3])
  }
}
