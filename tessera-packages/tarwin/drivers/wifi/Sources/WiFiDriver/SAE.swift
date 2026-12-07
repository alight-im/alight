/// The SAE (simultaneous authentication of equals) dragonfly exchange of
/// 802.11 WPA3 personal, over ECC group 19 (NIST P-256), as one exact
/// decision object.
///
/// The exchange is symmetric: the same construction serves the station
/// and, in the tests, the scripted access point. Everything the party
/// believes arrives through its exact wire form; everything it emits is
/// byte-exact. A peer commit whose scalar is not strictly inside
/// (1, r) or whose element is not a canonically-encoded curve point is
/// rejected before any secret material exists, a wrong-password or
/// tampered exchange fails exactly at confirm verification, and no
/// failure path installs key material.
///
/// The hunting-and-pecking loop is the output-exact form: it stops at
/// the first counter yielding a password element, which is bit-identical
/// to the specification's side-channel-hardened minimum-iteration loop
/// because that loop keeps the first hit as well. Constant-shape
/// execution against RF adversaries timing the loop is a hardware
/// binding concern of the same class as the driver's scalar AES; the
/// decision contract is what this object pins.
public struct WiFiSAE {
  /// The one supported finite cyclic group: 19, the 256-bit random
  /// prime-field ECP group. Brainpool and characteristic-two groups are
  /// not interchangeable with it and FFC groups are a different
  /// construction, so group negotiation beyond 19 is refusal, not
  /// fallback.
  public static let group: UInt16 = 19

  /// The password-element derivation the exchange used. The wire never
  /// carries it — each side derives by its own evidence and the exchange
  /// simply fails when they disagree — but the machine's scan evidence
  /// chooses it exactly and the tests pin that choice.
  public enum PWEDerivation: Equatable {
    /// Hunting-and-pecking over the concatenated sorted addresses.
    case huntingAndPecking
    /// Hash-to-element over the network SSID.
    case hashToElement
  }

  /// Which derivation produced this exchange's password element.
  public let derivation: PWEDerivation

  public enum State: Equatable {
    /// No commit composed yet.
    case initial
    /// Own commit composed and sent; the peer's commit has not yet been
    /// accepted.
    case commitSent
    /// Both commits accepted; key material exists and the confirm
    /// exchange is in progress.
    case keysDerived
    /// The peer's confirm verified: the exchange is complete and the
    /// pairwise master key is evidence.
    case confirmed
    /// The exchange failed; nothing further is believed.
    case failed
  }

  public private(set) var state: State = .initial

  /// The pairwise master key, present only once key derivation has run.
  /// SAE's PMK is fresh per exchange and independent of the passphrase
  /// alone, which is exactly the offline-dictionary resistance WPA3
  /// exists for.
  public private(set) var pmk: [UInt8]?
  /// The PMKID the association request must carry so the access point
  /// can bind the association to this exchange: the low sixteen octets
  /// of the scalar-sum encoding, per the specification's exact note.
  public private(set) var pmkid: [UInt8]?

  /// The password element of the hunting-and-pecking loop.
  private let passwordElement: WiFiP256.Point
  private var random: WiFiP256.Word?
  private var ownScalar: WiFiP256.Word?
  private var ownElement: WiFiP256.Point?
  private var peerScalar: WiFiP256.Word?
  private var peerElement: WiFiP256.Point?
  private var keyConfirmationKey: [UInt8]?
  /// The anti-clogging token the peer's commit carried, when it did.
  /// Echoed exactly once in the re-sent commit; a peer that never stops
  /// demanding tokens fails at the MLME's authentication deadline.
  private var echoedToken: [UInt8]?
  /// The station's own send-confirm counter. The first confirm emitted
  /// carries one, as the specification numbers the exchange.
  private var sendConfirm: UInt16 = 0
  /// The peer's greatest accepted send-confirm, for replay discipline.
  private var peerSendConfirm: UInt16 = 0

  /// Derive the password element for one password and one pair of
  /// participant addresses. Addresses enter sorted byte-wise: the larger
  /// first, so both parties compute the identical element regardless of
  /// which one is the access point.
  public init?(password: [UInt8], address1: [UInt8], address2: [UInt8]) {
    guard !password.isEmpty, address1.count == 6, address2.count == 6,
      address1 != address2
    else { return nil }
    guard let element = WiFiSAE.derivePasswordElement(
      password: password, address1: address1, address2: address2)
    else { return nil }
    passwordElement = element
    derivation = .huntingAndPecking
  }

