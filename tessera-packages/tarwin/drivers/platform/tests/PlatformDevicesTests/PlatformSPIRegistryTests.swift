import PlatformSPI
import SPIBus
@testable import PlatformDevices
import TarwinDeviceKit
import XCTest

/// The registry-composed view of SPI devices: firmware's controller path
/// and exact wire facts become the one scoped endpoint a device driver's
/// family connection may receive.
final class PlatformSPIRegistryTests: XCTestCase {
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

  private func board(controllerCompatible: Bool = true) -> TreeNode {
    var controllerProperties: [(String, [UInt8])] = [
      ("#address-cells", TreeNode.cells([1])), ("#size-cells", TreeNode.cells([0])),
    ]
    if controllerCompatible {
      controllerProperties.insert(("compatible", TreeNode.strings(["acme,spi"])), at: 0)
    }
    return TreeNode(
      name: "",
      properties: [("compatible", TreeNode.strings(["acme,board"]))],
      children: [
        TreeNode(
          name: "spi@0", properties: controllerProperties,
          children: [
            TreeNode(
              name: "flash@2",
              properties: [
                ("compatible", TreeNode.strings(["acme,flash"])),
                ("reg", TreeNode.cells([2])),
                ("spi-max-frequency", TreeNode.cells([12_000_000])),
                ("spi-bits-per-word", TreeNode.cells([16])),
                ("spi-cpol", []), ("spi-cpha", []), ("spi-cs-high", []),
              ])
          ]),
        TreeNode(
          name: "spi@1",
          properties: [
            ("compatible", TreeNode.strings(["acme,spi"])),
            ("#address-cells", TreeNode.cells([1])), ("#size-cells", TreeNode.cells([0])),
          ]),
      ])
  }

  private func registry(
    _ board: TreeNode
  ) throws -> (registry: PlatformSPIRegistry, ids: [String: UInt64]) {
    let inventory = try platformInventory(.deviceTree(board.flattened())).get()
    let records = try inventory.nodes.enumerated().map { index, node in
      PlatformRegistryRecord(
        id: UInt64(index + 1), stable: try XCTUnwrap(stable(node.busPath)), wiredInterrupts: 0)
    }
    let binding = inventory.bind(records, stableIdentity: stable)
    XCTAssertTrue(binding.contradicted.isEmpty)
    var ids: [String: UInt64] = [:]
    for (id, node) in binding.nodes { ids[node.path] = id }
    return (PlatformSPIRegistry(binding: binding), ids)
  }

  private func node(_ path: String, resources: [PlatformResource]) -> PlatformNode {
    PlatformNode(
      source: .deviceTree,
      description: NodeDescriptionInput(
        name: path.split(separator: "/").last.map(String.init) ?? "root", busLocalAddress: [1],
        properties: [:]),
      parentPath: nil, path: path, resources: resources, identities: [])
  }

  private func registry(nodes: [UInt64: PlatformNode]) -> PlatformSPIRegistry {
    PlatformSPIRegistry(binding: PlatformBinding(nodes: nodes, contradicted: [], unregistered: []))
  }

  func testDeviceTreeConnectionResolvesExactTargetEvidence() throws {
    let (registry, ids) = try registry(board())
    let flash = try XCTUnwrap(ids["/spi@0/flash@2"])
    let controller = try XCTUnwrap(ids["/spi@0"])
    let devices = try registry.devices(of: flash).get()
    XCTAssertEqual(devices.count, 1)
    XCTAssertEqual(devices.first?.controllerNode, controller)
    XCTAssertEqual(devices.first?.controllerPath, "/spi@0")
    XCTAssertEqual(
      devices.first?.target,
      SPITarget(
        chipSelect: 2, frameBits: 16, mode: .mode3, hertz: 12_000_000,
        chipSelectPolarity: .activeHigh))
    XCTAssertEqual(registry.controllerNode(forFirmwarePath: "/spi@0"), controller)
  }

