import TarwinLoader
import XCTest

final class X509CertificateTests: XCTestCase {
  private let rootBase64 = "MIIBnjCCASSgAwIBAgIBATAKBggqhkjOPQQDAzAYMRYwFAYDVQQDDA1LTEYgVGVzdCBSb290MB4XDTI2MTEyMTA2MTk1MVoXDTQ2MTExNjA2MTk1MVowGDEWMBQGA1UEAwwNS0xGIFRlc3QgUm9vdDB2MBAGByqGSM49AgEGBSuBBAAiA2IABL3DWIyn33NivBeFFKaniEl5j1ge6hfaRSsPgWeRvp7xjzkBTQ3zBM6opCEnMcGpy47SBHoD05E7FrOxvZw116xUi+m/moH7WIOJ04o3Wj7fazPbbYzQ5dDAHcZKrCBQ6qNCMEAwDwYDVR0TAQH/BAUwAwEB/zAOBgNVHQ8BAf8EBAMCAQYwHQYDVR0OBBYEFAK90lO8Be39nIO4yP12CdDtQaKvMAoGCCqGSM49BAMDA2gAMGUCMBR2zKyDpqIl716zGs808fx9yksFCCV3/VVGHnNK0dLXmjKPahcwMrZsXK3sMjHDFgIxANbTY8lgFOCoIAJvkAMZnFfr+wRovyMHtuARdi81WEk3uE8AtawY2RlqliAdI/otKA=="

  private func der(_ text: String) -> [UInt8] {
    var output: [UInt8] = []
    var table: [Character: UInt8] = [:]
    for i in 0..<26 {
      table[Character(UnicodeScalar(65 + i)!)] = UInt8(i)
      table[Character(UnicodeScalar(97 + i)!)] = UInt8(26 + i)
    }
    for i in 0..<10 { table[Character(UnicodeScalar(48 + i)!)] = UInt8(52 + i) }
    table["+"] = 62; table["/"] = 63
    let chars = Array(text.filter { $0 != "=" })
    var at = 0
    while at < chars.count {
      let a = Int(table[chars[at]]!), b = Int(table[chars[at + 1]]!)
      output.append(UInt8(a << 2 | b >> 4))
      if at + 2 < chars.count {
        let c = Int(table[chars[at + 2]]!)
        output.append(UInt8((b & 15) << 4 | c >> 2))
        if at + 3 < chars.count {
          let d = Int(table[chars[at + 3]]!)
          output.append(UInt8((c & 3) << 6 | d))
        }
      }
      at += 4
    }
    return output
  }

  func testParsesStrictCertificateFields() throws {
    var bytes = der(rootBase64)
    try bytes.withUnsafeBytes { raw in
      let cert = try XCTUnwrap(X509Certificate(raw))
      XCTAssertTrue(derBytesEqual(raw, cert.issuer, cert.subject))
      XCTAssertEqual(cert.serial.count, 1)
      XCTAssertEqual(raw[cert.serial.lowerBound], 1)
      XCTAssertGreaterThan(cert.tbs.count, 100)
      XCTAssertFalse(cert.signature.isEmpty)
      XCTAssertFalse(cert.publicKey.isEmpty)
    }
    bytes[1] += 1
    bytes.withUnsafeBytes { XCTAssertNil(X509Certificate($0)) }
  }


  func testParsesStrictValidityTimesAndRejectsMalformedForms() throws {
    let bytes = der(rootBase64)
    try bytes.withUnsafeBytes { raw in
      let cert = try XCTUnwrap(X509Certificate(raw))
      let validity = try XCTUnwrap(x509Validity(raw, certificate: cert))
      XCTAssertEqual(validity.notBefore, 1_795_241_991)
      XCTAssertEqual(validity.notAfter, 2_425_961_991)
    }
    func time(_ text: String, tag: UInt8 = 0x17) -> Int64? {
      let bytes = Array(text.utf8)
      return bytes.withUnsafeBytes { x509TimeSeconds($0, tag: tag, range: 0..<$0.count) }
    }
    XCTAssertEqual(time("500101000000Z"), -631_152_000)
    XCTAssertEqual(time("491231235959Z"), 2_524_607_999)
    XCTAssertEqual(time("20500101000000Z", tag: 0x18), 2_524_608_000)
    XCTAssertNil(time("500101000000"))
    XCTAssertNil(time("5001010000Z"))
    XCTAssertNil(time("500230000000Z"))
    XCTAssertNil(time("500101240000Z"))
    XCTAssertNil(time("500101000060Z"))
  }

  func testRejectsMalformedValidityTimeInCertificate() throws {
    var bytes = der(rootBase64)
    var notBefore = 0..<0
    try bytes.withUnsafeBytes { raw in
      notBefore = try XCTUnwrap(X509Certificate(raw)).notBefore
    }
    bytes[notBefore.lowerBound + 2] = 57
    bytes.withUnsafeBytes { XCTAssertNil(X509Certificate($0)) }
  }

