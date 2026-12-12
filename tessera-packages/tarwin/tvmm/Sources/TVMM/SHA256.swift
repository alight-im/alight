// SHA-256 (FIPS 180-4) for the virtual TPM's measurement bank. The vTPM keeps
// this primitive inside its own trust boundary: host storage or boot-chain code
// may move bytes, but never chooses what a PCR extension means.
struct TPM2SHA256 {
  private var h: (UInt32, UInt32, UInt32, UInt32, UInt32, UInt32, UInt32, UInt32) = (
    0x6a09_e667, 0xbb67_ae85, 0x3c6e_f372, 0xa54f_f53a,
    0x510e_527f, 0x9b05_688c, 0x1f83_d9ab, 0x5be0_cd19
  )
  private var block = InlineArray<64, UInt8>(repeating: 0)
  private var fill = 0
  private var total: UInt64 = 0
  private var finished = false

  private static let roundConstants: [UInt32] = [
    0x428a_2f98, 0x7137_4491, 0xb5c0_fbcf, 0xe9b5_dba5, 0x3956_c25b, 0x59f1_11f1,
    0x923f_82a4, 0xab1c_5ed5, 0xd807_aa98, 0x1283_5b01, 0x2431_85be, 0x550c_7dc3,
    0x72be_5d74, 0x80de_b1fe, 0x9bdc_06a7, 0xc19b_f174, 0xe49b_69c1, 0xefbe_4786,
    0x0fc1_9dc6, 0x240c_a1cc, 0x2de9_2c6f, 0x4a74_84aa, 0x5cb0_a9dc, 0x76f9_88da,
    0x983e_5152, 0xa831_c66d, 0xb003_27c8, 0xbf59_7fc7, 0xc6e0_0bf3, 0xd5a7_9147,
    0x06ca_6351, 0x1429_2967, 0x27b7_0a85, 0x2e1b_2138, 0x4d2c_6dfc, 0x5338_0d13,
    0x650a_7354, 0x766a_0abb, 0x81c2_c92e, 0x9272_2c85, 0xa2bf_e8a1, 0xa81a_664b,
    0xc24b_8b70, 0xc76c_51a3, 0xd192_e819, 0xd699_0624, 0xf40e_3585, 0x106a_a070,
    0x19a4_c116, 0x1e37_6c08, 0x2748_774c, 0x34b0_bcb5, 0x391c_0cb3, 0x4ed8_aa4a,
    0x5b9c_ca4f, 0x682e_6ff3, 0x748f_82ee, 0x78a5_636f, 0x84c8_7814, 0x8cc7_0208,
    0x90be_fffa, 0xa450_6ceb, 0xbef9_a3f7, 0xc671_78f2,
  ]

  @inline(__always) private static func rotate(_ word: UInt32, _ bits: Int) -> UInt32 {
    (word >> bits) | (word << (32 - bits))
  }

  private mutating func compress() {
    var w = InlineArray<64, UInt32>(repeating: 0)
    for i in 0..<16 {
      w[i] = UInt32(block[4 * i]) << 24 | UInt32(block[4 * i + 1]) << 16
        | UInt32(block[4 * i + 2]) << 8 | UInt32(block[4 * i + 3])
    }
    for i in 16..<64 {
      let x = w[i - 15]
      let y = w[i - 2]
      w[i] = w[i - 16] &+ (Self.rotate(x, 7) ^ Self.rotate(x, 18) ^ (x >> 3))
        &+ w[i - 7] &+ (Self.rotate(y, 17) ^ Self.rotate(y, 19) ^ (y >> 10))
    }
    var a = h.0, b = h.1, c = h.2, d = h.3
    var e = h.4, f = h.5, g = h.6, hh = h.7
    for i in 0..<64 {
      let first = hh &+ (Self.rotate(e, 6) ^ Self.rotate(e, 11) ^ Self.rotate(e, 25))
        &+ ((e & f) ^ (~e & g)) &+ Self.roundConstants[i] &+ w[i]
      let second = (Self.rotate(a, 2) ^ Self.rotate(a, 13) ^ Self.rotate(a, 22))
        &+ ((a & b) ^ (a & c) ^ (b & c))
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

  mutating func add(_ bytes: [UInt8]) {
    guard !finished else { return }
    var index = 0
    if fill != 0 {
      let take = min(64 - fill, bytes.count)
      for i in 0..<take { block[fill + i] = bytes[i] }
      fill += take
      index += take
      total &+= UInt64(take)
      if fill == 64 {
        compress()
        fill = 0
      }
    }
    while bytes.count - index >= 64 {
      for i in 0..<64 { block[i] = bytes[index + i] }
      compress()
      total &+= 64
      fill = 0
      index += 64
    }
    if index < bytes.count {
      let left = bytes.count - index
      for i in 0..<left { block[i] = bytes[index + i] }
      fill = left
      total &+= UInt64(left)
    }
  }

  private mutating func addByte(_ byte: UInt8) {
    block[fill] = byte
    fill += 1
    total &+= 1
    if fill == 64 {
      compress()
      fill = 0
    }
  }

  mutating func finish() -> [UInt8] {
    guard !finished else { return [] }
    finished = true
    let bits = total &* 8
    addByte(0x80)
    while fill != 56 { addByte(0) }
    for i in 0..<8 { addByte(UInt8(truncatingIfNeeded: bits >> UInt64(56 - 8 * i))) }
    var out = [UInt8](repeating: 0, count: 32)
    let words: (UInt32, UInt32, UInt32, UInt32, UInt32, UInt32, UInt32, UInt32) = h
    let outputWords: [UInt32] = [words.0, words.1, words.2, words.3, words.4, words.5, words.6, words.7]
    for i in 0..<32 {
      out[i] = UInt8(truncatingIfNeeded: outputWords[i / 4] >> UInt32(24 - 8 * (i % 4)))
    }
    return out
  }

  static func hash(_ bytes: [UInt8]) -> [UInt8] {
    var state = TPM2SHA256()
    state.add(bytes)
    return state.finish()
  }
}

extension TPM2SHA256 {
  /// The complete streaming state in a stopped machine's record. A sequence
  /// object paused mid-message is guest-observable state: a snapshot that
  /// dropped it would let the same handle complete with a different digest
  /// after a restore, which no power boundary excuses.
  func encodeState(into out: inout StateWriter) {
    let words: [UInt32] = [h.0, h.1, h.2, h.3, h.4, h.5, h.6, h.7]
    for word in words { out.put(UInt64(word), 4) }
    out.put(total, 8)
    out.put(UInt64(fill), 1)
    for index in 0..<64 { out.put(UInt64(block[index]), 1) }
    out.put(finished)
  }

  /// The inverse of `encodeState`. A finished state is terminal: no live
  /// sequence can hold one, so a record containing it is foreign state.
  static func decodeState(from reader: inout StateReader) -> TPM2SHA256? {
    var state = TPM2SHA256()
    let words = (0..<8).map { _ in UInt32(reader.take(4)) }
    state.h = (words[0], words[1], words[2], words[3], words[4], words[5], words[6], words[7])
    state.total = reader.take(8)
    let fill = Int(reader.take(1))
    var block = InlineArray<64, UInt8>(repeating: 0)
    for index in 0..<64 { block[index] = UInt8(reader.take(1)) }
    let finished = reader.flag()
    guard !reader.failed, !finished, fill < 64 else { return nil }
    // `total` and `fill` are not independent: the uncounted bytes of a block
    // are exactly the total modulo the block size. Anything else is foreign.
    guard state.total % 64 == UInt64(fill) else { return nil }
    state.fill = fill
    state.block = block
    return state
  }
}
