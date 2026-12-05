/// Non-allocating SHA-256 (FIPS 180-4) used for every TRFS metadata and data
/// reference. Keeping the digest inside TRFS is part of the trust boundary:
/// block media only moves sectors and can never choose what authentication
/// means. The state is fixed storage; `add` is linear in input size and uses
/// no heap or recursion.
public struct TrfsSHA256 {
  private var h: InlineArray<8, UInt32> = [
    0x6a09_e667, 0xbb67_ae85, 0x3c6e_f372, 0xa54f_f53a,
    0x510e_527f, 0x9b05_688c, 0x1f83_d9ab, 0x5be0_cd19,
  ]
  private var block = InlineArray<64, UInt8>(repeating: 0)
  private var fill = 0
  private var total: UInt64 = 0
  private var finished = false

  public init() {}

  /// Add plaintext bytes. False means this value was already finished; the
  /// caller must make a fresh value rather than treating a digest as resettable
  /// authentication state.
  @discardableResult
  // Invariant: caller buffers are live and long enough; fixed block offsets stay inside 64 bytes.
  public mutating func add(_ bytes: UnsafeRawBufferPointer) -> Bool {
    guard !finished else { return false }
    var index = 0
    if fill != 0 {
      let n = min(64 - fill, bytes.count)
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
        unsafe output.copyMemory(from: UnsafeRawBufferPointer(rebasing: bytes[index..<(index + 64)]))
      }
      compress()
      total &+= 64
      index += 64
    }
    if index < bytes.count {
      let n = bytes.count - index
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

  /// Produce the digest once. The output byte order is the FIPS 180-4 digest
  /// byte order, which is also the byte order stored in TRFS references.
  public mutating func finish() -> InlineArray<32, UInt8>? {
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

  /// Hash one complete byte string. TRFS uses this for one anchor prefix or
  /// one whole 4096-byte sector; unlike a device-dependent callback this path
  /// is identical on encrypted, inline-encrypted and unencrypted media.
  // Invariant: caller buffers are live and long enough; fixed block offsets stay inside 64 bytes.
  public static func hash(_ bytes: UnsafeRawBufferPointer) -> TrfsDigest {
    var state = TrfsSHA256()
    _ = unsafe state.add(bytes)
    var digest = state.finishTerminal()
    return withUnsafeBytes(of: &digest) { output in
      // The fixed-width InlineArray is exactly the 32-byte digest by construction.
      unsafe TrfsDigest(output)!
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
    var a = h[0], b = h[1], c = h[2], d = h[3], e = h[4], f = h[5], g = h[6], hh = h[7]
    for i in 0..<64 {
      let t1 = hh &+ (rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25)) &+ ((e & f) ^ (~e & g)) &+ Self.roundConstants[i] &+ w[i]
      let t2 = (rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22)) &+ ((a & b) ^ (a & c) ^ (b & c))
      hh = g
      g = f
      f = e
      e = d &+ t1
      d = c
      c = b
      b = a
      a = t1 &+ t2
    }
    h[0] &+= a
    h[1] &+= b
    h[2] &+= c
    h[3] &+= d
    h[4] &+= e
    h[5] &+= f
    h[6] &+= g
    h[7] &+= hh
  }

  private func rotr(_ x: UInt32, _ n: UInt32) -> UInt32 { (x >> n) | (x << (32 - n)) }
}
