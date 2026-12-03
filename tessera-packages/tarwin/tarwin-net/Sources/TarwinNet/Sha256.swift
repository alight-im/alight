/// SHA-256 (FIPS 180-4) and HMAC-SHA256 (RFC 2104): MPTCP's key derivation
/// and join authentication (RFC 8684), initial sequence numbers, Fast Open
/// cookies and stable address identifiers. Streaming and allocation-free
/// (decision NET-036): the state is inline and input is absorbed from any
/// number of parts, so no caller builds a concatenated message.

public struct Sha256Digest: Equatable, Sendable {
  var words: InlineArray<8, UInt32>

  init(words: InlineArray<8, UInt32>) { self.words = words }

  public static var byteCount: Int { 32 }

  /// Byte `index` of the digest in its standard (big-endian) order.
  public subscript(index: Int) -> UInt8 {
    precondition(index >= 0 && index < 32, "digest index out of range")
    return UInt8(truncatingIfNeeded: words[index / 4] >> (24 - 8 * UInt32(index % 4)))
  }

  /// Digest bytes `at..<at + 4` as one big-endian value.
  public func long(at: Int) -> UInt32 {
    UInt32(self[at]) << 24 | UInt32(self[at + 1]) << 16 | UInt32(self[at + 2]) << 8
      | UInt32(self[at + 3])
  }

  /// Digest bytes `at..<at + 8` as one big-endian value.
  public func quad(at: Int) -> UInt64 { UInt64(long(at: at)) << 32 | UInt64(long(at: at + 4)) }

  /// Write the first `length` bytes; false, writing nothing, when they do
  /// not fit.
  public func write(to writer: inout PacketWriter, length: Int = 32) -> Bool {
    guard length >= 0, length <= 32, length <= writer.remaining else { return false }
    var at = 0
    while at < length {
      _ = writer.append(self[at])
      at += 1
    }
    return true
  }

  /// Comparison that takes the same time wherever the digests differ: a
  /// peer measuring a rejected authentication learns nothing about how
  /// much of it matched.
  public func constantTimeEquals(_ other: Sha256Digest) -> Bool {
    var difference: UInt32 = 0
    for i in 0..<8 { difference |= words[i] ^ other.words[i] }
    return difference == 0
  }

  public static func == (a: Sha256Digest, b: Sha256Digest) -> Bool { a.constantTimeEquals(b) }
}

private let sha256Round: InlineArray<64, UInt32> = [
  0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
  0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
  0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
  0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
  0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
  0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
  0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
  0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
]

private func rotateRight(_ value: UInt32, _ n: UInt32) -> UInt32 {
  (value >> n) | (value << (32 - n))
}

public struct Sha256: Sendable {
  private var state: InlineArray<8, UInt32> = [
    0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19,
  ]
  private var block = InlineArray<64, UInt8>(repeating: 0)
  private var used = 0
  private var total: UInt64 = 0

  public init() {}

  private mutating func compress() {
    var w = InlineArray<64, UInt32>(repeating: 0)
    for i in 0..<16 {
      w[i] =
        UInt32(block[i * 4]) << 24 | UInt32(block[i * 4 + 1]) << 16
        | UInt32(block[i * 4 + 2]) << 8 | UInt32(block[i * 4 + 3])
    }
    for i in 16..<64 {
      let s0 = rotateRight(w[i - 15], 7) ^ rotateRight(w[i - 15], 18) ^ (w[i - 15] >> 3)
      let s1 = rotateRight(w[i - 2], 17) ^ rotateRight(w[i - 2], 19) ^ (w[i - 2] >> 10)
      w[i] = w[i - 16] &+ s0 &+ w[i - 7] &+ s1
    }
    var a = state[0], b = state[1], c = state[2], d = state[3]
    var e = state[4], f = state[5], g = state[6], h = state[7]
    for i in 0..<64 {
      let s1 = rotateRight(e, 6) ^ rotateRight(e, 11) ^ rotateRight(e, 25)
      let ch = (e & f) ^ (~e & g)
      let t1 = h &+ s1 &+ ch &+ sha256Round[i] &+ w[i]
      let s0 = rotateRight(a, 2) ^ rotateRight(a, 13) ^ rotateRight(a, 22)
      let maj = (a & b) ^ (a & c) ^ (b & c)
      let t2 = s0 &+ maj
      h = g; g = f; f = e; e = d &+ t1; d = c; c = b; b = a; a = t1 &+ t2
    }
    state[0] &+= a; state[1] &+= b; state[2] &+= c; state[3] &+= d
    state[4] &+= e; state[5] &+= f; state[6] &+= g; state[7] &+= h
    used = 0
  }

