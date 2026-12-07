import XCTest

@testable import WiFiDriver

/// Parity and behavioral tests of the RFC 8110 OWE exchange object.
///
/// The parity vectors are independent: the reference point arithmetic,
/// the RFC 5869 HKDF chain and the C|A|group salt ordering were computed
/// by a from-scratch implementation of the construction semantics (a
/// Python arbitrary-precision affine arithmetic script keyed by nothing
/// in this package), so an ordering, encoding or derivation error here
/// cannot agree with it by accident.
final class OWETests: XCTestCase {
  /// The reference client private scalar: 31 bytes of 0x11 and a final
  /// 0x13. The driver's rejection sampler takes entropy bytes as the
  /// scalar candidate directly, so feeding these bytes reproduces the
  /// reference key pair exactly.
  private let clientScalarBytes = [UInt8](repeating: 0x11, count: 31) + [0x13]
  /// The reference client public key (compact representation).
  private let clientPublic: [UInt8] = [
    0x84, 0xdd, 0x98, 0x00, 0x87, 0xde, 0x27, 0x63, 0x92, 0xc2, 0xca, 0xef, 0x7f, 0x1b, 0x60, 0x1b,
    0x26, 0xfc, 0x2a, 0xd9, 0x80, 0x5b, 0x60, 0xca, 0xfa, 0xc8, 0x32, 0xd3, 0x32, 0xda, 0xc3, 0x62,
  ]
  /// The reference access-point public key.
  private let apPublic: [UInt8] = [
    0x5c, 0xcf, 0x82, 0xde, 0xdc, 0x46, 0x19, 0xc5, 0x41, 0x4e, 0xe5, 0xa6, 0x22, 0x4a, 0xf6, 0x8b,
    0x39, 0x3b, 0x56, 0xb9, 0x38, 0x80, 0x0b, 0xee, 0x8c, 0x09, 0xfb, 0x5c, 0x65, 0xcc, 0xd3, 0xf9,
  ]
  /// The reference pairwise master key of the exact exchange above.
  private let referencePMK: [UInt8] = [
    0x8b, 0xa6, 0x97, 0xf7, 0x62, 0x61, 0xec, 0x04, 0x42, 0xd2, 0xc9, 0xe2, 0x58, 0xc0, 0xde, 0x7e,
    0x21, 0x3c, 0x89, 0xa9, 0x7d, 0x29, 0x68, 0x72, 0x18, 0x5c, 0x39, 0x5f, 0xee, 0xdf, 0x5d, 0xe4,
  ]
  /// The reference PMKID: leftmost 128 bits of SHA-256(C | A).
  private let referencePMKID: [UInt8] = [
    0x28, 0x43, 0x35, 0x8e, 0x00, 0x08, 0xa2, 0xee, 0x57, 0xe0, 0xe4, 0x56, 0x84, 0xa0, 0xd1, 0x54,
  ]

  private func scalarEntropy() -> () -> [UInt8]? {
    var issued = false
    return { [clientScalarBytes] in
      if issued { return nil }
      issued = true
      return clientScalarBytes
    }
  }

  func testReferenceVector() {
    var exchange = WiFiOWE()
    guard let share = exchange.composeKeyShare(entropy: scalarEntropy()) else {
      return XCTFail("key share composition failed")
    }
    XCTAssertEqual(clientPublic, share)
    XCTAssertEqual(
      .completed, exchange.acceptPeerKey(group: 19, publicKey: apPublic))
    XCTAssertEqual(referencePMK, exchange.pmk)
    XCTAssertEqual(referencePMKID, exchange.pmkid)
  }

  func testKeyShareIsDrawnOncePerExchange() {
    // Retransmission of one association repeats identical bytes: drawing
    // a fresh key per emission would make the retransmitted request a
    // different exchange the access point cannot bind.
    var counter: UInt8 = 0
    let entropy: () -> [UInt8]? = {
      counter &+= 1
      return [UInt8](repeating: counter, count: 32)
    }
    var exchange = WiFiOWE()
    guard let first = exchange.composeKeyShare(entropy: entropy),
      let second = exchange.composeKeyShare(entropy: entropy)
    else { return XCTFail("key share composition failed") }
    XCTAssertEqual(first, second)
    XCTAssertEqual(32, first.count)
  }

  func testExhaustedEntropyComposesNothing() {
    var exchange = WiFiOWE()
    XCTAssertNil(exchange.composeKeyShare(entropy: { nil }))
    XCTAssertEqual(.initial, exchange.state)
  }

  func testNonResiduePeerKeyIsInvalid() {
    // x = 2 is the smallest coordinate whose curve right side is not a
    // quadratic residue: no curve point has it, so the key proves
    // nothing and the RFC makes it failure of the association.
    var exchange = WiFiOWE()
    guard exchange.composeKeyShare(entropy: scalarEntropy()) != nil else {
      return XCTFail("key share composition failed")
    }
    let key = [UInt8](repeating: 0, count: 31) + [0x02]
    XCTAssertEqual(.invalidKey, exchange.acceptPeerKey(group: 19, publicKey: key))
    XCTAssertNil(exchange.pmk)
    XCTAssertEqual(.failed, exchange.state)
  }

  func testNonCanonicalPeerKeyIsInvalid() {
    // A coordinate equal to the field prime is not canonical; accepting
    // it would admit two wire forms of one point and break exactness.
    var exchange = WiFiOWE()
    guard exchange.composeKeyShare(entropy: scalarEntropy()) != nil else {
      return XCTFail("key share composition failed")
    }
    let prime = WiFiP256.prime.bigEndianBytes
    XCTAssertEqual(.invalidKey, exchange.acceptPeerKey(group: 19, publicKey: prime))
    XCTAssertNil(exchange.pmk)
  }

