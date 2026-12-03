import TarwinDeviceKit
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

final class DeviceKitRegistryTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var time = timespec()
    clock_gettime(CLOCK_MONOTONIC, &time)
    return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
  }

  private func node(
    _ registry: inout DeviceKitRegistry, _ id: UInt64, stable: UInt64, provider: UInt64 = 0,
    properties: [String: PropertyValue] = [:], power: Set<UInt64> = []
  ) -> RegistryRejection? {
    registry.insert(
      id: id, stableID: StableNodeID(high: 0, low: stable), name: "n\(id)", provider: provider,
      properties: properties, powerDependencies: power)
  }

  private func registerFamily(
    _ registry: inout DeviceKitRegistry, _ id: UInt64, _ family: String
  ) -> FamilyRegistrationRejection? {
    registry.registerFamily(
      id, family: family,
      authority: PublicationAuthority(boundNodes: [id], publishedNodes: []),
      apiFamilies: [family], offeredFamilies: [family])
  }

  func testInsertValidation() {
    var registry = DeviceKitRegistry()!
    XCTAssertNil(node(&registry, 1, stable: 1))
    // Duplicate stable ID and duplicate node ID are refused.
    XCTAssertEqual(node(&registry, 2, stable: 1), .duplicateStableID)
    XCTAssertEqual(node(&registry, 1, stable: 2), .duplicateStableID)
    // Zero stable ID is never an identity.
    XCTAssertEqual(node(&registry, 3, stable: 0), .duplicateStableID)
    // A dangling provider or power dependency is refused.
    XCTAssertEqual(node(&registry, 4, stable: 4, provider: 99), .danglingProvider)
    XCTAssertEqual(node(&registry, 4, stable: 4, power: [77]), .danglingPowerDependency)
    XCTAssertEqual(node(&registry, 4, stable: 4, power: [4]), .danglingPowerDependency)
    // Power chains are fine; a cycle can never exist because every
    // dependency must pre-exist its dependent at insertion time.
    XCTAssertNil(node(&registry, 2, stable: 2, power: [1]))
    XCTAssertNil(node(&registry, 3, stable: 3, power: [2]))
    XCTAssertNil(node(&registry, 5, stable: 5, power: [3]))
  }

  func testLifecycleTransitionTable() {
    var registry = DeviceKitRegistry()!
    XCTAssertNil(node(&registry, 1, stable: 1))
    // Discovered -> Matching -> Starting -> Running -> Suspended -> Running.
    XCTAssertEqual(registry.transition(1, to: .running), .illegalTransition)
    XCTAssertNil(registry.transition(1, to: .matching))
    XCTAssertNil(registry.transition(1, to: .starting))
    XCTAssertNil(registry.transition(1, to: .running))
    XCTAssertNil(registry.transition(1, to: .suspended))
    XCTAssertNil(registry.transition(1, to: .running))
    XCTAssertEqual(registry.node(1)?.state, .running)
    // Running -> Restarting -> Running and Restarting -> Failed.
    XCTAssertNil(registry.transition(1, to: .restarting))
    XCTAssertEqual(registry.transition(1, to: .suspended), .illegalTransition)
    XCTAssertNil(registry.transition(1, to: .running))
    XCTAssertNil(registry.transition(1, to: .restarting))
    XCTAssertNil(registry.transition(1, to: .failed))
    XCTAssertEqual(registry.node(1)?.state, .failed)
    // Every state reaches Removed; Removed is terminal in the table.
    XCTAssertNil(registry.transition(1, to: .removed))
    XCTAssertEqual(registry.transition(1, to: .running), .illegalTransition)
    // Starting falls back to Matching for the next candidate.
    var second = DeviceKitRegistry()!
    XCTAssertNil(node(&second, 7, stable: 7))
    XCTAssertNil(second.transition(7, to: .matching))
    XCTAssertNil(second.transition(7, to: .starting))
    XCTAssertNil(second.transition(7, to: .matching))
    XCTAssertNil(second.transition(7, to: .discovered))
    // Matching with every candidate declining returns to Discovered.
    XCTAssertNil(second.transition(7, to: .matching))
    XCTAssertNil(second.transition(7, to: .discovered))
    XCTAssertEqual(registry.transition(99, to: .running), .unknownNode)
  }

  func testQueriesAndFamilies() {
    var registry = DeviceKitRegistry()!
    XCTAssertNil(node(&registry, 1, stable: 1, properties: ["pci.vendor": .u64(0x1e0f)]))
    XCTAssertNil(node(&registry, 2, stable: 2, properties: ["pci.vendor": .u64(0xabcd)]))
    XCTAssertNil(registerFamily(&registry, 1, "Block"))
    XCTAssertNil(registerFamily(&registry, 2, "NetworkInterface"))
    // Duplicate family registration is refused without disturbing the endpoint.
    XCTAssertEqual(registerFamily(&registry, 1, "Block"), .duplicateEndpoint)
    XCTAssertEqual(registry.node(1)?.families, ["Block"])
    // Family query is all-of; property query requires equality.
    XCTAssertEqual(registry.find(RegistryQuery(families: ["Block"])).map(\.id), [1])
    XCTAssertEqual(
      registry.find(RegistryQuery(properties: [("pci.vendor", .u64(0xabcd))])).map(\.id), [2])
    XCTAssertEqual(registry.find(RegistryQuery(states: [.discovered])).count, 2)
    XCTAssertNil(registry.transition(1, to: .matching))
    XCTAssertEqual(registry.find(RegistryQuery(states: [.discovered])).map(\.id), [2])
    XCTAssertEqual(registry.find(RegistryQuery(states: [.discovered, .matching])).count, 2)
    // setProperty publishes a change on the already matched node.
    XCTAssertNil(registry.setProperty(1, key: "pci.device", value: .u64(0x11)))
    XCTAssertEqual(registry.node(1)?.properties["pci.device"], .u64(0x11))
    // A dynamically added property key is indexed for later exact queries,
    // while its value is still checked against the complete node snapshot.
    XCTAssertEqual(
      registry.find(RegistryQuery(properties: [("pci.device", .u64(0x11))])).map(\.id), [1])
    XCTAssertEqual(
      registry.find(RegistryQuery(properties: [("pci.device", .u64(0x12))])).map(\.id), [])
    XCTAssertEqual(registry.setProperty(42, key: "x", value: .bool(true)), .unknownNode)
    // Removal deindexes families, states and properties together with the node.
    registry.removeSubtree(root: 1)
    XCTAssertEqual(registry.find(RegistryQuery(families: ["Block"])).map(\.id), [])
    XCTAssertEqual(
      registry.find(RegistryQuery(properties: [("pci.device", .u64(0x11))])).map(\.id), [])
    XCTAssertEqual(registry.find(RegistryQuery(states: [.matching])).map(\.id), [])
  }

  func testWatcherBaselineLapAndRemoval() {
    var registry = DeviceKitRegistry(nodeLimit: 64, watchLimit: 4, queueLimit: 2)!
    let watch = registry.watch(RegistryQuery(families: ["Block"]))!
    XCTAssertNil(node(&registry, 1, stable: 1, properties: ["pci.vendor": .u64(1)]))
    // The node is not visible to the watch until it offers the family.
    XCTAssertEqual(registry.drain(watch)?.changes.count ?? 99, 0)
    XCTAssertNil(registerFamily(&registry, 1, "Block"))
    var events = registry.drain(watch)!
    XCTAssertFalse(events.lapped)
    XCTAssertEqual(events.changes.count, 1)
    guard case .changed(let info) = events.changes[0] else { return XCTFail() }
    XCTAssertEqual(info.id, 1)
    // Overflow marks the lap exactly once and keeps the queue bounded.
    XCTAssertNil(registry.setProperty(1, key: "pci.device", value: .u64(1)))
    XCTAssertNil(registry.setProperty(1, key: "pci.revision", value: .u64(2)))
    XCTAssertNil(registry.setProperty(1, key: "pci.class", value: .u64(3)))
    events = registry.drain(watch)!
    XCTAssertTrue(events.lapped)
    XCTAssertEqual(events.changes.count, 2)
    // The lap is reported once.
    events = registry.drain(watch)!
    XCTAssertFalse(events.lapped)
    XCTAssertEqual(events.changes.count, 0)
    // Removal reaches the watcher with the pre-removal match.
    registry.removeSubtree(root: 1)
    events = registry.drain(watch)!
    XCTAssertEqual(events.changes.count, 1)
    guard case .removed(let id, _) = events.changes[0] else { return XCTFail() }
    XCTAssertEqual(id, 1)
    // Unwatching stops delivery.
    registry.unwatch(watch)
    XCTAssertNil(registry.drain(watch))
    // Watch capacity is bounded.
    let ids = (0..<4).compactMap { _ in registry.watch(RegistryQuery()) }
    XCTAssertEqual(ids.count, 4)
    XCTAssertNil(registry.watch(RegistryQuery()))
  }

  func testWatcherSeesFinalChangeWhenMutationLeavesQuery() {
    var registry = DeviceKitRegistry(nodeLimit: 64, watchLimit: 8, queueLimit: 8)!
    let propertyWatch = registry.watch(
      RegistryQuery(properties: [("pci.device", .u64(1))]))!
    let stateWatch = registry.watch(RegistryQuery(states: [.discovered]))!
    XCTAssertNil(node(&registry, 1, stable: 1, properties: ["pci.device": .u64(1)]))

    // Both baselines begin with the insertion because the post-insert node
    // matches each query.
    for watch in [propertyWatch, stateWatch] {
      let events = registry.drain(watch)!
      XCTAssertEqual(events.changes.count, 1)
      guard case .added(let inserted) = events.changes[0] else { return XCTFail() }
      XCTAssertEqual(inserted.id, 1)
    }

    // DV-003: a mutation visible on an already matched node remains visible
    // even when the new snapshot no longer satisfies the query. Without the
    // pre-mutation half of the publication test the consumer would retain
    // the old device or lifecycle state forever.
    XCTAssertNil(registry.setProperty(1, key: "pci.device", value: .u64(2)))
    var events = registry.drain(propertyWatch)!
    XCTAssertEqual(events.changes.count, 1)
    guard case .changed(let propertyChanged) = events.changes[0] else { return XCTFail() }
    XCTAssertEqual(propertyChanged.properties["pci.device"], .u64(2))
    // While the node still matches a watch, ordinary mutations continue to
    // be reported. Drain that non-leaving state-watch event before testing
    // the lifecycle transition that actually leaves the state query.
    XCTAssertEqual(registry.drain(stateWatch)?.changes.count ?? 99, 1)

    XCTAssertNil(registry.transition(1, to: .matching))
    events = registry.drain(stateWatch)!
    XCTAssertEqual(events.changes.count, 1)
    guard case .changed(let stateChanged) = events.changes[0] else { return XCTFail() }
    XCTAssertEqual(stateChanged.state, .matching)

    // Once neither side of a later mutation matches, delivery stops: the
    // final leaving notification is not a subscription to unrelated nodes.
    XCTAssertNil(registry.setProperty(1, key: "pci.device", value: .u64(3)))
    XCTAssertEqual(registry.drain(propertyWatch)?.changes.count ?? 99, 0)
    XCTAssertEqual(registry.drain(stateWatch)?.changes.count ?? 99, 0)
  }

  func testRemovalOrderIsLeavesFirst() {
    var registry = DeviceKitRegistry()!
    XCTAssertNil(node(&registry, 1, stable: 1))
    XCTAssertNil(node(&registry, 2, stable: 2, provider: 1))
    XCTAssertNil(node(&registry, 3, stable: 3, provider: 1))
    XCTAssertNil(node(&registry, 4, stable: 4, provider: 2))
    XCTAssertNil(node(&registry, 5, stable: 5, provider: 4))
    let order = registry.removalOrder(root: 1)
    XCTAssertEqual(order.count, 5)
    func before(_ a: UInt64, _ b: UInt64) -> Bool {
      order.firstIndex(of: a)! < order.firstIndex(of: b)!
    }
    XCTAssertTrue(before(5, 4))
    XCTAssertTrue(before(4, 2))
    XCTAssertTrue(before(2, 1))
    XCTAssertTrue(before(3, 1))
    XCTAssertEqual(order.last, 1)
    registry.removeSubtree(root: 1)
    XCTAssertNil(registry.node(1))
    XCTAssertNil(registry.node(5))
    // Removal of a subtree root leaves unrelated nodes.
    var second = DeviceKitRegistry()!
    XCTAssertNil(node(&second, 1, stable: 1))
    XCTAssertNil(node(&second, 2, stable: 2, provider: 1))
    XCTAssertNil(node(&second, 9, stable: 9))
    second.removeSubtree(root: 1)
    XCTAssertNil(second.node(1))
    XCTAssertNil(second.node(2))
    XCTAssertNotNil(second.node(9))
    // Removing a proper subtree deindexes its provider edge too: later
    // ordering queries for the surviving provider follow only live children.
    var partial = DeviceKitRegistry()!
    XCTAssertNil(node(&partial, 1, stable: 1))
    XCTAssertNil(node(&partial, 2, stable: 2, provider: 1))
    XCTAssertNil(node(&partial, 3, stable: 3, provider: 1))
    XCTAssertNil(node(&partial, 4, stable: 4, provider: 2))
    partial.removeSubtree(root: 2)
    XCTAssertEqual(partial.removalOrder(root: 1), [3, 1])
    XCTAssertNil(node(&partial, 2, stable: 2, provider: 1))
    XCTAssertEqual(partial.removalOrder(root: 1), [2, 3, 1])
  }

  /// Removal-order scale shape: unplugging one three-node subtree must not
  /// rebuild provider adjacency from thousands of unrelated devices. The
  /// bound is deliberately generous for shared-machine noise while still
  /// catching the former whole-registry scan at 4,096 nodes.
  func testIndexedRemovalOrderBenchmarkAtRegistryScale() {
    func populated(_ count: UInt64) -> DeviceKitRegistry {
      var registry = DeviceKitRegistry(nodeLimit: 4096)!
      XCTAssertNil(node(&registry, 1, stable: 1))
      XCTAssertNil(node(&registry, 2, stable: 2, provider: 1))
      XCTAssertNil(node(&registry, 3, stable: 3, provider: 2))
      for id in UInt64(4)...count {
        XCTAssertNil(node(&registry, id, stable: id))
      }
      return registry
    }
    func measure(_ registry: DeviceKitRegistry, iterations: Int) -> UInt64 {
      var nodes = 0
      let start = Self.nanoseconds()
      for _ in 0..<iterations {
        nodes += registry.removalOrder(root: 1).count
      }
      let end = Self.nanoseconds()
      XCTAssertEqual(nodes, iterations * 3)
      return end - start
    }

    let iterations = 2_048
    let small = measure(populated(512), iterations: iterations)
    let large = measure(populated(4096), iterations: iterations)
    print("registry removal-order benchmark: \(small) ns small, \(large) ns large for \(iterations) orders")
    XCTAssertLessThanOrEqual(
      large, small * 3 + 1_000_000,
      "removal-order cost grew toward a full-registry scan at 4,096 nodes")
  }

  /// Manager-conformance scale shape: one family node among the registry's
  /// maximum hardware-scale population. Query cost must follow the matching
  /// index candidates, not the thousands of unrelated nodes. The large/small
  /// ratio has a generous noise allowance; a linear scan at 4,096 nodes is
  /// eight times the work before assertion or allocator noise is considered.
  func testIndexedFamilyQueryBenchmarkAtRegistryScale() {
    func populated(_ count: UInt64) -> DeviceKitRegistry {
      var registry = DeviceKitRegistry(nodeLimit: 4096)!
      for id in UInt64(1)..<count {
        XCTAssertNil(node(
          &registry, id, stable: id,
          properties: ["pci.vendor": .u64(id & 0xffff), "power.wakeCapable": .bool(false)]))
      }
      XCTAssertNil(node(&registry, count, stable: count, properties: ["pci.vendor": .u64(1)]))
      XCTAssertNil(registerFamily(&registry, count, "Block"))
      return registry
    }
    func measureQueries(_ registry: DeviceKitRegistry, target: UInt64, iterations: Int) -> UInt64 {
      let query = RegistryQuery(
        families: ["Block"], properties: [("pci.vendor", .u64(1))], states: [.discovered])
      var matches = 0
      let start = Self.nanoseconds()
      for _ in 0..<iterations {
        matches += registry.find(query).count
      }
      let end = Self.nanoseconds()
      XCTAssertEqual(matches, iterations)
      XCTAssertEqual(registry.node(target)?.families, ["Block"])
      return end - start
    }

    let iterations = 2_048
    let small = measureQueries(populated(512), target: 512, iterations: iterations)
    let large = measureQueries(populated(4096), target: 4096, iterations: iterations)
    print("registry query benchmark: \(small) ns small, \(large) ns large for \(iterations) queries")
    XCTAssertLessThanOrEqual(
      large, small * 3 + 1_000_000,
      "query cost grew toward a full-registry scan at 4,096 nodes")
  }
}

