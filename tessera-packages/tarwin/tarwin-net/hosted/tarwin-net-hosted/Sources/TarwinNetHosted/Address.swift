#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// The bytes of one IP address, held inline rather than in a heap array.
/// Endpoint receive and filter paths construct addresses for every packet;
/// keeping their four or sixteen bytes in the value itself leaves those
/// paths free of address-storage allocation.
public struct NetAddressBytes: Hashable, Sendable, RandomAccessCollection {
  public typealias Element = UInt8
  public typealias Index = Int

  private var storage: (
    UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
    UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8
  )
  public let count: Int

  public init?<Bytes: Collection>(_ bytes: Bytes) where Bytes.Element == UInt8 {
    guard bytes.count == 4 || bytes.count == 16 else { return nil }
    count = bytes.count
    storage = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
    var offset = 0
    for byte in bytes {
      write(byte, at: offset)
      offset += 1
    }
  }

  public init(repeating byte: UInt8, count: Int) {
    precondition(count == 4 || count == 16, "IP address byte count out of range")
    self.count = count
    storage = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
    for offset in 0..<count { write(byte, at: offset) }
  }

  public var startIndex: Int { 0 }
  public var endIndex: Int { count }
  public func index(after index: Int) -> Int { index + 1 }
  public func index(before index: Int) -> Int { index - 1 }
  public func index(_ index: Int, offsetBy distance: Int) -> Int { index + distance }

  public subscript(position: Int) -> UInt8 {
    precondition(position >= 0 && position < count, "address byte index out of range")
    return Swift.withUnsafeBytes(of: storage) { $0[position] }
  }

  /// The address bytes exactly as they lie in network order. The exposed
  /// range is `count` bytes even though the inline storage is always sixteen.
  public func withUnsafeBytes<R>(_ body: (UnsafeRawBufferPointer) throws -> R) rethrows -> R {
    try Swift.withUnsafeBytes(of: storage) { raw in
      try body(UnsafeRawBufferPointer(start: raw.baseAddress, count: count))
    }
  }

  private mutating func write(_ byte: UInt8, at offset: Int) {
    Swift.withUnsafeMutableBytes(of: &storage) { $0[offset] = byte }
  }

  public static func == (left: Self, right: Self) -> Bool {
    guard left.count == right.count else { return false }
    for index in 0..<left.count where left[index] != right[index] { return false }
    return true
  }

  public func hash(into hasher: inout Hasher) {
    hasher.combine(count)
    for byte in self { hasher.combine(byte) }
  }

  static let loopbackIPv4 = NetAddressBytes([127, 0, 0, 1])!
  static let loopbackIPv6 = NetAddressBytes([
    0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 1,
  ])!
}

/// An IPv4 or IPv6 address and port, as Tarwin endpoints name peers.
/// IPv6 scoped addresses carry their numeric zone (RFC 4007); zone zero
/// is the unspecified zone. Zones are numeric because endpoint parsing
/// never performs a lookup.
public struct NetAddress: Hashable, Sendable, CustomStringConvertible {
  public enum Family: Sendable { case v4, v6 }
  public let family: Family
  /// 4 or 16 bytes, network order, in fixed inline storage.
  public let bytes: NetAddressBytes
  public let port: UInt16
  public let zone: UInt32

  public init?(_ bytes: NetAddressBytes, port: UInt16, zone: UInt32 = 0) {
    family = bytes.count == 4 ? .v4 : .v6
    guard family == .v6 || zone == 0 else { return nil }
    self.bytes = bytes
    self.port = port
    self.zone = zone
  }

  public init?<Bytes: Collection>(_ bytes: Bytes, port: UInt16, zone: UInt32 = 0)
  where Bytes.Element == UInt8 {
    guard let inline = NetAddressBytes(bytes) else { return nil }
    self.init(inline, port: port, zone: zone)
  }

