import TarwinSecurity
import XCTest

@testable import TarwinLoader

/// The production measurement tree and page-witness cache of compile-service
/// sealed code (Tarwin.md sections 7.4 and 25.3).
final class SealedCodeIndexTests: XCTestCase {
  private func input(_ count: Int) -> [UInt8] {
    (0..<count).map { UInt8($0 % 251) }
  }

  private func measure(_ bytes: [UInt8], nodes: inout [BlakeCv]) -> SealedCodeIndex? {
    var scratch = [UInt8](repeating: 0, count: 1024)
    return bytes.withUnsafeBytes { content in
      nodes.withUnsafeMutableBufferPointer { storage in
        scratch.withUnsafeMutableBytes { scratch in
          SealedCodeIndex(
            byteCount: UInt64(bytes.count), storage: storage, scratch: scratch
          ) { chunk, output in
            let start = Int(chunk) * 1024
            guard start >= 0, start <= content.count - output.count else { return false }
            for byte in 0..<output.count { output[byte] = content[start + byte] }
            return true
          }
        }
      }
    }
  }

  private func measured(_ bytes: [UInt8]) throws -> (SealedCodeIndex, [BlakeCv]) {
    var nodes = [BlakeCv](
      repeating: BlakeCv(w0: 0, w1: 0, w2: 0, w3: 0, w4: 0, w5: 0, w6: 0, w7: 0),
      count: try XCTUnwrap(SealedCodeIndex.capacity(byteCount: UInt64(bytes.count))))
    let index = try XCTUnwrap(measure(bytes, nodes: &nodes))
    return (index, nodes)
  }

  private func roleAndObject(
    pageCount: UInt64, digest: Measurement256
  ) throws -> SealedCodeObject {
    var role = CompileServiceRole()
    XCTAssertEqual(
      role.assign(
        process: 19, launchAuthority: true, signer: .release, systemProfile: true,
        certifiedInstallation: true, signerRevoked: false), .assigned)
    let holder = try XCTUnwrap(role.proof(for: 19))
    var object = SealedCodeObject(
      id: 91, kind: .shippedTIR, architecture: .x64, pageCount: pageCount,
      creator: holder, role: role)!
    XCTAssertEqual(object.freeze(by: holder, role: role), .frozen)
    XCTAssertEqual(
      object.seal(
        by: holder, role: role, train: TarwinTrainVersion(year: 26, month: 12, week: 1)!,
        digest: digest) { _ in true }, .sealed)
    return object
  }

  private func pageIn(
    _ object: inout SealedCodeObject, bytes: [UInt8], index: SealedCodeIndex,
    nodes: [BlakeCv], page: UInt64, corrupt: Bool = false
  ) -> NativeCodePageResult? {
    let pageBytes = Int(object.pageBytes)
    var frame = Array(bytes[Int(page) * pageBytes..<(Int(page) + 1) * pageBytes])
    if corrupt { frame[33] ^= 1 }
    var witnesses = [UInt8](repeating: 0, count: 4096)
    return nodes.withUnsafeBufferPointer { nodes in
      frame.withUnsafeMutableBufferPointer { frame in
        witnesses.withUnsafeMutableBytes { witnesses in
          sealedCodeFramePageIn(
            &object, index: index, nodes: nodes, page: page,
            frame: frame, witnessScratch: witnesses)
        }
      }
    }
  }

  func testMeasurementMatchesThePublishedBlake3Vector() throws {
    let bytes = input(8192)
    let (index, _) = try measured(bytes)
    XCTAssertEqual(index.byteCount, 8192)
    XCTAssertEqual(SealedCodeIndex.capacity(byteCount: 8192), 15)

    // BLAKE3 test_vectors.json, input length 8192, first 32 bytes.
    let expected: [UInt8] = [
      0xaa, 0xe7, 0x92, 0x48, 0x4c, 0x8e, 0xfe, 0x4f, 0x19, 0xe2, 0xca, 0x7d, 0x37,
      0x1d, 0x8c, 0x46, 0x7f, 0xfb, 0x10, 0x74, 0x8d, 0x8a, 0x5a, 0x1a, 0xe5,
      0x79, 0x94, 0x8f, 0x71, 0x8a, 0x2a, 0x63,
    ]
    var digestBytes: [UInt8] = []
    for word in [index.digest.w0, index.digest.w1, index.digest.w2, index.digest.w3] {
      withUnsafeBytes(of: word.littleEndian) { digestBytes.append(contentsOf: $0) }
    }
    XCTAssertEqual(digestBytes, expected)
    XCTAssertTrue(sealedCodeRoot(index.digest).matches(index.root))
  }

