import Foundation

/// BLAKE2s — WireGuard's hash, keyed MAC and the compression function
/// inside its KDF. swift-crypto does not ship it, so this is a direct
/// RFC 7693 implementation. Tested against the RFC's vectors in
/// `Blake2sTests`.
enum Blake2s {
  static let digestLength = 32
  private static let blockLength = 64

  private static let iv: [UInt32] = [
    0x6A09E667, 0xBB67AE85, 0x3C6EF372, 0xA54FF53A,
    0x510E527F, 0x9B05688C, 0x1F83D9AB, 0x5BE0CD19,
  ]

  private static let sigma: [[UInt8]] = [
    [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15],
    [14, 10, 4, 8, 9, 15, 13, 6, 1, 12, 0, 2, 11, 7, 5, 3],
    [11, 8, 12, 0, 5, 2, 15, 13, 10, 14, 3, 6, 7, 1, 9, 4],
    [7, 9, 3, 1, 13, 12, 11, 14, 2, 6, 5, 10, 4, 0, 15, 8],
    [9, 0, 5, 7, 2, 4, 10, 15, 14, 1, 11, 12, 6, 8, 3, 13],
    [2, 12, 6, 10, 0, 11, 8, 3, 4, 13, 7, 5, 15, 14, 1, 9],
    [12, 5, 1, 15, 14, 13, 4, 10, 0, 7, 6, 3, 9, 2, 8, 11],
    [13, 11, 7, 14, 12, 1, 3, 9, 5, 0, 15, 4, 8, 6, 2, 10],
    [6, 15, 14, 9, 11, 3, 0, 8, 12, 2, 13, 7, 1, 4, 10, 5],
    [10, 2, 8, 4, 7, 6, 1, 5, 15, 11, 9, 14, 3, 12, 13, 0],
  ]

  /// `BLAKE2s-256(data)` — or a keyed hash when `key` is non-empty.
  static func hash(_ data: Data, key: Data = Data(), outputLength: Int = digestLength) -> Data {
    var h = iv
    h[0] ^= 0x0101_0000 ^ (UInt32(key.count) << 8) ^ UInt32(outputLength)

    var input = Data()
    if key.isEmpty {
      input = data
    } else {
      // Keyed mode hashes a zero-padded key block first.
      var keyBlock = key
      keyBlock.append(contentsOf: [UInt8](repeating: 0, count: blockLength - key.count))
      input = keyBlock + data
    }

    var compressed: UInt64 = 0
    if input.isEmpty {
      compress(&h, block: Data(repeating: 0, count: blockLength), count: 0, last: true)
    } else {
      var offset = 0
      while input.count - offset > blockLength {
        compress(&h, block: Data(input[offset..<(offset + blockLength)]), count: compressed + UInt64(blockLength), last: false)
        compressed += UInt64(blockLength)
        offset += blockLength
      }
      var tail = Data(input[offset...])
      let consumed = UInt64(tail.count)
      tail.append(contentsOf: [UInt8](repeating: 0, count: blockLength - tail.count))
      compress(&h, block: tail, count: compressed + consumed, last: true)
    }

    var out = Data(capacity: outputLength)
    for word in h {
      out.append(UInt8(word & 0xFF))
      out.append(UInt8(word >> 8 & 0xFF))
      out.append(UInt8(word >> 16 & 0xFF))
      out.append(UInt8(word >> 24 & 0xFF))
    }
    return out.prefix(outputLength)
  }

  /// Keyed BLAKE2s — WireGuard's `MAC(key, input)` and cookie primitive.
  static func mac(key: Data, _ data: Data, outputLength: Int = digestLength) -> Data {
    hash(data, key: key, outputLength: outputLength)
  }

  /// HMAC-BLAKE2s — WireGuard's `KDFn` uses it with the chaining key.
  static func hmac(key: Data, _ message: Data) -> Data {
    var k = key
    if k.count > blockLength { k = hash(k) }
    k.append(contentsOf: [UInt8](repeating: 0, count: blockLength - k.count))
    var innerPad = Data(capacity: blockLength + message.count)
    var outerPad = Data(capacity: blockLength + digestLength)
    for byte in k {
      innerPad.append(byte ^ 0x36)
      outerPad.append(byte ^ 0x5C)
    }
    return hash(outerPad + hash(innerPad + message))
  }

  private static func compress(
    _ h: inout [UInt32], block: Data, count: UInt64, last: Bool
  ) {
    var m = [UInt32](repeating: 0, count: 16)
    for i in 0..<16 {
      let base = i * 4
      m[i] =
        UInt32(block[base])
        | UInt32(block[base + 1]) << 8
        | UInt32(block[base + 2]) << 16
        | UInt32(block[base + 3]) << 24
    }
    var v = [UInt32](repeating: 0, count: 16)
    for i in 0..<8 {
      v[i] = h[i]
      v[i + 8] = iv[i]
    }
    v[12] ^= UInt32(count & 0xFFFF_FFFF)
    v[13] ^= UInt32(count >> 32)
    if last { v[14] ^= 0xFFFF_FFFF }

    func g(_ a: Int, _ b: Int, _ c: Int, _ d: Int, _ x: UInt32, _ y: UInt32) {
      v[a] = v[a] &+ v[b] &+ x
      v[d] = (v[d] ^ v[a]).rotateRight(16)
      v[c] = v[c] &+ v[d]
      v[b] = (v[b] ^ v[c]).rotateRight(12)
      v[a] = v[a] &+ v[b] &+ y
      v[d] = (v[d] ^ v[a]).rotateRight(8)
      v[c] = v[c] &+ v[d]
      v[b] = (v[b] ^ v[c]).rotateRight(7)
    }

    for round in 0..<10 {
      let s = sigma[round]
      g(0, 4, 8, 12, m[Int(s[0])], m[Int(s[1])])
      g(1, 5, 9, 13, m[Int(s[2])], m[Int(s[3])])
      g(2, 6, 10, 14, m[Int(s[4])], m[Int(s[5])])
      g(3, 7, 11, 15, m[Int(s[6])], m[Int(s[7])])
      g(0, 5, 10, 15, m[Int(s[8])], m[Int(s[9])])
      g(1, 6, 11, 12, m[Int(s[10])], m[Int(s[11])])
      g(2, 7, 8, 13, m[Int(s[12])], m[Int(s[13])])
      g(3, 4, 9, 14, m[Int(s[14])], m[Int(s[15])])
    }

    for i in 0..<8 { h[i] ^= v[i] ^ v[i + 8] }
  }
}

extension UInt32 {
  fileprivate func rotateRight(_ bits: Int) -> UInt32 {
    (self >> bits) | (self << (32 - bits))
  }
}
