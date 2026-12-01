// Ed25519 signature verification (RFC 8032, strict decoding) for Tarwin's
// hybrid image signatures. Section 25.3 signs with hybrid Ed25519 and
// ML-DSA-65; this is the Ed25519 half. Verification inputs — the public key,
// the signature and the signed bytes — are all public values, so the
// implementation does not require constant-time discipline: no secret
// material ever enters a verification. Decoding is strictly canonical:
// out-of-range field encodings, a non-canonical scalar and points that fail
// decompression reject before any arithmetic is trusted.
//
// Field arithmetic is modulo p = 2^255 - 19 in four 64-bit limbs, fully
// reduced after every operation. Because canonical operands are below p,
// their sum is below 2p = 2^256 - 38 and never carries out of 256 bits, and
// every product is below 2^510, so reduction never loses a high limb. Scalar
// reduction modulo the group order L processes one bit per iteration; cost
// is fixed per verification.

/// A field element modulo 2^255 - 19, little-endian limbs, always canonical.
struct EdField {
  var v: (UInt64, UInt64, UInt64, UInt64)

  static let zero = EdField(v: (0, 0, 0, 0))
  static let one = EdField(v: (1, 0, 0, 0))

  // p = 2^255 - 19 as limbs: (2^64 - 19, 2^64 - 1, 2^64 - 1, 2^63 - 1).
  static let p0: UInt64 = 0xFFFF_FFFF_FFFF_FFED
  static let p3: UInt64 = 0x7FFF_FFFF_FFFF_FFFF

  static func == (a: EdField, b: EdField) -> Bool {
    a.v.0 == b.v.0 && a.v.1 == b.v.1 && a.v.2 == b.v.2 && a.v.3 == b.v.3
  }

  static func != (a: EdField, b: EdField) -> Bool { !(a == b) }

  private static func limbs(_ x: (UInt64, UInt64, UInt64, UInt64)) -> [UInt64] {
    [x.0, x.1, x.2, x.3]
  }

  /// Is the 256-bit integer x >= p? Compares high limbs first.
  private static func geqP(_ x: (UInt64, UInt64, UInt64, UInt64)) -> Bool {
    let p: [UInt64] = [p0, UInt64.max, UInt64.max, p3]
    let l = limbs(x)
    for i in stride(from: 3, through: 0, by: -1) {
      if l[i] != p[i] { return l[i] > p[i] }
    }
    return true
  }

  /// x - p, borrowing exactly once per limb. Requires x >= p.
  private static func subP(_ x: (UInt64, UInt64, UInt64, UInt64))
    -> (UInt64, UInt64, UInt64, UInt64)
  {
    let p: [UInt64] = [p0, UInt64.max, UInt64.max, p3]
    let l = limbs(x)
    var out = [UInt64](repeating: 0, count: 4)
    var borrow: UInt64 = 0
    for i in 0..<4 {
      let (d1, b1) = l[i].subtractingReportingOverflow(p[i])
      let (d2, b2) = d1.subtractingReportingOverflow(borrow)
      out[i] = d2
      borrow = (b1 ? 1 : 0) | (b2 ? 1 : 0)
    }
    return (out[0], out[1], out[2], out[3])
  }

  /// Bring a 256-bit value into [0, p). Any input below 2^256 = 2p + 38
  /// needs at most two subtractions.
  private static func canon(_ x: (UInt64, UInt64, UInt64, UInt64)) -> EdField {
    var r = x
    if geqP(r) { r = subP(r) }
    if geqP(r) { r = subP(r) }
    return EdField(v: r)
  }

