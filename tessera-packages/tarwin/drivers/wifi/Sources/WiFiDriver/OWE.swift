/// The OWE (opportunistic wireless encryption) Diffie-Hellman exchange of
/// RFC 8110 over ECC group 19 (NIST P-256), as one exact decision object.
///
/// OWE is open-system authentication followed by a Diffie-Hellman key
/// exchange inside the association request and response themselves: no
/// password exists, so the pairwise master key is fresh per association
/// and an observer of one association learns nothing about any other.
/// The construction is symmetric, but this driver is always the client:
/// its own public key is the request's `C` and the access point's answer
/// the response's `A`, in that exact order, for both the HKDF salt and
/// the PMKID hash.
///
/// Peer public keys arrive in the RFC 6090 compact representation — the
/// x coordinate alone — and are validated before any secret material is
/// derived: the coordinate must be canonically below the prime and the
/// curve right side must be a quadratic residue, because otherwise no
/// curve point has that x coordinate at all. Either sign of the
/// reconstructed y serves equally, since negating a point never changes
/// the x coordinate of its scalar multiples, and the shared secret is
/// exactly that x coordinate. A peer key failing validation, or one
/// whose scalar product is the point at infinity, is an invalid
/// Diffie-Hellman key; the RFC makes such a key failure of the whole
/// association rather than noise to retry inside it.
public struct WiFiOWE {
  /// The one supported finite cyclic group: 19, the 256-bit random
  /// prime-field ECP group. RFC 8110 makes it the mandatory
  /// interoperability group; the larger groups 20 and 21 are stronger
  /// but different constructions, so an access point refusing group 19
  /// ends this driver's attempt rather than falling back to anything.
  public static let group: UInt16 = 19

  public enum State: Equatable {
    /// No key pair drawn yet.
    case initial
    /// The key share exists and may be (re-)emitted; the peer's answer
    /// has not yet been accepted.
    case keyShareComposed
    /// The peer's key validated and the pairwise master key is evidence.
    case completed
    /// The exchange failed; nothing further is believed.
    case failed
  }

  public private(set) var state: State = .initial

  /// The station's own public key in compact representation: the
  /// 32-byte big-endian x coordinate, exactly as transmitted.
  public private(set) var ownPublicKey: [UInt8]?
  /// The pairwise master key, present only after the peer's key was
  /// accepted and derivation ran. OWE's PMK is fresh per association and
  /// independent of anything either side reuses, which is precisely the
  /// forward secrecy opportunistic encryption exists for.
  public private(set) var pmk: [UInt8]?
  /// The PMKID binding this association's key hierarchy to the exact
  /// exchange: the leftmost 128 bits of SHA-256 over the concatenated
  /// client and access-point public keys, as transmitted.
  public private(set) var pmkid: [UInt8]?

  private var privateKey: WiFiP256.Word?

  public init() {}

  /// Draw one private scalar in the exact range [2, r - 1] by rejection
  /// over 32 bytes of entropy, the same discipline as the dragonfly
  /// exchange's scalar components. An entropy source that never produces
  /// an acceptable value makes the exchange impossible rather than
  /// biased.
  private static func drawPrivateKey(entropy: () -> [UInt8]?) -> WiFiP256.Word? {
    for _ in 0..<100 {
      guard let bytes = entropy(), bytes.count == 32,
        let candidate = WiFiP256.Word(bigEndian: bytes)
      else { return nil }
      if candidate >= WiFiP256.Word(limbs: [2, 0, 0, 0]), candidate < WiFiP256.order {
        return candidate
      }
    }
    return nil
  }

  /// Compose the station's public key share: the compact representation
  /// of private times the generator, 32 big-endian bytes of x coordinate.
  /// The key pair is drawn once per exchange object; retransmission of
  /// one association attempt repeats the identical share, and a new
  /// association begins a new object. Returns nil when entropy cannot
  /// produce a valid scalar — no share at all is the only honest failure.
  public mutating func composeKeyShare(entropy: () -> [UInt8]?) -> [UInt8]? {
    if privateKey == nil {
      guard let scalar = WiFiOWE.drawPrivateKey(entropy: entropy) else { return nil }
      guard case .affine(let x, _) = WiFiP256.multiply(scalar, WiFiP256.generator) else {
        return nil
      }
      privateKey = scalar
      ownPublicKey = x.bigEndianBytes
    }
    guard let share = ownPublicKey else { return nil }
    if state == .initial { state = .keyShareComposed }
    return share
  }

