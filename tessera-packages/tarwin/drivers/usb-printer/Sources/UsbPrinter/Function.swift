import TarwinDeviceKit

// IPP over USB (USB-IF "IPP Protocol 1.0", 2012; DeviceKit.md section 15,
// "IPP over USB"): a printer interface (class 7, subclass 1) with a setting
// of protocol 4 and a bulk pair. Each such interface carries the bytes of
// one HTTP connection to the printer's own server, and a printer has
// several so that a job, a status query and a scan go on side by side.
// Printers that also speak an older protocol offer this one as an
// alternate setting of the same interface.

/// What a configuration descriptor says about one IPP over USB interface.
public struct UsbPrinterFunction: Equatable, Sendable {
  public let interface: UInt8
  /// The setting that speaks IPP over USB.
  public let setting: UInt8
  /// Whether the interface has other settings, so that this one has to be
  /// selected even when it is the first.
  public let hasOtherSettings: Bool
  public let bulkIn: UsbEndpointDescription
  public let bulkOut: UsbEndpointDescription
  /// The configuration as GET_DEVICE_ID names it.
  public let configurationIndex: UInt16

  public static let interfaceClass: UInt8 = 7
  public static let interfaceSubclass: UInt8 = 1
  public static let interfaceProtocol: UInt8 = 4

  /// The interfaces a session for this function has to hold.
  public var interfaces: Set<UInt8> { [interface] }

  /// The function on interface `interface`. Nil when none of its settings
  /// is an IPP over USB setting with a bulk endpoint each way.
  public init?(configuration: UsbConfigurationDescription, interface: UInt8) {
    var chosen: (UsbInterfaceDescription, UsbEndpointDescription, UsbEndpointDescription)?
    var settings = 0
    for setting in configuration.interfaces where setting.number == interface {
      settings += 1
      guard chosen == nil, setting.interfaceClass == Self.interfaceClass,
        setting.interfaceSubclass == Self.interfaceSubclass,
        setting.interfaceProtocol == Self.interfaceProtocol,
        let input = setting.endpoints.first(where: { $0.isInput && $0.transferType == .bulk }),
        let output = setting.endpoints.first(where: { !$0.isInput && $0.transferType == .bulk }),
        input.maxPacketBytes > 0, output.maxPacketBytes > 0
      else { continue }
      chosen = (setting, input, output)
    }
    guard let (setting, input, output) = chosen else { return nil }
    self.interface = interface
    self.setting = setting.alternateSetting
    hasOtherSettings = settings > 1
    bulkIn = input
    bulkOut = output
    // The request takes a zero-based index and the descriptors give the
    // configuration's value; values are numbered from one.
    configurationIndex = UInt16(max(configuration.configurationValue, 1) - 1)
  }

  /// Every IPP over USB interface of a configuration, by interface number.
  public static func functions(configuration: UsbConfigurationDescription) -> [UsbPrinterFunction] {
    var seen: Set<UInt8> = []
    var found: [UsbPrinterFunction] = []
    for interface in configuration.interfaces {
      guard seen.insert(interface.number).inserted,
        let function = UsbPrinterFunction(configuration: configuration, interface: interface.number)
      else { continue }
      found.append(function)
    }
    return found
  }

  /// The text of a GET_DEVICE_ID answer (USB printer class 1.1, section
  /// 4.2.1) to a request for `asked` bytes: two bytes of length, most
  /// significant first, that count themselves, then the IEEE 1284 device
  /// ID. An ID longer than was asked for is read as far as it arrived;
  /// printers that send the length the other way round, or one that does
  /// not fit what arrived, are read by what arrived.
  public static func deviceID(answer: [UInt8], asked: Int) -> ArraySlice<UInt8> {
    guard answer.count >= 2 else { return [] }
    let big = Int(answer[0]) << 8 | Int(answer[1])
    let little = Int(answer[1]) << 8 | Int(answer[0])
    let length: Int
    if (2...answer.count).contains(big) {
      length = big
    } else if big > answer.count, answer.count >= asked {
      length = answer.count
    } else if (2...answer.count).contains(little) {
      length = little
    } else {
      length = answer.count
    }
    return answer[2..<length]
  }
}
