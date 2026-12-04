/// A 256-bit digest held as four words, so comparison never exits early on
/// the first differing byte.
public struct Digest256: Equatable, Sendable {
  public var w0: UInt64
  public var w1: UInt64
  public var w2: UInt64
  public var w3: UInt64

  public static var zero: Digest256 { Digest256(w0: 0, w1: 0, w2: 0, w3: 0) }

  public init(w0: UInt64, w1: UInt64, w2: UInt64, w3: UInt64) {
    self.w0 = w0
    self.w1 = w1
    self.w2 = w2
    self.w3 = w3
  }

  /// Read the 32 bytes at `offset`. The caller has bounded the extent.
  public init(_ bytes: UnsafeRawBufferPointer, at offset: Int) {
    w0 = littleWord(bytes, at: offset, count: 8)
    w1 = littleWord(bytes, at: offset + 8, count: 8)
    w2 = littleWord(bytes, at: offset + 16, count: 8)
    w3 = littleWord(bytes, at: offset + 24, count: 8)
  }

  public var isZero: Bool { (w0 | w1 | w2 | w3) == 0 }

  public static func == (lhs: Digest256, rhs: Digest256) -> Bool {
    ((lhs.w0 ^ rhs.w0) | (lhs.w1 ^ rhs.w1) | (lhs.w2 ^ rhs.w2) | (lhs.w3 ^ rhs.w3)) == 0
  }

  public func byte(_ index: Int) -> UInt8 {
    let word: UInt64
    switch index >> 3 {
    case 0: word = w0
    case 1: word = w1
    case 2: word = w2
    default: word = w3
    }
    return UInt8(truncatingIfNeeded: word >> (UInt64(index & 7) * 8))
  }

  /// Write the 32 bytes at `offset`. The caller has bounded the extent.
  public func write(into bytes: UnsafeMutableRawBufferPointer, at offset: Int) {
    for i in 0..<32 { bytes[offset + i] = byte(i) }
  }
}

@inlinable package func littleWord(_ bytes: UnsafeRawBufferPointer, at offset: Int, count: Int) -> UInt64 {
  var value: UInt64 = 0
  for i in 0..<count { value |= UInt64(bytes[offset + i]) << (UInt64(i) * 8) }
  return value
}

@inlinable package func putLittle(
  _ bytes: UnsafeMutableRawBufferPointer, at offset: Int, count: Int, value: UInt64
) {
  for i in 0..<count {
    bytes[offset + i] = UInt8(truncatingIfNeeded: value >> (UInt64(i) * 8))
  }
}

/// Streaming SHA-256 (FIPS 180-4) over caller-owned bytes, without allocation.
public struct SHA256 {
  var state: InlineArray<8, UInt32>
  var block: InlineArray<64, UInt8>
  var filled: Int
  var length: UInt64

  public init() {
    state = [
      0x6a09_e667, 0xbb67_ae85, 0x3c6e_f372, 0xa54f_f53a,
      0x510e_527f, 0x9b05_688c, 0x1f83_d9ab, 0x5be0_cd19,
    ]
    block = InlineArray(repeating: 0)
    filled = 0
    length = 0
  }

  public mutating func update(_ bytes: UnsafeRawBufferPointer) {
    length &+= UInt64(bytes.count)
    var position = 0
    while position < bytes.count {
      if filled == 0 && bytes.count - position >= 64 {
        compress(bytes, at: position)
        position += 64
        continue
      }
      // A partial block: take what fills it, or all that is left.
      let take = min(64 - filled, bytes.count - position)
      for i in 0..<take { block[filled + i] = bytes[position + i] }
      filled += take
      position += take
      if filled == 64 { flushBlock() }
    }
  }

  public consuming func finish() -> Digest256 {
    let bits = length &* 8
    block[filled] = 0x80
    filled += 1
    if filled > 56 {
      while filled < 64 {
        block[filled] = 0
        filled += 1
      }
      flushBlock()
    }
    while filled < 56 {
      block[filled] = 0
      filled += 1
    }
    for i in 0..<8 {
      block[56 + i] = UInt8(truncatingIfNeeded: bits >> (UInt64(7 - i) * 8))
    }
    filled = 64
    flushBlock()
    var words = InlineArray<4, UInt64>(repeating: 0)
    for i in 0..<32 {
      let byte = UInt8(truncatingIfNeeded: state[i >> 2] >> (UInt32(3 - (i & 3)) * 8))
      words[i >> 3] |= UInt64(byte) << (UInt64(i & 7) * 8)
    }
    return Digest256(w0: words[0], w1: words[1], w2: words[2], w3: words[3])
  }

  /// How many bytes have been taken.
  public var count: UInt64 { length }

