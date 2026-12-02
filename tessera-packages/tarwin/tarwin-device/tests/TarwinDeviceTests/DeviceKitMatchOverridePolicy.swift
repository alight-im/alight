import XCTest
@testable import TarwinDeviceKit

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

final class DeviceKitMatchOverridePolicyTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var time = timespec()
    clock_gettime(CLOCK_MONOTONIC, &time)
    return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
  }

  private func registryWithNode(_ id: UInt64 = 7) -> DeviceKitRegistry {
    var registry = DeviceKitRegistry()!
    XCTAssertNil(
      registry.insert(
        id: id, stableID: StableNodeID(high: 0, low: id), name: "device", provider: 0,
        properties: [:]))
    return registry
  }

  private func candidate(_ name: String, keys: [(String, MatchForm)], score: UInt16) -> MatchCandidate {
    MatchCandidate(
      package: name, driver: name,
      dictionary: MatchDictionary(forms: keys, score: score)!,
      driverAPI: DriverAPIVersion(year: 26, month: 11)!)
  }

  func testRecordedOverrideChangesMatchingAndIsLoggedAtomically() {
    var events: [DeviceKitLogEvent] = []
    var registry = DeviceKitRegistry(reportLog: { events.append($0) })!
    XCTAssertNil(
      registry.insert(
        id: 7, stableID: StableNodeID(high: 0, low: 7), name: "device", provider: 0,
        properties: [:]))
    events.removeAll()

    let policy: [MatchOverride] = [
      .exclude(package: "bad", driver: "bad"),
      .pin(package: "generic", driver: "generic"),
      .preferGeneric,
    ]
    XCTAssertNil(
      registry.setMatchOverrides(
        node: 7, origin: .developerModeUser, overrides: policy))
    XCTAssertEqual(registry.matchOverridePolicy(for: 7)?.origin, .developerModeUser)
    XCTAssertEqual(registry.matchOverrides(for: 7), policy)

    XCTAssertEqual(events.count, 1)
    XCTAssertEqual(events[0].category, .match)
    XCTAssertEqual(events[0].node, 7)
    guard case .matchOverrideChange(let previous, let current) = events[0].payload else {
      XCTFail("expected an override-change event")
      return
    }
    XCTAssertNil(previous)
    XCTAssertEqual(current?.overrides, policy)

    let vendor = candidate(
      "vendor", keys: [
        ("pci.vendor", .scalar(.u64(1))), ("pci.device", .scalar(.u64(2))),
      ], score: 900)
    let generic = candidate(
      "generic", keys: [("pci.class", .scalar(.u64(3)))], score: 100)
    let bad = candidate(
      "bad", keys: [("pci.class", .scalar(.u64(3)))], score: 1)
    let ranked = rankedCandidates(
      for: ["pci.vendor": .u64(1), "pci.device": .u64(2), "pci.class": .u64(3)],
      among: [bad, generic, vendor], windowEnd: DriverAPIVersion(year: 26, month: 11)!)
    XCTAssertEqual(applyOverrides(ranked, overrides: registry.matchOverrides(for: 7)).map(\.package), ["generic"])
  }

  func testInvalidReplacementIsRejectedWithoutDisturbingCommittedPolicy() {
    var registry = registryWithNode()
    let original: [MatchOverride] = [.pin(package: "good", driver: "good")]
    XCTAssertNil(
      registry.setMatchOverrides(node: 7, origin: .certifiedDevicePolicy, overrides: original))

    XCTAssertEqual(
      registry.setMatchOverrides(
        node: 7, origin: .developerModeUser,
        overrides: [
          .pin(package: "one", driver: "one"),
          .pin(package: "two", driver: "two"),
        ]),
      .multiplePins)
    XCTAssertEqual(registry.matchOverrides(for: 7), original)

    XCTAssertEqual(
      registry.setMatchOverrides(
        node: 7, origin: .developerModeUser,
        overrides: [
          .pin(package: "same", driver: "same"),
          .exclude(package: "same", driver: "same"),
        ]),
      .conflictingPinAndExclusion)
    XCTAssertEqual(registry.matchOverrides(for: 7), original)

    XCTAssertEqual(
      registry.setMatchOverrides(
        node: 7, origin: .developerModeUser,
        overrides: [.preferGeneric, .preferGeneric]),
      .duplicateOverride)
    XCTAssertEqual(registry.matchOverrides(for: 7), original)

    let tooMany = (0...16).map { MatchOverride.exclude(package: "p\($0)", driver: "d\($0)") }
    XCTAssertEqual(
      registry.setMatchOverrides(
        node: 7, origin: .developerModeUser, overrides: tooMany),
      .tooManyOverrides)
    XCTAssertEqual(registry.matchOverrides(for: 7), original)

    XCTAssertEqual(
      registry.setMatchOverrides(
        node: 7, origin: .developerModeUser,
        overrides: [.pin(package: String(repeating: "x", count: 129), driver: "driver")]),
      .malformedIdentity)
    XCTAssertEqual(registry.matchOverrides(for: 7), original)
  }

  func testReplacementClearingAndIdempotentReplay() {
    var events: [DeviceKitLogEvent] = []
    var registry = DeviceKitRegistry(reportLog: { events.append($0) })!
    XCTAssertNil(
      registry.insert(
        id: 7, stableID: StableNodeID(high: 0, low: 7), name: "device", provider: 0,
        properties: [:]))
    events.removeAll()
    let first: [MatchOverride] = [.preferGeneric]
    let second: [MatchOverride] = [.exclude(package: "bad", driver: "bad")]

    XCTAssertNil(registry.setMatchOverrides(node: 7, origin: .certifiedDevicePolicy, overrides: first))
    XCTAssertNil(registry.setMatchOverrides(node: 7, origin: .certifiedDevicePolicy, overrides: first))
    XCTAssertEqual(events.count, 1)
    XCTAssertNil(registry.setMatchOverrides(node: 7, origin: .developerModeUser, overrides: second))
    XCTAssertEqual(events.count, 2)
    XCTAssertNil(registry.setMatchOverrides(node: 7, origin: .developerModeUser, overrides: []))
    XCTAssertEqual(events.count, 3)
    XCTAssertNil(registry.matchOverridePolicy(for: 7))

    guard case .matchOverrideChange(let previous, let current) = events[2].payload else {
      XCTFail("expected a clearing event")
      return
    }
    XCTAssertEqual(previous?.overrides, second)
    XCTAssertNil(current)
  }

  func testRemovedNodeCannotGainPolicyAndPhysicalRemovalDropsRecord() {
    var registry = registryWithNode()
    XCTAssertNil(
      registry.setMatchOverrides(
        node: 7, origin: .certifiedDevicePolicy, overrides: [.preferGeneric]))
    XCTAssertNil(registry.transition(7, to: .removed))
    XCTAssertEqual(
      registry.setMatchOverrides(
        node: 7, origin: .certifiedDevicePolicy,
        overrides: [.exclude(package: "bad", driver: "bad")]),
      .unknownNode)
    XCTAssertEqual(registry.matchOverrides(for: 7), [.preferGeneric])

    registry.removeSubtree(root: 7)
    XCTAssertNil(registry.matchOverridePolicy(for: 7))
    XCTAssertEqual(
      registry.setMatchOverrides(
        node: 7, origin: .certifiedDevicePolicy, overrides: [.preferGeneric]),
      .unknownNode)
  }

  /// Lookup scale shape: reading one node's policy must stay flat as the
  /// registry fills with unrelated devices, rather than scanning policy or
  /// node history. The threshold is intentionally generous for a shared host.
  func testMatchOverrideLookupBenchmarkAtRegistryScale() {
    func populated(_ count: UInt64) -> DeviceKitRegistry {
      var registry = DeviceKitRegistry(nodeLimit: 4096)!
      for id in 1...count {
        XCTAssertNil(
          registry.insert(
            id: id, stableID: StableNodeID(high: 0, low: id), name: "n", provider: 0,
            properties: [:]))
      }
      XCTAssertNil(
        registry.setMatchOverrides(
          node: 1, origin: .certifiedDevicePolicy,
          overrides: [
            .exclude(package: "bad", driver: "bad"),
            .preferGeneric,
          ]))
      return registry
    }
    func measure(_ registry: DeviceKitRegistry, iterations: Int) -> UInt64 {
      var entries = 0
      let start = Self.nanoseconds()
      for _ in 0..<iterations {
        entries += registry.matchOverrides(for: 1).count
      }
      let end = Self.nanoseconds()
      XCTAssertEqual(entries, iterations * 2)
      return end - start
    }

    let iterations = 4_096
    let small = measure(populated(512), iterations: iterations)
    let large = measure(populated(4096), iterations: iterations)
    print("match-override lookup benchmark: \(small) ns small, \(large) ns large for \(iterations) lookups")
    XCTAssertLessThanOrEqual(
      large, small * 3 + 1_000_000,
      "override lookup cost grew with unrelated registry population")
  }
}
