// Platform nodes (DeviceKit.md section 10.4): devices the firmware describes
// and no bus can discover. Each becomes a node with `dt.*` or `acpi.*`
// properties, and carries the resources its description names so the slot
// that is later granted can be checked against them.

import TarwinDeviceKit

/// How a firmware interrupt is signalled.
public enum PlatformInterruptTrigger: Equatable, Sendable {
  case edge, level
}

/// A resource the firmware assigns to a platform device.
public enum PlatformResource: Equatable, Sendable {
  /// A register block in physical address space.
  case memory(base: UInt64, length: UInt64)
  /// A block of x86 I/O ports.
  case ports(base: UInt16, length: UInt16)
  /// An interrupt named by its ACPI global system interrupt (or legacy IRQ)
  /// number.
  case interrupt(number: UInt32, trigger: PlatformInterruptTrigger, activeLow: Bool, shared: Bool)
  /// A device-tree interrupt specifier, kept as the raw cells its interrupt
  /// controller's binding defines; `parent` is the controller's phandle.
  case interruptCells(parent: UInt32, cells: [UInt32])
  /// The device's place on an I2C bus: the firmware path of the controller
  /// (an ACPI namespace path or a device-tree path), the address the device
  /// answers at, and the fastest clock it accepts.
  case i2c(controller: String, address: UInt16, tenBit: Bool, hertz: UInt32)
  /// An interrupt that arrives as a pin of a GPIO controller (ACPI `GpioInt`);
  /// `controller` is the controller's namespace path.
  case gpioInterrupt(
    controller: String, pin: UInt16, trigger: PlatformInterruptTrigger, activeLow: Bool,
    shared: Bool)
}

/// Which firmware description a node came from.
public enum PlatformSource: Equatable, Sendable {
  case deviceTree, acpi
}

public struct PlatformNode: Equatable, Sendable {
  public let source: PlatformSource
  /// The node as it is published to the DeviceKit manager.
  public let description: NodeDescriptionInput
  /// The firmware path of the nearest described ancestor that is itself a
  /// platform node, or nil directly under the platform root.
  public let parentPath: String?
  /// The firmware path: a device-tree path or an ACPI namespace path.
  public let path: String
  public let resources: [PlatformResource]
  /// The identities this device answers to, most specific first: every
  /// `compatible` string, or `_HID` followed by each `_CID`.
  public let identities: [String]
  /// For a HID over I2C device (`PNP0C50`, `hid-over-i2c`): the register its
  /// HID descriptor is read from, which only firmware knows (function 1 of
  /// the device's `_DSM`, or `hid-descr-addr`). Nil for any other device,
  /// and for one whose firmware does not say.
  public var hidDescriptorRegister: UInt16? = nil

  /// The property sets a match dictionary is tried against, most specific
  /// first. A node's `dt.compatible` (or `acpi.cid`) is a list, and a match
  /// form compares one value, so each identity gets its own view in which
  /// the list is that single string (decision PD-012).
  public var matchViews: [[String: PropertyValue]] {
    var views: [[String: PropertyValue]] = []
    for (index, identity) in identities.enumerated() {
      var view = description.properties
      switch source {
      case .deviceTree:
        view["dt.compatible"] = .string(identity)
      case .acpi:
        // The hardware ID is the device itself; each compatible ID is a
        // fallback and matches only in its own, later view.
        view["acpi.cid"] = index > 0 ? .string(identity) : nil
      }
      views.append(view)
    }
    return views.isEmpty ? [description.properties] : views
  }

  /// How specifically `dictionary` matches this node: 0 for the most
  /// specific identity, larger for fallbacks, nil when it does not match.
  public func matchRank(_ dictionary: MatchDictionary) -> Int? {
    matchViews.firstIndex { dictionary.matches($0) }
  }
}

/// Bounds on what one firmware description may make this driver hold.
public enum PlatformLimits {
  public static let nodes = 4096
  public static let identities = 32
  public static let resources = 128
  public static let depth = 64
  public static let pathBytes = 512
  public static let stringBytes = 256
}

/// The identities of a HID over I2C device, in ACPI and in a device tree.
public enum PlatformHIDOverI2C {
  public static let acpiIdentities = ["PNP0C50", "ACPI0C50"]
  public static let deviceTreeCompatible = "hid-over-i2c"
  /// The `_DSM` interface (3CDFF6F7-4267-4555-AD05-B30A3D8938DE) whose
  /// function 1 answers the HID descriptor's register.
  static let methodInterface: [UInt8] = [
    0xf7, 0xf6, 0xdf, 0x3c, 0x67, 0x42, 0x55, 0x45, 0xad, 0x05, 0xb3, 0x0a, 0x3d, 0x89, 0x38, 0xde,
  ]
}

/// Text from firmware, kept only when it is printable ASCII of sane length.
func firmwareText(_ bytes: some Sequence<UInt8>) -> String? {
  var out = [UInt8]()
  for byte in bytes {
    guard byte >= 0x20, byte < 0x7f, out.count < PlatformLimits.stringBytes else { return nil }
    out.append(byte)
  }
  return out.isEmpty ? nil : String(decoding: out, as: UTF8.self)
}
