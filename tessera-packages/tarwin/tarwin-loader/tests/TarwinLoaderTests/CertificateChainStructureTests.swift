import Foundation
import TarwinLoader
import XCTest

final class CertificateChainStructureTests: XCTestCase {
  private let edLeaf = "MIIBjTCCAT+gAwIBAgIUFlLcNP5r1L9PGtzSwL6OYge17M4wBQYDK2VwMCwxKjAoBgNVBAMMIVRhcndpbiBRRU1VIERldmVsb3BtZW50IE9ubHkgUm9vdDAeFw0yNjExMjEwNDQ4MDBaFw0yNjExMjIwNDQ4MDBaMCoxKDAmBgNVBAMMH1RhcndpbiBRRU1VIERldmVsb3BtZW50IE9ubHkgVzAwKjAFBgMrZXADIQDcUWGsBmOikgAhqAzkwMFoxvGSM0prbrDCe8joJlcFWqN1MHMwDAYDVR0TAQH/BAIwADAOBgNVHQ8BAf8EBAMCB4AwEwYDVR0lBAwwCgYIKwYBBQUHAwMwHQYDVR0OBBYEFDyp6Eo3wSx/0j4CDoIDpJG3gzv7MB8GA1UdIwQYMBaAFJ4YkIo6a8z/Ebl+E0BQ6T75RAVoMAUGAytlcANBABzMCwONFmJI+s9qFmQJVshnsfZOx54j+qM/1JWHywFXlljOirYnzIlGRZ1CdiN0hUnOHk5JcI5XP/UI9xQpfQE="
  private let mlLeaf = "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"
  private let root = "MIIBgDCCATKgAwIBAgIUTkUHiQ6zvnBYI6LtuTkoMbprLdcwBQYDK2VwMCwxKjAoBgNVBAMMIVRhcndpbiBRRU1VIERldmVsb3BtZW50IE9ubHkgUm9vdDAeFw0yNjExMjEwNDQ4MDBaFw0yNjExMjMwNDQ4MDBaMCwxKjAoBgNVBAMMIVRhcndpbiBRRU1VIERldmVsb3BtZW50IE9ubHkgUm9vdDAqMAUGAytlcAMhAEAFFRhxhZpRXbAmsRW88Gg1qMn81W57Q2VOo1oFCQswo2YwZDAdBgNVHQ4EFgQUnhiQijprzP8RuX4TQFDpPvlEBWgwHwYDVR0jBBgwFoAUnhiQijprzP8RuX4TQFDpPvlEBWgwEgYDVR0TAQH/BAgwBgEB/wIBADAOBgNVHQ8BAf8EBAMCAQYwBQYDK2VwA0EAuKp6OgCsXQrCzskLyxff5MGLPgu5a/AWvCui6Vh1ahDH4Z5VbTC6nBKxpuadn3sNqnRGyAYUcZSafBCcuolKCw=="

  private func validate(_ text: String, overlap: Bool = false) -> Bool {
    let bytes = Array(text.utf8)
    var edLeaf = [UInt8](repeating: 0, count: bytes.count)
    var mlLeaf = [UInt8](repeating: 0, count: bytes.count)
    var workA = [UInt8](repeating: 0, count: bytes.count)
    var workB = [UInt8](repeating: 0, count: bytes.count)
    return bytes.withUnsafeBytes { chain in
      edLeaf.withUnsafeMutableBytes { ed in
        mlLeaf.withUnsafeMutableBytes { ml in
          workA.withUnsafeMutableBytes { a in
            if overlap {
              return validateCertificateChainStructure(
                chain, ed25519LeafSubject: ed, mldsa65LeafSubject: ed,
                workA: a, workB: a)
            }
            return workB.withUnsafeMutableBytes { b in
              validateCertificateChainStructure(
                chain, ed25519LeafSubject: ed, mldsa65LeafSubject: ml,
                workA: a, workB: b)
            }
          }
        }
      }
    }
  }

  private func chain(ed: [String], ml: [String]) -> String {
    func array(_ items: [String]) -> String {
      "[" + items.map { "\"" + $0 + "\"" }.joined(separator: ",") + "]"
    }
    return "{\"ed25519\":" + array(ed) + ",\"mldsa65\":" + array(ml) + "}"
  }

