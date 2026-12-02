import GPIOBus
import PlatformGPIO
@testable import PlatformDevices
import TarwinDeviceKit
import XCTest

private struct TestGPIOController: GPIOController {
  let lineCount: Int

  func configure(line: Int, _ direction: GPIODirection) -> Result<Void, DriverError> {
    .failure(.unsupported("test controller"))
  }
  func read(line: Int) -> Result<Bool, DriverError> { .failure(.unsupported("test controller")) }
  func write(line: Int, high: Bool) -> Result<Void, DriverError> {
    .failure(.unsupported("test controller"))
  }
  func interrupt(
    line: Int, trigger: GPIOTrigger
  ) -> Result<any InterruptSourceBackend, DriverError> {
    .failure(.unsupported("test controller"))
  }
  func releaseInterrupt(line: Int) -> Result<Void, DriverError> {
    .failure(.unsupported("test controller"))
  }
}

private final class RecordingGPIOController: GPIOController, @unchecked Sendable {
  let lineCount = 32
  var configured: [Int] = []
  var written: [(line: Int, high: Bool)] = []

  func configure(line: Int, _ direction: GPIODirection) -> Result<Void, DriverError> {
    configured.append(line)
    return .success(())
  }
  func read(line: Int) -> Result<Bool, DriverError> { .success(true) }
  func write(line: Int, high: Bool) -> Result<Void, DriverError> {
    written.append((line, high))
    return .success(())
  }
  func interrupt(
    line: Int, trigger: GPIOTrigger
  ) -> Result<any InterruptSourceBackend, DriverError> {
    .failure(.unsupported("test controller"))
  }
  func releaseInterrupt(line: Int) -> Result<Void, DriverError> { .success(()) }
}

/// The registry-composed view of GPIO lines: device-tree interrupt cells
/// become the same interrupt resource ACPI describes, ACPI `GpioIo` pins
/// become owned lines, and each exact line is joined to the controller's
/// registry node before a scoped endpoint is made.
final class PlatformGPIORegistryTests: XCTestCase {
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

  private func controller(_ name: String, phandle: UInt32, compatible: Bool = true) -> TreeNode {
    var properties: [(String, [UInt8])] = [
      ("phandle", TreeNode.cells([phandle])), ("gpio-controller", []),
      ("#interrupt-cells", TreeNode.cells([2])),
    ]
    if compatible { properties.insert(("compatible", TreeNode.strings(["acme,gpio"])), at: 0) }
    return TreeNode(name: name, properties: properties)
  }

  private func device(_ name: String, interrupts specifiers: [[UInt32]]) -> TreeNode {
    TreeNode(
      name: name,
      properties: [
        ("compatible", TreeNode.strings(["acme,device"])),
        ("interrupts-extended", TreeNode.cells(specifiers.flatMap { [5] + $0 })),
      ])
  }

  private func inventoryAndRegistry(
    children: [TreeNode]
  ) throws -> (inventory: PlatformInventory, registry: PlatformGPIORegistry, ids: [String: UInt64]) {
    let board = TreeNode(
      name: "",
      properties: [("compatible", TreeNode.strings(["acme,board"]))],
      children: children)
    let inventory = try platformInventory(.deviceTree(board.flattened())).get()
    let records = try inventory.nodes.enumerated().map { index, node in
      let interrupts = node.resources.filter { resource in
        switch resource {
        case .interrupt, .interruptCells, .gpioInterrupt: return true
        default: return false
        }
      }.count
      return PlatformRegistryRecord(
        id: UInt64(index + 1), stable: try XCTUnwrap(stable(node.busPath)),
        wiredInterrupts: interrupts)
    }
    let binding = inventory.bind(records, stableIdentity: stable)
    XCTAssertTrue(binding.contradicted.isEmpty)
    var ids: [String: UInt64] = [:]
    for (id, node) in binding.nodes { ids[node.path] = id }
    return (inventory, PlatformGPIORegistry(binding: binding), ids)
  }

  private func acpiInventoryAndRegistry(
    resources: [UInt8]
  ) throws -> (inventory: PlatformInventory, registry: PlatformGPIORegistry, ids: [String: UInt64]) {
    let table = AML.table([
      AML.scope(
        "\\_SB_",
        [
          AML.device("GPO0", [AML.name("_HID", AML.string("ACME0A00"))]),
          AML.device(
            "DEV0",
            [
              AML.name("_HID", AML.string("ACME0D00")),
              AML.name("_CRS", AML.buffer(resources + I2CDescriptionTests.end)),
            ]),
        ])
    ])
    let inventory = try platformInventory(.acpi(definitionBlocks: [table])).get()
    XCTAssertTrue(inventory.diagnostics.isEmpty)
    let records = try inventory.nodes.enumerated().map { index, node in
      PlatformRegistryRecord(
        id: UInt64(index + 1), stable: try XCTUnwrap(stable(node.busPath)), wiredInterrupts: 0)
    }
    let binding = inventory.bind(records, stableIdentity: stable)
    XCTAssertTrue(binding.contradicted.isEmpty)
    var ids: [String: UInt64] = [:]
    for (id, node) in binding.nodes { ids[node.path] = id }
    return (inventory, PlatformGPIORegistry(binding: binding), ids)
  }

