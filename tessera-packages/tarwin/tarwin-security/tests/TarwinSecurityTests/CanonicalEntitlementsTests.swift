import XCTest

@testable import TarwinSecurity

final class CanonicalEntitlementsTests: XCTestCase {
  private func withIndex<Result>(
    _ spelling: String, _ body: (CanonicalEntitlementIndex?) -> Result
  ) -> Result {
    let bytes = Array(spelling.utf8)
    var ranges = [Range<Int>](
      repeating: 0..<0,
      count: CanonicalEntitlementIndex.nameStorageCapacity(forCanonicalByteCount: bytes.count))
    return bytes.withUnsafeBytes { raw in
      ranges.withUnsafeMutableBufferPointer { storage in
        body(CanonicalEntitlementIndex(canonicalJSON: raw, nameStorage: storage))
      }
    }
  }

  private func contains(_ index: CanonicalEntitlementIndex, _ name: String) -> Bool {
    Array(name.utf8).withUnsafeBufferPointer { index.contains(utf8Name: $0) }
  }

  private func ember(
    _ name: String, signed: CanonicalEntitlementIndex, ceiling: CanonicalEntitlementIndex
  ) -> Bool {
    Array(name.utf8).withUnsafeBufferPointer {
      emberEntitlementGranted(exactUtf8Name: $0, signed: signed, jobCeiling: ceiling)
    }
  }

  func testCanonicalArrayIndexesExactDecodedNames() {
    withIndex(
      "[\"tessera.ember.gpu\",\"tessera.network.client\",\"tessera.network.server\"]"
    ) { optional in
      let grants = optional!
      XCTAssertTrue(contains(grants, "tessera.network.client"))
      XCTAssertTrue(contains(grants, "tessera.ember.gpu"))
      XCTAssertFalse(contains(grants, "tessera.network"))
      XCTAssertFalse(contains(grants, "tessera.network.client.extra"))
      XCTAssertFalse(contains(grants, "tessera.ember"))
    }

    withIndex("[\"a\\u0001b\",\"a\\\"b\"]") { optional in
      let escaped = optional!
      XCTAssertTrue(contains(escaped, "a\u{1}b"))
      XCTAssertTrue(contains(escaped, "a\"b"))
      XCTAssertFalse(contains(escaped, "a\u{2}b"))
    }
  }

  func testMalformedOrNoncanonicalArraysReject() {
    for spelling in [
      "", "[", "]", "[\"a\",]", "[,\"a\"]", "[\"a\" \"b\"]", "[\"b\",\"a\"]",
      "[\"a\",\"a\"]", "[\"\"]", "[\"\\q\"]", "[\"a\\/b\"]", "[\"a\\u0061\"]",
    ] {
      withIndex(spelling) { index in
        XCTAssertNil(index, spelling)
      }
    }
  }

  func testFixedKernelEntitlementMaskUsesOnlyExactSection25Names() {
    withIndex(
      "[\"tessera.hypervisor\",\"tessera.memory.extended-limit\","
        + "\"tessera.network.client\",\"tessera.network.local\",\"tessera.network.server\","
        + "\"tessera.network.vpn\",\"tessera.scheduling.realtime\",\"tessera.tir.dynamic\"]"
    ) { optional in
      let grants = optional!
      let mask = kernelEntitlementMask(grants)
      for entitlement in [
        KernelEntitlement.dynamicTIR, .networkClient, .networkServer, .networkLocal,
        .networkVPN, .hypervisor, .realtimeScheduling, .extendedMemoryLimit,
      ] {
        XCTAssertTrue(KernelEntitlements(mask: mask).contains(entitlement), "\(entitlement)")
      }
      XCTAssertFalse(KernelEntitlements(mask: mask).contains(.driver))
    }

    withIndex("[\"tessera.network.client\",\"tessera.network.client.extra\"]") { optional in
      let partial = optional!
      XCTAssertEqual(
        kernelEntitlementMask(partial), UInt64(1) << KernelEntitlement.networkClient.rawValue)
    }
  }

  func testEmberQueryRequiresExactNameInSignedGrantsAndJobCeiling() {
    withIndex("[\"tessera.ember.gpu\",\"tessera.ember.npu\"]") { signedOptional in
      withIndex("[\"tessera.ember.gpu\"]") { ceilingOptional in
        let signed = signedOptional!
        let ceiling = ceilingOptional!
        XCTAssertTrue(ember("tessera.ember.gpu", signed: signed, ceiling: ceiling))
        XCTAssertFalse(ember("tessera.ember.npu", signed: signed, ceiling: ceiling))
        XCTAssertFalse(ember("tessera.ember", signed: signed, ceiling: ceiling))
        XCTAssertFalse(ember("tessera.ember.", signed: signed, ceiling: ceiling))
        XCTAssertFalse(ember("tessera.ember.gpu.extra", signed: signed, ceiling: ceiling))
        XCTAssertFalse(ember("tessera.network.client", signed: signed, ceiling: ceiling))
      }
    }
  }

  func testSubsetUsesTheSameCanonicalIndexAsRuntimeQueries() {
    withIndex("[\"a\\u0001b\",\"tessera.network.client\"]") { grantsOptional in
      withIndex("[\"a\\u0001b\",\"tessera.network.client\",\"tessera.network.server\"]") {
        policyOptional in
        let grants = grantsOptional!
        let policy = policyOptional!
        XCTAssertTrue(grants.isSubset(of: policy))
        XCTAssertFalse(policy.isSubset(of: grants))
      }
    }
  }

  func testAdmissionSubsetCursorAllocatesNoIndex() {
    Array("[\"a\\u0001b\"]".utf8).withUnsafeBytes { grants in
      Array("[\"a\\u0001b\",\"tessera.network.client\"]".utf8).withUnsafeBytes { policy in
        XCTAssertTrue(
          canonicalEntitlementArraysSubset(grants: grants, authorizedEntitlements: policy))
      }
    }
    Array("[\"a\"]".utf8).withUnsafeBytes { grants in
      Array("[\"a\",]".utf8).withUnsafeBytes { policy in
        XCTAssertFalse(
          canonicalEntitlementArraysSubset(grants: grants, authorizedEntitlements: policy))
      }
    }
  }
}
