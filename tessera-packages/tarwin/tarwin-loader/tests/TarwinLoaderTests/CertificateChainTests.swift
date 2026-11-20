import TarwinLoader
import XCTest

final class CertificateChainTests: XCTestCase {
  private func parse(_ text: String) -> CertificateChainJSON? {
    Array(text.utf8).withUnsafeBytes { CertificateChainJSON($0) }
  }

  func testValidatesExactChainObjectAndCommonRoot() {
    let text = #"{"ed25519":["AQ==","Ag=="],"mldsa65":["Aw==","Ag=="]}"#
    let chain = try! XCTUnwrap(parse(text))
    let bytes = Array(text.utf8)
    XCTAssertEqual(String(decoding: bytes[chain.ed25519Leaf], as: UTF8.self), "AQ==")
    XCTAssertEqual(String(decoding: bytes[chain.ed25519Root], as: UTF8.self), "Ag==")
    XCTAssertEqual(String(decoding: bytes[chain.mldsa65Leaf], as: UTF8.self), "Aw==")
    XCTAssertEqual(String(decoding: bytes[chain.mldsa65Root], as: UTF8.self), "Ag==")
  }

  func testRejectsMalformedOrNoncanonicalChainObjects() {
    let valid = #"{"ed25519":["AQ==","Ag=="],"mldsa65":["Aw==","Ag=="]}"#
    for text in [
      #"{"mldsa65":["Aw==","Ag=="],"ed25519":["AQ==","Ag=="]}"#,
      #"{"ed25519":[],"mldsa65":["Aw==","Ag=="]}"#,
      #"{"ed25519":["AQ==","Ag=="],"mldsa65":[]}"#,
      #"{"ed25519":["AQ==","Ag=="],"mldsa65":["Aw==","AA=="]}"#,
      #"{"ed25519":["AR==","Ag=="],"mldsa65":["Aw==","Ag=="]}"#,
      #"{"ed25519":["AQ==","Ag=="],"mldsa65":["Aw==","Ag=="],"x":[]}"#,
      #"{"ed25519":["AQ==","Ag=="],"mldsa65":["Aw==","Ag=="]} "#,
      #"{"ed25519":["AQ==","Ag=="],"mldsa65":["Aw==","Ag=="]"#,
      #"{"ed25519":["AQ= =","Ag=="],"mldsa65":["Aw==","Ag=="]}"#,
      #"{"ed25519":["AQ==","Ag=="],"mldsa65":["Aw=","Ag=="]}"#,
    ] {
      XCTAssertNil(parse(text), text)
    }
    XCTAssertNotNil(parse(valid))
  }

  func testPaddingMustUseCanonicalZeroBits() {
    XCTAssertNotNil(parse(#"{"ed25519":["AQI=","Ag=="],"mldsa65":["Aw==","Ag=="]}"#))
    XCTAssertNil(parse(#"{"ed25519":["AQJ=","Ag=="],"mldsa65":["Aw==","Ag=="]}"#))
    XCTAssertNotNil(parse(#"{"ed25519":["AAAA","Ag=="],"mldsa65":["Aw==","Ag=="]}"#))
    XCTAssertNil(parse(#"{"ed25519":["A=AA","Ag=="],"mldsa65":["Aw==","Ag=="]}"#))
  }
}
