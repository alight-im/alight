import SmartCardDevice
import TarwinDeviceKit

// USB Integrated Circuit Card Interface Devices (CCID) 1.1 (USB-IF, 2005):
// an interface of the smart card class (0x0B) with a bulk endpoint each
// way, usually an interrupt endpoint that tells of cards coming and going,
// and a class descriptor (type 0x21, 54 bytes) that says what the reader
// does by itself and what it leaves to the host.

/// How much of a card's protocol the reader carries (dwFeatures, the
/// level of exchange).
public enum UsbCcidExchangeLevel: Equatable, Sendable {
  /// The host sends single characters; the reader knows no protocol.
  case character
  /// The host sends the protocol's units: T=0 commands, T=1 blocks.
  case tpdu
  /// The host sends APDUs of the short lengths.
  case shortAPDU
  /// The host sends APDUs of any length, in pieces when they are long.
  case extendedAPDU
}

/// What a configuration descriptor says about one CCID interface.
public struct UsbCcidFunction: Equatable, Sendable {
  public let interface: UInt8
  public let setting: UInt8
  public let bulkIn: UsbEndpointDescription
  public let bulkOut: UsbEndpointDescription
  /// Where the reader tells of slot changes; some readers have none.
  public let interruptIn: UsbEndpointDescription?
  /// bMaxSlotIndex + 1.
  public let slots: Int
  /// bPowerSelect values the reader can apply, lowest voltage first:
  /// 3 is 1.8 V, 2 is 3 V, 1 is 5 V.
  public let voltages: [UInt8]
  /// dwProtocols: the protocols the reader speaks.
  public let protocols: Set<SmartCardProtocol>
  /// dwMaxIFSD: the longest T=1 information field the reader takes.
  public let maxIFSD: Int
  /// dwFeatures as the reader gave them.
  public let features: UInt32
  /// dwMaxCCIDMessageLength: header and data of the longest message.
  public let maxMessageBytes: Int
  public let level: UsbCcidExchangeLevel
  /// bPINSupport: the reader's keypad carries PIN verification.
  public let pinVerification: Bool
  /// bPINSupport: the reader's keypad carries PIN modification.
  public let pinModification: Bool
  /// wLcdLayout: lines and characters of the reader's message display,
  /// zero when it has none.
  public let lcdLines: Int
  public let lcdColumns: Int

  public static let interfaceClass: UInt8 = 0x0b
  static let classDescriptor: UInt8 = 0x21
  static let classDescriptorBytes = 54

  /// The reader sets the card's parameters from its answer to reset.
  public var configuresParameters: Bool { features & 0x02 != 0 }
  /// The reader chooses the card's voltage.
  public var selectsVoltage: Bool { features & 0x08 != 0 }
  /// The reader negotiates protocol and speed with the card.
  public var negotiatesParameters: Bool { features & 0xc0 != 0 }
  /// The reader tells a T=1 card its information field size.
  public var negotiatesIFSD: Bool { features & 0x400 != 0 }

  /// The interfaces a session for this function has to hold.
  public var interfaces: Set<UInt8> { [interface] }

