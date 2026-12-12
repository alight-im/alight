/// Kernel-profile byte and address vocabulary (decision NET-036). Nothing in
/// this file allocates: packets are read through `PacketBytes`, a checked
/// view of memory the caller keeps alive, and written through
/// `PacketWriter`; an address is an inline value.

public enum IpFamily: Equatable, Sendable {
  case v4
  case v6
}

/// A read-only view of packet bytes. Every index is checked in every build,
/// so a parser working on a hostile packet can run off the view only into a
/// trap, never into neighbouring memory. The view does not own the bytes:
/// its creator keeps them alive and unchanged while the view is in use.
public struct PacketBytes {
  /// The memory the packet view spans. Zero-copy composition reads it
  /// directly; the view never outlives what it names.
  public let base: UnsafeRawBufferPointer

  public init(_ base: UnsafeRawBufferPointer) { self.base = base }

  public var count: Int { base.count }
  public var isEmpty: Bool { base.count == 0 }

  public subscript(index: Int) -> UInt8 {
    precondition(index >= 0 && index < base.count)
    // Invariant: `index` was just checked to lie inside `base`, which the
    // creator of this view keeps alive.
    return base.load(fromByteOffset: index, as: UInt8.self)
  }

  /// The `length` bytes starting at `start`, or nil when they do not lie
  /// inside this view.
  public func slice(_ start: Int, _ length: Int) -> PacketBytes? {
    guard start >= 0, length >= 0, start <= base.count, length <= base.count - start else {
      return nil
    }
    // Invariant: the range was just checked to lie inside `base`.
    return PacketBytes(UnsafeRawBufferPointer(rebasing: base[start..<start + length]))
  }

  /// The bytes from `start` to the end, or nil when `start` is outside.
  public func suffix(from start: Int) -> PacketBytes? { slice(start, base.count - start) }

  /// True when each of the `length` bytes at `start` is zero.
  public func isZero(_ start: Int, _ length: Int) -> Bool {
    var at = start
    while at < start + length {
      if self[at] != 0 { return false }
      at += 1
    }
    return true
  }

  /// True when both views hold the same bytes.
  public func equals(_ other: PacketBytes) -> Bool {
    guard count == other.count else { return false }
    var at = 0
    while at < count {
      if self[at] != other[at] { return false }
      at += 1
    }
    return true
  }
}

/// A write cursor over memory the caller owns. A write that does not fit
/// fails and leaves the cursor where it was; nothing is written past the end.
public struct PacketWriter {
  let base: UnsafeMutableRawBufferPointer
  public private(set) var count = 0

  public init(_ base: UnsafeMutableRawBufferPointer) { self.base = base }

  public var capacity: Int { base.count }
  public var remaining: Int { base.count - count }

  /// What has been written so far.
  public var written: PacketBytes {
    // Invariant: `count <= base.count` always.
    PacketBytes(UnsafeRawBufferPointer(rebasing: base[0..<count]))
  }

  public mutating func append(_ byte: UInt8) -> Bool {
    guard count < base.count else { return false }
    // Invariant: `count` was just checked to lie inside `base`.
    base.storeBytes(of: byte, toByteOffset: count, as: UInt8.self)
    count += 1
    return true
  }

  public mutating func append(word value: UInt16) -> Bool {
    guard remaining >= 2 else { return false }
    _ = append(UInt8(value >> 8))
    return append(UInt8(truncatingIfNeeded: value))
  }

  public mutating func append(long value: UInt32) -> Bool {
    guard remaining >= 4 else { return false }
    _ = append(word: UInt16(value >> 16))
    return append(word: UInt16(truncatingIfNeeded: value))
  }

  public mutating func append(_ bytes: PacketBytes) -> Bool {
    guard bytes.count <= remaining else { return false }
    if bytes.count > 0 {
      // Invariant: `bytes.count` bytes fit after `count` (checked above);
      // both regions are alive for the call. They may not overlap: a writer
      // never appends its own storage.
      base.baseAddress!.advanced(by: count).copyMemory(
        from: bytes.base.baseAddress!, byteCount: bytes.count)
      count += bytes.count
    }
    return true
  }

