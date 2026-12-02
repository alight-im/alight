import XCTest
@testable import TarwinDeviceKit

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

final class DeviceKitFamilyRegistrationTests: XCTestCase {
  private let authority = PublicationAuthority(boundNodes: [7], publishedNodes: [8])
  private let api: Set<String> = ["Block", "UsbDevice", "Clock", "Audio"]
  private let offers: Set<String> = ["Block", "UsbDevice"]

  private func evaluate(
    family: String = "Block", node: UInt64 = 7, removed: Bool = false,
    existing: Set<String> = []
  ) -> FamilyRegistrationRejection? {
    evaluateRegisterFamily(
      family: family, node: node, authority: authority, nodeStateRemoved: removed,
      apiFamilies: api, offeredFamilies: offers, existingFamilies: existing)
  }

  func testBoundAndPublishedNodesMayRegisterDeclaredFamilies() {
    XCTAssertNil(evaluate(node: 7))
    XCTAssertNil(evaluate(family: "UsbDevice", node: 8))
  }

  func testMalformedForeignAndRemovedNodesAreRefusedBeforeCatalogPolicy() {
    XCTAssertEqual(evaluate(family: ""), .malformedFamily)
    XCTAssertEqual(evaluate(node: 9), .notNodeDriver)
    XCTAssertEqual(evaluate(node: 7, removed: true), .nodeRemoved)
    // Ownership and removal fail closed even when the family would otherwise
    // be unknown or undeclared.
    XCTAssertEqual(evaluate(family: "NoSuchFamily", node: 9), .notNodeDriver)
    XCTAssertEqual(evaluate(family: "NoSuchFamily", node: 7, removed: true), .nodeRemoved)
  }

  func testUnknownAndUndeclaredFamiliesFailClosed() {
    XCTAssertEqual(evaluate(family: "NoSuchFamily"), .unknownFamily)
    // Clock exists in this Driver API catalog but was not declared in this
    // driver entry's offers, so registration cannot widen the sandbox.
    XCTAssertEqual(evaluate(family: "Clock"), .undeclaredFamily)
  }

  func testOneEndpointPerNodeAndFamily() {
    XCTAssertEqual(evaluate(existing: ["Block"]), .duplicateEndpoint)
    XCTAssertNil(evaluate(existing: ["NetworkInterface"]))
  }

  func testRegistryAppliesRegistrationDecisionAtomically() {
    var registry = DeviceKitRegistry()!
    XCTAssertNil(
      registry.insert(
        id: 7, stableID: StableNodeID(high: 0, low: 7), name: "disk", provider: 0,
        properties: [:]))
    XCTAssertNil(
      registry.registerFamily(
        7, family: "Block", authority: authority, apiFamilies: api, offeredFamilies: offers))
    XCTAssertEqual(registry.node(7)?.families, ["Block"])
    XCTAssertEqual(
      registry.registerFamily(
        7, family: "Block", authority: authority, apiFamilies: api, offeredFamilies: offers),
      .duplicateEndpoint)
    XCTAssertEqual(
      registry.registerFamily(
        7, family: "Clock", authority: authority, apiFamilies: api, offeredFamilies: offers),
      .undeclaredFamily)
    XCTAssertEqual(registry.node(7)?.families, ["Block"])
    registry.removeSubtree(root: 7)
    XCTAssertEqual(
      registry.registerFamily(
        7, family: "UsbDevice", authority: authority, apiFamilies: api, offeredFamilies: offers),
      .nodeRemoved)
  }

  func testOffersArePerDriverEntryNotPackageWide() {
    let authority = PublicationAuthority(boundNodes: [3], publishedNodes: [])
    let rejection = evaluateRegisterFamily(
      family: "UsbDevice", node: 3, authority: authority, nodeStateRemoved: false,
      apiFamilies: api, offeredFamilies: ["Block"], existingFamilies: [])
    XCTAssertEqual(rejection, .undeclaredFamily)
  }

