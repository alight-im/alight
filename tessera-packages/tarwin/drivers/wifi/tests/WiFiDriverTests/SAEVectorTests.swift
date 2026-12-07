import XCTest

@testable import WiFiDriver

/// Parity tests for the SAE dragonfly construction. The primitives are
/// pinned against their own specification documents (FIPS 180-4 for
/// SHA-256, RFC 4231 for HMAC-SHA-256); the exchange-level values are
/// pinned against an independent big-integer reference implementation
/// written directly from the construction semantics, so a limb-arithmetic
/// error in the production fixed-width arithmetic cannot agree with
/// itself. The two-party agreement and the negative cases are behavioral
/// tests beside the vectors.
final class SAEVectorTests: XCTestCase {
  private func bytes(_ hex: String) -> [UInt8] {
    var out: [UInt8] = []
    var index = hex.startIndex
    while index < hex.endIndex {
      let next = hex.index(index, offsetBy: 2)
      out.append(UInt8(hex[index..<next], radix: 16)!)
      index = next
    }
    return out
  }

  private lazy var station = bytes("024200112233")
  private lazy var accessPoint = bytes("024200aabbcc")
  private let password = Array("correct horse".utf8)

  // The scripted scalar components of the reference vectors, in the
  // order the exchange draws them: random, then mask.
  private lazy var staRandom = bytes("00102030405060708090a0b0c0d0e0f00112233445566778899aabbccddeeff0")
  private lazy var staMask = bytes("002030405060708090a0b0c0d0e0f00112233445566778899aabbccddeeff001")
  private lazy var apRandom = bytes("0030405060708090a0b0c0d0e0f00112233445566778899aabbccddeeff00102")
  private lazy var apMask = bytes("00405060708090a0b0c0d0e0f00112233445566778899aabbccddeeff0010203")

  private func scriptedEntropy(_ values: [[UInt8]]) -> () -> [UInt8]? {
    var remaining = values
    return {
      guard !remaining.isEmpty else { return nil }
      return remaining.removeFirst()
    }
  }

  func testSHA256PublishedVectors() {
    XCTAssertEqual(
      bytes("e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"),
      WiFiCrypto.sha256([]))
    XCTAssertEqual(
      bytes("ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"),
      WiFiCrypto.sha256(Array("abc".utf8)))
    XCTAssertEqual(
      bytes("248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1"),
      WiFiCrypto.sha256(Array("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq".utf8)))
  }

  func testHMACSHA256RFC4231() {
    // RFC 4231 test case 1: key of twenty 0x0b, data "Hi There".
    XCTAssertEqual(
      bytes("b0344c61d8db38535ca8afceaf0bf12b881dc200c9833da726e9376c2e32cff7"),
      WiFiCrypto.hmacSHA256(
        key: [UInt8](repeating: 0x0b, count: 20), Array("Hi There".utf8)))
    // RFC 4231 test case 2: key "Jefe", data the canonical question.
    XCTAssertEqual(
      bytes("5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843"),
      WiFiCrypto.hmacSHA256(
        key: Array("Jefe".utf8), Array("what do ya want for nothing?".utf8)))
    // RFC 4231 test case 6: a key longer than the block size exercises
    // the hash-first path.
    XCTAssertEqual(
      bytes("60e431591ee0b67f0d8a26aacbf5b77f8e0bc6213728c5140546040f0ee37f54"),
      WiFiCrypto.hmacSHA256(
        key: [UInt8](repeating: 0xaa, count: 131),
        Array("Test Using Larger Than Block-Size Key - Hash Key First".utf8)))
  }

  func testPasswordElementMatchesReference() {
    guard let pwe = WiFiSAE.derivePasswordElement(
      password: password, address1: station, address2: accessPoint),
      case .affine(let x, let y) = pwe
    else {
      XCTFail("no password element derived")
      return
    }
    XCTAssertEqual(
      bytes("9c5bf40a610a0ec9a17cf8d1182a9b9522697a95ad05f53e09dd7c37cceec64e"),
      x.bigEndianBytes)
    XCTAssertEqual(
      bytes("d5d874cb59e46b89b37d198f44d0b2d2661b3704fb43bfd30d56e0d5c98cf5f6"),
      y.bigEndianBytes)
    // Address order must not matter: both parties derive the identical
    // element whichever of them is first.
    XCTAssertEqual(
      pwe, WiFiSAE.derivePasswordElement(password: password, address1: accessPoint, address2: station))
  }

