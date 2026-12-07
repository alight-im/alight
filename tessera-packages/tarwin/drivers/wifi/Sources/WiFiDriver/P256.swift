/// NIST P-256 prime-field and curve arithmetic for the SAE password
/// element and dragonfly commit exchange (ECC group 19).
///
/// The driver implements the arithmetic itself for the same reason it
/// implements AES: the password element derivation and the commit proof
/// are part of the station's own security contract, and a station that
/// computes the wrong group law cannot prove it shares the network's
/// password at all. Values are fixed four-limb little-endian unsigned
/// integers; every operation reduces exactly, so a malformed or hostile
/// peer input can never produce an unreduced or out-of-range value the
/// rest of the exchange would silently believe.
public enum WiFiP256 {
  /// A 256-bit unsigned integer as four little-endian 64-bit limbs.
  /// Arithmetic on values of this type is exact wrapping computer
  /// arithmetic; the modular operations below reduce explicitly.
  public struct Word: Equatable, Sendable {
    public var limbs: [UInt64]

    /// The zero value.
    public init() { limbs = [0, 0, 0, 0] }

    /// Interpret exactly 32 big-endian bytes as a 256-bit value.
    public init?(bigEndian bytes: [UInt8]) {
      guard bytes.count == 32 else { return nil }
      var limbs = [UInt64](repeating: 0, count: 4)
      for i in 0..<4 {
        var limb: UInt64 = 0
        for j in 0..<8 {
          limb |= UInt64(bytes[(3 - i) * 8 + j]) << (8 * (7 - j))
        }
        limbs[i] = limb
      }
      self.limbs = limbs
    }

    public init(limbs: [UInt64]) { self.limbs = limbs }

    /// The value as exactly 32 big-endian bytes.
    public var bigEndianBytes: [UInt8] {
      var out = [UInt8](repeating: 0, count: 32)
      for i in 0..<4 {
        for j in 0..<8 {
          out[(3 - i) * 8 + j] = UInt8(truncatingIfNeeded: limbs[i] >> (8 * (7 - j)))
        }
      }
      return out
    }

    public static func == (a: Word, b: Word) -> Bool { a.limbs == b.limbs }

    /// True when the value is zero.
    public var isZero: Bool { limbs[0] | limbs[1] | limbs[2] | limbs[3] == 0 }

    /// True when the value is one.
    public var isOne: Bool { limbs[0] == 1 && limbs[1] | limbs[2] | limbs[3] == 0 }

    /// Bit `index` of the value, zero-indexed from the least significant.
    public func bit(_ index: Int) -> UInt64 {
      (limbs[index / 64] >> (index % 64)) & 1
    }

    /// The least significant bit, the oddness evidence of the value.
    public var isOdd: Bool { limbs[0] & 1 == 1 }

    /// Ordering comparison on the exact values.
    public static func < (a: Word, b: Word) -> Bool {
      for i in stride(from: 3, through: 0, by: -1) {
        if a.limbs[i] != b.limbs[i] { return a.limbs[i] < b.limbs[i] }
      }
      return false
    }

    public static func <= (a: Word, b: Word) -> Bool { !(b < a) }
    public static func >= (a: Word, b: Word) -> Bool { !(a < b) }
  }

  /// The field prime of the curve: 2^256 - 2^224 + 2^192 + 2^96 - 1.
  public static let prime = Word(limbs: [
    0xffff_ffff_ffff_ffff, 0x0000_0000_ffff_ffff, 0x0000_0000_0000_0000, 0xffff_ffff_0000_0001,
  ])

  /// The group order of the curve's generator.
  public static let order = Word(limbs: [
    0xf3b9_cac2_fc63_2551, 0xbce6_faad_a717_9e84, 0xffff_ffff_ffff_ffff, 0xffff_ffff_0000_0000,
  ])

  /// The curve coefficient b; the a coefficient is -3 modulo the prime.
  public static let coefficientB = Word(limbs: [
    0x3bce_3c3e_27d2_604b, 0x651d_06b0_cc53_b0f6, 0xb3eb_bd55_7698_86bc, 0x5ac6_35d8_aa3a_93e7,
  ])

