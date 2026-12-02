import TarwinLoader
import TarwinSecurity
import XCTest

func loaderRevocationTrain() -> TarwinTrainVersion {
  TarwinTrainVersion(year: 26, month: 11, week: 1)!
}

private func appendWireLe32(_ value: UInt32, into bytes: inout [UInt8]) {
  for shift in stride(from: 0, through: 24, by: 8) {
    bytes.append(UInt8(truncatingIfNeeded: value >> UInt32(shift)))
  }
}

private func loaderWireRole(_ role: SigningRole) -> UInt8 {
  switch role {
  case .release: return 0
  case .device: return 1
  case .developer: return 2
  case .enrolledPlatform: return 3
  }
}

private func loaderRevocationWireBytes(
  identifiers: [[UInt8]], serials: [(SigningRole, [UInt8])]
) -> [UInt8] {
  let train = loaderRevocationTrain()
  var bytes: [UInt8] = [0x54, 0x52, 0x56, 0x31, train.year, train.month, train.week, 0]
  appendWireLe32(UInt32(identifiers.count), into: &bytes)
  appendWireLe32(UInt32(serials.count), into: &bytes)
  appendWireLe32(0, into: &bytes)
  for identifier in identifiers { bytes.append(contentsOf: identifier) }
  for (role, serial) in serials {
    bytes.append(loaderWireRole(role))
    bytes.append(UInt8(serial.count))
    bytes.append(0)
    bytes.append(0)
    bytes.append(contentsOf: serial)
    bytes.append(contentsOf: [UInt8](repeating: 0, count: 20 - serial.count))
  }
  return bytes
}

private final class LoaderRevocationWireFixture {
  private let memory: UnsafeMutableRawBufferPointer
  let list: RevocationWireList?

  init(identifiers: [[UInt8]], serials: [(SigningRole, [UInt8])]) {
    let bytes = loaderRevocationWireBytes(identifiers: identifiers, serials: serials)
    let allocated = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes.count, alignment: 1)
    bytes.withUnsafeBytes { allocated.copyMemory(from: $0) }
    memory = allocated
    list = RevocationWireList(UnsafeRawBufferPointer(allocated))
  }

  deinit {
    memory.deallocate()
  }
}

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
        RevocationList(train: loaderRevocationTrain(), buildIdentifiers: [], serials: [revokedSerial]))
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
        RevocationList(train: loaderRevocationTrain(), buildIdentifiers: [identifier], serials: []))
      XCTAssertTrue(nativeImageBuildIdentifierRevoked(raw, note: 0..<32, revocations: list))
      // Malformed build-identifier evidence fails closed.
      XCTAssertTrue(nativeImageBuildIdentifierRevoked(raw, note: 1..<32, revocations: list))
    }
    let empty = try XCTUnwrap(RevocationList(train: loaderRevocationTrain(), buildIdentifiers: [], serials: []))
    bytes.withUnsafeBytes { raw in
      XCTAssertFalse(nativeImageBuildIdentifierRevoked(raw, note: 0..<32, revocations: empty))
    }
  }

  func testWireCertificateSerialAdmissionUsesCertificateBytesWithoutCopying() throws {
    let der = decodedRoot()
    try der.withUnsafeBytes { bytes in
      let certificate = try XCTUnwrap(X509Certificate(bytes))
      let fixture = LoaderRevocationWireFixture(identifiers: [], serials: [(.developer, [1])])
      let list = try XCTUnwrap(fixture.list)
      XCTAssertTrue(certificateSerialRevoked(
        bytes, certificate: certificate, role: .developer, revocations: list))
      XCTAssertFalse(certificateSerialRevoked(
        bytes, certificate: certificate, role: .release, revocations: list))
      let admission = certificateRevocationAdmission(role: .developer, revocations: list)
      XCTAssertFalse(admission(.ed25519, bytes, certificate))
    }
  }

  func testWireBuildIdentifierAdmissionUsesExactImmutableNoteBytes() throws {
    var bytes = [UInt8](repeating: 0, count: 32)
    bytes[0] = 7
    let fixture = LoaderRevocationWireFixture(identifiers: [bytes], serials: [])
    let list = try XCTUnwrap(fixture.list)
    bytes.withUnsafeBytes { raw in
      XCTAssertTrue(nativeImageBuildIdentifierRevoked(raw, note: 0..<32, revocations: list))
      XCTAssertTrue(nativeImageBuildIdentifierRevoked(raw, note: 1..<32, revocations: list))
    }
    let emptyFixture = LoaderRevocationWireFixture(identifiers: [], serials: [])
    let empty = try XCTUnwrap(emptyFixture.list)
    bytes.withUnsafeBytes { raw in
      XCTAssertFalse(nativeImageBuildIdentifierRevoked(raw, note: 0..<32, revocations: empty))
    }
  }
}