  static func add(_ a: EdField, _ b: EdField) -> EdField {
    let al = limbs(a.v)
    let bl = limbs(b.v)
    var out = [UInt64](repeating: 0, count: 4)
    var carry: UInt64 = 0
    for i in 0..<4 {
      let (s1, c1) = al[i].addingReportingOverflow(bl[i])
      let (s2, c2) = s1.addingReportingOverflow(carry)
      out[i] = s2
      carry = (c1 ? 1 : 0) | (c2 ? 1 : 0)
    }
    // a + b < 2p < 2^256, so the carry out is always zero and at most one
    // subtraction of p canonicalizes; canon covers the worst case anyway.
    return canon((out[0], out[1], out[2], out[3]))
  }

  static func sub(_ a: EdField, _ b: EdField) -> EdField {
    let al = limbs(a.v)
    let bl = limbs(b.v)
    var out = [UInt64](repeating: 0, count: 4)
    var borrow: UInt64 = 0
    for i in 0..<4 {
      let (d1, b1) = al[i].subtractingReportingOverflow(bl[i])
      let (d2, b2) = d1.subtractingReportingOverflow(borrow)
      out[i] = d2
      borrow = (b1 ? 1 : 0) | (b2 ? 1 : 0)
    }
    if borrow > 0 {
      // a - b negative: the wrapped 256-bit difference plus p, itself
      // wrapping once, is the canonical positive representative in [0, p).
      let p: [UInt64] = [p0, UInt64.max, UInt64.max, p3]
      var carry: UInt64 = 0
      for i in 0..<4 {
        let (s1, c1) = out[i].addingReportingOverflow(p[i])
        let (s2, c2) = s1.addingReportingOverflow(carry)
        out[i] = s2
        carry = (c1 ? 1 : 0) | (c2 ? 1 : 0)
      }
    }
    return EdField(v: (out[0], out[1], out[2], out[3]))
  }

  static func mul(_ a: EdField, _ b: EdField) -> EdField {
    let al = limbs(a.v)
    let bl = limbs(b.v)
    var wide = [UInt64](repeating: 0, count: 8)
    for i in 0..<4 {
      var carry: UInt64 = 0
      for j in 0..<4 {
        let m = al[i].multipliedFullWidth(by: bl[j])
        let (s1, c1) = wide[i + j].addingReportingOverflow(m.low)
        let (s2, c2) = s1.addingReportingOverflow(carry)
        wide[i + j] = s2
        // Canonical operands keep the top limb below 2^63, so each product's
        // high word is below 2^62 and adding two carry bits cannot overflow.
        carry = m.high &+ (c1 ? 1 : 0) &+ (c2 ? 1 : 0)
      }
      var k = i + 4
      while carry > 0 {
        let (s, c) = wide[k].addingReportingOverflow(carry)
        wide[k] = s
        carry = c ? 1 : 0
        k += 1
      }
    }
    // Fold limbs 4...7 down: 2^(64i) ≡ 38·2^(64(i-4)) (mod p) because
    // 2^256 ≡ 38. Every fold strictly decreases the total value, and the
    // initial product below 2^510 never overflows the eight limbs.
    while true {
      var hi = 7
      while hi >= 4, wide[hi] == 0 { hi -= 1 }
      if hi < 4 { break }
      let limb = wide[hi]
      wide[hi] = 0
      let m = limb.multipliedFullWidth(by: 38)
      var pos = hi - 4
      let (s1, c1) = wide[pos].addingReportingOverflow(m.low)
      wide[pos] = s1
      var carry = m.high &+ (c1 ? 1 : 0)
      pos += 1
      while carry > 0 {
        let (s, c) = wide[pos].addingReportingOverflow(carry)
        wide[pos] = s
        carry = c ? 1 : 0
        pos += 1
      }
    }
    return canon((wide[0], wide[1], wide[2], wide[3]))
  }

  static func square(_ a: EdField) -> EdField { mul(a, a) }