  private static func connectionTarget(
    id: UInt64 = 20, families: [String] = ["UsbDevice"], state: NodeState = .running
  ) -> NodeInfo {
    NodeInfo(
      id: id, stableID: StableNodeID(high: 0, low: id), name: "target", provider: 1,
      families: families, properties: [:], state: state, powerState: .on, driver: nil)
  }

  private func connect(
    family: String = "UsbDevice", consumer: UInt64 = 7,
    target: NodeInfo? = DeviceKitFamilyRegistrationTests.connectionTarget(),
    used: Set<String> = ["UsbDevice"],
    grants: Set<DriverFamilyEndpointGrant> = [
      DriverFamilyEndpointGrant(node: 7, family: "UsbDevice")
    ]
  ) -> DriverFamilyConnectionRejection? {
    evaluateDriverConnectFamily(
      family: family, consumerNode: consumer, target: target,
      apiFamilies: api, usedFamilies: used, endpointGrants: grants)
  }

  func testDriverConnectRequiresManifestUseExactGrantAndLiveRegisteredEndpoint() {
    XCTAssertNil(connect())
    XCTAssertEqual(connect(family: ""), .malformedFamily)
    XCTAssertEqual(connect(consumer: 0), .zeroConsumerNode)
    XCTAssertEqual(connect(family: "NoSuchFamily"), .unknownFamily)
    XCTAssertEqual(
      connect(
        family: "Audio", used: ["Audio"],
        grants: [DriverFamilyEndpointGrant(node: 7, family: "Audio")]),
      .familyNotDriverAccessible)
    XCTAssertEqual(connect(used: []), .undeclaredUse)
    XCTAssertEqual(connect(grants: []), .endpointNotGranted)
    XCTAssertEqual(
      connect(grants: [DriverFamilyEndpointGrant(node: 8, family: "UsbDevice")]),
      .endpointNotGranted)
    XCTAssertEqual(connect(target: nil), .unknownTargetNode)
    XCTAssertEqual(
      connect(target: Self.connectionTarget(state: .removed)), .targetNodeRemoved)
    XCTAssertEqual(
      connect(target: Self.connectionTarget(families: [])), .endpointUnavailable)

    // Authority is decided before target lookup: a driver without the exact
    // grant cannot use the result to probe whether a target or endpoint exists.
    XCTAssertEqual(connect(target: nil, grants: []), .endpointNotGranted)
  }

  private static func nanoseconds() -> UInt64 {
    var time = timespec()
    clock_gettime(CLOCK_MONOTONIC, &time)
    return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
  }

  /// Connection admission is a session-establishment hot path for composite
  /// drivers. Grant lookup must stay indexed as unrelated shared-process
  /// grants accumulate rather than scanning the process's whole inventory.
  func testDriverConnectionBenchmarkAtGrantInventoryScale() {
    func measure(population: UInt64, iterations: Int) -> UInt64 {
      var grants = Set<DriverFamilyEndpointGrant>()
      for node in 1...population {
        grants.insert(DriverFamilyEndpointGrant(node: node, family: "Clock"))
      }
      grants.insert(DriverFamilyEndpointGrant(node: population + 1, family: "UsbDevice"))
      let target = Self.connectionTarget()
      let start = Self.nanoseconds()
      for _ in 0..<iterations {
        XCTAssertNil(
          evaluateDriverConnectFamily(
            family: "UsbDevice", consumerNode: population + 1, target: target,
            apiFamilies: api, usedFamilies: ["UsbDevice"], endpointGrants: grants))
      }
      return Self.nanoseconds() - start
    }

    let iterations = 512
    let small = measure(population: 512, iterations: iterations)
    let large = measure(population: 4096, iterations: iterations)
    print("driver connect benchmark: \(small) ns small, \(large) ns large")
    XCTAssertLessThanOrEqual(
      large, small * 3 + 2_000_000,
      "driver connection admission grew with unrelated endpoint-grant population")
  }
}
