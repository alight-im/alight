import I2CBus
import PlatformI2C
@testable import PlatformDevices
import TarwinDeviceKit
import XCTest

/// The registry-composed view of I2C devices: firmware's controller path,
/// address and speed become the one scoped endpoint the manager may answer
/// a device driver's family connection with.
final class PlatformI2CRegistryTests: XCTestCase {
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
      ("#address-cells", TreeNode.cells([1])),
      ("#size-cells", TreeNode.cells([0])),
      ("clock-frequency", TreeNode.cells([400_000])),
    ]
    if controllerCompatible {
      controllerProperties.insert(("compatible", TreeNode.strings(["acme,i2c"])), at: 0)
    }
    return TreeNode(
      name: "",
      properties: [("compatible", TreeNode.strings(["acme,board"]))],
      children: [
        TreeNode(
          name: "i2c@0",
          properties: controllerProperties,
          children: [
            TreeNode(
              name: "touch@2c",
              properties: [
                ("compatible", TreeNode.strings(["acme,touch"])),
                ("reg", TreeNode.cells([0x2c])),
              ])
          ]),
        TreeNode(
          name: "i2c@1",
          properties: [
            ("compatible", TreeNode.strings(["acme,i2c"])),
            ("#address-cells", TreeNode.cells([1])),
            ("#size-cells", TreeNode.cells([0])),
          ],
          children: [
            TreeNode(
              name: "keys@48",
              properties: [
                ("compatible", TreeNode.strings(["acme,keys"])),
                ("reg", TreeNode.cells([0x48])),
              ])
          ]),
      ])
  }

  private func registry(
    _ board: TreeNode
  ) throws -> (registry: PlatformI2CRegistry, ids: [String: UInt64]) {
    let inventory = try platformInventory(.deviceTree(board.flattened())).get()
    let records = try inventory.nodes.enumerated().map { index, node in
      PlatformRegistryRecord(
        id: UInt64(index + 1), stable: try XCTUnwrap(stable(node.busPath)), wiredInterrupts: 0)
    }
    let binding = inventory.bind(records, stableIdentity: stable)
    XCTAssertTrue(binding.contradicted.isEmpty)
    var ids: [String: UInt64] = [:]
    for (id, node) in binding.nodes { ids[node.path] = id }
    return (PlatformI2CRegistry(binding: binding), ids)
  }

  private func node(_ path: String, resources: [PlatformResource]) -> PlatformNode {
    PlatformNode(
      source: .deviceTree,
      description: NodeDescriptionInput(
        name: path.split(separator: "/").last.map(String.init) ?? "root", busLocalAddress: [1],
        properties: [:]),
      parentPath: nil, path: path, resources: resources, identities: [])
  }

  private func registry(nodes: [UInt64: PlatformNode]) -> PlatformI2CRegistry {
    PlatformI2CRegistry(binding: PlatformBinding(nodes: nodes, contradicted: [], unregistered: []))
  }

  func testDeviceTreeConnectionResolvesControllerNodeAddressAndSpeed() throws {
    let (registry, ids) = try registry(board())
    let touch = try XCTUnwrap(ids["/i2c@0/touch@2c"])
    let controller = try XCTUnwrap(ids["/i2c@0"])
    let devices = try registry.devices(of: touch).get()
    XCTAssertEqual(devices.count, 1)
    XCTAssertEqual(devices.first?.controllerNode, controller)
    XCTAssertEqual(devices.first?.controllerPath, "/i2c@0")
    XCTAssertEqual(devices.first?.target, I2CTarget(address: 0x2c, hertz: 400_000))
    XCTAssertEqual(registry.controllerNode(forFirmwarePath: "/i2c@0"), controller)
  }

  func testScopedEndpointUsesExactlyTheFirmwareTarget() throws {
    final class Bus: I2CController, @unchecked Sendable {
      var targets: [I2CTarget] = []
      func transfer(to target: I2CTarget, write: [UInt8], readLength: Int)
        -> Result<[UInt8], DriverError>
      {
        targets.append(target)
        return .success(Array(repeating: 0xa5, count: readLength))
      }
    }
    let (registry, ids) = try registry(board())
    let touch = try XCTUnwrap(ids["/i2c@0/touch@2c"])
    let controllerNode = try XCTUnwrap(ids["/i2c@0"])
    let device = try registry.device(of: touch, on: controllerNode).get()
    let bus = Bus()
    let endpoint = registry.scopedDevice(for: device, controller: bus)
    let answer = try endpoint.transfer(write: [1, 2], readLength: 3).get()
    XCTAssertEqual(bus.targets, [I2CTarget(address: 0x2c, hertz: 400_000)])
    XCTAssertEqual(answer, [0xa5, 0xa5, 0xa5])
  }

  func testConnectionRefusesUnknownWrongMissingAndAmbiguousDevices() throws {
    let (treeRegistry, ids) = try registry(board())
    let touch = try XCTUnwrap(ids["/i2c@0/touch@2c"])
    XCTAssertEqual(treeRegistry.devices(of: 0xffff), .failure(.unknownConsumer))
    XCTAssertEqual(
      treeRegistry.device(of: touch, on: 0xffff), .failure(.controllerNotInRegistry(0xffff)))
    XCTAssertEqual(
      treeRegistry.device(of: touch, on: try XCTUnwrap(ids["/i2c@1"])), .failure(.noDevice))

    let bus = node("/bus", resources: [])
    let ambiguous = node(
      "/device",
      resources: [
        .i2c(controller: "/bus", address: 0x20, tenBit: false, hertz: 100_000),
        .i2c(controller: "/bus", address: 0x21, tenBit: false, hertz: 100_000),
      ])
    let ambiguousRegistry = registry(nodes: [1: bus, 2: ambiguous])
    XCTAssertEqual(ambiguousRegistry.device(of: 2, on: 1), .failure(.ambiguousDevice))
  }

  func testUnboundControllerEvidenceIsNotDroppedForAnotherController() throws {
    let bus = node("/bus", resources: [])
    let consumer = node(
      "/device",
      resources: [
        .i2c(controller: "/missing", address: 0x20, tenBit: false, hertz: 100_000),
        .i2c(controller: "/bus", address: 0x21, tenBit: false, hertz: 100_000),
      ])
    let registry = registry(nodes: [1: bus, 2: consumer])
    XCTAssertEqual(registry.devices(of: 2), .failure(.unknownController("/missing")))
    XCTAssertEqual(registry.device(of: 2, on: 1), .failure(.unknownController("/missing")))
  }

  func testMalformedTargetAndUnboundDeviceTreeControllerAreRefused() throws {
    let bus = node("/bus", resources: [])
    let consumer = node(
      "/device",
      resources: [.i2c(controller: "/bus", address: 0x80, tenBit: false, hertz: 100_000)])
    let manual = registry(nodes: [1: bus, 2: consumer])
    XCTAssertEqual(
      manual.devices(of: 2),
      .failure(.invalidTarget(address: 0x80, tenBit: false, hertz: 100_000)))

    let (treeRegistry, ids) = try registry(board(controllerCompatible: false))
    let touch = try XCTUnwrap(ids["/i2c@0/touch@2c"])
    XCTAssertEqual(treeRegistry.devices(of: touch), .failure(.unknownController("/i2c@0")))
  }
}
