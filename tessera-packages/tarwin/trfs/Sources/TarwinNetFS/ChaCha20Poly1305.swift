/// RFC 8439 ChaCha20/Poly1305 for the authenticated 9P byte-stream channel.
///
/// This is a wire cryptographic primitive, not a general key or identity API.
/// The network-volume composition supplies fresh directional session keys from
/// its authenticated key establishment. The implementation is self contained
/// so the file-system server does not inherit a host TLS library's object
/// lifetime or error model; external interoperability evidence comes from the
/// RFC vectors in the package tests.
enum NinePChaCha20Poly1305 {
  private static let sigma: [UInt32] = [0x6170_7865, 0x3320_646e, 0x7962_2d32, 0x6b20_6574]

  private static func load32(_ bytes: [UInt8], _ at: Int) -> UInt32 {
    UInt32(bytes[at]) | UInt32(bytes[at + 1]) << 8 | UInt32(bytes[at + 2]) << 16
      | UInt32(bytes[at + 3]) << 24
  }

  private static func store32(_ value: UInt32, into bytes: inout [UInt8], at: Int) {
    bytes[at] = UInt8(truncatingIfNeeded: value)
    bytes[at + 1] = UInt8(truncatingIfNeeded: value >> 8)
    bytes[at + 2] = UInt8(truncatingIfNeeded: value >> 16)
    bytes[at + 3] = UInt8(truncatingIfNeeded: value >> 24)
  }

  private static func rotate(_ value: UInt32, _ count: UInt32) -> UInt32 {
    (value << count) | (value >> (32 - count))
  }

  private static func quarterRound(_ state: inout [UInt32], _ a: Int, _ b: Int, _ c: Int, _ d: Int) {
    state[a] &+= state[b]
    state[d] = rotate(state[d] ^ state[a], 16)
    state[c] &+= state[d]
    state[b] = rotate(state[b] ^ state[c], 12)
    state[a] &+= state[b]
    state[d] = rotate(state[d] ^ state[a], 8)
    state[c] &+= state[d]
    state[b] = rotate(state[b] ^ state[c], 7)
  }

  /// Produces one 64-byte ChaCha20 block. The nonce is the 96-bit IETF nonce
  /// and the counter is its independent 32-bit block counter, exactly as in
  /// RFC 8439 section 2.4.
  static func chacha20Block(key: [UInt8], counter: UInt32, nonce: [UInt8]) -> [UInt8]? {
    guard key.count == 32, nonce.count == 12 else { return nil }
    var state = sigma
    for index in 0..<8 { state.append(load32(key, index * 4)) }
    state.append(counter)
    for index in 0..<3 { state.append(load32(nonce, index * 4)) }

    var working = state
    for _ in 0..<10 {
      quarterRound(&working, 0, 4, 8, 12)
      quarterRound(&working, 1, 5, 9, 13)
      quarterRound(&working, 2, 6, 10, 14)
      quarterRound(&working, 3, 7, 11, 15)
      quarterRound(&working, 0, 5, 10, 15)
      quarterRound(&working, 1, 6, 11, 12)
      quarterRound(&working, 2, 7, 8, 13)
      quarterRound(&working, 3, 4, 9, 14)
    }

    var output = [UInt8](repeating: 0, count: 64)
    for index in 0..<16 { store32(working[index] &+ state[index], into: &output, at: index * 4) }
    return output
  }

  /// Encrypts or decrypts with counter one. RFC 8439 uses counter zero only
  /// for the Poly1305 one-time key, so this function refuses counter zero to
  /// prevent accidental overlap inside this package.
  static func chacha20Crypt(key: [UInt8], nonce: [UInt8], initialCounter: UInt32, input: [UInt8])
    -> [UInt8]?
  {
    guard key.count == 32, nonce.count == 12, initialCounter != 0 else { return nil }
    var output = [UInt8](repeating: 0, count: input.count)
    var offset = 0
    var counter = initialCounter
    while offset < input.count {
      guard let stream = chacha20Block(key: key, counter: counter, nonce: nonce) else { return nil }
      let amount = min(64, input.count - offset)
      for index in 0..<amount { output[offset + index] = input[offset + index] ^ stream[index] }
      offset += amount
      counter &+= 1
      guard counter != 0 || offset == input.count else { return nil }
    }
    return output
  }