  /// The curve's base point. Diffie-Hellman key shares are scalar
  /// multiples of exactly this point; the dragonfly exchange never uses
  /// it because its elements derive from the password instead.
  public static let generator = Point.affine(
    x: Word(limbs: [
      0xf4a1_3945_d898_c296, 0x7703_7d81_2deb_33a0, 0xf8bc_e6e5_63a4_40f2, 0x6b17_d1f2_e12c_4247,
    ]),
    y: Word(limbs: [
      0xcbb6_4068_37bf_51f5, 0x2bce_3357_6b31_5ece, 0x8ee7_eb4a_7c0f_9e16, 0x4fe3_42e2_fe1a_7f9b,
    ]))

  /// Wrapping addition with the carry out.
  static func addRaw(_ a: Word, _ b: Word) -> (Word, UInt64) {
    var out = [UInt64](repeating: 0, count: 4)
    var carry: UInt64 = 0
    for i in 0..<4 {
      let s1 = a.limbs[i].addingReportingOverflow(b.limbs[i])
      let s2 = s1.0.addingReportingOverflow(carry)
      out[i] = s2.0
      carry = (s1.1 ? 1 : 0) + (s2.1 ? 1 : 0)
    }
    return (Word(limbs: out), carry)
  }

  /// Wrapping subtraction with the borrow out.
  static func subRaw(_ a: Word, _ b: Word) -> (Word, UInt64) {
    var out = [UInt64](repeating: 0, count: 4)
    var borrow: UInt64 = 0
    for i in 0..<4 {
      let d1 = a.limbs[i].subtractingReportingOverflow(b.limbs[i])
      let d2 = d1.0.subtractingReportingOverflow(borrow)
      out[i] = d2.0
      borrow = (d1.1 ? 1 : 0) + (d2.1 ? 1 : 0)
    }
    return (Word(limbs: out), borrow)
  }

  /// (a + b) mod m for a, b already reduced modulo m. The exact sum is
  /// below 2m, so at most one subtraction of m corrects it; the carry-out
  /// case is exact because the wrapped difference is then already in
  /// range, as the full-width argument in the implementation notes shows.
  public static func addMod(_ a: Word, _ b: Word, modulus m: Word) -> Word {
    let (sum, carry) = addRaw(a, b)
    let (difference, borrow) = subRaw(sum, m)
    // When the addition carried out, or the sum is at least the modulus,
    // the difference is the reduced value. A borrow with no carry means
    // the sum is below the modulus and already reduced.
    if carry == 1 || borrow == 0 { return difference }
    return sum
  }

  /// (a - b) mod m for a, b already reduced modulo m.
  public static func subMod(_ a: Word, _ b: Word, modulus m: Word) -> Word {
    let (difference, borrow) = subRaw(a, b)
    if borrow == 0 { return difference }
    // a - b wrapped: adding the modulus back yields the exact positive
    // residue, which is below the modulus because a, b < m.
    let (restored, _) = addRaw(difference, m)
    return restored
  }

  /// The 512-bit exact product of two words as eight little-endian limbs.
  /// Each partial product's halves are rippled into the accumulation
  /// independently with full carry propagation, so no overflow bit of
  /// any intermediate addition is ever lost; the exact product is below
  /// 2^512, so the final ripple can never run out of limbs.
  static func product(_ a: Word, _ b: Word) -> [UInt64] {
    var out = [UInt64](repeating: 0, count: 8)
    func addRipple(_ value: UInt64, at position: Int) {
      if value == 0 { return }
      let s = out[position].addingReportingOverflow(value)
      out[position] = s.0
      var carry = s.1
      var index = position + 1
      while carry {
        let s2 = out[index].addingReportingOverflow(1)
        out[index] = s2.0
        carry = s2.1
        index += 1
      }
    }
    for i in 0..<4 {
      for j in 0..<4 {
        let wide = a.limbs[i].multipliedFullWidth(by: b.limbs[j])
        addRipple(wide.low, at: i + j)
        addRipple(wide.high, at: i + j + 1)
      }
    }
    return out
  }

