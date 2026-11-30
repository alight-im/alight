import Foundation
import KCore
import Tarboot
import TarwinLoader
import TarwinW0Verify
import XCTest

private struct TestSource: ByteSource {
  let bytes: [UInt8]
  func byteCount() -> UInt64 { UInt64(bytes.count) }
  func byteAt(_ offset: UInt64) -> UInt8 { bytes[Int(offset)] }
}

final class CertificateVerificationTests: XCTestCase {
  func testVerifiesRealQEMUCertificateChain() throws {
    let root = try XCTUnwrap(Bundle.module.resourceURL)
    let archiveData = try Data(contentsOf: root.appendingPathComponent("SignedAArch64/BOOT.TIR"))
    let archiveBytes = [UInt8](archiveData)
    let member = findBootMember(
      TestSource(bytes: archiveBytes), name: TestSource(bytes: Array("kernel".utf8)))
    XCTAssertTrue(member.validArchive)
    XCTAssertTrue(member.found)
    XCTAssertEqual(member.compression, 0)
    let kernel = archiveData[Int(member.offset)..<Int(member.offset + member.size)]
    var hashes = [BlakeCv](repeating: .init(w0: 0, w1: 0, w2: 0, w3: 0,
      w4: 0, w5: 0, w6: 0, w7: 0), count: 54)
    var polynomials = [Int32](repeating: 0, count: 2048)
    try kernel.withUnsafeBytes { file in
      let image = try XCTUnwrap(hashes.withUnsafeMutableBufferPointer {
        inspectW0SigningCandidate(
          file, machine: 183, train: (26, 11, 1), tir: (26, 11, 2),
          addressLimit: 1 << 32, scratch: $0)
      })
      let signatureRange = try XCTUnwrap(image.notes.signature)
      let signature = UnsafeRawBufferPointer(rebasing: file[signatureRange])
      let envelope = try XCTUnwrap(HybridEnvelope(signature, descriptor: 0..<signature.count))
      let chain = UnsafeRawBufferPointer(rebasing: signature[envelope.chain])
      var edSubject = [UInt8](repeating: 0, count: chain.count)
      var mlSubject = [UInt8](repeating: 0, count: chain.count)
      var workA = [UInt8](repeating: 0, count: chain.count)
      var workB = [UInt8](repeating: 0, count: chain.count)
      var calls = 0
      let valid = edSubject.withUnsafeMutableBytes { ed in
        mlSubject.withUnsafeMutableBytes { ml in
          workA.withUnsafeMutableBytes { a in
            workB.withUnsafeMutableBytes { b in
              polynomials.withUnsafeMutableBufferPointer { work in
                validateCertificateChainSignatures(
                  chain, ed25519LeafSubject: ed, mldsa65LeafSubject: ml,
                  workA: a, workB: b
                ) { obligation in
                  calls += 1
                  return verifyCertificateSignature(obligation, work: work)
                }
              }
            }
          }
        }
      }
      XCTAssertTrue(valid)
      XCTAssertEqual(calls, 4)
    }
  }
}