  /// Numeric text only ("127.0.0.1", "::1", "fe80::1%3"); never a
  /// host-name or interface-name lookup.
  public init?(_ text: String, port: UInt16) {
    var addressText = text
    var zone: UInt32 = 0
    if let percent = text.firstIndex(of: "%") {
      addressText = String(text[..<percent])
      let zoneText = text[text.index(after: percent)...]
      guard !zoneText.isEmpty, zoneText.allSatisfy({ $0 >= "0" && $0 <= "9" }),
        let parsedZone = UInt32(zoneText)
      else { return nil }
      zone = parsedZone
    }
    var a4 = in_addr(), a6 = in6_addr()
    if inet_pton(AF_INET, addressText, &a4) == 1 {
      guard zone == 0,
        let parsed = Swift.withUnsafeBytes(of: a4, { NetAddressBytes($0) })
      else { return nil }
      self.init(parsed, port: port)
    } else if inet_pton(AF_INET6, addressText, &a6) == 1 {
      guard let parsed = Swift.withUnsafeBytes(of: a6, { NetAddressBytes($0) })
      else { return nil }
      self.init(parsed, port: port, zone: zone)
    } else {
      return nil
    }
  }
  public static func any(_ family: Family, port: UInt16 = 0) -> NetAddress {
    NetAddress(NetAddressBytes(repeating: 0, count: family == .v4 ? 4 : 16), port: port)!
  }
  public static func loopback(_ family: Family, port: UInt16 = 0) -> NetAddress {
    NetAddress(
      family == .v4 ? NetAddressBytes.loopbackIPv4 : NetAddressBytes.loopbackIPv6,
      port: port)!
  }

  /// Whether this address has the RFC 4291 IPv4-mapped IPv6 form. The
  /// distinction matters at the endpoint surface: a dual-stack IPv6 endpoint
  /// keeps that spelling even though the flow uses IPv4 wire transport.
  public var isIPv4Mapped: Bool {
    family == .v6 && bytes[0..<10].allSatisfy({ $0 == 0 }) && bytes[10] == 0xff
      && bytes[11] == 0xff
  }

  /// The IPv4-mapped IPv6 spelling of an IPv4 address; nil for IPv6. This
  /// is endpoint-surface spelling only: the wire transport remains IPv4 and
  /// the mapped form never carries a zone.
  public var ipv4Mapped: NetAddress? {
    guard family == .v4 else { return nil }
    return NetAddress([
      0, 0, 0, 0, 0, 0, 0, 0,
      0, 0, 0xff, 0xff, bytes[0], bytes[1], bytes[2], bytes[3],
    ], port: port)
  }

  /// Unscoped IPv4-mapped IPv6 addresses are judged as the IPv4 address
  /// they carry. A mapped address with a zone stays IPv6: dropping the
  /// scope would make two different peers compare equal.
  public var unmapped: NetAddress {
    guard family == .v6, zone == 0, bytes[0..<10].allSatisfy({ $0 == 0 }), bytes[10] == 0xff,
      bytes[11] == 0xff
    else { return self }
    return NetAddress(bytes[12...], port: port)!
  }
  public var isLoopback: Bool {
    let a = unmapped
    return a.family == .v4 ? a.bytes[0] == 127 : a.bytes == NetAddressBytes.loopbackIPv6
  }
  public var isUnspecified: Bool { unmapped.bytes.allSatisfy { $0 == 0 } }
  /// IPv4 169.254/16 or IPv6 fe80::/10 link-local. A scoped IPv6
  /// link-local address remains link-local in its zone.
  public var isLinkLocal: Bool {
    let a = unmapped
    if a.family == .v4 { return a.bytes[0] == 169 && a.bytes[1] == 254 }
    return a.bytes[0] == 0xfe && a.bytes[1] & 0xc0 == 0x80
  }
  /// IPv4 224/4 or IPv6 ff00::/8. IPv4 240/4 is reserved, not multicast.
  public var isMulticast: Bool {
    let a = unmapped
    return a.family == .v4 ? a.bytes[0] & 0xf0 == 224 : a.bytes[0] == 0xff
  }
  /// The limited broadcast address. Directed broadcast is a property of an
  /// interface prefix, so this host-agnostic endpoint type does not infer it.
  public var isLimitedBroadcast: Bool {
    let a = unmapped
    return a.family == .v4 && a.bytes.allSatisfy { $0 == 0xff }
  }
  public var isMulticastOrBroadcast: Bool { isMulticast || isLimitedBroadcast }