  /// (a * b) mod m for a, b already reduced modulo m, by exact 512-bit
  /// multiplication followed by bitwise long-division reduction. The
  /// reduction is the specification of division itself: the remainder
  /// accumulates one product bit at a time, most significant first,
  /// subtracting the modulus whenever the running value reaches it, so
  /// the result is the exact residue regardless of the modulus's shape.
  public static func mulMod(_ a: Word, _ b: Word, modulus m: Word) -> Word {
    reduce(product(a, b), modulus: m)
  }

  /// Reduce a 512-bit value (eight little-endian limbs) modulo m by
  /// bitwise long division. Correct for any nonzero modulus of at most
  /// 256 bits.
  public static func reduce(_ wide: [UInt64], modulus m: Word) -> Word {
    var remainder = Word()
    for bitIndex in stride(from: 511, through: 0, by: -1) {
      // remainder = remainder * 2 + bit, tracking the shift-out bit.
      let incoming = (wide[bitIndex / 64] >> (bitIndex % 64)) & 1
      var carry = incoming
      var shifted = [UInt64](repeating: 0, count: 4)
      for i in 0..<4 {
        let nextCarry = remainder.limbs[i] >> 63
        shifted[i] = (remainder.limbs[i] << 1) | carry
        carry = nextCarry
      }
      remainder = Word(limbs: shifted)
      // The pre-shift remainder is below the modulus, so the shifted
      // value is below 2m and at most one subtraction reduces it. When
      // the shift itself carried out of 256 bits, the value is certainly
      // at least m (which has its top bit in the upper range for the
      // moduli in use here) and the wrapped subtraction is exact.
      let (difference, borrow) = subRaw(remainder, m)
      if carry == 1 || borrow == 0 { remainder = difference }
    }
    return remainder
  }

  /// (base ^ exponent) mod m by most-significant-bit-first square and
  /// multiply. The exponent is a full 256-bit word; leading zeros cost
  /// squarings but change nothing.
  public static func expMod(_ base: Word, exponent: Word, modulus m: Word) -> Word {
    var result = Word(limbs: [1, 0, 0, 0])
    for bitIndex in stride(from: 255, through: 0, by: -1) {
      result = mulMod(result, result, modulus: m)
      if exponent.bit(bitIndex) == 1 {
        result = mulMod(result, base, modulus: m)
      }
    }
    return result
  }

  /// The multiplicative inverse of a nonzero value modulo the field
  /// prime, by Fermat's little theorem: a^(p-2) mod p.
  public static func invertField(_ a: Word) -> Word {
    let minusTwo = Word(limbs: [
      0xffff_ffff_ffff_fffd, 0x0000_0000_ffff_ffff, 0x0000_0000_0000_0000, 0xffff_ffff_0000_0001,
    ])
    return expMod(a, exponent: minusTwo, modulus: prime)
  }

  /// The Legendre symbol evidence of a field value: true when a square
  /// root exists modulo the prime, computed as a^((p-1)/2) == 1.
  public static func isQuadraticResidue(_ a: Word) -> Bool {
    if a.isZero { return true }
    let exponent = Word(limbs: [
      0xffff_ffff_ffff_ffff, 0x0000_0000_7fff_ffff, 0x8000_0000_0000_0000, 0x7fff_ffff_8000_0000,
    ])
    return expMod(a, exponent: exponent, modulus: prime).isOne
  }

  /// A square root of a quadratic residue modulo the prime. The prime is
  /// 3 modulo 4, so the root is a^((p+1)/4).
  public static func squareRoot(_ a: Word) -> Word {
    let exponent = Word(limbs: [
      0x0000_0000_0000_0000, 0x0000_0000_4000_0000, 0x4000_0000_0000_0000, 0x3fff_ffff_c000_0000,
    ])
    return expMod(a, exponent: exponent, modulus: prime)
  }

  /// The right-hand side of the curve equation at one x coordinate:
  /// x^3 - 3x + b modulo the prime.
  public static func curveRightSide(x: Word) -> Word {
    let x2 = mulMod(x, x, modulus: prime)
    let x3 = mulMod(x2, x, modulus: prime)
    let threeX = addMod(addMod(x, x, modulus: prime), x, modulus: prime)
    return addMod(subMod(x3, threeX, modulus: prime), coefficientB, modulus: prime)
  }

  /// One curve point in affine coordinates. The point at infinity is
  /// represented separately because it has no affine coordinates.
  public enum Point: Equatable, Sendable {
    case infinity
    case affine(x: Word, y: Word)

