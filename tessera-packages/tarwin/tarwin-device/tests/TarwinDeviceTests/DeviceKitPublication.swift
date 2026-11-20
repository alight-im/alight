import TarwinDeviceKit
import XCTest

final class DeviceKitPublicationTests: XCTestCase {
  private let authority = PublicationAuthority(boundNodes: [10, 11], publishedNodes: [20])

  private func description(
    name: String = "usb-device", address: [UInt8] = [3], serial: [UInt8] = [0xaa]
  ) -> NodeDescriptionInput {
    NodeDescriptionInput(
      name: name, busLocalAddress: address, serial: serial,
      properties: ["usb.vendor": .u64(0x1234)])
  }

  func testPublishUnderBoundNodeIsAccepted() {
    XCTAssertNil(
      evaluatePublish(
        parent: 10, description: description(), authority: authority, parentStateRemoved: false))
    XCTAssertNil(
      evaluatePublish(
        parent: 11, description: description(), authority: authority, parentStateRemoved: false))
  }

  func testPublishUnderForeignOrMerelyPublishedNodeIsRefused() {
    // Node 20 is one this driver published, but it is not bound to it:
    // another driver may serve it. Binding alone carries authority.
    XCTAssertEqual(
      evaluatePublish(
        parent: 20, description: description(), authority: authority, parentStateRemoved: false),
      .notParentDriver)
    // Node 30 belongs to nobody this driver is.
    XCTAssertEqual(
      evaluatePublish(
        parent: 30, description: description(), authority: authority, parentStateRemoved: false),
      .notParentDriver)
  }

  func testPublishUnderRemovedParentIsRefused() {
    XCTAssertEqual(
      evaluatePublish(
        parent: 10, description: description(), authority: authority, parentStateRemoved: true),
      .parentRemoved)
  }

  func testMalformedDescriptionsAreRefused() {
    XCTAssertEqual(
      evaluatePublish(
        parent: 10, description: description(name: ""), authority: authority,
        parentStateRemoved: false),
      .malformedDescription)
    XCTAssertEqual(
      evaluatePublish(
        parent: 10, description: description(address: []), authority: authority,
        parentStateRemoved: false),
      .malformedDescription)
    XCTAssertEqual(
      evaluatePublish(
        parent: 10,
        description: description(
          address: Array(repeating: 1, count: StableNodeIdentityLimits.busLocalAddressBytes + 1)),
        authority: authority, parentStateRemoved: false),
      .malformedDescription)
    XCTAssertEqual(
      evaluatePublish(
        parent: 10,
        description: description(
          serial: Array(repeating: 1, count: StableNodeIdentityLimits.serialBytes + 1)),
        authority: authority, parentStateRemoved: false),
      .malformedDescription)
    // The exact canonical-input bounds remain publishable.
    XCTAssertNil(
      evaluatePublish(
        parent: 10,
        description: description(
          address: Array(repeating: 1, count: StableNodeIdentityLimits.busLocalAddressBytes),
          serial: Array(repeating: 2, count: StableNodeIdentityLimits.serialBytes)),
        authority: authority, parentStateRemoved: false))
  }

  func testUnpublishRequiresThePublisher() {
    XCTAssertNil(evaluateUnpublish(node: 20, publisher: 7, requestingDriver: 7, nodeStateRemoved: false))
    XCTAssertEqual(
      evaluateUnpublish(node: 20, publisher: 7, requestingDriver: 8, nodeStateRemoved: false),
      .notPublisher)
  }

  func testUnpublishOfRemovedNodeIsRefused() {
    XCTAssertEqual(
      evaluateUnpublish(node: 20, publisher: 7, requestingDriver: 7, nodeStateRemoved: true),
      .alreadyRemoved)
  }

  func testDeclareDependencyRequiresBindingTargetAndAcyclicity() {
    XCTAssertNil(
      evaluateDeclareDependency(
        dependent: 10, target: 5, authority: authority, targetExists: true, wouldCycle: false))
    XCTAssertEqual(
      evaluateDeclareDependency(
        dependent: 20, target: 5, authority: authority, targetExists: true, wouldCycle: false),
      .notDependentDriver)
    XCTAssertEqual(
      evaluateDeclareDependency(
        dependent: 10, target: 99, authority: authority, targetExists: false, wouldCycle: false),
      .unknownDependencyTarget)
    XCTAssertEqual(
      evaluateDeclareDependency(
        dependent: 10, target: 5, authority: authority, targetExists: true, wouldCycle: true),
      .dependencyCycle)
  }

  func testRegistryDeclareDependencyAppliesAuthorityTargetAndCycleValidation() {
    var registry = DeviceKitRegistry()!
    XCTAssertNil(
      registry.insert(
        id: 1, stableID: StableNodeID(high: 0, low: 1), name: "power", provider: 0,
        properties: [:]))
    XCTAssertNil(
      registry.insert(
        id: 2, stableID: StableNodeID(high: 0, low: 2), name: "bus", provider: 0,
        properties: [:], powerDependencies: [1]))
    XCTAssertNil(
      registry.insert(
        id: 3, stableID: StableNodeID(high: 0, low: 3), name: "device", provider: 0,
        properties: [:]))
    let authority = PublicationAuthority(boundNodes: [1, 3], publishedNodes: [])
    XCTAssertNil(
      registry.declareDependency(
        dependent: 3, target: 2, kind: .power, authority: authority))
    XCTAssertEqual(registry.powerDependencies(of: 3), [2])
    // Target 3 reaches dependent 1 through 3 -> 2 -> 1, so adding 1 -> 3
    // would close a power-plane cycle.
    XCTAssertEqual(
      registry.declareDependency(
        dependent: 1, target: 3, kind: .power, authority: authority),
      .dependencyCycle)
    XCTAssertEqual(registry.powerDependencies(of: 1), [])
    XCTAssertEqual(
      registry.declareDependency(
        dependent: 3, target: 99, kind: .clock, authority: authority),
      .unknownDependencyTarget)
    XCTAssertEqual(
      registry.declareDependency(
        dependent: 2, target: 1, kind: .clock, authority: authority),
      .notDependentDriver)
    XCTAssertEqual(registry.powerDependencies(of: 3), [2])
  }

  func testDependencyKindsAreExactlyThePowerPlaneResources() {
    // The four kinds of section 5.3, and no others.
    let kinds: [DependencyKind] = [.power, .clock, .reset, .interconnect]
    XCTAssertEqual(kinds.map(\.rawValue), ["power", "clock", "reset", "interconnect"])
  }
}
