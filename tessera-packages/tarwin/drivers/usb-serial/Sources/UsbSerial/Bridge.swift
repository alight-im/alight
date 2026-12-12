import SerialPort
import TarwinDeviceKit

// USB to serial bridge chips that are not CDC ACM: a vendor's interface
// with a bulk pair, and the vendor's own control requests for the line.
// Written from the chips' published interface descriptions: Silicon Labs
// AN571 (CP210x), FTDI AN232B-05 and the D2XX request set (FT232B, FT232R,
// FT232H, FT-X, FT2232C, FT2232H, FT4232H, the FT232HP/FT2232HP generation
// and the FT4232HA), WCH's CH340/CH341 register description, and
// Prolific's PL2303-family behaviour as the PL256x multi-port chips continue it.
//
// The bytes travel exactly as an ACM function's do (`UsbSerialDriver`);
// what differs is told here: which requests set the line, how the chip
// says what its input lines do, and, for FTDI, the two status bytes that
// lead every packet from the device.

/// The chip family a function speaks.
public enum UsbSerialDialect: Equatable, Sendable {
  /// CDC ACM (PSTN 1.2): the class's own requests.
  case acm
  /// Silicon Labs CP2101 to CP2108. Requests go to the interface, so each
  /// port of a multi-port chip is a function of its own.
  case cp210x
  /// FTDI's chips. `highSpeed` chips divide a 120 MHz clock. `channelled`
  /// chips (the FT2232C, FT2232H, FT4232H, FT232H, FT232HP/FT2232HP
  /// generation and FT4232HA) address every request to one port: the port's
  /// channel, one more than its interface number, is the index's low byte
  /// and the divisor's high bits move to the index's high byte. The older
  /// single-port chips have no channels and take the divisor's bit 16 in the
  /// index's low bits.
  case ftdi(highSpeed: Bool, channelled: Bool)
  /// The original FT8U232AM, whose divisor uses quarter- and half-step
  /// rounding rather than the later chips' eighths encoding.
  case ftdi8u232am
  /// A release-2.00 chip with no serial-number string. That descriptor is
  /// either an FT8U232AM or an FT232B whose release number is corrupted;
  /// only its latency-timer answer tells them apart before bring-up.
  case ftdi8u232amOrB
  /// WCH CH340 and CH341 in serial mode. Their identity does not say
  /// whether the chip has the whole prescaler and the break register;
  /// the break-register read at bring-up decides (`CH34xVariant`).
  case ch34x(CH34xVariant)
  /// Prolific PL2303-family chips. The releases differ in their clocking
  /// and in whether the older divisor encoding exists; the MP release is
  /// the PL256x multi-port family.
  case pl2303(PL2303Variant)
}

/// What a CH34x is known to have. The chips share one identity, so the
/// descriptor says nothing of this: a read of the break register before
/// bring-up is the evidence. A chip whose read stalls has the limited
/// prescaler as well as no break register: the two limitations are one
/// hardware variant.
public enum CH34xVariant: Equatable, Sendable {
  /// Not yet proved: no line request may be encoded for the chip.
  case unknown
  /// The whole prescaler and the break register.
  case full
  /// The lower base clock is required below the fastest prescaler, and
  /// the chip has no break register.
  case limitedPrescaler
}

/// A release of the PL2303 family, told apart by the device descriptor.
/// The TA release is not here: its descriptor is the GT's, and telling it
/// from the newer HXN behaviour takes a control transfer rather than
/// descriptor evidence alone.
public enum PL2303Variant: Equatable, Sendable {
  /// The original H release, with the legacy initialisation divisor.
  case h
  /// HX, or HXD whose ceiling is higher.
  case hx(hxd: Bool)
  /// TA, with the alternate divisor encoding and a lower ceiling than TB.
  case ta
  /// TB, with the alternate divisor encoding.
  case tb
  /// A USB 2 release 3.00 chip under the original product identity, which
  /// is either a GT or a TA until the HX-status probe answers.
  case gtOrTa
  /// The GC, GT, GL, GE, GS, GR and later releases with no divisor
  /// encoding; every rate is written directly.
  case hxn
  /// The PL256x multi-port releases (PL2533, PL2543 and PL2565), also
  /// written directly but with a higher clock ceiling.
  case mp
}

/// One control request of a line change.
struct UsbSerialControl: Equatable {
  var requestType: UInt8
  var request: UInt8
  var value: UInt16 = 0
  var index: UInt16 = 0
  var output: [UInt8] = []
  var inputLength = 0
}

/// A bridge chip by its identity.
public struct UsbSerialBridge: Equatable, Sendable {
  public let vendor: UInt16
  public let product: UInt16
  public let family: Family

  public enum Family: Equatable, Sendable { case cp210x, ftdi, ch34x, pl2303 }

  /// Whether the chip's requests are addressed to the device: its driver
  /// is the device node's, where an interface's session may not send them.
  public var ownsDevice: Bool { family != .cp210x }

