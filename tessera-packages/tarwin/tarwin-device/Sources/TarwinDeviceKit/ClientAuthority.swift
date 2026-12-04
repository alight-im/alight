// Client authority for family endpoints (DeviceKit.md section 18.4). Pure
// decision logic: process credentials, entitlements, user consent and the
// authenticated identity of system services are inputs supplied by the
// manager shell. Unknown families and unclassified principals fail closed.

/// Diagnostic codes of DeviceKit.md section 21. The logging composition owns
/// their message strings and binary encoding; manager decision logic emits
/// only the typed code and subject.
public enum DeviceKitDiagnosticCode: UInt16, Equatable, Sendable {
  case noDriverMatches = 1
  case driverDeclined = 2
  case driverStartFailed = 3
  case driverRestarted = 10
  case restartBudgetExhausted = 11
  case driverAPIOutsideWindow = 20
  case updateBlockedByDriverAPI = 21
  case firmwareMissingOrHashMismatch = 30
  case clientRefusedNotAuthorized = 40
  case deviceRemovedWithOutstandingRequests = 50
  case pcieTunnelAwaitingUserApproval = 60
}

/// The one system service a family names. Using a typed identity keeps the
/// manager's authorization decision independent of presentation strings;
/// process authentication maps a peer credential to exactly one of these.
public enum SystemServiceIdentity: Equatable, Sendable {
  case mosaicDisplay
  case audio
  case sensor
  case camera
  case bluetooth
  case wireless
  case telephony
  case power
  case security
  case location
  case nfc
  case ranging
  case haptics
  case update
  case print
}

/// An application device-access grant for one vendor/product pair. The
/// entitlement database and consent prompt own persistent representation;
/// this is only the exact comparison input at connection time.
public struct DeviceAccessGrant: Equatable, Hashable, Sendable {
  public let vendor: UInt64
  public let product: UInt64

  public init(vendor: UInt64, product: UInt64) {
    self.vendor = vendor
    self.product = product
  }
}

/// The authenticated principal asking the manager for a family endpoint.
public enum FamilyClientPrincipal: Equatable, Sendable {
  /// The kernel's block layer or network stack.
  case kernel
  /// A system service whose process identity has already been authenticated.
  case systemService(SystemServiceIdentity)
  /// A process connecting through KMetal. KMetal's own entitlement check is a
  /// required input, not an optional manager policy (section 18.4).
  case kmetal(entitlementSatisfied: Bool)
  /// Another driver using a bus or platform family. The manager knows whether
  /// the driver's manifest declared that family in `uses` and the launch-time
  /// endpoint grant covered it.
  case driver(declaredUse: Bool)
  /// An application with device-access grants and the user-consent fact for
  /// this device pair. Both are evaluated on every connection, not cached as
  /// manager authority.
  case application(grants: Set<DeviceAccessGrant>, userConsent: Bool)
}

enum FamilyConnectionRule: Equatable {
  case kernelOnly
  case systemService(SystemServiceIdentity)
  case kmetal
  case driverOnly
  case applicationDeviceAccess
  case driverOrApplicationDeviceAccess
}

public enum FamilyConnectionVerdict: Equatable, Sendable {
  case allow
  case refuse(DeviceKitDiagnosticCode)
}

public enum FamilyAuthority {
  /// The fixed authority rule of section 18.4, extended to bus and platform
  /// families by their own sections: their consumers are drivers that declared
  /// the family in `uses` (sections 8.1, 10.2, 10.3 and 14.3). A family absent
  /// from this table has no authorized client in this Driver API version.
  static func rule(for family: String) -> FamilyConnectionRule? {
    switch family {
    case "Block", "NetworkInterface":
      return .kernelOnly

    case "Display", "Input", "Backlight":
      return .systemService(.mosaicDisplay)
    case "Audio": return .systemService(.audio)
    case "Sensors": return .systemService(.sensor)
    case "Camera", "CameraSensor", "ImageSignalProcessor": return .systemService(.camera)
    case "Bluetooth": return .systemService(.bluetooth)
    case "Wifi": return .systemService(.wireless)
    case "Cellular": return .systemService(.telephony)
    case "Battery", "Charger", "UsbTypeC", "WirelessCharging", "Thermal":
      return .systemService(.power)
    case "Biometric", "SmartCard": return .systemService(.security)
    case "Gnss": return .systemService(.location)
    case "Nfc": return .systemService(.nfc)
    case "Uwb": return .systemService(.ranging)
    case "Haptics": return .systemService(.haptics)
    case "FirmwareUpdate": return .systemService(.update)
    case "Printer": return .systemService(.print)

    case "Gpu", "Npu", "VideoEngine":
      return .kmetal

    case "I2C", "I3C", "SPI", "UART", "GPIO", "SDIO",
      "Clock", "Regulator", "Reset", "PinControl", "PowerDomain", "Interconnect",
      "Mailbox", "RealTimeClock":
      return .driverOnly

    case "UsbDevice":
      return .driverOrApplicationDeviceAccess
    case "Serial":
      return .applicationDeviceAccess

    default:
      return nil
    }
  }

  /// Whether any driver may consume this family through `DriverContext.connect`.
  /// Bus/platform families are driver-only, while `UsbDevice` is both a driver
  /// family and an application device-access family. System-service, KMetal,
  /// kernel-only and unknown families are never driver-consumable authority,
  /// even if a malicious or malformed manifest names them in `uses`.
  public static func admitsDriverUse(_ family: String) -> Bool {
    guard let rule = rule(for: family) else { return false }
    switch rule {
    case .driverOnly, .driverOrApplicationDeviceAccess:
      return true
    case .kernelOnly, .systemService, .kmetal, .applicationDeviceAccess:
      return false
    }
  }

  /// Evaluate one connection against the authenticated principal and the node
  /// it would reach. Refusals always carry DK-0040; there is no silent or
  /// family-specific fallback authority.
  public static func evaluate(
    family: String, node: NodeInfo, principal: FamilyClientPrincipal
  ) -> FamilyConnectionVerdict {
    guard let rule = rule(for: family) else { return .refuse(.clientRefusedNotAuthorized) }
    let allowed: Bool
    switch (rule, principal) {
    case (.kernelOnly, .kernel):
      allowed = true

    case (.systemService(let required), .systemService(let actual)):
      allowed = required == actual

    case (.kmetal, .kmetal(let entitlementSatisfied)):
      allowed = entitlementSatisfied

    case (.driverOnly, .driver(let declaredUse)):
      allowed = declaredUse

    case (.applicationDeviceAccess, .application(let grants, let consent)),
      (.driverOrApplicationDeviceAccess, .application(let grants, let consent)):
      allowed = consent && matchesDeviceAccess(grants: grants, properties: node.properties)

    case (.driverOrApplicationDeviceAccess, .driver(let declaredUse)):
      allowed = declaredUse

    default:
      allowed = false
    }
    return allowed ? .allow : .refuse(.clientRefusedNotAuthorized)
  }

  /// A vendor/product entitlement matches the node's USB identity. These are
  /// the properties named by Appendix A.3 for USB device and interface nodes;
  /// no bus-specific fallback invents a different identity.
  static func matchesDeviceAccess(
    grants: Set<DeviceAccessGrant>, properties: [String: PropertyValue]
  ) -> Bool {
    guard let vendor = properties["usb.vendor"]?.numeric,
      let product = properties["usb.product"]?.numeric
    else { return false }
    return grants.contains(DeviceAccessGrant(vendor: vendor, product: product))
  }
}
