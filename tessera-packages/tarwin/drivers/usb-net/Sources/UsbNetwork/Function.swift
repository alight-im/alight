import NetworkInterface
import TarwinDeviceKit

// The USB communication classes that carry Ethernet (DeviceKit.md section
// 6.4): the Ethernet Control Model (CDC ECM 1.2) and the Network Control
// Model (CDC NCM 1.0). Both are a function of two interfaces: a
// communication interface with the class descriptors and an optional
// notification endpoint, and a data interface whose bulk pair carries the
// frames.

public enum UsbNetworkModel: Equatable, Sendable {
  /// One Ethernet frame per bulk transfer.
  case ethernetControl
  /// Frames aggregated into transfer blocks (NTBs).
  case networkControl
}

/// What a configuration descriptor says about one ECM or NCM function.
public struct UsbNetworkFunction: Equatable, Sendable {
  public let model: UsbNetworkModel
  public let controlInterface: UInt8
  public let dataInterface: UInt8
  /// The data interface's setting that has the bulk pair.
  public let dataSetting: UInt8
  /// The data interface's setting without endpoints, which stops the
  /// function and puts its parameters back to their defaults; nil when the
  /// interface has only the one setting.
  public let idleSetting: UInt8?
  public let notification: UsbEndpointDescription?
  public let bulkIn: UsbEndpointDescription
  public let bulkOut: UsbEndpointDescription
  /// Index of the string descriptor that holds the hardware address.
  public let addressString: UInt8
  /// The largest Ethernet frame the device takes, header included.
  public let maxSegmentBytes: UInt16
  /// How many multicast addresses the device can filter, and whether it
  /// matches them exactly (rather than by hash).
  public let multicastFilters: UInt16
  public let multicastFiltersArePerfect: Bool
  /// NCM's `bmNetworkCapabilities`; zero for ECM.
  public let capabilities: UInt8

  /// The interfaces a session for this function has to hold.
  public var interfaces: Set<UInt8> { [controlInterface, dataInterface] }

  /// NCM capability bits.
  static let canSetPacketFilter: UInt8 = 1 << 0
  static let canSetDatagramSize: UInt8 = 1 << 3
  static let canSetFrameCheckMode: UInt8 = 1 << 4

  /// The function whose communication interface is `controlInterface`.
  /// Nil when that interface is not one: not class 2 with the ECM or NCM
  /// subclass, no Union or Ethernet Networking descriptor (or, for NCM, no
  /// NCM descriptor), or no data interface with a bulk pair.
  public init?(
    configuration: UsbConfigurationDescription, bytes: [UInt8], controlInterface: UInt8
  ) {
    guard
      let control = configuration.interfaces.first(where: {
        $0.number == controlInterface && $0.alternateSetting == 0
      }), control.interfaceClass == 2
    else { return nil }
    switch control.interfaceSubclass {
    case 0x06: model = .ethernetControl
    case 0x0d: model = .networkControl
    default: return nil
    }

    // The class-specific descriptors that follow the interface descriptor.
    var offset = 0
    var inside = false
    var subordinate: UInt8?
    var ethernet: (string: UInt8, segment: UInt16, filters: UInt16)?
    var network: UInt8?
    while offset + 2 <= bytes.count {
      let size = Int(bytes[offset])
      guard size >= 2, offset + size <= bytes.count else { return nil }
      let kind = bytes[offset + 1]
      if kind == 4 {
        guard size >= 9 else { return nil }
        inside = bytes[offset + 2] == controlInterface && bytes[offset + 3] == 0
      } else if kind == 0x24, inside, size >= 3 {
        switch bytes[offset + 2] {
        case 0x06:
          // Union: the controlling interface, then the ones it governs.
          guard size >= 5, bytes[offset + 3] == controlInterface, subordinate == nil else {
            return nil
          }
          subordinate = bytes[offset + 4]
        case 0x0f:
          guard size >= 13, ethernet == nil else { return nil }
          ethernet = (
            bytes[offset + 3], UInt16(bytes[offset + 8]) | UInt16(bytes[offset + 9]) << 8,
            UInt16(bytes[offset + 10]) | UInt16(bytes[offset + 11]) << 8
          )
        case 0x1a:
          guard size >= 6, network == nil else { return nil }
          network = bytes[offset + 5]
        default: break
        }
      }
      offset += size
    }
    guard let subordinate, subordinate != controlInterface, let ethernet, ethernet.string != 0
    else { return nil }
    if model == .networkControl, network == nil { return nil }

    let settings = configuration.interfaces.filter {
      $0.number == subordinate && $0.interfaceClass == 0x0a
    }
    func pair(_ setting: UsbInterfaceDescription) -> (UsbEndpointDescription, UsbEndpointDescription)? {
      guard let input = setting.endpoints.first(where: { $0.isInput && $0.transferType == .bulk }),
        let output = setting.endpoints.first(where: { !$0.isInput && $0.transferType == .bulk })
      else { return nil }
      return (input, output)
    }
    guard let data = settings.first(where: { pair($0) != nil }), let (input, output) = pair(data)
    else { return nil }
    self.controlInterface = controlInterface
    dataInterface = subordinate
    dataSetting = data.alternateSetting
    idleSetting = settings.first { $0.endpoints.isEmpty }?.alternateSetting
    notification = control.endpoints.first { $0.isInput && $0.transferType == .interrupt }
    bulkIn = input
    bulkOut = output
    addressString = ethernet.string
    maxSegmentBytes = ethernet.segment
    multicastFilters = ethernet.filters & 0x7fff
    multicastFiltersArePerfect = ethernet.filters & 0x8000 == 0
    capabilities = network ?? 0
  }

  /// Every ECM and NCM function of a configuration, by communication
  /// interface number.
  public static func functions(configuration: UsbConfigurationDescription, bytes: [UInt8])
    -> [UsbNetworkFunction]
  {
    var seen: Set<UInt8> = []
    var found: [UsbNetworkFunction] = []
    for interface in configuration.interfaces where interface.alternateSetting == 0 {
      guard seen.insert(interface.number).inserted,
        let function = UsbNetworkFunction(
          configuration: configuration, bytes: bytes, controlInterface: interface.number)
      else { continue }
      found.append(function)
    }
    return found
  }
}

/// A hardware address from the text of the address string descriptor:
/// twelve hexadecimal digits, most significant first (CDC ECM 5.4). Nil
/// when the text is anything else, or names a group or the zero address,
/// neither of which a station can have.
public func usbNetworkAddress(stringDescriptor: [UInt8]) -> [UInt8]? {
  guard stringDescriptor.count >= 2, stringDescriptor[1] == 3,
    Int(stringDescriptor[0]) == 26, stringDescriptor.count >= 26
  else { return nil }
  var address: [UInt8] = []
  var high: UInt8?
  for index in 0..<12 {
    let low = stringDescriptor[2 + 2 * index]
    guard stringDescriptor[3 + 2 * index] == 0 else { return nil }
    let digit: UInt8
    switch low {
    case 0x30...0x39: digit = low - 0x30
    case 0x41...0x46: digit = low - 0x41 + 10
    case 0x61...0x66: digit = low - 0x61 + 10
    default: return nil
    }
    if let first = high {
      address.append(first << 4 | digit)
      high = nil
    } else {
      high = digit
    }
  }
  guard let station = NetworkHardwareAddress(bytes: address), station.isStation else { return nil }
  return station.bytes
}
