import Foundation

/// An IPv6 overlay address inside a mesh.
///
/// Devices are meant to be reached by ``MeshName``, never by these
/// addresses — the address is plumbing for WireGuard's AllowedIPs and the
/// route table. The mesh is IPv6 only, overlay and underlay alike: the
/// default pool, `fd6d:6573:6800::/48`, is a unique local (RFC 4193) prefix
/// whose global ID spells "mesh", so it never collides with Tailscale's
/// `fd7a:115c:a1e0::/48` or routable space.
public struct MeshAddress: Sendable, Hashable, Codable, Comparable, CustomStringConvertible {
  /// The address's high and low 64 bits, network order: `fd6d:6573:6800::2`
  /// is `(0xFD6D_6573_6800_0000, 2)`.
  public let high: UInt64
  public let low: UInt64

  public init(high: UInt64, low: UInt64) {
    self.high = high
    self.low = low
  }

  /// The 16 bytes as they appear in a packet header.
  public init?(bytes: some Collection<UInt8>) {
    guard bytes.count == 16 else { return nil }
    var high: UInt64 = 0, low: UInt64 = 0
    for (index, byte) in bytes.enumerated() {
      if index < 8 { high = high << 8 | UInt64(byte) } else { low = low << 8 | UInt64(byte) }
    }
    self.init(high: high, low: low)
  }

  /// Parses RFC 4291 text: eight groups of up to four hex digits, with one
  /// `::` standing for a run of zero groups. Embedded IPv4 is not accepted.
  public init?(_ text: some StringProtocol) {
    let halves = text.split(separator: "::", maxSplits: 1, omittingEmptySubsequences: false)
      .map { String($0) }
    guard halves.count <= 2, !text.contains(":::") else { return nil }
    func groups(_ part: String) -> [UInt16]? {
      guard !part.isEmpty else { return [] }
      var result: [UInt16] = []
      for group in part.split(separator: ":", omittingEmptySubsequences: false) {
        guard (1 ... 4).contains(group.count), let value = UInt16(group, radix: 16) else { return nil }
        result.append(value)
      }
      return result
    }
    guard let head = groups(halves[0]) else { return nil }
    var all: [UInt16]
    if halves.count == 2 {
      guard let tail = groups(halves[1]), head.count + tail.count <= 7 else { return nil }
      all = head + [UInt16](repeating: 0, count: 8 - head.count - tail.count) + tail
    } else {
      guard head.count == 8 else { return nil }
      all = head
    }
    let high = all[0 ..< 4].reduce(UInt64(0)) { $0 << 16 | UInt64($1) }
    let low = all[4 ..< 8].reduce(UInt64(0)) { $0 << 16 | UInt64($1) }
    self.init(high: high, low: low)
  }

  /// The 16 bytes in network order.
  public var bytes: [UInt8] {
    (0 ..< 8).map { UInt8(truncatingIfNeeded: high >> (56 - 8 * $0)) }
      + (0 ..< 8).map { UInt8(truncatingIfNeeded: low >> (56 - 8 * $0)) }
  }

  /// The eight 16-bit groups.
  public var groups: [UInt16] {
    (0 ..< 4).map { UInt16(truncatingIfNeeded: high >> (48 - 16 * $0)) }
      + (0 ..< 4).map { UInt16(truncatingIfNeeded: low >> (48 - 16 * $0)) }
  }

  /// RFC 5952 canonical text: lowercase, no leading zeros, the longest run
  /// of two or more zero groups (the first, on a tie) as `::`.
  public var description: String {
    let groups = groups
    var bestStart = -1, bestLength = 0, runStart = -1
    for index in 0 ... 8 {
      if index < 8, groups[index] == 0 {
        if runStart < 0 { runStart = index }
      } else if runStart >= 0 {
        if index - runStart > bestLength { bestStart = runStart; bestLength = index - runStart }
        runStart = -1
      }
    }
    func hex(_ range: Range<Int>) -> String {
      groups[range].map { String($0, radix: 16) }.joined(separator: ":")
    }
    guard bestLength >= 2 else { return hex(0 ..< 8) }
    return hex(0 ..< bestStart) + "::" + hex(bestStart + bestLength ..< 8)
  }

