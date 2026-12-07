import XCTest

@testable import WiFiDriver

/// Parity and behavioral tests of 802.11w BIP-CMAC-128 management frame
/// protection. The fixed vector is IEEE Std 802.11-2012 annex M.9.1's
/// broadcast deauthentication example; its CMAC digest was independently
/// recomputed with OpenSSL rather than through this package.
final class ManagementProtectionTests: XCTestCase {
  private let igtkBytes: [UInt8] = [
    0x4e, 0xa9, 0x54, 0x3e, 0x09, 0xcf, 0x2b, 0x1e,
    0xca, 0x66, 0xff, 0xc5, 0x8b, 0xde, 0xcb, 0xcf,
  ]

  private var integrityKey: WiFiKeys.IntegrityKey {
    WiFiKeys.IntegrityKey(key: igtkBytes, identifier: 4, initialPacketNumber: 0)
  }

  /// The complete protected MPDU of the specification vector, without
  /// FCS: broadcast deauthentication, reason 2, key identifier 4, IPN 4
  /// and the truncated BIP-CMAC MIC.
  private var specificationProtectedFrame: [UInt8] {
    [
      0xc0, 0x00, 0x00, 0x00, 0xff, 0xff, 0xff, 0xff,
      0xff, 0xff, 0x02, 0x00, 0x00, 0x00, 0x00, 0x00,
      0x02, 0x00, 0x00, 0x00, 0x00, 0x00, 0x09, 0x00,
      0x02, 0x00,
      0x4c, 0x10, 0x04, 0x00, 0x04, 0x00, 0x00, 0x00, 0x00, 0x00,
      0x48, 0xdf, 0xbf, 0xa7, 0xb8, 0x27, 0x88, 0x72,
    ]
  }

  func testSpecificationBIPVectorVerifiesExactly() throws {
    let frame = specificationProtectedFrame
    XCTAssertEqual(4, WiFiManagementProtection.validate(
      frame: frame, integrityKey: integrityKey, lastPacketNumber: 0))
    // Composition agrees byte-for-byte with the specification vector.
    let unprotected = Array(frame[0..<26])
    XCTAssertEqual(
      frame,
      WiFiManagementProtection.appendMMIE(
        frame: unprotected, integrityKey: integrityKey, packetNumber: 4))
    let mmie = WiFiManagementProtection.parseMMIE(frame: frame)
    XCTAssertEqual(4, mmie?.keyIdentifier)
    XCTAssertEqual(4, mmie?.packetNumber)
    XCTAssertEqual(Array(frame.suffix(8)), mmie?.mic)
  }

  func testMaskedHeaderFlagsDoNotChangeBIPProof() {
    var frame = specificationProtectedFrame
    // Retry, power management and more-data are explicitly masked out of
    // AAD because they can change in retransmission without changing the
    // management frame being authenticated.
    frame[1] |= 0x38
    XCTAssertEqual(4, WiFiManagementProtection.validate(
      frame: frame, integrityKey: integrityKey, lastPacketNumber: 0))
    // The protected-frame/order bit is not masked and therefore does
    // change the proof input.
    frame[1] |= 0x40
    XCTAssertNil(WiFiManagementProtection.validate(
      frame: frame, integrityKey: integrityKey, lastPacketNumber: 0))
  }

  func testTamperReplayAndWrongKeyAreRefused() {
    let frame = specificationProtectedFrame
    var tamperedBody = frame
    tamperedBody[25] ^= 1
    XCTAssertNil(WiFiManagementProtection.validate(
      frame: tamperedBody, integrityKey: integrityKey, lastPacketNumber: 0))
    var tamperedMIC = frame
    tamperedMIC[tamperedMIC.count - 1] ^= 1
    XCTAssertNil(WiFiManagementProtection.validate(
      frame: tamperedMIC, integrityKey: integrityKey, lastPacketNumber: 0))
    XCTAssertNil(WiFiManagementProtection.validate(
      frame: frame, integrityKey: integrityKey, lastPacketNumber: 4))
    var wrongIdentifier = WiFiKeys.IntegrityKey(
      key: igtkBytes, identifier: 5, initialPacketNumber: 0)
    XCTAssertNil(WiFiManagementProtection.validate(
      frame: frame, integrityKey: wrongIdentifier, lastPacketNumber: 0))
    var wrongKeyBytes = igtkBytes
    wrongKeyBytes[0] ^= 1
    wrongIdentifier = WiFiKeys.IntegrityKey(
      key: wrongKeyBytes, identifier: 4, initialPacketNumber: 0)
    XCTAssertNil(WiFiManagementProtection.validate(
      frame: frame, integrityKey: wrongIdentifier, lastPacketNumber: 0))
  }

  func testIGTKKDEWireShapeParityAndUnwrap() throws {
    // This exact byte sequence is hostap's WPA2-PSK PMF protocol fixture:
    // vendor KDE dd/1c, 00-0f-ac type 9, little-endian key id 4, zero
    // initial packet number and sixteen 0x77 key bytes.
    let key = [UInt8](repeating: 0x77, count: 16)
    let expected: [UInt8] = [0xdd, 0x1c, 0x00, 0x0f, 0xac, 0x09, 0x04, 0x00]
      + [UInt8](repeating: 0, count: 6) + key
    XCTAssertEqual(expected, WiFiKeys.composeIGTKKDE(
      key: key, identifier: 4, packetNumber: 0))

    // Wrap a GTK and IGTK together as message 3 key data and prove both
    // survive the authenticated unwrap boundary exactly.
    let kek: [UInt8] = [
      0x00, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07,
      0x08, 0x09, 0x0a, 0x0b, 0x0c, 0x0d, 0x0e, 0x0f,
    ]
    let gtk = [UInt8](repeating: 0x33, count: 16)
    guard let gtkKDE = WiFiKeys.composeGTKKDE(key: gtk, identifier: 1),
      let igtkKDE = WiFiKeys.composeIGTKKDE(key: key, identifier: 4, packetNumber: 0)
    else { return XCTFail("fixture composition failed") }
    var plaintext = gtkKDE + igtkKDE
    while plaintext.count % 8 != 0 || plaintext.count < 16 { plaintext.append(0) }
    guard let wrapped = WiFiCrypto.aesKeyWrap(kek: kek, plaintext: plaintext),
      let unwrapped = WiFiKeys.unwrapGroupKeys(kek: kek, encryptedKeyData: wrapped)
    else { return XCTFail("wrap boundary failed") }
    XCTAssertEqual(gtk, unwrapped.key)
    XCTAssertEqual(1, unwrapped.identifier)
    XCTAssertEqual(key, unwrapped.integrity?.key)
    XCTAssertEqual(4, unwrapped.integrity?.identifier)
    XCTAssertEqual(0, unwrapped.integrity?.initialPacketNumber)
  }
}
