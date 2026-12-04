import TarwinDeviceKit

// USB Device Firmware Upgrade 1.1 (USB-IF, 2004): an interface of the
// application specific class (0xFE), subclass 1. While the device runs its
// firmware the interface has protocol 1 and no endpoints, and only says
// that the device can be upgraded; asked to detach and then reset, the
// device comes back with one interface of protocol 2, whose settings are
// the memories it takes images for. The DFU functional descriptor follows
// the interface descriptor in both.

/// What a configuration descriptor says about one DFU interface.
public struct UsbDfuFunction: Equatable, Sendable {
  public enum Mode: Equatable, Sendable { case runtime, upgrade }

  public let interface: UInt8
  public let mode: Mode
  /// The interface's settings, in the descriptor's order: in upgrade mode
  /// each is a memory of the device.
  public let settings: [UInt8]
  /// bitCanDnload, bitCanUpload.
  public let canDownload: Bool
  public let canUpload: Bool
  /// bitManifestationTolerant: the device answers again after it has made
  /// an image its own, without a reset.
  public let manifestationTolerant: Bool
  /// bitWillDetach: the device leaves and returns by itself when told to
  /// detach, and the host must not reset it.
  public let willDetach: Bool
  /// wDetachTimeOut: how long, in milliseconds, the device waits for its
  /// reset after it was told to detach.
  public let detachTimeoutMilliseconds: UInt16
  /// wTransferSize: the most bytes the device takes in one control write.
  public let transferBytes: Int
  /// bcdDFUVersion; 0x0100 for the older descriptor that has none.
  public let version: UInt16

  public static let interfaceClass: UInt8 = 0xfe
  public static let interfaceSubclass: UInt8 = 1
  static let functionalDescriptor: UInt8 = 0x21

  /// The interfaces a session for this function has to hold.
  public var interfaces: Set<UInt8> { [interface] }

  /// The function on interface `interface`. `descriptors` are the
  /// configuration's bytes as the device sent them. Nil when the interface
  /// is no DFU interface or has no usable functional descriptor.
  public init?(
    configuration: UsbConfigurationDescription, descriptors: [UInt8], interface: UInt8
  ) {
    let own = configuration.interfaces.filter { $0.number == interface }
    guard let first = own.first,
      own.allSatisfy({
        $0.interfaceClass == Self.interfaceClass && $0.interfaceSubclass == Self.interfaceSubclass
      })
    else { return nil }
    switch first.interfaceProtocol {
    case 1: mode = .runtime
    case 2: mode = .upgrade
    default: return nil
    }
    guard let functional = Self.functional(in: descriptors, interface: interface) else {
      return nil
    }
    let attributes = functional[2]
    let transfer = Int(functional[5]) | Int(functional[6]) << 8
    guard transfer > 0 else { return nil }
    self.interface = interface
    settings = own.map(\.alternateSetting)
    canDownload = attributes & 1 != 0
    canUpload = attributes & 2 != 0
    manifestationTolerant = attributes & 4 != 0
    willDetach = attributes & 8 != 0
    detachTimeoutMilliseconds = UInt16(functional[3]) | UInt16(functional[4]) << 8
    transferBytes = transfer
    version = functional.count >= 9 ? UInt16(functional[7]) | UInt16(functional[8]) << 8 : 0x0100
  }

  /// The DFU functional descriptor that stands among the descriptors of
  /// `interface`: devices put it after one setting, usually the last, and
  /// it speaks for all of them.
  private static func functional(in bytes: [UInt8], interface: UInt8) -> [UInt8]? {
    var at = 0
    var current: UInt8?
    while at + 2 <= bytes.count {
      let length = Int(bytes[at])
      guard length >= 2, at + length <= bytes.count else { return nil }
      let kind = bytes[at + 1]
      if kind == 4, length >= 9 {
        current = bytes[at + 2]
      } else if kind == functionalDescriptor, current == interface, length >= 7 {
        return Array(bytes[at..<at + length])
      }
      at += length
    }
    return nil
  }

  /// Every DFU interface of a configuration, by interface number.
  public static func functions(configuration: UsbConfigurationDescription, descriptors: [UInt8])
    -> [UsbDfuFunction]
  {
    var seen: Set<UInt8> = []
    var found: [UsbDfuFunction] = []
    for interface in configuration.interfaces {
      guard seen.insert(interface.number).inserted,
        let function = UsbDfuFunction(
          configuration: configuration, descriptors: descriptors, interface: interface.number)
      else { continue }
      found.append(function)
    }
    return found
  }
}

/// The answer to DFU_GETSTATUS (DFU 1.1 section 6.1.2).
public struct UsbDfuStatus: Equatable, Sendable {
  /// bStatus: zero is OK.
  public let status: UInt8
  /// bwPollTimeout: how long the host waits before it asks again.
  public let pollMilliseconds: UInt32
  public let state: UsbDfuState?

  public init?(_ bytes: [UInt8]) {
    guard bytes.count >= 6 else { return nil }
    status = bytes[0]
    pollMilliseconds = UInt32(bytes[1]) | UInt32(bytes[2]) << 8 | UInt32(bytes[3]) << 16
    state = UsbDfuState(rawValue: bytes[4])
  }
}

/// bState (DFU 1.1 section 6.1.2).
public enum UsbDfuState: UInt8, Equatable, Sendable {
  case appIdle = 0, appDetach, idle, downloadSync, downloadBusy, downloadIdle, manifestSync
  case manifest, manifestWaitReset, uploadIdle, error
}
