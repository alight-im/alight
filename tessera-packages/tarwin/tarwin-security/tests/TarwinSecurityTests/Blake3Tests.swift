import XCTest

@testable import TarwinSecurity

// Behavior tests of the kernel BLAKE3 build-identifier primitive and the
// per-chunk page-in proofs of Tarwin.md section 25.3 rule 2 (decision
// SE-102): parity with the independent BLAKE3 reference vectors, identical
// output however the input bytes are split across fills, positive proof of
// every chunk and page, and the exact false result for every way bytes,
// chaining values or geometry can be wrong.

final class Blake3Tests: XCTestCase {

  // The reference test input pattern of the public BLAKE3 vectors.
  private func patternBytes(_ count: Int) -> [UInt8] {
    (0..<count).map { UInt8(truncatingIfNeeded: $0 % 251) }
  }

  private func digestHex(_ digest: InlineArray<32, UInt8>) -> String {
    var hex = ""
    for index in 0..<32 {
      hex += String(format: "%02x", digest[index])
    }
    return hex
  }

  // Digests produced by the independent reference implementation of the
  // public BLAKE3 specification over the standard pattern input. These are
  // wire-contract behavior: a kernel that computes a different tree hash
  // verifies different build identifiers than every other implementation.
  private let vectors: [(Int, String)] = [
    (0, "af1349b9f5f9a1a6a0404dea36dcc9499bcb25c9adc112b7cc9a93cae41f3262"),
    (1, "2d3adedff11b61f14c886e35afa036736dcd87a74d27b5c1510225d0f592e213"),
    (2, "7b7015bb92cf0b318037702a6cdd81dee41224f734684c2c122cd6359cb1ee63"),
    (3, "e1be4d7a8ab5560aa4199eea339849ba8e293d55ca0a81006726d184519e647f"),
    (4, "f30f5ab28fe047904037f77b6da4fea1e27241c5d132638d8bedce9d40494f32"),
    (5, "b40b44dfd97e7a84a996a91af8b85188c66c126940ba7aad2e7ae6b385402aa2"),
    (6, "06c4e8ffb6872fad96f9aaca5eee1553eb62aed0ad7198cef42e87f6a616c844"),
    (7, "3f8770f387faad08faa9d8414e9f449ac68e6ff0417f673f602a646a891419fe"),
    (8, "2351207d04fc16ade43ccab08600939c7c1fa70a5c0aaca76063d04c3228eaeb"),
    (63, "e9bc37a594daad83be9470df7f7b3798297c3d834ce80ba85d6e207627b7db7b"),
    (64, "4eed7141ea4a5cd4b788606bd23f46e212af9cacebacdc7d1f4c6dc7f2511b98"),
    (65, "de1e5fa0be70df6d2be8fffd0e99ceaa8eb6e8c93a63f2d8d1c30ecb6b263dee"),
    (127, "d81293fda863f008c09e92fc382a81f5a0b4a1251cba1634016a0f86a6bd640d"),
    (128, "f17e570564b26578c33bb7f44643f539624b05df1a76c81f30acd548c44b45ef"),
    (129, "683aaae9f3c5ba37eaaf072aed0f9e30bac0865137bae68b1fde4ca2aebdcb12"),
    (1023, "10108970eeda3eb932baac1428c7a2163b0e924c9a9e25b35bba72b28f70bd11"),
    (1024, "42214739f095a406f3fc83deb889744ac00df831c10daa55189b5d121c855af7"),
    (1025, "d00278ae47eb27b34faecf67b4fe263f82d5412916c1ffd97c8cb7fb814b8444"),
    (2048, "e776b6028c7cd22a4d0ba182a8bf62205d2ef576467e838ed6f2529b85fba24a"),
    (2049, "5f4d72f40d7a5f82b15ca2b2e44b1de3c2ef86c426c95c1af0b6879522563030"),
    (3072, "b98cb0ff3623be03326b373de6b9095218513e64f1ee2edd2525c7ad1e5cffd2"),
    (3073, "7124b49501012f81cc7f11ca069ec9226cecb8a2c850cfe644e327d22d3e1cd3"),
    (4096, "015094013f57a5277b59d8475c0501042c0b642e531b0a1c8f58d2163229e969"),
    (4097, "9b4052b38f1c5fc8b1f9ff7ac7b27cd242487b3d890d15c96a1c25b8aa0fb995"),
    (5120, "9cadc15fed8b5d854562b26a9536d9707cadeda9b143978f319ab34230535833"),
    (6144, "3e2e5b74e048f3add6d21faab3f83aa44d3b2278afb83b80b3c35164ebeca205"),
    (10240, "dccc225642830d32489c56d1e65478fb790324dc9ebbcc0de9aaa64944e6fe7e"),
  ]

