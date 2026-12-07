import XCTest

@testable import WiFiDriver

/// Parity and behavioral tests of the hash-to-element password element
/// derivation. The vectors are independent: the reference HKDF chain,
/// 48-octet candidate reduction and simplified Shallue–van de Woestijne
/// map with Z = -10 were computed by a from-scratch arbitrary-precision
/// implementation of the construction semantics, so a transcription,
/// reduction or sign-selection error here cannot agree with it.
final class H2ETests: XCTestCase {
  private func bytes(_ hex: [UInt8]) -> [UInt8] { hex }

  /// The reference vector for password "password" and SSID
  /// "test-network".
  func testReferenceVectorTestNetwork() {
    guard
      let element = WiFiSAEHashToElement.derivePasswordElement(
        password: Array("password".utf8), ssid: Array("test-network".utf8)),
      case .affine = element, let coordinates = element.coordinateBytes
    else { return XCTFail("derivation failed") }
    XCTAssertEqual(
      [
        0x18, 0xee, 0x50, 0x01, 0x12, 0xe9, 0xae, 0x0f, 0xe4, 0x6b, 0xd1, 0x77, 0x52, 0x5d, 0xf3, 0xc4,
        0xb3, 0xd3, 0x5a, 0x50, 0x5d, 0xb5, 0x6c, 0x71, 0x3d, 0x69, 0xdc, 0x1a, 0x3d, 0x70, 0x30, 0x6a,
      ], coordinates.x)
    XCTAssertEqual(
      [
        0x0d, 0x38, 0xab, 0x8f, 0xf8, 0x80, 0xbb, 0x4e, 0xab, 0x43, 0xca, 0x6b, 0xec, 0x36, 0x5b, 0xc1,
        0x3d, 0x49, 0xf5, 0x38, 0x1c, 0x08, 0x5e, 0x1a, 0x0f, 0xc9, 0x2a, 0xef, 0x1b, 0x84, 0x4e, 0xaf,
      ], coordinates.y)
  }

  /// The reference vector for the passphrase and SSID shape the MLME
  /// tests use, guarding against single-vector coincidence.
  func testReferenceVectorTesseraNetwork() {
    guard
      let element = WiFiSAEHashToElement.derivePasswordElement(
        password: Array("correct horse battery staple".utf8),
        ssid: Array("tessera-sae-test".utf8)),
      case .affine = element, let coordinates = element.coordinateBytes
    else { return XCTFail("derivation failed") }
    XCTAssertEqual(
      [
        0xf8, 0x45, 0x91, 0xe9, 0x46, 0x29, 0x7e, 0x53, 0x7b, 0x51, 0x88, 0x83, 0x3d, 0xaa, 0x2c, 0x00,
        0x5b, 0x39, 0xcb, 0x82, 0x0d, 0x0d, 0x21, 0x1d, 0xf8, 0x3c, 0x95, 0xc1, 0xcc, 0xb8, 0xe5, 0x66,
      ], coordinates.x)
    XCTAssertEqual(
      [
        0x27, 0x51, 0xdc, 0x84, 0x16, 0xe0, 0xe2, 0x99, 0xcd, 0xe7, 0xea, 0x63, 0x20, 0x59, 0x8d, 0xe6,
        0x0c, 0x29, 0x7d, 0xf6, 0x43, 0x62, 0x68, 0xce, 0x6b, 0xd0, 0x15, 0x78, 0xd3, 0xe0, 0x3f, 0x05,
      ], coordinates.y)
  }

  func testDerivationAlwaysProducesCurvePoints() {
    // The map is total by construction: unlike hunting-and-pecking there
    // is no iteration, so every password and SSID must yield a point
    // satisfying the curve equation, never a failure.
    var password: [UInt8] = [0]
    for round in 0..<16 {
      password = password.map { $0 &+ UInt8(truncatingIfNeeded: round * 37 &+ 1) } + [UInt8(round)]
      guard
        let element = WiFiSAEHashToElement.derivePasswordElement(
          password: password, ssid: Array("round-\(round)".utf8))
      else { return XCTFail("derivation failed at round \(round)") }
      XCTAssertTrue(element.isOnCurve)
    }
  }

  func testDerivationIsDeterministicAndNetworkSpecific() {
    // Same inputs, same element: the wire never carries the derivation,
    // so determinism is the whole agreement mechanism. A different SSID
    // must produce a different element — cross-network element reuse is
    // exactly what seeding under the SSID prevents.
    guard
      let first = WiFiSAEHashToElement.derivePasswordElement(
        password: Array("pw".utf8), ssid: Array("net".utf8)),
      let second = WiFiSAEHashToElement.derivePasswordElement(
        password: Array("pw".utf8), ssid: Array("net".utf8)),
      let otherNetwork = WiFiSAEHashToElement.derivePasswordElement(
        password: Array("pw".utf8), ssid: Array("other".utf8)),
      let otherPassword = WiFiSAEHashToElement.derivePasswordElement(
        password: Array("px".utf8), ssid: Array("net".utf8))
    else { return XCTFail("derivation failed") }
    XCTAssertEqual(first, second)
    XCTAssertNotEqual(first, otherNetwork)
    XCTAssertNotEqual(first, otherPassword)
  }

