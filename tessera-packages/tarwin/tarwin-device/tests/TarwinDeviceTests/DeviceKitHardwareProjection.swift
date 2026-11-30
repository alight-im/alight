import TarwinDevice
import TarwinDeviceKit
import XCTest

final class DeviceKitHardwareProjectionTests: XCTestCase {
  private func hardware(
    location: DeviceLocation, identity: UInt64 = 0, deviceClass: UInt32 = 0,
    revision: UInt8 = 0, wake: Bool = false
  ) -> HardwareDevice {
    HardwareDevice(
      location: location, parent: nil, stable: StableDeviceID(high: 1, low: 2),
      identity: identity, deviceClass: deviceClass, revision: revision, group: 7, mmio: [],
      wiredInterrupts: 1, powerStates: DevicePowerState.d0.bit, wakeCapable: wake)
  }

  func testPciProjectionPublishesTheRegisteredHardwareFactsForMatching() {
    let requester: UInt16 = 0x23 << 8 | 0x1f << 3 | 7
    let identity: UInt64 = 0x0001_1af4_0201_1af4
    let projection = projectHardwareNode(
      hardware(
        location: .pci(segment: 2, requester: requester), identity: identity,
        deviceClass: 0x010802, revision: 0x42, wake: true))

    XCTAssertFalse(projection.name.isEmpty)
    XCTAssertEqual(projection.properties["pci.vendor"], .u64(0x1af4))
    XCTAssertEqual(projection.properties["pci.device"], .u64(0x0201))
    XCTAssertEqual(projection.properties["pci.subsystemVendor"], .u64(0x1af4))
    XCTAssertEqual(projection.properties["pci.subsystemDevice"], .u64(0x0001))
    XCTAssertEqual(projection.properties["pci.class"], .u64(0x010802))
    XCTAssertEqual(projection.properties["pci.revision"], .u64(0x42))
    XCTAssertEqual(projection.properties["pci.segment"], .u64(2))
    XCTAssertEqual(projection.properties["pci.bus"], .u64(0x23))
    XCTAssertEqual(projection.properties["pci.slot"], .u64(0x1f))
    XCTAssertEqual(projection.properties["pci.function"], .u64(7))
    XCTAssertEqual(projection.properties["power.wakeCapable"], .bool(true))

    let exactRevision = MatchDictionary(
      forms: [("pci.revision", .scalar(.u64(0x42)))], score: 100)!
    let wrongRevision = MatchDictionary(
      forms: [("pci.revision", .scalar(.u64(0x41)))], score: 100)!
    XCTAssertTrue(exactRevision.matches(projection.properties))
    XCTAssertFalse(wrongRevision.matches(projection.properties))
  }

  func testFirmwareProjectionHasNoPciIdentity() {
    let projection = projectHardwareNode(
      hardware(location: .firmware(41), wake: false))

    XCTAssertFalse(projection.name.isEmpty)
    XCTAssertEqual(projection.properties["power.wakeCapable"], .bool(false))
    XCTAssertNil(projection.properties["pci.vendor"])
    XCTAssertNil(projection.properties["pci.revision"])
    XCTAssertNil(projection.properties["pci.bus"])
  }

  func testAcpiFirmwareEvidenceProjectsRegisteredMatchProperties() {
    let evidence = FirmwareMatchEvidence.acpi(
      hardwareID: Array("PNP0A08".utf8),
      compatibleIDs: [Array("PNP0A03".utf8), Array("PNP0A08".utf8)],
      uniqueID: Array("0".utf8), address: 0x001f_0000)
    let projection = projectHardwareNode(
      hardware(location: .firmware(41)), firmwareEvidence: evidence)

    XCTAssertEqual(projection.properties["acpi.hid"], .string("PNP0A08"))
    XCTAssertEqual(
      projection.properties["acpi.cid"],
      .array([.string("PNP0A03"), .string("PNP0A08")]))
    XCTAssertEqual(projection.properties["acpi.uid"], .string("0"))
    XCTAssertEqual(projection.properties["acpi.adr"], .u64(0x001f_0000))
    XCTAssertTrue(
      MatchDictionary(forms: [("acpi.cid", .scalar(.string("PNP0A03")))], score: 100)!.matches(
        projection.properties))
  }

  func testAcpiCompanionEvidenceMayProjectOntoThePciFunctionItDescribes() {
    let requester: UInt16 = 3 << 3 | 1
    let projection = projectHardwareNode(
      hardware(location: .pci(segment: 0, requester: requester)),
      firmwareEvidence: .acpi(
        hardwareID: Array("ACPI0001".utf8), compatibleIDs: [], uniqueID: nil,
        address: 0x0003_0001))

    XCTAssertEqual(projection.properties["pci.function"], .u64(1))
    XCTAssertEqual(projection.properties["acpi.hid"], .string("ACPI0001"))
    XCTAssertEqual(projection.properties["acpi.adr"], .u64(0x0003_0001))
  }

  func testDeviceTreeEvidenceProjectsCompatibleListAndCanonicalPath() {
    let projection = projectHardwareNode(
      hardware(location: .firmware(0x900)),
      firmwareEvidence: .deviceTree(
        path: Array("/soc/serial@9000000".utf8),
        compatibleIDs: [Array("arm,pl011".utf8), Array("arm,primecell".utf8)]))

    XCTAssertEqual(projection.properties["dt.path"], .string("/soc/serial@9000000"))
    XCTAssertEqual(
      projection.properties["dt.compatible"],
      .array([.string("arm,pl011"), .string("arm,primecell")]))
    XCTAssertTrue(
      MatchDictionary(
        forms: [("dt.compatible", .scalar(.string("arm,primecell")))], score: 100)!.matches(
          projection.properties))
  }

  func testMalformedUtf8FirmwareEvidenceIsNotPublished() {
    let projection = projectHardwareNode(
      hardware(location: .firmware(41)),
      firmwareEvidence: .deviceTree(
        path: Array("/soc/serial@9000000".utf8),
        compatibleIDs: [[0xff, 0xfe, 0x00]]))

    XCTAssertNil(projection.properties["dt.path"])
    XCTAssertNil(projection.properties["dt.compatible"])
  }
}
