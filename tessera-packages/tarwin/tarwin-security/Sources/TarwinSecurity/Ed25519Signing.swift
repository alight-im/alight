// Ed25519 signing (RFC 8032) for keys the kernel holds: DICE layer keys and
// the attestation quote (Tarwin.md sections 25.6 and 25.7). Unlike
// verification (Ed25519.swift), signing computes on secret scalars, so this
// file has its own arithmetic with no secret-dependent branch, array index
// or loop bound: field elements are sixteen 16-bit limbs in 64-bit signed
// words, selection is by mask, and scalar multiplication performs the same
// additions for every scalar. The verification arithmetic is deliberately
// not reused here; it branches on its operands, which is sound only because
// they are public.
//
// The method is the one of TweetNaCl (Bernstein, van Gastel, Janssen, Lange,
// Schwabe, Smetsers), transcribed limb for limb.

typealias EdSecretField = InlineArray<16, Int64>

/// Overwrite secret bytes. The call is never inlined, so the stores are not
/// visible to the caller's dead-store elimination as writes to a dying
/// local.
@inline(never)
func eraseSecretBytes(_ bytes: UnsafeMutableRawBufferPointer) {
  for index in 0..<bytes.count { bytes[index] = 0 }
}

private let edSecretD2: EdSecretField = [
  0xf159, 0x26b2, 0x9b94, 0xebd6, 0xb156, 0x8283, 0x149a, 0x00e0,
  0xd130, 0xeef3, 0x80f2, 0x198e, 0xfce7, 0x56df, 0xd9dc, 0x2406,
]
private let edSecretBaseX: EdSecretField = [
  0xd51a, 0x8f25, 0x2d60, 0xc956, 0xa7b2, 0x9525, 0xc760, 0x692c,
  0xdc5c, 0xfdd6, 0xe231, 0xc0a4, 0x53fe, 0xcd6e, 0x36d3, 0x2169,
]
private let edSecretBaseY: EdSecretField = [
  0x6658, 0x6666, 0x6666, 0x6666, 0x6666, 0x6666, 0x6666, 0x6666,
  0x6666, 0x6666, 0x6666, 0x6666, 0x6666, 0x6666, 0x6666, 0x6666,
]
private let edSecretOrder: InlineArray<32, Int64> = [
  0xed, 0xd3, 0xf5, 0x5c, 0x1a, 0x63, 0x12, 0x58,
  0xd6, 0x9c, 0xf7, 0xa2, 0xde, 0xf9, 0xde, 0x14,
  0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0x10,
]

@inline(__always)
private func fieldCarry(_ o: inout EdSecretField) {
  for i in 0..<16 {
    o[i] = o[i] &+ (1 << 16)
    let c = o[i] >> 16
    if i < 15 {
      o[i + 1] = o[i + 1] &+ (c &- 1)
    } else {
      o[0] = o[0] &+ (c &- 1) &+ 37 &* (c &- 1)
    }
    o[i] = o[i] &- (c << 16)
  }
}

/// Swap p and q when bit is 1, by mask.
@inline(__always)
private func fieldSwap(_ p: inout EdSecretField, _ q: inout EdSecretField, _ bit: Int64) {
  let mask = ~(bit &- 1)
  for i in 0..<16 {
    let t = mask & (p[i] ^ q[i])
    p[i] ^= t
    q[i] ^= t
  }
}

private func fieldPack(_ n: EdSecretField, into output: inout InlineArray<32, UInt8>) {
  var t = n
  var m = EdSecretField(repeating: 0)
  fieldCarry(&t)
  fieldCarry(&t)
  fieldCarry(&t)
  for _ in 0..<2 {
    m[0] = t[0] &- 0xffed
    for i in 1..<15 {
      m[i] = t[i] &- 0xffff &- ((m[i - 1] >> 16) & 1)
      m[i - 1] &= 0xffff
    }
    m[15] = t[15] &- 0x7fff &- ((m[14] >> 16) & 1)
    let borrow = (m[15] >> 16) & 1
    m[14] &= 0xffff
    fieldSwap(&t, &m, 1 &- borrow)
  }
  for i in 0..<16 {
    output[2 * i] = UInt8(truncatingIfNeeded: t[i])
    output[2 * i + 1] = UInt8(truncatingIfNeeded: t[i] >> 8)
  }
}

@inline(__always)
private func fieldAdd(_ a: EdSecretField, _ b: EdSecretField) -> EdSecretField {
  var o = EdSecretField(repeating: 0)
  for i in 0..<16 { o[i] = a[i] &+ b[i] }
  return o
}

@inline(__always)
private func fieldSub(_ a: EdSecretField, _ b: EdSecretField) -> EdSecretField {
  var o = EdSecretField(repeating: 0)
  for i in 0..<16 { o[i] = a[i] &- b[i] }
  return o
}

