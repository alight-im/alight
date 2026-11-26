// Wire formats of the USB4 host interface and control channel (USB4
// specification, host interface and control packet chapters; layout cross
// checked against the kernel reference implementation's public headers).
//
// Control channel frames are big-endian on the wire, dword aligned, and end
// in a four-byte big-endian CRC32C of everything before it. Ring
// descriptors and host interface registers are little-endian.

@inline(__always) public func be32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
  UInt32(bytes[offset]) << 24 | UInt32(bytes[offset + 1]) << 16
    | UInt32(bytes[offset + 2]) << 8 | UInt32(bytes[offset + 3])
}

public func beWords(_ bytes: [UInt8], count: Int) -> [UInt32] {
  var out = [UInt32]()
  out.reserveCapacity(count)
  for index in 0..<count { out.append(be32(bytes, index * 4)) }
  return out
}

public func beBytes(_ words: [UInt32]) -> [UInt8] {
  var out = [UInt8]()
  out.reserveCapacity(words.count * 4)
  for word in words {
    out.append(UInt8(truncatingIfNeeded: word >> 24))
    out.append(UInt8(truncatingIfNeeded: word >> 16))
    out.append(UInt8(truncatingIfNeeded: word >> 8))
    out.append(UInt8(truncatingIfNeeded: word))
  }
  return out
}

/// CRC32C (Castagnoli), as the control channel appends it: init and final
/// complement, stored big-endian.
public enum Crc32c {
  public static let table: [UInt32] = {
    var table = [UInt32]()
    table.reserveCapacity(256)
    for byte in 0..<256 {
      var crc = UInt32(byte)
      for _ in 0..<8 {
        crc = crc & 1 != 0 ? crc >> 1 ^ 0x82f6_3b78 : crc >> 1
      }
      table.append(crc)
    }
    return table
  }()

  public static func checksum(_ bytes: [UInt8]) -> UInt32 {
    var crc: UInt32 = 0xffff_ffff
    for byte in bytes {
      crc = table[Int((crc ^ UInt32(byte)) & 0xff)] ^ crc >> 8
    }
    return ~crc
  }
}

// MARK: - Control channel packets

/// Control packet types, carried in the frame's start- and end-of-frame
/// fields of the control ring pair.
public enum Usb4PacketType: UInt32, Sendable {
  case read = 1
  case write = 2
  case error = 3
  case notifyAck = 4
  case event = 5
  case xdomainRequest = 6
  case xdomainResponse = 7
  case override = 8
  case reset = 9
}

/// Which configuration space of a router a read or write reaches.
public enum Usb4ConfigSpace: UInt32, Sendable {
  case hops = 0
  case port = 1
  case router = 2
  case counters = 3
}

public enum Usb4ConfigError: Sendable, Equatable {
  case portNotConnected
  case linkError
  case invalidConfigSpace
  case noSuchPort
  case ackPlugEvent
  case loop
  case hecError
  case flowControlError
  case lock
  case dpBandwidth
  case other(UInt32)

  public init(rawValue: UInt32) {
    switch rawValue {
    case 0: self = .portNotConnected
    case 1: self = .linkError
    case 2: self = .invalidConfigSpace
    case 4: self = .noSuchPort
    case 7: self = .ackPlugEvent
    case 8: self = .loop
    case 12: self = .hecError
    case 13: self = .flowControlError
    case 15: self = .lock
    case 32: self = .dpBandwidth
    default: self = .other(rawValue)
    }
  }

  public var rawValue: UInt32 {
    switch self {
    case .portNotConnected: return 0
    case .linkError: return 1
    case .invalidConfigSpace: return 2
    case .noSuchPort: return 4
    case .ackPlugEvent: return 7
    case .loop: return 8
    case .hecError: return 12
    case .flowControlError: return 13
    case .lock: return 15
    case .dpBandwidth: return 32
    case let .other(value): return value
    }
  }
}

/// A route string: up to six levels of port numbers, eight bits a level,
/// the host router at zero.
public struct Usb4Route: Equatable, Hashable, Sendable {
  public var raw: UInt64
  public init(raw: UInt64) { self.raw = raw & Self.mask }
  static let mask: UInt64 = 0x3f_ffff_ffff_ffff

  public static let host = Usb4Route(raw: 0)

  public var depth: Int {
    // The depth is the position of the highest nonzero byte of the low
    // 48 bits; zero for the host router.
    for level in stride(from: 5, through: 1, by: -1) {
      if raw >> (UInt64(level) * 8) & 0xff != 0 { return level + 1 }
    }
    return raw == 0 ? 0 : 1
  }

  /// The route of the router reached through `port` of this router.
  public func down(_ port: UInt8) -> Usb4Route {
    Usb4Route(raw: raw | UInt64(port) << (UInt64(depth) * 8))
  }

  /// The upstream router's route, and the port this router is reached
  /// through on it. Nil for the host router.
  public var up: (route: Usb4Route, port: UInt8)? {
    guard raw != 0 else { return nil }
    let level = depth - 1
    let port = UInt8(truncatingIfNeeded: raw >> (UInt64(level) * 8))
    return (Usb4Route(raw: raw & ~(UInt64(0xff) << (UInt64(level) * 8))), port)
  }
}

/// One control channel packet, payload decoded.
public enum Usb4Packet: Equatable, Sendable {
  /// A read request, or the answer to a write: header plus address only.
  case readRequest(route: Usb4Route, port: UInt8, space: Usb4ConfigSpace, offset: Int, length: Int, seq: UInt8)
  /// A write request, or the answer to a read: header, address and data.
  case writeRequest(route: Usb4Route, port: UInt8, space: Usb4ConfigSpace, offset: Int, length: Int, seq: UInt8, data: [UInt32])
  /// An error answer: the kind, the port that reported it, the pg field.
  case error(route: Usb4Route, error: Usb4ConfigError, port: UInt8, pg: UInt8)
  /// A hot-plug event from a port: adapter number and whether it is an unplug.
  case plugEvent(route: Usb4Route, port: UInt8, unplug: Bool)
  /// A router reset request.
  case reset(route: Usb4Route)
  /// Anything else, kept whole.
  case other(type: UInt32, words: [UInt32])