  /// Whether the chip is several ports behind one device: its driver is
  /// the device node's and serves one serial port per vendor interface.
  /// The single-port FTDI identities share nothing of this.
  public var multiport: Bool {
    switch family {
    case .ftdi:
      switch product {
      case 0x6010, 0x6011, 0x6040, 0x6041, 0x6042, 0x6043, 0x6048: return true
      default: return false
      }
    case .pl2303: return product == 0x2533
    case .cp210x, .ch34x(_): return false
    }
  }

  /// The chips this driver knows, by the identities their makers gave
  /// them. A product that carries its own identity on such a chip needs
  /// an entry (or a vendor's driver).
  public static let known: [UsbSerialBridge] = [
    UsbSerialBridge(vendor: 0x10c4, product: 0xea60, family: .cp210x),  // CP2102, CP2104
    UsbSerialBridge(vendor: 0x10c4, product: 0xea70, family: .cp210x),  // CP2105
    UsbSerialBridge(vendor: 0x10c4, product: 0xea71, family: .cp210x),  // CP2108
    UsbSerialBridge(vendor: 0x0403, product: 0x6001, family: .ftdi),  // FT8U232AM, FT232B, FT232R
    UsbSerialBridge(vendor: 0x0403, product: 0x6006, family: .ftdi),  // FT8U232AM, alternate identity
    UsbSerialBridge(vendor: 0x0403, product: 0x6010, family: .ftdi),  // FT2232C, FT2232H
    UsbSerialBridge(vendor: 0x0403, product: 0x6011, family: .ftdi),  // FT4232H
    UsbSerialBridge(vendor: 0x0403, product: 0x6014, family: .ftdi),  // FT232H
    UsbSerialBridge(vendor: 0x0403, product: 0x6015, family: .ftdi),  // FT-X
    UsbSerialBridge(vendor: 0x0403, product: 0x6040, family: .ftdi),  // FT2233HP
    UsbSerialBridge(vendor: 0x0403, product: 0x6041, family: .ftdi),  // FT4233HP
    UsbSerialBridge(vendor: 0x0403, product: 0x6042, family: .ftdi),  // FT2232HP
    UsbSerialBridge(vendor: 0x0403, product: 0x6043, family: .ftdi),  // FT4232HP
    UsbSerialBridge(vendor: 0x0403, product: 0x6044, family: .ftdi),  // FT233HP
    UsbSerialBridge(vendor: 0x0403, product: 0x6045, family: .ftdi),  // FT232HP
    UsbSerialBridge(vendor: 0x0403, product: 0x6048, family: .ftdi),  // FT4232HA
    UsbSerialBridge(vendor: 0x1a86, product: 0x7523, family: .ch34x),  // CH340
    UsbSerialBridge(vendor: 0x1a86, product: 0x7522, family: .ch34x),  // CH340K
    UsbSerialBridge(vendor: 0x1a86, product: 0x5523, family: .ch34x),  // CH341, serial mode
    UsbSerialBridge(vendor: 0x067b, product: 0x2303, family: .pl2303),  // PL2303
    UsbSerialBridge(vendor: 0x067b, product: 0x2304, family: .pl2303),  // PL2303TB
    UsbSerialBridge(vendor: 0x067b, product: 0x23a3, family: .pl2303),  // PL2303GC
    UsbSerialBridge(vendor: 0x067b, product: 0x23b3, family: .pl2303),  // PL2303GB
    UsbSerialBridge(vendor: 0x067b, product: 0x23c3, family: .pl2303),  // PL2303GT
    UsbSerialBridge(vendor: 0x067b, product: 0x23d3, family: .pl2303),  // PL2303GL
    UsbSerialBridge(vendor: 0x067b, product: 0x23e3, family: .pl2303),  // PL2303GE
    UsbSerialBridge(vendor: 0x067b, product: 0x23f3, family: .pl2303),  // PL2303GS
    UsbSerialBridge(vendor: 0x067b, product: 0x2533, family: .pl2303),  // PL2533/PL2543/PL2565 multi-port
  ]

  public static func known(vendor: UInt16, product: UInt16) -> UsbSerialBridge? {
    known.first { $0.vendor == vendor && $0.product == product }
  }

