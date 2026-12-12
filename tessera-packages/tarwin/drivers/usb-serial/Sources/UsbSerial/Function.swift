import TarwinDeviceKit

// The USB communication class's Abstract Control Model (CDC PSTN 1.2,
// section 3.2.2; DeviceKit.md section 15, "USB CDC-ACM"): a serial port as
// a function of two interfaces. The communication interface has the class
// descriptors and usually an interrupt endpoint for line state; the data
// interface has the bulk pair the bytes travel.

/// What a configuration descriptor says about one ACM function.
public struct UsbSerialFunction: Equatable, Sendable {
  /// Whose requests the function takes: the class's, or a bridge chip's
  /// (`Bridge.swift`), whose one interface is both of the two below.
  public let dialect: UsbSerialDialect
  public let controlInterface: UInt8
  public let dataInterface: UInt8
  /// The data interface's setting that has the bulk pair.
  public let dataSetting: UInt8
  public let notification: UsbEndpointDescription?
  public let bulkIn: UsbEndpointDescription
  public let bulkOut: UsbEndpointDescription
  /// The ACM descriptor's `bmCapabilities`; zero when there is none.
  public let capabilities: UInt8

  /// The interfaces a session for this function has to hold.
  public var interfaces: Set<UInt8> { [controlInterface, dataInterface] }

  /// The function has SEND_BREAK (PSTN 1.2, table 4), or is a bridge
  /// chip with a break control. A bridge holds the break until told to
  /// end it, so the driver times the hold itself; the second port of a
  /// CP2105, which answers no break request, and the limited CH34x
  /// variant, whose bring-up probe found no break register, do not claim
  /// the capability.
  public var sendsBreak: Bool {
    switch dialect {
    case .acm: return capabilities & 1 << 2 != 0
    case .cp210x: return !breaklessPort
    case .ftdi8u232amOrB: return false
    case .ch34x(let variant): return variant == .full
    case .ftdi, .ftdi8u232am, .pl2303: return true
    }
  }

  /// The port is the second of a CP2105, whose interface has no break
  /// control. Set from the bridge's product identity when the function
  /// is made; every other port leaves it clear.
  var breaklessPort = false

  /// Whether the function itself says what its input lines do: on its
  /// interrupt endpoint, or, an FTDI chip, with every packet. CP210x
  /// evidence is instead polled with `GET_MDMSTS` by the driver, so this
  /// descriptor-derived property remains false for it; the registered
  /// port's capability is `UsbSerialRegistration.reportsSignals`.
  public var reportsSignals: Bool {
    switch dialect {
    case .acm, .ch34x(_), .pl2303: return notification != nil
    case .ftdi, .ftdi8u232am, .ftdi8u232amOrB: return true
    case .cp210x: return false
    }
  }

  init(
    dialect: UsbSerialDialect, controlInterface: UInt8, dataInterface: UInt8, dataSetting: UInt8,
    notification: UsbEndpointDescription?, bulkIn: UsbEndpointDescription,
    bulkOut: UsbEndpointDescription, capabilities: UInt8
  ) {
    self.dialect = dialect
    self.controlInterface = controlInterface
    self.dataInterface = dataInterface
    self.dataSetting = dataSetting
    self.notification = notification
    self.bulkIn = bulkIn
    self.bulkOut = bulkOut
    self.capabilities = capabilities
  }

  /// The function whose communication interface is `controlInterface`.
  /// Nil when that interface is not one: not class 2 with the ACM
  /// subclass, or no data interface with a bulk pair. The data interface
  /// is the one the Union descriptor names, or, on devices without one,
  /// the Call Management descriptor's.
  public init?(
    configuration: UsbConfigurationDescription, bytes: [UInt8], controlInterface: UInt8
  ) {
    guard
      let control = configuration.interfaces.first(where: {
        $0.number == controlInterface && $0.alternateSetting == 0
      }), control.interfaceClass == 2, control.interfaceSubclass == 2
    else { return nil }

    // The class-specific descriptors that follow the interface descriptor.
    var offset = 0
    var inside = false
    var union: UInt8?
    var callManagement: UInt8?
    var abstractControl: UInt8?
    while offset + 2 <= bytes.count {
      let size = Int(bytes[offset])
      guard size >= 2, offset + size <= bytes.count else { return nil }
      let kind = bytes[offset + 1]
      if kind == 4 {
        guard size >= 9 else { return nil }
        inside = bytes[offset + 2] == controlInterface && bytes[offset + 3] == 0
      } else if kind == 0x24, inside, size >= 3 {
        switch bytes[offset + 2] {
        case 0x01:
          guard size >= 5, callManagement == nil else { return nil }
          callManagement = bytes[offset + 4]
        case 0x02:
          guard size >= 4, abstractControl == nil else { return nil }
          abstractControl = bytes[offset + 3]
        case 0x06:
          // Union: the controlling interface, then the ones it governs.
          guard size >= 5, bytes[offset + 3] == controlInterface, union == nil else { return nil }
          union = bytes[offset + 4]
        default: break
        }
      }
      offset += size
    }
    guard let subordinate = union ?? callManagement, subordinate != controlInterface else {
      return nil
    }
    func pair(_ setting: UsbInterfaceDescription) -> (UsbEndpointDescription, UsbEndpointDescription)? {
      guard let input = setting.endpoints.first(where: { $0.isInput && $0.transferType == .bulk }),
        let output = setting.endpoints.first(where: { !$0.isInput && $0.transferType == .bulk })
      else { return nil }
      return (input, output)
    }
    guard
      let data = configuration.interfaces.first(where: {
        $0.number == subordinate && $0.interfaceClass == 0x0a && pair($0) != nil
      }), let (input, output) = pair(data), input.maxPacketBytes > 0, output.maxPacketBytes > 0
    else { return nil }
    dialect = .acm
    self.controlInterface = controlInterface
    dataInterface = subordinate
    dataSetting = data.alternateSetting
    notification = control.endpoints.first { $0.isInput && $0.transferType == .interrupt }
    bulkIn = input
    bulkOut = output
    capabilities = abstractControl ?? 0
  }

  /// Every ACM function of a configuration, by communication interface
  /// number.
  public static func functions(configuration: UsbConfigurationDescription, bytes: [UInt8])
    -> [UsbSerialFunction]
  {
    var seen: Set<UInt8> = []
    var found: [UsbSerialFunction] = []
    for interface in configuration.interfaces where interface.alternateSetting == 0 {
      guard seen.insert(interface.number).inserted,
        let function = UsbSerialFunction(
          configuration: configuration, bytes: bytes, controlInterface: interface.number)
      else { continue }
      found.append(function)
    }
    return found
  }
}
