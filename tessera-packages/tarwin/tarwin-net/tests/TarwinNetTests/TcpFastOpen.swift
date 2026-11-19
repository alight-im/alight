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