final class DeviceKitMatchingTests: XCTestCase {
  private func dict(_ forms: [(String, MatchForm)], score: UInt16 = 500) -> MatchDictionary {
    guard let d = MatchDictionary(forms: forms, score: score) else {
      XCTFail("dictionary rejected")
      fatalError()
    }
    return d
  }

  func testDictionaryValidation() {
    // Unknown keys, empty dictionaries, duplicate keys and bad scores refuse.
    XCTAssertNil(MatchDictionary(forms: [], score: 500))
    XCTAssertNil(MatchDictionary(forms: [("bogus.key", .present)], score: 500))
    XCTAssertNil(MatchDictionary(forms: [("pci.vendor", .present)], score: 1001))
    XCTAssertNil(
      MatchDictionary(
        forms: [("pci.vendor", .present), ("pci.vendor", .scalar(.u64(1)))], score: 1))
    XCTAssertNil(MatchDictionary(forms: [("pci.class", .range(9, 2))], score: 1))
    XCTAssertNil(MatchDictionary(forms: [("pci.class", .mask(mask: 0, bits: 0))], score: 1))
    XCTAssertNil(MatchDictionary(forms: [("dt.compatible", .prefix(""))], score: 1))
    XCTAssertNil(MatchDictionary(forms: [("pci.device", .anyOf([]))], score: 1))
    XCTAssertNotNil(MatchDictionary(forms: [("pci.vendor", .present)], score: 1000))
  }

