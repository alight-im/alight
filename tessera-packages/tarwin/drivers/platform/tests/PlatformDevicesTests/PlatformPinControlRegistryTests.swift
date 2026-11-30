import PlatformPins
@testable import PlatformDevices
import PlatformServices
import TarwinDeviceKit
import XCTest

/// The registry-composed view of pin-control states: a phandle in a
/// consumer's `pinctrl-N` property becomes a state on the registry node of
/// the controller below which firmware describes it.
final class PlatformPinControlRegistryTests: XCTestCase {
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

  private func state(_ name: String, handle: UInt32) -> TreeNode {
    TreeNode(name: name, properties: [("phandle", TreeNode.cells([handle]))])
  }

  private func board(firstControllerCompatible: Bool = true) -> TreeNode {
    TreeNode(
      name: "",
      properties: [("compatible", TreeNode.strings(["acme,board"]))],
      children: [
        TreeNode(
          name: "pins0",
          properties: firstControllerCompatible
            ? [("compatible", TreeNode.strings(["pinctrl-single"]))] : [],
          children: [
            state("uart-default", handle: 20),
            TreeNode(name: "group", children: [state("uart-sleep", handle: 21)]),
          ]),
        TreeNode(
          name: "pins1",
          properties: [("compatible", TreeNode.strings(["acme,pins"]))],
          children: [state("spi-default", handle: 30)]),
        TreeNode(
          name: "serial",
          properties: [
            ("compatible", TreeNode.strings(["acme,serial"])),
            ("pinctrl-0", TreeNode.cells([20, 30])),
            ("pinctrl-1", TreeNode.cells([21])),
            ("pinctrl-names", TreeNode.strings(["default", "sleep"])),
          ]),
      ])
  }

  private func registry(
    _ board: TreeNode
  ) throws -> (registry: PlatformPinControlRegistry, ids: [String: UInt64]) {
    let inventory = try platformInventory(.deviceTree(board.flattened())).get()
    let records = try inventory.nodes.enumerated().map { index, node in
      PlatformRegistryRecord(
        id: UInt64(index + 1), stable: try XCTUnwrap(stable(node.busPath)), wiredInterrupts: 0)
    }
    let binding = inventory.bind(records, stableIdentity: stable)
    XCTAssertTrue(binding.contradicted.isEmpty)
    var ids: [String: UInt64] = [:]
    for (id, node) in binding.nodes { ids[node.path] = id }
    return (PlatformPinControlRegistry(binding: binding), ids)
  }

  func testEveryStateResolvesToItsControllerNodeInFirmwareOrder() throws {
    let (registry, ids) = try registry(board())
    let serial = try XCTUnwrap(ids["/serial"])
    let states = try registry.states(of: serial).get()
    XCTAssertEqual(
      states.map { "\($0.firmwareHandle):\($0.controllerPath):\($0.position):\($0.name ?? "-")" },
      ["20:/pins0:0:default", "30:/pins1:0:default", "21:/pins0:1:sleep"])
  }

  func testStatesOnOneControllerAreSelectedWithoutScanningOtherControllers() throws {
    let (registry, ids) = try registry(board())
    let serial = try XCTUnwrap(ids["/serial"])
    let pins0 = try XCTUnwrap(ids["/pins0"])
    let states = try registry.states(of: serial, on: pins0).get()
    XCTAssertEqual(states.map(\.firmwareHandle), [20, 21])
  }

  func testNestedStateUsesNearestControllerAncestor() throws {
    let (registry, ids) = try registry(board())
    let serial = try XCTUnwrap(ids["/serial"])
    let states = try registry.states(of: serial).get()
    XCTAssertEqual(states.last?.statePath, "/pins0/group/uart-sleep")
    XCTAssertEqual(states.last?.controllerNode, ids["/pins0"])
  }

  func testFirmwareHandleResolvesThroughTheControllerImplementation() throws {
    struct Controller: PinController {
      let pinCount = 0
      let stateCount = 2
      func describe(pin: Int) -> Result<PinDescription, DriverError> {
        .failure(.invalidRequest("no pins"))
      }
      func describe(state: Int) -> Result<PinStateDescription, DriverError> {
        .failure(.invalidRequest("no states"))
      }
      func state(firmwareHandle: UInt32) -> Result<Int, DriverError> {
        firmwareHandle == 20 ? .success(1) : .failure(.invalidRequest("unknown handle"))
      }
      func holder(pin: Int) -> Result<Int?, DriverError> { .success(nil) }
      func select(state: Int, replacing: Int?) -> Result<Void, DriverError> { .success(()) }
      func release(state: Int) -> Result<Void, DriverError> { .success(()) }
      func multiplexer(pin: Int) -> Result<UInt32, DriverError> { .success(0) }
      func configuration(pin: Int) -> Result<PinConfiguration, DriverError> {
        .success(PinConfiguration())
      }
      func configure(pin: Int, _ change: PinConfiguration) -> Result<Void, DriverError> {
        .success(())
      }
    }
    let (registry, ids) = try registry(board())
    let serial = try XCTUnwrap(ids["/serial"])
    let first = try XCTUnwrap(registry.states(of: serial).get().first)
    XCTAssertEqual(try registry.stateNumber(for: first, controller: Controller()).get(), 1)
  }

  func testUnknownAndWrongRegistryNodesAreRefused() throws {
    let (registry, ids) = try registry(board())
    let serial = try XCTUnwrap(ids["/serial"])
    XCTAssertEqual(registry.states(of: 0xffff), .failure(.unknownConsumer))
    XCTAssertEqual(
      registry.states(of: serial, on: 0xffff), .failure(.controllerNotInRegistry(0xffff)))
  }

  func testStateBelowNoBoundControllerIsRefused() throws {
    let (registry, ids) = try registry(board(firstControllerCompatible: false))
    let serial = try XCTUnwrap(ids["/serial"])
    XCTAssertEqual(
      registry.states(of: serial), .failure(.unknownController("/pins0/uart-default")))
  }
}
