import TarwinSecurity
import XCTest

@testable import TarwinLoader

/// Sealed compile-service code is paged in through the same BLAKE3 tree as
/// image pages (Tarwin.md sections 7.4 and 25.3).
final class SealedCodePagingTests: XCTestCase {
  private let pageBytes: UInt64 = 4096
  private let size: UInt64 = 8192

  /// Chunk chaining values of the BLAKE3 test-vector input (byte i = i % 251).
  private func leaves(corrupt: Bool = false) -> [BlakeCv] {
    (0..<8).map { vectorLeaf(size, UInt64($0), corrupt).chain }
  }

  /// Proof for `chunk` in the eight-chunk tree over `leaves`, with the chunk
  /// itself hashed from `content`.
  private func proof(_ chunk: Int, leaves: [BlakeCv], corruptContent: Bool = false)
    -> ImageChunkProof
  {
    var proof = vectorLeaf(size, UInt64(chunk), corruptContent)
    let pairs = stride(from: 0, to: 8, by: 2).map { imageParentCv(leaves[$0], leaves[$0 + 1]) }
    let quads = [imageParentCv(pairs[0], pairs[1]), imageParentCv(pairs[2], pairs[3])]
    XCTAssertTrue(proof.sibling(leaves[chunk ^ 1]))
    XCTAssertTrue(proof.sibling(pairs[(chunk / 2) ^ 1]))
    XCTAssertTrue(proof.sibling(quads[(chunk / 4) ^ 1]))
    return proof
  }

  private func root() -> BlakeCv { proof(0, leaves: leaves()).chain }

  private func sealed(_ digest: Measurement256) -> SealedCodeObject {
    var role = CompileServiceRole()
    XCTAssertEqual(
      role.assign(
        process: 3, launchAuthority: true, signer: .release, systemProfile: true,
        certifiedInstallation: true, signerRevoked: false), .assigned)
    let holder = role.proof(for: 3)!
    var object = SealedCodeObject(
      id: 9, kind: .shippedTIR, architecture: .x64, pageCount: 2, creator: holder, role: role)!
    XCTAssertEqual(object.freeze(by: holder, role: role), .frozen)
    XCTAssertEqual(
      object.seal(
        by: holder, role: role, train: TarwinTrainVersion(year: 26, month: 12, week: 1)!,
        digest: digest) { _ in true }, .sealed)
    return object
  }

  func testTreeRootMatchesThePublishedBlake3Vector() {
    // BLAKE3 test_vectors.json, input length 8192, first 32 bytes.
    let expected: [UInt8] = [
      0xaa, 0xe7, 0x92, 0x48, 0x4c, 0x8e, 0xfe, 0x4f, 0x19, 0xe2, 0xca, 0x7d, 0x37, 0x1d, 0x8c,
      0x46, 0x7f, 0xfb, 0x10, 0x74, 0x8d, 0x8a, 0x5a, 0x1a, 0xe5, 0x79, 0x94, 0x8f, 0x71, 0x8a,
      0x2a, 0x63,
    ]
    let digest = sealedCodeDigest(root())
    var bytes: [UInt8] = []
    for word in [digest.w0, digest.w1, digest.w2, digest.w3] {
      withUnsafeBytes(of: word.littleEndian) { bytes.append(contentsOf: $0) }
    }
    XCTAssertEqual(bytes, expected)
    XCTAssertTrue(sealedCodeRoot(digest).matches(root()))
  }

  func testEveryPagePagesInWithItsOwnChunkProofs() {
    var object = sealed(sealedCodeDigest(root()))
    let good = leaves()
    for page in 0..<2 {
      let result = sealedCodePageIn(&object, page: UInt64(page)) { integrity in
        for chunk in (page * 4)..<(page * 4 + 4) {
          XCTAssertTrue(integrity.accept(self.proof(chunk, leaves: good)))
        }
      }
      XCTAssertEqual(result, .prepared)
    }
    XCTAssertEqual(object.state, .sealed)
  }

  func testPageOutsideTheObjectIsNotPagedIn() {
    var object = sealed(sealedCodeDigest(root()))
    var asked = false
    XCTAssertNil(sealedCodePageIn(&object, page: 2) { _ in asked = true })
    XCTAssertFalse(asked)
    XCTAssertEqual(object.state, .sealed)
  }

  func testIncompleteProofInvalidatesTheObject() {
    var object = sealed(sealedCodeDigest(root()))
    let good = leaves()
    let result = sealedCodePageIn(&object, page: 0) { integrity in
      for chunk in 0..<3 { _ = integrity.accept(self.proof(chunk, leaves: good)) }
    }
    XCTAssertEqual(result, .invalidated(.codeSignatureInvalid))
    XCTAssertEqual(object.state, .invalid)
  }

  func testAnotherPagesProofDoesNotVerifyThisPage() {
    var object = sealed(sealedCodeDigest(root()))
    let good = leaves()
    let result = sealedCodePageIn(&object, page: 0) { integrity in
      for chunk in 4..<8 { _ = integrity.accept(self.proof(chunk, leaves: good)) }
    }
    XCTAssertEqual(result, .invalidated(.codeSignatureInvalid))
  }

  func testPageTamperedAfterSealInvalidatesTheObjectForLaterPagesToo() {
    var object = sealed(sealedCodeDigest(root()))
    let good = leaves()
    // One flipped bit in the first chunk of the frame about to be mapped,
    // presented with the honest siblings.
    let result = sealedCodePageIn(&object, page: 0) { integrity in
      _ = integrity.accept(self.proof(0, leaves: good, corruptContent: true))
      for chunk in 1..<4 { _ = integrity.accept(self.proof(chunk, leaves: good)) }
    }
    XCTAssertEqual(result, .invalidated(.codeSignatureInvalid))
    XCTAssertEqual(object.state, .invalid)

    // The untouched second page is never published either.
    let later = sealedCodePageIn(&object, page: 1) { integrity in
      for chunk in 4..<8 { _ = integrity.accept(self.proof(chunk, leaves: good)) }
    }
    XCTAssertNotEqual(later, .prepared)
    XCTAssertEqual(
      object.mapExecutable(
        wanted: MappingRights(writable: false, executable: true, user: true), localDevice: true,
        targetSignedMask: 0, targetJobCeiling: 0), .notSealed)
  }

  func testAForgedTreeForTamperedContentDoesNotMatchTheSealedRoot() {
    var object = sealed(sealedCodeDigest(root()))
    // The attacker rebuilds every interior node over the tampered bytes.
    let forged = leaves(corrupt: true)
    let result = sealedCodePageIn(&object, page: 0) { integrity in
      for chunk in 0..<4 {
        _ = integrity.accept(self.proof(chunk, leaves: forged, corruptContent: true))
      }
    }
    XCTAssertEqual(result, .invalidated(.codeSignatureInvalid))
  }

  func testPageInCostDoesNotGrowWithEarlierPageIns() {
    var object = sealed(sealedCodeDigest(root()))
    let good = leaves()
    let proofs = (0..<8).map { proof($0, leaves: good) }
    func round(_ count: Int) -> Duration {
      ContinuousClock().measure {
        for index in 0..<count {
          let page = index & 1
          let result = sealedCodePageIn(&object, page: UInt64(page)) { integrity in
            for chunk in (page * 4)..<(page * 4 + 4) { _ = integrity.accept(proofs[chunk]) }
          }
          XCTAssertEqual(result, .prepared)
        }
      }
    }
    let early = round(20_000)
    for _ in 0..<10 { _ = round(20_000) }
    let late = round(20_000)
    XCTAssertLessThan(late, early * 4 + .milliseconds(50))
  }
}