private func fieldMul(_ a: EdSecretField, _ b: EdSecretField) -> EdSecretField {
  var t = InlineArray<31, Int64>(repeating: 0)
  for i in 0..<16 {
    for j in 0..<16 { t[i + j] = t[i + j] &+ a[i] &* b[j] }
  }
  for i in 0..<15 { t[i] = t[i] &+ 38 &* t[i + 16] }
  var o = EdSecretField(repeating: 0)
  for i in 0..<16 { o[i] = t[i] }
  fieldCarry(&o)
  fieldCarry(&o)
  return o
}

/// 1/i by the fixed exponent p - 2: the same squarings and multiplications
/// for every input.
private func fieldInvert(_ i: EdSecretField) -> EdSecretField {
  var c = i
  var a = 253
  while a >= 0 {
    c = fieldMul(c, c)
    if a != 2 && a != 4 { c = fieldMul(c, i) }
    a -= 1
  }
  return c
}

private struct EdSecretPoint {
  var x: EdSecretField
  var y: EdSecretField
  var z: EdSecretField
  var t: EdSecretField
}

/// p += q, complete for every pair of points.
private func pointAdd(_ p: inout EdSecretPoint, _ q: EdSecretPoint) {
  let a = fieldMul(fieldSub(p.y, p.x), fieldSub(q.y, q.x))
  let b = fieldMul(fieldAdd(p.x, p.y), fieldAdd(q.x, q.y))
  let c = fieldMul(fieldMul(p.t, q.t), edSecretD2)
  var d = fieldMul(p.z, q.z)
  d = fieldAdd(d, d)
  let e = fieldSub(b, a)
  let f = fieldSub(d, c)
  let g = fieldAdd(d, c)
  let h = fieldAdd(b, a)
  p.x = fieldMul(e, f)
  p.y = fieldMul(h, g)
  p.z = fieldMul(g, f)
  p.t = fieldMul(e, h)
}

@inline(__always)
private func pointSwap(_ p: inout EdSecretPoint, _ q: inout EdSecretPoint, _ bit: Int64) {
  fieldSwap(&p.x, &q.x, bit)
  fieldSwap(&p.y, &q.y, bit)
  fieldSwap(&p.z, &q.z, bit)
  fieldSwap(&p.t, &q.t, bit)
}

/// The encoding of scalar·B. Every scalar costs the same 256 additions and
/// 256 doublings.
private func scalarBaseEncoded(
  _ scalar: InlineArray<32, UInt8>, into output: inout InlineArray<32, UInt8>
) {
  var one = EdSecretField(repeating: 0)
  one[0] = 1
  var p = EdSecretPoint(x: EdSecretField(repeating: 0), y: one, z: one, t: EdSecretField(repeating: 0))
  var q = EdSecretPoint(
    x: edSecretBaseX, y: edSecretBaseY, z: one, t: fieldMul(edSecretBaseX, edSecretBaseY))
  var i = 255
  while i >= 0 {
    let bit = Int64((scalar[i / 8] >> UInt8(i & 7)) & 1)
    pointSwap(&p, &q, bit)
    pointAdd(&q, p)
    pointAdd(&p, p)
    pointSwap(&p, &q, bit)
    i -= 1
  }
  let inverse = fieldInvert(p.z)
  let x = fieldMul(p.x, inverse)
  let y = fieldMul(p.y, inverse)
  fieldPack(y, into: &output)
  var xBytes = InlineArray<32, UInt8>(repeating: 0)
  fieldPack(x, into: &xBytes)
  output[31] ^= (xBytes[0] & 1) << 7
  withUnsafeMutableBytes(of: &p) { eraseSecretBytes($0) }
  withUnsafeMutableBytes(of: &q) { eraseSecretBytes($0) }
  withUnsafeMutableBytes(of: &xBytes) { eraseSecretBytes($0) }
}

/// Reduce the 512-bit little-endian value in x modulo the group order.
private func reduceModOrder(
  _ x: inout InlineArray<64, Int64>, into output: inout InlineArray<32, UInt8>
) {
  var i = 63
  while i >= 32 {
    var carry: Int64 = 0
    var j = i - 32
    while j < i - 12 {
      x[j] = x[j] &+ carry &- 16 &* x[i] &* edSecretOrder[j - (i - 32)]
      carry = (x[j] &+ 128) >> 8
      x[j] = x[j] &- (carry << 8)
      j += 1
    }
    x[j] = x[j] &+ carry
    x[i] = 0
    i -= 1
  }
  var carry: Int64 = 0
  for j in 0..<32 {
    x[j] = x[j] &+ carry &- (x[31] >> 4) &* edSecretOrder[j]
    carry = x[j] >> 8
    x[j] &= 255
  }
  for j in 0..<32 { x[j] = x[j] &- carry &* edSecretOrder[j] }
  for i in 0..<32 {
    x[i + 1] = x[i + 1] &+ (x[i] >> 8)
    output[i] = UInt8(truncatingIfNeeded: x[i])
  }
}

