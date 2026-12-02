@testable import TarwinDeviceKit
import XCTest

final class DriverAPICatalogTests: XCTestCase {
  private let first = DriverAPIVersion(year: 26, month: 11)!

  func testInitialCatalogHasTheSpecFamiliesExactlyOnce() {
    XCTAssertTrue(DriverAPICatalog.wellFormed)
    let catalog = DriverAPICatalog.families(in: first)
    XCTAssertEqual(catalog.count, 47)
    for family in [
      "UsbHost", "UsbDevice", "I2C", "I3C", "SPI", "UART", "GPIO", "SDIO",
      "Block", "NetworkInterface", "Wifi", "Cellular", "Gpu", "Display", "Backlight",
      "Npu", "VideoEngine", "Camera", "CameraSensor", "ImageSignalProcessor",
      "Audio", "Input", "Sensors", "Haptics", "Battery", "Charger", "UsbTypeC",
      "WirelessCharging", "Thermal", "Clock", "Regulator", "Reset", "PinControl",
      "PowerDomain", "Interconnect", "Mailbox", "RealTimeClock", "Biometric", "SmartCard",
      "Bluetooth", "Nfc", "Gnss", "Uwb", "Serial", "Virtio", "FirmwareUpdate", "Printer",
    ] {
      XCTAssertTrue(catalog.contains(family), family)
    }
    XCTAssertFalse(catalog.contains("Pci"))
    XCTAssertFalse(catalog.contains("NoSuchFamily"))
  }

  func testVersionsBeforeFirstDriverAPIAreUnrepresentableAndCatalogIsInheritedLater() {
    XCTAssertNil(DriverAPIVersion(year: 26, month: 10))
    XCTAssertNil(DriverAPIVersion(year: 26, month: 1))
    XCTAssertTrue(
      DriverAPICatalog.contains("Block", in: DriverAPIVersion(year: 27, month: 1)!))
  }

  func testPackageValidationRejectsUnknownAndEmptyFamilies() {
    let validMatch = MatchDictionary(forms: [("pci.vendor", .scalar(.u64(1)))], score: 100)!
    func entry(offers: [String], uses: [String]) -> DriverManifestEntry {
      DriverManifestEntry(
        name: "Driver", executable: "Driver.Main", matchDictionaries: [validMatch],
        familiesOffered: offers, familiesUsed: uses,
        power: DriverPowerCapabilities(runtimeIdleMilliseconds: 10))
    }
    func manifest(_ driver: DriverManifestEntry) -> DriverPackageManifest {
      DriverPackageManifest(
        isDriverKind: true, modulesAreDriverProfile: true,
        hasSourceReproducibilityRecord: true, deviceKit: first,
        license: "GPL-3.0-or-later", drivers: [driver])
    }
    XCTAssertEqual(
      validateDriverPackage(manifest(entry(offers: ["NoSuchFamily"], uses: []))),
      [.unknownOfferedFamily])
    XCTAssertEqual(
      validateDriverPackage(manifest(entry(offers: [], uses: ["NoSuchFamily"]))),
      [.unknownUsedFamily])
    XCTAssertEqual(
      validateDriverPackage(manifest(entry(offers: [""], uses: [""]))),
      [.emptyOfferedFamily, .emptyUsedFamily])
    XCTAssertEqual(validateDriverPackage(manifest(entry(offers: ["Block"], uses: ["I2C"]))), [])
    XCTAssertEqual(
      validateDriverPackage(manifest(entry(offers: ["Input"], uses: ["Audio"]))),
      [.familyNotDriverUsable])
  }
}
