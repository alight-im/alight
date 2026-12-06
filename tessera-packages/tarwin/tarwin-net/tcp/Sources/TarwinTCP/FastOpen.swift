/// TCP Fast Open wire and cookie machinery (RFC 7413). Cookies are opaque
/// everywhere outside the server authority: a cookie is 4...16 bytes and,
/// because the enclosing option length is even, an even number of bytes.
/// The fixed value form keeps option parsing zero-copy in spirit without
/// borrowing packet memory past the input call.
public struct TcpFastOpenCookieValue: Equatable, Sendable {
  public private(set) var count: Int
  private var first: UInt64 = 0
  private var second: UInt64 = 0

  /// Copy a wire cookie. Nil for a length RFC 7413 cannot carry.
  public init?(_ bytes: UnsafeBufferPointer<UInt8>) {
    guard bytes.count >= 4, bytes.count <= 16, bytes.count % 2 == 0 else { return nil }
    count = bytes.count
    guard let base = bytes.baseAddress else { return nil }
    for index in 0..<min(bytes.count, 8) {
      first |= UInt64(base[index]) << UInt64((7 - index) * 8)
    }
    if bytes.count > 8 {
      for index in 8..<bytes.count {
        second |= UInt64(base[index]) << UInt64((15 - index) * 8)
      }
    }
  }

  /// Copy a wire cookie held in a Swift array.
  public init?(_ bytes: [UInt8]) {
    var result: TcpFastOpenCookieValue?
    bytes.withUnsafeBufferPointer { raw in
      result = TcpFastOpenCookieValue(raw)
    }
    guard let result else { return nil }
    self = result
  }

  /// The cookie as bytes. This rendering is for hosted composition and
  /// tests; packet paths use `write` to avoid a second packet copy.
  public var bytes: [UInt8] {
    var output = [UInt8](repeating: 0, count: count)
    var at = 0
    write(into: &output, at: &at)
    return output
  }

  /// Append the exact cookie bytes to `output`. The caller reserves count
  /// bytes; this method is the wire writer's zero-copy rendering primitive.
  public func write(into output: inout [UInt8], at: inout Int) {
    for index in 0..<count {
      let byte: UInt8
      if index < 8 {
        byte = UInt8((first >> UInt64((7 - index) * 8)) & 0xff)
      } else {
        byte = UInt8((second >> UInt64((15 - index) * 8)) & 0xff)
      }
      output[at] = byte
      at += 1
    }
  }

  /// Write into one packet buffer at `at`, advancing it. False, writing
  /// nothing beyond bytes already bounded by the caller, when the buffer is
  /// too small. Writers size the option before calling, so failure is owner
  /// geometry rather than wire pressure.
  @discardableResult
  public func write(into output: UnsafeMutableBufferPointer<UInt8>, at: inout Int) -> Bool {
    guard at <= output.count, output.count - at >= count else { return false }
    for index in 0..<count {
      let byte: UInt8
      if index < 8 {
        byte = UInt8((first >> UInt64((7 - index) * 8)) & 0xff)
      } else {
        byte = UInt8((second >> UInt64((15 - index) * 8)) & 0xff)
      }
      output[at] = byte
      at += 1
    }
    return true
  }
}

/// The Fast Open option carried by one emitted SYN. `request` is the empty
/// cookie request; `cookie` carries cookie-authenticated SYN data or the
/// server's cookie answer.
public enum TcpFastOpenOption: Equatable, Sendable {
  case request
  case cookie(TcpFastOpenCookieValue)

  var bodyBytes: Int {
    switch self {
    case .request: return 0
    case .cookie(let value): return value.count
    }
  }
}

/// Fast Open evidence decoded from one inbound SYN. Validation is an input
/// snapshot: transport and listener paths copy the small cookie value but
/// never retain the client-address or packet buffers.
public struct TcpFastOpenSynEvidence: Equatable, Sendable {
  public var optionSeen = false
  public var request = false
  public var cookie: TcpFastOpenCookieValue?
  public var validCookie = false
  public var payloadBytes = 0

  /// Validate against the packet's arrival time. Expiry is authority
  /// validation, so evidence without an arrival instant does not exist.
  public init(
    segment: TcpSegmentView, authority: TcpFastOpenCookieAuthority,
    client: UnsafeBufferPointer<UInt8>, now: UInt64
  ) {
    payloadBytes = segment.payload.count
    var iterator = segment.makeOptionIterator()
    while let option = iterator.next() {
      guard case .fastOpenCookie(let value) = option else { continue }
      optionSeen = true
      if let value {
        cookie = value
        validCookie = authority.valid(value, client: client, at: now)
      } else {
        request = true
      }
    }
  }

  /// Whether RFC 7413 permits this SYN's payload to be admitted before the
  /// handshake completes. Admission policy (backlog and service placement)
  /// remains outside the evidence type.
  public var mayAdmitPayload: Bool { validCookie && payloadBytes > 0 }
}

