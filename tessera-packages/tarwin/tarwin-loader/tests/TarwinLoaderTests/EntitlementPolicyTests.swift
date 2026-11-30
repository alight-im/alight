import TarwinLoader
import XCTest

final class EntitlementPolicyTests: XCTestCase {
  private func within(_ grants: String, _ policy: String) -> Bool {
    Array(grants.utf8).withUnsafeBytes { g in
      Array(policy.utf8).withUnsafeBytes { p in
        entitlementGrantsWithinPolicy(g, authorizedEntitlements: p)
      }
    }
  }

  func testGrantsMustBeSubsetOfIndependentCanonicalPolicy() {
    XCTAssertTrue(within("[]", "[]"))
    XCTAssertTrue(within("[]", "[\"tessera.network.client\"]"))
    XCTAssertTrue(within(
      "[\"tessera.network.client\"]",
      "[\"tessera.network.client\",\"tessera.network.server\"]"))
    XCTAssertTrue(within(
      "[\"tessera.network.client\",\"tessera.network.server\"]",
      "[\"tessera.network.client\",\"tessera.network.server\"]"))
    XCTAssertFalse(within(
      "[\"tessera.network.server\"]",
      "[\"tessera.network.client\"]"))
    XCTAssertFalse(within(
      "[\"tessera.network.client\",\"tessera.network.server\"]",
      "[\"tessera.network.client\"]"))
  }

  func testMalformedOrNoncanonicalArraysReject() {
    for input in [
      "", "[", "]", "[\"a\",]", "[,\"a\"]", "[\"a\" \"b\"]", "[\"b\",\"a\"]",
      "[\"a\",\"a\"]", "[\"\"]", "[\"\\q\"]", "[\"a\"]",
    ] where input != "[\"a\"]" {
      XCTAssertFalse(within(input, "[\"a\"]"), input)
    }
    XCTAssertFalse(within("[\"a\"]", "[\"b\",\"a\"]"))
    XCTAssertFalse(within("[\"a\"]", "[\"a\",\"a\"]"))
    XCTAssertFalse(within("[\"a\"]", "[] trailing"))
  }

  func testEscapedNamesCompareByDecodedStringBytes() {
    XCTAssertTrue(within("[\"a\\u0001b\"]", "[\"a\\u0001b\"]"))
    XCTAssertTrue(within("[\"a\\\"b\"]", "[\"a\\\"b\"]"))
    XCTAssertFalse(within("[\"a\\u0001b\"]", "[\"a\\u0002b\"]"))
  }
}
