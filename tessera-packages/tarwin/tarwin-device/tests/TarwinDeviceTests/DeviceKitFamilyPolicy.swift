import TarwinDeviceKit
import XCTest

final class DeviceKitFamilyPolicyTests: XCTestCase {
  func testInteractiveFamilies() {
    for family in ["Display", "Input", "Audio"] {
      XCTAssertEqual(FamilyPolicy.ceiling(family: family), .userInteractive, family)
    }
  }

  func testInitiatedFamilies() {
    for family in ["Block", "NetworkInterface", "Wifi", "Cellular", "Gpu", "Camera", "Sensors"] {
      XCTAssertEqual(FamilyPolicy.ceiling(family: family), .userInitiated, family)
    }
  }

  func testUtilityFamiliesAndUnknownNames() {
    for family in ["Battery", "Bluetooth", "Serial", "I2C", "Printer", "NoSuchFamily"] {
      XCTAssertEqual(FamilyPolicy.ceiling(family: family), .utility, family)
    }
  }

  func testMultiFamilyDriverGetsHighestCeiling() {
    XCTAssertEqual(FamilyPolicy.ceiling(families: []), .utility)
    XCTAssertEqual(FamilyPolicy.ceiling(families: ["Serial"]), .utility)
    XCTAssertEqual(FamilyPolicy.ceiling(families: ["Serial", "Block"]), .userInitiated)
    XCTAssertEqual(FamilyPolicy.ceiling(families: ["Block", "Display"]), .userInteractive)
  }

  func testDeadlineClassIsAudioAndDisplayOnly() {
    XCTAssertTrue(FamilyPolicy.mayUseDeadlineClass(families: ["Audio"]))
    XCTAssertTrue(FamilyPolicy.mayUseDeadlineClass(families: ["Display"]))
    XCTAssertTrue(FamilyPolicy.mayUseDeadlineClass(families: ["Block", "Audio"]))
    XCTAssertFalse(FamilyPolicy.mayUseDeadlineClass(families: ["Input"]))
    XCTAssertFalse(FamilyPolicy.mayUseDeadlineClass(families: ["Gpu"]))
    XCTAssertFalse(FamilyPolicy.mayUseDeadlineClass(families: []))
  }
}