  func testMatchForms() {
    let props: [String: PropertyValue] = [
      "pci.vendor": .u64(0x1e0f),
      "pci.device": .u64(0x0011),
      "pci.class": .u64(0x010802),
      "dt.compatible": .string("nvme-shim,gen2"),
    ]
    XCTAssertTrue(dict([("pci.vendor", .scalar(.u64(0x1e0f)))]).matches(props))
    XCTAssertFalse(dict([("pci.vendor", .scalar(.u64(0xabcd)))]).matches(props))
    XCTAssertTrue(dict([("pci.device", .anyOf([.u64(0x0013), .u64(0x0011)]))]).matches(props))
    XCTAssertFalse(dict([("pci.device", .anyOf([.u64(0x0013)]))]).matches(props))
    XCTAssertTrue(dict([("pci.class", .range(0x010000, 0x01ffff))]).matches(props))
    XCTAssertFalse(dict([("pci.class", .range(0x020000, 0x02ffff))]).matches(props))
    XCTAssertTrue(dict([("pci.class", .mask(mask: 0xff0000, bits: 0x010000))]).matches(props))
    XCTAssertFalse(dict([("pci.class", .mask(mask: 0xff0000, bits: 0x020000))]).matches(props))
    XCTAssertTrue(dict([("pci.class", .mask(mask: 0x00ff00, bits: 0x000800))]).matches(props))
    XCTAssertNil(MatchDictionary(forms: [("pci.class", .mask(mask: 0xff0000, bits: 0x010001))], score: 1))
    XCTAssertTrue(dict([("dt.compatible", .prefix("nvme-shim"))]).matches(props))
    XCTAssertFalse(dict([("dt.compatible", .prefix("ahci"))]).matches(props))
    XCTAssertTrue(dict([("pci.revision", .present)]).matches(props + ["pci.revision": .u64(1)]))
    XCTAssertFalse(dict([("pci.revision", .present)]).matches(props))
    // Conjunction: every key must match.
    let both = dict([("pci.vendor", .scalar(.u64(0x1e0f))), ("pci.device", .scalar(.u64(0x0011)))])
    XCTAssertTrue(both.matches(props))
    let oneBad = dict([("pci.vendor", .scalar(.u64(0x1e0f))), ("pci.device", .scalar(.u64(9)))])
    XCTAssertFalse(oneBad.matches(props))
  }

