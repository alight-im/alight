private let sha256RoundConstants: InlineArray<64, UInt32> = [
  0x428a_2f98, 0x7137_4491, 0xb5c0_fbcf, 0xe9b5_dba5, 0x3956_c25b, 0x59f1_11f1, 0x923f_82a4, 0xab1c_5ed5,
  0xd807_aa98, 0x1283_5b01, 0x2431_85be, 0x550c_7dc3, 0x72be_5d74, 0x80de_b1fe, 0x9bdc_06a7, 0xc19b_f174,
  0xe49b_69c1, 0xefbe_4786, 0x0fc1_9dc6, 0x240c_a1cc, 0x2de9_2c6f, 0x4a74_84aa, 0x5cb0_a9dc, 0x76f9_88da,
  0x983e_5152, 0xa831_c66d, 0xb003_27c8, 0xbf59_7fc7, 0xc6e0_0bf3, 0xd5a7_9147, 0x06ca_6351, 0x1429_2967,
  0x27b7_0a85, 0x2e1b_2138, 0x4d2c_6dfc, 0x5338_0d13, 0x650a_7354, 0x766a_0abb, 0x81c2_c92e, 0x9272_2c85,
  0xa2bf_e8a1, 0xa81a_664b, 0xc24b_8b70, 0xc76c_51a3, 0xd192_e819, 0xd699_0624, 0xf40e_3585, 0x106a_a070,
  0x19a4_c116, 0x1e37_6c08, 0x2748_774c, 0x34b0_bcb5, 0x391c_0cb3, 0x4ed8_aa4a, 0x5b9c_ca4f, 0x682e_6ff3,
  0x748f_82ee, 0x78a5_636f, 0x84c8_7814, 0x8cc7_0208, 0x90be_fffa, 0xa450_6ceb, 0xbef9_a3f7, 0xc671_78f2,
]

private func rotate32(_ word: UInt32, _ count: Int) -> UInt32 {
  (word >> count) | (word << (32 - count))
}

private struct CertificateSHA256 {
  private var state: InlineArray<8, UInt32> = [
    0x6a09_e667, 0xbb67_ae85, 0x3c6e_f372, 0xa54f_f53a,
    0x510e_527f, 0x9b05_688c, 0x1f83_d9ab, 0x5be0_cd19,
  ]
  private var block = InlineArray<16, UInt32>(repeating: 0)
  private var length: UInt64 = 0

  mutating func put(_ byte: UInt8) {
    let pos = Int(length & 63)
    block[pos >> 2] = (block[pos >> 2] << 8) | UInt32(byte)
    length += 1
    if pos == 63 { compress() }
  }

  mutating func finish() -> InlineArray<32, UInt8> {
    let len = length
    put(0x80)
    while length % 64 != 56 { put(0) }
    for shift in stride(from: 56, through: 0, by: -8) {
      put(UInt8(truncatingIfNeeded: (len << 3) >> shift))
    }
    var result = InlineArray<32, UInt8>(repeating: 0)
    for i in 0..<32 { result[i] = UInt8(truncatingIfNeeded: state[i >> 2] >> (24 - 8 * (i & 3))) }
    return result
  }

  private mutating func compress() {
    var a = state[0], b = state[1], c = state[2], d = state[3]
    var e = state[4], f = state[5], g = state[6], h = state[7]
    for round in 0..<64 {
      let slot = round & 15
      if round >= 16 {
        let x = block[(slot + 1) & 15]
        let y = block[(slot + 14) & 15]
        block[slot] = block[slot]
          &+ (rotate32(x, 7) ^ rotate32(x, 18) ^ (x >> 3))
          &+ block[(slot + 9) & 15]
          &+ (rotate32(y, 17) ^ rotate32(y, 19) ^ (y >> 10))
      }
      let first = h
        &+ (rotate32(e, 6) ^ rotate32(e, 11) ^ rotate32(e, 25))
        &+ ((e & f) ^ (~e & g)) &+ sha256RoundConstants[round] &+ block[slot]
      let second = (rotate32(a, 2) ^ rotate32(a, 13) ^ rotate32(a, 22))
        &+ ((a & b) ^ (a & c) ^ (b & c))
      h = g; g = f; f = e; e = d &+ first
      d = c; c = b; b = a; a = first &+ second
    }
    state[0] &+= a; state[1] &+= b; state[2] &+= c; state[3] &+= d
    state[4] &+= e; state[5] &+= f; state[6] &+= g; state[7] &+= h
  }
}

/// The fixed-size result of one certificate transcript digest.
///
/// `bytes` always has 64 inline bytes so SHA-256, SHA-384 and SHA-512 share
/// one allocation-free representation; only the first `count` bytes are the
/// digest. The type carries public verification evidence, never secret key
/// material.
public struct RSADigestValue {
  public var bytes = InlineArray<64, UInt8>(repeating: 0)
  public var count: Int

  init(count: Int) { self.count = count }
}

/// Byte-at-a-time or strand streaming digest state for RSA and ECDSA
/// certificate-signature verification.
///
/// The implementation is allocation-free and uses the exact FIPS 180-4
/// variant selected at initialization. `finish()` is terminal for this
/// value; create another stream for another transcript.
public struct RSADigestStream {
  private var sha256 = CertificateSHA256()
  private var sha512 = CertificateSHA512()
  private var sha384 = CertificateSHA512(sha384: true)
  private let kind: ChainDigest

  /// Make empty digest state for `kind`.
  public init(_ kind: ChainDigest) { self.kind = kind }

  /// Append one transcript byte.
  public mutating func put(_ byte: UInt8) {
    switch kind {
    case .sha256: sha256.put(byte)
    case .sha384: sha384.put(byte)
    case .sha512: sha512.put(byte)
    }
  }

  /// Append every byte of `bytes` in order.
  public mutating func put(_ bytes: UnsafeRawBufferPointer) {
    for i in 0..<bytes.count { put(bytes[i]) }
  }

  /// Finish the stream and return the exact digest length for `kind`.
  public mutating func finish() -> RSADigestValue {
    var result = RSADigestValue(count: kind.byteCount)
    switch kind {
    case .sha256:
      let digest = sha256.finish()
      for i in 0..<32 { result.bytes[i] = digest[i] }
    case .sha384:
      let digest = sha384.finish()
      for i in 0..<48 { result.bytes[i] = digest[i] }
    case .sha512:
      let digest = sha512.finish()
      for i in 0..<64 { result.bytes[i] = digest[i] }
    }
    return result
  }
}