  func testOddLeafMeasurementAgreesWithTheCanonicalStreamDigest() throws {
    // Five chunks exercise rightmost promotion at every level of the cache.
    let bytes = input(5 * 1024)
    let (index, _) = try measured(bytes)
    var stack = [BlakeCv](
      repeating: BlakeCv(w0: 0, w1: 0, w2: 0, w3: 0, w4: 0, w5: 0, w6: 0, w7: 0),
      count: 54)
    let expected = try bytes.withUnsafeBytes { content in
      try stack.withUnsafeMutableBufferPointer {
        try XCTUnwrap(digestImage(content, zeros: 0..<0, stack: $0))
      }
    }
    XCTAssertTrue(index.root.matches(expected))
  }

  func testRaggedStreamingMeasurementMatchesTheContiguousChainTable() throws {
    // Six chunks have promoted children and need eleven exact inorder slots,
    // not the twelve slots of a level-padded tournament tree.
    let bytes = input(5 * 1024 + 13)
    let (index, nodes) = try measured(bytes)

    var contiguousNodes = [BlakeCv](
      repeating: BlakeCv(w0: 0, w1: 0, w2: 0, w3: 0, w4: 0, w5: 0, w6: 0, w7: 0),
      count: try XCTUnwrap(Blake3ChainTable.capacity(byteCount: UInt64(bytes.count))))
    let contiguous = try bytes.withUnsafeBytes { content in
      try contiguousNodes.withUnsafeMutableBufferPointer { storage in
        try XCTUnwrap(blake3FillChainTable(content, backing: storage))
      }
    }
    XCTAssertTrue(index.root.matches(contiguous.root))
    XCTAssertEqual(nodes.count, contiguousNodes.count)
    for index in nodes.indices {
      XCTAssertTrue(nodes[index].matches(contiguousNodes[index]))
    }
  }

  func testStreamingReaderReceivesExactChunkExtents() throws {
    let bytes = input(5 * 1024 + 13)
    var lengths: [Int] = []
    var nodes = [BlakeCv](
      repeating: BlakeCv(w0: 0, w1: 0, w2: 0, w3: 0, w4: 0, w5: 0, w6: 0, w7: 0),
      count: try XCTUnwrap(SealedCodeIndex.capacity(byteCount: UInt64(bytes.count))))
    var scratch = [UInt8](repeating: 0, count: 1024)
    let index = bytes.withUnsafeBytes { content in
      nodes.withUnsafeMutableBufferPointer { storage in
        scratch.withUnsafeMutableBytes { scratch in
          SealedCodeIndex(
            byteCount: UInt64(bytes.count), storage: storage, scratch: scratch
          ) { chunk, output in
            lengths.append(output.count)
            let start = Int(chunk) * 1024
            guard start >= 0, start <= content.count - output.count else { return false }
            for byte in 0..<output.count { output[byte] = content[start + byte] }
            return true
          }
        }
      }
    }
    XCTAssertNotNil(index)
    XCTAssertEqual(lengths, [1024, 1024, 1024, 1024, 1024, 13])
  }

  func testStreamingStorageMustExactlyMatchCanonicalCapacity() throws {
    let bytes = input(5 * 1024 + 13)
    let capacity = try XCTUnwrap(SealedCodeIndex.capacity(byteCount: UInt64(bytes.count)))
    for count in [capacity - 1, capacity, capacity + 1] {
      var nodes = [BlakeCv](
        repeating: BlakeCv(w0: 0, w1: 0, w2: 0, w3: 0, w4: 0, w5: 0, w6: 0, w7: 0),
        count: count)
      let index = measure(bytes, nodes: &nodes)
      if count == capacity {
        XCTAssertNotNil(index)
      } else {
        XCTAssertNil(index)
      }
    }
  }