  /// The dialect of this chip as `device` describes itself; nil for a
  /// release of the chip this driver does not speak to.
  func dialect(of device: UsbDeviceDescriptor) -> UsbSerialDialect? {
    switch family {
    case .cp210x: return .cp210x
    case .ch34x: return .ch34x(.unknown)
    case .pl2303:
      // The releases are told apart as their maker's driver does: the
      // original H predates the 64-byte control endpoint and USB 1.1
      // releases are HX or HXD; USB 2 releases name the newer families
      // in bcdDevice. Releases 3.00 and 5.00 are two families under one
      // number there; the product identity separates the GT and TB from
      // the GE and the HXN releases. A release 3.00 chip under the
      // original product identity is ambiguous with the TA; the driver
      // resolves it with the HX-status control probe before bring-up.
      if device.deviceClass == 0x02 || device.maxPacketZeroBytes != 64 { return .pl2303(.h) }
      switch device.usbVersion {
      case 0x0101, 0x0110: return .pl2303(.hx(hxd: device.deviceVersion == 0x0400))
      case 0x0200:
        switch device.deviceVersion {
        case 0x0100, 0x0105, 0x0305, 0x0400, 0x0405, 0x0505, 0x0600, 0x0605, 0x0700,
          0x0705, 0x0905, 0x1005:
          return .pl2303(.hxn)
        case 0x0300: return .pl2303(device.product == 0x23c3 ? .hxn : .gtOrTa)
        case 0x0500: return .pl2303(device.product == 0x2304 ? .tb : .hxn)
        case 0x3302, 0x3304, 0x4302, 0x4304, 0x6502, 0x6504, 0x6506:
          return .pl2303(.mp)
        default: return nil
        }
      default: return nil
      }
    case .ftdi:
      // bcdDevice names the chip generation (AN232B-05 and the data
      // sheets): 4.00 FT232B, 6.00 FT232R, 9.00 FT232H, 10.00 FT-X, and
      // the channelled generations: 5.00 FT2232C, 7.00 FT2232H, 8.00
      // FT4232H and the single-port 9.00 among them. The HP generation is
      // 28.00 FT2233HP, 29.00 FT4233HP, 30.00 FT2232HP, 31.00 FT4232HP,
      // 32.00 FT233HP and 33.00 FT232HP; 36.00 is the automotive FT4232HA.
      // The older FT8U232AM divides differently.
      // On a channelled generation every request names its port in the
      // index's low byte, one more than the port's interface number: the
      // reference behaviour of these chips, which the single-port FT232H
      // shares at its one channel, is what the request encodings below
      // follow.
      switch device.deviceVersion {
      case 0x0200:
        // Release 2.00 is the FT8U232AM. Some FT232B chips without a
        // serial-number string report it as well; the latency-timer probe
        // at bring-up separates those from the legacy chip. The alternate
        // product identity belongs only to the legacy chip.
        if device.product == 0x6006 || device.serialNumberIndex != 0 { return .ftdi8u232am }
        return .ftdi8u232amOrB
      case 0x0400, 0x0600, 0x1000: return .ftdi(highSpeed: false, channelled: false)
      case 0x0500: return .ftdi(highSpeed: false, channelled: true)  // FT2232C
      case 0x0700, 0x0800: return .ftdi(highSpeed: true, channelled: true)  // FT2232H, FT4232H
      case 0x0900: return .ftdi(highSpeed: true, channelled: true)  // FT232H
      case 0x2800, 0x2900, 0x3000, 0x3100, 0x3200, 0x3300, 0x3600:
        // FT2233HP, FT4233HP, FT2232HP, FT4232HP, FT233HP, FT232HP, FT4232HA.
        return .ftdi(highSpeed: true, channelled: true)
      default: return nil
      }
    }
  }
}

extension UsbSerialFunction {
  /// The line a bridge is given at bring-up: a chip has no coding to tell.
  static let initialCoding = SerialLineCoding(
    bitsPerSecond: 9600, dataBits: 8, parity: .none, stopBits: .one)

  /// The function of a bridge chip: the vendor's interface `interface`
  /// with a bulk pair. Nil when the interface is not one, or the chip is
  /// a release this driver does not speak to.
  public init?(
    bridge: UsbSerialBridge, device: UsbDeviceDescriptor,
    configuration: UsbConfigurationDescription, interface: UInt8
  ) {
    guard let dialect = bridge.dialect(of: device) else { return nil }
    // A PL2303 driven from its device node finds the vendor interface
    // that carries the UART: some early releases put only their interrupt
    // endpoint on interface zero and the bulk pair on another interface.
    let setting: UsbInterfaceDescription?
    if case .pl2303 = dialect {
      let candidates = configuration.interfaces.filter {
        $0.alternateSetting == 0 && $0.interfaceClass == 0xff
          && $0.endpoints.contains { $0.isInput && $0.transferType == .bulk }
          && $0.endpoints.contains { !$0.isInput && $0.transferType == .bulk }
      }
      setting = candidates.first { $0.number == interface }
        ?? (interface == 0 ? candidates.first : nil)
    } else {
      setting = configuration.interfaces.first {
        $0.number == interface && $0.alternateSetting == 0
      }
    }
    guard let setting, setting.interfaceClass == 0xff,
      let input = setting.endpoints.first(where: { $0.isInput && $0.transferType == .bulk }),
      let output = setting.endpoints.first(where: { !$0.isInput && $0.transferType == .bulk }),
      input.maxPacketBytes > 0, output.maxPacketBytes > 0
    else { return nil }
    // An FTDI packet is two status bytes and then data.
    switch dialect {
    case .ftdi, .ftdi8u232am, .ftdi8u232amOrB:
      if input.maxPacketBytes <= 2 { return nil }
    default: break
    }
    self.init(
      dialect: dialect, controlInterface: setting.number, dataInterface: setting.number,
      dataSetting: 0,
      notification: {
        switch dialect {
        case .ch34x(_):
          return setting.endpoints.first {
            $0.isInput && $0.transferType == .interrupt && $0.maxPacketBytes >= 4
          }
        case .pl2303:
          // The UART status is the packet's ninth byte. Early releases
          // can keep that endpoint on interface zero while another
          // interface carries the bulk pair.
          return setting.endpoints.first {
            $0.isInput && $0.transferType == .interrupt && $0.maxPacketBytes >= 9
          } ?? configuration.interfaces.first { $0.number == 0 && $0.alternateSetting == 0 }?
            .endpoints.first {
              $0.isInput && $0.transferType == .interrupt && $0.maxPacketBytes >= 9
            }
        default: return nil
        }
      }(), bulkIn: input, bulkOut: output, capabilities: 0)
    // A CP2105's second port answers no break request (AN571 gives the
    // control only to the first); every other CP210x port has it.
    breaklessPort = bridge.product == 0xea70 && setting.number == 1
  }