  /// Derive the password element by hash-to-element for one password
  /// and one network SSID. H2E exists because hunting-and-pecking's
  /// iteration count is password-dependent timing evidence; here the
  /// element is a single-pass map with no secret-dependent control
  /// flow. The network name enters the derivation rather than the
  /// addresses: both parties compute identically regardless of role,
  /// and the element never transfers across network names. The exchange
  /// above the element is byte-identical either way — commit, confirm
  /// and key derivation do not know how the element was found — so the
  /// derivation choice is exactly this initializer.
  public init?(h2ePassword: [UInt8], ssid: [UInt8]) {
    guard !h2ePassword.isEmpty,
      let element = WiFiSAEHashToElement.derivePasswordElement(
        password: h2ePassword, ssid: ssid)
    else { return nil }
    passwordElement = element
    derivation = .hashToElement
  }

  /// The hunting-and-pecking derivation. For counters beginning at one,
  /// the seed is HMAC-SHA-256 keyed by the concatenated sorted addresses
  /// over the password and counter; the candidate x is the 802.11 KDF of
  /// the seed under the exact label over the prime encoding; the
  /// candidate is the element's x coordinate when it is below the prime
  /// and its curve right side is a quadratic residue, with the y
  /// coordinate chosen by the oddness of the seed's final octet.
  public static func derivePasswordElement(
    password: [UInt8], address1: [UInt8], address2: [UInt8]
  ) -> WiFiP256.Point? {
    let sorted = lexicographicallyLess(address1, address2)
      ? (max2: address2, min2: address1) : (max2: address1, min2: address2)
    let seedKey = sorted.max2 + sorted.min2
    let primeBytes = WiFiP256.prime.bigEndianBytes
    for counter in 1...200 {
      let seed = WiFiCrypto.hmacSHA256(key: seedKey, password + [UInt8(counter)])
      guard
        let candidateBytes = WiFiCrypto.kdfSHA256(
          key: seed, label: Array("SAE Hunting and Pecking".utf8), data: primeBytes, bits: 256)
      else { return nil }
      guard let x = WiFiP256.Word(bigEndian: candidateBytes) else { return nil }
      guard x < WiFiP256.prime else { continue }
      let rightSide = WiFiP256.curveRightSide(x: x)
      guard WiFiP256.isQuadraticResidue(rightSide) else { continue }
      var y = WiFiP256.squareRoot(rightSide)
      let seedOdd = seed[seed.count - 1] & 1 == 1
      if y.isOdd != seedOdd {
        y = WiFiP256.subMod(WiFiP256.prime, y, modulus: WiFiP256.prime)
      }
      return .affine(x: x, y: y)
    }
    return nil
  }

  private static func lexicographicallyLess(_ a: [UInt8], _ b: [UInt8]) -> Bool {
    for i in 0..<min(a.count, b.count) {
      if a[i] != b[i] { return a[i] < b[i] }
    }
    return a.count < b.count
  }