  /// Evaluates Poly1305 over exactly `message` under a one-time 32-byte key.
  /// The arithmetic uses the canonical 26-bit five-limb representation. Full
  /// blocks carry the implicit bit at 2^128; a final partial block instead
  /// has its one bit inserted immediately after the bytes that are present.
  static func poly1305(key: [UInt8], message: [UInt8]) -> [UInt8]? {
    guard key.count == 32 else { return nil }
    let mask = UInt64((1 << 26) - 1)
    let r0 = UInt64(load32(key, 0) & 0x03ff_ffff)
    let r1 = UInt64((load32(key, 3) >> 2) & 0x03ff_ff03)
    let r2 = UInt64((load32(key, 6) >> 4) & 0x03ff_c0ff)
    let r3 = UInt64((load32(key, 9) >> 6) & 0x03f0_3fff)
    let r4 = UInt64((load32(key, 12) >> 8) & 0x000f_ffff)
    let s1 = r1 * 5, s2 = r2 * 5, s3 = r3 * 5, s4 = r4 * 5

    var h0 = UInt64(0), h1 = UInt64(0), h2 = UInt64(0), h3 = UInt64(0), h4 = UInt64(0)
    var at = 0
    while at < message.count {
      let remaining = message.count - at
      let full = remaining >= 16
      var block = [UInt8](repeating: 0, count: 16)
      let amount = min(16, remaining)
      for index in 0..<amount { block[index] = message[at + index] }
      if !full { block[amount] = 1 }
      let hibit = UInt64(full ? 1 << 24 : 0)

      func word64(_ offset: Int) -> UInt64 {
        var value = UInt64(0)
        for index in 0..<8 { value |= UInt64(block[offset + index]) << UInt64(index * 8) }
        return value
      }
      let low = word64(0)
      let high = word64(8)

      h0 += low & mask
      h1 += (low >> 26) & mask
      h2 += ((low >> 52) | (high << 12)) & mask
      h3 += (high >> 14) & mask
      h4 += (high >> 40) | hibit

      let d0 = h0 * r0 + h1 * s4 + h2 * s3 + h3 * s2 + h4 * s1
      var d1 = h0 * r1 + h1 * r0 + h2 * s4 + h3 * s3 + h4 * s2
      var d2 = h0 * r2 + h1 * r1 + h2 * r0 + h3 * s4 + h4 * s3
      var d3 = h0 * r3 + h1 * r2 + h2 * r1 + h3 * r0 + h4 * s4
      var d4 = h0 * r4 + h1 * r3 + h2 * r2 + h3 * r1 + h4 * r0

      var carry = d0 >> 26
      h0 = d0 & mask
      d1 += carry
      carry = d1 >> 26
      h1 = d1 & mask
      d2 += carry
      carry = d2 >> 26
      h2 = d2 & mask
      d3 += carry
      carry = d3 >> 26
      h3 = d3 & mask
      d4 += carry
      carry = d4 >> 26
      h4 = d4 & mask
      h0 += carry * 5
      carry = h0 >> 26
      h0 &= mask
      h1 += carry

      at += amount
    }

    var carry = h1 >> 26
    h1 &= mask
    h2 += carry
    carry = h2 >> 26
    h2 &= mask
    h3 += carry
    carry = h3 >> 26
    h3 &= mask
    h4 += carry
    carry = h4 >> 26
    h4 &= mask
    h0 += carry * 5
    carry = h0 >> 26
    h0 &= mask
    h1 += carry

    // Normalize the carry chain completely, then subtract the prime once if
    // the value is not below it. Working in limbs avoids a special case for
    // the wrap of 2^130 into the low limb by five.
    var limbs = [h0, h1, h2, h3, h4]
    for _ in 0..<3 {
      for index in 0..<4 {
        let limbCarry = limbs[index] >> 26
        limbs[index] &= mask
        limbs[index + 1] += limbCarry
      }
      let wrapped = limbs[4] >> 26
      limbs[4] &= mask
      limbs[0] += wrapped * 5
    }
    let prime = [mask - 4, mask, mask, mask, mask]
    var atLeastPrime = true
    for index in stride(from: 4, through: 0, by: -1) {
      if limbs[index] > prime[index] { break }
      if limbs[index] < prime[index] {
        atLeastPrime = false
        break
      }
    }
    if atLeastPrime {
      var borrow = UInt64(0)
      for index in 0..<5 {
        let subtract = prime[index] + borrow
        if limbs[index] >= subtract {
          limbs[index] -= subtract
          borrow = 0
        } else {
          limbs[index] = limbs[index] + (UInt64(1) << 26) - subtract
          borrow = 1
        }
      }
    }
    h0 = limbs[0]
    h1 = limbs[1]
    h2 = limbs[2]
    h3 = limbs[3]
    h4 = limbs[4]

    // Fold the 26-bit limbs back into four little-endian 32-bit words modulo
    // 2^128, then add the second half of the one-time key modulo 2^128.
    var words = [UInt64](repeating: 0, count: 4)
    words[0] = (h0 | (h1 << 26)) & 0xffff_ffff
    words[1] = ((h1 >> 6) | (h2 << 20)) & 0xffff_ffff
    words[2] = ((h2 >> 12) | (h3 << 14)) & 0xffff_ffff
    words[3] = ((h3 >> 18) | (h4 << 8)) & 0xffff_ffff

    var result = [UInt8](repeating: 0, count: 16)
    var sumCarry = UInt64(0)
    for index in 0..<4 {
      let keyWord = UInt64(load32(key, 16 + index * 4))
      let sum = words[index] + keyWord + sumCarry
      store32(UInt32(truncatingIfNeeded: sum), into: &result, at: index * 4)
      sumCarry = sum >> 32
    }
    return result
  }

