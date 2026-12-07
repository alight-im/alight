import Foundation
import KCore
@testable import Tarboot
import TarwinSecurity
import XCTest

final class BootSignatureAuthenticationTests: XCTestCase {
  private final class TransportRecorder {
    var byteReads = 0
    var bulkReads = 0
    var maximumBulkRead = 0
  }

  private struct Source: BootBulkByteSource {
    let bytes: UnsafeRawBufferPointer
    var recorder: TransportRecorder?
    func byteCount() -> UInt64 { UInt64(bytes.count) }
    func byteAt(_ offset: UInt64) -> UInt8 {
      recorder?.byteReads += 1
      return bytes[Int(offset)]
    }
    func copyBytes(at offset: UInt64, into output: UnsafeMutableRawBufferPointer) -> Bool {
      recorder?.bulkReads += 1
      recorder?.maximumBulkRead = max(recorder?.maximumBulkRead ?? 0, output.count)
      guard offset <= UInt64(bytes.count),
        UInt64(output.count) <= UInt64(bytes.count) - offset,
        output.count == 0 || output.baseAddress != nil
      else { return false }
      if output.count != 0 {
        output.baseAddress!.copyMemory(
          from: bytes.baseAddress!.advanced(by: Int(offset)), byteCount: output.count)
      }
      return true
    }
  }

  /// Trusted instant inside the recorded fixture chain's validity window;
  /// tests/regen-signed-boot-set.sh prints the window when it regenerates
  /// the fixture.
  private let fixtureTime: Int64 = 1_796_510_602

  private func fixtureData() throws -> (archive: Data, signature: Data) {
    let root = try XCTUnwrap(Bundle.module.resourceURL)
    return (
      try Data(contentsOf: root.appendingPathComponent("SignedBootSet/BOOT.TIR")),
      try Data(contentsOf: root.appendingPathComponent("SignedBootSet/BOOT.SIG")))
  }

  private func emptyRevocations() -> [UInt8] {
    // Canonical TRV1 wire header: train 26.11.1, no build or serial entries.
    var bytes = [UInt8](repeating: 0, count: 20)
    bytes[0] = 0x54
    bytes[1] = 0x52
    bytes[2] = 0x56
    bytes[3] = 0x31
    bytes[4] = 26
    bytes[5] = 11
    bytes[6] = 1
    return bytes
  }

  /// Run production detached-signature authentication with exact caller-owned
  /// scratch sized from the envelope itself. `capturedRoot` records the exact
  /// DER the trust store was asked about; the store double enrolls nothing by
  /// default unless `enrolledRoot` is given.
  private func authenticate(
    archive: Data, signature: Data, time: Int64,
    enrolledRoot: [UInt8]?, capturedRoot: inout [UInt8],
    overlappingTranscript: Bool = false, recorder: TransportRecorder? = nil
  ) -> BootSignerClass? {
    var result: BootSignerClass?
    archive.withUnsafeBytes { archiveBytes in
      signature.withUnsafeBytes { signatureBytes in
        guard let sizes = bootSignatureAuthenticationBufferSizes(envelope: signatureBytes)
        else { return }
        let revocations = emptyRevocations()
        revocations.withUnsafeBytes { revocationBytes in
          guard let wire = RevocationWireList(revocationBytes) else { return }
          var edCert = [UInt8](repeating: 0, count: sizes.ed25519LeafCertificateBytes)
          var mlCert = [UInt8](repeating: 0, count: sizes.mldsa65LeafCertificateBytes)
          var rootCert = [UInt8](repeating: 0, count: sizes.rootCertificateBytes)
          var edSubject = [UInt8](repeating: 0, count: sizes.ed25519LeafSubjectBytes)
          var mlSubject = [UInt8](repeating: 0, count: sizes.mldsa65LeafSubjectBytes)
          var workA = [UInt8](repeating: 0, count: sizes.chainWorkBytes)
          var workB = [UInt8](repeating: 0, count: sizes.chainWorkBytes)
          var mldsaWork = [Int32](repeating: 0, count: 2048)
          var transcript = [UInt8](repeating: 0, count: bootSetSigningTranscriptBytes)
          var digestScratch = BootBlake3Scratch()
          transcript.withUnsafeMutableBytes { transcriptBuffer in
            result = edCert.withUnsafeMutableBytes { edCertBuffer in
              mlCert.withUnsafeMutableBytes { mlCertBuffer in
                rootCert.withUnsafeMutableBytes { rootCertBuffer in
                  edSubject.withUnsafeMutableBytes { edSubjectBuffer in
                    mlSubject.withUnsafeMutableBytes { mlSubjectBuffer in
                      workA.withUnsafeMutableBytes { workABuffer in
                        workB.withUnsafeMutableBytes { workBBuffer in
                          mldsaWork.withUnsafeMutableBufferPointer { mldsaBuffer in
                            let workspace = BootSignatureAuthenticationWorkspace(
                              ed25519LeafCertificate: edCertBuffer,
                              mldsa65LeafCertificate: mlCertBuffer,
                              rootCertificate: rootCertBuffer,
                              ed25519LeafSubject: edSubjectBuffer,
                              mldsa65LeafSubject: mlSubjectBuffer,
                              chainWorkA: workABuffer,
                              chainWorkB: workBBuffer,
                              mldsaWork: mldsaBuffer)
                            return verifyBootSetArchiveSignature(
                              archive: Source(bytes: archiveBytes, recorder: recorder),
                              envelope: signatureBytes,
                              revocations: wire,
                              at: time,
                              transcriptScratch: overlappingTranscript ? edCertBuffer : transcriptBuffer,
                              digestScratch: &digestScratch,
                              workspace: workspace
                            ) { root in
                              capturedRoot = Array(root)
                              guard let enrolledRoot, enrolledRoot.count == root.count
                              else { return nil }
                              for index in 0..<root.count where root[index] != enrolledRoot[index] {
                                return nil
                              }
                              return .tesseraRelease
                            }
                          }
                        }
                      }
                    }
                  }
                }
              }
            }
          }
        }
      }
    }
    return result
  }