  /// Draw one scalar component in the exact range [2, r - 1] by
  /// rejection over 32 bytes of entropy. The group order is close enough
  /// to 2^256 that rejection is rare; an entropy source that never
  /// produces an acceptable value makes the exchange impossible rather
  /// than biased.
  private static func drawScalarComponent(entropy: () -> [UInt8]?) -> WiFiP256.Word? {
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

  /// Compose the station's commit payload: little-endian group number,
  /// the echoed anti-clogging token when one is owed, then scalar and
  /// element coordinates as fixed big-endian 32-octet strings, x before
  /// y. The commit-scalar is (rand + mask) modulo the group order, the
  /// element the additive inverse of mask times the password element,
  /// so the peer can strip the mask without ever learning it. Returns
  /// nil when entropy cannot produce valid scalar components; no commit
  /// at all is the only honest failure.
  public mutating func composeCommit(entropy: () -> [UInt8]?) -> [UInt8]? {
    if ownScalar == nil {
      guard let random = WiFiSAE.drawScalarComponent(entropy: entropy),
        let mask = WiFiSAE.drawScalarComponent(entropy: entropy)
      else { return nil }
      let scalar = WiFiP256.addMod(random, mask, modulus: WiFiP256.order)
      guard !scalar.isZero, !scalar.isOne else { return nil }
      let element = WiFiP256.negate(WiFiP256.multiply(mask, passwordElement))
      guard case .affine = element else { return nil }
      self.random = random
      ownScalar = scalar
      ownElement = element
    }
    guard let scalar = ownScalar, let element = ownElement,
      let coordinates = element.coordinateBytes
    else { return nil }
    var out: [UInt8] = [
      UInt8(truncatingIfNeeded: WiFiSAE.group), UInt8(truncatingIfNeeded: WiFiSAE.group >> 8),
    ]
    if let token = echoedToken { out.append(contentsOf: token) }
    out.append(contentsOf: scalar.bigEndianBytes)
    out.append(contentsOf: coordinates.x)
    out.append(contentsOf: coordinates.y)
    if state == .initial { state = .commitSent }
    return out
  }

  /// The outcome of accepting one peer commit payload.
  public enum CommitAcceptance: Equatable {
    /// The commit validated; key derivation ran and the confirm exchange
    /// may begin.
    case keysDerived
    /// The commit carried an anti-clogging token the station has not yet
    /// echoed; the payload is the token to echo in a re-sent commit. The
    /// peer's scalar and element in such a message are not believed.
    case echoToken([UInt8])
    /// The payload was malformed or failed validation. The caller's
    /// deadline decides what a refused or absent commit means; one bad
    /// commit is never cryptographic evidence by itself.
    case rejected
  }

  /// Accept the peer's commit payload. Validation is exact and complete
  /// before anything is believed: the group must be the one supported
  /// group, scalar and element must be present at their exact lengths
  /// (modulo the optional anti-clogging token), the scalar must satisfy
  /// 1 < scalar < r, and the element's coordinates must be canonical and
  /// on the curve. Only then does key derivation run: the shared secret
  /// is rand times (peer-scalar times the password element plus the peer
  /// element), the point at infinity is rejection, and KCK, PMK and
  /// PMKID derive from the secret's x coordinate exactly as the
  /// specification states.
  public mutating func acceptPeerCommit(_ payload: [UInt8]) -> CommitAcceptance {
    guard state == .commitSent || state == .keysDerived, let random = random,
      let scalar = ownScalar, ownElement != nil
    else { return .rejected }
    // Layout: group(2) [token] scalar(32) element-x(32) element-y(32).
    let fixed = 2 + 32 + 64
    guard payload.count >= fixed else { return .rejected }
    let group = UInt16(payload[0]) | UInt16(payload[1]) << 8
    guard group == WiFiSAE.group else { return .rejected }
    let trailing = payload.count - fixed
    var scalarStart = 2
    if trailing >= 32 {
      // Extra bytes beyond the fixed form at the specification's token
      // length or longer are an anti-clogging token to echo, never
      // evidence about the exchange itself. Tokens shorter than one
      // hash length cannot be the anti-clogging mechanism and make the
      // whole payload malformed.
      if echoedToken == nil {
        echoedToken = Array(payload[2..<2 + trailing])
        return .echoToken(echoedToken!)
      }
      scalarStart = 2 + trailing
    } else if trailing != 0 {
      return .rejected
    }
    guard let peerScalar = WiFiP256.Word(bigEndian: Array(payload[scalarStart..<scalarStart + 32])),
      let x = WiFiP256.Word(bigEndian: Array(payload[scalarStart + 32..<scalarStart + 64])),
      let y = WiFiP256.Word(bigEndian: Array(payload[scalarStart + 64..<scalarStart + 96]))
    else { return .rejected }
    // 1 < scalar < r, exactly: zero, one and the order itself are not
    // scalars the construction admits.
    guard !peerScalar.isZero, !peerScalar.isOne, peerScalar < WiFiP256.order else {
      return .rejected
    }
    guard let peerElement = WiFiP256.validatePoint(x: x, y: y) else { return .rejected }
    // K = scalar-op(rand, elem-op(scalar-op(peer-scalar, PWE),
    //                              peer-commit-element)). The point at
    // infinity is rejection because it proves nothing secret.
    let inner = WiFiP256.addPoints(WiFiP256.multiply(peerScalar, passwordElement), peerElement)
    let shared = WiFiP256.multiply(random, inner)
    guard case .affine(let sharedX, _) = shared else { return .rejected }
    self.peerScalar = peerScalar
    self.peerElement = peerElement
    let k = sharedX.bigEndianBytes
    let keySeed = WiFiCrypto.hkdfExtractSHA256(salt: [UInt8](repeating: 0, count: 32), input: k)
    let scalarSum = WiFiP256.addMod(scalar, peerScalar, modulus: WiFiP256.order).bigEndianBytes
    guard
      let keys = WiFiCrypto.kdfSHA256(
        key: keySeed, label: Array("SAE KCK and PMK".utf8), data: scalarSum, bits: 512)
    else { return .rejected }
    keyConfirmationKey = Array(keys[0..<32])
    pmk = Array(keys[32..<64])
    pmkid = Array(scalarSum[0..<16])
    state = .keysDerived
    return .keysDerived
  }

  /// The confirm proof of one party over the exact exchange evidence:
  /// HMAC-SHA-256 keyed by the key confirmation key over the
  /// little-endian send-confirm counter followed by scalar and element
  /// coordinate strings in the stated order. `first` is the confirming
  /// party's own evidence, `second` the peer's.
  static func confirmProof(
    kck: [UInt8], sendConfirm: UInt16,
    scalar1: WiFiP256.Word, element1: WiFiP256.Point,
    scalar2: WiFiP256.Word, element2: WiFiP256.Point
  ) -> [UInt8]? {
    guard let coordinates1 = element1.coordinateBytes,
      let coordinates2 = element2.coordinateBytes
    else { return nil }
    var input = [UInt8(truncatingIfNeeded: sendConfirm), UInt8(truncatingIfNeeded: sendConfirm >> 8)]
    input.append(contentsOf: scalar1.bigEndianBytes)
    input.append(contentsOf: coordinates1.x)
    input.append(contentsOf: coordinates1.y)
    input.append(contentsOf: scalar2.bigEndianBytes)
    input.append(contentsOf: coordinates2.x)
    input.append(contentsOf: coordinates2.y)
    return WiFiCrypto.hmacSHA256(key: kck, input)
  }

  /// Compose the confirm payload: the little-endian send-confirm counter
  /// followed by the proof. The counter begins at one and increments per
  /// emitted confirm, exactly as the exchange numbers it.
  public mutating func composeConfirm() -> [UInt8]? {
    guard (state == .keysDerived || state == .confirmed), let kck = keyConfirmationKey,
      let scalar = ownScalar, let element = ownElement,
      let peerScalar, let peerElement, sendConfirm < 0xfffe
    else { return nil }
    sendConfirm &+= 1
    guard
      let proof = WiFiSAE.confirmProof(
        kck: kck, sendConfirm: sendConfirm,
        scalar1: scalar, element1: element, scalar2: peerScalar, element2: peerElement)
    else { return nil }
    return [UInt8(truncatingIfNeeded: sendConfirm), UInt8(truncatingIfNeeded: sendConfirm >> 8)]
      + proof
  }

  /// Verify one peer confirm payload. The verifier mirrors the proof
  /// with the roles exchanged and the peer's own send-confirm value, so
  /// a wrong password, a tampered commit or a replayed confirm from
  /// another exchange all fail the same way: nothing is believed and the
  /// MLME's deadline is the failure boundary. A verified confirm moves
  /// the machine to `confirmed`, after which the pairwise master key is
  /// the association's evidence.
  public mutating func acceptPeerConfirm(_ payload: [UInt8]) -> Bool {
    guard state == .keysDerived, payload.count == 34, let kck = keyConfirmationKey,
      let scalar = ownScalar, let element = ownElement,
      let peerScalar, let peerElement
    else { return false }
    let counter = UInt16(payload[0]) | UInt16(payload[1]) << 8
    guard counter > peerSendConfirm else { return false }
    guard
      let verifier = WiFiSAE.confirmProof(
        kck: kck, sendConfirm: counter,
        scalar1: peerScalar, element1: peerElement, scalar2: scalar, element2: element)
    else { return false }
    guard verifier == Array(payload[2..<34]) else { return false }
    peerSendConfirm = counter
    state = .confirmed
    return true
  }
}
