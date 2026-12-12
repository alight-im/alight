/// SHA-256 (FIPS 180-4) and HMAC-SHA256 (RFC 2104), implemented inside the
/// transport package because the kernel crypto service is not part of the
/// TCP machinery's dependency surface: MPTCP key derivation (RFC 8684), SYN
/// cookies and Fast Open cookies are transport-local and must not wait on
/// another subsystem. The state is inline and input is absorbed in parts,
/// so no caller builds a concatenated message and no operation allocates.

/// A SHA-256 digest in standard big-endian byte order. The value is inline
/// fixed storage; indexing reads its 32 bytes without rendering an array.
public struct TcpSha256Digest: Equatable, Sendable {
  var words: InlineArray<8, UInt32>

  init(words: InlineArray<8, UInt32>) { self.words = words }

  public static var byteCount: Int { 32 }

  /// Byte `index` of the digest in its standard big-endian order.
  public subscript(index: Int) -> UInt8 {
    precondition(index >= 0 && index < 32)
    return UInt8(truncatingIfNeeded: words[index / 4] >> (24 - 8 * UInt32(index % 4)))
  }

  /// Digest bytes `at..<at + 4` as one big-endian value.
  public func long(at: Int) -> UInt32 {
    UInt32(self[at]) << 24 | UInt32(self[at + 1]) << 16 | UInt32(self[at + 2]) << 8
      | UInt32(self[at + 3])
  }

  /// Digest bytes `at..<at + 8` as one big-endian value.
  public func quad(at: Int) -> UInt64 {
    UInt64(long(at: at)) << 32 | UInt64(long(at: at + 4))
  }

  /// Comparison that takes the same time wherever the digests differ: a
  /// peer measuring a rejected authentication learns nothing about how much
  /// of it matched.
  public func constantTimeEquals(_ other: TcpSha256Digest) -> Bool {
    var difference: UInt32 = 0
    for index in 0..<8 { difference |= words[index] ^ other.words[index] }
    return difference == 0
  }

  public static func == (left: TcpSha256Digest, right: TcpSha256Digest) -> Bool {
    left.constantTimeEquals(right)
  }
}

private let tcpSha256RoundConstants: InlineArray<64, UInt32> = [
  0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
  0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
  0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
  0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
  0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
  0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
  0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
  0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
]

@inline(__always)
private func tcpSha256RotateRight(_ value: UInt32, _ bits: UInt32) -> UInt32 {
  (value >> bits) | (value << (32 - bits))
}

public struct TcpSha256: Equatable, Sendable {
  public static let digestLength = 32
  public static let blockLength = 64

  private var state: InlineArray<8, UInt32>
  private var block: InlineArray<64, UInt8>
  private var used = 0
  private var totalBytes: UInt64 = 0

  public init() {
    state = [
      0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
      0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19,
    ]
    block = InlineArray<64, UInt8>(repeating: 0)
  }

  public static func == (left: TcpSha256, right: TcpSha256) -> Bool {
    for index in 0..<8 where left.state[index] != right.state[index] { return false }
    for index in 0..<64 where left.block[index] != right.block[index] { return false }
    return left.used == right.used && left.totalBytes == right.totalBytes
  }

  private mutating func compress() {
    var schedule = InlineArray<64, UInt32>(repeating: 0)
    for index in 0..<16 {
      schedule[index] =
        UInt32(block[index * 4]) << 24 | UInt32(block[index * 4 + 1]) << 16
        | UInt32(block[index * 4 + 2]) << 8 | UInt32(block[index * 4 + 3])
    }
    for index in 16..<64 {
      let s0 = tcpSha256RotateRight(schedule[index - 15], 7)
        ^ tcpSha256RotateRight(schedule[index - 15], 18) ^ (schedule[index - 15] >> 3)
      let s1 = tcpSha256RotateRight(schedule[index - 2], 17)
        ^ tcpSha256RotateRight(schedule[index - 2], 19) ^ (schedule[index - 2] >> 10)
      schedule[index] = schedule[index - 16] &+ s0 &+ schedule[index - 7] &+ s1
    }

    var a = state[0]
    var b = state[1]
    var c = state[2]
    var d = state[3]
    var e = state[4]
    var f = state[5]
    var g = state[6]
    var h = state[7]
    for index in 0..<64 {
      let s1 = tcpSha256RotateRight(e, 6) ^ tcpSha256RotateRight(e, 11)
        ^ tcpSha256RotateRight(e, 25)
      let choose = (e & f) ^ (~e & g)
      let first = h &+ s1 &+ choose &+ tcpSha256RoundConstants[index] &+ schedule[index]
      let s0 = tcpSha256RotateRight(a, 2) ^ tcpSha256RotateRight(a, 13)
        ^ tcpSha256RotateRight(a, 22)
      let majority = (a & b) ^ (a & c) ^ (b & c)
      let second = s0 &+ majority
      h = g
      g = f
      f = e
      e = d &+ first
      d = c
      c = b
      b = a
      a = first &+ second
    }
    state[0] &+= a
    state[1] &+= b
    state[2] &+= c
    state[3] &+= d
    state[4] &+= e
    state[5] &+= f
    state[6] &+= g
    state[7] &+= h
    for index in 0..<64 { block[index] = 0 }
    used = 0
  }