  func testBuildIdentifierMatchesReferenceVectors() {
    for (length, expected) in vectors {
      let bytes = patternBytes(length)
      let digest = bytes.withUnsafeBytes { blake3Digest(of: $0) }
      XCTAssertNotNil(digest, "length \(length)")
      if let digest {
        XCTAssertEqual(digestHex(digest), expected, "length \(length)")
      }
    }
  }

  func testStreamOutputDoesNotDependOnFillSplitting() {
    // One logical input stream is one digest however the caller splits the
    // fills: whole, one byte at a time, odd sizes and exactly chunk-sized
    // pieces agree.
    for (length, expected) in vectors {
      let bytes = patternBytes(length)
      for split in [1, 7, 64, 1023, 1024, 4097] {
        var stream = Blake3Stream()
        var position = 0
        while position < bytes.count {
          let count = min(split, bytes.count - position)
          bytes[position..<position + count].withUnsafeBytes { piece in
            XCTAssertTrue(stream.append(piece))
          }
          position += count
        }
        guard let digest = stream.finish() else {
          XCTFail("length \(length) split \(split)")
          continue
        }
        XCTAssertEqual(digestHex(digest), expected, "length \(length) split \(split)")
      }
    }
  }

  func testFinishedOrFailedStreamNeverProducesASecondDigest() {
    var bytes = patternBytes(100)
    var stream = bytes.withUnsafeBytes { buffer -> Blake3Stream in
      var stream = Blake3Stream()
      XCTAssertTrue(stream.append(buffer))
      return stream
    }
    XCTAssertNotNil(stream.finish())
    XCTAssertNil(stream.finish())
    let refused = bytes.withUnsafeBytes { stream.append($0) }
    XCTAssertFalse(refused)
  }

  // MARK: - Per-chunk proofs

  private func proveAll(
    _ bytes: [UInt8], chunkCount: UInt64
  ) -> [Blake3ChunkProof] {
    var proofs: [Blake3ChunkProof] = []
    for index in 0..<chunkCount {
      guard
        let proof = bytes.withUnsafeBytes({ buffer in
          blake3ProveChunk(
            chunkIndex: index, imageLength: UInt64(bytes.count),
            byteAt: { buffer[Int($0)] })
        })
      else {
        XCTFail("proof generation failed for chunk \(index)")
        continue
      }
      proofs.append(proof)
    }
    return proofs
  }

  private func chunkBytes(_ bytes: [UInt8], _ index: UInt64) -> ArraySlice<UInt8> {
    let start = Int(index) * 1024
    let end = min(start + 1024, bytes.count)
    return bytes[start..<end]
  }

  func testEveryChunkProvesAcrossTreeShapes() {
    for length in [1, 1024, 1025, 2048, 3073, 4096, 5120, 10240] {
      let bytes = patternBytes(length)
      let chunkCount = blake3ChunkCount(forImageLength: UInt64(length))
      guard
        let identifier = bytes.withUnsafeBytes({ blake3Digest(of: $0) })
      else {
        XCTFail("digest failed for length \(length)")
        continue
      }
      let proofs = proveAll(bytes, chunkCount: chunkCount)
      XCTAssertEqual(UInt64(proofs.count), chunkCount)
      withUnsafeBytes(of: identifier) { id in
        for index in 0..<chunkCount {
          var chunk = Array(chunkBytes(bytes, index))
          let verified = chunk.withUnsafeMutableBytes { chunk in
            blake3VerifyChunk(
              chunkBytes: .init(start: chunk.baseAddress, count: chunk.count),
              chunkIndex: index, chunkCount: chunkCount,
              proof: proofs[Int(index)], buildIdentifier: id)
          }
          XCTAssertTrue(verified, "length \(length) chunk \(index)")
        }
      }
    }
  }

