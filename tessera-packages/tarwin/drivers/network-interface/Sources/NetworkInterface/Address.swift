/// A fixed 48-bit Ethernet-style hardware address.
///
/// The family carries station and destination addresses as values whose
/// length is part of their type. `rawValue` is the six octets in network
/// order packed into the low 48 bits: the first octet occupies bits 40...47
/// and the last octet bits 0...7. Values above that mask are not
/// representable, so an instance can never decode to five, seven or more
/// bytes.
public struct NetworkHardwareAddress: Equatable, Hashable, Sendable {
  public static let byteCount = 6
  private static let mask: UInt64 = 0x0000_ffff_ffff_ffff

  /// The broadcast address. Broadcast input always passes a receive filter;
  /// it is never valid as an interface's station address.
  public static let broadcast = NetworkHardwareAddress(uncheckedRawValue: mask)

  /// The packed network-order representation.
  public let rawValue: UInt64

  private init(uncheckedRawValue: UInt64) {
    rawValue = uncheckedRawValue
  }

  /// Packs a raw low-48-bit network-order value. Nil when bits outside the
  /// address width are present.
  public init?(rawValue: UInt64) {
    guard rawValue <= Self.mask else { return nil }
    self.rawValue = rawValue
  }

  /// Packs exactly six octets in network order. Nil for every other count.
  /// Group and all-zero octets are representable addresses; whether one may
  /// name a station is a separate admission question.
  public init?(bytes: [UInt8]) {
    guard bytes.count == Self.byteCount else { return nil }
    self.init(
      bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5])
  }

  /// Packs six octets in network order.
  public init(
    _ octet0: UInt8, _ octet1: UInt8, _ octet2: UInt8,
    _ octet3: UInt8, _ octet4: UInt8, _ octet5: UInt8
  ) {
    rawValue =
      UInt64(octet0) << 40 | UInt64(octet1) << 32 | UInt64(octet2) << 24
      | UInt64(octet3) << 16 | UInt64(octet4) << 8 | UInt64(octet5)
  }

  /// The six octets in network order.
  public var bytes: [UInt8] {
    var bytes: [UInt8] = []
    bytes.reserveCapacity(Self.byteCount)
    for shift in stride(from: 40, through: 0, by: -8) {
      bytes.append(UInt8(truncatingIfNeeded: rawValue >> shift))
    }
    return bytes
  }

  /// The first octet, whose low bit distinguishes group addresses.
  public var firstOctet: UInt8 { UInt8(truncatingIfNeeded: rawValue >> 40) }

  /// Whether the individual/group bit names a group address.
  public var isGroup: Bool { firstOctet & 1 != 0 }

  /// Whether all octets are zero. This is never a station address.
  public var isZero: Bool { rawValue == 0 }

  /// Whether this is the broadcast address.
  public var isBroadcast: Bool { rawValue == Self.mask }

  /// Whether the address may identify one interface station: an individual
  /// address and not all zero.
  public var isStation: Bool { !isGroup && !isZero }
}

extension NetworkHardwareAddress: CustomStringConvertible {
  /// Canonical lowercase colon-separated octets.
  public var description: String {
    bytes.map { byte in
      let text = String(byte, radix: 16)
      return byte < 16 ? "0" + text : text
    }.joined(separator: ":")
  }
}
