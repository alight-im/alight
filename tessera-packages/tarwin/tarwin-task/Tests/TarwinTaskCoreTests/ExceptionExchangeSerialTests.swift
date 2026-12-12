import TarwinTaskCore
import XCTest

final class ExceptionExchangeSerialTests: XCTestCase {
  func testZeroIsNotAFreshExceptionExchangeSerial() {
    if case .some = ExceptionExchangeSerialIssuer(first: 0) {
      XCTFail("zero first serial was accepted")
    }
  }

  func testSerialsAreNonzeroMonotonicAndIssuedExactlyOnce() {
    guard var issuer = ExceptionExchangeSerialIssuer(first: 41) else {
      return XCTFail("nonzero first serial refused")
    }
    XCTAssertFalse(issuer.exhausted)
    XCTAssertEqual(issuer.issue(), .issued(41))
    XCTAssertEqual(issuer.issue(), .issued(42))
    XCTAssertEqual(issuer.issue(), .issued(43))
    XCTAssertFalse(issuer.exhausted)
  }

  func testSerialsExhaustWithoutWrappingAtUInt64Max() {
    guard var issuer = ExceptionExchangeSerialIssuer(first: UInt64.max - 1) else {
      return XCTFail("near-end nonzero first serial refused")
    }
    XCTAssertEqual(issuer.issue(), .issued(UInt64.max - 1))
    XCTAssertFalse(issuer.exhausted)
    XCTAssertEqual(issuer.issue(), .issued(UInt64.max))
    XCTAssertTrue(issuer.exhausted)
    XCTAssertEqual(issuer.issue(), .exhausted)
    XCTAssertEqual(issuer.issue(), .exhausted)
    XCTAssertTrue(issuer.exhausted)
  }

  func testAnIssuerBeginningAtTheFinalSerialIssuesItOnceThenCloses() {
    guard var issuer = ExceptionExchangeSerialIssuer(first: UInt64.max) else {
      return XCTFail("final nonzero serial refused")
    }
    XCTAssertEqual(issuer.issue(), .issued(UInt64.max))
    XCTAssertEqual(issuer.issue(), .exhausted)
  }
}
