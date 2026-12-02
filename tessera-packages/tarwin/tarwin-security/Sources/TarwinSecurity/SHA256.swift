// SHA-256 (FIPS 180-4) for kernel cryptographic verification. Non-allocating
// streaming state: callers hash immutable byte strands without heap traffic.
// Tarwin uses this for the SHA-256 PCR bank and the fixed-size TPM quote
// challenge, both public verification inputs rather than secret key material.

public struct SHA256 {
  private var h: (UInt32, UInt32, UInt32, UInt32, UInt32, UInt32, UInt32, UInt32) = (
    0x6a09_e667, 0xbb67_ae85, 0x3c6e_f372, 0xa54f_f53a,
    0x510e_527f, 0x9b05_688c, 0x1f83_d9ab, 0x5be0_cd19
  )
  private var block = InlineArray<64, UInt8>(repeating: 0)
  private var blockFill = 0
  private var totalLength: UInt64 = 0

  public init() {}

  private static let k: InlineArray<64, UInt32> = [
    0x428a_2f98, 0x7137_4491, 0xb5c0_fbcf, 0xe9b5_dba5,
    0x3956_c25b, 0x59f1_11f1, 0x923f_82a4, 0xab1c_5ed5,
    0xd807_aa98, 0x1283_5b01, 0x2431_85be, 0x550c_7dc3,
    0x72be_5d74, 0x80de_b1fe, 0x9bdc_06a7, 0xc19b_f174,
    0xe49b_69c1, 0xefbe_4786, 0x0fc1_9dc6, 0x240c_a1cc,
    0x2de9_2c6f, 0x4a74_84aa, 0x5cb0_a9dc, 0x76f9_88da,
    0x983e_5152, 0xa831_c66d, 0xb003_27c8, 0xbf59_7fc7,
    0xc6e0_0bf3, 0xd5a7_9147, 0x06ca_6351, 0x1429_2967,
    0x27b7_0a85, 0x2e1b_2138, 0x4d2c_6dfc, 0x5338_0d13,
    0x650a_7354, 0x766a_0abb, 0x81c2_c92e, 0x9272_2c85,
    0xa2bf_e8a1, 0xa81a_664b, 0xc24b_8b70, 0xc76c_51a3,
    0xd192_e819, 0xd699_0624, 0xf40e_3585, 0x106a_a070,
    0x19a4_c116, 0x1e37_6c08, 0x2748_774c, 0x34b0_bcb5,
    0x391c_0cb3, 0x4ed8_aa4a, 0x5b9c_ca4f, 0x682e_6ff3,
    0x748f_82ee, 0x78a5_636f, 0x84c8_7814, 0x8cc7_0208,
    0x90be_fffa, 0xa450_6ceb, 0xbef9_a3f7, 0xc671_78f2,
  ]

  @inline(__always)
  private func rotate(_ word: UInt32, _ count: UInt32) -> UInt32 {
    (word >> count) | (word << (32 - count))
  }

  private mutating func compress(_ bytes: UnsafeRawBufferPointer) {
    var w = InlineArray<64, UInt32>(repeating: 0)
    for index in 0..<16 {
      var value = UInt32(0)
      for byte in 0..<4 {
        value = (value << 8) | UInt32(bytes[index * 4 + byte])
      }
      w[index] = value
    }
    for index in 16..<64 {
      let x = w[index - 15]
      let y = w[index - 2]
      let s0 = rotate(x, 7) ^ rotate(x, 18) ^ (x >> 3)
      let s1 = rotate(y, 17) ^ rotate(y, 19) ^ (y >> 10)
      w[index] = w[index - 16] &+ s0 &+ w[index - 7] &+ s1
    }

    var a = h.0, b = h.1, c = h.2, d = h.3
    var e = h.4, f = h.5, g = h.6, hh = h.7
    for index in 0..<64 {
      let sum1 = rotate(e, 6) ^ rotate(e, 11) ^ rotate(e, 25)
      let choose = (e & f) ^ ((~e) & g)
      let first = hh &+ sum1 &+ choose &+ SHA256.k[index] &+ w[index]
      let sum0 = rotate(a, 2) ^ rotate(a, 13) ^ rotate(a, 22)
      let majority = (a & b) ^ (a & c) ^ (b & c)
      let second = sum0 &+ majority
      hh = g
      g = f
      f = e
      e = d &+ first
      d = c
      c = b
      b = a
      a = first &+ second
    }
    h.0 &+= a
    h.1 &+= b
    h.2 &+= c
    h.3 &+= d
    h.4 &+= e
    h.5 &+= f
    h.6 &+= g
    h.7 &+= hh
  }

  public mutating func update(_ bytes: UnsafeRawBufferPointer) {
    totalLength &+= UInt64(bytes.count)
    guard let base = bytes.baseAddress, bytes.count > 0 else { return }
    var position = 0
    if blockFill > 0 {
      let take = min(64 - blockFill, bytes.count)
      for index in 0..<take { block[blockFill + index] = bytes[position + index] }
      blockFill += take
      position += take
      if blockFill == 64 {
        var completeBlock = block
        withUnsafeBytes(of: &completeBlock) { compress($0) }
        blockFill = 0
      }
    }
    while position + 64 <= bytes.count {
      compress(UnsafeRawBufferPointer(start: base + position, count: 64))
      position += 64
    }
    while position < bytes.count {
      block[blockFill] = bytes[position]
      blockFill += 1
      position += 1
    }
  }

  /// Finalize into a 32-byte big-endian-per-word digest. The bit count is the
  /// SHA-256 64-bit big-endian length modulo 2^64, as FIPS 180-4 specifies.
  public mutating func finalize(into output: UnsafeMutableRawBufferPointer) {
    guard output.count >= 32 else { return }
    let bitLength = totalLength &* 8
    block[blockFill] = 0x80
    blockFill += 1
    if blockFill > 56 {
      while blockFill < 64 {
        block[blockFill] = 0
        blockFill += 1
      }
      var completeBlock = block
      withUnsafeBytes(of: &completeBlock) { compress($0) }
      blockFill = 0
    }
    while blockFill < 56 {
      block[blockFill] = 0
      blockFill += 1
    }
    for index in 0..<8 {
      block[56 + index] = UInt8(truncatingIfNeeded: bitLength >> (56 - index * 8))
    }
    var completeBlock = block
    withUnsafeBytes(of: &completeBlock) { compress($0) }
    let words: InlineArray<8, UInt32> = [h.0, h.1, h.2, h.3, h.4, h.5, h.6, h.7]
    for word in 0..<8 {
      for index in 0..<4 {
        output[word * 4 + index] = UInt8(truncatingIfNeeded: words[word] >> (24 - index * 8))
      }
    }
  }
}

/// One-shot helper for callers that hold a whole message.
public func sha256(
  _ bytes: UnsafeRawBufferPointer, into output: UnsafeMutableRawBufferPointer
) {
  var state = SHA256()
  state.update(bytes)
  state.finalize(into: output)
}
