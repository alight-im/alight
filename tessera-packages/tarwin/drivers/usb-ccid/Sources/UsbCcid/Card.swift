import SmartCardDevice

// What ISO/IEC 7816-3 and 7816-4 say of a card, as far as a reader that
// leaves the protocol to the host needs it: the answer to reset, the
// shapes of a command APDU, and the blocks of T=1.

/// A card's answer to reset (ISO/IEC 7816-3 section 8).
public struct SmartCardAnswerToReset: Equatable, Sendable {
  /// TS said the inverse convention.
  public let inverseConvention: Bool
  /// The protocols the card offers, in its order; T=0 when it names none.
  public let offered: [SmartCardProtocol]
  /// TA1: the clock rate conversion and baud rate adjustment the card
  /// can go up to; 0x11, the default, when it sent none.
  public let speed: UInt8
  /// TA2, when the card is in specific mode: it speaks only the protocol
  /// TA2 names.
  public let specificMode: UInt8?
  /// TC1: extra guard time.
  public let guardTime: UInt8
  /// TC2: the waiting time integer of T=0.
  public let waitingInteger: UInt8
  /// The first TA for T=1: the card's information field size.
  public let informationFieldSize: UInt8
  /// The first TB for T=1: block and character waiting time integers.
  public let waitingIntegers: UInt8
  /// The first TC for T=1, bit 0: blocks end in a CRC, not an LRC.
  public let usesCRC: Bool

  /// Nil for bytes that are no answer to reset: cut short, with a wrong
  /// check byte, or without the first byte's two possible values.
  public init?(_ bytes: [UInt8]) {
    guard bytes.count >= 2, bytes[0] == 0x3b || bytes[0] == 0x3f else { return nil }
    inverseConvention = bytes[0] == 0x3f
    var at = 1
    var indicator = bytes[at]
    let historical = Int(indicator & 0x0f)
    at += 1
    var offered: [SmartCardProtocol] = []
    var other = false
    var speed: UInt8 = 0x11
    var specificMode: UInt8?
    var guardTime: UInt8 = 0
    var waitingInteger: UInt8 = 10
    var fieldSize: UInt8 = 32
    var waitingIntegers: UInt8 = 0x4d
    var usesCRC = false
    var group = 1
    /// The protocol the group's bytes are for, from the TD before it.
    var current: UInt8 = 0
    var seenT1 = false
    var global = false
    while true {
      var values: [UInt8?] = [nil, nil, nil, nil]
      for index in 0..<4 where indicator & (0x10 << UInt8(index)) != 0 {
        guard at < bytes.count else { return nil }
        values[index] = bytes[at]
        at += 1
      }
      if group == 1 {
        if let value = values[0] { speed = value }
        if let value = values[2] { guardTime = value }
      } else if group == 2 {
        specificMode = values[0]
        if let value = values[2] { waitingInteger = value }
      } else if current == 1, !seenT1 {
        seenT1 = true
        if let value = values[0] { fieldSize = value }
        if let value = values[1] { waitingIntegers = value }
        if let value = values[2] { usesCRC = value & 1 != 0 }
      }
      guard let next = values[3] else { break }
      current = next & 0x0f
      switch current {
      case 0: if !offered.contains(.t0) { offered.append(.t0) }
      case 1: if !offered.contains(.t1) { offered.append(.t1) }
      case 15: global = true  // global bytes, no protocol
      default: other = true
      }
      indicator = next
      group += 1
    }
    guard at + historical <= bytes.count else { return nil }
    at += historical
    // The check byte is there unless T=0 is all the card offers.
    let checked = other || global || offered.contains(.t1)
    if checked {
      guard at < bytes.count, bytes[1...at].reduce(0, ^) == 0 else { return nil }
    }
    if offered.isEmpty, !other { offered = [.t0] }
    guard !offered.isEmpty, fieldSize >= 1, fieldSize <= 254 else { return nil }
    self.offered = offered
    self.speed = speed
    self.specificMode = specificMode
    self.guardTime = guardTime
    self.waitingInteger = waitingInteger
    informationFieldSize = fieldSize
    self.waitingIntegers = waitingIntegers
    self.usesCRC = usesCRC
  }

  /// The protocol in force after the reset with nothing negotiated: the
  /// one of specific mode, else the first offered. Nil when specific mode
  /// names a protocol this driver has no name for.
  public var initialProtocol: SmartCardProtocol? {
    if let mode = specificMode { return SmartCardProtocol(rawValue: mode & 0x0f) }
    return offered.first
  }
}