  public mutating func update(_ byte: UInt8) {
    block[used] = byte
    used += 1
    total &+= 1
    if used == 64 { compress() }
  }

  public mutating func update(_ bytes: PacketBytes) {
    var at = 0
    while at < bytes.count {
      update(bytes[at])
      at += 1
    }
  }

  /// Absorb a 16-bit value in network order.
  public mutating func update(word value: UInt16) {
    update(UInt8(value >> 8))
    update(UInt8(truncatingIfNeeded: value))
  }

  /// Absorb a 32-bit value in network order.
  public mutating func update(long value: UInt32) {
    update(word: UInt16(value >> 16))
    update(word: UInt16(truncatingIfNeeded: value))
  }

  /// Absorb a 64-bit value in network order.
  public mutating func update(quad value: UInt64) {
    update(long: UInt32(value >> 32))
    update(long: UInt32(truncatingIfNeeded: value))
  }

  public mutating func update(_ address: NetAddress) {
    var at = 0
    while at < address.count {
      update(address[at])
      at += 1
    }
  }

  public mutating func update(_ digest: Sha256Digest) {
    for i in 0..<8 { update(long: digest.words[i]) }
  }

  /// The digest of everything absorbed. The state is consumed: absorbing
  /// more afterwards has no defined meaning.
  public mutating func finish() -> Sha256Digest {
    let bits = total &* 8
    update(0x80)
    while used != 56 { update(0) }
    update(quad: bits)
    return Sha256Digest(words: state)
  }
}

/// HMAC-SHA256 over a message absorbed in parts.
public struct HmacSha256: Sendable {
  private var inner = Sha256()
  private var outer = Sha256()

  /// A key longer than one block is replaced by its digest (RFC 2104 §2).
  public init(key: PacketBytes) {
    var pad = InlineArray<64, UInt8>(repeating: 0)
    if key.count > 64 {
      var hash = Sha256()
      hash.update(key)
      let digest = hash.finish()
      for i in 0..<32 { pad[i] = digest[i] }
    } else {
      var at = 0
      while at < key.count {
        pad[at] = key[at]
        at += 1
      }
    }
    for i in 0..<64 {
      inner.update(pad[i] ^ 0x36)
      outer.update(pad[i] ^ 0x5c)
    }
  }

  public mutating func update(_ byte: UInt8) { inner.update(byte) }
  public mutating func update(_ bytes: PacketBytes) { inner.update(bytes) }
  public mutating func update(word value: UInt16) { inner.update(word: value) }
  public mutating func update(long value: UInt32) { inner.update(long: value) }
  public mutating func update(quad value: UInt64) { inner.update(quad: value) }
  public mutating func update(_ address: NetAddress) { inner.update(address) }

  public mutating func finish() -> Sha256Digest {
    outer.update(inner.finish())
    return outer.finish()
  }
}

/// One-shot digest of one span.
public func sha256(_ input: PacketBytes) -> Sha256Digest {
  var hash = Sha256()
  hash.update(input)
  return hash.finish()
}

/// One-shot HMAC of one span.
public func hmacSha256(key: PacketBytes, message: PacketBytes) -> Sha256Digest {
  var mac = HmacSha256(key: key)
  mac.update(message)
  return mac.finish()
}