  /// Write, in 104 bytes, the hash of the bytes taken so far as it stands,
  /// so that hashing continues from a copy of it later (`init(restoring:)`): the eight
  /// working words, the count of bytes taken and the bytes of the block
  /// that is not full yet. The caller has bounded the extent.
  public func save(into bytes: UnsafeMutableRawBufferPointer, at offset: Int) {
    for i in 0..<8 {
      putLittle(bytes, at: offset + i * 4, count: 4, value: UInt64(state[i]))
    }
    putLittle(bytes, at: offset + 32, count: 8, value: length)
    for i in 0..<64 { bytes[offset + 40 + i] = i < filled ? block[i] : 0 }
  }

  /// The hash `save(into:)` wrote at `offset`. What comes of continuing it
  /// is as good as the bytes read here: the caller compares the result with
  /// a digest it trusts. The caller has bounded the extent.
  public init(restoring bytes: UnsafeRawBufferPointer, at offset: Int) {
    self.init()
    for i in 0..<8 {
      state[i] = UInt32(truncatingIfNeeded: littleWord(bytes, at: offset + i * 4, count: 4))
    }
    length = littleWord(bytes, at: offset + 32, count: 8)
    filled = Int(length & 63)
    for i in 0..<filled { block[i] = bytes[offset + 40 + i] }
  }

  public static func hash(_ bytes: UnsafeRawBufferPointer) -> Digest256 {
    var hasher = SHA256()
    hasher.update(bytes)
    return hasher.finish()
  }

  private mutating func flushBlock() {
    var copy = block
    withUnsafeBytes(of: &copy) { compress($0, at: 0) }
    filled = 0
  }

  private mutating func compress(_ bytes: UnsafeRawBufferPointer, at offset: Int) {
    var w = InlineArray<64, UInt32>(repeating: 0)
    for i in 0..<16 {
      w[i] = UInt32(
        bigEndian: bytes.loadUnaligned(fromByteOffset: offset + i * 4, as: UInt32.self))
    }
    let k = sha256Constants
    for i in 16..<64 {
      let s0 = rotate(w[i - 15], 7) ^ rotate(w[i - 15], 18) ^ (w[i - 15] >> 3)
      let s1 = rotate(w[i - 2], 17) ^ rotate(w[i - 2], 19) ^ (w[i - 2] >> 10)
      w[i] = w[i - 16] &+ s0 &+ w[i - 7] &+ s1
    }
    var a = state[0], b = state[1], c = state[2], d = state[3]
    var e = state[4], f = state[5], g = state[6], h = state[7]
    for i in 0..<64 {
      let s1 = rotate(e, 6) ^ rotate(e, 11) ^ rotate(e, 25)
      let choice = (e & f) ^ (~e & g)
      let t1 = h &+ s1 &+ choice &+ k[i] &+ w[i]
      let s0 = rotate(a, 2) ^ rotate(a, 13) ^ rotate(a, 22)
      let majority = (a & b) ^ (a & c) ^ (b & c)
      let t2 = s0 &+ majority
      h = g
      g = f
      f = e
      e = d &+ t1
      d = c
      c = b
      b = a
      a = t1 &+ t2
    }
    state[0] &+= a
    state[1] &+= b
    state[2] &+= c
    state[3] &+= d
    state[4] &+= e
    state[5] &+= f
    state[6] &+= g
    state[7] &+= h
  }
}

@inline(__always) private func rotate(_ value: UInt32, _ count: UInt32) -> UInt32 {
  (value >> count) | (value << (32 - count))
}

private let sha256Constants: InlineArray<64, UInt32> = [
  0x428a_2f98, 0x7137_4491, 0xb5c0_fbcf, 0xe9b5_dba5, 0x3956_c25b, 0x59f1_11f1, 0x923f_82a4,
  0xab1c_5ed5, 0xd807_aa98, 0x1283_5b01, 0x2431_85be, 0x550c_7dc3, 0x72be_5d74, 0x80de_b1fe,
  0x9bdc_06a7, 0xc19b_f174, 0xe49b_69c1, 0xefbe_4786, 0x0fc1_9dc6, 0x240c_a1cc, 0x2de9_2c6f,
  0x4a74_84aa, 0x5cb0_a9dc, 0x76f9_88da, 0x983e_5152, 0xa831_c66d, 0xb003_27c8, 0xbf59_7fc7,
  0xc6e0_0bf3, 0xd5a7_9147, 0x06ca_6351, 0x1429_2967, 0x27b7_0a85, 0x2e1b_2138, 0x4d2c_6dfc,
  0x5338_0d13, 0x650a_7354, 0x766a_0abb, 0x81c2_c92e, 0x9272_2c85, 0xa2bf_e8a1, 0xa81a_664b,
  0xc24b_8b70, 0xc76c_51a3, 0xd192_e819, 0xd699_0624, 0xf40e_3585, 0x106a_a070, 0x19a4_c116,
  0x1e37_6c08, 0x2748_774c, 0x34b0_bcb5, 0x391c_0cb3, 0x4ed8_aa4a, 0x5b9c_ca4f, 0x682e_6ff3,
  0x748f_82ee, 0x78a5_636f, 0x84c8_7814, 0x8cc7_0208, 0x90be_fffa, 0xa450_6ceb, 0xbef9_a3f7,
  0xc671_78f2,
]