  func testEveryPagePagesInThroughGeneratedWitnesses() throws {
    let bytes = input(8192)
    let (index, nodes) = try measured(bytes)
    var object = try roleAndObject(pageCount: 2, digest: index.digest)
    for page in 0..<UInt64(2) {
      XCTAssertEqual(
        pageIn(&object, bytes: bytes, index: index, nodes: nodes, page: page), .prepared)
    }
    XCTAssertEqual(object.state, .sealed)
  }

  func testEveryPageOfARaggedFivePageObjectPagesInThroughGeneratedWitnesses() throws {
    let bytes = input(5 * 4096)
    let (index, nodes) = try measured(bytes)
    var object = try roleAndObject(pageCount: 5, digest: index.digest)
    for page in 0..<UInt64(5) {
      XCTAssertEqual(
        pageIn(&object, bytes: bytes, index: index, nodes: nodes, page: page), .prepared)
    }
    XCTAssertEqual(object.state, .sealed)
  }

  func testATamperedFrameInvalidatesTheObjectAndNoLaterPageIsPrepared() throws {
    let bytes = input(8192)
    let (index, nodes) = try measured(bytes)
    var object = try roleAndObject(pageCount: 2, digest: index.digest)
    XCTAssertEqual(
      pageIn(&object, bytes: bytes, index: index, nodes: nodes, page: 0, corrupt: true),
      .invalidated(.codeSignatureInvalid))
    XCTAssertEqual(object.state, .invalid)
    XCTAssertEqual(
      pageIn(&object, bytes: bytes, index: index, nodes: nodes, page: 1), .alreadyInvalid)
  }

  func testAWitnessForAPageDoesNotProveAnotherPage() throws {
    let bytes = input(8192)
    let (index, nodes) = try measured(bytes)
    var object = try roleAndObject(pageCount: 2, digest: index.digest)
    // Ask for page zero but give it the bytes of page one. The frame itself is
    // hashed, so unchanged correct bytes at the wrong position are a signature
    // failure rather than a substitution.
    let pageBytes = Int(object.pageBytes)
    var frame = Array(bytes[pageBytes..<(2 * pageBytes)])
    var witnesses = [UInt8](repeating: 0, count: 4096)
    let result = nodes.withUnsafeBufferPointer { nodes in
      frame.withUnsafeMutableBufferPointer { frame in
        witnesses.withUnsafeMutableBytes { witnesses in
          sealedCodeFramePageIn(
            &object, index: index, nodes: nodes, page: 0,
            frame: frame, witnessScratch: witnesses)
        }
      }
    }
    XCTAssertEqual(result, .invalidated(.codeSignatureInvalid))
  }

  func testInsufficientWitnessSpacePublishesNothingAndLeavesTheObjectSealed() throws {
    let bytes = input(8192)
    let (index, nodes) = try measured(bytes)
    var object = try roleAndObject(pageCount: 2, digest: index.digest)
    var frame = Array(bytes[0..<4096])
    var witnesses = [UInt8](repeating: 0, count: 1)
    let result = nodes.withUnsafeBufferPointer { nodes in
      frame.withUnsafeMutableBufferPointer { frame in
        witnesses.withUnsafeMutableBytes { witnesses in
          sealedCodeFramePageIn(
            &object, index: index, nodes: nodes, page: 0,
            frame: frame, witnessScratch: witnesses)
        }
      }
    }
    XCTAssertNil(result)
    XCTAssertEqual(object.state, .sealed)
    XCTAssertEqual(
      object.mapExecutable(
        wanted: MappingRights(writable: false, executable: true, user: true), localDevice: true,
        targetSignedMask: 0, targetJobCeiling: 0), .mapped)
  }

