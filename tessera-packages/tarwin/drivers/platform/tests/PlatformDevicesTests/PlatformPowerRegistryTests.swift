import PlatformPower
@testable import PlatformDevices
import TarwinDeviceKit
import XCTest

/// The registry-composed view of power-plane dependencies: the controller
/// path plus unchanged cells firmware wrote become the exact dependency a
/// consumer's driver asks `PowerControl` for, joined to the controller's
/// registry node before the manager hands the connection over.
final class PlatformPowerRegistryTests: XCTestCase {
  /// A stand-in for the system's salted derivation: any deterministic
  /// function of the path serves because both sides of the binding use it.
  private func stable(_ path: [UInt8]) -> StableNodeID? {
    var high: UInt64 = 0xcbf2_9ce4_8422_2325
    var low: UInt64 = 0x9e37_79b9_7f4a_7c15
    for byte in path {
      high = (high ^ UInt64(byte)) &* 0x100_0000_01b3
      low = (low &+ UInt64(byte)) &* 0xff51_afd7_ed55_8ccd
      low ^= low >> 29
    }
    return StableNodeID(high: high, low: low)
  }

  /// A platform service controller: a clock, reset, power-domain or
  /// interconnect provider, or a GPIO controller, with the widths its
  /// binding declares.
  private func controller(
    _ name: String, phandle: UInt32, widths: [(String, UInt32)] = [], compatible: Bool = true
  ) -> TreeNode {
    var properties: [(String, [UInt8])] = [("phandle", TreeNode.cells([phandle]))]
    if compatible { properties.insert(("compatible", TreeNode.strings(["acme,\(name)"])), at: 0) }
    for (property, width) in widths {
      properties.append((property, TreeNode.cells([width])))
    }
    return TreeNode(name: name, properties: properties)
  }

  /// The board every test shares: a fixed-clock-like provider with one
  /// selector cell, an SCMI-like provider of two-cell clocks, resets and
  /// power domains, a one-cell interconnect provider, a regulator and a
  /// GPIO controller, and a consumer that depends on all of them.
  private func board(clockCompatible: Bool = true) -> TreeNode {
    let pinController = TreeNode(
      name: "pins",
      properties: [
        ("compatible", TreeNode.strings(["acme,pins"])),
      ],
      children: [
        TreeNode(
          name: "state",
          properties: [("phandle", TreeNode.cells([12]))])
      ])
    return TreeNode(
      name: "",
      properties: [("compatible", TreeNode.strings(["acme,board"]))],
      children: [
        controller("clock0", phandle: 7, widths: [("#clock-cells", 1)], compatible: clockCompatible),
        controller(
          "scmi", phandle: 8,
          widths: [("#clock-cells", 2), ("#reset-cells", 1), ("#power-domain-cells", 1)]),
        controller("noc", phandle: 10, widths: [("#interconnect-cells", 1)]),
        controller("gpio0", phandle: 11, widths: [("#gpio-cells", 2)]),
        controller("vdd", phandle: 9),
        pinController,
        TreeNode(
          name: "disk",
          properties: [
            ("compatible", TreeNode.strings(["acme,disk"])),
            ("clocks", TreeNode.cells([7, 3, 8, 1, 2])),
            ("clock-names", TreeNode.strings(["bus", "core"])),
            ("resets", TreeNode.cells([8, 5])),
            ("reset-names", TreeNode.strings(["reset"])),
            ("power-domains", TreeNode.cells([8, 2])),
            ("interconnects", TreeNode.cells([10, 4])),
            ("interconnect-names", TreeNode.strings(["dma"])),
            ("vdd-supply", TreeNode.cells([9])),
            ("gpios", TreeNode.cells([11, 6, 0])),
            ("pinctrl-0", TreeNode.cells([12])),
            ("pinctrl-names", TreeNode.strings(["default"])),
          ]),
      ])
  }

  private func inventoryAndRegistry(
    _ board: TreeNode
  ) throws -> (inventory: PlatformInventory, registry: PlatformPowerRegistry, ids: [String: UInt64]) {
    let inventory = try platformInventory(.deviceTree(board.flattened())).get()
    let records = try inventory.nodes.enumerated().map { index, node in
      PlatformRegistryRecord(
        id: UInt64(index + 1), stable: try XCTUnwrap(stable(node.busPath)),
        wiredInterrupts: 0)
    }
    let binding = inventory.bind(records, stableIdentity: stable)
    XCTAssertTrue(binding.contradicted.isEmpty)
    var ids: [String: UInt64] = [:]
    for (id, node) in binding.nodes { ids[node.path] = id }
    return (inventory, PlatformPowerRegistry(binding: binding), ids)
  }

