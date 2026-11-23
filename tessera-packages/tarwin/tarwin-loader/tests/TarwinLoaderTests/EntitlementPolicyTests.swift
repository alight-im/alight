import TarwinLoader
import TarwinSecurity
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

  private func admitted(_ grants: String, profile: UInt8, policy: String) -> KernelEntitlements? {
    Array(grants.utf8).withUnsafeBytes { g in
      Array(policy.utf8).withUnsafeBytes { p in
        admittedKernelEntitlements(g, profile: profile, authorizedEntitlements: p)
      }
    }
  }

  func testAdmittedEntitlementsAreTheSignedNoteWithinPolicy() {
    let policy =
      "[\"tessera.driver\",\"tessera.hypervisor\",\"tessera.network.client\","
      + "\"tessera.network.raw\",\"tessera.thread.realtime\"]"
    let granted = admitted(
      "[\"tessera.hypervisor\",\"tessera.thread.realtime\"]", profile: 0, policy: policy)
    XCTAssertEqual(granted?.contains(.hypervisor), true)
    XCTAssertEqual(granted?.contains(.realtimeScheduling), true)
    // Authorized by the policy but not claimed by the image: not granted.
    XCTAssertEqual(granted?.contains(.driver), false)
    XCTAssertEqual(granted?.contains(.networkClient), false)
    XCTAssertEqual(admitted("[]", profile: 0, policy: policy)?.mask, 0)
    // Claimed beyond the policy: the image is refused, not narrowed.
    XCTAssertNil(admitted("[\"tessera.tir.dynamic\"]", profile: 0, policy: policy))
  }

  func testRawNetworkClaimAdmitsOnlyASystemImage() {
    let note = "[\"tessera.network.client\",\"tessera.network.raw\"]"
    XCTAssertEqual(admitted(note, profile: 1, policy: note)?.contains(.networkRaw), true)
    // Even a policy that authorizes it cannot give it to another profile.
    for profile: UInt8 in [0, 2, 3] {
      XCTAssertNil(admitted(note, profile: profile, policy: note), "\(profile)")
    }
    // A profile byte the wire does not define admits nothing.
    XCTAssertNil(admitted("[]", profile: 4, policy: "[]"))
  }

  func testDriverClaimAdmitsOnlySystemAndDriverImages() {
    let note = "[\"tessera.driver\"]"
    for profile: UInt8 in [1, 2] {
      XCTAssertEqual(
        admitted(note, profile: profile, policy: note)?.contains(.driver), true, "\(profile)")
    }
    // A policy that authorizes it cannot give it to an application or the kernel image.
    for profile: UInt8 in [0, 3] {
      XCTAssertNil(admitted(note, profile: profile, policy: note), "\(profile)")
    }
  }
}