    /// True when the point satisfies the curve equation. The point at
    /// infinity is on every curve by definition.
    public var isOnCurve: Bool {
      switch self {
      case .infinity: return true
      case .affine(let x, let y):
        return mulMod(y, y, modulus: prime) == curveRightSide(x: x)
      }
    }

    /// The coordinate bytes of the wire form: x then y, each 32
    /// big-endian bytes. The point at infinity has no wire form.
    public var coordinateBytes: (x: [UInt8], y: [UInt8])? {
      switch self {
      case .infinity: return nil
      case .affine(let x, let y): return (x.bigEndianBytes, y.bigEndianBytes)
      }
    }
  }

  /// Point doubling and addition in exact affine arithmetic. Modular
  /// inversion costs one exponentiation per operation; the dragonfly
  /// exchange performs a bounded handful of scalar multiplications per
  /// connection, and the decision-core contract never depends on
  /// operation timing, so the simple exact form is the right one here.
  public static func addPoints(_ p1: Point, _ p2: Point) -> Point {
    switch (p1, p2) {
    case (.infinity, _): return p2
    case (_, .infinity): return p1
    case (.affine(let x1, let y1), .affine(let x2, let y2)):
      if x1 == x2 {
        // Either doubling or the inverse pair. When y1 + y2 == 0 the
        // points are inverses and their sum is the point at infinity.
        if addMod(y1, y2, modulus: prime).isZero { return .infinity }
        // Doubling: slope (3x^2 - 3) / 2y.
        let x2v = mulMod(x1, x1, modulus: prime)
        var numerator = addMod(addMod(x2v, x2v, modulus: prime), x2v, modulus: prime)
        numerator = subMod(numerator, Word(limbs: [3, 0, 0, 0]), modulus: prime)
        let denominator = invertField(addMod(y1, y1, modulus: prime))
        let slope = mulMod(numerator, denominator, modulus: prime)
        return finishAddition(slope: slope, x1: x1, y1: y1, x2: x2)
      }
      let slope = mulMod(
        subMod(y2, y1, modulus: prime),
        invertField(subMod(x2, x1, modulus: prime)),
        modulus: prime)
      return finishAddition(slope: slope, x1: x1, y1: y1, x2: x2)
    }
  }

  private static func finishAddition(slope: Word, x1: Word, y1: Word, x2: Word) -> Point {
    let x3 = subMod(subMod(mulMod(slope, slope, modulus: prime), x1, modulus: prime), x2, modulus: prime)
    let y3 = subMod(
      mulMod(slope, subMod(x1, x3, modulus: prime), modulus: prime), y1, modulus: prime)
    return .affine(x: x3, y: y3)
  }

  /// The additive inverse of a point: (x, p - y).
  public static func negate(_ point: Point) -> Point {
    switch point {
    case .infinity: return .infinity
    case .affine(let x, let y):
      return .affine(x: x, y: y.isZero ? y : subMod(prime, y, modulus: prime))
    }
  }