  // MARK: Requests

  /// The requests that bring a bridge up with `coding` and both lines
  /// down. Nil for ACM, which is asked what it has instead.
  func bringUp(_ coding: SerialLineCoding) -> [UsbSerialControl]? {
    guard let line = codingRequests(coding) else { return nil }
    switch dialect {
    case .acm: return nil
    case .cp210x:
      // IFC_ENABLE.
      return [UsbSerialControl(requestType: 0x41, request: 0x00, value: 1, index: port)] + line
        + lineRequests([])
    case .ftdi, .ftdi8u232am:
      // Reset, then no flow control. Both name the port's channel on the
      // generations that have channels.
      let channel = ftdiChannel ?? 0
      return [UsbSerialControl(requestType: 0x40, request: 0, value: 0, index: channel)] + line + [
        UsbSerialControl(requestType: 0x40, request: 2, value: 0, index: channel)
      ] + lineRequests([])
    case .ftdi8u232amOrB:
      // The latency-timer probe resolves this ambiguous release before
      // any line request is made.
      return nil
    case .ch34x(let variant):
      // The unresolved chip is never spoken to: the break-register probe
      // chooses the variant before bring-up. The chip's version, which
      // starts it listening, then serial mode.
      guard variant != .unknown else { return nil }
      return [
        UsbSerialControl(requestType: 0xc0, request: 0x5f, inputLength: 2),
        UsbSerialControl(requestType: 0x40, request: 0xa1),
      ] + line + lineRequests([])
    case .pl2303(let variant):
      // HXN releases need no initialisation. The older ones take the
      // family-specific dance that ends with register 2 holding the
      // chip's divisor mode; their replies are not values the host uses.
      var requests: [UsbSerialControl] = []
      if variant == .mp {
        // Every port is reset through its own interface number before its
        // line is written; the family has none of the single-port legacy
        // initialisation dance.
        requests = [UsbSerialControl(requestType: 0x40, request: 0x96, index: port)]
      } else if variant != .hxn {
        func read(_ value: UInt16) -> UsbSerialControl {
          UsbSerialControl(requestType: 0xc0, request: 1, value: value, inputLength: 1)
        }
        func write(_ value: UInt16, _ index: UInt16) -> UsbSerialControl {
          UsbSerialControl(requestType: 0x40, request: 1, value: value, index: index)
        }
        requests = [
          read(0x8484), write(0x0404, 0), read(0x8484), read(0x8383), read(0x8484),
          write(0x0404, 1), read(0x8484), read(0x8383), write(0, 1), write(1, 0),
          write(2, variant == .h ? 0x24 : 0x44),
        ]
      }
      return requests + line + lineRequests([])
    }
  }

  private var port: UInt16 { UInt16(controlInterface) }

  /// The FTDI channel of the function's interface: one more than its
  /// number. Nil for a chip of the generations before channels.
  private var ftdiChannel: UInt16? {
    guard case .ftdi(_, let channelled) = dialect, channelled else { return nil }
    return port + 1
  }

  /// Whether packets from the device start with FTDI's two status bytes.
  var usesFTDIStatusBytes: Bool {
    switch dialect {
    case .ftdi, .ftdi8u232am, .ftdi8u232amOrB: return true
    default: return false
    }
  }