  func testScopedEndpointUsesExactlyTheFirmwareTarget() throws {
    final class Bus: SPIController, @unchecked Sendable {
      var targets: [SPITarget] = []
      func transfer(
        to target: SPITarget, outgoing: [UInt16], additionalReadFrames: Int
      ) -> Result<[UInt16], DriverError> {
        targets.append(target)
        return .success(Array(repeating: 0xa5, count: outgoing.count + additionalReadFrames))
      }
    }
    let (registry, ids) = try registry(board())
    let flash = try XCTUnwrap(ids["/spi@0/flash@2"])
    let controllerNode = try XCTUnwrap(ids["/spi@0"])
    let device = try registry.device(of: flash, on: controllerNode).get()
    let bus = Bus()
    let endpoint = registry.scopedDevice(for: device, controller: bus)
    let answer = try endpoint.transfer(outgoing: [0x1234], additionalReadFrames: 2).get()
    XCTAssertEqual(bus.targets, [device.target])
    XCTAssertEqual(answer, [0xa5, 0xa5, 0xa5])
  }

  func testConnectionRefusesUnknownWrongMissingAndAmbiguousDevices() throws {
    let (treeRegistry, ids) = try registry(board())
    let flash = try XCTUnwrap(ids["/spi@0/flash@2"])
    XCTAssertEqual(treeRegistry.devices(of: 0xffff), .failure(.unknownConsumer))
    XCTAssertEqual(
      treeRegistry.device(of: flash, on: 0xffff), .failure(.controllerNotInRegistry(0xffff)))
    XCTAssertEqual(
      treeRegistry.device(of: flash, on: try XCTUnwrap(ids["/spi@1"])), .failure(.noDevice))

    let bus = node("/bus", resources: [])
    let ambiguous = node(
      "/device",
      resources: [
        .spi(
          controller: "/bus", chipSelect: 0, wireMode: .fourWire, devicePolarity: .activeLow,
          dataBits: 8, clockPhase: .first, clockPolarity: .startsLow, hertz: 1_000_000),
        .spi(
          controller: "/bus", chipSelect: 1, wireMode: .fourWire, devicePolarity: .activeLow,
          dataBits: 8, clockPhase: .first, clockPolarity: .startsLow, hertz: 1_000_000),
      ])
    let ambiguousRegistry = registry(nodes: [1: bus, 2: ambiguous])
    XCTAssertEqual(ambiguousRegistry.device(of: 2, on: 1), .failure(.ambiguousDevice))
  }

  func testUnboundControllerEvidenceIsNotDroppedForAnotherController() throws {
    let bus = node("/bus", resources: [])
    let consumer = node(
      "/device",
      resources: [
        .spi(
          controller: "/missing", chipSelect: 0, wireMode: .fourWire, devicePolarity: .activeLow,
          dataBits: 8, clockPhase: .first, clockPolarity: .startsLow, hertz: 1_000_000),
        .spi(
          controller: "/bus", chipSelect: 1, wireMode: .fourWire, devicePolarity: .activeLow,
          dataBits: 8, clockPhase: .first, clockPolarity: .startsLow, hertz: 1_000_000),
      ])
    let registry = registry(nodes: [1: bus, 2: consumer])
    XCTAssertEqual(registry.devices(of: 2), .failure(.unknownController("/missing")))
    XCTAssertEqual(registry.device(of: 2, on: 1), .failure(.unknownController("/missing")))
  }

  func testUnrepresentableWireEvidenceFailsClosed() throws {
    let bus = node("/bus", resources: [])
    let wide = node(
      "/wide",
      resources: [
        .spi(
          controller: "/bus", chipSelect: 0, wireMode: .fourWire, devicePolarity: .activeLow,
          dataBits: 24, clockPhase: .first, clockPolarity: .startsLow, hertz: 1_000_000)
      ])
    let wideRegistry = registry(nodes: [1: bus, 2: wide])
    XCTAssertEqual(
      wideRegistry.devices(of: 2),
      .failure(
        .invalidTarget(
          chipSelect: 0, dataBits: 24, hertz: 1_000_000, clockPhase: .first,
          clockPolarity: .startsLow, devicePolarity: .activeLow)))

    let threeWire = node(
      "/three",
      resources: [
        .spi(
          controller: "/bus", chipSelect: 0, wireMode: .threeWire, devicePolarity: .activeLow,
          dataBits: 8, clockPhase: .first, clockPolarity: .startsLow, hertz: 1_000_000)
      ])
    let threeRegistry = registry(nodes: [1: bus, 2: threeWire])
    XCTAssertEqual(
      threeRegistry.devices(of: 2), .failure(.unsupportedThreeWire(chipSelect: 0)))
  }

