// Platform nodes (DeviceKit.md section 10.4): devices the firmware describes
// and no bus can discover. Each becomes a node with `dt.*` or `acpi.*`
// properties, and carries the resources its description names so the slot
// that is later granted can be checked against them.

import TarwinDeviceKit

/// How a firmware interrupt is signalled.
public enum PlatformInterruptTrigger: Equatable, Sendable {
  case edge, level
}

public enum PlatformSpiWireMode: UInt8, Equatable, Sendable {
  case fourWire = 0
  case threeWire = 1
}

public enum PlatformSpiDevicePolarity: UInt8, Equatable, Sendable {
  case activeLow = 0
  case activeHigh = 1
}

public enum PlatformSpiClockPhase: UInt8, Equatable, Sendable {
  case first = 0
  case second = 1
}

public enum PlatformSpiClockPolarity: UInt8, Equatable, Sendable {
  case startsLow = 0
  case startsHigh = 1
}

public enum PlatformUartEndianness: UInt8, Equatable, Sendable {
  case little = 0
  case big = 1
}

public enum PlatformUartDataBits: UInt8, Equatable, Sendable {
  case five = 0
  case six = 1
  case seven = 2
  case eight = 3
  case nine = 4
}

public enum PlatformUartStopBits: UInt8, Equatable, Sendable {
  case none = 0
  case one = 1
  case oneAndOneHalf = 2
  case two = 3
}

public enum PlatformUartFlowControl: UInt8, Equatable, Sendable {
  case none = 0
  case hardware = 1
  case xonXoff = 2
}

public enum PlatformUartParity: UInt8, Equatable, Sendable {
  case none = 0
  case even = 1
  case odd = 2
  case mark = 3
  case space = 4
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
  /// The device's place on a SPI bus: the firmware path of the controller,
  /// the chip select it answers on, and the wire mode, signaling and fastest
  /// clock firmware describes.
  case spi(
    controller: String, chipSelect: UInt16, wireMode: PlatformSpiWireMode,
    devicePolarity: PlatformSpiDevicePolarity, dataBits: UInt8,
    clockPhase: PlatformSpiClockPhase, clockPolarity: PlatformSpiClockPolarity,
    hertz: UInt32)
  /// The device's place behind a UART controller: the controller's firmware
  /// path and the line settings firmware says the device expects.
  case uart(
    controller: String, endianness: PlatformUartEndianness, dataBits: PlatformUartDataBits,
    stopBits: PlatformUartStopBits, flowControl: PlatformUartFlowControl,
    parity: PlatformUartParity, linesEnabled: UInt8, receiveFIFOBytes: UInt16,
    transmitFIFOBytes: UInt16, baudRate: UInt32)
  /// An interrupt that arrives as a pin of a GPIO controller (ACPI `GpioInt`);
  /// `controller` is the controller's namespace path.
  case gpioInterrupt(
    controller: String, pin: UInt16, trigger: PlatformInterruptTrigger, activeLow: Bool,
    shared: Bool)
  /// A general-purpose pin of a GPIO controller assigned to the device
  /// (ACPI `GpioIo`). `input` and `output` are the descriptor's exact
  /// direction restriction; a pin firmware restricts one way may not be
  /// used the other.
  case gpioLine(controller: String, pin: UInt16, input: Bool, output: Bool)
}

/// Which firmware description a node came from.
public enum PlatformSource: Equatable, Sendable {
  case deviceTree, acpi
}

/// One device-tree `gpio-ranges` entry on a GPIO controller. The range maps
/// GPIO controller lines `gpioOffset` upward onto pin-controller pins
/// `pinOffset` upward in the pin controller's own numbering. Both ends use
/// firmware's exact numbers: a GPIO line is not itself package-pin evidence.
///
/// A nil `groupName` is a numerical range. A non-nil name is the standard
/// named-pin-group form; its pins are implementation-defined and have to be
/// resolved by the pin controller before ownership can be exact.
public struct PlatformGpioRange: Equatable, Sendable {
  /// The phandle of the pin-controller node the entry names.
  public let pinControllerHandle: UInt32
  /// The firmware path of that pin-controller node.
  public let pinControllerPath: String
  /// First GPIO controller line in the range.
  public let gpioOffset: UInt32
  /// First pin-controller pin in a numerical range. Zero for a named group,
  /// as the binding requires.
  public let pinOffset: UInt32
  /// Number of lines and pins in a numerical range. Zero for a named group,
  /// whose implementation-defined pin list decides the extent.
  public let count: UInt32
  /// The pin-group name of the named form, nil for a numerical range.
  public let groupName: String?

  public init(
    pinControllerHandle: UInt32, pinControllerPath: String, gpioOffset: UInt32,
    pinOffset: UInt32, count: UInt32, groupName: String? = nil
  ) {
    self.pinControllerHandle = pinControllerHandle
    self.pinControllerPath = pinControllerPath
    self.gpioOffset = gpioOffset
    self.pinOffset = pinOffset
    self.count = count
    self.groupName = groupName
  }
}

/// One pin-control state node firmware points at (`pinctrl-0` and the
/// others). `handle` is the phandle the `PinControl` family resolves to a
/// state number on its controller; `path` is where the state is described.
public struct PlatformPinControlState: Equatable, Sendable {
  public let handle: UInt32
  public let path: String
  public init(handle: UInt32, path: String) {
    self.handle = handle
    self.path = path
  }
}