  /// The function on interface `interface`. `descriptors` are the
  /// configuration's bytes as the device sent them. Nil when the interface
  /// is no CCID interface, lacks a bulk endpoint either way or has no
  /// usable class descriptor.
  public init?(
    configuration: UsbConfigurationDescription, descriptors: [UInt8], interface: UInt8
  ) {
    guard
      let setting = configuration.interfaces.first(where: {
        $0.number == interface && $0.interfaceClass == Self.interfaceClass
      }),
      let input = setting.endpoints.first(where: { $0.isInput && $0.transferType == .bulk }),
      let output = setting.endpoints.first(where: { !$0.isInput && $0.transferType == .bulk }),
      input.maxPacketBytes > 0, output.maxPacketBytes > 0,
      let bytes = Self.classDescriptor(
        in: descriptors, interface: interface, setting: setting.alternateSetting)
    else { return nil }
    func word(_ at: Int) -> UInt32 {
      UInt32(bytes[at]) | UInt32(bytes[at + 1]) << 8 | UInt32(bytes[at + 2]) << 16
        | UInt32(bytes[at + 3]) << 24
    }
    self.interface = interface
    self.setting = setting.alternateSetting
    bulkIn = input
    bulkOut = output
    interruptIn = setting.endpoints.first {
      $0.isInput && $0.transferType == .interrupt && $0.maxPacketBytes > 0
    }
    slots = Int(bytes[4]) + 1
    var voltages: [UInt8] = []
    if bytes[5] & 4 != 0 { voltages.append(3) }
    if bytes[5] & 2 != 0 { voltages.append(2) }
    if bytes[5] & 1 != 0 { voltages.append(1) }
    self.voltages = voltages
    var protocols: Set<SmartCardProtocol> = []
    if word(6) & 1 != 0 { protocols.insert(.t0) }
    if word(6) & 2 != 0 { protocols.insert(.t1) }
    self.protocols = protocols
    maxIFSD = Int(min(word(28), 254))
    features = word(40)
    maxMessageBytes = Int(min(word(44), 1 << 20))
    pinVerification = bytes[52] & 1 != 0
    pinModification = bytes[52] & 2 != 0
    // wLcdLayout is a little-endian word of (lines << 8) | columns.
    lcdLines = Int(bytes[51])
    lcdColumns = Int(bytes[50])
    switch features & 0x0007_0000 {
    case 0: level = .character
    case 0x0001_0000: level = .tpdu
    case 0x0002_0000: level = .shortAPDU
    case 0x0004_0000: level = .extendedAPDU
    default: return nil
    }
    // A message is a header and at least a byte; a reader that speaks no
    // protocol or powers no card is none.
    guard maxMessageBytes > UsbCcidMessage.headerBytes, !protocols.isEmpty,
      !voltages.isEmpty || features & 0x08 != 0
    else { return nil }
  }

  /// The class descriptor of a setting. Readers put it after the
  /// interface descriptor or, the older ones, after the endpoints.
  private static func classDescriptor(in bytes: [UInt8], interface: UInt8, setting: UInt8)
    -> [UInt8]?
  {
    var at = 0
    var within = false
    while at + 2 <= bytes.count {
      let length = Int(bytes[at])
      guard length >= 2, at + length <= bytes.count else { return nil }
      let kind = bytes[at + 1]
      if kind == 4, length >= 9 {
        within = bytes[at + 2] == interface && bytes[at + 3] == setting
      } else if kind == classDescriptor, within, length >= classDescriptorBytes {
        return Array(bytes[at..<at + length])
      }
      at += length
    }
    return nil
  }

  /// Every CCID interface of a configuration, by interface number.
  public static func functions(configuration: UsbConfigurationDescription, descriptors: [UInt8])
    -> [UsbCcidFunction]
  {
    var seen: Set<UInt8> = []
    var found: [UsbCcidFunction] = []
    for interface in configuration.interfaces {
      guard seen.insert(interface.number).inserted,
        let function = UsbCcidFunction(
          configuration: configuration, descriptors: descriptors, interface: interface.number)
      else { continue }
      found.append(function)
    }
    return found
  }
}

/// A CCID message (CCID 1.1 sections 6.1 and 6.2): ten bytes of header and
/// the data they count.
public struct UsbCcidMessage: Equatable, Sendable {
  public static let headerBytes = 10

  public enum Kind: UInt8, Sendable {
    // Host to reader.
    case setParameters = 0x61, powerOn = 0x62, powerOff = 0x63, getSlotStatus = 0x65
    case getParameters = 0x6c, transferBlock = 0x6f, abort = 0x72, secure = 0x69
    // Reader to host.
    case dataBlock = 0x80, slotStatus = 0x81, parameters = 0x82
  }

