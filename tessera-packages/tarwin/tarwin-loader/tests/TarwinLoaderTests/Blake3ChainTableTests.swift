import XCTest

@testable import TarwinLoader

/// The production pager's inorder chaining-value table is canonical with the
/// existing whole-image digest and supplies only rebuildable sibling evidence.
final class Blake3Tests: XCTestCase {
  private func vectorBytes(_ count: Int) -> [UInt8] {
    var bytes = [UInt8]()
    bytes.reserveCapacity(count)
    for index in 0..<count { bytes.append(UInt8(index % 251)) }
    return bytes
  }

  private func fill(_ bytes: [UInt8], backing: UnsafeMutableBufferPointer<BlakeCv>)
    -> Blake3ChainTable?
  {
    bytes.withUnsafeBufferPointer { raw in
      blake3FillChainTable(UnsafeRawBufferPointer(raw), backing: backing)
    }
  }

  private func digest(_ bytes: [UInt8]) -> BlakeCv? {
    let scratch = UnsafeMutableBufferPointer<BlakeCv>.allocate(capacity: 64)
    defer { scratch.deallocate() }
    return bytes.withUnsafeBufferPointer { raw in
      digestImage(UnsafeRawBufferPointer(raw), zeros: 0..<0, stack: scratch)
    }
  }

  func testRootParityAcrossBalancedPromotedAndRaggedTreeShapes() {
    for size in [1, 63, 64, 65, 1023, 1024, 1025, 2048, 3072, 4096, 5120, 6144, 7167, 7168, 8192, 10_240] {
      let bytes = vectorBytes(size)
      guard let capacity = Blake3ChainTable.capacity(byteCount: UInt64(size)) else {
        XCTFail("valid geometry refused")
        continue
      }
      let backing = UnsafeMutableBufferPointer<BlakeCv>.allocate(capacity: capacity)
      defer { backing.deallocate() }
      guard let table = fill(bytes, backing: backing), let expected = digest(bytes) else {
        XCTFail("table or reference digest missing at size \(size)")
        continue
      }
      XCTAssertEqual(table.chunkCount, UInt64((size - 1) / 1024 + 1))
      XCTAssertTrue(table.root.matches(expected), "root mismatch at size \(size)")
    }
  }

  func testBackingStoresTheTreeRootPositionWithTheRootFlagClear() {
    let size = 8192
    let bytes = vectorBytes(size)
    let capacity = Blake3ChainTable.capacity(byteCount: UInt64(size))!
    let backing = UnsafeMutableBufferPointer<BlakeCv>.allocate(capacity: capacity)
    defer { backing.deallocate() }
    guard let table = fill(bytes, backing: backing),
      let rootPosition = Blake3ChainTable.position(start: 0, chunkCount: table.chunkCount)
    else {
      XCTFail("table missing")
      return
    }
    XCTAssertFalse(backing[Int(rootPosition)].matches(table.root))
  }

  func testEveryChunkProofVerifiesAcrossSmallTreeShapes() {
    for chunks in 1...9 {
      let size = chunks * 1024
      let bytes = vectorBytes(size)
      let capacity = Blake3ChainTable.capacity(byteCount: UInt64(size))!
      let backing = UnsafeMutableBufferPointer<BlakeCv>.allocate(capacity: capacity)
      defer { backing.deallocate() }
      guard let table = fill(bytes, backing: backing) else {
        XCTFail("table missing")
        continue
      }
      for chunk in 0..<chunks {
        guard let needed = table.proofSize(chunks: UInt64(chunk)..<UInt64(chunk + 1)) else {
          XCTFail("in-image proof size refused")
          continue
        }
        let output = UnsafeMutableRawBufferPointer.allocate(byteCount: needed, alignment: 1)
        defer { output.deallocate() }
        XCTAssertEqual(table.proof(chunk: UInt64(chunk), into: output), needed)
        var proof = vectorLeaf(UInt64(size), UInt64(chunk), false)
        output.withMemoryRebound(to: UInt8.self) { witnessBytes in
          let witnesses = UnsafeBufferPointer(witnessBytes)
          var at: UInt64 = 0
          while proof.nodes > 1 {
            XCTAssertTrue(proof.sibling(littleCv(witnesses, at, at + 32)))
            at += 32
          }
        }
        XCTAssertTrue(proof.verifies(table.root), "chunk \(chunk) of \(chunks) did not verify")
      }
    }
  }