  private func replacingSubjectByte(_ encoded: String) -> String {
    let input = Array(encoded.utf8)
    var output = [UInt8](repeating: 0, count: input.count)
    var count = 0
    input.withUnsafeBytes { bytes in
      output.withUnsafeMutableBytes { destination in
        count = decodeCanonicalBase64(bytes, range: 0..<bytes.count, into: destination) ?? 0
      }
    }
    var der = Array(output.prefix(count))
    let needle = Array("Tarwin QEMU Development Only W0".utf8)
    for i in 0..<der.count - needle.count where Array(der[i..<i + needle.count]) == needle {
      der[i] = UInt8(ascii: "X")
      break
    }
    var encodedOutput = [UInt8]()
    let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/".utf8)
    var at = 0
    while at < der.count {
      let a = der[at]
      let b = at + 1 < der.count ? der[at + 1] : 0
      let c = at + 2 < der.count ? der[at + 2] : 0
      encodedOutput.append(alphabet[Int(a >> 2)])
      encodedOutput.append(alphabet[Int((a & 3) << 4 | b >> 4)])
      encodedOutput.append(at + 1 < der.count ? alphabet[Int((b & 15) << 2 | c >> 6)] : 61)
      encodedOutput.append(at + 2 < der.count ? alphabet[Int(c & 63)] : 61)
      at += 3
    }
    return String(decoding: encodedOutput, as: UTF8.self)
  }

  private func explicitFalseBasicConstraints(_ encoded: String) throws -> String {
    var der = try XCTUnwrap(Data(base64Encoded: encoded))
    let needle: [UInt8] = [0x04, 0x02, 0x30, 0x00]
    var found: Int?
    if needle.count <= der.count {
      for i in 0...(der.count - needle.count) {
        if Array(der[i..<(i + needle.count)]) == needle {
          found = i
          break
        }
      }
    }
    let at = try XCTUnwrap(found)
    der[at - 9] = 0x0f
    der[at - 11] = 0x76
    der[at - 13] = 0x78
    for pair in [(2, 3), (6, 7)] {
      let length = (Int(der[pair.0]) << 8) | Int(der[pair.1])
      der[pair.0] = UInt8((length + 3) >> 8)
      der[pair.1] = UInt8((length + 3) & 0xff)
    }
    der.replaceSubrange(at..<(at + needle.count), with: [0x04, 0x05, 0x30, 0x03, 0x01, 0x01, 0x00])
    return der.base64EncodedString()
  }

  private func replacingBytes(
    _ encoded: String, needle: [UInt8], replacements: [(Int, UInt8)]
  ) throws -> String {
    var der = try XCTUnwrap(Data(base64Encoded: encoded))
    var found: Int?
    if needle.count <= der.count {
      for i in 0...(der.count - needle.count) {
        if Array(der[i..<(i + needle.count)]) == needle {
          found = i
          break
        }
      }
    }
    let at = try XCTUnwrap(found)
    for (offset, value) in replacements { der[at + offset] = value }
    return der.base64EncodedString()
  }

  func testValidatesRealLeafToRootChainsAndCommonLeafSubject() {
    XCTAssertTrue(validate(chain(ed: [edLeaf, root], ml: [mlLeaf, root])))
  }

  func testRejectsWrongOrderMalformedCertificatesAndWrongLeafKey() {
    XCTAssertFalse(validate(chain(ed: [root, edLeaf], ml: [mlLeaf, root])))
    XCTAssertFalse(validate(chain(ed: [String(edLeaf.dropLast(4)), root], ml: [mlLeaf, root])))
    XCTAssertFalse(validate(chain(ed: [edLeaf, root], ml: [edLeaf, root])))
  }

  func testRejectsDifferentLeafSubjectsAndAliasedScratch() {
    XCTAssertFalse(validate(chain(ed: [edLeaf, root], ml: [replacingSubjectByte(mlLeaf), root])))
    XCTAssertFalse(validate(chain(ed: [edLeaf, root], ml: [mlLeaf, root]), overlap: true))
  }

