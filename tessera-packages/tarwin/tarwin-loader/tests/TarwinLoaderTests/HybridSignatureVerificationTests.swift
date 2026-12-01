import Foundation
import TarwinLoader
import XCTest

final class HybridSignatureVerificationTests: XCTestCase {
  private func fixture() throws -> (message: Data, envelope: Data, keys: Data) {
    let root = try XCTUnwrap(Bundle.module.resourceURL)
      .appendingPathComponent("Fixtures/SignedAArch64")
    let archive = try Data(contentsOf: root.appendingPathComponent("BOOT.TIR"))
    var hashes = [BlakeCv](
      repeating: .init(w0: 0, w1: 0, w2: 0, w3: 0, w4: 0, w5: 0, w6: 0, w7: 0), count: 54)
    let digest = try XCTUnwrap(archive.withUnsafeBytes { bytes in
      hashes.withUnsafeMutableBufferPointer { bootSetDigest(bytes, scratch: $0) }
    })
    var message = Data("Tarwin boot set v1\0".utf8)
    for word in [digest.w0, digest.w1, digest.w2, digest.w3, digest.w4, digest.w5, digest.w6, digest.w7] {
      withUnsafeBytes(of: word.littleEndian) { message.append(contentsOf: $0) }
    }
    return (
      message: message,
      envelope: try Data(contentsOf: root.appendingPathComponent("BOOT.SIG")),
      keys: try Data(contentsOf: root.appendingPathComponent("test-enrollment.pub")))
  }

  private func verify(
    message: Data, envelope: Data, keys: Data, workspace: Int = 2048
  ) -> HybridSignatureVerificationResult {
    var work = [Int32](repeating: 0, count: max(workspace, 1))
    return message.withUnsafeBytes { message in
      envelope.withUnsafeBytes { envelope in
        keys.withUnsafeBytes { keys in
          work.withUnsafeMutableBufferPointer { work in
            hybridSignatureVerification(
              message: message, envelope: envelope,
              ed25519Key: .init(rebasing: keys[52..<84]),
              mldsa65Key: .init(rebasing: keys[84..<2036]),
              work: .init(start: work.baseAddress, count: workspace))
          }
        }
      }
    }
  }

  func testPinnedHybridSignaturesAndMalformedInputs() throws {
    let fixture = try fixture()
    XCTAssertEqual(
      verify(message: fixture.message, envelope: fixture.envelope, keys: fixture.keys), .valid)
    XCTAssertEqual(verify(message: Data(), envelope: Data(), keys: fixture.keys), .invalid)
    XCTAssertEqual(
      verify(message: fixture.message, envelope: fixture.envelope, keys: fixture.keys, workspace: 0),
      .invalid)

    var changedMessage = fixture.message
    changedMessage[0] ^= 1
    XCTAssertEqual(
      verify(message: changedMessage, envelope: fixture.envelope, keys: fixture.keys),
      .signatureInvalid)

    var wrongKey = fixture.keys
    wrongKey[84] ^= 1
    XCTAssertEqual(
      verify(message: fixture.message, envelope: fixture.envelope, keys: wrongKey),
      .signatureInvalid)

    var changedSignature = fixture.envelope
    changedSignature[changedSignature.count - 1] ^= 1
    XCTAssertEqual(
      verify(message: fixture.message, envelope: changedSignature, keys: fixture.keys),
      .signatureInvalid)
  }

  func testVerificationCostIsFixedPerImage() throws {
    let fixture = try fixture()
    let started = Date()
    for _ in 0..<4 {
      XCTAssertEqual(
        verify(message: fixture.message, envelope: fixture.envelope, keys: fixture.keys), .valid)
    }
    XCTAssertLessThan(Date().timeIntervalSince(started), 4)
  }
}