/// An Ed25519 private key expanded for signing. The seed is not stored; the
/// expanded scalar and nonce prefix live only inside this value, which cannot
/// be copied and is only ever lent by `withEd25519SigningKey`, which erases
/// it. There is no accessor for either secret: the key signs, and yields its
/// public half, and nothing else (section 25.7).
public struct Ed25519SigningKey: ~Copyable {
  private var scalar = InlineArray<32, UInt8>(repeating: 0)
  private var prefix = InlineArray<32, UInt8>(repeating: 0)
  private var publicKey = InlineArray<32, UInt8>(repeating: 0)

  /// Expand a 32-byte seed. Nil for any other length.
  fileprivate init?(seed: UnsafeRawBufferPointer) {
    guard seed.count == 32 else { return nil }
    var expanded = InlineArray<64, UInt8>(repeating: 0)
    withUnsafeMutableBytes(of: &expanded) { sha512(seed, into: $0) }
    expanded[0] &= 248
    expanded[31] &= 127
    expanded[31] |= 64
    for i in 0..<32 {
      scalar[i] = expanded[i]
      prefix[i] = expanded[32 + i]
    }
    withUnsafeMutableBytes(of: &expanded) { eraseSecretBytes($0) }
    scalarBaseEncoded(scalar, into: &publicKey)
  }

  /// Write the 32-byte public key. False when `output` is not 32 bytes.
  public borrowing func copyPublicKey(into output: UnsafeMutableRawBufferPointer) -> Bool {
    guard output.count == 32 else { return false }
    for i in 0..<32 { output[i] = publicKey[i] }
    return true
  }

  /// Sign `message` deterministically per RFC 8032, writing the 64-byte
  /// signature. False, with nothing written, when `signature` is not 64
  /// bytes or overlaps the message it must leave intact. The message may be
  /// any length including empty.
  public borrowing func sign(
    _ message: UnsafeRawBufferPointer, into signature: UnsafeMutableRawBufferPointer
  ) -> Bool {
    guard signature.count == 64, outputDisjoint(from: message, into: signature)
    else { return false }
    var digest = InlineArray<64, UInt8>(repeating: 0)
    var nonce = InlineArray<32, UInt8>(repeating: 0)
    var wide = InlineArray<64, Int64>(repeating: 0)

    // r = SHA-512(prefix || message) mod L.
    var hash = SHA512()
    var prefixCopy = prefix
    withUnsafeBytes(of: &prefixCopy) { hash.update($0) }
    hash.update(message)
    withUnsafeMutableBytes(of: &digest) { hash.finalize(into: $0) }
    for i in 0..<64 { wide[i] = Int64(digest[i]) }
    reduceModOrder(&wide, into: &nonce)

    // R = r·B.
    var encodedR = InlineArray<32, UInt8>(repeating: 0)
    scalarBaseEncoded(nonce, into: &encodedR)

    // h = SHA-512(R || A || message) mod L.
    var publicCopy = publicKey
    hash = SHA512()
    withUnsafeBytes(of: &encodedR) { hash.update($0) }
    withUnsafeBytes(of: &publicCopy) { hash.update($0) }
    hash.update(message)
    withUnsafeMutableBytes(of: &digest) { hash.finalize(into: $0) }
    var challenge = InlineArray<32, UInt8>(repeating: 0)
    for i in 0..<64 { wide[i] = Int64(digest[i]) }
    reduceModOrder(&wide, into: &challenge)

    // S = (r + h·a) mod L.
    for i in 0..<64 { wide[i] = 0 }
    for i in 0..<32 { wide[i] = Int64(nonce[i]) }
    for i in 0..<32 {
      for j in 0..<32 {
        wide[i + j] = wide[i + j] &+ Int64(challenge[i]) &* Int64(scalar[j])
      }
    }
    var s = InlineArray<32, UInt8>(repeating: 0)
    reduceModOrder(&wide, into: &s)

    for i in 0..<32 {
      signature[i] = encodedR[i]
      signature[32 + i] = s[i]
    }
    withUnsafeMutableBytes(of: &prefixCopy) { eraseSecretBytes($0) }
    withUnsafeMutableBytes(of: &digest) { eraseSecretBytes($0) }
    withUnsafeMutableBytes(of: &nonce) { eraseSecretBytes($0) }
    withUnsafeMutableBytes(of: &wide) { eraseSecretBytes($0) }
    return true
  }

  fileprivate mutating func erase() {
    withUnsafeMutableBytes(of: &scalar) { eraseSecretBytes($0) }
    withUnsafeMutableBytes(of: &prefix) { eraseSecretBytes($0) }
  }
}

/// Expand `seed` into a signing key, lend it to `body`, and erase it before
/// returning. The key cannot be copied or kept: it exists only for the
/// duration of the call. Nil when the seed is not 32 bytes.
public func withEd25519SigningKey<Result>(
  seed: UnsafeRawBufferPointer, _ body: (borrowing Ed25519SigningKey) -> Result
) -> Result? {
  guard var key = Ed25519SigningKey(seed: seed) else { return nil }
  let result = body(key)
  key.erase()
  return result
}