  func testEveryPowerPlaneDependencyResolvesToItsControllerNode() throws {
    let (_, registry, ids) = try inventoryAndRegistry(board())
    let disk = try XCTUnwrap(ids["/disk"])
    let resolved = try registry.dependencies(of: disk).get()
    XCTAssertEqual(resolved.map(\.dependency), [
      .clock(controller: "/clock0", cells: [3], name: "bus"),
      .clock(controller: "/scmi", cells: [1, 2], name: "core"),
      .reset(controller: "/scmi", cells: [5], name: "reset"),
      .powerDomain(controller: "/scmi", cells: [2]),
      .interconnect(controller: "/noc", cells: [4], name: "dma"),
      .regulator(supply: "vdd", node: "/vdd", handle: 9),
    ])
    XCTAssertEqual(resolved.map(\.consumerNode), Array(repeating: disk, count: 6))
    XCTAssertEqual(resolved.map(\.controllerNode), try [
      XCTUnwrap(ids["/clock0"]), XCTUnwrap(ids["/scmi"]), XCTUnwrap(ids["/scmi"]),
      XCTUnwrap(ids["/scmi"]), XCTUnwrap(ids["/noc"]), XCTUnwrap(ids["/vdd"]),
    ])
    XCTAssertEqual(registry.controllerNode(forFirmwarePath: "/scmi"), ids["/scmi"])
  }

  func testGPIOLinesAndPinControlStatesAreNotPowerPlaneDependencies() throws {
    let (inventory, registry, ids) = try inventoryAndRegistry(board())
    let disk = try XCTUnwrap(ids["/disk"])
    let all = try XCTUnwrap(inventory.node(at: "/disk")?.dependencies)
    XCTAssertTrue(all.contains { dependency in
      if case .gpio = dependency { return true }
      return false
    })
    XCTAssertTrue(all.contains { dependency in
      if case .pinControl = dependency { return true }
      return false
    })
    XCTAssertFalse(try registry.dependencies(of: disk).get().contains { resolved in
      switch resolved.dependency {
      case .gpio, .pinControl: return true
      default: return false
      }
    })
  }

  func testPowerControlNamesAreTheExactOpaqueSpellings() throws {
    let (_, registry, ids) = try inventoryAndRegistry(board())
    let resolved = try registry.dependencies(of: try XCTUnwrap(ids["/disk"])).get()
    XCTAssertEqual(resolved.map(\.powerControlName), [
      "dt.clock.2f636c6f636b30.00000003",
      "dt.clock.2f73636d69.00000001-00000002",
      "dt.reset.2f73636d69.00000005",
      nil,
      nil,
      "dt.regulator.2f766464.00000009",
    ])
  }

  func testConnectionToAControllerSelectsExactlyItsDependencies() throws {
    let (_, registry, ids) = try inventoryAndRegistry(board())
    let disk = try XCTUnwrap(ids["/disk"])
    let scmi = try XCTUnwrap(ids["/scmi"])
    let clock0 = try XCTUnwrap(ids["/clock0"])
    XCTAssertEqual(try registry.dependencies(of: disk, on: scmi).get().map(\.dependency), [
      .clock(controller: "/scmi", cells: [1, 2], name: "core"),
      .reset(controller: "/scmi", cells: [5], name: "reset"),
      .powerDomain(controller: "/scmi", cells: [2]),
    ])
    XCTAssertEqual(try registry.dependencies(of: disk, on: clock0).get().map(\.dependency), [
      .clock(controller: "/clock0", cells: [3], name: "bus")
    ])
    XCTAssertEqual(try registry.dependencies(of: disk, on: try XCTUnwrap(ids["/vdd"])).get().count, 1)
    XCTAssertEqual(try registry.dependencies(of: disk, on: try XCTUnwrap(ids["/gpio0"])).get(), [])
  }

  func testConnectionRefusals() throws {
    let (_, registry, ids) = try inventoryAndRegistry(board())
    let disk = try XCTUnwrap(ids["/disk"])
    let scmi = try XCTUnwrap(ids["/scmi"])
    XCTAssertEqual(registry.dependencies(of: 0xffff), .failure(.unknownConsumer))
    XCTAssertEqual(
      registry.dependencies(of: disk, on: 0xffff), .failure(.controllerNotInRegistry(0xffff)))
    XCTAssertEqual(registry.dependencies(of: 0xffff, on: scmi), .failure(.unknownConsumer))
  }

  func testAControllerThatIsNotABoundNodeRefusesTheList() throws {
    let (_, registry, ids) = try inventoryAndRegistry(board(clockCompatible: false))
    let disk = try XCTUnwrap(ids["/disk"])
    XCTAssertEqual(registry.dependencies(of: disk), .failure(.unknownController("/clock0")))
    let scmi = try XCTUnwrap(ids["/scmi"])
    XCTAssertEqual(
      registry.dependencies(of: disk, on: scmi), .failure(.unknownController("/clock0")))
  }
}