  /// The requests that set `coding`; nil when the chip has no such line.
  /// `breaking` says the line is held in the break state: an FTDI chip
  /// keeps the hold in the same data-characteristics word the framing is
  /// written with, so the write carries the bit rather than ending the
  /// hold for the span of a second request. The other chips' break
  /// control is its own register or request and needs nothing here.
  func codingRequests(_ coding: SerialLineCoding, breaking: Bool = false) -> [UsbSerialControl]? {
    guard coding.isValid else { return nil }
    let rate = coding.bitsPerSecond
    func ftdiRequests(_ divisor: UInt32, channelled: Bool) -> [UsbSerialControl] {
      // The chips before channels take the divisor's bit 16 in the
      // index's low bits. On the channelled generations the low byte is
      // the port's channel and bits 16 and up of the divisor move to the
      // index's high byte.
      let channel = ftdiChannel ?? 0
      let index = channelled
        ? UInt16(divisor >> 16) << 8 | channel : UInt16(divisor >> 16)
      return [
        UsbSerialControl(
          requestType: 0x40, request: 3, value: UInt16(divisor & 0xffff), index: index),
        UsbSerialControl(
          requestType: 0x40, request: 4,
          value: UInt16(coding.dataBits) | UInt16(coding.parity.rawValue) << 8
            | UInt16(coding.stopBits.rawValue) << 11 | (breaking ? 0x4000 : 0), index: channel),
      ]
    }
    switch dialect {
    case .acm:
      return [
        UsbSerialControl(
          requestType: 0x21, request: 0x20, index: port,
          output: [
            UInt8(rate & 0xff), UInt8(rate >> 8 & 0xff), UInt8(rate >> 16 & 0xff),
            UInt8(rate >> 24), coding.stopBits.rawValue, coding.parity.rawValue, coding.dataBits,
          ])
      ]
    case .cp210x:
      // SET_BAUDRATE takes the rate itself; SET_LINE_CTL has the stop
      // bits in bits 0 to 3, the parity in 4 to 7 and the word length
      // above (AN571, 5.4 and 5.31). The codes are the family's own.
      return [
        UsbSerialControl(
          requestType: 0x41, request: 0x1e, index: port,
          output: [
            UInt8(rate & 0xff), UInt8(rate >> 8 & 0xff), UInt8(rate >> 16 & 0xff),
            UInt8(rate >> 24),
          ]),
        UsbSerialControl(
          requestType: 0x41, request: 0x03,
          value: UInt16(coding.stopBits.rawValue) | UInt16(coding.parity.rawValue) << 4
            | UInt16(coding.dataBits) << 8, index: port),
      ]
    case .ftdi(let highSpeed, let channelled):
      // The chip frames seven or eight bits.
      guard coding.dataBits >= 7,
        let divisor = Self.ftdiDivisor(bitsPerSecond: rate, highSpeed: highSpeed)
      else { return nil }
      return ftdiRequests(divisor, channelled: channelled)
    case .ftdi8u232am:
      guard coding.dataBits >= 7,
        let divisor = Self.ftdi8u232amDivisor(bitsPerSecond: rate)
      else { return nil }
      return ftdiRequests(divisor, channelled: false)
    case .ftdi8u232amOrB:
      return nil
    case .ch34x(let variant):
      guard variant != .unknown, coding.stopBits != .onePointFive,
        let divisor = Self.ch34xDivisor(
          bitsPerSecond: rate, limitedPrescaler: variant == .limitedPrescaler)
      else { return nil }
      // The line control register: receive and transmit on, then framing.
      var control: UInt16 = 0xc0 | UInt16(coding.dataBits - 5)
      if coding.stopBits == .two { control |= 0x04 }
      switch coding.parity {
      case .none: break
      case .odd: control |= 0x08
      case .even: control |= 0x18
      case .mark: control |= 0x28
      case .space: control |= 0x38
      }
      return [
        // Registers 0x12 and 0x13, prescaler and divisor; bit 7 makes the
        // chip take them at once.
        UsbSerialControl(requestType: 0x40, request: 0x9a, value: 0x1312, index: divisor | 0x80),
        UsbSerialControl(requestType: 0x40, request: 0x9a, value: 0x2518, index: control),
      ]
    case .pl2303(let variant):
      guard let encoded = Self.pl2303Rate(bitsPerSecond: rate, variant: variant) else {
        return nil
      }
      return [
        UsbSerialControl(
          requestType: 0x21, request: 0x20, index: port,
          output: encoded + [coding.stopBits.rawValue, coding.parity.rawValue, coding.dataBits])
      ]
    }
  }

  /// The requests that put DTR and RTS at `lines`.
  func lineRequests(_ lines: SerialControlLines) -> [UsbSerialControl] {
    let bits = UInt16(lines.rawValue & 0b11)
    switch dialect {
    case .acm, .pl2303:
      return [UsbSerialControl(requestType: 0x21, request: 0x22, value: bits, index: port)]
    case .cp210x:
      // SET_MHS: the levels, and above them which of the two to change.
      return [UsbSerialControl(requestType: 0x41, request: 0x07, value: 0x0300 | bits, index: port)]
    case .ftdi, .ftdi8u232am, .ftdi8u232amOrB:
      return [
        UsbSerialControl(
          requestType: 0x40, request: 1, value: 0x0300 | bits, index: ftdiChannel ?? 0)
      ]
    case .ch34x(_):
      // DTR is bit 5 and RTS bit 6, and the chip takes them inverted.
      let levels: UInt16 = (lines.contains(.dataTerminalReady) ? 0x20 : 0)
        | (lines.contains(.requestToSend) ? 0x40 : 0)
      return [UsbSerialControl(requestType: 0x40, request: 0xa4, value: ~levels)]
    }
  }