  private static func append64(_ value: UInt64, to bytes: inout [UInt8]) {
    for index in 0..<8 { bytes.append(UInt8(truncatingIfNeeded: value >> UInt64(index * 8))) }
  }

  /// Authenticates the RFC 8439 AEAD construction: padded associated data,
  /// padded ciphertext and the two byte lengths, all under the one-time key
  /// produced by ChaCha20 block counter zero.
  static func tag(key: [UInt8], nonce: [UInt8], aad: [UInt8], ciphertext: [UInt8]) -> [UInt8]? {
    guard key.count == 32, nonce.count == 12,
      let stream = chacha20Block(key: key, counter: 0, nonce: nonce)
    else { return nil }
    let oneTimeKey = Array(stream[0..<32])
    var input = aad
    while input.count % 16 != 0 { input.append(0) }
    input += ciphertext
    while input.count % 16 != 0 { input.append(0) }
    append64(UInt64(aad.count), to: &input)
    append64(UInt64(ciphertext.count), to: &input)
    return poly1305(key: oneTimeKey, message: input)
  }

  static func seal(key: [UInt8], nonce: [UInt8], aad: [UInt8], plaintext: [UInt8]) -> (
    ciphertext: [UInt8], tag: [UInt8]
  )? {
    guard let ciphertext = chacha20Crypt(key: key, nonce: nonce, initialCounter: 1, input: plaintext),
      let tag = tag(key: key, nonce: nonce, aad: aad, ciphertext: ciphertext)
    else { return nil }
    return (ciphertext, tag)
  }

  /// Opens only after the whole ciphertext and tag have authenticated. The
  /// caller receives no prefix of unauthenticated plaintext, matching the
  /// failure discipline of the 9P byte transport itself.
  static func open(key: [UInt8], nonce: [UInt8], aad: [UInt8], ciphertext: [UInt8], tag expected: [UInt8])
    -> [UInt8]?
  {
    guard expected.count == 16,
      let actual = tag(key: key, nonce: nonce, aad: aad, ciphertext: ciphertext)
    else { return nil }
    var difference = UInt8(0)
    for index in 0..<16 { difference |= actual[index] ^ expected[index] }
    guard difference == 0 else { return nil }
    return chacha20Crypt(key: key, nonce: nonce, initialCounter: 1, input: ciphertext)
  }
}
