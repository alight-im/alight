import TarwinLoader
import TarwinSecurity
import XCTest

final class RevocationAdmissionTests: XCTestCase {
  private let rootBase64 = "MIIBnjCCASSgAwIBAgIBATAKBggqhkjOPQQDAzAYMRYwFAYDVQQDDA1LTEYgVGVzdCBSb290MB4XDTI2MTEyMTA2MTk1MVoXDTQ2MTExNjA2MTk1MVowGDEWMBQGA1UEAwwNS0xGIFRlc3QgUm9vdDB2MBAGByqGSM49AgEGBSuBBAAiA2IABL3DWIyn33NivBeFFKaniEl5j1ge6hfaRSsPgWeRvp7xjzkBTQ3zBM6opCEnMcGpy47SBHoD05E7FrOxvZw116xUi+m/moH7WIOJ04o3Wj7fazPbbYzQ5dDAHcZKrCBQ6qNCMEAwDwYDVR0TAQH/BAUwAwEB/zAOBgNVHQ8BAf8EBAMCAQYwHQYDVR0OBBYEFAK90lO8Be39nIO4yP12CdDtQaKvMAoGCCqGSM49BAMDA2gAMGUCMBR2zKyDpqIl716zGs808fx9yksFCCV3/VVGHnNK0dLXmjKPahcwMrZsXK3sMjHDFgIxANbTY8lgFOCoIAJvkAMZnFfr+wRovyMHtuARdi81WEk3uE8AtawY2RlqliAdI/otKA=="

  private func decodedRoot() -> [UInt8] {
    let encoded = Array(rootBase64.utf8)
    var output = [UInt8](repeating: 0, count: encoded.count)
    var count = 0
    encoded.withUnsafeBytes { input in
      output.withUnsafeMutableBytes { destination in
        count = decodeCanonicalBase64(input, range: 0..<input.count, into: destination) ?? 0
      }
    }
    return Array(output.prefix(count))
  }

  func testCertificateSerialAdmissionUsesSignerRoleNamespace() throws {
    let der = decodedRoot()
    try der.withUnsafeBytes { bytes in
      let certificate = try XCTUnwrap(X509Certificate(bytes))
      let revokedSerial = try XCTUnwrap(RevokedSerial(role: .developer, bytes: [1]))
      let list = try XCTUnwrap(
        RevocationList(train: 26, buildIdentifiers: [], serials: [revokedSerial]))
      XCTAssertTrue(certificateSerialRevoked(
        bytes, certificate: certificate, role: .developer, revocations: list))
      XCTAssertFalse(certificateSerialRevoked(
        bytes, certificate: certificate, role: .release, revocations: list))
      let admission = certificateRevocationAdmission(role: .developer, revocations: list)
      XCTAssertFalse(admission(.ed25519, bytes, certificate))
    }
  }

  func testBuildIdentifierAdmissionRequiresExactBytesAndLookupHit() throws {
    var bytes = [UInt8](repeating: 0, count: 32)
    bytes[0] = 7
    try bytes.withUnsafeBytes { raw in
      let identifier = try XCTUnwrap(RevokedBuildIdentifier(bytes: raw))
      let list = try XCTUnwrap(
        RevocationList(train: 26, buildIdentifiers: [identifier], serials: []))
      XCTAssertTrue(nativeImageBuildIdentifierRevoked(raw, note: 0..<32, revocations: list))
      // Malformed build-identifier evidence fails closed.
      XCTAssertTrue(nativeImageBuildIdentifierRevoked(raw, note: 1..<32, revocations: list))
    }
    let empty = try XCTUnwrap(RevocationList(train: 26, buildIdentifiers: [], serials: []))
    bytes.withUnsafeBytes { raw in
      XCTAssertFalse(nativeImageBuildIdentifierRevoked(raw, note: 0..<32, revocations: empty))
    }
  }
}