  /// base^exponent mod p, square-and-multiply over little-endian limbs.
  static func pow(_ base: EdField, exponent: (UInt64, UInt64, UInt64, UInt64)) -> EdField {
    var result = EdField.one
    var power = base
    let e = [exponent.0, exponent.1, exponent.2, exponent.3]
    for limb in e {
      var bits = limb
      for _ in 0..<64 {
        if bits & 1 == 1 { result = mul(result, power) }
        power = square(power)
        bits >>= 1
      }
    }
    return result
  }

  static func invert(_ a: EdField) -> EdField {
    // p - 2 = 2^255 - 21: limbs (p0 - 2, max, max, p3).
    pow(a, exponent: (p0 &- 2, UInt64.max, UInt64.max, p3))
  }

  /// Parse a canonical little-endian field element; nil when the encoding is
  /// not below p.
  static func decodeCanonical(_ bytes: [UInt8]) -> EdField? {
    guard bytes.count == 32 else { return nil }
    var l = [UInt64](repeating: 0, count: 4)
    for i in 0..<4 {
      var v: UInt64 = 0
      for j in 0..<8 {
        v |= UInt64(bytes[i * 8 + j]) << (8 * j)
      }
      l[i] = v
    }
    let x = (l[0], l[1], l[2], l[3])
    guard !geqP(x) else { return nil }
    return EdField(v: x)
  }

  var isOdd: Bool { v.0 & 1 == 1 }
}

// (p+3)/8 = 2^252 - 2, little-endian limbs.
private let edExpP38: (UInt64, UInt64, UInt64, UInt64) = (
  0xFFFF_FFFF_FFFF_FFFE, 0xFFFF_FFFF_FFFF_FFFF, 0xFFFF_FFFF_FFFF_FFFF, 0x0FFF_FFFF_FFFF_FFFF
)
// (p-1)/4 = 2^253 - 5, little-endian limbs.
private let edExpP14: (UInt64, UInt64, UInt64, UInt64) = (
  0xFFFF_FFFF_FFFF_FFFB, 0xFFFF_FFFF_FFFF_FFFF, 0xFFFF_FFFF_FFFF_FFFF, 0x1FFF_FFFF_FFFF_FFFF
)

/// The group order L = 2^252 + 27742317777372353535851937790883648493.
private let edL: [UInt64] = [
  0x5812_631A_5CF5_D3ED, 0x14DE_F9DE_A2F7_9CD6, 0x0000_0000_0000_0000, 0x1000_0000_0000_0000,
]

private func edGeqL(_ r: [UInt64]) -> Bool {
  for i in stride(from: 3, through: 0, by: -1) {
    if r[i] != edL[i] { return r[i] > edL[i] }
  }
  return true
}

private func edSubLInPlace(_ r: inout [UInt64]) {
  var borrow: UInt64 = 0
  for i in 0..<4 {
    let (d1, b1) = r[i].subtractingReportingOverflow(edL[i])
    let (d2, b2) = d1.subtractingReportingOverflow(borrow)
    r[i] = d2
    borrow = (b1 ? 1 : 0) | (b2 ? 1 : 0)
  }
}

/// Reduce a 64-byte little-endian integer modulo L, one bit per iteration.
/// Before each step r < L, so 2r + bit < 2L + 1 < 2^254 and a single
/// conditional subtraction restores the invariant; the doubling never
/// carries out of 256 bits.
func edScalarReduce64(_ bytes: [UInt8]) -> (UInt64, UInt64, UInt64, UInt64)? {
  guard bytes.count == 64 else { return nil }
  var r = [UInt64](repeating: 0, count: 4)
  for bitIndex in stride(from: 511, through: 0, by: -1) {
    let bit = UInt64((bytes[bitIndex / 8] >> UInt8(bitIndex % 8)) & 1)
    var carry = bit
    for i in 0..<4 {
      let newCarry = r[i] >> 63
      r[i] = (r[i] << 1) | carry
      carry = newCarry
    }
    if edGeqL(r) { edSubLInPlace(&r) }
  }
  return (r[0], r[1], r[2], r[3])
}