  public static func < (lhs: MeshAddress, rhs: MeshAddress) -> Bool {
    (lhs.high, lhs.low) < (rhs.high, rhs.low)
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.singleValueContainer()
    let text = try container.decode(String.self)
    guard let address = MeshAddress(text) else {
      throw DecodingError.dataCorruptedError(
        in: container, debugDescription: "invalid overlay address \(text)")
    }
    self = address
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.singleValueContainer()
    try container.encode(description)
  }
}

/// A CIDR prefix: an overlay or external-route network range.
public struct IPPrefix: Sendable, Hashable, Codable, CustomStringConvertible {
  public var network: MeshAddress
  public var prefixLength: Int

  /// Masks `network` down to `prefixLength` bits.
  public init(network: MeshAddress, prefixLength: Int) {
    let length = min(max(prefixLength, 0), 128)
    let mask = Self.mask(length)
    self.network = MeshAddress(high: network.high & mask.high, low: network.low & mask.low)
    self.prefixLength = length
  }

  /// `fd6d:6573:6800::/48`.
  public init?(cidr: String) {
    let parts = cidr.split(separator: "/")
    guard parts.count == 2, let address = MeshAddress(parts[0]),
      let length = Int(parts[1]), (0 ... 128).contains(length)
    else { return nil }
    self.init(network: address, prefixLength: length)
  }

  public var description: String { "\(network)/\(prefixLength)" }

  public func contains(_ address: MeshAddress) -> Bool {
    let mask = Self.mask(prefixLength)
    return address.high & mask.high == network.high && address.low & mask.low == network.low
  }

  /// Whether any address lives in both prefixes — federation uses it to
  /// reject partners whose pools would collide in the merged mesh.
  public func overlaps(_ other: IPPrefix) -> Bool {
    contains(other.network) || other.contains(network)
  }

  /// The netmask of a prefix length, as high and low halves.
  static func mask(_ length: Int) -> (high: UInt64, low: UInt64) {
    func half(_ bits: Int) -> UInt64 { bits <= 0 ? 0 : bits >= 64 ? .max : UInt64.max << (64 - bits) }
    return (half(length), half(length - 64))
  }
}

/// Hands out overlay addresses from the mesh pool. Hosted by the
/// control plane's peer registry.
public struct AddressAllocator: Sendable {
  public let pool: IPPrefix
  /// Offset 0 is the network (the subnet-router anycast address) and 1
  /// the reserved control-plane address, so allocation starts at 2.
  private var nextOffset: UInt64 = 2
  private var inUse: Set<UInt64> = [0, 1]

  public static let defaultPool = IPPrefix(cidr: "fd6d:6573:6800::/48")!

  public init(pool: IPPrefix = AddressAllocator.defaultPool) {
    self.pool = pool
  }

  /// How many addresses the allocator can hand out: the pool's host bits,
  /// capped at 2⁶⁴ since offsets live in the low half.
  public var hostCapacity: UInt64 {
    let hostBits = 128 - pool.prefixLength
    return hostBits >= 64 ? .max : (1 << UInt64(hostBits))
  }

  /// Allocates the next free address, skipping values already claimed.
  /// Recycled addresses are not reused until the pool wraps.
  public mutating func allocate() -> MeshAddress? {
    guard nextOffset < hostCapacity else { return nil }
    while inUse.contains(nextOffset) {
      nextOffset += 1
      guard nextOffset < hostCapacity else { return nil }
    }
    inUse.insert(nextOffset)
    defer { nextOffset += 1 }
    return MeshAddress(high: pool.network.high, low: pool.network.low | nextOffset)
  }

  /// Records an address allocated outside this allocator (e.g. loaded from
  /// a persisted registry snapshot).
  public mutating func markUsed(_ address: MeshAddress) {
    inUse.insert(offset(of: address))
  }

  /// Returns an address to the pool.
  public mutating func release(_ address: MeshAddress) {
    inUse.remove(offset(of: address))
  }

  private func offset(of address: MeshAddress) -> UInt64 {
    address.low & ~pool.network.low
  }
}
