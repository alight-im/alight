/// The hash-to-element password element derivation of 802.11 for the SAE
/// exchange over ECC group 19 (NIST P-256), replacing hunting-and-pecking
/// wherever the network or the band requires it.
///
/// Hash-to-element exists because hunting-and-pecking leaks: the number
/// of loop iterations before a valid password element is found depends on
/// the password, and an observer measuring the exchange's timing learns
/// offline-dictionary evidence. H2E instead maps the password onto the
/// curve in one pass with no secret-dependent control flow at all: the
/// password is seeded under the network's SSID, expanded into two wide
/// field candidates, and each candidate is mapped by the simplified
/// Shallue–van de Woestijne construction, whose output is provably a
/// curve point for every input. The two images are added so that neither
/// alone is the password element, which keeps the construction a
/// random-oracle encode rather than a reversible map.
///
/// The construction here is the exact 802.11 form for group 19 — the
/// HKDF labels, the 48-octet candidate width, the Z = -10 SSWU parameter
/// and the sign-selection discipline — not the generic RFC 9380 suite
/// composition it historically descends from. It is parity-tested
/// against an independent implementation written from the construction
/// semantics.
public enum WiFiSAEHashToElement {
  /// The SSWU curve parameter for group 19: Z = -10, represented as the
  /// field element p - 10. Each curve has exactly one valid parameter;
  /// a different Z is a different, non-interoperable map.
  private static var zParam: WiFiP256.Word {
    WiFiP256.subMod(WiFiP256.prime, WiFiP256.Word(limbs: [10, 0, 0, 0]), modulus: WiFiP256.prime)
  }

  /// The curve coefficient a = -3 as a field element.
  private static var coefficientA: WiFiP256.Word {
    WiFiP256.subMod(WiFiP256.prime, WiFiP256.Word(limbs: [3, 0, 0, 0]), modulus: WiFiP256.prime)
  }

  /// Reduce one 48-octet big-endian candidate string modulo the field
  /// prime. The 802.11 expansion width is 48 bytes — the prime length
  /// plus half again — so the reduction is exact bitwise long division
  /// over six limbs rather than a truncation: the map's input is the
  /// residue of the whole string, not its low bytes.
  static func reduceCandidate(_ bytes: [UInt8]) -> WiFiP256.Word? {
    guard bytes.count == 48 else { return nil }
    var wide = [UInt64](repeating: 0, count: 8)
    for limb in 0..<6 {
      var value: UInt64 = 0
      for octet in 0..<8 {
        value = value << 8 | UInt64(bytes[limb * 8 + octet])
      }
      // Input is big-endian: the first limb read is the most
      // significant, and the wide form is little-endian in limbs.
      wide[5 - limb] = value
    }
    return WiFiP256.reduce(wide, modulus: WiFiP256.prime)
  }

  /// The simplified Shallue–van de Woestijne map of one field element
  /// onto the curve, parameterized at Z = -10 for group 19. The
  /// construction's algebra: with m = Z²u⁴ + Zu² and t the inverse of m
  /// (zero when m is zero), x1 is b/(Za) when m is zero and
  /// (-b/a)(1 + t) otherwise; the candidate points are (x1, gx1) and
  /// (x2, gx2) with x2 = Zu²x1, exactly one of which always yields a
  /// curve point. The y coordinate's sign is chosen so its least
  /// significant bit matches that of u, the specification's exact
  /// tie-break that makes the map a function rather than a relation.
  static func simplifiedSWU(_ u: WiFiP256.Word) -> WiFiP256.Point {
    let p = WiFiP256.prime
    let z = zParam
    let a = coefficientA
    let b = WiFiP256.coefficientB
    let u2 = WiFiP256.mulMod(u, u, modulus: p)
    let zu2 = WiFiP256.mulMod(z, u2, modulus: p)
    let zu2Squared = WiFiP256.mulMod(zu2, zu2, modulus: p)
    let m = WiFiP256.addMod(zu2, zu2Squared, modulus: p)
    // t = m^(p-2): the inverse of m, except that zero inverts to zero,
    // which is exactly the behavior the m = 0 branch selection needs.
    let t = WiFiP256.invertField(m)
    // x1a = b / (z·a) is constant for the curve but computed fresh:
    // the construction does not cache cross-call state, and the cost is
    // two inversions against one scalar multiplication's hundreds.
    let zaInverse = WiFiP256.invertField(WiFiP256.mulMod(z, a, modulus: p))
    let x1a = WiFiP256.mulMod(b, zaInverse, modulus: p)
    let negativeBOverA = WiFiP256.mulMod(
      WiFiP256.subMod(p, b, modulus: p), WiFiP256.invertField(a), modulus: p)
    let onePlusT = WiFiP256.addMod(WiFiP256.Word(limbs: [1, 0, 0, 0]), t, modulus: p)
    let x1b = WiFiP256.mulMod(negativeBOverA, onePlusT, modulus: p)
    let x1 = m.isZero ? x1a : x1b
    func curveValue(_ x: WiFiP256.Word) -> WiFiP256.Word {
      let x2v = WiFiP256.mulMod(x, x, modulus: p)
      let x3 = WiFiP256.mulMod(x2v, x, modulus: p)
      let ax = WiFiP256.mulMod(a, x, modulus: p)
      return WiFiP256.addMod(WiFiP256.addMod(x3, ax, modulus: p), b, modulus: p)
    }
    let gx1 = curveValue(x1)
    let x2 = WiFiP256.mulMod(zu2, x1, modulus: p)
    let gx2 = curveValue(x2)
    let firstIsResidue = WiFiP256.isQuadraticResidue(gx1)
    let x = firstIsResidue ? x1 : x2
    let v = firstIsResidue ? gx1 : gx2
    var y = WiFiP256.squareRoot(v)
    if y.isOdd != u.isOdd {
      y = WiFiP256.subMod(p, y, modulus: p)
    }
    return .affine(x: x, y: y)
  }

  /// Derive the password element for one password and one network SSID
  /// by hash-to-element. Unlike hunting-and-pecking the addresses play
  /// no role: the seed is HKDF-extract keyed by the SSID over the
  /// password, so both parties derive identically regardless of role,
  /// and a network's element never transfers to a different network
  /// name, which is the construction's defence against cross-network
  /// element reuse. The two wide candidates expand under the exact
  /// labels "SAE Hash to Element u1 P1" and "SAE Hash to Element u2 P2"
  /// at 48 octets each, reduce modulo the prime, map through SSWU and
  /// add. The sum of two independent map images is never the point at
  /// infinity in practice, but infinity is failure rather than a false
  /// element because it would prove nothing.
  public static func derivePasswordElement(password: [UInt8], ssid: [UInt8]) -> WiFiP256.Point? {
    guard !password.isEmpty, (1...32).contains(ssid.count) else { return nil }
    let seed = WiFiCrypto.hkdfExtractSHA256(salt: ssid, input: password)
    guard
      let firstWide = WiFiCrypto.hkdfExpandSHA256(
        prk: seed, info: Array("SAE Hash to Element u1 P1".utf8), bytes: 48),
      let secondWide = WiFiCrypto.hkdfExpandSHA256(
        prk: seed, info: Array("SAE Hash to Element u2 P2".utf8), bytes: 48),
      let u1 = reduceCandidate(firstWide),
      let u2 = reduceCandidate(secondWide)
    else { return nil }
    let sum = WiFiP256.addPoints(simplifiedSWU(u1), simplifiedSWU(u2))
    guard case .affine = sum else { return nil }
    return sum
  }
}