/// d = -121665/121666 mod p, computed once at first use. File-scope lazy
/// initialization keeps the inversion out of every point addition.
private let edCurveD: EdField = {
  let num = EdField(v: (121665, 0, 0, 0))
  let den = EdField(v: (121666, 0, 0, 0))
  return EdField.sub(.zero, EdField.mul(num, EdField.invert(den)))
}()

/// The edwards25519 base point, derived once from y = 4/5 with even x exactly
/// as RFC 8032 defines it, so no opaque constant enters the kernel.
private let edBasePointValue: EdPoint? = {
  let y = EdField.mul(EdField(v: (4, 0, 0, 0)), EdField.invert(EdField(v: (5, 0, 0, 0))))
  let y2 = EdField.square(y)
  let u = EdField.sub(y2, .one)
  let v = EdField.add(EdField.mul(edCurveD, y2), .one)
  let x2 = EdField.mul(u, EdField.invert(v))
  return EdPoint.recover(x2: x2, y: y, sign: 0)
}()

/// A point on edwards25519 in extended projective coordinates (X : Y : Z : T)
/// with x = X/Z, y = Y/Z, x·y = T/Z.
struct EdPoint {
  var x: EdField
  var y: EdField
  var z: EdField
  var t: EdField

  static let identity = EdPoint(x: .zero, y: .one, z: .one, t: .zero)

  static var d: EdField { edCurveD }

  /// Complete twisted-Edwards addition (add-2008-hwcd, a = -1). d is not a
  /// square on edwards25519, so the formula is complete: correct for every
  /// pair of inputs including doublings and the identity.
  static func add(_ p: EdPoint, _ q: EdPoint) -> EdPoint {
    let a = EdField.mul(p.x, q.x)
    let b = EdField.mul(p.y, q.y)
    let c = EdField.mul(EdField.mul(p.t, q.t), EdPoint.d)
    let dd = EdField.mul(p.z, q.z)
    var e = EdField.mul(EdField.add(p.x, p.y), EdField.add(q.x, q.y))
    e = EdField.sub(e, a)
    e = EdField.sub(e, b)
    let f = EdField.sub(dd, c)
    let g = EdField.add(dd, c)
    let h = EdField.add(b, a)  // B - aA with a = -1
    return EdPoint(
      x: EdField.mul(e, f),
      y: EdField.mul(g, h),
      z: EdField.mul(f, g),
      t: EdField.mul(e, h))
  }

  /// Scalar multiplication by double-and-add over the little-endian bits of
  /// a scalar already reduced below L. Both inputs are public in
  /// verification, so branching on public bits leaks nothing.
  static func multiply(_ point: EdPoint, scalar: (UInt64, UInt64, UInt64, UInt64)) -> EdPoint {
    var acc = EdPoint.identity
    var power = point
    for limb in [scalar.0, scalar.1, scalar.2, scalar.3] {
      var bits = limb
      for _ in 0..<64 {
        if bits & 1 == 1 { acc = add(acc, power) }
        power = add(power, power)
        bits >>= 1
      }
    }
    return acc
  }

  /// Recover x from x² with the RFC 8032 square-root discipline: candidate
  /// x2^((p+3)/8), corrected by sqrt(-1) = 2^((p-1)/4) when the candidate is
  /// the negative root, rejecting when no square root exists. Then apply the
  /// wire sign bit, rejecting the illegal zero-x-plus-sign-one encoding.
  static func recover(x2: EdField, y: EdField, sign: UInt8) -> EdPoint? {
    var x = EdField.pow(x2, exponent: edExpP38)
    if EdField.square(x) != x2 {
      let sqrtM1 = EdField.pow(EdField(v: (2, 0, 0, 0)), exponent: edExpP14)
      x = EdField.mul(x, sqrtM1)
      guard EdField.square(x) == x2 else { return nil }
    }
    let xIsZero = x == EdField.zero
    if xIsZero, sign == 1 { return nil }
    if (x.isOdd ? UInt8(1) : 0) != sign {
      x = EdField.sub(.zero, x)
    }
    return EdPoint(x: x, y: y, z: .one, t: EdField.mul(x, y))
  }