  /// The requests that hold the line in the break state, or end such a
  /// hold, with the line coding `coding` in force. A bridge chip holds a
  /// break until told to end it (the timing is the driver's); these are
  /// only the two control states. Nil for ACM, whose SEND_BREAK carries
  /// the duration to the device, and for a chip that has no break
  /// control: the second port of a CP2105 answers no break request, and
  /// the unresolved FT8U232AM-or-B release is never spoken to at all.
  ///
  /// FTDI's break is bit 14 of the data-characteristics value, set or
  /// cleared over the framing in force (the D2XX request set's SET_DATA:
  /// the bit is TX ON, the line held while it stands). CP210x takes
  /// SET_BREAK with the state as the whole value (AN571, 5.5); a CH34x
  /// keeps its break bit in register 0x05, low to hold the line, with
  /// the transmitter taken out of the line control register beside it
  /// so no byte the host is still sending can end the hold early; a
  /// PL2303 family chip takes the class-shaped BREAK request PSTN
  /// reserves for it, 0xffff holding and zero ending.
  func breakRequests(on: Bool, coding: SerialLineCoding) -> [UsbSerialControl]? {
    switch dialect {
    case .acm:
      return nil
    case .cp210x:
      guard !breaklessPort else { return nil }
      return [
        UsbSerialControl(requestType: 0x41, request: 0x05, value: on ? 1 : 0, index: port)
      ]
    case .ftdi, .ftdi8u232am:
      let framing =
        UInt16(coding.dataBits) | UInt16(coding.parity.rawValue) << 8
        | UInt16(coding.stopBits.rawValue) << 11
      return [
        UsbSerialControl(
          requestType: 0x40, request: 4, value: framing | (on ? 0x4000 : 0),
          index: ftdiChannel ?? 0)
      ]
    case .ftdi8u232amOrB:
      return nil
    case .ch34x(let variant):
      // A chip without the register has no break control at all; the
      // driver never imitates one by corrupting the baud rate.
      guard variant == .full else { return nil }
      // The line control register as the coding has it, then the break
      // register below it: bit 0 low holds the line. While the hold
      // stands the transmitter is taken out of the line control
      // register; ending the hold puts the coding's own value back.
      var control: UInt16 = 0xc0 | UInt16(coding.dataBits - 5)
      if coding.stopBits == .two { control |= 0x04 }
      switch coding.parity {
      case .none: break
      case .odd: control |= 0x08
      case .even: control |= 0x18
      case .mark: control |= 0x28
      case .space: control |= 0x38
      }
      let lcr = on ? control & ~0x40 : control
      let breakRegister: UInt16 = on ? 0 : 1
      return [
        UsbSerialControl(
          requestType: 0x40, request: 0x9a, value: 0x1805,
          index: breakRegister | lcr << 8)
      ]
    case .pl2303:
      return [
        UsbSerialControl(requestType: 0x21, request: 0x23, value: on ? 0xffff : 0, index: port)
      ]
    }
  }

  // MARK: Rates

  /// How far a chip's rate may be from the one asked for, in thousandths:
  /// an asynchronous line tolerates about three percent between its ends.
  static let rateTolerance: UInt64 = 30

  static func close(_ actual: UInt64, to wanted: UInt32) -> Bool {
    let wanted = UInt64(wanted)
    let apart = actual > wanted ? actual - wanted : wanted - actual
    return apart * 1000 <= wanted * rateTolerance
  }

  /// The divisor an FT8U232AM is given for a rate: its fraction encoding
  /// has +1/8 only for an exact eighth, +1/4 below a half and +1/2 at or
  /// above one, with a remainder of 7/8 rounded up to the next whole
  /// divisor. Nil when no divisor comes close enough.
  static func ftdi8u232amDivisor(bitsPerSecond rate: UInt32) -> UInt32? {
    guard rate > 0 else { return nil }
    var scaled = (24_000_000 + UInt64(rate) / 2) / UInt64(rate)
    if scaled < 8 { scaled = 8 }
    if scaled & 7 == 7 { scaled += 1 }
    let whole = scaled >> 3, remainder = scaled & 7
    guard whole <= 0x3fff else { return nil }
    let fraction: UInt64 = remainder == 1 ? 1 : remainder >= 4 ? 4 : remainder != 0 ? 2 : 0
    let encoded = UInt32(whole)
      | (fraction == 1 ? 0xc000 : fraction == 4 ? 0x4000 : fraction == 2 ? 0x8000 : 0)
    let divisor = scaled == 8 ? 0 : encoded
    let actualScaled = whole * 8 + fraction
    guard actualScaled != 0, close(24_000_000 / actualScaled, to: rate) else { return nil }
    return divisor
  }