  /// Scalar multiplication in Jacobian projective coordinates, where the
  /// triplet (X, Y, Z) represents the affine point (X/Z^2, Y/Z^3) and a
  /// zero Z is the point at infinity. Projective doubling and addition
  /// need no modular inversion at all, so the 256-bit ladder costs one
  /// inversion total at the final affine conversion rather than one per
  /// ladder step; the arithmetic itself is the textbook exact form for
  /// curves with a = -3, which P-256 is.
  public static func multiply(_ scalar: Word, _ point: Point) -> Point {
    guard case .affine(let ax, let ay) = point else { return .infinity }
    var rx = Word(), ry = Word(limbs: [1, 0, 0, 0]), rz = Word()  // The identity: Z = 0.
    func double(_ x: Word, _ y: Word, _ z: Word) -> (Word, Word, Word) {
      if z.isZero || y.isZero { return (x, y, z) }
      let yy = mulMod(y, y, modulus: prime)
      let s = {
        // 4 * x * y^2
        let xy2 = mulMod(x, yy, modulus: prime)
        return addMod(addMod(xy2, xy2, modulus: prime), addMod(xy2, xy2, modulus: prime), modulus: prime)
      }()
      let zz = mulMod(z, z, modulus: prime)
      let xPlusZZ = addMod(x, zz, modulus: prime)
      let xMinusZZ = subMod(x, zz, modulus: prime)
      var m = mulMod(xPlusZZ, xMinusZZ, modulus: prime)
      m = addMod(addMod(m, m, modulus: prime), m, modulus: prime)  // 3(x+z^2)(x-z^2) = 3x^2 - 3z^4
      let m2 = mulMod(m, m, modulus: prime)
      let twoS = addMod(s, s, modulus: prime)
      let x3 = subMod(m2, twoS, modulus: prime)
      let yyyy = mulMod(yy, yy, modulus: prime)
      let twoYYYY = addMod(yyyy, yyyy, modulus: prime)
      let fourYYYY = addMod(twoYYYY, twoYYYY, modulus: prime)
      let eightYYYY = addMod(fourYYYY, fourYYYY, modulus: prime)
      let y3 = subMod(mulMod(m, subMod(s, x3, modulus: prime), modulus: prime), eightYYYY, modulus: prime)
      let z3 = mulMod(addMod(y, y, modulus: prime), z, modulus: prime)
      return (x3, y3, z3)
    }
    func add(
      _ x1: Word, _ y1: Word, _ z1: Word, _ x2: Word, _ y2: Word, _ z2: Word
    ) -> (Word, Word, Word) {
      if z1.isZero { return (x2, y2, z2) }
      if z2.isZero { return (x1, y1, z1) }
      let z1z1 = mulMod(z1, z1, modulus: prime)
      let z2z2 = mulMod(z2, z2, modulus: prime)
      let u1 = mulMod(x1, z2z2, modulus: prime)
      let u2 = mulMod(x2, z1z1, modulus: prime)
      let s1 = mulMod(mulMod(y1, z2z2, modulus: prime), z2, modulus: prime)
      let s2 = mulMod(mulMod(y2, z1z1, modulus: prime), z1, modulus: prime)
      if u1 == u2 {
        if s1 != s2 { return (x1, Word(limbs: [1, 0, 0, 0]), Word()) }
        return double(x1, y1, z1)
      }
      let h = subMod(u2, u1, modulus: prime)
      let r = subMod(s2, s1, modulus: prime)
      let hh = mulMod(h, h, modulus: prime)
      let hhh = mulMod(hh, h, modulus: prime)
      let u1hh = mulMod(u1, hh, modulus: prime)
      let rr = mulMod(r, r, modulus: prime)
      let x3 = subMod(subMod(rr, hhh, modulus: prime), addMod(u1hh, u1hh, modulus: prime), modulus: prime)
      let y3 = subMod(
        mulMod(r, subMod(u1hh, x3, modulus: prime), modulus: prime),
        mulMod(s1, hhh, modulus: prime),
        modulus: prime)
      let z3 = mulMod(mulMod(z1, z2, modulus: prime), h, modulus: prime)
      return (x3, y3, z3)
    }
    for bitIndex in stride(from: 255, through: 0, by: -1) {
      (rx, ry, rz) = double(rx, ry, rz)
      if scalar.bit(bitIndex) == 1 {
        (rx, ry, rz) = add(rx, ry, rz, ax, ay, Word(limbs: [1, 0, 0, 0]))
      }
    }
    if rz.isZero { return .infinity }
    let zInverse = invertField(rz)
    let zInverse2 = mulMod(zInverse, zInverse, modulus: prime)
    let affineX = mulMod(rx, zInverse2, modulus: prime)
    let affineY = mulMod(ry, mulMod(zInverse2, zInverse, modulus: prime), modulus: prime)
    return .affine(x: affineX, y: affineY)
  }

  /// Validate peer-supplied affine coordinates as a curve point: both
  /// coordinates must be canonically below the prime and the point must
  /// satisfy the curve equation. This is the exact validation the
  /// dragonfly exchange requires of a peer commit element before any
  /// secret material is derived from it.
  public static func validatePoint(x: Word, y: Word) -> Point? {
    guard x < prime, y < prime else { return nil }
    let point = Point.affine(x: x, y: y)
    return point.isOnCurve ? point : nil
  }
}