  public var kind: UInt8
  public var slot: UInt8
  public var sequence: UInt8
  /// The three bytes each message uses its own way.
  public var specific: (UInt8, UInt8, UInt8)
  public var data: [UInt8]

  public static func == (left: UsbCcidMessage, right: UsbCcidMessage) -> Bool {
    left.kind == right.kind && left.slot == right.slot && left.sequence == right.sequence
      && left.specific == right.specific && left.data == right.data
  }

  public init(
    kind: UInt8, slot: UInt8, sequence: UInt8, specific: (UInt8, UInt8, UInt8) = (0, 0, 0),
    data: [UInt8] = []
  ) {
    self.kind = kind
    self.slot = slot
    self.sequence = sequence
    self.specific = specific
    self.data = data
  }

  public var bytes: [UInt8] {
    let count = UInt32(data.count)
    return [
      kind, UInt8(count & 0xff), UInt8(count >> 8 & 0xff), UInt8(count >> 16 & 0xff),
      UInt8(count >> 24), slot, sequence, specific.0, specific.1, specific.2,
    ] + data
  }

  /// How many bytes the message that begins with `header` has in all; nil
  /// while fewer than a header's bytes are there.
  public static func length(of header: some Collection<UInt8>) -> Int? {
    guard header.count >= headerBytes else { return nil }
    var count = 0
    for (index, byte) in header.dropFirst().prefix(4).enumerated() { count |= Int(byte) << (8 * index) }
    return headerBytes + count
  }

  /// The message that `bytes` are exactly.
  public init?(_ bytes: [UInt8]) {
    guard let length = Self.length(of: bytes), length == bytes.count else { return nil }
    kind = bytes[0]
    slot = bytes[5]
    sequence = bytes[6]
    specific = (bytes[7], bytes[8], bytes[9])
    data = Array(bytes[Self.headerBytes...])
  }

  // What a reader's answer says in its first two specific bytes (CCID 1.1
  // section 6.2.6).

  /// bmICCStatus: 0 a card with power, 1 a card without, 2 no card.
  public var cardStatus: UInt8 { specific.0 & 3 }
  /// bmCommandStatus: 0 done, 1 failed, 2 the card asked for more time.
  public var commandStatus: UInt8 { specific.0 >> 6 }
  /// bError, which says why when the command failed.
  public var error: UInt8 { specific.1 }
}

/// What the reader sends on its interrupt endpoint (CCID 1.1 section 6.3).
public enum UsbCcidNotification: Equatable, Sendable {
  /// RDR_to_PC_NotifySlotChange: for each slot, whether a card is there
  /// and whether that changed since the last notification.
  case slotChange([(present: Bool, changed: Bool)])
  /// RDR_to_PC_HardwareError: the slot, and the reader's code.
  case hardwareError(slot: UInt8, code: UInt8)

  public static func == (left: UsbCcidNotification, right: UsbCcidNotification) -> Bool {
    switch (left, right) {
    case (.slotChange(let a), .slotChange(let b)):
      return a.count == b.count
        && zip(a, b).allSatisfy { $0.present == $1.present && $0.changed == $1.changed }
    case (.hardwareError(let a, let b), .hardwareError(let c, let d)): return a == c && b == d
    default: return false
    }
  }

  /// Nil for bytes that are neither; slots the bytes do not reach are
  /// left out.
  public init?(_ bytes: [UInt8], slots: Int) {
    guard let kind = bytes.first else { return nil }
    switch kind {
    case 0x50:
      var states: [(present: Bool, changed: Bool)] = []
      for slot in 0..<slots {
        let at = 1 + slot / 4
        guard at < bytes.count else { break }
        let bits = bytes[at] >> UInt8(2 * (slot % 4))
        states.append((bits & 1 != 0, bits & 2 != 0))
      }
      guard !states.isEmpty else { return nil }
      self = .slotChange(states)
    case 0x51:
      guard bytes.count >= 4 else { return nil }
      self = .hardwareError(slot: bytes[1], code: bytes[3])
    default: return nil
    }
  }
}