  func testLookupAtInventoryScaleSelectsTheExactConsumerWithoutRewiringOthers() throws {
    var nodes: [UInt64: PlatformNode] = [:]
    nodes[1] = node("/bus", resources: [])
    for index in 0..<512 {
      nodes[UInt64(index + 2)] = node(
        "/device\(index)",
        resources: [
          .spi(
            controller: "/bus", chipSelect: UInt16(index), wireMode: .fourWire,
            devicePolarity: index % 2 == 0 ? .activeLow : .activeHigh, dataBits: 8,
            clockPhase: .first, clockPolarity: .startsLow, hertz: 1_000_000)
        ])
    }
    let registry = registry(nodes: nodes)
    for repetition in 0..<64 {
      let consumer = UInt64(2 + (repetition * 7) % 512)
      let device = try registry.device(of: consumer, on: 1).get()
      XCTAssertEqual(device.target.chipSelect, UInt16((repetition * 7) % 512))
      XCTAssertEqual(device.consumerNode, consumer)
    }
  }

  func testDeviceTreeControllerWithoutABoundNodeIsRefused() throws {
    let (treeRegistry, ids) = try registry(board(controllerCompatible: false))
    let flash = try XCTUnwrap(ids["/spi@0/flash@2"])
    XCTAssertEqual(treeRegistry.devices(of: flash), .failure(.unknownController("/spi@0")))
  }
}

/// Device-tree `cs-gpios` decoding as exact chip-select wiring evidence:
/// entry order is the logical select number, polarity is not re-inverted,
/// malformed bytes make every answer fail closed.
final class PlatformSPIGPIOChipSelectTests: XCTestCase {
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

  private func board(
    csGPIOs: [UInt32], gpioCells: UInt32 = 2, gpioCompatible: Bool = true
  ) -> TreeNode {
    var gpioProperties: [(String, [UInt8])] = [
      ("phandle", TreeNode.cells([5])), ("gpio-controller", []),
      ("#gpio-cells", TreeNode.cells([gpioCells])),
    ]
    if gpioCompatible {
      gpioProperties.insert(("compatible", TreeNode.strings(["acme,gpio"])), at: 0)
    }
    return TreeNode(
      name: "", properties: [("compatible", TreeNode.strings(["acme,board"]))],
      children: [
        TreeNode(name: "gpio@0", properties: gpioProperties),
        TreeNode(
          name: "spi@0",
          properties: [
            ("compatible", TreeNode.strings(["acme,spi"])),
            ("#address-cells", TreeNode.cells([1])), ("#size-cells", TreeNode.cells([0])),
            ("cs-gpios", TreeNode.cells(csGPIOs)),
          ]),
      ])
  }

  private func inventoryAndRegistry(
    _ board: TreeNode
  ) throws -> (PlatformInventory, PlatformSPIRegistry, [String: UInt64]) {
    let inventory = try platformInventory(.deviceTree(board.flattened())).get()
    let records = try inventory.nodes.enumerated().map { index, node in
      PlatformRegistryRecord(
        id: UInt64(index + 1), stable: try XCTUnwrap(stable(node.busPath)), wiredInterrupts: 0)
    }
    let binding = inventory.bind(records, stableIdentity: stable)
    XCTAssertTrue(binding.contradicted.isEmpty)
    var ids: [String: UInt64] = [:]
    for (id, node) in binding.nodes { ids[node.path] = id }
    return (inventory, PlatformSPIRegistry(binding: binding), ids)
  }

