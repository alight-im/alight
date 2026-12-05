@testable import PlatformDevices
import DesignWareGPIO
import PlatformGPIO
import XCTest

/// ACPI `_DSD` port descriptions become the same line map as a device tree.
final class DesignWareGPIOACPITests: XCTestCase {
  private let devicePropertiesUUID: [UInt8] = [
    0x14, 0xd8, 0xff, 0xda, 0xba, 0x6e, 0x8c, 0x4d,
    0x8a, 0x91, 0xbc, 0x9b, 0xbf, 0x4a, 0xa3, 0x01,
  ]

  private func properties(_ entries: [AML.Code]) -> AML.Code {
    AML.list([AML.buffer(devicePropertiesUUID), AML.list(entries)])
  }

  private func port(
    _ name: String, properties entries: [AML.Code]? = [], status: UInt64? = nil
  ) -> AML.Code {
    var body: [AML.Code] = []
    if let status { body.append(AML.name("_STA", AML.integer(status))) }
    if let entries { body.append(AML.name("_DSD", properties(entries))) }
    return AML.device(name, body)
  }

  private func machine(
    hid: String = "APMC0D07", children: [AML.Code]
  ) throws -> (platform: ACPIPlatform, controller: PlatformNode) {
    let table = AML.table([
      AML.scope(
        "\\_SB_",
        [
          AML.device(
            "GPI0",
            [AML.name("_HID", AML.string(hid))] + children)
        ])
    ])
    let platform = try ACPIPlatform.make(definitionBlocks: [table]).get()
    let controller = try XCTUnwrap(platform.inventory.node(at: "\\_SB_.GPI0"))
    return (platform, controller)
  }

  private func refusal(
    _ result: Result<DesignWareGPIODescription, DesignWareGPIORefusal>
  ) -> DesignWareGPIORefusal? {
    guard case .failure(let refusal) = result else { return nil }
    return refusal
  }

  func testPortChildrenBecomeTheControllersLineMap() throws {
    let (platform, controller) = try machine(children: [
      port("PRT0", properties: [AML.string("reg"), AML.integer(0), AML.string("ngpios"), AML.integer(20)]),
      port(
        "PRT1",
        properties: [
          AML.string("reg"), AML.integer(1),
          AML.string("snps,nr-gpios"), AML.integer(8),
        ]),
      port("PRT2", properties: [AML.string("reg"), AML.integer(2)]),
      port(
        "PRT3",
        properties: [AML.string("reg"), AML.integer(3), AML.string("ngpios"), AML.integer(4)],
        status: 0),
    ])
    let description = try designWareGPIODescription(
      acpi: platform.namespace, controller: controller).get()
    XCTAssertEqual(description.widths, [20, 8, 32, 0])
    XCTAssertEqual(description.lineCount, 96)
  }

  func testMalformedPortPropertiesRefuseTheWholeDescription() throws {
    let malformed: [(String, [AML.Code])] = [
      ("missing", []),
      ("wrong type", [AML.string("reg"), AML.string("0")]),
      ("too wide", [AML.string("reg"), AML.integer(0), AML.string("ngpios"), AML.integer(33)]),
      ("too large", [AML.string("reg"), AML.integer(0x1_0000_0000)]),
    ]
    for (what, entries) in malformed {
      let (platform, controller) = try machine(children: [port("PRT0", properties: entries)])
      guard case .badPort("PRT0", _)? = refusal(
        designWareGPIODescription(acpi: platform.namespace, controller: controller))
      else { return XCTFail("\(what) was taken for a port") }
    }
  }

  func testDuplicatedAndAbsentPortsAreRefused() throws {
    let duplicated = try machine(children: [
      port("PRT0", properties: [AML.string("reg"), AML.integer(0)]),
      port("PRT1", properties: [AML.string("reg"), AML.integer(0)]),
    ])
    guard case .badPort("PRT1", _)? = refusal(
      designWareGPIODescription(acpi: duplicated.platform.namespace, controller: duplicated.controller))
    else { return XCTFail("a port described twice was accepted") }

    let empty = try machine(children: [])
    XCTAssertEqual(
      refusal(designWareGPIODescription(acpi: empty.platform.namespace, controller: empty.controller)),
      .noPorts)
  }

  func testOnlyKnownACPIControllerNodesAreDescribed() throws {
    let wrong = try machine(hid: "ACPI0001", children: [
      port("PRT0", properties: [AML.string("reg"), AML.integer(0)])
    ])
    XCTAssertEqual(
      refusal(designWareGPIODescription(acpi: wrong.platform.namespace, controller: wrong.controller)),
      .notAController)
  }
}