  /// Absorb one byte.
  public mutating func append(_ byte: UInt8) {
    block[used] = byte
    used += 1
    totalBytes &+= 1
    if used == Self.blockLength { compress() }
  }

  /// Absorb a byte span. Empty spans and nil base pointers change nothing,
  /// exactly as they did in the array form.
  public mutating func append(_ bytes: UnsafeBufferPointer<UInt8>) {
    guard let base = bytes.baseAddress else { return }
    totalBytes &+= UInt64(bytes.count)
    var index = 0
    while index < bytes.count {
      let take = min(Self.blockLength - used, bytes.count - index)
      for offset in 0..<take { block[used + offset] = base[index + offset] }
      used += take
      index += take
      if used == Self.blockLength { compress() }
    }
  }

  /// Absorb a 16-bit value in network order.
  public mutating func append(word value: UInt16) {
    append(UInt8(value >> 8))
    append(UInt8(truncatingIfNeeded: value))
  }

  /// Absorb a 32-bit value in network order.
  public mutating func append(long value: UInt32) {
    append(word: UInt16(value >> 16))
    append(word: UInt16(truncatingIfNeeded: value))
  }

  /// Absorb a 64-bit value in network order.
  public mutating func append(quad value: UInt64) {
    append(long: UInt32(value >> 32))
    append(long: UInt32(truncatingIfNeeded: value))
  }

  /// Absorb a digest in network order.
  public mutating func append(_ digest: TcpSha256Digest) {
    for index in 0..<8 { append(long: digest.words[index]) }
  }

  /// Finish this state. The padding bytes are counted in the running total
  /// while being compressed, so the message bit length is captured first.
  private mutating func finish() -> TcpSha256Digest {
    let bitLength = totalBytes &* 8
    append(0x80)
    while used != 56 { append(0) }
    append(quad: bitLength)
    return TcpSha256Digest(words: state)
  }

  /// The digest of everything appended so far. Non-destructive: appending
  /// may continue afterwards, which chained authentication derivations use.
  public func digest() -> TcpSha256Digest {
    var copy = self
    return copy.finish()
  }

  /// One-shot digest of one span.
  public static func hash(_ bytes: UnsafeBufferPointer<UInt8>) -> TcpSha256Digest {
    var context = TcpSha256()
    context.append(bytes)
    return context.digest()
  }
}

/// A key normalized for HMAC-SHA256. RFC 2104 reduces any key to one
/// fixed 64-byte block: longer keys are replaced by their digest and shorter
/// keys are zero padded. Keeping that block inline means key rotation copies
/// no variable-length key material into allocation-backed storage.
public struct TcpHmacSha256Key: Sendable {
  var block: InlineArray<64, UInt8>

  public init(_ key: UnsafeBufferPointer<UInt8>) {
    block = InlineArray<64, UInt8>(repeating: 0)
    if key.count > TcpSha256.blockLength {
      let digest = TcpSha256.hash(key)
      for index in 0..<TcpSha256.digestLength { block[index] = digest[index] }
    } else if let base = key.baseAddress {
      for index in 0..<key.count { block[index] = base[index] }
    }
  }
}

/// HMAC-SHA256 over a message absorbed in parts. Both pads are expanded
/// once into the two hash states; no key bytes or pad bytes are retained in
/// allocation-backed memory.
public struct TcpHmacSha256: Sendable {
  private var inner: TcpSha256
  private var outer: TcpSha256

  public init(key: TcpHmacSha256Key) {
    inner = TcpSha256()
    outer = TcpSha256()
    for index in 0..<TcpSha256.blockLength {
      inner.append(key.block[index] ^ 0x36)
      outer.append(key.block[index] ^ 0x5c)
    }
  }

  public init(key: UnsafeBufferPointer<UInt8>) {
    self.init(key: TcpHmacSha256Key(key))
  }

  public mutating func append(_ byte: UInt8) { inner.append(byte) }
  public mutating func append(_ bytes: UnsafeBufferPointer<UInt8>) { inner.append(bytes) }
  public mutating func append(word value: UInt16) { inner.append(word: value) }
  public mutating func append(long value: UInt32) { inner.append(long: value) }
  public mutating func append(quad value: UInt64) { inner.append(quad: value) }
  public mutating func append(_ digest: TcpSha256Digest) { inner.append(digest) }

  public func digest() -> TcpSha256Digest {
    let innerDigest = inner.digest()
    var completed = outer
    completed.append(innerDigest)
    return completed.digest()
  }

  /// One-shot HMAC of one span.
  public static func authenticate(
    key: UnsafeBufferPointer<UInt8>, message: UnsafeBufferPointer<UInt8>
  ) -> TcpSha256Digest {
    var context = TcpHmacSha256(key: key)
    context.append(message)
    return context.digest()
  }
}