  func testEveryStandardGPIOTriggerFormIsDecoded() throws {
    let specifiers: [(String, UInt32, UInt32, PlatformInterruptTrigger, Bool)] = [
      ("rising", 3, 1, .edge, false), ("falling", 4, 2, .edge, true),
      ("high", 5, 4, .level, false), ("low", 6, 8, .level, true),
    ]
    let (inventory, _, _) = try inventoryAndRegistry(children: [
      controller("gpio@0", phandle: 5)
    ] + specifiers.map { device($0.0, interrupts: [[$0.1, $0.2]]) })
    let resources = try specifiers.map { name, _, _, _, _ in
      try XCTUnwrap(inventory.node(at: "/" + name)?.resources.first)
    }
    XCTAssertEqual(
      resources,
      specifiers.map { _, pin, _, trigger, activeLow in
        .gpioInterrupt(
          controller: "/gpio@0", pin: UInt16(pin), trigger: trigger, activeLow: activeLow,
          shared: false)
      })
  }

  func testNonstandardGPIOInterruptsStayControllerDomainEvidence() throws {
    let (inventory, _, _) = try inventoryAndRegistry(children: [
      controller("gpio@0", phandle: 5), device("unknown", interrupts: [[9, 3]]),
      device("wide", interrupts: [[0x1_0000, 8]]),
    ])
    XCTAssertEqual(
      [inventory.node(at: "/unknown")?.resources.first, inventory.node(at: "/wide")?.resources.first],
      [.interruptCells(parent: 5, cells: [9, 3]), .interruptCells(parent: 5, cells: [0x1_0000, 8])])
  }

  func testTheExactInterruptResolvesToARegistryNodeAndScopedLine() throws {
    let (_, registry, ids) = try inventoryAndRegistry(children: [
      controller("gpio@0", phandle: 5), device("touchpad", interrupts: [[17, 8]]),
    ])
    let consumer = try XCTUnwrap(ids["/touchpad"])
    let controllerNode = try XCTUnwrap(ids["/gpio@0"])
    XCTAssertEqual(registry.controllerNode(forFirmwarePath: "/gpio@0"), controllerNode)
    let interrupt = try registry.interrupt(of: consumer, on: controllerNode).get()
    XCTAssertEqual(
      interrupt,
      PlatformGPIOInterrupt(
        consumerNode: consumer, controllerNode: controllerNode, controllerPath: "/gpio@0",
        pin: 17, trigger: .level, activeLow: true, shared: false))
    let line = try registry.scopedLine(for: interrupt, controller: TestGPIOController(lineCount: 32)).get()
    XCTAssertEqual(line.line, 17)
  }

  func testExactConnectionRefusesMissingWrongAndAmbiguousEvidence() throws {
    let (_, registry, ids) = try inventoryAndRegistry(children: [
      controller("gpio@0", phandle: 5), device("quiet", interrupts: []),
      device("ambiguous", interrupts: [[3, 8], [4, 8]]),
    ])
    let quiet = try XCTUnwrap(ids["/quiet"])
    let ambiguous = try XCTUnwrap(ids["/ambiguous"])
    let controllerNode = try XCTUnwrap(ids["/gpio@0"])
    XCTAssertEqual(registry.interrupt(of: quiet, on: controllerNode), .failure(.noInterrupt))
    XCTAssertEqual(registry.interrupt(of: ambiguous, on: controllerNode), .failure(.ambiguousInterrupt))
    XCTAssertEqual(registry.interrupt(of: 0xffff, on: controllerNode), .failure(.unknownConsumer))
    XCTAssertEqual(
      registry.interrupt(of: quiet, on: 0xffff), .failure(.controllerNotInRegistry(0xffff)))
  }