/// A command APDU as ISO/IEC 7816-4 section 5.1 shapes it.
public struct SmartCardCommand: Equatable, Sendable {
  /// CLA, INS, P1, P2.
  public let header: [UInt8]
  public let data: [UInt8]
  /// How many response bytes are wanted at most; nil when none are.
  public let expected: Int?
  /// The lengths are written in the extended form.
  public let extended: Bool

  /// Nil for bytes that have none of the shapes.
  public init?(_ apdu: [UInt8]) {
    guard apdu.count >= 4 else { return nil }
    header = Array(apdu[..<4])
    let body = apdu.count - 4
    if body == 0 {
      data = []
      expected = nil
      extended = false
    } else if body == 1 {
      data = []
      expected = apdu[4] == 0 ? 256 : Int(apdu[4])
      extended = false
    } else if apdu[4] != 0 {
      let count = Int(apdu[4])
      guard body == 1 + count || body == 2 + count else { return nil }
      data = Array(apdu[5..<5 + count])
      expected = body == 2 + count ? (apdu[5 + count] == 0 ? 256 : Int(apdu[5 + count])) : nil
      extended = false
    } else {
      guard body >= 3 else { return nil }
      let count = Int(apdu[5]) << 8 | Int(apdu[6])
      extended = true
      if body == 3 {
        data = []
        expected = count == 0 ? 65536 : count
      } else {
        guard count > 0, body == 3 + count || body == 5 + count else { return nil }
        data = Array(apdu[7..<7 + count])
        if body == 5 + count {
          let wanted = Int(apdu[7 + count]) << 8 | Int(apdu[8 + count])
          expected = wanted == 0 ? 65536 : wanted
        } else {
          expected = nil
        }
      }
    }
  }
}

/// A T=1 block (ISO/IEC 7816-3 section 11.3).
public struct SmartCardBlock: Equatable, Sendable {
  public enum Kind: Equatable, Sendable {
    /// An information block: its number and whether more follow.
    case information(sequence: UInt8, more: Bool)
    /// A receive-ready block: the number of the block expected next, and
    /// the error it reports (0 none, 1 a check error, 2 another).
    case ready(sequence: UInt8, error: UInt8)
    /// A supervisory block: 0 resynchronize, 1 information field size,
    /// 2 abort, 3 waiting time extension; a request or its response.
    case supervisory(UInt8, response: Bool)
  }
  public let kind: Kind
  public let information: [UInt8]

  public init(_ kind: Kind, _ information: [UInt8] = []) {
    self.kind = kind
    self.information = information
  }

  private var control: UInt8 {
    switch kind {
    case .information(let sequence, let more): return (sequence & 1) << 6 | (more ? 0x20 : 0)
    case .ready(let sequence, let error): return 0x80 | (sequence & 1) << 4 | (error & 3)
    case .supervisory(let what, let response): return 0xc0 | (response ? 0x20 : 0) | (what & 3)
    }
  }

  /// The block as sent, to node address zero.
  public func bytes(crc: Bool) -> [UInt8] {
    let body = [0, control, UInt8(information.count)] + information
    return body + Self.check(body, crc: crc)
  }

  /// Nil for bytes that are no block whose check holds.
  public init?(_ bytes: [UInt8], crc: Bool) {
    let trailer = crc ? 2 : 1
    guard bytes.count >= 3 + trailer, bytes.count == 3 + Int(bytes[2]) + trailer, bytes[2] != 0xff
    else { return nil }
    let body = Array(bytes[..<(bytes.count - trailer)])
    guard Array(bytes[(bytes.count - trailer)...]) == Self.check(body, crc: crc) else { return nil }
    let control = bytes[1]
    information = Array(body[3...])
    if control & 0x80 == 0 {
      guard control & 0x1f == 0 else { return nil }
      kind = .information(sequence: control >> 6 & 1, more: control & 0x20 != 0)
    } else if control & 0x40 == 0 {
      guard control & 0x2c == 0, control & 3 != 3, information.isEmpty else { return nil }
      kind = .ready(sequence: control >> 4 & 1, error: control & 3)
    } else {
      guard control & 0x1c == 0 else { return nil }
      kind = .supervisory(control & 3, response: control & 0x20 != 0)
    }
  }

  /// The error detection code of a block's bytes: their exclusive or, or
  /// the 16-bit frame check sequence of ISO/IEC 13239, high byte first.
  static func check(_ body: [UInt8], crc: Bool) -> [UInt8] {
    guard crc else { return [body.reduce(0, ^)] }
    var value: UInt16 = 0xffff
    for byte in body {
      value ^= UInt16(byte)
      for _ in 0..<8 { value = value & 1 != 0 ? value >> 1 ^ 0x8408 : value >> 1 }
    }
    value = ~value
    return [UInt8(value >> 8), UInt8(value & 0xff)]
  }
}
