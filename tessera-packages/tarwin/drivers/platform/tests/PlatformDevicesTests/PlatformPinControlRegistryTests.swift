import PlatformPins
@testable import PlatformDevices
import PlatformServices
import TarwinDeviceKit
import XCTest

/// A controller double which records whole ownership transitions and applies
/// the family contract's replacement-set validation. It is deliberately
/// behavioral rather than a register reimplementation: the composition under
/// test must pass complete simultaneous sets, not a sequence of convenient
/// single-state operations.
private final class LeasePinController: PinController, @unchecked Sendable {
  let pinCount = 0
  let stateCount = 16
  var numbers: [UInt32: Int]
  var batches: [(states: [Int], replacing: [Int])] = []
  var selected = Set<Int>()
  var selectError: DriverError?

  init(numbers: [UInt32: Int]) { self.numbers = numbers }

  func describe(pin: Int) -> Result<PinDescription, DriverError> {
    .failure(.invalidRequest("no pins"))
  }
  func describe(state: Int) -> Result<PinStateDescription, DriverError> {
    .failure(.invalidRequest("no state description"))
  }
  func state(firmwareHandle: UInt32) -> Result<Int, DriverError> {
    guard let number = numbers[firmwareHandle] else {
      return .failure(.invalidRequest("unknown handle"))
    }
    return .success(number)
  }
  func holder(pin: Int) -> Result<Int?, DriverError> { .success(nil) }
  func select(state: Int, replacing: Int?) -> Result<Void, DriverError> {
    select(states: [state], replacing: replacing.map { [$0] } ?? [])
  }
  func select(states: [Int], replacing: [Int]) -> Result<Void, DriverError> {
    if let selectError { return .failure(selectError) }
    guard Set(states).count == states.count, Set(replacing).count == replacing.count,
      replacing.allSatisfy({ selected.contains($0) })
    else { return .failure(.invalidRequest("bad replacement evidence")) }
    batches.append((states, replacing))
    selected.subtract(replacing)
    selected.formUnion(states)
    return .success(())
  }
  func release(state: Int) -> Result<Void, DriverError> {
    guard selected.remove(state) != nil else {
      return .failure(.invalidRequest("state is not selected"))
    }
    return .success(())
  }
  func multiplexer(pin: Int) -> Result<UInt32, DriverError> { .success(0) }
  func configuration(pin: Int) -> Result<PinConfiguration, DriverError> {
    .success(PinConfiguration())
  }
  func configure(pin: Int, _ change: PinConfiguration) -> Result<Void, DriverError> {
    .success(())
  }
}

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

  private func board(
    firstControllerCompatible: Bool = true, secondDefaultOnFirstController: Bool = false
  ) -> TreeNode {
    let firstStates: [TreeNode] =
      if secondDefaultOnFirstController {
        [
          state("uart-default", handle: 20),
          state("uart-default-cts", handle: 22),
          TreeNode(name: "group", children: [state("uart-sleep", handle: 21)]),
        ]
      } else {
        [
          state("uart-default", handle: 20),
          TreeNode(name: "group", children: [state("uart-sleep", handle: 21)]),
        ]
      }
    return TreeNode(
      name: "",
      properties: [("compatible", TreeNode.strings(["acme,board"]))],
      children: [
        TreeNode(
          name: "pins0",
          properties: firstControllerCompatible
            ? [("compatible", TreeNode.strings(["pinctrl-single"]))] : [],
          children: firstStates),
        TreeNode(
          name: "pins1",
          properties: [("compatible", TreeNode.strings(["acme,pins"]))],
          children: [state("spi-default", handle: 30)]),
        TreeNode(
          name: "serial",
          properties: [
            ("compatible", TreeNode.strings(["acme,serial"])),
            (
              "pinctrl-0",
              TreeNode.cells(secondDefaultOnFirstController ? [20, 22, 30] : [20, 30])
            ),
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
      func select(states: [Int], replacing: [Int]) -> Result<Void, DriverError> { .success(()) }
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

  func testLeaseSelectsWholeFirmwarePositionsThroughOneController() throws {
    let (registry, ids) = try registry(board(secondDefaultOnFirstController: true))
    let serial = try XCTUnwrap(ids["/serial"])
    let pins0 = try XCTUnwrap(ids["/pins0"])
    let controller = LeasePinController(numbers: [20: 2, 21: 5, 22: 3])
    let lease = try registry.lease(of: serial, on: pins0, controller: controller).get()

    try lease.select(named: "default").get()
    XCTAssertEqual(lease.selectedPosition, 0)
    XCTAssertEqual(lease.selectedStateNumbers, [2, 3])
    try lease.select(named: "sleep").get()
    XCTAssertEqual(lease.selectedPosition, 1)
    XCTAssertEqual(lease.selectedStateNumbers, [5])
    XCTAssertEqual(controller.batches.map(\.states), [[2, 3], [5]])
    XCTAssertEqual(controller.batches.map(\.replacing), [[], [2, 3]])

    // Re-selecting the same position is exact ownership evidence and does
    // not issue another hardware transition.
    try lease.select(position: 1).get()
    XCTAssertEqual(controller.batches.count, 2)
    try lease.close().get()
    XCTAssertEqual(controller.batches.last?.states, [])
    XCTAssertEqual(controller.batches.last?.replacing, [5])
    XCTAssertTrue(lease.isClosed)
    XCTAssertEqual(lease.select(position: 0), .failure(.closed))
  }

  func testLeaseTreatsAPositionWithoutThisControllerAsReleaseEvidence() throws {
    let (registry, ids) = try registry(board())
    let serial = try XCTUnwrap(ids["/serial"])
    let pins1 = try XCTUnwrap(ids["/pins1"])
    let controller = LeasePinController(numbers: [30: 7])
    let lease = try registry.lease(of: serial, on: pins1, controller: controller).get()

    try lease.select(position: 0).get()
    try lease.select(position: 1).get()
    XCTAssertEqual(controller.batches.map(\.states), [[7], []])
    XCTAssertEqual(controller.batches.map(\.replacing), [[], [7]])
    XCTAssertEqual(lease.selectedPosition, 1)
    XCTAssertTrue(lease.selectedStateNumbers.isEmpty)
  }

  func testLeaseResolvesEveryHandleBeforeCreationAndKeepsCloseFailureOpen() throws {
    let (registry, ids) = try registry(board())
    let serial = try XCTUnwrap(ids["/serial"])
    let pins0 = try XCTUnwrap(ids["/pins0"])

    let missing = LeasePinController(numbers: [20: 2])
    XCTAssertEqual(
      registry.lease(of: serial, on: pins0, controller: missing),
      .failure(.implementation(.invalidRequest("unknown handle"))))

    let controller = LeasePinController(numbers: [20: 2, 21: 5])
    let lease = try registry.lease(of: serial, on: pins0, controller: controller).get()
    try lease.select(position: 0).get()
    controller.selectError = .deviceNotResponding
    XCTAssertEqual(lease.close(), .failure(.deviceNotResponding))
    XCTAssertFalse(lease.isClosed)
    controller.selectError = nil
    try lease.close().get()
    XCTAssertTrue(lease.isClosed)
    guard case .failure(.invalidRequest) = lease.close() else {
      return XCTFail("closing a closed lease was not refused")
    }
  }

  func testLeaseNameAndPositionLookupMissesAreRefused() throws {
    let (registry, ids) = try registry(board())
    let serial = try XCTUnwrap(ids["/serial"])
    let pins0 = try XCTUnwrap(ids["/pins0"])
    let lease = try registry.lease(
      of: serial, on: pins0, controller: LeasePinController(numbers: [20: 2, 21: 5])
    ).get()
    XCTAssertEqual(lease.select(named: "missing"), .failure(.unknownName("missing")))
    XCTAssertEqual(lease.select(position: 99), .failure(.unknownPosition(99)))
  }
}