  func testCandidateReductionIsWideNotTruncated() {
    // The 48-octet candidate reduces modulo the prime as a whole: two
    // strings differing only in their leading (most significant) bytes
    // must not map to the same field element, which is the truncation
    // error this reduction exists to prevent.
    var high = [UInt8](repeating: 0, count: 48)
    high[0] = 0x01
    var low = [UInt8](repeating: 0, count: 48)
    low[47] = 0x01
    guard let reducedHigh = WiFiSAEHashToElement.reduceCandidate(high),
      let reducedLow = WiFiSAEHashToElement.reduceCandidate(low)
    else { return XCTFail("reduction failed") }
    XCTAssertNotEqual(reducedHigh, reducedLow)
    XCTAssertEqual(
      WiFiP256.Word(limbs: [1, 0, 0, 0]), reducedLow)
  }

  func testCandidateReductionRejectsWrongWidths() {
    XCTAssertNil(WiFiSAEHashToElement.reduceCandidate([UInt8](repeating: 0, count: 47)))
    XCTAssertNil(WiFiSAEHashToElement.reduceCandidate([UInt8](repeating: 0, count: 49)))
  }

  func testSSWUOutputIsOnCurveForEdgeInputs() {
    // Zero and one are the inputs that exercise the m = 0 branch and
    // the trivial candidate paths; the map must remain a total function
    // onto the curve for them exactly as for ordinary inputs.
    for limbs in [[UInt64(0), 0, 0, 0], [UInt64(1), 0, 0, 0], [UInt64(2), 0, 0, 0]] {
      let point = WiFiSAEHashToElement.simplifiedSWU(WiFiP256.Word(limbs: limbs))
      XCTAssertTrue(point.isOnCurve)
      guard case .affine = point else { return XCTFail("map produced infinity") }
    }
  }

  func testSAEExchangeRunsIdenticallyOverH2EElement() {
    // The derivation is invisible to the exchange: two parties holding
    // the same H2E element complete commit and confirm exactly as the
    // hunting-and-pecking form, because nothing above the element knows
    // how it was found.
    guard
      var client = WiFiSAE(
        h2ePassword: Array("correct horse battery staple".utf8),
        ssid: Array("tessera-sae-test".utf8)),
      var server = WiFiSAE(
        h2ePassword: Array("correct horse battery staple".utf8),
        ssid: Array("tessera-sae-test".utf8))
    else { return XCTFail("exchange construction failed") }
    var counter: UInt8 = 0
    let entropy: () -> [UInt8]? = {
      counter &+= 1
      return [UInt8](repeating: counter, count: 32)
    }
    guard let clientCommit = client.composeCommit(entropy: entropy),
      let serverCommit = server.composeCommit(entropy: entropy)
    else { return XCTFail("commit composition failed") }
    XCTAssertEqual(.hashToElement, client.derivation)
    XCTAssertEqual(.keysDerived, client.acceptPeerCommit(serverCommit))
    XCTAssertEqual(.keysDerived, server.acceptPeerCommit(clientCommit))
    guard let clientConfirm = client.composeConfirm() else {
      return XCTFail("confirm composition failed")
    }
    XCTAssertTrue(server.acceptPeerConfirm(clientConfirm))
    guard let serverConfirm = server.composeConfirm() else {
      return XCTFail("server confirm composition failed")
    }
    XCTAssertTrue(client.acceptPeerConfirm(serverConfirm))
    XCTAssertEqual(client.pmk, server.pmk)
    XCTAssertNotNil(client.pmk)
  }

  func testDerivationMismatchFailsAtConfirmLikeAWrongPassword() {
    // One side hunting-and-pecking, the other hash-to-element: the
    // elements differ, the shared secrets differ, and the exchange dies
    // at proof time exactly like a wrong password — which is why the
    // scan-evidence choice of derivation must be exact.
    let sta: [UInt8] = [2, 0, 0, 0, 0, 1]
    let ap: [UInt8] = [2, 0, 0, 0xaa, 0xbb, 1]
    guard
      var client = WiFiSAE(
        h2ePassword: Array("pw".utf8), ssid: Array("net".utf8)),
      var server = WiFiSAE(password: Array("pw".utf8), address1: ap, address2: sta)
    else { return XCTFail("exchange construction failed") }
    var counter: UInt8 = 0
    let entropy: () -> [UInt8]? = {
      counter &+= 1
      return [UInt8](repeating: counter, count: 32)
    }
    guard let clientCommit = client.composeCommit(entropy: entropy),
      let serverCommit = server.composeCommit(entropy: entropy)
    else { return XCTFail("commit composition failed") }
    XCTAssertEqual(.keysDerived, client.acceptPeerCommit(serverCommit))
    XCTAssertEqual(.keysDerived, server.acceptPeerCommit(clientCommit))
    // Both derive keys — the exchange cannot know yet — but the proofs
    // cannot verify because the secrets differ.
    guard let clientConfirm = client.composeConfirm() else {
      return XCTFail("confirm composition failed")
    }
    XCTAssertFalse(server.acceptPeerConfirm(clientConfirm))
  }
}
