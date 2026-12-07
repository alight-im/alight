import Foundation
import KCore
@testable import Tarboot
import TarwinSecurity
import XCTest

/// Section 7.1 note 2 on the kernel image of the recorded signed boot set:
/// the image was signed by tarwin-loader's signer, so admitting it here is
/// parity between the boot half's verifier and the reference producer.
final class KernelImageAuthenticationTests: XCTestCase {
  private struct Source: ByteSource {
    let bytes: UnsafeRawBufferPointer
    func byteCount() -> UInt64 { UInt64(bytes.count) }
    func byteAt(_ offset: UInt64) -> UInt8 { bytes[Int(offset)] }
  }

  private struct Name: ByteSource {
    let text: [UInt8]
    func byteCount() -> UInt64 { UInt64(text.count) }
    func byteAt(_ offset: UInt64) -> UInt8 { text[Int(offset)] }
  }

  private let fixtureTime: Int64 = 1_796_510_602

  private func memberImage(_ path: String) throws -> [UInt8] {
    let root = try XCTUnwrap(Bundle.module.resourceURL)
    let archive = [UInt8](
      try Data(contentsOf: root.appendingPathComponent("SignedBootSet/BOOT.TIR")))
    return try archive.withUnsafeBytes { bytes in
      let member = findBootMember(Source(bytes: bytes), name: Name(text: Array(path.utf8)))
      try XCTSkipUnless(member.validArchive && member.found && member.compression == 0)
      return Array(bytes[Int(member.offset)..<Int(member.offset + member.stored)])
    }
  }

  private func kernelImage() throws -> [UInt8] {
    try memberImage("kernel")
  }

  private func revocations(revoking build: [UInt8]? = nil) -> [UInt8] {
    // Canonical TRV1 wire: train 26.11.1, then build and serial entry counts.
    var bytes = [UInt8](repeating: 0, count: 20)
    bytes.replaceSubrange(0..<7, with: [0x54, 0x52, 0x56, 0x31, 26, 11, 1])
    if let build {
      bytes[8] = 1
      bytes.append(contentsOf: build)
    }
    return bytes
  }

  private enum Outcome: Equatable {
    case notInspectable
    case refused
    case signed(release: Bool)
  }

