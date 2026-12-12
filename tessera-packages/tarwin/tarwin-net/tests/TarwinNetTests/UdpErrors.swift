import TarwinNetIPv6
import XCTest

@testable import TarwinNet

final class UdpErrorsTests: XCTestCase {
  func testIcmpErrorClassesFollowTheSocketSurface() {
    for kind in [IcmpErrorKind.protocolUnreachable, .portUnreachable, .administrativelyProhibited] {
      XCTAssertEqual(udpIcmpErrorClass(family: .v4, kind: kind), .fatal)
      XCTAssertEqual(udpIcmpErrorClass(family: .v6, kind: kind), .fatal)
    }
    for kind in [IcmpErrorKind.networkUnreachable, .hostUnreachable, .timeExceeded] {
      XCTAssertEqual(udpIcmpErrorClass(family: .v4, kind: kind), .extended)
      XCTAssertEqual(udpIcmpErrorClass(family: .v6, kind: kind), .extended)
    }
    XCTAssertEqual(udpIcmpErrorClass(family: .v4, kind: .fragmentationNeeded(mtu: 1400)), .pathMtu)
    for code in [UInt8(6), 7, 8, 14, 15] {
      XCTAssertEqual(udpIcmpErrorClass(family: .v4, kind: .other(code)), .fatal)
    }
    for code in [UInt8(0), 1, 2, 3, 4, 5, 9, 13] {
      XCTAssertEqual(udpIcmpErrorClass(family: .v4, kind: .other(code)), .extended)
    }
    XCTAssertEqual(udpIcmpErrorClass(family: .v6, kind: .other(2)), .extended)
    for code in [UInt8(0), 1, 3, 4, 5, 6] {
      XCTAssertEqual(udpIcmpErrorClass(family: .v6, kind: .other(code)), .fatal)
    }
  }
}