  /// DeviceKit.md section 10.3: a platform node is matched by its
  /// `compatible` strings. The property is a list, most specific first, and
  /// a driver written for any one of them matches the node.
  func testAListPropertyIsMatchedByAnyOfItsElements() {
    let node: [String: PropertyValue] = [
      "dt.compatible": .array([.string("arm,pl011"), .string("arm,primecell")]),
      "net.linkSpeeds": .array([.u64(100), .u64(1000), .u64(2500)]),
      "acpi.cid": .array([.array([.string("PNP0C50")]), .string("PNP0303")]),
    ]
    XCTAssertTrue(dict([("dt.compatible", .scalar(.string("arm,pl011")))]).matches(node))
    XCTAssertTrue(dict([("dt.compatible", .scalar(.string("arm,primecell")))]).matches(node))
    XCTAssertFalse(dict([("dt.compatible", .scalar(.string("arm,pl031")))]).matches(node))
    // The whole list is still a value a dictionary may name.
    XCTAssertTrue(
      dict([("dt.compatible", .scalar(.array([.string("arm,pl011"), .string("arm,primecell")])))])
        .matches(node))
    XCTAssertTrue(
      dict([("dt.compatible", .anyOf([.string("ns16550a"), .string("arm,primecell")]))]).matches(node))
    XCTAssertFalse(
      dict([("dt.compatible", .anyOf([.string("ns16550a"), .string("snps,dw-apb-uart")]))])
        .matches(node))
    XCTAssertTrue(dict([("dt.compatible", .prefix("arm,prime"))]).matches(node))
    XCTAssertFalse(dict([("dt.compatible", .prefix("prime"))]).matches(node))
    XCTAssertTrue(dict([("net.linkSpeeds", .range(2000, 5000))]).matches(node))
    XCTAssertFalse(dict([("net.linkSpeeds", .range(5000, 10000))]).matches(node))
    XCTAssertTrue(dict([("net.linkSpeeds", .mask(mask: 0xfff, bits: 1000))]).matches(node))
    XCTAssertTrue(dict([("dt.compatible", .present)]).matches(node))
    // Only the list's own elements are read: a list inside it is one value.
    XCTAssertTrue(dict([("acpi.cid", .scalar(.string("PNP0303")))]).matches(node))
    XCTAssertFalse(dict([("acpi.cid", .scalar(.string("PNP0C50")))]).matches(node))
    // The node ranks drivers of either string like any other candidates.
    func candidate(_ compatible: String, score: UInt16) -> MatchCandidate {
      MatchCandidate(
        package: compatible, driver: "D",
        dictionary: dict([("dt.compatible", .scalar(.string(compatible)))], score: score),
        driverAPI: DriverAPIVersion(year: 26, month: 11)!)
    }
    let ranked = rankedCandidates(
      for: node,
      among: [
        candidate("arm,primecell", score: 300), candidate("arm,pl031", score: 900),
        candidate("arm,pl011", score: 700),
      ], windowEnd: DriverAPIVersion(year: 26, month: 11)!)
    XCTAssertEqual(ranked.map(\.package), ["arm,pl011", "arm,primecell"])
  }

