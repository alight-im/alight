@testable import PlatformDevices
import XCTest

/// `_DSD` device properties enter the ACPI inventory as ordered, typed
/// firmware evidence; malformed evidence faults only the device description.
final class ACPIPropertyTests: XCTestCase {
  private let devicePropertiesUUID: [UInt8] = [
    0x14, 0xd8, 0xff, 0xda, 0xba, 0x6e, 0x8c, 0x4d,
    0x8a, 0x91, 0xbc, 0x9b, 0xbf, 0x4a, 0xa3, 0x01,
  ]
  private let otherUUID: [UInt8] = [
    0xe6, 0xe3, 0xb8, 0xdb, 0x87, 0x58, 0x35, 0x4c,
    0xb5, 0x9b, 0x7e, 0xc2, 0x45, 0xd8, 0x58, 0x20,
  ]

  private func table(_ entries: [AML.Code]) -> [UInt8] {
    AML.table([
      AML.scope(
        "\\_SB_",
        [
          AML.device(
            "VIO0",
            [
              AML.name("_HID", AML.string("ACME0200")),
              AML.name("_DSD", AML.list(entries)),
            ])
        ])
    ])
  }

  private func inventory(_ entries: [AML.Code]) throws -> PlatformInventory {
    try platformInventory(.acpi(definitionBlocks: [table(entries)])).get()
  }

  func testDevicePropertiesKeepTheirTypesBytesOrderAndReferences() throws {
    let inventory = try inventory([
      AML.buffer(devicePropertiesUUID),
      AML.list([
        AML.string("clock-frequency"), AML.integer(1_000_000),
        AML.string("pin-count"), AML.integer(4),
        AML.string("blob"), AML.buffer([0xaa, 0x55]),
        AML.string("nested"), AML.list([AML.integer(1), AML.string("x"), AML.buffer([0])]),
        AML.string("self-reference"), AML.path("VIO0"),
      ]),
      AML.buffer(otherUUID),
      AML.list([AML.string("ignored"), AML.integer(1)]),
    ])
    let device = try XCTUnwrap(inventory.node(at: "\\_SB_.VIO0"))
    XCTAssertEqual(
      device.acpiProperties,
      [
        PlatformACPIProperty(key: Array("clock-frequency".utf8), value: .integer(1_000_000)),
        PlatformACPIProperty(key: Array("pin-count".utf8), value: .integer(4)),
        PlatformACPIProperty(key: Array("blob".utf8), value: .buffer([0xaa, 0x55])),
        PlatformACPIProperty(
          key: Array("nested".utf8),
          value: .package([.integer(1), .string(Array("x".utf8)), .buffer([0])])),
        PlatformACPIProperty(
          key: Array("self-reference".utf8), value: .reference("\\_SB_.VIO0")),
      ])
    XCTAssertEqual(inventory.diagnostics, [])
  }

  func testAKeyWithoutAValueFaultsTheDeviceDescription() throws {
    let inventory = try inventory([
      AML.buffer(devicePropertiesUUID),
      AML.list([AML.string("key-without-value")]),
    ])
    let device = try XCTUnwrap(inventory.node(at: "\\_SB_.VIO0"))
    XCTAssertEqual(device.acpiProperties, [])
    XCTAssertEqual(inventory.diagnostics.map(\.subject), ["\\_SB_.VIO0._DSD"])
    XCTAssertEqual(inventory.diagnostics.first?.error, .type)
  }

  func testADuplicateKeyIsMalformedEvidence() {
    let described: AMLValue = .package([
      .buffer(devicePropertiesUUID),
      .package([
        .string(Array("again".utf8)), .integer(1),
        .string(Array("again".utf8)), .integer(2),
      ]),
    ])
    XCTAssertNil(acpiDeviceProperties(described, namespace: AMLNamespace()))
  }

  func testAReferenceThatNamesNoNamespaceObjectIsMalformedEvidence() {
    let described: AMLValue = .package([
      .buffer(devicePropertiesUUID),
      .package([
        .string(Array("missing".utf8)), .reference(.name("\\_SB_.GONE")),
      ]),
    ])
    XCTAssertNil(acpiDeviceProperties(described, namespace: AMLNamespace()))
  }

  func testAnUnknownUUIDIsIgnoredButItsOuterShapeIsStillChecked() throws {
    let inventory = try inventory([
      AML.buffer(otherUUID),
      AML.integer(1),
    ])
    XCTAssertEqual(inventory.diagnostics.map(\.subject), ["\\_SB_.VIO0._DSD"])
  }

  func testPropertyNestingPastTheInterpreterDepthIsMalformedEvidence() {
    var nested: AMLValue = .integer(1)
    for _ in 0...AMLLimits.packageDepth { nested = .package([nested]) }
    let described: AMLValue = .package([
      .buffer(devicePropertiesUUID),
      .package([.string(Array("deep".utf8)), nested]),
    ])
    XCTAssertNil(acpiDeviceProperties(described, namespace: AMLNamespace()))
  }
}
