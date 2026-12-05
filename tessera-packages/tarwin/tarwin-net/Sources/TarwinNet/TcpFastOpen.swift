/// Write one RFC 7413 Fast Open option, without alignment padding. A nil
/// cookie is the empty-cookie request; nonempty cookies are 4...16 bytes
/// and necessarily even-sized because the enclosing option length is even.
/// False, writing nothing, for another cookie length or when the option
/// does not fit.
public func writeTcpFastOpenOption(cookie: PacketBytes?, to writer: inout PacketWriter) -> Bool {
  guard let cookie else {
    guard writer.remaining >= 2 else { return false }
    _ = writer.append(34)
    _ = writer.append(2)
    return true
  }
  guard cookie.count >= 4, cookie.count <= 16, cookie.count % 2 == 0,
    writer.remaining >= 2 + cookie.count
  else { return false }
  _ = writer.append(34)
  _ = writer.append(UInt8(2 + cookie.count))
  _ = writer.append(cookie)
  return true
}


/// The listener-facing Fast Open authority. Key ownership and rotation are
/// composition business: the authority is two operations over key material
/// the composition keeps, never key storage of the listener's. In the
/// kernel profile those operations close over fixed key memory; the hosted
/// cookie authority in `LegacyArrayForms.swift` adapts its array keys to
/// the same surface.
public struct TcpFastOpenAuthority {
  private let issueCookie: (NetAddress, UInt64) -> TcpOptionBytes?
  private let validCookie: (PacketBytes, NetAddress, UInt64) -> Bool

  public init(
    issue: @escaping (NetAddress, UInt64) -> TcpOptionBytes?,
    valid: @escaping (PacketBytes, NetAddress, UInt64) -> Bool
  ) {
    issueCookie = issue
    validCookie = valid
  }

  /// A cookie to grant `client` at `now`, held inline; nil when the
  /// authority cannot or must not issue one.
  public func issue(client: NetAddress, at now: UInt64) -> TcpOptionBytes? {
    issueCookie(client, now)
  }

  /// Whether `cookie`, read where it lies, is one the authority granted
  /// `client` and has not expired at `now`.
  public func valid(_ cookie: PacketBytes, client: NetAddress, at now: UInt64) -> Bool {
    validCookie(cookie, client, now)
  }
}

/// A server Fast Open cookie (RFC 7413). The format is private to this
/// implementation: eight bytes of monotonic expiry followed by eight bytes
/// of HMAC-SHA256 over a dedicated domain, the client IP address and that
/// expiry. Sixteen bytes is the maximum wire cookie size and gives rotation
/// state without exposing key material or depending on wall-clock time.
public struct TcpFastOpenCookie: Sendable {
  public let expiry: UInt64
  public let tag: UInt64

  public static var byteCount: Int { 16 }

  /// The cookie sixteen wire bytes spell; nil for any other length.
  public init?(_ bytes: PacketBytes) {
    guard bytes.count == 16 else { return nil }
    expiry = UInt64(long(bytes, 0)) << 32 | UInt64(long(bytes, 4))
    tag = UInt64(long(bytes, 8)) << 32 | UInt64(long(bytes, 12))
  }

  private init(expiry: UInt64, tag: UInt64) {
    self.expiry = expiry
    self.tag = tag
  }

  /// False, writing nothing, when sixteen bytes do not fit.
  public func write(to writer: inout PacketWriter) -> Bool {
    guard writer.remaining >= 16 else { return false }
    _ = writer.append(long: UInt32(truncatingIfNeeded: expiry >> 32))
    _ = writer.append(long: UInt32(truncatingIfNeeded: expiry))
    _ = writer.append(long: UInt32(truncatingIfNeeded: tag >> 32))
    _ = writer.append(long: UInt32(truncatingIfNeeded: tag))
    return true
  }

  private static let domain: InlineArray<11, UInt8> = [
    84, 97, 114, 119, 105, 110, 84, 70, 79, 118, 49,
  ]

  private static func tag(key: PacketBytes, client: NetAddress, expiry: UInt64) -> UInt64 {
    var mac = HmacSha256(key: key)
    for i in 0..<11 { mac.update(domain[i]) }
    mac.update(UInt8(client.count))
    mac.update(client)
    mac.update(quad: expiry)
    return mac.finish().quad(at: 0)
  }

  /// A fresh cookie for one exact client address, valid for `lifetime`.
  /// Nil when the lifetime is zero or would overflow the monotonic clock,
  /// or the key is empty.
  public static func issue(
    client: NetAddress, at now: UInt64, lifetime: UInt64, key: PacketBytes
  ) -> TcpFastOpenCookie? {
    guard lifetime > 0, now <= UInt64.max - lifetime, !key.isEmpty else { return nil }
    let expiry = now + lifetime
    return TcpFastOpenCookie(expiry: expiry, tag: tag(key: key, client: client, expiry: expiry))
  }

  /// Validate in constant time with respect to tag bytes. Expiry is strict:
  /// at the expiry instant the cookie is already invalid. Both rotation keys
  /// are tried because a cookie carries no key identifier; the expiry still
  /// bounds how long a previous-key cookie can survive. An empty key
  /// matches nothing.
  public func valid(
    client: NetAddress, at now: UInt64, current: PacketBytes, previous: PacketBytes?
  ) -> Bool {
    guard now < expiry else { return false }
    var matches = false
    if !current.isEmpty {
      matches = (Self.tag(key: current, client: client, expiry: expiry) ^ tag) == 0
    }
    if let previous, !previous.isEmpty {
      matches = (Self.tag(key: previous, client: client, expiry: expiry) ^ tag) == 0 || matches
    }
    return matches
  }
}