  /// Matching one node against the installed drivers reads each candidate's
  /// forms and the node's own list, never the registry: the cost for a node
  /// with the longest list firmware may give it (32 identities) is the same
  /// whether or not the other candidates match.
  func testMatchingAListPropertyBenchmark() {
    let node: [String: PropertyValue] = [
      "dt.compatible": .array((0..<32).map { .string("vendor,device-\($0)") })
    ]
    let candidates = (0..<4_096).map {
      MatchCandidate(
        package: "p\($0)", driver: "D",
        dictionary: dict([("dt.compatible", .scalar(.string("vendor,other-\($0)")))]),
        driverAPI: DriverAPIVersion(year: 26, month: 11)!)
    } + [
      MatchCandidate(
        package: "last", driver: "D",
        dictionary: dict([("dt.compatible", .scalar(.string("vendor,device-31")))]),
        driverAPI: DriverAPIVersion(year: 26, month: 11)!)
    ]
    var time = timespec()
    clock_gettime(CLOCK_MONOTONIC, &time)
    let start = UInt64(time.tv_sec) * 1_000_000_000 + UInt64(time.tv_nsec)
    var found = 0
    for _ in 0..<8 {
      found += rankedCandidates(for: node, among: candidates, windowEnd: DriverAPIVersion(year: 26, month: 11)!).count
    }
    clock_gettime(CLOCK_MONOTONIC, &time)
    let elapsed = UInt64(time.tv_sec) * 1_000_000_000 + UInt64(time.tv_nsec) - start
    print("list match benchmark: \(elapsed / 8) ns for one node against \(candidates.count) candidates")
    XCTAssertEqual(found, 8)
    XCTAssertLessThan(elapsed, 4_000_000_000)
  }