  private func authenticate(
    _ kernel: [UInt8], time: Int64, enrolledRoot: [UInt8]?,
    capturedRoot: inout [UInt8], revocationBytes: [UInt8]? = nil,
    shortTranscript: Bool = false, requiresEntry: Bool = true
  ) -> Outcome {
    var outcome = Outcome.notInspectable
    let list = revocationBytes ?? revocations()
    kernel.withUnsafeBytes { bytes in
      var inspected: InspectedImage?
      for machine in [ElfMachine.aarch64, ElfMachine.x64, ElfMachine.rv64] where inspected == nil {
        inspected = inspectELF(
          bytes, target: machine, addressLimit: 1 << 40, finalized: false, requiresEntry: requiresEntry)
      }
      guard let image = inspected,
        let sizes = bootKernelAuthenticationBufferSizes(kernel: bytes, notes: image.notes),
        let transcriptBytes = bootKernelSigningTranscriptBytes(kernel: bytes, notes: image.notes)
      else { return }
      list.withUnsafeBytes { listBytes in
        guard let wire = RevocationWireList(listBytes) else { return }
        var edCert = [UInt8](repeating: 0, count: sizes.ed25519LeafCertificateBytes)
        var mlCert = [UInt8](repeating: 0, count: sizes.mldsa65LeafCertificateBytes)
        var rootCert = [UInt8](repeating: 0, count: sizes.rootCertificateBytes)
        var edSubject = [UInt8](repeating: 0, count: sizes.ed25519LeafSubjectBytes)
        var mlSubject = [UInt8](repeating: 0, count: sizes.mldsa65LeafSubjectBytes)
        var workA = [UInt8](repeating: 0, count: sizes.chainWorkBytes)
        var workB = [UInt8](repeating: 0, count: sizes.chainWorkBytes)
        var mldsaWork = [Int32](repeating: 0, count: 2048)
        var transcript = [UInt8](
          repeating: 0, count: shortTranscript ? transcriptBytes - 1 : transcriptBytes)
        var digestScratch = BootBlake3Scratch()
        let signer = transcript.withUnsafeMutableBytes { transcriptBuffer in
          edCert.withUnsafeMutableBytes { edCertBuffer in
            mlCert.withUnsafeMutableBytes { mlCertBuffer in
              rootCert.withUnsafeMutableBytes { rootCertBuffer in
                edSubject.withUnsafeMutableBytes { edSubjectBuffer in
                  mlSubject.withUnsafeMutableBytes { mlSubjectBuffer in
                    workA.withUnsafeMutableBytes { workABuffer in
                      workB.withUnsafeMutableBytes { workBBuffer in
                        mldsaWork.withUnsafeMutableBufferPointer { mldsaBuffer in
                          authenticateBootKernelImage(
                            kernel: bytes, notes: image.notes, revocations: wire, at: time,
                            transcriptScratch: transcriptBuffer,
                            digestScratch: &digestScratch,
                            workspace: BootSignatureAuthenticationWorkspace(
                              ed25519LeafCertificate: edCertBuffer,
                              mldsa65LeafCertificate: mlCertBuffer,
                              rootCertificate: rootCertBuffer,
                              ed25519LeafSubject: edSubjectBuffer,
                              mldsa65LeafSubject: mlSubjectBuffer,
                              chainWorkA: workABuffer, chainWorkB: workBBuffer,
                              mldsaWork: mldsaBuffer)
                          ) { root in
                            capturedRoot = Array(root)
                            guard let enrolledRoot, enrolledRoot == Array(root) else { return nil }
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
        if let signer {
          if case .tesseraRelease = signer { outcome = .signed(release: true) }
          else { outcome = .signed(release: false) }
        } else {
          outcome = .refused
        }
      }
    }
    return outcome
  }

  func testSignedKernelImageAuthenticatesOnlyAgainstItsEnrolledRoot() throws {
    let kernel = try kernelImage()
    var root: [UInt8] = []
    XCTAssertEqual(
      authenticate(kernel, time: fixtureTime, enrolledRoot: nil, capturedRoot: &root), .refused)
    XCTAssertFalse(root.isEmpty, "the build identifier must match before the chain is consulted")

    var again: [UInt8] = []
    XCTAssertEqual(
      authenticate(kernel, time: fixtureTime, enrolledRoot: root, capturedRoot: &again),
      .signed(release: true))
    XCTAssertEqual(again, root)
  }

  func testKernelImageTamperingExpiryRevocationAndShortScratchAreRefused() throws {
    let kernel = try kernelImage()
    var root: [UInt8] = []
    _ = authenticate(kernel, time: fixtureTime, enrolledRoot: nil, capturedRoot: &root)
    XCTAssertFalse(root.isEmpty)
    var ignored: [UInt8] = []

    // A flipped bit in the last byte of the image (outside every note the
    // layout inspection reads) breaks the build identifier; the trust store
    // is never asked.
    var tampered = kernel
    tampered[tampered.count - 1] ^= 1
    var asked: [UInt8] = []
    let tamperedOutcome = authenticate(
      tampered, time: fixtureTime, enrolledRoot: root, capturedRoot: &asked)
    XCTAssertNotEqual(tamperedOutcome, .signed(release: true))
    XCTAssertTrue(asked.isEmpty)

    // Outside the chain's validity, or with the kernel's own build
    // identifier on the revocation list, the valid signature does not admit.
    XCTAssertEqual(
      authenticate(kernel, time: .max, enrolledRoot: root, capturedRoot: &ignored), .refused)
    let identifier: [UInt8] = kernel.withUnsafeBytes { bytes in
      for machine in [ElfMachine.aarch64, ElfMachine.x64, ElfMachine.rv64] {
        if let image = inspectELF(
          bytes, target: machine, addressLimit: 1 << 40, finalized: false, requiresEntry: true),
          let range = image.notes.buildID
        {
          return Array(bytes[range])
        }
      }
      return []
    }
    XCTAssertEqual(identifier.count, 32)
    let revoking = revocations(revoking: identifier)
    revoking.withUnsafeBytes { bytes in
      XCTAssertNotNil(RevocationWireList(bytes))
    }
    XCTAssertEqual(
      authenticate(
        kernel, time: fixtureTime, enrolledRoot: root, capturedRoot: &ignored,
        revocationBytes: revoking),
      .refused)

    // Scratch one byte short of the transcript writes nothing and refuses.
    XCTAssertEqual(
      authenticate(
        kernel, time: fixtureTime, enrolledRoot: root, capturedRoot: &ignored,
        shortTranscript: true),
      .refused)
  }


  func testEverySignedEarlyBootImageAuthenticatesAgainstItsEnrolledRoot() throws {
    let kernel = try kernelImage()
    var releaseRoot: [UInt8] = []
    _ = authenticate(kernel, time: fixtureTime, enrolledRoot: nil, capturedRoot: &releaseRoot)
    XCTAssertFalse(releaseRoot.isEmpty)

    for (path, requiresEntry) in [
      ("tessera.init", true), ("devicekit.manager", true), ("LibTessera", false),
      ("drivers/nvme", true), ("drivers/ufs", true),
    ] {
      let image = try memberImage(path)
      var captured: [UInt8] = []
      XCTAssertEqual(
        authenticate(
          image, time: fixtureTime, enrolledRoot: releaseRoot, capturedRoot: &captured,
          requiresEntry: requiresEntry),
        .signed(release: true), path)
      XCTAssertEqual(captured, releaseRoot, path)
    }
  }

  func testKernelImageAuthenticationBenchmark() throws {
    let kernel = try kernelImage()
    var root: [UInt8] = []
    _ = authenticate(kernel, time: fixtureTime, enrolledRoot: nil, capturedRoot: &root)
    let rounds = 5
    let start = Date()
    for _ in 0..<rounds {
      var again: [UInt8] = []
      XCTAssertEqual(
        authenticate(kernel, time: fixtureTime, enrolledRoot: root, capturedRoot: &again),
        .signed(release: true))
    }
    let each = Date().timeIntervalSince(start) / Double(rounds)
    print("kernel image authentication: \(kernel.count) bytes, \(each * 1000) ms each")
  }
}
