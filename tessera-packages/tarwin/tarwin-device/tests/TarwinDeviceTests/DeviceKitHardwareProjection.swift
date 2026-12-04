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
}