  func testWrongGroupIsInvalid() {
    // Groups 20 and 21 are stronger but different constructions; the
    // client offered only 19, so any other group in the answer is not a
    // key it asked for.
    var exchange = WiFiOWE()
    guard exchange.composeKeyShare(entropy: scalarEntropy()) != nil else {
      return XCTFail("key share composition failed")
    }
    XCTAssertEqual(.invalidKey, exchange.acceptPeerKey(group: 20, publicKey: apPublic))
    XCTAssertNil(exchange.pmk)
  }

  func testTruncatedPeerKeyIsInvalid() {
    var exchange = WiFiOWE()
    guard exchange.composeKeyShare(entropy: scalarEntropy()) != nil else {
      return XCTFail("key share composition failed")
    }
    XCTAssertEqual(
      .invalidKey, exchange.acceptPeerKey(group: 19, publicKey: Array(apPublic.dropLast())))
    XCTAssertNil(exchange.pmk)
  }

  func testAcceptBeforeShareIsNotEvidence() {
    // Nothing was ever offered, so no answer can be accepted; the object
    // remains unfailed because no exchange exists to fail.
    var exchange = WiFiOWE()
    XCTAssertEqual(.invalidKey, exchange.acceptPeerKey(group: 19, publicKey: apPublic))
    XCTAssertEqual(.initial, exchange.state)
    XCTAssertNil(exchange.pmk)
  }

  func testHKDFExpandRFC5869Case1() {
    // RFC 5869 test case 1 for SHA-256, the expand half: the published
    // PRK expands under the published info to the published 42-octet OKM.
    let prk: [UInt8] = [
      0x07, 0x77, 0x09, 0x36, 0x2c, 0x2e, 0x32, 0xdf, 0x0d, 0xdc, 0x3f, 0x0d, 0xc4, 0x7b, 0xba, 0x63,
      0x90, 0xb6, 0xc7, 0x3b, 0xb5, 0x0f, 0x9c, 0x31, 0x22, 0xec, 0x84, 0x4a, 0xd7, 0xc2, 0xb3, 0xe5,
    ]
    let info: [UInt8] = [
      0xf0, 0xf1, 0xf2, 0xf3, 0xf4, 0xf5, 0xf6, 0xf7, 0xf8, 0xf9,
    ]
    let expected: [UInt8] = [
      0x3c, 0xb2, 0x5f, 0x25, 0xfa, 0xac, 0xd5, 0x7a, 0x90, 0x43, 0x4f, 0x64, 0xd0, 0x36, 0x2f, 0x2a,
      0x2d, 0x2d, 0x0a, 0x90, 0xcf, 0x1a, 0x5a, 0x4c, 0x5d, 0xb0, 0x2d, 0x56, 0xec, 0xc4, 0xc5, 0xbf,
      0x34, 0x00, 0x72, 0x08, 0xd5, 0xb8, 0x87, 0x18, 0x58, 0x65,
    ]
    XCTAssertEqual(expected, WiFiCrypto.hkdfExpandSHA256(prk: prk, info: info, bytes: 42))
  }

  func testHKDFExpandRejectsNonrepresentableRequests() {
    XCTAssertNil(WiFiCrypto.hkdfExpandSHA256(prk: [0], info: [], bytes: 0))
    XCTAssertNil(WiFiCrypto.hkdfExpandSHA256(prk: [0], info: [], bytes: 255 * 32 + 1))
  }

  func testDHParameterElementRoundTrip() {
    // The complete element frames exactly: identifier 255, length,
    // extension identifier 32, little-endian group, then the key.
    guard let element = WiFiElements.composeDHParameter(group: 19, publicKey: clientPublic),
      let elements = WiFiElements.walk(element)
    else { return XCTFail("element composition failed") }
    XCTAssertEqual([255, 35, 32, 19, 0], Array(element[0..<5]))
    switch WiFiElements.dhParameter(elements) {
    case .some(.some(let parameter)):
      XCTAssertEqual(19, parameter.group)
      XCTAssertEqual(clientPublic, parameter.publicKey)
    default:
      XCTFail("composed element did not parse back")
    }
  }

  func testDuplicateDHParametersAreAmbiguous() {
    guard let element = WiFiElements.composeDHParameter(group: 19, publicKey: clientPublic),
      let elements = WiFiElements.walk(element + element)
    else { return XCTFail("element fixture failed") }
    switch WiFiElements.dhParameter(elements) {
    case .some(.none): break
    default: XCTFail("duplicated key evidence accepted")
    }
  }

  func testTruncatedDHParameterValueIsAmbiguous() {
    // A one-byte value cannot hold a group, let alone a key; the wrapper
    // parses but the parameter evidence is ambiguous, never absent.
    let raw: [UInt8] = [255, 2, 32, 19]
    guard let elements = WiFiElements.walk(raw) else { return XCTFail("element fixture failed") }
    switch WiFiElements.dhParameter(elements) {
    case .some(.none): break
    default: XCTFail("truncated key evidence accepted")
    }
  }

  func testUnrelatedExtensionElementsAreSkipped() {
    // Extension identifiers the driver does not interpret are not key
    // evidence: absence is the exact report, not ambiguity.
    let raw: [UInt8] = [255, 4, 1, 2, 3, 4]
    guard let elements = WiFiElements.walk(raw) else { return XCTFail("element fixture failed") }
    switch WiFiElements.dhParameter(elements) {
    case .none: break
    default: XCTFail("foreign extension element treated as key evidence")
    }
  }
}