  /// The divisor an FTDI chip is given for a rate, as its baud rate
  /// request takes it (AN232B-05): bits 0 to 13 the whole divisor, bits 14
  /// to 16 a code for the eighths, bit 17 the FT232H's 120 MHz clock. Nil
  /// when no divisor comes close enough.
  static func ftdiDivisor(bitsPerSecond rate: UInt32, highSpeed: Bool) -> UInt32? {
    guard rate > 0 else { return nil }
    // The codes of 0/8 to 7/8.
    let eighths: [UInt32] = [0, 3, 2, 4, 1, 5, 6, 7]
    // The clock a divisor of one gives, times eight: 3 MHz, or 12 MHz
    // from the high speed chips' 120 MHz clock, which they use for every
    // rate it reaches.
    let fast = highSpeed && rate >= 1200
    let clock: UInt64 = fast ? 96_000_000 : 24_000_000
    var scaled = (clock + UInt64(rate) / 2) / UInt64(rate)
    // Below one, only 1 and 1.5 are divisors (the fastest rates).
    if scaled < 8 { scaled = 8 }
    if scaled > 8, scaled < 16 { scaled = scaled < 10 ? 8 : scaled < 14 ? 12 : 16 }
    guard scaled >> 3 <= 0x3fff, close(clock / scaled, to: rate) else { return nil }
    var divisor = UInt32(scaled >> 3) | eighths[Int(scaled & 7)] << 14
    // The chip's two special values: 0 is a divisor of 1, 1 is 1.5.
    if scaled == 8 { divisor = 0 } else if scaled == 12 { divisor = 1 }
    return fast ? divisor | 1 << 17 : divisor
  }

  /// The four rate bytes of a PL2303 line coding. Rates the family names
  /// directly are little-endian; other rates use the divisor encoding
  /// with bit 31 set. Nil when the release cannot reach the rate within
  /// the tolerance of an asynchronous line, or the rate is above its
  /// ceiling.
  static func pl2303Rate(bitsPerSecond rate: UInt32, variant: PL2303Variant) -> [UInt8]? {
    guard rate > 0 else { return nil }
    let maximum: UInt32
    switch variant {
    case .h: maximum = 1_228_800
    case .hx(let hxd): maximum = hxd ? 12_000_000 : 6_000_000
    case .ta: maximum = 6_000_000
    case .tb, .hxn: maximum = 12_000_000
    case .mp: maximum = 24_000_000
    case .gtOrTa: return nil
    }
    guard rate <= maximum else { return nil }
    func direct(_ value: UInt32) -> [UInt8] {
      [
        UInt8(value & 0xff), UInt8(value >> 8 & 0xff), UInt8(value >> 16 & 0xff),
        UInt8(value >> 24),
      ]
    }
    if variant == .hxn || variant == .mp { return direct(rate) }
    // The direct rates the older encoding has. A requested rate not among
    // them is divided down from the chip's 384 MHz baseline.
    let directRates: [UInt32] = [
      75, 150, 300, 600, 1200, 1800, 2400, 3600, 4800, 7200, 9600, 14_400, 19_200,
      28_800, 38_400, 57_600, 115_200, 230_400, 460_800, 614_400, 921_600, 1_228_800,
      2_457_600, 3_000_000, 6_000_000,
    ]
    if directRates.contains(rate) { return direct(rate) }
    let baseline: UInt64 = 384_000_000
    var mantissa = max(baseline / UInt64(rate), 1)
    var exponent: UInt64 = 0
    var bytes: [UInt8]
    var actual: UInt64
    if variant == .ta || variant == .tb {
      // TB: rate = baseline / (mantissa * 2^exponent), with eleven
      // mantissa bits and a four-bit exponent split over bytes 1 and 2.
      while mantissa >= 2048, exponent < 15 {
        mantissa >>= 1
        exponent += 1
      }
      if mantissa >= 2048 { mantissa = 2047 }
      bytes = [
        UInt8(mantissa & 0xff),
        UInt8((exponent & ~1) << 4 | mantissa >> 8),
        UInt8(exponent & 1), 0x80,
      ]
      actual = (baseline / mantissa) >> exponent
    } else {
      // H, HX and HXD: rate = baseline / (mantissa * 4^exponent), with
      // nine mantissa bits and a three-bit exponent.
      while mantissa >= 512, exponent < 7 {
        mantissa >>= 2
        exponent += 1
      }
      if mantissa >= 512 { mantissa = 511 }
      bytes = [
        UInt8(mantissa & 0xff), UInt8(exponent << 1 | mantissa >> 8), 0, 0x80,
      ]
      actual = (baseline / mantissa) >> (exponent * 2)
    }
    guard close(actual, to: rate) else { return nil }
    return bytes
  }

