// HMAC-SHA-256 (RFC 2104) and HKDF-SHA-256 (RFC 5869) for kernel key
// objects (Tarwin §25.7). Every intermediate that depends on the key is
// erased before return.

/// An HMAC-SHA-256 computation keyed once and fed incrementally.
struct HMACSHA256 {
  private var inner = SHA256()
  private var outerPad = InlineArray<64, UInt8>(repeating: 0x5c)

  init(key: UnsafeRawBufferPointer) {
    var block = InlineArray<64, UInt8>(repeating: 0)
    if key.count > 64 {
      withUnsafeMutableBytes(of: &block) { bytes in
        sha256(key, into: UnsafeMutableRawBufferPointer(rebasing: bytes[0..<32]))
      }
    } else {
      for index in 0..<key.count { block[index] = key[index] }
    }
    var innerPad = InlineArray<64, UInt8>(repeating: 0x36)
    for index in 0..<64 {
      innerPad[index] ^= block[index]
      outerPad[index] ^= block[index]
    }
    withUnsafeBytes(of: &innerPad) { inner.update($0) }
    withUnsafeMutableBytes(of: &innerPad) { eraseSecretBytes($0) }
    withUnsafeMutableBytes(of: &block) { eraseSecretBytes($0) }
  }

  mutating func update(_ bytes: UnsafeRawBufferPointer) {
    inner.update(bytes)
  }

  /// Write the 32-byte tag and erase the keyed state. `output` is at least
  /// 32 bytes.
  mutating func finalize(into output: UnsafeMutableRawBufferPointer) {
    var digest = InlineArray<32, UInt8>(repeating: 0)
    withUnsafeMutableBytes(of: &digest) { inner.finalize(into: $0) }
    var outer = SHA256()
    withUnsafeBytes(of: &outerPad) { outer.update($0) }
    withUnsafeBytes(of: &digest) { outer.update($0) }
    outer.finalize(into: output)
    withUnsafeMutableBytes(of: &digest) { eraseSecretBytes($0) }
    withUnsafeMutableBytes(of: &outerPad) { eraseSecretBytes($0) }
    inner = SHA256()
  }
}

/// HMAC-SHA-256 of `message` under `key`. False when `output` is not 32 bytes.
func hmacSHA256(
  key: UnsafeRawBufferPointer, message: UnsafeRawBufferPointer,
  into output: UnsafeMutableRawBufferPointer
) -> Bool {
  guard output.count == 32 else { return false }
  var mac = HMACSHA256(key: key)
  mac.update(message)
  mac.finalize(into: output)
  return true
}

/// HKDF-SHA-256: extract with `salt` from `inputKey`, then expand with the
/// two parts of the information string (`label` then `context`, simply
/// concatenated) to fill `output`. False when `output` is empty, longer than
/// the function can produce (255 blocks of 32 bytes), or overlapping an input;
/// an overlap is a write-nothing refusal, not an in-place operation.
func hkdfSHA256(
  salt: UnsafeRawBufferPointer, inputKey: UnsafeRawBufferPointer,
  label: UnsafeRawBufferPointer, context: UnsafeRawBufferPointer,
  into output: UnsafeMutableRawBufferPointer
) -> Bool {
  guard output.count > 0, output.count <= 255 * 32,
    outputDisjoint(from: salt, into: output),
    outputDisjoint(from: inputKey, into: output),
    outputDisjoint(from: label, into: output),
    outputDisjoint(from: context, into: output)
  else { return false }
  var pseudorandomKey = InlineArray<32, UInt8>(repeating: 0)
  var extract = HMACSHA256(key: salt)
  extract.update(inputKey)
  withUnsafeMutableBytes(of: &pseudorandomKey) { extract.finalize(into: $0) }

  var block = InlineArray<32, UInt8>(repeating: 0)
  var produced = 0
  var counter: UInt8 = 0
  while produced < output.count {
    counter += 1
    var expand = withUnsafeBytes(of: &pseudorandomKey) { HMACSHA256(key: $0) }
    if counter > 1 { withUnsafeBytes(of: &block) { expand.update($0) } }
    expand.update(label)
    expand.update(context)
    withUnsafeBytes(of: &counter) { expand.update($0) }
    withUnsafeMutableBytes(of: &block) { expand.finalize(into: $0) }
    var index = 0
    while index < 32, produced < output.count {
      output[produced] = block[index]
      produced += 1
      index += 1
    }
  }
  withUnsafeMutableBytes(of: &block) { eraseSecretBytes($0) }
  withUnsafeMutableBytes(of: &pseudorandomKey) { eraseSecretBytes($0) }
  return true
}
