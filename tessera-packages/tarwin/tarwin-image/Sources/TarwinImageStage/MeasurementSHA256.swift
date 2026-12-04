// Streaming SHA-256 for staged measurement evidence. The staged boot set is
// copied through bounded chunks, so the measurement of those exact bytes must
// not require either the archive or the memory image to be resident first.
// This implementation is the portable software hash of the same SHA-256
// contract tarboot's measured boot records; it carries no platform state or
// authority beyond the digest bytes.

private let stagedSHA256RoundConstants: InlineArray<64, UInt32> = [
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

private func stagedSHA256Rotate(_ word: UInt32, _ count: Int) -> UInt32 {
  (word >> count) | (word << (32 - count))
}

/// Incremental SHA-256 over measurement input arriving in bounded chunks.
///
/// Append exactly the byte stream being measured once, then finish it. A
/// stream cannot be appended after finishing, so a partial digest can never
/// be mistaken for the measurement of the complete artifact. Length bits wrap
/// modulo 2^64 exactly as SHA-256 defines.
public struct StagedMeasurementSHA256Stream {
  private var state: InlineArray<8, UInt32> = [
    0x6a09_e667, 0xbb67_ae85, 0x3c6e_f372, 0xa54f_f53a,
    0x510e_527f, 0x9b05_688c, 0x1f83_d9ab, 0x5be0_cd19,
  ]
  private var pending = InlineArray<64, UInt8>(repeating: 0)
  private var pendingCount = 0
  private var byteCount: UInt64 = 0
  private var finished = false

  public init() {}

  private mutating func compressPending() {
    var schedule = InlineArray<16, UInt32>(repeating: 0)
    for index in 0..<64 {
      schedule[index >> 2] = (schedule[index >> 2] << 8) | UInt32(pending[index])
    }
    var a = state[0]
    var b = state[1]
    var c = state[2]
    var d = state[3]
    var e = state[4]
    var f = state[5]
    var g = state[6]
    var h = state[7]
    for round in 0..<64 {
      let slot = round & 15
      if round >= 16 {
        let x = schedule[(slot + 1) & 15]
        let y = schedule[(slot + 14) & 15]
        schedule[slot] =
          schedule[slot] &+ (stagedSHA256Rotate(x, 7) ^ stagedSHA256Rotate(x, 18) ^ (x >> 3))
          &+ schedule[(slot + 9) & 15]
          &+ (stagedSHA256Rotate(y, 17) ^ stagedSHA256Rotate(y, 19) ^ (y >> 10))
      }
      let first =
        h &+ (stagedSHA256Rotate(e, 6) ^ stagedSHA256Rotate(e, 11) ^ stagedSHA256Rotate(e, 25))
        &+ ((e & f) ^ (~e & g)) &+ stagedSHA256RoundConstants[round] &+ schedule[slot]
      let second =
        (stagedSHA256Rotate(a, 2) ^ stagedSHA256Rotate(a, 13) ^ stagedSHA256Rotate(a, 22))
        &+ ((a & b) ^ (a & c) ^ (b & c))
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
  }

  private mutating func appendByte(_ byte: UInt8) {
    pending[pendingCount] = byte
    pendingCount += 1
    if pendingCount == 64 {
      compressPending()
      pendingCount = 0
    }
  }

  /// Append bytes in arrival order. False means the stream was already
  /// finished; the bytes are not consumed in that case.
  @discardableResult
  public mutating func append(_ bytes: UnsafeRawBufferPointer) -> Bool {
    guard !finished else { return false }
    byteCount &+= UInt64(bytes.count)
    for index in 0..<bytes.count { appendByte(bytes[index]) }
    return true
  }

  /// Finish the measured byte stream and return its SHA-256 digest. The
  /// stream cannot produce a second digest or accept further bytes afterwards.
  public mutating func finish() -> InlineArray<32, UInt8>? {
    guard !finished else { return nil }
    finished = true
    let bitCount = byteCount &* 8
    appendByte(0x80)
    while pendingCount != 56 { appendByte(0) }
    for shift in stride(from: 56, through: 0, by: -8) {
      appendByte(UInt8(truncatingIfNeeded: bitCount >> UInt64(shift)))
    }
    var digest = InlineArray<32, UInt8>(repeating: 0)
    for index in 0..<32 {
      digest[index] = UInt8(truncatingIfNeeded: state[index >> 2] >> (24 - 8 * (index & 3)))
    }
    return digest
  }
}
