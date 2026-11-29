/// Encode one RFC 7413 Fast Open option body, without alignment padding.
/// nil input is the empty-cookie request; nonempty cookies are 4...16 bytes
/// and necessarily even-sized because the enclosing option length is even.
public func tcpFastOpenOption(cookie: [UInt8]?) -> [UInt8]? {
  guard let cookie else { return [34, 2] }
  guard cookie.count >= 4, cookie.count <= 16, cookie.count % 2 == 0 else { return nil }
  return [34, UInt8(2 + cookie.count)] + cookie
}

/// RFC 7413 server cookie authority. The cookie format is private to this
/// implementation: eight bytes of monotonic expiry followed by eight bytes
/// of HMAC-SHA256 over a dedicated domain, the client IP address and that
/// expiry. Sixteen bytes is the maximum wire cookie size and gives rotation
/// state without exposing key material or depending on wall-clock time.
///
/// The key closure is consulted on every operation so composition can rotate
/// secrets in place. `previous` is the immediately preceding key during a
/// rotation overlap; older cookies may fail before their expiry when rotation
/// advances again, which is permitted because expiry is an upper bound.
public struct TcpFastOpenCookieAuthority {
  public typealias Keys = (current: [UInt8], previous: [UInt8]?)
  public let lifetime: UInt64
  private let keys: () -> Keys

  public init?(lifetime: UInt64, keys: @escaping () -> Keys) {
    guard lifetime > 0 else { return nil }
    self.lifetime = lifetime
    self.keys = keys
  }

  private static let domain: [UInt8] = [84, 97, 114, 119, 105, 110, 84, 70, 79, 118, 49]

  private static func expiryBytes(_ expiry: UInt64) -> [UInt8] {
    (0..<8).reversed().map { UInt8(truncatingIfNeeded: expiry >> ($0 * 8)) }
  }

  private static func expiry(_ cookie: [UInt8]) -> UInt64 {
    var value: UInt64 = 0
    for byte in cookie.prefix(8) { value = value << 8 | UInt64(byte) }
    return value
  }

  private static func tag(key: [UInt8], client: [UInt8], expiry: UInt64) -> [UInt8] {
    var message = domain
    message.append(UInt8(client.count))
    message.append(contentsOf: client)
    message.append(contentsOf: expiryBytes(expiry))
    return Array(hmacSha256(key: key, message: message).prefix(8))
  }

  private static func sameTag(_ a: [UInt8], _ b: [UInt8]) -> Bool {
    guard a.count == 8, b.count == 8 else { return false }
    var difference: UInt8 = 0
    for i in 0..<8 { difference |= a[i] ^ b[i] }
    return difference == 0
  }

  /// Issue a fresh sixteen-byte cookie for one exact client IP byte string.
  /// nil means the address shape is impossible, the lifetime would overflow
  /// the monotonic clock, or composition supplied an empty current key.
  public func issue(client: [UInt8], at now: UInt64) -> [UInt8]? {
    guard client.count == 4 || client.count == 16, now <= UInt64.max - lifetime else { return nil }
    let expiry = now + lifetime
    let current = keys().current
    guard !current.isEmpty else { return nil }
    return Self.expiryBytes(expiry) + Self.tag(key: current, client: client, expiry: expiry)
  }

  /// Validate in constant time with respect to tag bytes. Expiry is strict:
  /// at the expiry instant the cookie is already invalid. Both rotation keys
  /// are tried because a cookie carries no key identifier; the expiry still
  /// bounds how long a previous-key cookie can survive.
  public func valid(_ cookie: [UInt8], client: [UInt8], at now: UInt64) -> Bool {
    guard cookie.count == 16, client.count == 4 || client.count == 16 else { return false }
    let expiry = Self.expiry(cookie)
    guard now < expiry else { return false }
    let supplied = Array(cookie.suffix(8))
    let allKeys = keys()
    var matches = false
    if !allKeys.current.isEmpty {
      matches = Self.sameTag(supplied, Self.tag(key: allKeys.current, client: client, expiry: expiry))
    }
    if let previous = allKeys.previous, !previous.isEmpty {
      matches = Self.sameTag(supplied, Self.tag(key: previous, client: client, expiry: expiry)) || matches
    }
    return matches
  }
}
