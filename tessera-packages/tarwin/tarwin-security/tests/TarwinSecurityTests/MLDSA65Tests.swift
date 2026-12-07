import Foundation
import XCTest

@testable import TarwinSecurity

final class MLDSA65Tests: XCTestCase {
  private func vector() throws -> (key: Data, message: Data, context: Data, signature: Data) {
    let url = try XCTUnwrap(Bundle.module.url(forResource: "acvp-43", withExtension: "json"))
    let fields = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: url))
    func field(_ name: String) throws -> Data {
      try XCTUnwrap(Data(base64Encoded: XCTUnwrap(fields[name])))
    }
    return (
      key: try field("pk"), message: try field("message"), context: try field("context"),
      signature: try field("signature"))
  }

  private func verify(
    key: Data, message: Data, context: Data, signature: Data, work: inout [Int32]
  ) -> Bool {
    key.withUnsafeBytes { key in
      message.withUnsafeBytes { message in
        context.withUnsafeBytes { context in
          signature.withUnsafeBytes { signature in
            work.withUnsafeMutableBufferPointer { work in
              verifyMLDSA65(
                key: key, message: message, context: context, signature: signature, work: work)
            }
          }
        }
      }
    }
  }

  func testShake256EmptyKnownAnswer() {
    var shake = Shake(256)
    shake.finish()
    var output = [UInt8](repeating: 0, count: 32)
    for i in 0..<32 { output[i] = shake.byte() }
    XCTAssertEqual(
      output,
      [
        0x46, 0xb9, 0xdd, 0x2b, 0x0b, 0xa8, 0x8d, 0x13,
        0x23, 0x3b, 0x3f, 0xeb, 0x74, 0x3e, 0xeb, 0x24,
        0x3f, 0xcd, 0x52, 0xea, 0x62, 0xb8, 0x1b, 0x82,
        0xb5, 0x0c, 0x27, 0x64, 0x6e, 0xd5, 0x76, 0x2f,
      ])
  }

  func testACVPSignatureVectorAndTampering() throws {
    let vector = try vector()
    var work = [Int32](repeating: 0, count: mldsa65VerificationWorkCount)
    XCTAssertTrue(verify(
      key: vector.key, message: vector.message, context: vector.context,
      signature: vector.signature, work: &work))
    XCTAssertFalse(verify(
      key: vector.key, message: vector.message, context: Data(), signature: vector.signature,
      work: &work))
    for position in [0, 48, 3248, 3308] {
      var tampered = vector.signature
      tampered[position] ^= 0xff
      XCTAssertFalse(verify(
        key: vector.key, message: vector.message, context: vector.context, signature: tampered,
        work: &work))
    }
    XCTAssertFalse(verify(
      key: vector.key, message: vector.message, context: vector.context,
      signature: vector.signature.dropLast(), work: &work))
    XCTAssertFalse(verify(
      key: vector.key, message: vector.message, context: vector.context + Data([0]),
      signature: vector.signature, work: &work))
  }

  func testRejectsMalformedSizesAndWorkspace() {
    let empty = UnsafeRawBufferPointer(start: nil, count: 0)
    var tooSmall = [Int32](repeating: 0, count: mldsa65VerificationWorkCount - 1)
    XCTAssertFalse(
      tooSmall.withUnsafeMutableBufferPointer {
        verifyMLDSA65(key: empty, message: empty, context: empty, signature: empty, work: $0)
      })
  }

  func testVerificationCostIsFixedPerImage() throws {
    let vector = try vector()
    var work = [Int32](repeating: 0, count: mldsa65VerificationWorkCount)
    let started = Date()
    for _ in 0..<12 {
      XCTAssertTrue(verify(
        key: vector.key, message: vector.message, context: vector.context,
        signature: vector.signature, work: &work))
    }
    XCTAssertLessThan(Date().timeIntervalSince(started), 8)
  }

  func testVerificationScratchCannotOverlapEvidence() throws {
    let vector = try vector()
    let backing = UnsafeMutableRawBufferPointer.allocate(
      byteCount: mldsa65VerificationWorkCount * 4, alignment: 16)
    defer { backing.deallocate() }
    backing.initializeMemory(as: UInt8.self, repeating: 0)
    vector.signature.withUnsafeBytes { backing.copyMemory(from: $0) }
    let overlappingSignature = UnsafeRawBufferPointer(
      start: backing.baseAddress, count: vector.signature.count)
    let work = UnsafeMutableBufferPointer<Int32>(
      start: backing.baseAddress?.assumingMemoryBound(to: Int32.self),
      count: mldsa65VerificationWorkCount)
    let result = vector.key.withUnsafeBytes { key in
      vector.message.withUnsafeBytes { message in
        vector.context.withUnsafeBytes { context in
          verifyMLDSA65(
            key: key, message: message, context: context,
            signature: overlappingSignature, work: work)
        }
      }
    }
    XCTAssertFalse(result)
    XCTAssertEqual(
      Data(bytes: backing.baseAddress!, count: vector.signature.count), vector.signature)
  }
}