/// A power-plane or line dependency firmware names for a device. The
/// controller is always named by its firmware path; the cells are exactly
/// those firmware put after its phandle, because each controller binding
/// decides what they mean. The manager resolves them through the platform
/// service on that controller (DeviceKit.md sections 9.2 and 14.3).
public enum PlatformDependency: Equatable, Sendable {
  /// `clocks`; `name` is the entry of `clock-names` at the same position.
  case clock(controller: String, cells: [UInt32], name: String?)
  /// A `<supply>-supply` phandle. `supply` is the property's prefix.
  case regulator(supply: String, node: String, handle: UInt32)
  /// `resets`; `name` is the entry of `reset-names` at the same position.
  case reset(controller: String, cells: [UInt32], name: String?)
  /// `power-domains`.
  case powerDomain(controller: String, cells: [UInt32])
  /// `interconnects`; `name` is the entry of `interconnect-names` at the
  /// same position.
  case interconnect(controller: String, cells: [UInt32], name: String?)
  /// A GPIO line (`gpios` or a `<purpose>-gpios` property). The cells carry
  /// the controller's pin number and flags as its binding defines them.
  case gpio(controller: String, cells: [UInt32], name: String?)
  /// One `pinctrl-N` property: every state it lists, in firmware order.
  case pinControl(position: UInt32, name: String?, states: [PlatformPinControlState])

  private static func hexadecimal(_ value: UInt64, width: Int) -> String {
    let digits = Array("0123456789abcdef".utf8)
    var out: [UInt8] = []
    for shift in stride(from: (width - 1) * 4, through: 0, by: -4) {
      out.append(digits[Int((value >> UInt64(shift)) & 0xf)])
    }
    return String(decoding: out, as: UTF8.self)
  }
  private static func hexadecimal(_ word: UInt32) -> String {
    hexadecimal(UInt64(word), width: 8)
  }
  private static func encoded(_ text: String) -> String {
    text.utf8.map { hexadecimal(UInt64($0), width: 2) }.joined()
  }
  private static func encoded(_ cells: [UInt32]) -> String {
    cells.map { hexadecimal($0) }.joined(separator: "-")
  }

  /// The exact opaque name a driver passes to `PowerControl` for this
  /// resource. The controller path (and, for a supply, the regulator path
  /// and phandle) is hex-encoded UTF-8 and the cells are
  /// fixed-width hexadecimal joined by `-`, so differently spelled names
  /// never mean the same resource. A supply's prefix is not part of the
  /// spelling: it names the consumer's use of the regulator, not the
  /// regulator. Nil for dependencies
  /// `PowerControl` has no operation for (DeviceKit.md section 9.2).
  public var powerControlName: String? {
    switch self {
    case .clock(let controller, let cells, _):
      return "dt.clock.\(Self.encoded(controller)).\(Self.encoded(cells))"
    case .regulator(_, let node, let handle):
      return "dt.regulator.\(Self.encoded(node)).\(Self.hexadecimal(handle))"
    case .reset(let controller, let cells, _):
      return "dt.reset.\(Self.encoded(controller)).\(Self.encoded(cells))"
    case .powerDomain, .interconnect, .gpio, .pinControl:
      return nil
    }
  }
}

/// One `cs-gpios` entry of a device-tree SPI controller. `position` is the
/// entry's position in firmware order and therefore the logical SPI chip
/// select it serves. The GPIO specifier is exact only in the common two-cell
/// form of pin plus flags; currently the composition understands the standard
/// active-low flag and refuses every other flag or width rather than guessing
/// electrical behavior.
public struct PlatformSPIChipSelectGPIO: Equatable, Sendable {
  public let position: UInt16
  public let gpioControllerPath: String
  public let pin: UInt32
  public let activeLow: Bool

  public init(position: UInt16, gpioControllerPath: String, pin: UInt32, activeLow: Bool) {
    self.position = position
    self.gpioControllerPath = gpioControllerPath
    self.pin = pin
    self.activeLow = activeLow
  }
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
  /// Device properties decoded from ACPI `_DSD`, in firmware order with
  /// their exact key bytes. Empty on a device-tree node or when ACPI gave
  /// none; a malformed `_DSD` is a diagnostic rather than partial evidence.
  public var acpiProperties: [PlatformACPIProperty] = []
  /// The power-plane services and lines firmware says the device uses.
  /// Empty on ACPI: ACPI power resources are firmware-managed and evaluated
  /// rather than named by a controller-and-cells reference.
  public var dependencies: [PlatformDependency] = []
  /// Valid `gpio-ranges` entries of a device-tree GPIO controller. Empty on
  /// ACPI, on other devices and when malformed range evidence forced
  /// `hasMalformedGPIORanges`; an empty list with the flag clear means the
  /// controller's lines need no pin muxing.
  public var gpioRanges: [PlatformGpioRange] = []
  /// Whether the controller had `gpio-ranges` evidence this inventory could
  /// not decode exactly. Pinmux acquisition must fail closed on such a
  /// controller rather than treating the missing mapping as direct wiring.
  public var hasMalformedGPIORanges = false
  /// Valid `cs-gpios` entries of a device-tree SPI controller, in firmware
  /// order. Empty means no GPIO chip-select evidence; it never means that
  /// malformed evidence may be ignored.
  public var spiChipSelectGPIOs: [PlatformSPIChipSelectGPIO] = []
  /// Whether this SPI controller had `cs-gpios` evidence that was truncated,
  /// referenced an unknown or wrongly shaped GPIO specifier, duplicated a
  /// line or used flags this inventory cannot represent exactly.
  public var hasMalformedSPIChipSelectGPIOs = false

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
  public static let dependencies = 128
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