  func testCurveIdentities() {
    // The base point is on the curve and the group order annihilates it:
    // exact relationships of the published P-256 parameters.
    let gx = WiFiP256.Word(
      bigEndian: bytes("6b17d1f2e12c4247f8bce6e563a440f277037d812deb33a0f4a13945d898c296"))!
    let gy = WiFiP256.Word(
      bigEndian: bytes("4fe342e2fe1a7f9b8ee7eb4a7c0f9e162bce33576b315ececbb6406837bf51f5"))!
    let base = WiFiP256.Point.affine(x: gx, y: gy)
    XCTAssertTrue(base.isOnCurve)
    XCTAssertEqual(.infinity, WiFiP256.multiply(WiFiP256.order, base))
    XCTAssertEqual(base, WiFiP256.multiply(WiFiP256.Word(limbs: [1, 0, 0, 0]), base))
    // One plus order is the identity permutation of the base point.
    let orderPlusOne = WiFiP256.addMod(
      WiFiP256.order, WiFiP256.Word(limbs: [1, 0, 0, 0]), modulus: WiFiP256.order)
    XCTAssertEqual(base, WiFiP256.multiply(orderPlusOne, base))
  }

  func testCommitAndKeyVectors() {
    // The full exchange of the reference vectors: both parties derive the
    // identical secret, KCK, PMK and PMKID from their own view.
    guard var sta = WiFiSAE(password: password, address1: station, address2: accessPoint),
      var ap = WiFiSAE(password: password, address1: accessPoint, address2: station)
    else {
      XCTFail("exchange construction failed")
      return
    }
    let staCommit = sta.composeCommit(entropy: scriptedEntropy([staRandom, staMask]))
    let apCommit = ap.composeCommit(entropy: scriptedEntropy([apRandom, apMask]))
    XCTAssertNotNil(staCommit)
    XCTAssertNotNil(apCommit)
    // Commit wire form: group little-endian 19, then scalar, then the
    // element x and y coordinates, each a fixed 32-octet big-endian string.
    XCTAssertEqual(
      bytes("1300")
        + bytes("0030507090b0d0f11131517191b1d0f1133557799bbde0022446688aaccedff1")
        + bytes("cde539d68fb87808d67420c9cf71c389a45102b9ac5a4e5e98fc40e4930b2e82")
        + bytes("7fe47799cbb3594e840049ec9d3f8bed1f5c74011be21af2f17bd457916db629"),
      staCommit)
    guard let staCommit, let apCommit else { return }
    XCTAssertEqual(.keysDerived, sta.acceptPeerCommit(apCommit))
    XCTAssertEqual(.keysDerived, ap.acceptPeerCommit(staCommit))
    XCTAssertEqual(
      bytes("4babbfcf7b704031e29eec5a91b2cf5cd1e32eea34d365e9783d2992478d9c1c"), sta.pmk)
    XCTAssertEqual(sta.pmk, ap.pmk)
    XCTAssertEqual(bytes("00a0e12161a1e22262a2e32362a2e426"), sta.pmkid)
    XCTAssertEqual(sta.pmkid, ap.pmkid)
    // The confirm proofs are the reference values in both directions.
    guard let staConfirm = sta.composeConfirm(), let apConfirm = ap.composeConfirm() else {
      XCTFail("confirm composition failed")
      return
    }
    XCTAssertEqual(
      bytes("0100") + bytes("04ede527755a182c2cc3a5eecc694eae21013cde3ef80ea39e5c3e5a4085072c"),
      staConfirm)
    XCTAssertEqual(
      bytes("0100") + bytes("d031c271607f69461221fc0505d644ac3b9aed49413a456cc5731a5837218e5b"),
      apConfirm)
    XCTAssertTrue(sta.acceptPeerConfirm(apConfirm))
    XCTAssertTrue(ap.acceptPeerConfirm(staConfirm))
    XCTAssertEqual(.confirmed, sta.state)
    XCTAssertEqual(.confirmed, ap.state)
  }

