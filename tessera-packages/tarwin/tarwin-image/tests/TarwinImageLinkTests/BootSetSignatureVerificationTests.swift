import Foundation
import KCore
import Tarboot
import TarwinImageLink
import Testing

private struct SigningArchiveBytes: ByteSource {
  let bytes: UnsafeRawBufferPointer
  func byteCount() -> UInt64 { UInt64(bytes.count) }
  func byteAt(_ offset: UInt64) -> UInt8 { bytes[Int(offset)] }
}

private func emptyRevocations() -> [UInt8] {
  // Canonical TRV1 wire header: train 26.11.1, no build or serial entries.
  var bytes = [UInt8](repeating: 0, count: 20)
  bytes.replaceSubrange(0..<7, with: [0x54, 0x52, 0x56, 0x31, 26, 11, 1])
  return bytes
}

private func signingRoot() throws -> [UInt8] {
  let chain = try testChain().chain
  let object = try JSONSerialization.jsonObject(with: Data(chain)) as? [String: Any]
  let certificates = object?["ed25519"] as? [String]
  guard let encoded = certificates?.last, let root = Data(base64Encoded: encoded) else {
    Issue.record("the signing-chain fixture does not carry a decodable root")
    return []
  }
  return [UInt8](root)
}

private func detachedBootSetSignature(_ archive: [UInt8]) throws -> [UInt8] {
  var scratch = BootBlake3Scratch()
  let archiveDigest = archive.withUnsafeBytes {
    bootBlake3(SigningArchiveBytes(bytes: $0), offset: 0, length: UInt64($0.count), scratch: &scratch)
  }
  let digest = try #require(archiveDigest)
  var message = Array("Tarwin boot set v1".utf8) + [0]
  for index in 0..<32 { message.append(digest[index]) }
  let chain = try testChain().chain
  let proof = testSignatures(message)
  var envelope = Array("TSG1".utf8)
  for shift in 0..<4 { envelope.append(UInt8(truncatingIfNeeded: chain.count >> (shift * 8))) }
  return envelope + chain + proof.ed25519 + proof.mldsa65
}

private func enrolledFixtureRoot() throws -> [BootSetEnrolledRoot] {
  [BootSetEnrolledRoot(certificate: try signingRoot(), signerClass: .tesseraRelease)]
}

@Suite struct BootSetSignatureVerificationTests {
  /// A detached TSG1 envelope authenticates the whole archive transcript
  /// against independently enrolled root evidence before any archive member
  /// is interpreted.
  @Test func validDetachedSignatureAuthenticatesTheExactArchive() throws {
    let archive = try verificationBootSet().archive
    let signer = try verifyBootSetDetachedSignature(
      archive: archive, envelope: detachedBootSetSignature(archive),
      revocations: emptyRevocations(), at: testChainValidAt,
      enrolledRoots: enrolledFixtureRoot())
    #expect(signer == .tesseraRelease)
  }

  /// Changing one archive byte after signing changes the transcript, so the
  /// same envelope is a signature refusal rather than inventory evidence.
  @Test func tamperedArchiveFailsDetachedSignatureAuthentication() throws {
    var archive = try verificationBootSet().archive
    let signature = try detachedBootSetSignature(archive)
    archive[24] ^= 1
    #expect(throws: BootSetSignatureVerificationRejection.authenticationRefused) {
      try verifyBootSetDetachedSignature(
        archive: archive, envelope: signature,
        revocations: emptyRevocations(), at: testChainValidAt,
        enrolledRoots: enrolledFixtureRoot())
    }
  }

  /// One root cannot have two signer-class assignments in the trust evidence
  /// supplied to authentication; ambiguous installation input is refused
  /// before artifact bytes are consulted.
  @Test func duplicateEnrolledRootIsRefusedBeforeArtifactEvidence() throws {
    let root = BootSetEnrolledRoot(certificate: try signingRoot(), signerClass: .tesseraRelease)
    #expect(throws: BootSetSignatureVerificationRejection.duplicateEnrolledRoot) {
      try verifyBootSetDetachedSignature(
        archive: [1], envelope: [], revocations: [], at: 0,
        enrolledRoots: [root, root])
    }
  }
}