  public var description: String {
    var buf = [CChar](repeating: 0, count: 64)
    _ = bytes.withUnsafeBytes {
      inet_ntop(family == .v4 ? AF_INET : AF_INET6, $0.baseAddress, &buf, 64)
    }
    var host = String(decoding: buf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    if family == .v6, zone != 0 { host += "%\(zone)" }
    return family == .v4 ? "\(host):\(port)" : "[\(host)]:\(port)"
  }

  func withSockaddr<R>(_ body: (UnsafePointer<sockaddr>, socklen_t) -> R) -> R {
    if family == .v4 {
      var s = sockaddr_in()
      #if os(macOS)
      s.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
      #endif
      s.sin_family = sa_family_t(AF_INET)
      s.sin_port = port.bigEndian
      withUnsafeMutableBytes(of: &s.sin_addr) { $0.copyBytes(from: bytes) }
      return withUnsafePointer(to: &s) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
      }
    }
    var s = sockaddr_in6()
    #if os(macOS)
    s.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
    #endif
    s.sin6_family = sa_family_t(AF_INET6)
    s.sin6_port = port.bigEndian
    s.sin6_scope_id = zone
    withUnsafeMutableBytes(of: &s.sin6_addr) { $0.copyBytes(from: bytes) }
    return withUnsafePointer(to: &s) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_in6>.size)) }
    }
  }
  init?(storage: UnsafePointer<sockaddr_storage>) {
    switch Int32(storage.pointee.ss_family) {
    case AF_INET:
      let s = UnsafeRawPointer(storage).load(as: sockaddr_in.self)
      guard let parsed = Swift.withUnsafeBytes(of: s.sin_addr, { NetAddressBytes($0) })
      else { return nil }
      self.init(parsed, port: UInt16(bigEndian: s.sin_port))
    case AF_INET6:
      let s = UnsafeRawPointer(storage).load(as: sockaddr_in6.self)
      guard let parsed = Swift.withUnsafeBytes(of: s.sin6_addr, { NetAddressBytes($0) })
      else { return nil }
      self.init(parsed, port: UInt16(bigEndian: s.sin6_port), zone: s.sin6_scope_id)
    default: return nil
    }
  }
}

/// An address prefix such as 10.0.0.0/8 or ::1/128.
public struct NetPrefix: Hashable, Sendable {
  public let base: NetAddress, length: Int
  public init?(_ text: String) {
    let parts = text.split(separator: "/", maxSplits: 1).map(String.init)
    guard let a = NetAddress(parts[0], port: 0) else { return nil }
    let max = a.family == .v4 ? 32 : 128
    let len = parts.count == 2 ? Int(parts[1]) : max
    guard let len, len >= 0, len <= max else { return nil }
    base = a
    length = len
  }
  public func contains(_ address: NetAddress) -> Bool {
    let a = address.unmapped
    guard a.family == base.family else { return false }
    // A scoped prefix names exactly its zone. An unscoped link prefix spans
    // every zone, which is what makes fe80::/10 usable as a filter rule.
    if base.zone != 0, a.zone != base.zone { return false }
    var bits = length
    for i in 0..<a.bytes.count where bits > 0 {
      let m: UInt8 = bits >= 8 ? 0xff : ~(0xff >> UInt8(bits))
      guard a.bytes[i] & m == base.bytes[i] & m else { return false }
      bits -= 8
    }
    return true
  }
}
