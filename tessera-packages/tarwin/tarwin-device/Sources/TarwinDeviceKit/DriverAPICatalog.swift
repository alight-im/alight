// The closed family catalog of a Driver API version (DeviceKit.md sections
// 10 through 15 and 19.3). Pure decision data: family protocols themselves
// are versioned RIDL interfaces owned by their families. Packaging and
// registration use this catalog fail-closed; a family absent from the target
// version cannot be offered or consumed.

/// One family introduction record. `introduced` is the first Driver API
/// version whose catalog contains `name`. Keeping introduction explicit is
/// what lets the twelve-month compatibility window serve older catalogs
/// without changing the spelling or semantics of an existing family.
public struct DriverAPIFamilyIntroduction: Equatable, Sendable {
  public let name: String
  public let introduced: DriverAPIVersion

  public init?(name: String, introduced: DriverAPIVersion) {
    guard !name.isEmpty else { return nil }
    self.name = name
    self.introduced = introduced
  }
}

public enum DriverAPICatalog {
  public static let firstVersion = DriverAPIVersion(year: 26, month: 11)!

  /// The 26.11 catalog. Every spelling is exactly the family name used by
  /// DeviceKit.md. `Camera` is retained as the service-facing family named by
  /// section 18.4, while `CameraSensor` and `ImageSignalProcessor` are the
  /// distinct hardware-driver families named by section 12.5.
  private static let introductions: [DriverAPIFamilyIntroduction] = [
    "UsbHost", "UsbDevice",
    "I2C", "I3C", "SPI", "UART", "GPIO", "SDIO",
    "Block", "NetworkInterface", "Wifi", "Cellular",
    "Gpu", "Display", "Backlight", "Npu", "VideoEngine",
    "Camera", "CameraSensor", "ImageSignalProcessor",
    "Audio", "Input", "Sensors", "Haptics",
    "Battery", "Charger", "UsbTypeC", "WirelessCharging", "Thermal",
    "Clock", "Regulator", "Reset", "PinControl", "PowerDomain", "Interconnect",
    "Mailbox", "RealTimeClock",
    "Biometric", "SmartCard",
    "Bluetooth", "Nfc", "Gnss", "Uwb", "Serial", "Virtio", "FirmwareUpdate", "Printer",
  ].map { DriverAPIFamilyIntroduction(name: $0, introduced: firstVersion)! }

  /// All families whose introduction version is not after `version`.
  /// Versions before 26.11 have no Driver API catalog at all; later versions
  /// inherit every earlier family because section 19.3 forbids removing or
  /// changing an existing operation's semantics for older targets.
  public static func families(in version: DriverAPIVersion) -> Set<String> {
    Set(
      introductions.lazy.filter { $0.introduced <= version }.map(\.name)
    )
  }

  public static func contains(_ family: String, in version: DriverAPIVersion) -> Bool {
    families(in: version).contains(family)
  }

  /// Internal consistency evidence used by tests and by composition when the
  /// catalog is revised: no duplicate, empty or pre-release introduction may
  /// enter the table.
  public static var wellFormed: Bool {
    var seen = Set<String>()
    return introductions.allSatisfy {
      !$0.name.isEmpty && $0.introduced >= firstVersion && seen.insert($0.name).inserted
    }
  }
}