  func testRaggedPageRangeProofVerifiesThroughTheProductionPageVerifier() {
    let size = 7 * 1024 + 17
    var bytes = vectorBytes(size)
    let capacity = Blake3ChainTable.capacity(byteCount: UInt64(size))!
    let backing = UnsafeMutableBufferPointer<BlakeCv>.allocate(capacity: capacity)
    defer { backing.deallocate() }
    guard let table = fill(bytes, backing: backing) else {
      XCTFail("table missing")
      return
    }
    // The last 4 KiB page covers chunks 4 through 7, including the ragged
    // final 17-byte chunk, and the frame tail after EOF is zero.
    let range = UInt64(4)..<UInt64(8)
    guard let needed = table.proofSize(chunks: range) else {
      XCTFail("valid range refused")
      return
    }
    let witnesses = UnsafeMutableRawBufferPointer.allocate(byteCount: needed, alignment: 1)
    defer { witnesses.deallocate() }
    XCTAssertEqual(table.proof(chunks: range, into: witnesses), needed)
    bytes.append(contentsOf: repeatElement(0, count: 4096 - (size - 4096)))
    bytes.withUnsafeBufferPointer { stored in
      let frame = UnsafeBufferPointer(
        start: stored.baseAddress!.advanced(by: 4096), count: 4096)
      witnesses.withMemoryRebound(to: UInt8.self) { proofBytes in
        XCTAssertTrue(verifyFilePage(
          frame, UnsafeBufferPointer(proofBytes), UInt64(size), 4096, 4096, table.root))
        witnesses[0] ^= 1
        XCTAssertFalse(verifyFilePage(
          frame, UnsafeBufferPointer(proofBytes), UInt64(size), 4096, 4096, table.root))
      }
    }
  }

  func testWrongSizedBackingIsRefusedBeforeAnyWrite() {
    let size = 4096
    let bytes = vectorBytes(size)
    let capacity = Blake3ChainTable.capacity(byteCount: UInt64(size))!
    for count in [capacity - 1, capacity + 1] {
      let backing = UnsafeMutableBufferPointer<BlakeCv>.allocate(capacity: count)
      defer { backing.deallocate() }
      XCTAssertNil(fill(bytes, backing: backing))
    }
    let backing = UnsafeMutableBufferPointer<BlakeCv>.allocate(capacity: capacity)
    defer { backing.deallocate() }
    guard let table = fill(bytes, backing: backing) else {
      XCTFail("exact backing refused")
      return
    }
    XCTAssertNotNil(Blake3ChainTable(
      byteCount: UInt64(size), root: table.root,
      backing: UnsafeBufferPointer(start: backing.baseAddress, count: capacity)))
    XCTAssertNil(Blake3ChainTable(
      byteCount: UInt64(size), root: table.root,
      backing: UnsafeBufferPointer(start: backing.baseAddress, count: capacity - 1)))
  }

  func testMalformedProofRequestsWriteNoPartialProof() {
    let size = 4096
    let bytes = vectorBytes(size)
    let capacity = Blake3ChainTable.capacity(byteCount: UInt64(size))!
    let backing = UnsafeMutableBufferPointer<BlakeCv>.allocate(capacity: capacity)
    defer { backing.deallocate() }
    guard let table = fill(bytes, backing: backing) else {
      XCTFail("table missing")
      return
    }
    guard let needed = table.proofSize(chunks: 0..<1) else {
      XCTFail("valid proof size refused")
      return
    }
    let output = UnsafeMutableRawBufferPointer.allocate(byteCount: needed, alignment: 1)
    defer { output.deallocate() }
    for byte in 0..<needed { output[byte] = 0xa5 }
    XCTAssertNil(table.proof(chunks: 0..<0, into: output))
    XCTAssertNil(table.proof(chunks: 4..<5, into: output))
    XCTAssertNil(table.proof(chunk: UInt64.max, into: output))
    let undersized = UnsafeMutableRawBufferPointer(start: output.baseAddress, count: needed - 1)
    XCTAssertNil(table.proof(chunk: 0, into: undersized))
    for byte in 0..<needed { XCTAssertEqual(output[byte], 0xa5) }

    let overlap = UnsafeMutableRawBufferPointer(
      start: UnsafeMutableRawPointer(backing.baseAddress),
      count: min(needed, capacity * MemoryLayout<BlakeCv>.stride))
    XCTAssertNil(table.proof(chunk: 0, into: overlap))
  }

  func testImpossibleGeometryIsRefused() {
    XCTAssertNil(Blake3ChainTable.capacity(byteCount: 0))
    XCTAssertNil(Blake3ChainTable.capacity(chunkCount: 0))
    XCTAssertNil(Blake3ChainTable.capacity(chunkCount: UInt64(1) << 63))
  }

  func testProofExtractionCostDoesNotGrowAcrossASixteenMiBImage() {
    let size = 16 * 1024 * 1024
    let bytes = vectorBytes(size)
    let capacity = Blake3ChainTable.capacity(byteCount: UInt64(size))!
    let backing = UnsafeMutableBufferPointer<BlakeCv>.allocate(capacity: capacity)
    defer { backing.deallocate() }
    guard let table = fill(bytes, backing: backing) else {
      XCTFail("table missing")
      return
    }
    guard let needed = table.proofSize(chunks: 0..<1) else {
      XCTFail("valid proof size refused")
      return
    }
    let output = UnsafeMutableRawBufferPointer.allocate(byteCount: needed, alignment: 1)
    defer { output.deallocate() }
    func round(_ chunk: UInt64) -> Duration {
      ContinuousClock().measure {
        var failures = 0
        for _ in 0..<10_000 {
          if table.proof(chunk: chunk, into: output) != needed { failures += 1 }
        }
        XCTAssertEqual(failures, 0)
      }
    }
    let first = round(0)
    for _ in 0..<5 { _ = round(UInt64(table.chunkCount / 2)) }
    let last = round(table.chunkCount - 1)
    XCTAssertLessThan(last, first * 4 + .milliseconds(50))
  }
}