  /// The element-specific bytes of one Diffie-Hellman Parameter element:
  /// the two-octet little-endian group followed by the public key. The
  /// element framing (identifier 255, length, extension identifier 32)
  /// is composition around these bytes.
  public static func dhParameterValue(group: UInt16, publicKey: [UInt8]) -> [UInt8] {
    [UInt8(truncatingIfNeeded: group), UInt8(truncatingIfNeeded: group >> 8)] + publicKey
  }

  /// Parse the element-specific bytes of one Diffie-Hellman Parameter
  /// element: exactly a two-octet little-endian group followed by the
  /// public key octet string, consumed completely. Anything shorter,
  /// empty or truncated is not a key share at all.
  public static func parseDHParameterValue(_ bytes: [UInt8]) -> (group: UInt16, publicKey: [UInt8])? {
    guard bytes.count >= 3 else { return nil }
    let group = UInt16(bytes[0]) | UInt16(bytes[1]) << 8
    return (group: group, publicKey: Array(bytes[2...]))
  }

  /// The outcome of accepting the access point's key share.
  public enum Acceptance: Equatable {
    /// The key validated; the pairwise master key and PMKID exist.
    case completed
    /// The group is not the one supported group, the encoding is not a
    /// canonical compact curve point, or the scalar product is the point
    /// at infinity. Per RFC 8110 an invalid received Diffie-Hellman key
    /// is failure of OWE and a reset of the association state machine,
    /// never noise to retry within the same association.
    case invalidKey
  }

  /// Accept the access point's public key from the association response.
  /// Validation is complete before anything is derived: the group must
  /// be the one offered group, the key must be exactly one compact P-256
  /// coordinate, the coordinate must be canonically below the prime and
  /// its curve right side must be a quadratic residue. The shared secret
  /// is the x coordinate of private times the peer point; derivation is
  /// the RFC's exact construction, with the concatenated client key, AP
  /// key and little-endian group as the HKDF-extract salt and the ASCII
  /// label "OWE Key Generation" as the expand info. z and the extracted
  /// intermediate are functionally irretrievable once the PMK exists:
  /// they live only inside this call's scope.
  public mutating func acceptPeerKey(group: UInt16, publicKey: [UInt8]) -> Acceptance {
    guard state == .keyShareComposed, let privateKey, let ownPublicKey else {
      return .invalidKey
    }
    guard group == WiFiOWE.group, publicKey.count == 32,
      let x = WiFiP256.Word(bigEndian: publicKey), x < WiFiP256.prime,
      WiFiP256.isQuadraticResidue(WiFiP256.curveRightSide(x: x))
    else {
      state = .failed
      return .invalidKey
    }
    // Reconstruct the point from its compact representation. Either root
    // serves: the two candidates are additive inverses, and negating the
    // input point negates the product without changing its x coordinate,
    // which is the whole of the shared secret.
    var y = WiFiP256.squareRoot(WiFiP256.curveRightSide(x: x))
    if y.isOdd { y = WiFiP256.subMod(WiFiP256.prime, y, modulus: WiFiP256.prime) }
    let peerPoint = WiFiP256.Point.affine(x: x, y: y)
    let shared = WiFiP256.multiply(privateKey, peerPoint)
    guard case .affine(let sharedX, _) = shared else {
      state = .failed
      return .invalidKey
    }
    let z = sharedX.bigEndianBytes
    let groupBytes = [UInt8(truncatingIfNeeded: WiFiOWE.group), UInt8(truncatingIfNeeded: WiFiOWE.group >> 8)]
    let salt = ownPublicKey + publicKey + groupBytes
    let pseudoRandomKey = WiFiCrypto.hkdfExtractSHA256(salt: salt, input: z)
    guard
      let derived = WiFiCrypto.hkdfExpandSHA256(
        prk: pseudoRandomKey, info: Array("OWE Key Generation".utf8), bytes: 32)
    else {
      state = .failed
      return .invalidKey
    }
    pmk = derived
    pmkid = Array(WiFiCrypto.sha256(ownPublicKey + publicKey).prefix(16))
    state = .completed
    return .completed
  }
}