  func testEmptyImageSingleChunkProves() {
    let bytes: [UInt8] = []
    let chunkCount = blake3ChunkCount(forImageLength: 0)
    XCTAssertEqual(chunkCount, 1)
    let identifier = bytes.withUnsafeBytes { blake3Digest(of: $0) }
    XCTAssertNotNil(identifier)
    guard
      let proof = bytes.withUnsafeBytes({ buffer in
        blake3ProveChunk(
          chunkIndex: 0, imageLength: 0, byteAt: { buffer[Int($0)] })
      }),
      let identifier
    else {
      XCTFail("empty image proof or digest missing")
      return
    }
    XCTAssertEqual(proof.depth, 0)
    let verified = withUnsafeBytes(of: identifier) { id in
      blake3VerifyChunk(
        chunkBytes: .init(start: nil, count: 0), chunkIndex: 0, chunkCount: 1,
        proof: proof, buildIdentifier: id)
    }
    XCTAssertTrue(verified)
  }

  func testChangedImageByteNeverProves() {
    let length = 4097
    var bytes = patternBytes(length)
    let chunkCount = blake3ChunkCount(forImageLength: UInt64(length))
    guard let identifier = bytes.withUnsafeBytes({ blake3Digest(of: $0) })
    else { return XCTFail("digest missing") }
    let proofs = proveAll(bytes, chunkCount: chunkCount)
    // Flip one bit in the first byte of chunk 1; its proof must now fail
    // while a neighbor chunk still proves.
    bytes[1024] ^= 0x01
    withUnsafeBytes(of: identifier) { id in
      var chunk = Array(chunkBytes(bytes, 1))
      let corrupted = chunk.withUnsafeMutableBytes { chunk in
        blake3VerifyChunk(
          chunkBytes: .init(start: chunk.baseAddress, count: chunk.count),
          chunkIndex: 1, chunkCount: chunkCount,
          proof: proofs[1], buildIdentifier: id)
      }
      XCTAssertFalse(corrupted)
      var neighbor = Array(chunkBytes(bytes, 0))
      let intact = neighbor.withUnsafeMutableBytes { chunk in
        blake3VerifyChunk(
          chunkBytes: .init(start: chunk.baseAddress, count: chunk.count),
          chunkIndex: 0, chunkCount: chunkCount,
          proof: proofs[0], buildIdentifier: id)
      }
      XCTAssertTrue(intact)
    }
  }

  func testWrongProofShapeOrBytesNeverProve() {
    let length = 4097
    let bytes = patternBytes(length)
    let chunkCount = blake3ChunkCount(forImageLength: UInt64(length))
    guard let identifier = bytes.withUnsafeBytes({ blake3Digest(of: $0) })
    else { return XCTFail("digest missing") }
    let proofs = proveAll(bytes, chunkCount: chunkCount)
    withUnsafeBytes(of: identifier) { id in
      var chunk = Array(chunkBytes(bytes, 2))
      chunk.withUnsafeMutableBytes { chunk in
        let bytes = UnsafeRawBufferPointer(
          start: chunk.baseAddress, count: chunk.count)
        // A proof of the wrong depth is refused as malformed shape.
        var shallow = proofs[2]
        shallow.depth -= 1
        XCTAssertFalse(
          blake3VerifyChunk(
            chunkBytes: bytes, chunkIndex: 2, chunkCount: chunkCount,
            proof: shallow, buildIdentifier: id))
        // One flipped sibling chaining-value bit never proves.
        var damaged = proofs[2]
        damaged.siblings[0].w0 ^= 1
        XCTAssertFalse(
          blake3VerifyChunk(
            chunkBytes: bytes, chunkIndex: 2, chunkCount: chunkCount,
            proof: damaged, buildIdentifier: id))
        // The proof of a different chunk never proves this one.
        XCTAssertFalse(
          blake3VerifyChunk(
            chunkBytes: bytes, chunkIndex: 2, chunkCount: chunkCount,
            proof: proofs[1], buildIdentifier: id))
        // A truncated or padded chunk is not the chunk the tree commits to.
        XCTAssertFalse(
          blake3VerifyChunk(
            chunkBytes: .init(start: chunk.baseAddress, count: chunk.count - 1),
            chunkIndex: 2, chunkCount: chunkCount,
            proof: proofs[2], buildIdentifier: id))
        // A short build identifier is malformed shape, never a near match.
        XCTAssertFalse(
          blake3VerifyChunk(
            chunkBytes: bytes, chunkIndex: 2, chunkCount: chunkCount,
            proof: proofs[2], buildIdentifier: .init(start: id.baseAddress, count: 31)))
        // A chunk index outside the image never proves.
        XCTAssertFalse(
          blake3VerifyChunk(
            chunkBytes: bytes, chunkIndex: chunkCount, chunkCount: chunkCount,
            proof: proofs[2], buildIdentifier: id))
      }
    }
    // Proof generation outside the image produces nothing.
    let outside = bytes.withUnsafeBytes { buffer in
      blake3ProveChunk(
        chunkIndex: chunkCount, imageLength: UInt64(length),
        byteAt: { buffer[Int($0)] })
    }
    XCTAssertNil(outside)
  }