  /// The CH34x's rate registers for a rate, as one word: the divisor
  /// register (256 less the divisor) above the prescaler register (bits 0
  /// and 1 the prescaler, bit 2 the undivided clock). The rate is 48 MHz
  /// over 2^(12 - 3 * prescaler - bit 2) over the divisor. Nil when no
  /// setting comes close enough. On the limited variant the undivided
  /// clock exists only with the fastest prescaler; below it the lower
  /// base clock is required.
  static func ch34xDivisor(bitsPerSecond rate: UInt32, limitedPrescaler: Bool = false) -> UInt16? {
    guard rate > 0 else { return nil }
    var best: (apart: UInt64, word: UInt16)?
    for prescaler in 0...3 {
      for undivided in 0...1 {
        if limitedPrescaler, prescaler < 3, undivided == 1 { continue }
        let step = UInt64(1) << UInt64(12 - 3 * prescaler - undivided)
        let ideal = (48_000_000 + step * UInt64(rate) / 2) / (step * UInt64(rate))
        // With the undivided clock the chip takes divisors from 9 only.
        let range: ClosedRange<UInt64> = undivided == 1 ? 9...255 : 2...256
        let divisor = min(max(ideal, range.lowerBound), range.upperBound)
        let actual = 48_000_000 / (step * divisor)
        let apart = actual > UInt64(rate) ? actual - UInt64(rate) : UInt64(rate) - actual
        // Of equally near settings the divided clock is kept: the
        // receiver samples more often.
        if best == nil || apart < best!.apart {
          best = (apart, UInt16(256 - divisor) << 8 | UInt16(undivided << 2 | prescaler))
        }
      }
    }
    guard let best, best.apart * 1000 <= UInt64(rate) * rateTolerance else { return nil }
    return best.word
  }

  // MARK: What the chip tells

  /// The CP210x `GET_MDMSTS` request for this function's port (AN571).
  /// The answer has the modem input lines but no UART error evidence.
  func cp210xStatusRequest() -> UsbSerialControl {
    UsbSerialControl(requestType: 0xc1, request: 0x08, index: port, inputLength: 1)
  }

  /// What a chip said of its input lines.
  struct LineReport: Equatable {
    var levels: SerialSignals = []
    var ring = false
    var occurred: SerialSignals = []
  }

  /// Takes the status bytes off an FTDI transfer: every packet of the
  /// endpoint starts with the modem status and the line status
  /// (AN232B-04). Returns the data, and what the last packet said of the
  /// lines with every error any packet reported.
  func ftdiReceived(_ transfer: [UInt8]) -> (bytes: [UInt8], report: LineReport?) {
    let packet = Int(bulkIn.maxPacketBytes)
    var bytes: [UInt8] = []
    bytes.reserveCapacity(transfer.count)
    var report: LineReport?
    var at = 0
    while at + 2 <= transfer.count {
      let end = min(transfer.count, at + packet)
      var told = report ?? LineReport()
      // Modem status: bit 5 DSR, bit 6 RI, bit 7 the carrier.
      told.levels = []
      if transfer[at] & 0x20 != 0 { told.levels.insert(.dataSetReady) }
      if transfer[at] & 0x80 != 0 { told.levels.insert(.carrierDetect) }
      told.ring = transfer[at] & 0x40 != 0
      // Line status: overrun, parity, framing, break.
      if transfer[at + 1] & 0x02 != 0 { told.occurred.insert(.overrun) }
      if transfer[at + 1] & 0x04 != 0 { told.occurred.insert(.parityError) }
      if transfer[at + 1] & 0x08 != 0 { told.occurred.insert(.framingError) }
      if transfer[at + 1] & 0x10 != 0 { told.occurred.insert(.breakReceived) }
      report = told
      bytes += transfer[at + 2..<end]
      at = end
    }
    return (bytes, report)
  }

  /// What one CP210x `GET_MDMSTS` byte says: bit 5 DSR, bit 6 RI and
  /// bit 7 the carrier. CTS, which the byte also carries, has no
  /// serial-port signal here and is left out.
  func cp210xStatus(_ byte: UInt8) -> LineReport {
    var report = LineReport()
    if byte & 0x20 != 0 { report.levels.insert(.dataSetReady) }
    if byte & 0x80 != 0 { report.levels.insert(.carrierDetect) }
    report.ring = byte & 0x40 != 0
    return report
  }

  /// What a packet of a PL2303's interrupt endpoint says in its ninth
  /// byte: the modem lines below the UART errors. CTS has no serial-port
  /// signal here and is left out.
  func pl2303Status(_ packet: [UInt8]) -> LineReport? {
    guard packet.count >= 9 else { return nil }
    let status = packet[8]
    var report = LineReport()
    if status & 0x01 != 0 { report.levels.insert(.carrierDetect) }
    if status & 0x02 != 0 { report.levels.insert(.dataSetReady) }
    report.ring = status & 0x08 != 0
    if status & 0x04 != 0 { report.occurred.insert(.breakReceived) }
    if status & 0x10 != 0 { report.occurred.insert(.framingError) }
    if status & 0x20 != 0 { report.occurred.insert(.parityError) }
    if status & 0x40 != 0 { report.occurred.insert(.overrun) }
    return report
  }

  /// What a packet of the CH34x's interrupt endpoint says: its third byte
  /// has DSR in bit 1, RI in bit 2 and the carrier in bit 3, all inverted.
  func ch34xStatus(_ packet: [UInt8]) -> LineReport? {
    guard packet.count >= 4 else { return nil }
    let lines = ~packet[2]
    var report = LineReport()
    if lines & 0x02 != 0 { report.levels.insert(.dataSetReady) }
    if lines & 0x08 != 0 { report.levels.insert(.carrierDetect) }
    report.ring = lines & 0x04 != 0
    return report
  }
}
