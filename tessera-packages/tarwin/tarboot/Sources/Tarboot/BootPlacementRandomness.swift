import KCore

// RFC 8439 section 2.3. Little-endian key words, 32-bit counter and 96-bit nonce.
private func bootChaChaBlock(
  _ key: InlineArray<8, UInt32>, counter: UInt32, nonce0: UInt32, nonce1: UInt32, nonce2: UInt32
) -> InlineArray<16, UInt32> {
  let start: InlineArray<16, UInt32> = [
    0x6170_7865, 0x3320_646e, 0x7962_2d32, 0x6b20_6574,
    key[0], key[1], key[2], key[3], key[4], key[5], key[6], key[7],
    counter, nonce0, nonce1, nonce2,
  ]
  var x = start
  func rotate(_ value: UInt32, _ bits: Int) -> UInt32 { value << bits | value >> (32 - bits) }
  func quarter(_ a: Int, _ b: Int, _ c: Int, _ d: Int) {
    x[a] &+= x[b]
    x[d] = rotate(x[d] ^ x[a], 16)
    x[c] &+= x[d]
    x[b] = rotate(x[b] ^ x[c], 12)
    x[a] &+= x[b]
    x[d] = rotate(x[d] ^ x[a], 8)
    x[c] &+= x[d]
    x[b] = rotate(x[b] ^ x[c], 7)
  }
  for _ in 0..<10 {
    quarter(0, 4, 8, 12)
    quarter(1, 5, 9, 13)
    quarter(2, 6, 10, 14)
    quarter(3, 7, 11, 15)
    quarter(0, 5, 10, 15)
    quarter(1, 6, 11, 12)
    quarter(2, 7, 8, 13)
    quarter(3, 4, 9, 14)
  }
  for i in 0..<16 { x[i] &+= start[i] }
  return x
}

/// Secret, exclusively owned stream state. Every generated block ratchets the
/// key with the first half of that block and exposes only its second half.
struct BootChaChaStream: ~Copyable {
  private var key: InlineArray<8, UInt32>

  init(keyWords: InlineArray<8, UInt32>) { key = keyWords }

  init?(seed: UnsafeRawBufferPointer) {
    guard seed.count == 32, seed.baseAddress != nil else { return nil }
    key = .init(repeating: 0)
    for i in 0..<8 {
      key[i] = UInt32(littleEndian: seed.loadUnaligned(fromByteOffset: 4 * i, as: UInt32.self))
    }
  }

  mutating func fill(_ output: UnsafeMutableRawBufferPointer) {
    var position = 0
    while position < output.count {
      let block = bootChaChaBlock(key, counter: 0, nonce0: 0, nonce1: 0, nonce2: 0)
      for i in 0..<8 { key[i] = block[i] }
      let count = min(32, output.count - position)
      for i in 0..<count {
        output[position + i] = UInt8(truncatingIfNeeded: block[8 + i / 4] >> (8 * (i % 4)))
      }
      position += count
    }
  }

  mutating func erase() {
    key = .init(repeating: 0)
  }
}

private let bootPlacementDomain: StaticString = "Tarwin 1.0 kernel placement"

/// Uniform placement words conditioned in tarboot from one fresh 64-byte RAW
/// platform-entropy sample. The raw sample is never used as a placement word:
/// BLAKE3 derive_key extracts a domain-separated ChaCha key, the stream ratchets after
/// every block, and each virtual/physical draw consumes a fresh output word.
/// This keeps section 7.6 portable across UEFI implementations that expose a
/// hardware RAW source but no named SP 800-90 DRBG algorithm.
struct BootPlacementRandomness: ~Copyable {
  private var stream: BootChaChaStream

  init?(seed: UnsafeRawBufferPointer) {
    guard seed.count == 64, seed.baseAddress != nil,
      let cv = bootDeriveSmallBlakeKey(context: bootPlacementDomain, material: seed)
    else { return nil }
    stream = BootChaChaStream(keyWords: [cv.w0, cv.w1, cv.w2, cv.w3, cv.w4, cv.w5, cv.w6, cv.w7])
  }

  mutating func word() -> UInt64 {
    var result: UInt64 = 0
    withUnsafeMutableBytes(of: &result) { stream.fill($0) }
    return result
  }

  mutating func erase() {
    stream.erase()
  }
}
