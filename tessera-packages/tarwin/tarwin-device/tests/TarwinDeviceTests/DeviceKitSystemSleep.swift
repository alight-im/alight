import TarwinDeviceKit
import XCTest

final class DeviceKitSystemSleepTests: XCTestCase {
  private func sid(_ byte: UInt8) -> StableNodeID {
    StableNodeID(high: 0, low: UInt64(byte))
  }

  func testSuspendUsesPowerPlaneOrderAndResumeIsReverse() throws {
    var registry = try XCTUnwrap(DeviceKitRegistry())
    XCTAssertNil(registry.insert(id: 1, stableID: sid(1), name: "pmic", provider: 0, properties: [:]))
    XCTAssertNil(registry.insert(id: 2, stableID: sid(2), name: "bus", provider: 1, properties: [:], powerDependencies: [1]))
    XCTAssertNil(registry.insert(id: 3, stableID: sid(3), name: "device", provider: 2, properties: [:], powerDependencies: [2]))
    XCTAssertEqual(registry.powerPlaneOrder(), [3, 2, 1])
    let script = registry.systemSleepScript(wakeEvents: [:])
    XCTAssertEqual(script.suspend, [.suspend(node: 3), .suspend(node: 2), .suspend(node: 1)])
    XCTAssertEqual(script.resume, [.resume(node: 1), .resume(node: 2), .resume(node: 3)])
  }

  func testWakeSourceIsArmedAcrossSleepAndDisarmedAfterResume() throws {
    var registry = try XCTUnwrap(DeviceKitRegistry())
    XCTAssertNil(registry.insert(id: 1, stableID: sid(1), name: "power", provider: 0, properties: [:]))
    XCTAssertNil(registry.insert(id: 2, stableID: sid(2), name: "keyboard", provider: 1, properties: [:], powerDependencies: [1]))
    let script = registry.systemSleepScript(wakeEvents: [2: ["input"], 99: ["not-a-node"]])
    XCTAssertEqual(script.suspend, [
      .armWake(node: 2, events: ["input"]), .suspend(node: 2), .suspend(node: 1),
    ])
    XCTAssertEqual(script.resume, [
      .resume(node: 1), .resume(node: 2), .disarmWake(node: 2),
    ])
  }

  func testTransitiveDependenciesStayBeforeTheirProvidersRegardlessOfIDs() throws {
    var registry = try XCTUnwrap(DeviceKitRegistry())
    XCTAssertNil(registry.insert(id: 1, stableID: sid(1), name: "root-power", provider: 0, properties: [:]))
    XCTAssertNil(registry.insert(id: 9, stableID: sid(9), name: "leaf", provider: 1, properties: [:], powerDependencies: [1]))
    XCTAssertNil(registry.insert(id: 4, stableID: sid(4), name: "middle", provider: 1, properties: [:], powerDependencies: [1]))
    XCTAssertNil(registry.insert(id: 7, stableID: sid(7), name: "top", provider: 4, properties: [:], powerDependencies: [4, 9]))
    let order = registry.powerPlaneOrder()
    XCTAssertLessThan(order.firstIndex(of: 7)!, order.firstIndex(of: 4)!)
    XCTAssertLessThan(order.firstIndex(of: 7)!, order.firstIndex(of: 9)!)
    XCTAssertLessThan(order.firstIndex(of: 4)!, order.firstIndex(of: 1)!)
    XCTAssertLessThan(order.firstIndex(of: 9)!, order.firstIndex(of: 1)!)
  }
}