  func testHugeMalformedChunkGeometryIsRefusedInBoundedWork() {
    // A caller-supplied chunk count with the high bit set is malformed shape.
    // It must take the same bounded refusal path as any other wrong geometry,
    // never send the tree-split calculation into an overflowing power probe.
    let bytes = patternBytes(1024)
    var identifier = InlineArray<32, UInt8>(repeating: 0)
    let proof = Blake3ChunkProof()
    bytes.withUnsafeBytes { chunk in
      withUnsafeBytes(of: &identifier) { id in
        XCTAssertFalse(
          blake3VerifyChunk(
            chunkBytes: chunk, chunkIndex: 0, chunkCount: UInt64.max,
            proof: proof, buildIdentifier: id))
      }
    }
  }

  // MARK: - Page-in composition

  func testPageVerificationComposesWithCodeImagePager() {
    // A 4096-byte page covers four chunks. The pager verifies exactly the
    // page being paged in; a page whose bytes no longer match the build the
    // identifier commits to terminates the process with the mandated cause,
    // exactly once, and never executes or retries a page of the image.
    let pageSize = 4096
    let pageCount = 3
    var bytes = patternBytes(pageSize * pageCount)
    let chunkCount = blake3ChunkCount(forImageLength: UInt64(bytes.count))
    guard let identifier = bytes.withUnsafeBytes({ blake3Digest(of: $0) })
    else { return XCTFail("digest missing") }
    let proofs = proveAll(bytes, chunkCount: chunkCount)

    var pager = CodeImagePager(
      pageCount: UInt64(pageCount), loaderAuthenticationValid: true,
      signerPolicyValid: true)
    XCTAssertNotNil(pager)
    XCTAssertEqual(pager?.sealExecutable(), true)
    guard var pager else { return }

    let verify: (UInt64) -> Bool = { pageIndex in
      let pageStart = Int(pageIndex) * pageSize
      let firstChunk = UInt64(pageStart / 1024)
      return bytes[pageStart..<pageStart + pageSize].withUnsafeBytes { page in
        withUnsafeBytes(of: identifier) { id in
          blake3VerifyPage(
            pageBytes: page, firstChunk: firstChunk, chunkCount: chunkCount,
            buildIdentifier: id,
            proofForChunk: { proofs[Int($0)] })
        }
      }
    }

    // Intact pages prepare for execution on every page-in.
    for page in 0..<UInt64(pageCount) {
      XCTAssertEqual(pager.pageIn(page, verifyPage: verify), .prepared)
    }

    // The image changes on storage after loading: the page that changed is
    // detected exactly at that page, never at an intact neighbor first.
    bytes[2048] ^= 0x40
    XCTAssertEqual(
      pager.pageIn(0, verifyPage: verify), .invalidated(.codeSignatureInvalid))
    XCTAssertEqual(pager.pageIn(1, verifyPage: verify), .alreadyInvalid)
    XCTAssertEqual(pager.pageIn(2, verifyPage: verify), .alreadyInvalid)
  }

  func testPageVerificationRefusesMalformedGeometry() {
    let bytes = patternBytes(4096)
    let chunkCount = blake3ChunkCount(forImageLength: UInt64(bytes.count))
    guard let identifier = bytes.withUnsafeBytes({ blake3Digest(of: $0) })
    else { return XCTFail("digest missing") }
    let proofs = proveAll(bytes, chunkCount: chunkCount)
    bytes.withUnsafeBytes { page in
      withUnsafeBytes(of: identifier) { id in
        // Positive control.
        XCTAssertTrue(
          blake3VerifyPage(
            pageBytes: page, firstChunk: 0, chunkCount: chunkCount,
            buildIdentifier: id, proofForChunk: { proofs[Int($0)] }))
        // A missing proof never verifies.
        XCTAssertFalse(
          blake3VerifyPage(
            pageBytes: page, firstChunk: 0, chunkCount: chunkCount,
            buildIdentifier: id, proofForChunk: { _ in nil }))
        // A page range that would leave the image never verifies.
        XCTAssertFalse(
          blake3VerifyPage(
            pageBytes: page, firstChunk: 2, chunkCount: chunkCount,
            buildIdentifier: id, proofForChunk: { proofs[Int($0)] }))
        // An empty page carries no code and never verifies.
        XCTAssertFalse(
          blake3VerifyPage(
            pageBytes: .init(start: nil, count: 0), firstChunk: 0,
            chunkCount: chunkCount,
            buildIdentifier: id, proofForChunk: { proofs[Int($0)] }))
      }
    }
  }