  func testAChunkReadFailureBuildsNoIndex() {
    let bytes = input(4096)
    var nodes = [BlakeCv](
      repeating: BlakeCv(w0: 0, w1: 0, w2: 0, w3: 0, w4: 0, w5: 0, w6: 0, w7: 0),
      count: SealedCodeIndex.capacity(byteCount: UInt64(bytes.count))!)
    var scratch = [UInt8](repeating: 0, count: 1024)
    let index = nodes.withUnsafeMutableBufferPointer { storage in
      scratch.withUnsafeMutableBytes { scratch in
        SealedCodeIndex(
          byteCount: UInt64(bytes.count), storage: storage, scratch: scratch
        ) { chunk, _ in chunk != 1 }
      }
    }
    XCTAssertNil(index)
  }

  func testOverlappingTreeStorageAndChunkScratchIsRefused() {
    let byteCount = UInt64(4096)
    var nodes = [BlakeCv](
      repeating: BlakeCv(w0: 0, w1: 0, w2: 0, w3: 0, w4: 0, w5: 0, w6: 0, w7: 0),
      count: SealedCodeIndex.capacity(byteCount: byteCount)!)
    let index = nodes.withUnsafeMutableBufferPointer { storage in
      let overlapping = UnsafeMutableRawBufferPointer(
        start: UnsafeMutableRawPointer(storage.baseAddress!), count: 1024)
      return SealedCodeIndex(
        byteCount: byteCount, storage: storage, scratch: overlapping
      ) { _, _ in true }
    }
    XCTAssertNil(index)
  }
}

final class SealedCodeIndexBenchmarkTests: XCTestCase {
  private func measuredObjectBytes(_ count: Int) -> [UInt8] {
    (0..<count).map { UInt8(truncatingIfNeeded: $0 &* 17 &+ 3) }
  }

  private func measure(_ bytes: [UInt8]) throws -> (SealedCodeIndex, [BlakeCv]) {
    var nodes = [BlakeCv](
      repeating: BlakeCv(w0: 0, w1: 0, w2: 0, w3: 0, w4: 0, w5: 0, w6: 0, w7: 0),
      count: try XCTUnwrap(SealedCodeIndex.capacity(byteCount: UInt64(bytes.count))))
    var scratch = [UInt8](repeating: 0, count: 1024)
    let index = try bytes.withUnsafeBytes { content in
      try nodes.withUnsafeMutableBufferPointer { storage in
        try scratch.withUnsafeMutableBytes { scratch in
          try XCTUnwrap(
            SealedCodeIndex(
              byteCount: UInt64(bytes.count), storage: storage, scratch: scratch
            ) { chunk, output in
              let start = Int(chunk) * 1024
              for byte in 0..<output.count { output[byte] = content[start + byte] }
              return true
            })
        }
      }
    }
    return (index, nodes)
  }

  private func bestWitnessCost(
    _ index: SealedCodeIndex, _ nodes: [BlakeCv], pageBytes: UInt64, scratchCount: Int
  ) -> UInt64 {
    var scratch = [UInt8](repeating: 0, count: scratchCount)
    var best = UInt64.max
    for _ in 0..<9 {
      let start = DispatchTime.now().uptimeNanoseconds
      nodes.withUnsafeBufferPointer { nodes in
        scratch.withUnsafeMutableBytes { scratch in
          for page in 0..<UInt64(64) {
            _ = index.witnesses(
              page: page, pageBytes: pageBytes, nodes: nodes, into: scratch)
          }
        }
      }
      best = min(best, DispatchTime.now().uptimeNanoseconds - start)
    }
    return best
  }

  func testWitnessGenerationDoesNotScanTheObject() throws {
    // A 256-fold object size increase may cost only the tree's added depth,
    // never a scan of earlier chunks or pages. The wall-clock margin is wide
    // enough for shared CI while still far below linear growth.
    let smallBytes = measuredObjectBytes(64 * 4096)
    let largeBytes = measuredObjectBytes(16_384 * 4096)
    let small = try measure(smallBytes)
    let large = try measure(largeBytes)
    let scratchCount = 16 * 64 * 32
    let smallCost = bestWitnessCost(small.0, small.1, pageBytes: 4096, scratchCount: scratchCount)
    let largeCost = bestWitnessCost(large.0, large.1, pageBytes: 4096, scratchCount: scratchCount)
    XCTAssertLessThan(largeCost, smallCost * 16 + 2_000_000)
  }
}