  func testValidSelectsKeepFirmwarePositionPolarityPinAndControllerIdentity() throws {
    let (inventory, registry, ids) = try inventoryAndRegistry(
      board(csGPIOs: [5, 4, 1, 5, 7, 0]))
    let spiPath = "/spi@0"
    let spiNode = try XCTUnwrap(inventory.nodes.first { $0.path == spiPath })
    XCTAssertEqual(
      spiNode.spiChipSelectGPIOs,
      [
        PlatformSPIChipSelectGPIO(position: 0, gpioControllerPath: "/gpio@0", pin: 4, activeLow: true),
        PlatformSPIChipSelectGPIO(position: 1, gpioControllerPath: "/gpio@0", pin: 7, activeLow: false),
      ])
    XCTAssertFalse(spiNode.hasMalformedSPIChipSelectGPIOs)
    let assignments = try registry.chipSelectAssignments(of: try XCTUnwrap(ids[spiPath])).get()
    XCTAssertEqual(assignments.count, 2)
    XCTAssertEqual(assignments[0].chipSelect, 0)
    XCTAssertEqual(assignments[0].pin, 4)
    XCTAssertTrue(assignments[0].activeLow)
    XCTAssertEqual(assignments[1].chipSelect, 1)
    XCTAssertEqual(assignments[1].pin, 7)
    XCTAssertFalse(assignments[1].activeLow)
    XCTAssertEqual(assignments[0].gpioControllerNode, try XCTUnwrap(ids["/gpio@0"]))
  }

  func testMalformedWidthsFlagsTruncationAndDuplicatesFailClosed() throws {
    let malformed: [[UInt32]] = [
      [5, 4, 2],              // unsupported GPIO flag bits
      [5, 4, 1, 5],           // trailing truncated handle
      [5, 4, 1, 5, 4, 0],     // same line asserted for two positions
      [5, 4],                 // two-cell target reference is incomplete
    ]
    for evidence in malformed {
      let (inventory, registry, ids) = try inventoryAndRegistry(board(csGPIOs: evidence))
      let spiNode = try XCTUnwrap(inventory.nodes.first { $0.path == "/spi@0" })
      XCTAssertTrue(spiNode.hasMalformedSPIChipSelectGPIOs)
      XCTAssertTrue(spiNode.spiChipSelectGPIOs.isEmpty)
      XCTAssertEqual(
        registry.chipSelectAssignments(of: try XCTUnwrap(ids["/spi@0"])),
        .failure(.malformedEvidence))
    }

    let (wideInventory, _, _) = try inventoryAndRegistry(
      board(csGPIOs: [5, 4, 1, 0], gpioCells: 3))
    let wide = try XCTUnwrap(wideInventory.nodes.first { $0.path == "/spi@0" })
    XCTAssertTrue(wide.hasMalformedSPIChipSelectGPIOs)
  }

  func testUnknownAndUnregisteredGPIOControllersAreRefusedExplicitly() throws {
    let missing = TreeNode(
      name: "", properties: [("compatible", TreeNode.strings(["acme,board"]))],
      children: [
        TreeNode(
          name: "spi@0",
          properties: [
            ("compatible", TreeNode.strings(["acme,spi"])),
            ("#address-cells", TreeNode.cells([1])), ("#size-cells", TreeNode.cells([0])),
            ("cs-gpios", TreeNode.cells([5, 4, 1])),
          ])
      ])
    let (inventory, _, _) = try inventoryAndRegistry(missing)
    let malformed = try XCTUnwrap(inventory.nodes.first { $0.path == "/spi@0" })
    XCTAssertTrue(malformed.hasMalformedSPIChipSelectGPIOs)

    let (_, registry, ids) = try inventoryAndRegistry(
      board(csGPIOs: [5, 4, 1], gpioCompatible: false))
    XCTAssertEqual(
      registry.chipSelectAssignments(of: try XCTUnwrap(ids["/spi@0"])),
      .failure(.unknownGPIOController("/gpio@0")))
  }
}