  /// RFC 8032 point decompression with strict canonical decoding.
  static func decode(_ bytes: [UInt8]) -> EdPoint? {
    guard bytes.count == 32 else { return nil }
    var held = bytes
    let sign = (held[31] >> 7) & 1
    held[31] &= 0x7F
    guard let y = EdField.decodeCanonical(held) else { return nil }
    let y2 = EdField.square(y)
    let u = EdField.sub(y2, .one)
    let v = EdField.add(EdField.mul(EdPoint.d, y2), .one)
    // Division is defined only for a nonzero denominator. On edwards25519
    // -1/d is nonsquare, so no valid y can make v zero; reject the degenerate
    // encoding anyway rather than giving zero a reciprocal.
    guard v != .zero else { return nil }
    let x2 = EdField.mul(u, EdField.invert(v))
    return recover(x2: x2, y: y, sign: sign)
  }

  /// Projective equality: x1z2 == x2z1 and y1z2 == y2z1.
  static func equals(_ p: EdPoint, _ q: EdPoint) -> Bool {
    EdField.mul(p.x, q.z) == EdField.mul(q.x, p.z)
      && EdField.mul(p.y, q.z) == EdField.mul(q.y, p.z)
  }
}

private func edBasePoint() -> EdPoint? { edBasePointValue }

private func bytesOf(_ buffer: UnsafeRawBufferPointer) -> [UInt8] {
  var out = [UInt8](repeating: 0, count: buffer.count)
  for i in 0..<buffer.count { out[i] = buffer[i] }
  return out
}

/// Verify one Ed25519 signature over a message, strictly per RFC 8032 with
/// canonical decoding. `publicKey` is 32 bytes, `signature` 64 and `message`
/// the exact signed bytes — in Tarwin, the hybrid signing message the loader
/// builds (section 7.1 note 2). Returns false for every malformed or
/// mismatching input; there is no partial or alternate verification outcome.
public func ed25519Verify(
  publicKey: UnsafeRawBufferPointer,
  signature: UnsafeRawBufferPointer,
  message: UnsafeRawBufferPointer
) -> Bool {
  guard publicKey.count == 32, signature.count == 64 else { return false }
  guard let a = EdPoint.decode(bytesOf(publicKey)) else { return false }
  guard let r = EdPoint.decode(Array(bytesOf(signature)[0..<32])) else { return false }
  // s is the little-endian scalar in the second half and must be canonical.
  let sigBytes = bytesOf(signature)
  var sLimbs = [UInt64](repeating: 0, count: 4)
  for i in 0..<4 {
    var v: UInt64 = 0
    for j in 0..<8 {
      v |= UInt64(sigBytes[32 + i * 8 + j]) << (8 * j)
    }
    sLimbs[i] = v
  }
  guard !edGeqL(sLimbs) else { return false }
  // h = SHA-512(R || A || M) reduced modulo L.
  var sha = SHA512()
  sha.update(UnsafeRawBufferPointer(start: signature.baseAddress, count: 32))
  sha.update(publicKey)
  sha.update(message)
  var digest = [UInt8](repeating: 0, count: 64)
  digest.withUnsafeMutableBytes { sha.finalize(into: $0) }
  guard let hScalar = edScalarReduce64(digest) else { return false }
  guard let base = edBasePoint() else { return false }
  let sB = EdPoint.multiply(base, scalar: (sLimbs[0], sLimbs[1], sLimbs[2], sLimbs[3]))
  let hA = EdPoint.multiply(a, scalar: hScalar)
  let rhA = EdPoint.add(r, hA)
  return EdPoint.equals(sB, rhA)
}