  func testPartialFinalChunkProvesAtItsExactLength() {
    // 1025 bytes: a full first chunk and a one-byte final chunk. The final
    // chunk's length is inside its compression, so only exactly one byte
    // proves.
    let bytes = patternBytes(1025)
    let chunkCount = blake3ChunkCount(forImageLength: UInt64(bytes.count))
    XCTAssertEqual(chunkCount, 2)
    guard let identifier = bytes.withUnsafeBytes({ blake3Digest(of: $0) })
    else { return XCTFail("digest missing") }
    let proofs = proveAll(bytes, chunkCount: chunkCount)
    withUnsafeBytes(of: identifier) { id in
      bytes[1024..<1025].withUnsafeBytes { last in
        XCTAssertTrue(
          blake3VerifyChunk(
            chunkBytes: last, chunkIndex: 1, chunkCount: chunkCount,
            proof: proofs[1], buildIdentifier: id))
        // Zero bytes is not the final chunk of a 1025-byte image.
        XCTAssertFalse(
          blake3VerifyChunk(
            chunkBytes: .init(start: last.baseAddress, count: 0),
            chunkIndex: 1, chunkCount: chunkCount,
            proof: proofs[1], buildIdentifier: id))
      }
    }
  }

  // MARK: - Loader-kept chaining-value tables

  private func zeroCV() -> Blake3CV {
    Blake3CV(w0: 0, w1: 0, w2: 0, w3: 0, w4: 0, w5: 0, w6: 0, w7: 0)
  }

  private func fillChainTable(backing: inout [Blake3CV], bytes: [UInt8]) -> Bool {
    backing.withUnsafeMutableBufferPointer { output in
      bytes.withUnsafeBytes { image in
        blake3FillChainTable(
          into: output, imageLength: UInt64(bytes.count), byteAt: { image[Int($0)] })
      }
    }
  }

  func testChainTableGeometryIsExact() {
    XCTAssertEqual(blake3ChainTableNodeCount(forChunkCount: 1), 1)
    XCTAssertEqual(blake3ChainTableNodeCount(forChunkCount: 2), 3)
    XCTAssertEqual(blake3ChainTableNodeCount(forChunkCount: 3), 5)
    XCTAssertEqual(blake3ChainTableNodeCount(forChunkCount: 1 << 54), (UInt64(1) << 55) - 1)
    XCTAssertNil(blake3ChainTableNodeCount(forChunkCount: 0))
    XCTAssertNil(blake3ChainTableNodeCount(forChunkCount: (UInt64(1) << 54) + 1))

    var one = [zeroCV()]
    let emptyTable = one.withUnsafeBufferPointer { Blake3ChainTable(nodes: $0, imageChunkCount: 0) }
    XCTAssertNil(emptyTable)
    let wrongCount = one.withUnsafeBufferPointer { Blake3ChainTable(nodes: $0, imageChunkCount: 2) }
    XCTAssertNil(wrongCount)
    let oneChunk = one.withUnsafeBufferPointer { Blake3ChainTable(nodes: $0, imageChunkCount: 1) }
    XCTAssertNotNil(oneChunk)
  }