  private func certificateWithIssuerUniqueID(_ content: [UInt8]) -> [UInt8] {
    var bytes = der(rootBase64)
    let item = [0x81, UInt8(content.count)] + content
    bytes.insert(contentsOf: item, at: 232)
    for lengthAt in [2, 6] {
      let length = ((Int(bytes[lengthAt]) << 8) | Int(bytes[lengthAt + 1])) + item.count
      bytes[lengthAt] = UInt8(length >> 8)
      bytes[lengthAt + 1] = UInt8(length & 255)
    }
    return bytes
  }

  func testValidatesUniqueIdentifierBitStrings() {
    certificateWithIssuerUniqueID([0]).withUnsafeBytes { XCTAssertNotNil(X509Certificate($0)) }
    certificateWithIssuerUniqueID([7, 0x80]).withUnsafeBytes {
      XCTAssertNotNil(X509Certificate($0))
    }
    for content in [[], [8, 0], [7, 0xff]] as [[UInt8]] {
      certificateWithIssuerUniqueID(content).withUnsafeBytes { XCTAssertNil(X509Certificate($0)) }
    }
  }

  func testRejectsMalformedIssuerNames() throws {
    let original = der(rootBase64)
    var issuerStart = 0
    try original.withUnsafeBytes { raw in
      issuerStart = try XCTUnwrap(X509Certificate(raw)).issuer.lowerBound
    }
    XCTAssertEqual(original[issuerStart], 0x30)
    XCTAssertEqual(original[issuerStart + 2], 0x31)
    XCTAssertEqual(original[issuerStart + 4], 0x30)
    XCTAssertEqual(original[issuerStart + 6], 0x06)
    for (offset, value) in [(2, 0x30), (4, 0x31), (6, 0x04), (8, 0x80)] {
      var malformed = original
      malformed[issuerStart + offset] = UInt8(value)
      malformed.withUnsafeBytes { XCTAssertNil(X509Certificate($0), "offset \(offset)") }
    }
  }

  private func certificateWithSecondNameAttribute(reversed: Bool) throws -> [UInt8] {
    var bytes = der(rootBase64)
    var issuerStart = 0
    try bytes.withUnsafeBytes { raw in
      issuerStart = try XCTUnwrap(X509Certificate(raw)).issuer.lowerBound
    }
    let attribute: [UInt8] = [0x30, 0x14, 0x06, 0x03, 0x55, 0x04, 0x0a, 0x0c, 0x0d]
      + Array("KLF Test OrgX".utf8)
    bytes.insert(contentsOf: attribute, at: issuerStart + (reversed ? 4 : 26))
    for lengthAt in [2, 6] {
      let length = ((Int(bytes[lengthAt]) << 8) | Int(bytes[lengthAt + 1])) + attribute.count
      bytes[lengthAt] = UInt8(length >> 8)
      bytes[lengthAt + 1] = UInt8(length & 255)
    }
    bytes[issuerStart + 1] += UInt8(attribute.count)
    bytes[issuerStart + 3] += UInt8(attribute.count)
    return bytes
  }

  func testOrdersMultivaluedRDNAttributesAsDER() throws {
    try certificateWithSecondNameAttribute(reversed: false).withUnsafeBytes {
      XCTAssertNotNil(X509Certificate($0))
    }
    try certificateWithSecondNameAttribute(reversed: true).withUnsafeBytes {
      XCTAssertNil(X509Certificate($0))
    }
  }

  func testRejectsNonpositiveSerialNumbers() throws {
    var bytes = der(rootBase64)
    bytes[15] = 0
    bytes.withUnsafeBytes { XCTAssertNil(X509Certificate($0)) }
    bytes[15] = 0x80
    bytes.withUnsafeBytes { XCTAssertNil(X509Certificate($0)) }
  }

  func testSerialNumberDERAndLengthBoundaries() throws {
    func serialPaddedCertificate(_ inserted: [UInt8], length: UInt8) -> [UInt8] {
      var bytes = der(rootBase64)
      bytes.insert(contentsOf: inserted, at: 15)
      bytes[3] += UInt8(inserted.count)
      bytes[7] += UInt8(inserted.count)
      bytes[14] = length
      return bytes
    }
    var validPadded = serialPaddedCertificate([0], length: 2)
    validPadded[16] = 0x80
    validPadded.withUnsafeBytes { XCTAssertNotNil(X509Certificate($0)) }

    let redundantPadded = serialPaddedCertificate([0], length: 2)
    redundantPadded.withUnsafeBytes { XCTAssertNil(X509Certificate($0)) }

    let overlong = serialPaddedCertificate(Array(repeating: 0, count: 20), length: 21)
    overlong.withUnsafeBytes { XCTAssertNil(X509Certificate($0)) }
  }

  func testRejectsTrailingAndTruncatedDER() throws {
    var bytes = der(rootBase64)
    bytes.withUnsafeBytes { XCTAssertNotNil(X509Certificate($0)) }
    bytes.append(0)
    bytes.withUnsafeBytes { XCTAssertNil(X509Certificate($0)) }
    bytes.removeLast(2)
    bytes.withUnsafeBytes { XCTAssertNil(X509Certificate($0)) }
  }
}