  func testTranscriptScratchOverlappingAuthenticationWorkspaceIsRefused() throws {
    let fixture = try fixtureData()
    let sizes = try XCTUnwrap(
      fixture.signature.withUnsafeBytes { bootSignatureAuthenticationBufferSizes(envelope: $0) })
    XCTAssertGreaterThanOrEqual(
      sizes.ed25519LeafCertificateBytes, bootSetSigningTranscriptBytes)
    var capturedRoot: [UInt8] = []
    XCTAssertNil(
      authenticate(
        archive: fixture.archive, signature: fixture.signature,
        time: fixtureTime, enrolledRoot: nil, capturedRoot: &capturedRoot))
    XCTAssertFalse(capturedRoot.isEmpty)

    var ignored: [UInt8] = []
    XCTAssertNil(
      authenticate(
        archive: fixture.archive, signature: fixture.signature,
        time: fixtureTime, enrolledRoot: capturedRoot, capturedRoot: &ignored,
        overlappingTranscript: true))
    XCTAssertTrue(ignored.isEmpty)
  }

  func testRecordedHybridBootSetSignatureAuthenticatesAgainstEnrolledRoot() throws {
    let fixture = try fixtureData()
    XCTAssertGreaterThan(fixture.archive.count, 24)
    XCTAssertGreaterThan(fixture.signature.count, 3373)

    // First pass enrolls nothing but records the exact root DER the
    // authentication derived from the chain itself.
    var capturedRoot: [UInt8] = []
    XCTAssertNil(
      authenticate(
        archive: fixture.archive, signature: fixture.signature,
        time: fixtureTime, enrolledRoot: nil, capturedRoot: &capturedRoot))
    XCTAssertFalse(capturedRoot.isEmpty)

    // The same signature authenticates once the installation has enrolled
    // that exact root. Its complete-archive digest uses exact bounded bulk
    // transport rather than one source dispatch per archive byte.
    let transport = TransportRecorder()
    var capturedAgain: [UInt8] = []
    guard
      let signer = authenticate(
        archive: fixture.archive, signature: fixture.signature,
        time: fixtureTime, enrolledRoot: capturedRoot, capturedRoot: &capturedAgain,
        recorder: transport)
    else {
      return XCTFail("valid hybrid chain and signatures must authenticate")
    }
    if case .tesseraRelease = signer {} else { XCTFail("wrong signer class") }
    XCTAssertEqual(capturedAgain, capturedRoot)
    XCTAssertGreaterThan(transport.bulkReads, 0)
    XCTAssertEqual(transport.byteReads, 0)
    XCTAssertLessThanOrEqual(transport.maximumBulkRead, 1024)
  }

  func testAuthenticationRefusesTamperingAndUntrustedEvidence() throws {
    let fixture = try fixtureData()
    var capturedRoot: [UInt8] = []
    _ = authenticate(
      archive: fixture.archive, signature: fixture.signature,
      time: fixtureTime, enrolledRoot: nil, capturedRoot: &capturedRoot)
    XCTAssertFalse(capturedRoot.isEmpty)

    func accepted(archive: Data, signature: Data, time: Int64) -> Bool {
      var captured: [UInt8] = []
      return authenticate(
        archive: archive, signature: signature, time: time,
        enrolledRoot: capturedRoot, capturedRoot: &captured) != nil
    }

    // One flipped bit anywhere in the signed archive changes the transcript.
    var badArchive = fixture.archive
    badArchive[24] ^= 1
    XCTAssertFalse(accepted(archive: badArchive, signature: fixture.signature, time: fixtureTime))

    // Flips in the chain object, the Ed25519 signature and the ML-DSA-65
    // signature are each fatal on their own.
    for offset in [16, fixture.signature.count - 3373, fixture.signature.count - 3309] {
      var badSignature = fixture.signature
      badSignature[offset] ^= 1
      XCTAssertFalse(
        accepted(archive: fixture.archive, signature: badSignature, time: fixtureTime),
        "flip at \(offset)")
    }

    // Time outside every certificate's validity window fails closed, as does
    // a chain whose root the platform never enrolled.
    XCTAssertFalse(accepted(archive: fixture.archive, signature: fixture.signature, time: .max))
    var wrongRoot = capturedRoot
    wrongRoot[0] ^= 1
    var captured: [UInt8] = []
    XCTAssertNil(
      authenticate(
        archive: fixture.archive, signature: fixture.signature,
        time: fixtureTime, enrolledRoot: wrongRoot, capturedRoot: &captured))
  }
}