  func testChainTableProofsMatchReferenceExtractionWithoutImageBytes() {
    for length in [0, 1, 1024, 1025, 2048, 3073, 4096, 5120, 10240] {
      let bytes = patternBytes(length)
      let chunkCount = blake3ChunkCount(forImageLength: UInt64(length))
      guard let nodeCount = blake3ChainTableNodeCount(forChunkCount: chunkCount)
      else { return XCTFail("chain-table geometry missing") }
      var backing = [Blake3CV](repeating: zeroCV(), count: Int(nodeCount))
      let filled = fillChainTable(backing: &backing, bytes: bytes)
      XCTAssertTrue(filled, "length \(length)")
      let reference = proveAll(bytes, chunkCount: chunkCount)
      backing.withUnsafeBufferPointer { nodes in
        guard let table = Blake3ChainTable(nodes: nodes, imageChunkCount: chunkCount)
        else {
          XCTFail("filled table rejected for length \(length)")
          return
        }
        for index in 0..<chunkCount {
          XCTAssertEqual(
            table.proof(forChunk: index), reference[Int(index)],
            "length \(length) chunk \(index)")
        }
        XCTAssertNil(table.proof(forChunk: chunkCount))
        XCTAssertNil(table.chainingValue(firstChunk: chunkCount, chunkCount: 1))
        XCTAssertNil(table.chainingValue(firstChunk: 0, chunkCount: 0))
        XCTAssertNotNil(table.chainingValue(firstChunk: 0, chunkCount: chunkCount))
      }
    }
  }

  func testChainTableProofsVerifyAndTrackStorageTampering() {
    let length = 4097
    let bytes = patternBytes(length)
    let chunkCount = blake3ChunkCount(forImageLength: UInt64(length))
    guard let nodeCount = blake3ChainTableNodeCount(forChunkCount: chunkCount),
      let identifier = bytes.withUnsafeBytes({ blake3Digest(of: $0) })
    else { return XCTFail("chain-table setup missing") }
    var backing = [Blake3CV](repeating: zeroCV(), count: Int(nodeCount))
    XCTAssertTrue(fillChainTable(backing: &backing, bytes: bytes))
    backing.withUnsafeBufferPointer { nodes in
      guard let table = Blake3ChainTable(nodes: nodes, imageChunkCount: chunkCount)
      else { return XCTFail("filled table rejected") }
      withUnsafeBytes(of: identifier) { id in
        var intact = Array(chunkBytes(bytes, 2))
        XCTAssertTrue(
          intact.withUnsafeMutableBytes { chunk in
            blake3VerifyChunk(
              chunkBytes: .init(start: chunk.baseAddress, count: chunk.count),
              chunkIndex: 2, chunkCount: chunkCount,
              proof: table.proof(forChunk: 2)!, buildIdentifier: id)
          })
        intact[0] ^= 1
        XCTAssertFalse(
          intact.withUnsafeMutableBytes { chunk in
            blake3VerifyChunk(
              chunkBytes: .init(start: chunk.baseAddress, count: chunk.count),
              chunkIndex: 2, chunkCount: chunkCount,
              proof: table.proof(forChunk: 2)!, buildIdentifier: id)
          })
      }
    }
  }

  func testChainTableRefusesWrongBackingBeforeWriting() {
    let bytes = patternBytes(2048)
    var short = [Blake3CV](repeating: zeroCV(), count: 2)
    let accepted = fillChainTable(backing: &short, bytes: bytes)
    XCTAssertFalse(accepted)
    XCTAssertEqual(short, [zeroCV(), zeroCV()])
  }

  func testChainTableProofExtractionAtScale() {
    // A 16 MiB image has 16,384 chunks and a 32,767-node table. Proofs are
    // extracted across the whole image; cost must stay the fixed depth walk
    // and chaining-value copies, never a rehash proportional to image size.
    let chunkCount = UInt64(16_384)
    let length = Int(chunkCount) * 1024
    let bytes = patternBytes(length)
    guard let nodeCount = blake3ChainTableNodeCount(forChunkCount: chunkCount)
    else { return XCTFail("chain-table geometry missing") }
    var backing = [Blake3CV](repeating: zeroCV(), count: Int(nodeCount))
    XCTAssertTrue(fillChainTable(backing: &backing, bytes: bytes))
    backing.withUnsafeBufferPointer { nodes in
      guard let table = Blake3ChainTable(nodes: nodes, imageChunkCount: chunkCount)
      else { return XCTFail("filled table rejected") }
      var best = UInt64.max
      for _ in 0..<3 {
        let start = DispatchTime.now().uptimeNanoseconds
        var depthTotal = 0
        for probe in 0..<20_000 {
          let index = UInt64((probe * 977) % Int(chunkCount))
          guard let proof = table.proof(forChunk: index) else {
            XCTFail("proof missing at scale")
            return
          }
          depthTotal += proof.depth
        }
        XCTAssertGreaterThan(depthTotal, 0)
        best = min(best, DispatchTime.now().uptimeNanoseconds - start)
      }
      XCTAssertLessThan(best, 1_000_000_000, "20,000 table proof extractions")
    }
  }
}