  func testACPIOwnedLinesResolveInResourceOrderOnTheirController() throws {
    let (inventory, registry, ids) = try acpiInventoryAndRegistry(
      resources:
        I2CDescriptionTests.gpio("\\_SB.GPO0", pins: [3, 4], flags: 0, connection: 1)
        + I2CDescriptionTests.gpio("\\_SB.GPO0", pins: [5], flags: 1, connection: 1))
    let consumer = try XCTUnwrap(ids["\\_SB_.DEV0"])
    let controller = try XCTUnwrap(ids["\\_SB_.GPO0"])
    XCTAssertEqual(
      inventory.node(at: "\\_SB_.DEV0")?.resources,
      [
        .gpioLine(controller: "\\_SB_.GPO0", pin: 3, input: true, output: true),
        .gpioLine(controller: "\\_SB_.GPO0", pin: 4, input: true, output: true),
        .gpioLine(controller: "\\_SB_.GPO0", pin: 5, input: true, output: false),
      ])
    let lines = try registry.lines(of: consumer, on: controller).get()
    XCTAssertEqual(
      lines.map { "\($0.pin):\($0.input):\($0.output):\($0.position)" },
      ["3:true:true:0", "4:true:true:1", "5:true:false:2"])
    XCTAssertEqual(registry.line(of: consumer, on: controller), .failure(.ambiguousLine))
  }

  func testOutputOnlyACPILineIsScopedAndInputUseIsRefused() throws {
    let (_, registry, ids) = try acpiInventoryAndRegistry(
      resources: I2CDescriptionTests.gpio("\\_SB.GPO0", pins: [6], flags: 2, connection: 1))
    let consumer = try XCTUnwrap(ids["\\_SB_.DEV0"])
    let controllerNode = try XCTUnwrap(ids["\\_SB_.GPO0"])
    let assigned = try registry.line(of: consumer, on: controllerNode).get()
    let controller = RecordingGPIOController()
    let line = try registry.scopedLine(for: assigned, controller: controller).get()
    XCTAssertEqual(line.line, 6)
    guard case .failure(.invalidRequest) = line.configure(.input) else {
      return XCTFail("input configuration was not refused")
    }
    guard case .failure(.invalidRequest) = line.read() else {
      return XCTFail("input sampling was not refused")
    }
    XCTAssertEqual(line.write(high: true), .success(()))
    XCTAssertEqual(controller.written.map { $0.line }, [6])
    XCTAssertEqual(line.configure(.output(high: true)), .success(()))
    XCTAssertEqual(line.read(), .success(true))
  }

  func testInputOnlyACPILineRefusesOutputAndUnknownControllersFailClosed() throws {
    let (_, registry, ids) = try acpiInventoryAndRegistry(
      resources: I2CDescriptionTests.gpio("\\_SB.GPO0", pins: [7], flags: 1, connection: 1))
    let consumer = try XCTUnwrap(ids["\\_SB_.DEV0"])
    let controllerNode = try XCTUnwrap(ids["\\_SB_.GPO0"])
    let assigned = try registry.line(of: consumer, on: controllerNode).get()
    let controller = RecordingGPIOController()
    let line = try registry.scopedLine(for: assigned, controller: controller).get()
    guard case .failure(.invalidRequest) = line.configure(.output(high: false)) else {
      return XCTFail("output configuration was not refused")
    }
    guard case .failure(.invalidRequest) = line.write(high: false) else {
      return XCTFail("output driving was not refused")
    }
    XCTAssertEqual(line.read(), .success(true))
    XCTAssertTrue(controller.written.isEmpty)

    let (_, missing, missingIDs) = try acpiInventoryAndRegistry(
      resources: I2CDescriptionTests.gpio("\\_SB.GONE", pins: [1], flags: 0, connection: 1))
    let missingConsumer = try XCTUnwrap(missingIDs["\\_SB_.DEV0"])
    XCTAssertEqual(missing.lines(of: missingConsumer), .failure(.unknownController("\\_SB_.GONE")))
  }

  func testUnknownFirmwareControllerAndMissingPinAreRefused() throws {
    let (_, registry, ids) = try inventoryAndRegistry(children: [
      controller("gpio@0", phandle: 5, compatible: false), device("touchpad", interrupts: [[17, 8]]),
    ])
    let consumer = try XCTUnwrap(ids["/touchpad"])
    XCTAssertEqual(registry.interrupts(of: consumer), .failure(.unknownController("/gpio@0")))

    let interrupt = PlatformGPIOInterrupt(
      consumerNode: consumer, controllerNode: 1, controllerPath: "/gpio@0", pin: 17,
      trigger: .level, activeLow: true, shared: false)
    guard case .failure(.lineOutsideController(pin: 17, lineCount: 17)) = registry.scopedLine(
      for: interrupt, controller: TestGPIOController(lineCount: 17))
    else { return XCTFail("a pin outside the controller was scoped") }
  }
}
