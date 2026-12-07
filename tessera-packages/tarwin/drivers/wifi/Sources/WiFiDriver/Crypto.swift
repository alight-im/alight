infix operator <<<: MultiplicationPrecedence

private func <<< (value: UInt32, shift: UInt32) -> UInt32 {
  value << shift | value >> (32 - shift)
}

private func <<< (value: UInt8, shift: UInt8) -> UInt8 {
  value << shift | value >> (8 - shift)
}

/// SHA-1, HMAC-SHA-1, PBKDF2-SHA-1, AES-128 and AES-CMAC as the exact
/// primitives the WPA2 key hierarchy consumes.
///
/// These implementations exist because the Wi-Fi driver's key derivation,
/// message integrity and key-data protection are part of the driver's own
/// security contract: a station that cannot prove the integrity of the
/// four-way handshake must never install keys or reach the connected state.
/// The primitives are constant-shape scalar code over fixed buffers.
public enum WiFiCrypto {
  /// SHA-1 of one buffer. The function is the FIPS 180-4 specification
  /// with no streaming interface: every input the driver hashes is a small
  /// fixed buffer, so a one-shot form keeps ownership exact.
  public static func sha1(_ message: [UInt8]) -> [UInt8] {
    var h: [UInt32] = [0x6745_2301, 0xefcd_ab89, 0x98ba_dcfe, 0x1032_5476, 0xc3d2_e1f0]
    func compress(_ chunk: ArraySlice<UInt8>) {
      var w = [UInt32](repeating: 0, count: 80)
      let bytes = Array(chunk)
      for i in 0..<16 {
        w[i] = UInt32(bytes[i * 4]) << 24 | UInt32(bytes[i * 4 + 1]) << 16
          | UInt32(bytes[i * 4 + 2]) << 8 | UInt32(bytes[i * 4 + 3])
      }
      for i in 16..<80 { w[i] = (w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16]) <<< 1 }
      var a = h[0], b = h[1], c = h[2], d = h[3], e = h[4]
      for i in 0..<80 {
        let f: UInt32, k: UInt32
        switch i {
        case 0..<20: f = (b & c) | (~b & d); k = 0x5a82_7999
        case 20..<40: f = b ^ c ^ d; k = 0x6ed9_eba1
        case 40..<60: f = (b & c) | (b & d) | (c & d); k = 0x8f1b_bcdc
        default: f = b ^ c ^ d; k = 0xca62_c1d6
        }
        let t = (a <<< 5) &+ f &+ e &+ k &+ w[i]
        e = d
        d = c
        c = b <<< 30
        b = a
        a = t
      }
      h[0] &+= a
      h[1] &+= b
      h[2] &+= c
      h[3] &+= d
      h[4] &+= e
    }
    var position = 0
    while message.count - position >= 64 {
      compress(message[position..<position + 64])
      position += 64
    }
    let tail = Array(message[position...])
    let bitLength = UInt64(message.count) &* 8
    var block = [UInt8](repeating: 0, count: 128)
    block.replaceSubrange(0..<tail.count, with: tail)
    block[tail.count] = 0x80
    let total = tail.count + 1 + 8 <= 64 ? 64 : 128
    for i in 0..<8 { block[total - 1 - i] = UInt8(truncatingIfNeeded: bitLength >> (8 * i)) }
    compress(block[0..<64])
    if total == 128 { compress(block[64..<128]) }
    var out = [UInt8]()
    out.reserveCapacity(20)
    for word in h {
      out.append(UInt8(truncatingIfNeeded: word >> 24))
      out.append(UInt8(truncatingIfNeeded: word >> 16))
      out.append(UInt8(truncatingIfNeeded: word >> 8))
      out.append(UInt8(truncatingIfNeeded: word))
    }
    return out
  }

  /// HMAC-SHA-1 per RFC 2104. Keys longer than the block size are hashed
  /// first, exactly as the construction requires.
  public static func hmacSHA1(key: [UInt8], _ message: [UInt8]) -> [UInt8] {
    var keyBlock = [UInt8](repeating: 0, count: 64)
    if key.count > 64 {
      let hashed = sha1(key)
      keyBlock.replaceSubrange(0..<hashed.count, with: hashed)
    } else {
      keyBlock.replaceSubrange(0..<key.count, with: key)
    }
    let innerPad = keyBlock.map { $0 ^ 0x36 }
    let outerPad = keyBlock.map { $0 ^ 0x5c }
    return sha1(outerPad + sha1(innerPad + message))
  }

  /// PBKDF2-HMAC-SHA-1. The WPA2 passphrase expansion is the fixed
  /// 4096-iteration form producing the 256-bit pairwise master key.
  public static func pbkdf2SHA1(password: [UInt8], salt: [UInt8], iterations: Int, bytes: Int)
    -> [UInt8]?
  {
    guard iterations > 0, bytes > 0, bytes <= 64 * 20 else { return nil }
    var out = [UInt8]()
    var blockIndex: UInt32 = 1
    while out.count < bytes {
      var saltBlock = salt
      saltBlock.append(UInt8(truncatingIfNeeded: blockIndex >> 24))
      saltBlock.append(UInt8(truncatingIfNeeded: blockIndex >> 16))
      saltBlock.append(UInt8(truncatingIfNeeded: blockIndex >> 8))
      saltBlock.append(UInt8(truncatingIfNeeded: blockIndex))
      var u = hmacSHA1(key: password, saltBlock)
      var result = u
      for _ in 1..<iterations {
        u = hmacSHA1(key: password, u)
        for i in 0..<20 { result[i] ^= u[i] }
      }
      out.append(contentsOf: result)
      blockIndex += 1
    }
    return Array(out.prefix(bytes))
  }

  /// The WPA2 pairwise master key: PBKDF2-HMAC-SHA1 of the passphrase over
  /// the network name, 4096 iterations, 256 bits. Passphrases shorter than
  /// the specification's eight characters or longer than 63 are refused
  /// here rather than at association time.
  public static func pairwiseMasterKey(passphrase: [UInt8], ssid: [UInt8]) -> [UInt8]? {
    guard (1...32).contains(ssid.count), (8...63).contains(passphrase.count) else { return nil }
    return pbkdf2SHA1(password: passphrase, salt: ssid, iterations: 4096, bytes: 32)
  }

  /// The 802.11 PRF-n key expansion: HMAC-SHA-1(key, label || zero byte ||
  /// data || counter) concatenated until `bits` output bits. The counter
  /// begins at zero for the PTK expansion, exactly as the specification's
  /// pseudocode states.
  public static func prf(key: [UInt8], label: [UInt8], data: [UInt8], bits: Int) -> [UInt8]? {
    guard bits > 0, bits % 8 == 0, bits <= 4096 else { return nil }
    var out = [UInt8]()
    var counter: UInt8 = 0
    let needed = bits / 8
    while out.count < needed {
      var input = label
      input.append(0)
      input.append(contentsOf: data)
      input.append(counter)
      out.append(contentsOf: hmacSHA1(key: key, input))
      counter &+= 1
    }
    return Array(out.prefix(needed))
  }

  // MARK: - SHA-256

  /// SHA-256 of one buffer, the FIPS 180-4 specification in the same
  /// one-shot form as SHA-1 above. SAE's password-element hunting loop,
  /// key derivation and confirm proofs are all HMAC-SHA-256 constructions,
  /// so the station cannot join a WPA3 network without this primitive.
  public static func sha256(_ message: [UInt8]) -> [UInt8] {
    var h: [UInt32] = [
      0x6a09_e667, 0xbb67_ae85, 0x3c6e_f372, 0xa54f_f53a,
      0x510e_527f, 0x9b05_688c, 0x1f83_d9ab, 0x5be0_cd19,
    ]
    let k: [UInt32] = [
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
    func compress(_ chunk: ArraySlice<UInt8>) {
      var w = [UInt32](repeating: 0, count: 64)
      let bytes = Array(chunk)
      for i in 0..<16 {
        w[i] = UInt32(bytes[i * 4]) << 24 | UInt32(bytes[i * 4 + 1]) << 16
          | UInt32(bytes[i * 4 + 2]) << 8 | UInt32(bytes[i * 4 + 3])
      }
      for i in 16..<64 {
        let s0 = (w[i - 15] <<< 25) ^ (w[i - 15] <<< 14) ^ (w[i - 15] >> 3)
        let s1 = (w[i - 2] <<< 15) ^ (w[i - 2] <<< 13) ^ (w[i - 2] >> 10)
        w[i] = w[i - 16] &+ s0 &+ w[i - 7] &+ s1
      }
      var a = h[0], b = h[1], c = h[2], d = h[3], e = h[4], f = h[5], g = h[6], hh = h[7]
      for i in 0..<64 {
        let s1 = (e <<< 26) ^ (e <<< 21) ^ (e <<< 7)
        let ch = (e & f) ^ (~e & g)
        let t1 = hh &+ s1 &+ ch &+ k[i] &+ w[i]
        let s0 = (a <<< 30) ^ (a <<< 19) ^ (a <<< 10)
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
      h[0] &+= a
      h[1] &+= b
      h[2] &+= c
      h[3] &+= d
      h[4] &+= e
      h[5] &+= f
      h[6] &+= g
      h[7] &+= hh
    }
    var position = 0
    while message.count - position >= 64 {
      compress(message[position..<position + 64])
      position += 64
    }
    let tail = Array(message[position...])
    let bitLength = UInt64(message.count) &* 8
    var block = [UInt8](repeating: 0, count: 128)
    block.replaceSubrange(0..<tail.count, with: tail)
    block[tail.count] = 0x80
    let total = tail.count + 1 + 8 <= 64 ? 64 : 128
    for i in 0..<8 { block[total - 1 - i] = UInt8(truncatingIfNeeded: bitLength >> (8 * i)) }
    compress(block[0..<64])
    if total == 128 { compress(block[64..<128]) }
    var out = [UInt8]()
    out.reserveCapacity(32)
    for word in h {
      out.append(UInt8(truncatingIfNeeded: word >> 24))
      out.append(UInt8(truncatingIfNeeded: word >> 16))
      out.append(UInt8(truncatingIfNeeded: word >> 8))
      out.append(UInt8(truncatingIfNeeded: word))
    }
    return out
  }

  /// HMAC-SHA-256 per RFC 2104.
  public static func hmacSHA256(key: [UInt8], _ message: [UInt8]) -> [UInt8] {
    var keyBlock = [UInt8](repeating: 0, count: 64)
    if key.count > 64 {
      let hashed = sha256(key)
      keyBlock.replaceSubrange(0..<hashed.count, with: hashed)
    } else {
      keyBlock.replaceSubrange(0..<key.count, with: key)
    }
    let innerPad = keyBlock.map { $0 ^ 0x36 }
    let outerPad = keyBlock.map { $0 ^ 0x5c }
    return sha256(outerPad + sha256(innerPad + message))
  }

  /// HKDF-Extract of RFC 5869 over SHA-256 for a single input keying
  /// material: HMAC-SHA-256(salt, input). SAE uses this construction for
  /// the key seed and, with the key confirmation key as the salt, for the
  /// confirm proof itself.
  public static func hkdfExtractSHA256(salt: [UInt8], input: [UInt8]) -> [UInt8] {
    hmacSHA256(key: salt, input)
  }

  /// HKDF-Expand of RFC 5869 over SHA-256: T(1) = HMAC-SHA-256(prk,
  /// info || 0x01), T(i) = HMAC-SHA-256(prk, T(i-1) || info || i),
  /// concatenated until `bytes` output octets. The counter is a single
  /// octet, so no request beyond 255 hash lengths is representable; a
  /// zero-length request is not key material at all. OWE derives its
  /// pairwise master key through exactly this construction.
  public static func hkdfExpandSHA256(prk: [UInt8], info: [UInt8], bytes: Int) -> [UInt8]? {
    guard bytes > 0, bytes <= 255 * 32 else { return nil }
    var out: [UInt8] = []
    var previous: [UInt8] = []
    var counter: UInt8 = 1
    while out.count < bytes {
      out.append(contentsOf: hmacSHA256(key: prk, previous + info + [counter]))
      previous = Array(out.suffix(32))
      counter &+= 1
    }
    return Array(out.prefix(bytes))
  }

  /// The 802.11 key derivation function over HMAC-SHA-256 (the
  /// specification's KDF-bits construction): for counter values beginning
  /// at one, HMAC-SHA-256(key, counter-le16 || label || data ||
  /// length-le16) concatenated until `bits` output bits, where the length
  /// is the requested bit count as a little-endian 16-bit quantity. When
  /// the bit count is not a multiple of eight the unused low bits of the
  /// final byte are zero, exactly as the construction states.
  public static func kdfSHA256(key: [UInt8], label: [UInt8], data: [UInt8], bits: Int) -> [UInt8]? {
    guard bits > 0, bits <= 0xffff else { return nil }
    var out = [UInt8]()
    let needed = (bits + 7) / 8
    var counter: UInt16 = 1
    let lengthLE = [UInt8(truncatingIfNeeded: bits), UInt8(truncatingIfNeeded: bits >> 8)]
    while out.count < needed {
      var input = [UInt8(truncatingIfNeeded: counter), UInt8(truncatingIfNeeded: counter >> 8)]
      input.append(contentsOf: label)
      input.append(contentsOf: data)
      input.append(contentsOf: lengthLE)
      out.append(contentsOf: hmacSHA256(key: key, input))
      counter &+= 1
    }
    out = Array(out.prefix(needed))
    if bits % 8 != 0, !out.isEmpty {
      out[out.count - 1] &= 0xff << (8 - bits % 8)
    }
    return out
  }

  // MARK: - AES-128

  private static func xtime(_ value: UInt8) -> UInt8 {
    value & 0x80 != 0 ? (value << 1) ^ 0x1b : value << 1
  }

  /// Multiplication in the AES field modulo x^8 + x^4 + x^3 + x + 1.
  static func multiply(_ a: UInt8, _ b: UInt8) -> UInt8 {
    var result: UInt8 = 0
    var x = a, y = b
    while y != 0 {
      if y & 1 != 0 { result ^= x }
      x = xtime(x)
      y >>= 1
    }
    return result
  }

  /// The forward S-box, computed from the multiplicative inverse in the
  /// AES field followed by the affine transform, so the table cannot carry
  /// a transcription error.
  static let sbox: [UInt8] = {
    var inverse = [UInt8](repeating: 0, count: 256)
    inverse[0] = 0
    for value in 1..<256 {
      var candidate = 1
      while candidate < 256 {
        if multiply(UInt8(value), UInt8(candidate)) == 1 {
          inverse[value] = UInt8(candidate)
          break
        }
        candidate += 1
      }
    }
    var table = [UInt8](repeating: 0, count: 256)
    for value in 0..<256 {
      let x = inverse[value]
      var result: UInt8 = 0
      for bit: UInt8 in 0..<8 {
        var bitValue = (x >> bit) & 1
        bitValue ^= (x >> ((bit + 4) % 8)) & 1
        bitValue ^= (x >> ((bit + 5) % 8)) & 1
        bitValue ^= (x >> ((bit + 6) % 8)) & 1
        bitValue ^= (x >> ((bit + 7) % 8)) & 1
        bitValue ^= (0x63 >> bit) & 1
        result |= bitValue << bit
      }
      table[value] = result
    }
    return table
  }()

  static let inverseSbox: [UInt8] = {
    var table = [UInt8](repeating: 0, count: 256)
    for value in 0..<256 { table[Int(sbox[value])] = UInt8(value) }
    return table
  }()

  /// AES-128 round keys from the FIPS-197 key expansion, flattened to the
  /// 176 bytes the round functions consume.
  static func aes128FlatRoundKeys(_ key: [UInt8]) -> [UInt8]? {
    guard key.count == 16 else { return nil }
    let rcon: [UInt8] = [0x01, 0x02, 0x04, 0x08, 0x10, 0x20, 0x40, 0x80, 0x1b, 0x36]
    var words = [[UInt8]](repeating: [UInt8](repeating: 0, count: 4), count: 44)
    for i in 0..<4 { words[i] = Array(key[i * 4..<(i + 1) * 4]) }
    for i in 4..<44 {
      var temp = words[i - 1]
      if i % 4 == 0 {
        temp = [temp[1], temp[2], temp[3], temp[0]].map { sbox[Int($0)] }
        temp[0] ^= rcon[i / 4 - 1]
      }
      words[i] = (0..<4).map { words[i - 4][$0] ^ temp[$0] }
    }
    var flat = [UInt8]()
    flat.reserveCapacity(176)
    for word in words { flat.append(contentsOf: word) }
    return flat
  }

  static func aesEncryptBlock(_ input: [UInt8], flat: [UInt8]) -> [UInt8] {
    // FIPS-197 state is column-major: byte row + 4 * column of the block.
    var state = input
    func addRoundKey(_ round: Int) {
      for i in 0..<16 { state[i] ^= flat[round * 16 + i] }
    }
    func subBytes() { for i in 0..<16 { state[i] = sbox[Int(state[i])] } }
    func shiftRows() {
      for row in 1..<4 {
        let original = state
        for column in 0..<4 {
          state[row + 4 * column] = original[row + 4 * ((column + row) % 4)]
        }
      }
    }
    func mixColumns() {
      for column in 0..<4 {
        let s = (0..<4).map { state[$0 + 4 * column] }
        state[0 + 4 * column] = multiply(2, s[0]) ^ multiply(3, s[1]) ^ s[2] ^ s[3]
        state[1 + 4 * column] = s[0] ^ multiply(2, s[1]) ^ multiply(3, s[2]) ^ s[3]
        state[2 + 4 * column] = s[0] ^ s[1] ^ multiply(2, s[2]) ^ multiply(3, s[3])
        state[3 + 4 * column] = multiply(3, s[0]) ^ s[1] ^ s[2] ^ multiply(2, s[3])
      }
    }
    addRoundKey(0)
    for round in 1..<10 {
      subBytes()
      shiftRows()
      mixColumns()
      addRoundKey(round)
    }
    subBytes()
    shiftRows()
    addRoundKey(10)
    return state
  }

  private static func aesDecryptBlock(_ input: [UInt8], flat: [UInt8]) -> [UInt8] {
    var state = input
    func addRoundKey(_ round: Int) {
      for i in 0..<16 { state[i] ^= flat[round * 16 + i] }
    }
    func inverseSubBytes() { for i in 0..<16 { state[i] = inverseSbox[Int(state[i])] } }
    func inverseShiftRows() {
      for row in 1..<4 {
        let original = state
        for column in 0..<4 {
          state[row + 4 * column] = original[row + 4 * ((column + 4 - row) % 4)]
        }
      }
    }
    func inverseMixColumns() {
      for column in 0..<4 {
        let s = (0..<4).map { state[$0 + 4 * column] }
        for row in 0..<4 {
          let factors: [[UInt8]] = [
            [14, 11, 13, 9], [9, 14, 11, 13], [13, 9, 14, 11], [11, 13, 9, 14],
          ]
          var value: UInt8 = 0
          for i in 0..<4 { value ^= multiply(factors[row][i], s[i]) }
          state[row + 4 * column] = value
        }
      }
    }
    addRoundKey(10)
    for round in stride(from: 9, through: 1, by: -1) {
      inverseShiftRows()
      inverseSubBytes()
      addRoundKey(round)
      inverseMixColumns()
    }
    inverseShiftRows()
    inverseSubBytes()
    addRoundKey(0)
    return state
  }

  /// AES-128 encryption of one sixteen-byte block.
  public static func aes128Encrypt(key: [UInt8], block: [UInt8]) -> [UInt8]? {
    guard block.count == 16, let flat = aes128FlatRoundKeys(key) else { return nil }
    return aesEncryptBlock(block, flat: flat)
  }

  /// AES-128 decryption of one sixteen-byte block.
  public static func aes128Decrypt(key: [UInt8], block: [UInt8]) -> [UInt8]? {
    guard block.count == 16, let flat = aes128FlatRoundKeys(key) else { return nil }
    return aesDecryptBlock(block, flat: flat)
  }

  /// AES-CMAC per RFC 4493. Used for the RSN key descriptor version 2 MIC
  /// of the four-way handshake.
  public static func aesCMAC(key: [UInt8], _ message: [UInt8]) -> [UInt8]? {
    guard let flat = aes128FlatRoundKeys(key) else { return nil }
    func encrypt(_ block: [UInt8]) -> [UInt8] { aesEncryptBlock(block, flat: flat) }
    // Doubling in GF(2^128): the block is a big-endian 128-bit integer
    // shifted left by one, with the reduction constant XORed when the
    // original most significant bit falls off.
    func double(_ block: [UInt8]) -> [UInt8] {
      var out = [UInt8](repeating: 0, count: 16)
      var carry: UInt8 = 0
      for i in stride(from: 15, through: 0, by: -1) {
        out[i] = (block[i] << 1) | carry
        carry = block[i] >> 7
      }
      if block[0] & 0x80 != 0 { out[15] ^= 0x87 }
      return out
    }
    let zero = [UInt8](repeating: 0, count: 16)
    let k1 = double(encrypt(zero))
    let k2 = double(k1)
    if message.isEmpty {
      var padded = k2
      padded[0] ^= 0x80
      return encrypt(padded)
    }
    let blockCount = (message.count + 15) / 16
    let complete = message.count % 16 == 0
    var state = zero
    for index in 0..<(blockCount - 1) {
      for i in 0..<16 { state[i] ^= message[index * 16 + i] }
      state = encrypt(state)
    }
    var last = [UInt8](repeating: 0, count: 16)
    let finalStart = (blockCount - 1) * 16
    if complete {
      for i in 0..<16 { last[i] = message[finalStart + i] ^ k1[i] }
    } else {
      let remaining = message.count - finalStart
      for i in 0..<remaining { last[i] = message[finalStart + i] }
      last[remaining] = 0x80
      for i in 0..<16 { last[i] ^= k2[i] }
    }
    for i in 0..<16 { state[i] ^= last[i] }
    return encrypt(state)
  }

  /// RFC 3394 AES key unwrap. WPA2 key data wraps the group key with this
  /// construction; unwrapping validates the exact 64-bit integrity register
  /// and a failure is cryptographic evidence, never partial plaintext.
  public static func aesKeyUnwrap(kek: [UInt8], wrapped: [UInt8]) -> [UInt8]? {
    guard wrapped.count >= 24, wrapped.count % 8 == 0 else { return nil }
    guard let flat = aes128FlatRoundKeys(kek) else { return nil }
    let n = wrapped.count / 8 - 1
    var a = Array(wrapped[0..<8])
    var r = [[UInt8]](repeating: [], count: n + 1)
    for i in 1...n { r[i] = Array(wrapped[i * 8..<(i + 1) * 8]) }
    for j in stride(from: 5, through: 0, by: -1) {
      for i in stride(from: n, through: 1, by: -1) {
        let t = UInt64(n * j + i)
        var block = [UInt8](repeating: 0, count: 16)
        for k in 0..<8 { block[k] = a[k] ^ UInt8(truncatingIfNeeded: t >> (8 * (7 - k))) }
        for k in 0..<8 { block[8 + k] = r[i][k] }
        let decrypted = aesDecryptBlock(block, flat: flat)
        a = Array(decrypted[0..<8])
        r[i] = Array(decrypted[8..<16])
      }
    }
    guard a == [0xa6, 0xa6, 0xa6, 0xa6, 0xa6, 0xa6, 0xa6, 0xa6] else { return nil }
    var out = [UInt8]()
    for i in 1...n { out.append(contentsOf: r[i]) }
    return out
  }

  /// RFC 3394 AES key wrap, the exact inverse used by the scripted access
  /// point of the tests and by any driver-side group rekeying path.
  public static func aesKeyWrap(kek: [UInt8], plaintext: [UInt8]) -> [UInt8]? {
    guard plaintext.count >= 16, plaintext.count % 8 == 0 else { return nil }
    guard let flat = aes128FlatRoundKeys(kek) else { return nil }
    let n = plaintext.count / 8
    var a: [UInt8] = [0xa6, 0xa6, 0xa6, 0xa6, 0xa6, 0xa6, 0xa6, 0xa6]
    var r = [[UInt8]](repeating: [], count: n + 1)
    for i in 1...n { r[i] = Array(plaintext[(i - 1) * 8..<i * 8]) }
    for j in 0...5 {
      for i in 1...n {
        var block = [UInt8](repeating: 0, count: 16)
        block.replaceSubrange(0..<8, with: a)
        block.replaceSubrange(8..<16, with: r[i])
        let encrypted = aesEncryptBlock(block, flat: flat)
        let t = UInt64(n * j + i)
        for k in 0..<8 { a[k] = encrypted[k] ^ UInt8(truncatingIfNeeded: t >> (8 * (7 - k))) }
        r[i] = Array(encrypted[8..<16])
      }
    }
    var out = a
    for i in 1...n { out.append(contentsOf: r[i]) }
    return out
  }
}