  /// Write `length` bytes directly into the unwritten suffix with a
  /// synchronous primitive, advancing only when that primitive reports the
  /// whole copy completed. The target never escapes this call. A false copy
  /// may have written a prefix into memory the writer still considers
  /// unwritten; the owner must discard or overwrite that unwritten region,
  /// exactly as fixed cork admission does when it refuses the fragment.
  public mutating func writeDirect(
    _ length: Int, write: (UnsafeMutableRawBufferPointer) -> Bool
  ) -> Bool {
    guard length >= 0, length <= remaining else { return false }
    // Invariant: `count + length <= base.count` was just checked.
    let target = UnsafeMutableRawBufferPointer(rebasing: base[count..<count + length])
    guard write(target) else { return false }
    count += length
    return true
  }

  public mutating func append(zeros length: Int) -> Bool {
    guard length >= 0, length <= remaining else { return false }
    var left = length
    while left > 0 {
      _ = append(0)
      left -= 1
    }
    return true
  }

  public mutating func append(_ address: NetAddress) -> Bool {
    guard address.count <= remaining else { return false }
    var at = 0
    while at < address.count {
      _ = append(address[at])
      at += 1
    }
    return true
  }

  /// Overwrite one already written byte.
  public mutating func set(_ index: Int, _ byte: UInt8) {
    precondition(index >= 0 && index < count)
    // Invariant: `index < count <= base.count`.
    base.storeBytes(of: byte, toByteOffset: index, as: UInt8.self)
  }

  /// Overwrite one already written 16-bit field in network order.
  public mutating func set(word index: Int, _ value: UInt16) {
    set(index, UInt8(value >> 8))
    set(index + 1, UInt8(truncatingIfNeeded: value))
  }
}

/// The 16-bit network-order field at `at`.
public func word(_ bytes: PacketBytes, _ at: Int) -> UInt32 {
  (UInt32(bytes[at]) << 8) | UInt32(bytes[at + 1])
}

/// The 32-bit network-order field at `at`.
public func long(_ bytes: PacketBytes, _ at: Int) -> UInt32 {
  word(bytes, at) << 16 | word(bytes, at + 2)
}

/// Internet checksum accumulation (RFC 1071) over `length` bytes at
/// `start`, continuing from `initial`. The result is folded to 17 bits; a
/// range that verifies sums to 0xffff.
public func sumBytes(_ bytes: PacketBytes, _ start: Int, _ length: Int, _ initial: UInt32) -> UInt32 {
  var sum = initial
  var index = start
  let end = start + length
  while index + 1 < end {
    sum += word(bytes, index)
    sum = (sum & 0xffff) + (sum >> 16)
    index += 2
  }
  if index < end { sum += UInt32(bytes[index]) << 8 }
  return (sum & 0xffff) + (sum >> 16)
}

/// Internet checksum accumulation over the logical concatenation of spans
/// that need not share an alignment boundary. RFC 1071's odd byte is the
/// high half of a word whose low half is the next nonempty span's first
/// byte; summing each span independently would move that byte to the wrong
/// half of the checksum word. The spans themselves stay where they are:
/// callers feed views of pinned or ring memory and nothing here copies.
public struct ConcatenatedChecksum {
  private var sum: UInt32 = 0
  private var carriedHigh: UInt8?

  public init() {}

  /// Add one span in wire order. Empty spans have no byte order and therefore
  /// neither consume nor change a carried high byte.
  public mutating func add(_ bytes: PacketBytes) {
    var index = 0
    if let high = carriedHigh, !bytes.isEmpty {
      sum += UInt32(high) << 8 | UInt32(bytes[0])
      sum = (sum & 0xffff) + (sum >> 16)
      carriedHigh = nil
      index = 1
    }
    while index + 1 < bytes.count {
      sum += UInt32(bytes[index]) << 8 | UInt32(bytes[index + 1])
      sum = (sum & 0xffff) + (sum >> 16)
      index += 2
    }
    if index < bytes.count { carriedHigh = bytes[index] }
  }