  func testScoringOrder() {
    let api = DriverAPIVersion(year: 26, month: 11)!
    func candidate(
      _ keys: [(String, MatchForm)], score: UInt16, package: String, version: DriverAPIVersion? = nil
    ) -> MatchCandidate {
      MatchCandidate(
        package: package, driver: package, dictionary: dict(keys, score: score),
        driverAPI: version ?? api)
    }
    let identity = candidate(
      [("pci.vendor", .scalar(.u64(1))), ("pci.device", .scalar(.u64(2)))], score: 800,
      package: "vendor")
    let cls = candidate(
      [("pci.class", .scalar(.u64(3))), ("pci.vendor", .scalar(.u64(1)))], score: 600,
      package: "class+vendor")
    let pureClass = candidate([("pci.class", .scalar(.u64(3)))], score: 900, package: "class")
    // More properties outrank fewer regardless of score.
    XCTAssertTrue(outranks(cls, pureClass))
    // Within the same count, bus identity outranks a class match.
    XCTAssertTrue(outranks(identity, cls))
    XCTAssertFalse(outranks(cls, identity))
    // Within the same specificity, the declared score wins.
    let lowScore = candidate(
      [("pci.vendor", .scalar(.u64(1))), ("pci.device", .scalar(.u64(2)))], score: 100,
      package: "low")
    XCTAssertTrue(outranks(identity, lowScore))
    // Within the same specificity and score, the vendor-constraining driver
    // wins. Both dictionaries have two keys and neither is a bus identity.
    let vendorHid = MatchCandidate(
      package: "v", driver: "v",
      dictionary: dict(
        [("hid.vendor", .scalar(.u64(5))), ("hid.usage", .scalar(.u64(1)))], score: 700),
      driverAPI: api)
    let genericHid = MatchCandidate(
      package: "g", driver: "g",
      dictionary: dict(
        [("hid.usagePage", .scalar(.u64(1))), ("hid.usage", .scalar(.u64(1)))], score: 700),
      driverAPI: api)
    XCTAssertFalse(vendorHid.dictionary.isBusIdentity)
    XCTAssertFalse(genericHid.dictionary.isBusIdentity)
    XCTAssertTrue(outranks(vendorHid, genericHid))
    XCTAssertFalse(outranks(genericHid, vendorHid))
    // Recency decides exact remaining ties.
    let newer = candidate(
      [("pci.vendor", .scalar(.u64(1))), ("pci.device", .scalar(.u64(2)))], score: 800,
      package: "newer", version: DriverAPIVersion(year: 27, month: 3))
    XCTAssertTrue(outranks(newer, identity))
    XCTAssertFalse(outranks(identity, newer))
  }

