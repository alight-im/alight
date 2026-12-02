import XCTest
@testable import TarwinDeviceKit

final class DeviceKitFamilyRegistrationTests: XCTestCase {
  private let authority = PublicationAuthority(boundNodes: [7], publishedNodes: [8])
  private let api: Set<String> = ["Block", "UsbDevice", "Clock"]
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
}