  /// The header's two dwords. Bit 31 of the first is set on replies.
  static func headerWords(_ route: Usb4Route) -> (UInt32, UInt32) {
    let hi = UInt32(truncatingIfNeeded: route.raw >> 32) & 0x3f_ffff
    return (hi, UInt32(truncatingIfNeeded: route.raw))
  }

  static func addressWord(port: UInt8, space: Usb4ConfigSpace, offset: Int, length: Int, seq: UInt8)
    -> UInt32
  {
    UInt32(offset & 0x1fff) | UInt32(length & 0x3f) << 13 | UInt32(port & 0x3f) << 19
      | space.rawValue << 25 | UInt32(seq & 3) << 27
  }

  /// The packet's big-endian dword payload, without the CRC.
  public var words: [UInt32] {
    switch self {
    case let .readRequest(route, port, space, offset, length, seq):
      let (hi, lo) = Self.headerWords(route)
      return [hi, lo, Self.addressWord(port: port, space: space, offset: offset, length: length, seq: seq)]
    case let .writeRequest(route, port, space, offset, length, seq, data):
      let (hi, lo) = Self.headerWords(route)
      return [hi, lo, Self.addressWord(port: port, space: space, offset: offset, length: length, seq: seq)]
        + data
    case let .error(route, error, port, pg):
      let (hi, lo) = Self.headerWords(route)
      return [hi, lo, error.rawValue & 0xff | UInt32(port & 0x3f) << 8 | UInt32(pg & 3) << 30]
    case let .plugEvent(route, port, unplug):
      let (hi, lo) = Self.headerWords(route)
      return [hi, lo, UInt32(port & 0x3f) | (unplug ? 1 << 31 : 0)]
    case let .reset(route):
      let (hi, lo) = Self.headerWords(route)
      return [hi, lo]
    case let .other(_, words):
      return words
    }
  }

  /// Decodes the payload words of a frame of the given type. Nil when the
  /// shape is not the type's own.
  public static func decode(type: UInt32, words: [UInt32]) -> Usb4Packet? {
    guard words.count >= 2 else { return nil }
    let route = Usb4Route(raw: UInt64(words[0] & 0x3f_ffff) << 32 | UInt64(words[1]))
    func address(_ word: UInt32) -> (port: UInt8, space: Usb4ConfigSpace, offset: Int, length: Int, seq: UInt8)? {
      let spaceRaw = word >> 25 & 3
      guard let space = Usb4ConfigSpace(rawValue: spaceRaw) else { return nil }
      return (
        UInt8(truncatingIfNeeded: word >> 19) & 0x3f, space,
        Int(word & 0x1fff), Int(word >> 13 & 0x3f), UInt8(truncatingIfNeeded: word >> 27) & 3
      )
    }
    switch Usb4PacketType(rawValue: type) {
    case .read:
      guard words.count == 3, let a = address(words[2]) else { return nil }
      return .readRequest(
        route: route, port: a.port, space: a.space, offset: a.offset, length: a.length, seq: a.seq)
    case .write:
      guard words.count >= 3, let a = address(words[2]) else { return nil }
      return .writeRequest(
        route: route, port: a.port, space: a.space, offset: a.offset, length: a.length, seq: a.seq,
        data: Array(words.dropFirst(3)))
    case .error:
      guard words.count == 3 else { return nil }
      let word = words[2]
      return .error(
        route: route, error: Usb4ConfigError(rawValue: word & 0xff),
        port: UInt8(truncatingIfNeeded: word >> 8) & 0x3f, pg: UInt8(truncatingIfNeeded: word >> 30) & 3)
    case .event:
      guard words.count == 3 else { return nil }
      return .plugEvent(
        route: route, port: UInt8(truncatingIfNeeded: words[2]) & 0x3f, unplug: words[2] & 1 << 31 != 0)
    case .reset:
      guard words.count == 2 else { return nil }
      return .reset(route: route)
    default:
      return .other(type: type, words: words)
    }
  }
}

// MARK: - Adapter types (port configuration space dword 2, low 24 bits)

public enum Usb4AdapterType: Sendable, Equatable {
  case inactive
  case lane
  case hostInterface
  case dpIn
  case dpOut
  case pcieDown
  case pcieUp
  case usb3Down
  case usb3Up
  case unknown(UInt32)

  public init(rawValue: UInt32) {
    switch rawValue {
    case 0x000000: self = .inactive
    case 0x000001: self = .lane
    case 0x000002: self = .hostInterface
    case 0x0e0101: self = .dpIn
    case 0x0e0102: self = .dpOut
    case 0x100101: self = .pcieDown
    case 0x100102: self = .pcieUp
    case 0x200101: self = .usb3Down
    case 0x200102: self = .usb3Up
    default: self = .unknown(rawValue)
    }
  }

  public var rawValue: UInt32 {
    switch self {
    case .inactive: return 0x000000
    case .lane: return 0x000001
    case .hostInterface: return 0x000002
    case .dpIn: return 0x0e0101
    case .dpOut: return 0x0e0102
    case .pcieDown: return 0x100101
    case .pcieUp: return 0x100102
    case .usb3Down: return 0x200101
    case .usb3Up: return 0x200102
    case let .unknown(value): return value
    }
  }
}
