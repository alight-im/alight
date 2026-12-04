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

  private func kmetal(
    _ name: String, signed: CanonicalEntitlementIndex, ceiling: CanonicalEntitlementIndex
  ) -> Bool {
    Array(name.utf8).withUnsafeBufferPointer {
      kmetalEntitlementGranted(exactUtf8Name: $0, signed: signed, jobCeiling: ceiling)
    }
  }

  func testCanonicalArrayIndexesExactDecodedNames() {
    withIndex(
      "[\"tessera.kmetal.render\",\"tessera.network.client\",\"tessera.network.server\"]"
    ) { optional in
      let grants = optional!
      XCTAssertTrue(contains(grants, "tessera.network.client"))
      XCTAssertTrue(contains(grants, "tessera.kmetal.render"))
      XCTAssertFalse(contains(grants, "tessera.network"))
      XCTAssertFalse(contains(grants, "tessera.network.client.extra"))
      XCTAssertFalse(contains(grants, "tessera.kmetal"))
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

  private func translation(
    _ spelling: String, profile: SignedImageProfile
  ) -> KernelEntitlementTranslation {
    Array(spelling.utf8).withUnsafeBytes {
      kernelEntitlementTranslation(canonicalJSON: $0, profile: profile)
    }
  }

  private func granted(_ spelling: String, profile: SignedImageProfile) -> KernelEntitlements? {
    guard case .granted(let entitlements) = translation(spelling, profile: profile) else {
      return nil
    }
    return entitlements
  }

  func testFixedKernelEntitlementMaskUsesOnlyExactSection25Names() {
    let all =
      "[\"tessera.hypervisor\",\"tessera.memory.extended-limit\","
      + "\"tessera.network.client\",\"tessera.network.local\",\"tessera.network.server\","
      + "\"tessera.network.vpn\",\"tessera.scheduling.realtime\",\"tessera.tir.dynamic\"]"
    let everyAppEntitlement: [KernelEntitlement] = [
      .dynamicTIR, .networkClient, .networkServer, .networkLocal, .networkVPN, .hypervisor,
      .realtimeScheduling, .extendedMemoryLimit,
    ]
    let entitlements = granted(all, profile: .app)
    for entitlement in everyAppEntitlement {
      XCTAssertEqual(entitlements?.contains(entitlement), true, "\(entitlement)")
    }
    XCTAssertEqual(entitlements?.contains(.networkRaw), false)
    XCTAssertEqual(entitlements?.contains(.driver), false)
    // The indexed form reads the same note the same way.
    withIndex(all) { XCTAssertEqual(kernelEntitlementMask($0!, profile: .app), entitlements?.mask) }

    // A longer name that begins with a governed one grants nothing more.
    let partial = granted(
      "[\"tessera.network.client\",\"tessera.network.client.extra\"]", profile: .app)
    XCTAssertEqual(partial?.contains(.networkClient), true)
    for entitlement in everyAppEntitlement where entitlement != .networkClient {
      XCTAssertEqual(partial?.contains(entitlement), false, "\(entitlement)")
    }
    // Names the kernel does not enforce set no bit and are not an error.
    XCTAssertEqual(granted("[\"tessera.camera\",\"tessera.kmetal.unknown\"]", profile: .app)?.mask, 0)
    XCTAssertEqual(granted("[]", profile: .app)?.mask, 0)
  }

  func testKMetalEntitlementNamesTranslateToTheirOperationBits() {
    let note =
      "[\"tessera.kmetal.compute\",\"tessera.kmetal.low-latency-present\","
      + "\"tessera.kmetal.performance\",\"tessera.kmetal.protected\","
      + "\"tessera.kmetal.render\",\"tessera.kmetal.video-decode\","
      + "\"tessera.kmetal.video-encode\"]"
    let entitlements = granted(note, profile: .app)
    for entitlement in [
      KernelEntitlement.kmetalRender, .kmetalCompute, .kmetalVideoDecode,
      .kmetalVideoEncode, .kmetalProtected, .kmetalLowLatencyPresent, .kmetalPerformance,
    ] {
      XCTAssertEqual(entitlements?.contains(entitlement), true, "\(entitlement)")
    }
    XCTAssertEqual((entitlements?.mask ?? 0) & 0xffff_ffff_0000_0000, 0x0000_007f_0000_0000)
    withIndex(note) { XCTAssertEqual(kernelEntitlementMask($0!, profile: .app), entitlements?.mask) }

    // A job ceiling bit intersection removes the operation even when the
    // signed image carries it.
    XCTAssertTrue(
      entitlementGranted(
        .kmetalRender, signedMask: entitlements?.mask ?? 0,
        jobCeiling: UInt64(1) << KernelEntitlement.kmetalRender.rawValue))
    XCTAssertFalse(entitlementGranted(.kmetalRender, signedMask: entitlements?.mask ?? 0, jobCeiling: 0))

    // Unknown or partially matching KMetal names grant no operation bit.
    XCTAssertEqual(granted("[\"tessera.kmetal\"]", profile: .app)?.mask, 0)
    XCTAssertEqual(granted("[\"tessera.kmetal.render.extra\"]", profile: .app)?.mask, 0)
    XCTAssertEqual(granted("[\"tessera.kmetal.unknown\"]", profile: .app)?.mask, 0)
  }

  func testEveryGovernedNameIsReadFromOneNoteAmongOthers() {
    // Ungoverned names before, between and after the governed ones.
    let note =
      "[\"a\",\"tessera.driver\",\"tessera.hypervisor\","
      + "\"tessera.kmetal.compute\",\"tessera.kmetal.low-latency-present\","
      + "\"tessera.kmetal.performance\",\"tessera.kmetal.protected\","
      + "\"tessera.kmetal.render\",\"tessera.kmetal.video-decode\","
      + "\"tessera.kmetal.video-encode\",\"tessera.memory.extended-limit\","
      + "\"tessera.network.client\",\"tessera.network.local\",\"tessera.network.raw\","
      + "\"tessera.network.server\",\"tessera.network.vpn\",\"tessera.power.wake\","
      + "\"tessera.power.wakelock\",\"tessera.scheduling.realtime\","
      + "\"tessera.thread.realtime\",\"tessera.tir.dynamic\",\"z\"]"
    let entitlements = granted(note, profile: .system)
    for entitlement in [
      KernelEntitlement.dynamicTIR, .networkClient, .networkServer, .networkLocal, .networkVPN,
      .networkRaw, .hypervisor, .realtimeScheduling, .extendedMemoryLimit, .driver,
      .powerWake, .powerWakeLock, .kmetalRender, .kmetalCompute, .kmetalVideoDecode,
      .kmetalVideoEncode, .kmetalProtected, .kmetalLowLatencyPresent, .kmetalPerformance,
    ] {
      XCTAssertEqual(entitlements?.contains(entitlement), true, "\(entitlement)")
    }
    withIndex(note) {
      XCTAssertEqual(kernelEntitlementMask($0!, profile: .system), entitlements?.mask)
    }
    // Each governed name alone, after an ungoverned one, sets exactly one bit.
    for name in [
      "tessera.driver", "tessera.hypervisor", "tessera.kmetal.compute",
      "tessera.kmetal.low-latency-present", "tessera.kmetal.performance",
      "tessera.kmetal.protected", "tessera.kmetal.render", "tessera.kmetal.video-decode",
      "tessera.kmetal.video-encode", "tessera.memory.extended-limit",
      "tessera.network.client", "tessera.network.local", "tessera.network.raw",
      "tessera.network.server", "tessera.network.vpn", "tessera.power.wake",
      "tessera.power.wakelock", "tessera.scheduling.realtime",
      "tessera.thread.realtime", "tessera.tir.dynamic",
    ] {
      let mask = granted("[\"a\",\"\(name)\"]", profile: .system)?.mask ?? 0
      XCTAssertEqual(mask.nonzeroBitCount, 1, name)
      XCTAssertNotEqual(mask & (entitlements?.mask ?? 0), 0, name)
    }
  }

  func testPowerNamesGrantWakeSourcesAndSystemWakeLocksSeparately() {
    // TW-038. "tessera.power.wake" is a byte prefix of the other name: each
    // must be read whole, alone and together, in any profile.
    for profile in [SignedImageProfile.app, .system, .driver] {
      let wake = granted("[\"tessera.power.wake\"]", profile: profile)?.mask
      let lock = granted("[\"tessera.power.wakelock\"]", profile: profile)?.mask
      let both = granted(
        "[\"tessera.power.wake\",\"tessera.power.wakelock\"]", profile: profile)?.mask
      XCTAssertNotNil(wake)
      XCTAssertNotNil(lock)
      XCTAssertEqual(both, (wake ?? 0) | (lock ?? 0))
      XCTAssertTrue(wakeSourcePermitted(signedMask: wake ?? 0, jobCeiling: ~0))
      XCTAssertFalse(systemWakeLockPermitted(signedMask: wake ?? 0, jobCeiling: ~0))
      XCTAssertTrue(systemWakeLockPermitted(signedMask: lock ?? 0, jobCeiling: ~0))
      XCTAssertFalse(wakeSourcePermitted(signedMask: lock ?? 0, jobCeiling: ~0))
      XCTAssertTrue(wakeSourcePermitted(signedMask: both ?? 0, jobCeiling: ~0))
      XCTAssertTrue(systemWakeLockPermitted(signedMask: both ?? 0, jobCeiling: ~0))
      // The job ceiling bounds each grant.
      XCTAssertFalse(wakeSourcePermitted(signedMask: both ?? 0, jobCeiling: lock ?? 0))
      XCTAssertFalse(systemWakeLockPermitted(signedMask: both ?? 0, jobCeiling: wake ?? 0))
      withIndex("[\"tessera.power.wake\",\"tessera.power.wakelock\"]") {
        XCTAssertEqual(kernelEntitlementMask($0!, profile: profile), both)
      }
    }
    // Near names grant neither.
    for name in ["tessera.power", "tessera.power.wak", "tessera.power.wakelocks",
      "tessera.power.wake.lock", "tessera.power.Wake"] {
      let mask = granted("[\"\(name)\"]", profile: .system)?.mask ?? ~0
      XCTAssertFalse(wakeSourcePermitted(signedMask: mask, jobCeiling: ~0), name)
      XCTAssertFalse(systemWakeLockPermitted(signedMask: mask, jobCeiling: ~0), name)
    }
    // No grant, no authority.
    XCTAssertFalse(wakeSourcePermitted(signedMask: 0, jobCeiling: ~0))
    XCTAssertFalse(systemWakeLockPermitted(signedMask: 0, jobCeiling: ~0))
  }

  func testEitherRealtimeNameGrantsTheDeadlineClass() {
    for spelling in [
      "[\"tessera.scheduling.realtime\"]", "[\"tessera.thread.realtime\"]",
      "[\"tessera.scheduling.realtime\",\"tessera.thread.realtime\"]",
    ] {
      let mask = granted(spelling, profile: .app)?.mask
      XCTAssertNotNil(mask, spelling)
      XCTAssertTrue(
        deadlineSchedulingPermitted(signedMask: mask ?? 0, jobCeiling: ~0), spelling)
      withIndex(spelling) { XCTAssertEqual(kernelEntitlementMask($0!, profile: .app), mask) }
    }
    let other = granted("[\"tessera.thread.realtimes\"]", profile: .app)?.mask
    XCTAssertFalse(deadlineSchedulingPermitted(signedMask: other ?? ~0, jobCeiling: ~0))
  }

  func testRawNetworkEntitlementIsReadOnlyFromSystemImages() {
    let note = "[\"tessera.network.client\",\"tessera.network.raw\"]"
    let system = granted(note, profile: .system)
    XCTAssertEqual(system?.contains(.networkRaw), true)
    XCTAssertTrue(
      networkEndpointCreationPermitted(.raw, signedMask: system?.mask ?? 0, jobCeiling: ~0))
    XCTAssertFalse(networkEndpointCreationPermitted(.raw, signedMask: system?.mask ?? 0, jobCeiling: 0))
    for profile in [SignedImageProfile.app, .driver, .kernel] {
      XCTAssertEqual(translation(note, profile: profile), .notPermittedForProfile, "\(profile)")
      withIndex(note) { XCTAssertNil(kernelEntitlementMask($0!, profile: profile)) }
    }
    // Client authority alone never opens a raw endpoint.
    let client = granted("[\"tessera.network.client\"]", profile: .system)
    XCTAssertFalse(
      networkEndpointCreationPermitted(.raw, signedMask: client?.mask ?? ~0, jobCeiling: ~0))
  }

  func testDriverEntitlementAloneAdmitsDriverMemoryOperations() {
    let driver = granted("[\"tessera.driver\"]", profile: .driver)
    XCTAssertTrue(driverMemoryOperationPermitted(signedMask: driver?.mask ?? 0, jobCeiling: ~0))
    XCTAssertFalse(driverMemoryOperationPermitted(signedMask: driver?.mask ?? 0, jobCeiling: 0))
    let others = granted(
      "[\"tessera.hypervisor\",\"tessera.network.client\",\"tessera.tir.dynamic\"]",
      profile: .driver)
    XCTAssertFalse(driverMemoryOperationPermitted(signedMask: others?.mask ?? ~0, jobCeiling: ~0))
  }

  func testDriverEntitlementIsReadOnlyFromSystemAndDriverImages() {
    let note = "[\"tessera.driver\",\"tessera.network.client\"]"
    for profile in [SignedImageProfile.system, .driver] {
      let mask = granted(note, profile: profile)?.mask
      XCTAssertTrue(
        driverMemoryOperationPermitted(signedMask: mask ?? 0, jobCeiling: ~0), "\(profile)")
      withIndex(note) { XCTAssertEqual(kernelEntitlementMask($0!, profile: profile), mask) }
    }
    // Another image that claims it is refused whole, not run without it.
    for profile in [SignedImageProfile.app, .kernel] {
      XCTAssertEqual(translation(note, profile: profile), .notPermittedForProfile, "\(profile)")
      withIndex(note) { XCTAssertNil(kernelEntitlementMask($0!, profile: profile)) }
    }
    // An application without the claim is still read, and holds no driver authority.
    let app = granted("[\"tessera.network.client\"]", profile: .app)
    XCTAssertNotNil(app)
    XCTAssertFalse(driverMemoryOperationPermitted(signedMask: app?.mask ?? ~0, jobCeiling: ~0))
  }

  func testTranslationRefusesMalformedNotes() {
    for spelling in ["", "[", "[\"b\",\"a\"]", "[\"a\",\"a\"]", "[\"tessera.driver\",]"] {
      XCTAssertEqual(translation(spelling, profile: .system), .malformed, spelling)
    }
    // A malformed tail is malformed even after a name the profile may not carry.
    XCTAssertEqual(
      translation("[\"tessera.network.raw\",\"a\"]", profile: .app), .malformed)
  }

  func testKMetalQueryRequiresExactGovernedNameInSignedGrantsAndJobCeiling() {
    withIndex("[\"tessera.kmetal.compute\",\"tessera.kmetal.render\"]") { signedOptional in
      withIndex("[\"tessera.kmetal.render\"]") { ceilingOptional in
        let signed = signedOptional!
        let ceiling = ceilingOptional!
        XCTAssertTrue(kmetal("tessera.kmetal.render", signed: signed, ceiling: ceiling))
        XCTAssertFalse(kmetal("tessera.kmetal.compute", signed: signed, ceiling: ceiling))
        XCTAssertFalse(kmetal("tessera.kmetal", signed: signed, ceiling: ceiling))
        XCTAssertFalse(kmetal("tessera.kmetal.", signed: signed, ceiling: ceiling))
        XCTAssertFalse(kmetal("tessera.kmetal.render.extra", signed: signed, ceiling: ceiling))
        XCTAssertFalse(kmetal("tessera.kmetal.unknown", signed: signed, ceiling: ceiling))
        XCTAssertFalse(kmetal("tessera.network.client", signed: signed, ceiling: ceiling))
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