  func testWindowExcludesOldDrivers() {
    let end = DriverAPIVersion(year: 27, month: 11)!
    let inside = DriverAPIVersion(year: 27, month: 1)!
    let edge = DriverAPIVersion(year: 26, month: 12)!
    let outside = DriverAPIVersion(year: 26, month: 11)!
    XCTAssertTrue(inside.withinWindow(endingAt: end))
    XCTAssertTrue(end.withinWindow(endingAt: end))
    XCTAssertTrue(edge.withinWindow(endingAt: end))
    // 26.11 is the thirteenth version back: outside the window of twelve.
    XCTAssertFalse(outside.withinWindow(endingAt: end))
    // A future version is never inside the window.
    XCTAssertFalse(DriverAPIVersion(year: 28, month: 1)!.withinWindow(endingAt: end))
    // rankedCandidates drops out-of-window drivers entirely.
    let props: [String: PropertyValue] = ["pci.vendor": .u64(1)]
    let old = MatchCandidate(
      package: "old", driver: "old",
      dictionary: dict([("pci.vendor", .scalar(.u64(1)))], score: 900), driverAPI: outside)
    let current = MatchCandidate(
      package: "current", driver: "current",
      dictionary: dict([("pci.vendor", .scalar(.u64(1)))], score: 100), driverAPI: end)
    let ranked = rankedCandidates(for: props, among: [old, current], windowEnd: end)
    XCTAssertEqual(ranked.map(\.package), ["current"])
    // Text form parses only exact YY.M.
    XCTAssertEqual(DriverAPIVersion(text: "26.11"), outside)
    XCTAssertNil(DriverAPIVersion(text: "26.13"))
    XCTAssertNil(DriverAPIVersion(text: "25.12"))
    XCTAssertNil(DriverAPIVersion(year: 26, month: 10))
    XCTAssertNil(DriverAPIVersion(text: "26.10"))
    XCTAssertNil(DriverAPIVersion(year: 100, month: 1))
    XCTAssertNil(DriverAPIVersion(text: "26.1x"))
    XCTAssertNil(DriverAPIVersion(text: "2611"))
    XCTAssertNil(DriverAPIVersion(text: "026.11"))
    XCTAssertNil(DriverAPIVersion(text: "26.011"))
    XCTAssertNil(DriverAPIVersion(text: "26.01"))
    XCTAssertNil(DriverAPIVersion(text: "26.1.1"))
    XCTAssertEqual(DriverAPIVersion(text: "27.1"), DriverAPIVersion(year: 27, month: 1))
    XCTAssertEqual(DriverAPIVersion(text: "27.12"), DriverAPIVersion(year: 27, month: 12))
  }

}

