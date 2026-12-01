import TarwinDeviceKit
import XCTest

final class RegistryVisibilityTests: XCTestCase {
  private func node(families: [String]) -> NodeInfo {
    NodeInfo(
      id: 7, stableID: StableNodeID(high: 0, low: 7), name: "usb", provider: 0,
      families: families,
      properties: [
        "usb.vendor": .u64(0x1234), "usb.product": .u64(0xabcd),
        "usb.serial": .string("secret"), "pci.vendor": .u64(1),
      ],
      state: .running, powerState: .on, driver: nil)
  }

  func testSystemRoleSeesCompleteNode() {
    let n = node(families: ["UsbDevice"])
    XCTAssertEqual(RegistryVisibility.project(node: n, for: .system), n)
  }

  func testApplicationSeesOnlyVisibleFamiliesAndPublishedProperties() {
    let n = node(families: ["UsbDevice", "Block"])
    let grant = DeviceAccessGrant(vendor: 0x1234, product: 0xabcd)
    let projected = RegistryVisibility.project(
      node: n,
      for: .familyClient(.application(grants: [grant], userConsent: true)),
      publishesApplicationProperty: { family, key in
        family == "UsbDevice" && (key == "usb.vendor" || key == "usb.product")
      })
    XCTAssertEqual(projected?.families, ["UsbDevice"])
    XCTAssertEqual(
      projected?.properties,
      ["usb.vendor": .u64(0x1234), "usb.product": .u64(0xabcd)])
    // Identity, lifecycle and binding fields are not property data and stay
    // part of the section 5.1 node snapshot.
    XCTAssertEqual(projected?.id, 7)
    XCTAssertEqual(projected?.state, .running)
  }

  func testFamilyClientWithoutAuthoritySeesNoNode() {
    let n = node(families: ["UsbDevice"])
    XCTAssertNil(
      RegistryVisibility.project(
        node: n,
        for: .familyClient(
          .application(
            grants: [DeviceAccessGrant(vendor: 0x1234, product: 0xabcd)], userConsent: false))))
    XCTAssertNil(
      RegistryVisibility.project(
        node: n, for: .familyClient(.systemService(.power))))
  }

  func testNonApplicationFamilyClientSeesUnfilteredNodeWhenAuthorized() {
    let n = node(families: ["Battery"])
    XCTAssertEqual(
      RegistryVisibility.project(node: n, for: .familyClient(.systemService(.power))), n)
  }

  func testBatchProjectionKeepsNodeOrderAndDropsInvisibleNodes() {
    let first = node(families: ["Battery"])
    let second = node(families: ["Gpu"])
    let projected = RegistryVisibility.project(
      nodes: [first, second], for: .familyClient(.systemService(.power)))
    XCTAssertEqual(projected.map(\.id), [7])
  }

  func testApplicationQueryMatchesOnlyProjectedProperties() {
    let n = node(families: ["UsbDevice"])
    let viewer = RegistryViewer.familyClient(
      .application(
        grants: [DeviceAccessGrant(vendor: 0x1234, product: 0xabcd)], userConsent: true))
    let policy: (String, String) -> Bool = { family, key in
      family == "UsbDevice" && key == "usb.vendor"
    }
    XCTAssertEqual(
      RegistryVisibility.find(
        in: [n], query: RegistryQuery(properties: [("usb.vendor", .u64(0x1234))]),
        viewer: viewer, publishesApplicationProperty: policy).count, 1)
    // `usb.serial` exists in the store but was not published to the
    // application, so a query for it must not become an existence oracle.
    XCTAssertEqual(
      RegistryVisibility.find(
        in: [n], query: RegistryQuery(properties: [("usb.serial", .string("secret"))]),
        viewer: viewer, publishesApplicationProperty: policy).count, 0)
  }
}