  /// The folded accumulation, including a final odd byte padded with zero.
  public var folded: UInt32 {
    var result = sum
    if let high = carriedHigh { result += UInt32(high) << 8 }
    return (result & 0xffff) + (result >> 16)
  }
}

/// An IPv4 or IPv6 address held inline, in network byte order.
public struct NetAddress: Hashable, Sendable {
  /// Bytes 0..<8 in `high` and 8..<16 in `low`, most significant first. An
  /// IPv4 address occupies the top four bytes of `high`; the rest is zero.
  public let high: UInt64
  public let low: UInt64
  public let isV6: Bool

  public init(v4 value: UInt32) {
    high = UInt64(value) << 32
    low = 0
    isV6 = false
  }

  public init(v6High high: UInt64, low: UInt64) {
    self.high = high
    self.low = low
    isV6 = true
  }

  /// The address of `family` at `at` in `bytes`; nil when it does not fit.
  public init?(_ bytes: PacketBytes, at: Int = 0, family: IpFamily) {
    let width = family == .v4 ? 4 : 16
    guard at >= 0, at <= bytes.count, width <= bytes.count - at else { return nil }
    var high: UInt64 = 0
    var low: UInt64 = 0
    var index = 0
    while index < width {
      let byte = UInt64(bytes[at + index])
      if index < 8 { high |= byte << (56 - 8 * UInt64(index)) } else {
        low |= byte << (120 - 8 * UInt64(index))
      }
      index += 1
    }
    self.high = high
    self.low = low
    isV6 = family == .v6
  }

  /// A view of exactly 4 or 16 bytes read as the address it spells.
  public init?(_ bytes: PacketBytes) {
    guard bytes.count == 4 || bytes.count == 16 else { return nil }
    self.init(bytes, at: 0, family: bytes.count == 4 ? .v4 : .v6)
  }

  public var family: IpFamily { isV6 ? .v6 : .v4 }
  public var count: Int { isV6 ? 16 : 4 }

  public subscript(index: Int) -> UInt8 {
    precondition(index >= 0 && index < count)
    return index < 8
      ? UInt8(truncatingIfNeeded: high >> (56 - 8 * UInt64(index)))
      : UInt8(truncatingIfNeeded: low >> (120 - 8 * UInt64(index)))
  }

  /// The family's unspecified address (0.0.0.0 or ::).
  public static func unspecified(_ family: IpFamily) -> NetAddress {
    family == .v4 ? NetAddress(v4: 0) : NetAddress(v6High: 0, low: 0)
  }

  public var isUnspecified: Bool { high == 0 && low == 0 }

  /// Multicast: 224.0.0.0/4 or ff00::/8.
  public var isMulticast: Bool { isV6 ? high >> 56 == 0xff : high >> 60 == 0xe }

  /// IPv6 link-local unicast, fe80::/10.
  public var isLinkLocalV6: Bool { isV6 && high >> 54 == 0x3fa }

  /// The IPv4 address an IPv4-mapped IPv6 address (::ffff/96) spells; nil
  /// for any other address. RFC 4291's mapped form is endpoint-surface
  /// evidence only: the wire transport remains IPv4.
  public var mappedV4: NetAddress? {
    guard isV6, high == 0, low >> 32 == 0xffff else { return nil }
    return NetAddress(v4: UInt32(truncatingIfNeeded: low))
  }

  /// The IPv4-mapped IPv6 spelling of an IPv4 address; nil for IPv6.
  public var v4Mapped: NetAddress? {
    guard !isV6 else { return nil }
    return NetAddress(v6High: 0, low: 0xffff_0000_0000 | high >> 32)
  }
}
