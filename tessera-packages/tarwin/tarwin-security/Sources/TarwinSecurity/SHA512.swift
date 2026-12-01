// SHA-512 (FIPS 180-4) for kernel cryptographic verification. Non-allocating
// streaming state: callers hash immutable byte strands without heap traffic,
// so the implementation runs on any kernel context that permits plain
// arithmetic. Verification inputs are public, so the compression function
// does not constant-time discipline beyond what the architecture gives every
// kernel path; no secret key material ever enters this digest in Tarwin's
// code-signing use.

public struct SHA512 {
  private var h: (UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64) = (
    0x6A09E667F3BCC908, 0xBB67AE8584CAA73B, 0x3C6EF372FE94F82B, 0xA54FF53A5F1D36F1,
    0x510E527FADE682D1, 0x9B05688C2B3E6C1F, 0x1F83D9ABFB41BD6B, 0x5BE0CD19137E2179
  )
  private var block = InlineArray<128, UInt8>(repeating: 0)
  private var blockFill = 0
  private var totalLow: UInt64 = 0
  private var totalHigh: UInt64 = 0

  public init() {}

  private static let k: InlineArray<80, UInt64> = [
    0x428A2F98D728AE22, 0x7137449123EF65CD, 0xB5C0FBCFEC4D3B2F, 0xE9B5DBA58189DBBC,
    0x3956C25BF348B538, 0x59F111F1B605D019, 0x923F82A4AF194F9B, 0xAB1C5ED5DA6D8118,
    0xD807AA98A3030242, 0x12835B0145706FBE, 0x243185BE4EE4B28C, 0x550C7DC3D5FFB4E2,
    0x72BE5D74F27B896F, 0x80DEB1FE3B1696B1, 0x9BDC06A725C71235, 0xC19BF174CF692694,
    0xE49B69C19EF14AD2, 0xEFBE4786384F25E3, 0x0FC19DC68B8CD5B5, 0x240CA1CC77AC9C65,
    0x2DE92C6F592B0275, 0x4A7484AA6EA6E483, 0x5CB0A9DCBD41FBD4, 0x76F988DA831153B5,
    0x983E5152EE66DFAB, 0xA831C66D2DB43210, 0xB00327C898FB213F, 0xBF597FC7BEEF0EE4,
    0xC6E00BF33DA88FC2, 0xD5A79147930AA725, 0x06CA6351E003826F, 0x142929670A0E6E70,
    0x27B70A8546D22FFC, 0x2E1B21385C26C926, 0x4D2C6DFC5AC42AED, 0x53380D139D95B3DF,
    0x650A73548BAF63DE, 0x766A0ABB3C77B2A8, 0x81C2C92E47EDAEE6, 0x92722C851482353B,
    0xA2BFE8A14CF10364, 0xA81A664BBC423001, 0xC24B8B70D0F89791, 0xC76C51A30654BE30,
    0xD192E819D6EF5218, 0xD69906245565A910, 0xF40E35855771202A, 0x106AA07032BBD1B8,
    0x19A4C116B8D2D0C8, 0x1E376C085141AB53, 0x2748774CDF8EEB99, 0x34B0BCB5E19B48A8,
    0x391C0CB3C5C95A63, 0x4ED8AA4AE3418ACB, 0x5B9CCA4F7763E373, 0x682E6FF3D6B2B8A3,
    0x748F82EE5DEFB2FC, 0x78A5636F43172F60, 0x84C87814A1F0AB72, 0x8CC702081A6439EC,
    0x90BEFFFA23631E28, 0xA4506CEBDE82BDE9, 0xBEF9A3F7B2C67915, 0xC67178F2E372532B,
    0xCA273ECEEA26619C, 0xD186B8C721C0C207, 0xEADA7DD6CDE0EB1E, 0xF57D4F7FEE6ED178,
    0x06F067AA72176FBA, 0x0A637DC5A2C898A6, 0x113F9804BEF90DAE, 0x1B710B35131C471B,
    0x28DB77F523047D84, 0x32CAAB7B40C72493, 0x3C9EBE0A15C9BEBC, 0x431D67C49C100D4C,
    0x4CC5D4BECB3E42B6, 0x597F299CFC657E2A, 0x5FCB6FAB3AD6FAEC, 0x6C44198C4A475817,
  ]