  func testRejectsWrongCertificatePurposes() throws {
    let notCA = try replacingBytes(
      root, needle: [0x30, 0x06, 0x01, 0x01, 0xff, 0x02, 0x01, 0x00],
      replacements: [(3, 0)])
    XCTAssertFalse(validate(chain(ed: [edLeaf, notCA], ml: [mlLeaf, notCA])))

    let noCertSign = try replacingBytes(
      root, needle: [0x03, 0x02, 0x01, 0x06], replacements: [(3, 0x02)])
    XCTAssertFalse(validate(chain(ed: [edLeaf, noCertSign], ml: [mlLeaf, noCertSign])))

    let noDigitalSignature = try replacingBytes(
      edLeaf, needle: [0x03, 0x02, 0x07, 0x80], replacements: [(2, 0x06), (3, 0x40)])
    XCTAssertFalse(validate(chain(ed: [noDigitalSignature, root], ml: [mlLeaf, root])))

    let notCodeSigning = try replacingBytes(
      edLeaf, needle: [0x2b, 0x06, 0x01, 0x05, 0x05, 0x07, 0x03, 0x03],
      replacements: [(7, 0x04)])
    XCTAssertFalse(validate(chain(ed: [notCodeSigning, root], ml: [mlLeaf, root])))

    let authorityKeyIdentifier: [UInt8] = [
      0x30, 0x1f, 0x06, 0x03, 0x55, 0x1d, 0x23, 0x04, 0x18, 0x30, 0x16, 0x80, 0x14,
      0x9e, 0x18, 0x90, 0x8a, 0x3a, 0x6b, 0xcc, 0xff, 0x11, 0xb9, 0x7e,
      0x13, 0x40, 0x50, 0xe9, 0x3e, 0xf9, 0x44, 0x05, 0x68,
    ]
    var wrongIssuerPurpose = try XCTUnwrap(Data(base64Encoded: root))
    var extensionAt: Int?
    for i in 0...(wrongIssuerPurpose.count - authorityKeyIdentifier.count)
    where Array(wrongIssuerPurpose[i..<(i + authorityKeyIdentifier.count)]) == authorityKeyIdentifier {
      extensionAt = i
      break
    }
    let replacement: [UInt8] = [
      0x30, 0x1f, 0x06, 0x03, 0x55, 0x1d, 0x25, 0x04, 0x18, 0x30, 0x16,
      0x06, 0x08, 0x2b, 0x06, 0x01, 0x05, 0x05, 0x07, 0x03, 0x01,
      0x06, 0x0a, 0x2a, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08, 0x09, 0x0a, 0x0b,
    ]
    wrongIssuerPurpose.replaceSubrange(
      try XCTUnwrap(extensionAt)..<(try XCTUnwrap(extensionAt) + replacement.count),
      with: replacement)
    let wrongIssuer = wrongIssuerPurpose.base64EncodedString()
    XCTAssertFalse(validate(chain(ed: [edLeaf, wrongIssuer], ml: [mlLeaf, wrongIssuer])))

    let unknownNonCritical = try replacingBytes(
      root, needle: authorityKeyIdentifier, replacements: [(4, 0x2a), (5, 0x03), (6, 0x04)])
    XCTAssertTrue(validate(chain(ed: [edLeaf, unknownNonCritical], ml: [mlLeaf, unknownNonCritical])))

    let malformedNonCriticalOID = try replacingBytes(
      root, needle: authorityKeyIdentifier, replacements: [(4, 0x80)])
    XCTAssertFalse(validate(chain(ed: [edLeaf, malformedNonCriticalOID], ml: [mlLeaf, malformedNonCriticalOID])))

    let unknownCritical = try replacingBytes(
      root,
      needle: authorityKeyIdentifier,
      replacements: [
        (4, 0x2a), (5, 0x03), (6, 0x04),
        (7, 0x01), (8, 0x01), (9, 0xff), (10, 0x04), (11, 0x15),
      ])
    XCTAssertFalse(validate(chain(ed: [edLeaf, unknownCritical], ml: [mlLeaf, unknownCritical])))

    let badCritical = try replacingBytes(
      root,
      needle: [0x30, 0x12, 0x06, 0x03, 0x55, 0x1d, 0x13, 0x01, 0x01, 0xff],
      replacements: [(9, 0x01)])
    XCTAssertFalse(validate(chain(ed: [edLeaf, badCritical], ml: [mlLeaf, badCritical])))

    let duplicateKeyUsage = try replacingBytes(
      root, needle: [0x06, 0x03, 0x55, 0x1d, 0x13], replacements: [(4, 0x0f)])
    XCTAssertFalse(validate(chain(ed: [edLeaf, duplicateKeyUsage], ml: [mlLeaf, duplicateKeyUsage])))

    let explicitFalseCA = try explicitFalseBasicConstraints(edLeaf)
    XCTAssertFalse(validate(chain(ed: [explicitFalseCA, root], ml: [mlLeaf, root])))

    let explicitFalseCritical = try replacingBytes(
      edLeaf,
      needle: [0x30, 0x0c, 0x06, 0x03, 0x55, 0x1d, 0x13, 0x01, 0x01, 0xff],
      replacements: [(9, 0)])
    XCTAssertFalse(validate(chain(ed: [explicitFalseCritical, root], ml: [mlLeaf, root])))
  }

}
