/// A TRFS reference digest: the SHA-256 bytes of the referenced plaintext
/// sector, stored in the reference's byte order. The four words are an
/// implementation representation only; encoding is always the original 32
/// digest bytes.
public struct TRFSJournalDigest: Equatable {
  let a, b, c, d: UInt64

  // Invariant: `bytes` addresses readable memory for its whole count.
  @unsafe public init?(_ bytes: UnsafeRawBufferPointer) {
    guard bytes.count == 32 else { return nil }
    a = unsafe bytes.journalWord(0)
    b = unsafe bytes.journalWord(8)
    c = unsafe bytes.journalWord(16)
    d = unsafe bytes.journalWord(24)
  }

  private init() {
    a = 0
    b = 0
    c = 0
    d = 0
  }

  static var zero: Self { Self() }

  // Invariant: `bytes` addresses writable memory for its whole count.
  @unsafe public func encode(into bytes: UnsafeMutableRawBufferPointer) -> Bool {
    guard bytes.count == 32 else { return false }
    unsafe bytes.journalPut(0, a)
    unsafe bytes.journalPut(8, b)
    unsafe bytes.journalPut(16, c)
    unsafe bytes.journalPut(24, d)
    return true
  }

  // Invariant: `at...at + 31` is inside writable memory `bytes` addresses.
  @unsafe func encode(into bytes: UnsafeMutableRawBufferPointer, at: Int) {
    unsafe bytes.journalPut(at, a)
    unsafe bytes.journalPut(at + 8, b)
    unsafe bytes.journalPut(at + 16, c)
    unsafe bytes.journalPut(at + 24, d)
  }
}

extension UnsafeRawBufferPointer {
  // Every caller has already checked the containing buffer's width.
  @unsafe func journalWord(_ at: Int) -> UInt64 {
    // Invariant: the caller's checked width covers `at...at + 7`.
    return unsafe UInt64(littleEndian: loadUnaligned(fromByteOffset: at, as: UInt64.self))
  }
}

extension UnsafeMutableRawBufferPointer {
  @unsafe func journalPut(_ at: Int, _ value: UInt64) {
    // Invariant: the caller's checked width covers `at...at + 7`.
    unsafe storeBytes(of: value.littleEndian, toByteOffset: at, as: UInt64.self)
  }
}

/// Non-allocating SHA-256 (FIPS 180-4) for anchor checksums. Authentication
/// remains inside TRFS: media and power-cut fault injection only move or lose
/// sectors and never choose the digest primitive. The implementation is fixed
/// storage, iterative and linear in the input.
struct TRFSJournalSHA256 {
  private var h: InlineArray<8, UInt32> = [
    0x6a09_e667, 0xbb67_ae85, 0x3c6e_f372, 0xa54f_f53a,
    0x510e_527f, 0x9b05_688c, 0x1f83_d9ab, 0x5be0_cd19,
  ]
  private var block = InlineArray<64, UInt8>(repeating: 0)
  private var fill = 0
  private var total: UInt64 = 0
  private var finished = false

  init() {}

  @discardableResult
  // Invariant: `bytes` addresses readable memory for its whole count.
  @unsafe mutating func add(_ bytes: UnsafeRawBufferPointer) -> Bool {
    guard !finished else { return false }
    var index = 0
    if fill != 0 {
      let n = min(64 - fill, bytes.count)
      // Invariant: `n` is no more than the input count and the block space
      // left before 64, so both sides stay inside their storage.
      for i in 0..<n { block[fill + i] = unsafe bytes[i] }
      fill += n
      index += n
      total &+= UInt64(n)
      if fill == 64 {
        compress()
        fill = 0
      }
    }
    while bytes.count - index >= 64 {
      withUnsafeMutableBytes(of: &block) { output in
        // Invariant: the loop condition proves the whole 64-byte input slice
        // exists, and `output` is exactly the block's 64 bytes.
        unsafe output.copyMemory(from: UnsafeRawBufferPointer(rebasing: bytes[index..<(index + 64)]))
      }
      compress()
      total &+= 64
      index += 64
    }
    if index < bytes.count {
      let n = bytes.count - index
      // Invariant: `n` is the remaining input count and is below 64 here,
      // so both sides stay inside their storage.
      for i in 0..<n { block[i] = unsafe bytes[index + i] }
      fill = n
      total &+= UInt64(n)
    }
    return true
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

  mutating func finish() -> InlineArray<32, UInt8>? {
    guard !finished else { return nil }
    return finishTerminal()
  }

  private mutating func finishTerminal() -> InlineArray<32, UInt8> {
    finished = true
    let bits = total &* 8
    addByte(0x80)
    while fill != 56 { addByte(0) }
    for i in 0..<8 { addByte(UInt8(truncatingIfNeeded: bits >> UInt64(56 - 8 * i))) }
    var out = InlineArray<32, UInt8>(repeating: 0)
    for i in 0..<32 {
      out[i] = UInt8(truncatingIfNeeded: h[i / 4] >> UInt32(24 - 8 * (i % 4)))
    }
    return out
  }

  // Invariant: `bytes` addresses readable memory for its whole count.
  @unsafe static func hash(_ bytes: UnsafeRawBufferPointer) -> TRFSJournalDigest {
    var state = TRFSJournalSHA256()
    _ = unsafe state.add(bytes)
    var digest = state.finishTerminal()
    return withUnsafeBytes(of: &digest) { output in
      // InlineArray<32, UInt8> is exactly the 32-byte digest by construction.
      unsafe TRFSJournalDigest(output)!
    }
  }

  private static let roundConstants: InlineArray<64, UInt32> = [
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

  private mutating func compress() {
    var w = InlineArray<64, UInt32>(repeating: 0)
    for i in 0..<16 {
      w[i] =
        UInt32(block[4 * i]) << 24 | UInt32(block[4 * i + 1]) << 16 | UInt32(block[4 * i + 2]) << 8
        | UInt32(block[4 * i + 3])
    }
    for i in 16..<64 {
      let s0 = rotr(w[i - 15], 7) ^ rotr(w[i - 15], 18) ^ (w[i - 15] >> 3)
      let s1 = rotr(w[i - 2], 17) ^ rotr(w[i - 2], 19) ^ (w[i - 2] >> 10)
      w[i] = w[i - 16] &+ s0 &+ w[i - 7] &+ s1
    }
    let x = h
    var a = x[0], b = x[1], c = x[2], d = x[3]
    var e = x[4], f = x[5], g = x[6], hh = x[7]
    for i in 0..<64 {
      let s1 = rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25)
      let ch = (e & f) ^ (~e & g)
      let t1 = hh &+ s1 &+ ch &+ Self.roundConstants[i] &+ w[i]
      let s0 = rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22)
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
    h[0] = h[0] &+ a
    h[1] = h[1] &+ b
    h[2] = h[2] &+ c
    h[3] = h[3] &+ d
    h[4] = h[4] &+ e
    h[5] = h[5] &+ f
    h[6] = h[6] &+ g
    h[7] = h[7] &+ hh
  }

  private func rotr(_ x: UInt32, _ n: UInt32) -> UInt32 {
    (x >> n) | (x << (32 - n))
  }
}