final class RestartBudgetTests: XCTestCase {
  func testBackoffLadderAndExhaustion() {
    var budget = RestartBudget()
    XCTAssertEqual(budget.recordFailure(at: 1_000), .restart(afterMilliseconds: 0))
    XCTAssertEqual(budget.recordFailure(at: 2_000), .restart(afterMilliseconds: 100))
    XCTAssertEqual(budget.recordFailure(at: 3_000), .restart(afterMilliseconds: 1_000))
    XCTAssertEqual(budget.recordFailure(at: 4_000), .restart(afterMilliseconds: 10_000))
    XCTAssertEqual(budget.recordFailure(at: 5_000), .exhausted)
    XCTAssertEqual(budget.count, 5)
  }

  func testWindowExpiryRestoresBudget() {
    var budget = RestartBudget()
    XCTAssertEqual(budget.recordFailure(at: 0), .restart(afterMilliseconds: 0))
    XCTAssertEqual(budget.recordFailure(at: 550_000), .restart(afterMilliseconds: 100))
    // After the window the first failure is forgotten but the second is not.
    XCTAssertEqual(budget.recordFailure(at: 610_000), .restart(afterMilliseconds: 100))
    XCTAssertEqual(budget.count, 2)
    // Five failures inside the window exhaust even with spread timing.
    var spread = RestartBudget()
    XCTAssertEqual(spread.recordFailure(at: 0), .restart(afterMilliseconds: 0))
    XCTAssertEqual(spread.recordFailure(at: 550_000), .restart(afterMilliseconds: 100))
    XCTAssertEqual(spread.recordFailure(at: 560_000), .restart(afterMilliseconds: 1_000))
    XCTAssertEqual(spread.recordFailure(at: 570_000), .restart(afterMilliseconds: 10_000))
    XCTAssertEqual(spread.recordFailure(at: 580_000), .exhausted)
    // Reset starts a clean budget for a new driver version.
    spread.reset()
    XCTAssertEqual(spread.count, 0)
    XCTAssertEqual(spread.recordFailure(at: 581_000), .restart(afterMilliseconds: 0))
  }
}

private func + (_ a: [String: PropertyValue], _ b: [String: PropertyValue]) -> [String: PropertyValue]
{
  var result = a
  for (k, v) in b { result[k] = v }
  return result
}