/// Server-side RFC 7413 cookie authority. The implementation's cookie is
/// sixteen bytes: eight bytes of strict monotonic expiry followed by eight
/// bytes of HMAC-SHA256 over a private domain, the exact client address and
/// that expiry. Keys are composition-owned rotation state; current and
/// previous keys are both accepted so rotation does not strand in-flight
/// cookies before their expiry.
public struct TcpFastOpenCookieAuthority: Sendable {
  public private(set) var currentKey: [UInt8]
  public private(set) var previousKey: [UInt8]
  public var lifetime: UInt64

  public init(currentKey: [UInt8], previousKey: [UInt8] = [], lifetime: UInt64) {
    self.currentKey = currentKey
    self.previousKey = previousKey
    self.lifetime = lifetime
  }

  /// Replace the current key and demote it to the validation-only previous
  /// key. There is deliberately no unbounded key history: cookie expiry is
  /// the rotation bound.
  public mutating func rotate(to key: [UInt8]) {
    previousKey = currentKey
    currentKey = key
  }

  private static let domain: [UInt8] = [
    84, 97, 114, 119, 105, 110, 84, 70, 79, 118, 49,
  ]

  private static func expiryBytes(_ expiry: UInt64) -> [UInt8] {
    var output = [UInt8](repeating: 0, count: 8)
    for index in 0..<8 {
      output[index] = UInt8((expiry >> UInt64((7 - index) * 8)) & 0xff)
    }
    return output
  }

  private static func tag(
    key: [UInt8], client: UnsafeBufferPointer<UInt8>, expiry: UInt64
  ) -> UInt64 {
    var mac = TcpHmacSha256(key: key)
    Self.domain.withUnsafeBufferPointer { mac.append($0) }
    var lengthByte = UInt8(client.count)
    withUnsafeBytes(of: &lengthByte) { bytes in
      if let base = bytes.baseAddress {
        mac.append(UnsafeBufferPointer(start: base.assumingMemoryBound(to: UInt8.self), count: 1))
      }
    }
    mac.append(client)
    let expiryBytes = Self.expiryBytes(expiry)
    expiryBytes.withUnsafeBufferPointer { mac.append($0) }
    let digest = mac.digest()
    var value: UInt64 = 0
    for index in 0..<8 {
      value |= UInt64(digest[index]) << UInt64((7 - index) * 8)
    }
    return value
  }

  private static func pack(expiry: UInt64, tag: UInt64) -> TcpFastOpenCookieValue? {
    var bytes = Self.expiryBytes(expiry)
    for index in 0..<8 {
      bytes.append(UInt8((tag >> UInt64((7 - index) * 8)) & 0xff))
    }
    return TcpFastOpenCookieValue(bytes)
  }

  private static func unpack(_ cookie: TcpFastOpenCookieValue) -> (expiry: UInt64, tag: UInt64)? {
    guard cookie.count == 16 else { return nil }
    let bytes = cookie.bytes
    var expiry: UInt64 = 0
    var tag: UInt64 = 0
    for index in 0..<8 {
      expiry |= UInt64(bytes[index]) << UInt64((7 - index) * 8)
      tag |= UInt64(bytes[8 + index]) << UInt64((7 - index) * 8)
    }
    return (expiry, tag)
  }

  /// Issue a fresh sixteen-byte cookie for one exact client address. The
  /// client buffer is the IPv4 or IPv6 address bytes only, never a port or
  /// tuple, matching RFC 7413's client-IP binding. Nil means cookies are
  /// disabled, the lifetime does not fit the monotonic clock, or the client
  /// address is neither IP family.
  public func issue(client: UnsafeBufferPointer<UInt8>, at now: UInt64) -> TcpFastOpenCookieValue? {
    guard !currentKey.isEmpty, lifetime > 0, now <= UInt64.max - lifetime,
      client.count == 4 || client.count == 16
    else { return nil }
    let expiry = now + lifetime
    return Self.pack(
      expiry: expiry, tag: Self.tag(key: currentKey, client: client, expiry: expiry))
  }

  /// Whether `cookie` is unexpired and authentic for `client` under either
  /// rotation key. Comparison is constant-time in the stored tag bytes; the
  /// expiry is strict, so the expiry instant itself is already invalid.
  public func valid(
    _ cookie: TcpFastOpenCookieValue, client: UnsafeBufferPointer<UInt8>, at now: UInt64
  ) -> Bool {
    guard let unpacked = Self.unpack(cookie), now < unpacked.expiry,
      client.count == 4 || client.count == 16
    else { return false }
    var matches = false
    if !currentKey.isEmpty {
      matches = (Self.tag(key: currentKey, client: client, expiry: unpacked.expiry) ^ unpacked.tag) == 0
    }
    if !previousKey.isEmpty {
      let old = (Self.tag(key: previousKey, client: client, expiry: unpacked.expiry) ^ unpacked.tag) == 0
      matches = old || matches
    }
    return matches
  }
}