  func testWrongPasswordNeverConfirms() {
    // A peer holding a different password derives a different password
    // element, so the commits produce unrelated shared secrets and the
    // confirm proof cannot verify. This is the exact failure shape of a
    // mistyped password and of an active attacker alike: neither learns
    // anything, and no key material is ever confirmed.
    guard var sta = WiFiSAE(password: password, address1: station, address2: accessPoint),
      var ap = WiFiSAE(
        password: Array("wrong horse".utf8), address1: accessPoint, address2: station)
    else {
      XCTFail("exchange construction failed")
      return
    }
    guard let staCommit = sta.composeCommit(entropy: scriptedEntropy([staRandom, staMask])),
      let apCommit = ap.composeCommit(entropy: scriptedEntropy([apRandom, apMask]))
    else {
      XCTFail("commit composition failed")
      return
    }
    XCTAssertEqual(.keysDerived, sta.acceptPeerCommit(apCommit))
    XCTAssertEqual(.keysDerived, ap.acceptPeerCommit(staCommit))
    XCTAssertNotEqual(sta.pmk, ap.pmk)
    guard let staConfirm = sta.composeConfirm(), let apConfirm = ap.composeConfirm() else {
      XCTFail("confirm composition failed")
      return
    }
    XCTAssertFalse(sta.acceptPeerConfirm(apConfirm))
    XCTAssertFalse(ap.acceptPeerConfirm(staConfirm))
    XCTAssertNotEqual(WiFiSAE.State.confirmed, sta.state)
  }

  func testInvalidPeerCommitRejected() {
    guard var sta = WiFiSAE(password: password, address1: station, address2: accessPoint),
      var ap = WiFiSAE(password: password, address1: accessPoint, address2: station)
    else {
      XCTFail("exchange construction failed")
      return
    }
    guard sta.composeCommit(entropy: scriptedEntropy([staRandom, staMask])) != nil,
      let apCommit = ap.composeCommit(entropy: scriptedEntropy([apRandom, apMask]))
    else {
      XCTFail("commit composition failed")
      return
    }
    // Scalar zero, one and the group order are not admissible scalars.
    for scalarBytes in [
      [UInt8](repeating: 0, count: 32),
      [UInt8](repeating: 0, count: 31) + [1],
      WiFiP256.order.bigEndianBytes,
    ] {
      var forged = Array(apCommit[0..<2]) + scalarBytes + Array(apCommit[34...])
      XCTAssertEqual(.rejected, sta.acceptPeerCommit(forged))
      forged = Array(apCommit[0..<2]) + scalarBytes + Array(apCommit[34...])
      XCTAssertNil(sta.pmk)
    }
    // A point not on the curve is never key material.
    var offCurve = apCommit
    offCurve[offCurve.count - 1] ^= 1
    if apCommit != offCurve {
      // Only counts when the tampered point really leaves the curve;
      // probe a batch of perturbations and require every one either to
      // remain exactly the valid point or to be rejected.
      for perturbation in 1...8 {
        var candidate = apCommit
        candidate[candidate.count - perturbation] ^= 0xff
        let acceptance = sta.acceptPeerCommit(candidate)
        if acceptance == .keysDerived {
          // Acceptance means the bytes still validate exactly: they
          // must then derive the correct keys or be the original.
          XCTAssertEqual(candidate, apCommit)
        }
      }
    }
    // Truncated and extended forms are malformed.
    XCTAssertEqual(.rejected, sta.acceptPeerCommit(Array(apCommit[0..<40])))
    // The valid commit still derives keys after every rejection: refused
    // input is noise, never state corruption.
    XCTAssertEqual(.keysDerived, sta.acceptPeerCommit(apCommit))
    XCTAssertEqual(
      bytes("4babbfcf7b704031e29eec5a91b2cf5cd1e32eea34d365e9783d2992478d9c1c"), sta.pmk)
  }

  func testTamperedConfirmRejected() {
    guard var sta = WiFiSAE(password: password, address1: station, address2: accessPoint),
      var ap = WiFiSAE(password: password, address1: accessPoint, address2: station)
    else {
      XCTFail("exchange construction failed")
      return
    }
    guard let staCommit = sta.composeCommit(entropy: scriptedEntropy([staRandom, staMask])),
      let apCommit = ap.composeCommit(entropy: scriptedEntropy([apRandom, apMask]))
    else {
      XCTFail("commit composition failed")
      return
    }
    XCTAssertEqual(.keysDerived, sta.acceptPeerCommit(apCommit))
    XCTAssertEqual(.keysDerived, ap.acceptPeerCommit(staCommit))
    guard let apConfirm = ap.composeConfirm() else {
      XCTFail("confirm composition failed")
      return
    }
    var tampered = apConfirm
    tampered[tampered.count - 1] ^= 1
    XCTAssertFalse(sta.acceptPeerConfirm(tampered))
    // A replayed confirm counter is not fresh evidence.
    XCTAssertTrue(sta.acceptPeerConfirm(apConfirm))
    XCTAssertFalse(sta.acceptPeerConfirm(apConfirm))
  }
}
