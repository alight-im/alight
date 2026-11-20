import XCTest

@testable import NativeDeviceManager

final class DeviceKitRegistryTests: XCTestCase {
  private func stable(_ id: UInt64) -> DeviceKitStableID { DeviceKitStableID(high: 1, low: id)! }

  func testInsertQueryVisibilityAndLifecycleTransitions() {
    var registry = DeviceKitRegistry()!
    XCTAssertTrue(
      registry.insert(
        id: 1, stableID: stable(1), name: "root",
        properties: ["pci.vendor": .unsigned(0x1af4), "private.secret": .string("hidden")]))
    XCTAssertTrue(
      registry.insert(
        id: 2, stableID: stable(2), name: "disk", providerID: 1,
        properties: ["pci.vendor": .unsigned(0x1af4), "pci.device": .unsigned(0x1001)],
        powerDependencies: [1]))
    XCTAssertFalse(registry.insert(id: 3, stableID: stable(1), name: "duplicate-stable"))
    XCTAssertFalse(registry.setState(2, .running))
    XCTAssertTrue(registry.setState(2, .matching))
    XCTAssertTrue(registry.setState(2, .starting))
    XCTAssertTrue(registry.setState(2, .running))
    XCTAssertTrue(registry.registerFamily(2, family: "Block", endpoint: 44))
    XCTAssertTrue(registry.bindDriver(2, driverID: "virtio-blk", api: DriverVersion(26, 11)!))

    let systemVisible = registry.find(
      RegistryQuery(properties: [("pci.vendor", .unsigned(0x1af4))]), access: .systemAccess)
    XCTAssertEqual(systemVisible?.map(\.id), [1, 2])
    XCTAssertEqual(registry.node(2)?.driverID, "virtio-blk")

    let access = RegistryAccess(
      families: ["Block"], publishedProperties: ["Block": ["pci.vendor", "pci.device"]])
    let query = RegistryQuery(
      families: ["Block"], properties: [("pci.device", .unsigned(0x1001))], states: [.running])
    let visible = registry.find(query, access: access)
    XCTAssertEqual(visible?.map(\.id), [2])
    XCTAssertEqual(visible?.first?.properties["pci.vendor"], .unsigned(0x1af4))
    XCTAssertNil(visible?.first?.properties["private.secret"])
    let hiddenQuery = RegistryQuery(properties: [("private.secret", .string("hidden"))])
    XCTAssertEqual(registry.find(hiddenQuery, access: access), [])
    let noAccess = registry.find(RegistryQuery(), access: RegistryAccess())
    XCTAssertEqual(noAccess, [])
  }

  func testWatchTransitionRemovalAndLapRecovery() {
    var registry = DeviceKitRegistry(nodeLimit: 8, watcherLimit: 2, queueLimit: 8)!
    XCTAssertTrue(registry.insert(id: 1, stableID: stable(1), name: "root"))
    let access = RegistryAccess(
      families: ["Block"], publishedProperties: ["Block": ["pci.device"]])
    let watch = registry.watch(
      RegistryQuery(families: ["Block"]), access: access)!
    XCTAssertEqual(registry.readWatch(watch), [])

    XCTAssertTrue(registry.insert(id: 2, stableID: stable(2), name: "disk", providerID: 1))
    XCTAssertTrue(registry.registerFamily(2, family: "Block", endpoint: 4))
    guard case .some(.appeared(let appeared)) = registry.readWatch(watch)?.first else {
      return XCTFail("family registration did not produce an appearance")
    }
    XCTAssertEqual(appeared.id, 2)

    XCTAssertTrue(registry.setState(2, .matching))
    XCTAssertTrue(registry.setState(2, .starting))
    XCTAssertTrue(registry.setState(2, .running))
    let events = registry.readWatch(watch) ?? []
    XCTAssertEqual(events.count, 3)
    guard case .changed(let running) = events[2] else {
      return XCTFail("entry into the watched state was not a change")
    }
    XCTAssertEqual(running.state, .running)

    // A full watcher queue laps explicitly instead of dropping a transition silently.
    for value: UInt64 in 2...10 {
      XCTAssertTrue(registry.setProperty(2, key: "pci.device", value: .unsigned(value)))
    }
    XCTAssertEqual(registry.readWatch(watch), [.lapped])
    XCTAssertEqual(registry.readWatch(watch), [])

    XCTAssertEqual(registry.removeSubtree(1), [2, 1])
    let removal = registry.readWatch(watch) ?? []
    XCTAssertTrue(removal.contains(.disappeared(2)))
    XCTAssertEqual(registry.node(1)?.state, .removed)
    XCTAssertEqual(registry.node(2)?.state, .removed)
    XCTAssertTrue(registry.closeWatch(watch))
    XCTAssertNil(registry.readWatch(watch))
  }

  func testPowerSuspendOrderIsDependentsBeforeProvidersAndReverseIsResume() {
    var registry = DeviceKitRegistry()!
    XCTAssertTrue(registry.insert(id: 1, stableID: stable(1), name: "power-domain"))
    XCTAssertTrue(registry.insert(id: 2, stableID: stable(2), name: "bus", providerID: 1, powerDependencies: [1]))
    XCTAssertTrue(registry.insert(id: 3, stableID: stable(3), name: "disk", providerID: 2, powerDependencies: [2]))
    XCTAssertTrue(registry.insert(id: 4, stableID: stable(4), name: "network", providerID: 2, powerDependencies: [2]))
    XCTAssertEqual(registry.powerSuspendOrder(), [3, 4, 2, 1])
    XCTAssertEqual(registry.powerSuspendOrder()?.reversed(), [1, 2, 4, 3])

    XCTAssertEqual(registry.removeSubtree(1), [3, 4, 2, 1])
    XCTAssertEqual(registry.powerSuspendOrder(), [])
  }

  func testPowerOrderRejectsDanglingDependency() {
    var registry = DeviceKitRegistry()!
    XCTAssertTrue(registry.insert(id: 1, stableID: stable(1), name: "provider"))
    XCTAssertTrue(registry.insert(id: 2, stableID: stable(2), name: "client", powerDependencies: [1]))
    // Delete only the provider object from the public mutation sequence by removing
    // a parentless subtree; the dependent then exposes the inconsistent plane.
    XCTAssertEqual(registry.removeSubtree(1), [1])
    XCTAssertNil(registry.powerSuspendOrder())
  }
}