  private mutating func countBytes(_ n: UInt64) {
    let (sum, overflow) = totalLow.addingReportingOverflow(n)
    totalLow = sum
    if overflow { totalHigh &+= 1 }
  }

  private mutating func compress(_ bytes: UnsafeRawBufferPointer) {
    var w = InlineArray<80, UInt64>(repeating: 0)
    for i in 0..<16 {
      var v: UInt64 = 0
      for j in 0..<8 {
        v = (v << 8) | UInt64(bytes[i * 8 + j])
      }
      w[i] = v
    }
    for i in 16..<80 {
      let s0 = w[i - 15].rotateRight(1) ^ w[i - 15].rotateRight(8) ^ (w[i - 15] >> 7)
      let s1 = w[i - 2].rotateRight(19) ^ w[i - 2].rotateRight(61) ^ (w[i - 2] >> 6)
      w[i] = w[i - 16] &+ s0 &+ w[i - 7] &+ s1
    }
    var a = h.0, b = h.1, c = h.2, d = h.3, e = h.4, f = h.5, g = h.6, hh = h.7
    for i in 0..<80 {
      let s1 = e.rotateRight(14) ^ e.rotateRight(18) ^ e.rotateRight(41)
      let ch = (e & f) ^ ((~e) & g)
      let t1 = hh &+ s1 &+ ch &+ SHA512.k[i] &+ w[i]
      let s0 = a.rotateRight(28) ^ a.rotateRight(34) ^ a.rotateRight(39)
      let maj = (a & b) ^ (a & c) ^ (b & c)
      let t2 = s0 &+ maj
      hh = g
      g = f
      f = e
      e = d &+ t1
      d = c
      c = b
      b = a
      a = t1 &+ t2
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
    guard let base = bytes.baseAddress, bytes.count > 0 else {
      countBytes(UInt64(bytes.count))
      return
    }
    countBytes(UInt64(bytes.count))
    var pos = 0
    if blockFill > 0 {
      let take = min(128 - blockFill, bytes.count)
      for i in 0..<take { block[blockFill + i] = bytes[pos + i] }
      blockFill += take
      pos += take
      if blockFill == 128 {
        var completeBlock = block
        withUnsafeBytes(of: &completeBlock) { compress($0) }
        blockFill = 0
      }
    }
    while pos + 128 <= bytes.count {
      compress(UnsafeRawBufferPointer(start: base + pos, count: 128))
      pos += 128
    }
    while pos < bytes.count {
      block[blockFill] = bytes[pos]
      blockFill += 1
      pos += 1
    }
  }

  /// Finalize into a 64-byte big-endian-per-word digest. The bit count is a
  /// 128-bit big-endian length as FIPS 180-4 requires.
  public mutating func finalize(into output: UnsafeMutableRawBufferPointer) {
    guard output.count >= 64 else { return }
    let bitLow = totalLow &* 8
    let bitHigh = (totalHigh &* 8) &+ (totalLow >> 61)
    block[blockFill] = 0x80
    blockFill += 1
    if blockFill > 112 {
      while blockFill < 128 {
        block[blockFill] = 0
        blockFill += 1
      }
      var completeBlock = block
      withUnsafeBytes(of: &completeBlock) { compress($0) }
      blockFill = 0
    }
    while blockFill < 112 {
      block[blockFill] = 0
      blockFill += 1
    }
    for i in 0..<8 {
      block[112 + i] = UInt8(truncatingIfNeeded: bitHigh >> (56 - i * 8))
      block[120 + i] = UInt8(truncatingIfNeeded: bitLow >> (56 - i * 8))
    }
    var completeBlock = block
    withUnsafeBytes(of: &completeBlock) { compress($0) }
    let words: InlineArray<8, UInt64> = [h.0, h.1, h.2, h.3, h.4, h.5, h.6, h.7]
    for word in 0..<8 {
      for i in 0..<8 {
        output[word * 8 + i] = UInt8(truncatingIfNeeded: words[word] >> (56 - i * 8))
      }
    }
  }
}

extension UInt64 {
  @inline(__always)
  fileprivate func rotateRight(_ n: UInt64) -> UInt64 {
    (self >> n) | (self << (64 - n))
  }
}

/// One-shot helper for callers that hold a whole message.
public func sha512(
  _ bytes: UnsafeRawBufferPointer, into output: UnsafeMutableRawBufferPointer
) {
  var state = SHA512()
  state.update(bytes)
  state.finalize(into: output)
}
