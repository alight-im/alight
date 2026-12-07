import Dispatch
import KCore
@testable import Tarboot
import XCTest

final class BootBlake3Tests: XCTestCase {
  private final class InstrumentedBulkSource: BootBulkByteSource {
    var bytes: [UInt8]
    var byteReads = 0
    var bulkReads = 0
    var maximumBulkRead = 0
    var failBulkReads = false

    init(bytes: [UInt8]) { self.bytes = bytes }

    func byteCount() -> UInt64 { UInt64(bytes.count) }

    func byteAt(_ offset: UInt64) -> UInt8 {
      byteReads += 1
      return bytes[Int(offset)]
    }

    func copyBytes(at offset: UInt64, into output: UnsafeMutableRawBufferPointer) -> Bool {
      bulkReads += 1
      maximumBulkRead = max(maximumBulkRead, output.count)
      guard !failBulkReads, offset <= UInt64(bytes.count),
        UInt64(output.count) <= UInt64(bytes.count) - offset,
        output.count == 0 || output.baseAddress != nil
      else { return false }
      if output.count != 0 {
        bytes.withUnsafeBytes { source in
          output.baseAddress!.copyMemory(
            from: source.baseAddress!.advanced(by: Int(offset)), byteCount: output.count)
        }
      }
      return true
    }
  }

  private func digestBytes(_ digest: InlineArray<32, UInt8>) -> [UInt8] {
    var bytes: [UInt8] = []
    for index in 0..<32 { bytes.append(digest[index]) }
    return bytes
  }

  private func digestHex(_ count: Int) -> String {
    var bytes = [UInt8](repeating: 0, count: count)
    for index in 0..<count { bytes[index] = UInt8((index * 37 + count) & 0xff) }
    var scratch = BootBlake3Scratch()
    return bytes.withUnsafeBytes { buffer in
      struct Source: ByteSource {
        let bytes: UnsafeRawBufferPointer
        func byteCount() -> UInt64 { UInt64(bytes.count) }
        func byteAt(_ offset: UInt64) -> UInt8 { bytes[Int(offset)] }
      }
      guard let digest = bootBlake3(
        Source(bytes: buffer), offset: 0, length: UInt64(count), scratch: &scratch)
      else { return "nil" }
      var hex = ""
      for index in 0..<32 { hex += String(format: "%02x", digest[index]) }
      return hex
    }
  }

  func testIndependentVectorsAcrossChunkAndTreeBoundaries() {
    let expected: [Int: String] = [
      0: "af1349b9f5f9a1a6a0404dea36dcc9499bcb25c9adc112b7cc9a93cae41f3262",
      1: "48fc721fbbc172e0925fa27af1671de225ba927134802998b10a1568a188652b",
      3: "efe0ffed917a01651d7acee8929e0f8ca7709c0601ea740338bced876d8c928c",
      64: "d02e05ac692c4aa2b10308ccee06304ecfd55d381cc706d4f19d7d143d333963",
      1023: "0ad68dbb2192448ef5a74f25eca64793bc880f70443de2d617505298b5f0fcf2",
      1024: "d90d40e663d3e9e0c17f11bc650c54bccbad695a294c528578cfd34d67564228",
      1025: "334392f75c2934dbf29ea93d0afa952c8029220a74d67cc08b33f09ce70ed1c4",
      2048: "e88e47ffc8c77a48bfd0de69f06f6cc2b7d0d18f907bccd08c5fdb89740927ae",
      4097: "7a1a47fa44729fa0b18bae3eb40b4b53bd3679cec85101595311789f8820a61d",
      10240: "6e4f3e85ad2543ca5f33c782be9240fb2f0ab239c8aea4301be1c549ae334500",
    ]
    for (count, hex) in expected.sorted(by: { $0.key < $1.key }) {
      XCTAssertEqual(digestHex(count), hex, "length \(count)")
    }
    Array("abc".utf8).withUnsafeBytes { bytes in
      struct Source: ByteSource {
        let bytes: UnsafeRawBufferPointer
        func byteCount() -> UInt64 { UInt64(bytes.count) }
        func byteAt(_ offset: UInt64) -> UInt8 { bytes[Int(offset)] }
      }
      var scratch = BootBlake3Scratch()
      let digest = bootBlake3(Source(bytes: bytes), offset: 0, length: 3, scratch: &scratch)
      XCTAssertNotNil(digest)
      if let digest {
        var hex = ""
        for index in 0..<32 { hex += String(format: "%02x", digest[index]) }
        XCTAssertEqual(hex, "6437b3ac38465133ffb63b75273a8db548c558465d79db03fd359c6cd5bd9d85")
      }
    }
  }

  func testBulkDigestMatchesByteDigestAcrossChunkTreeAndOffsetBoundaries() {
    for count in [0, 1, 63, 64, 65, 1023, 1024, 1025, 2048, 2049, 4097] {
      var bytes = [UInt8](repeating: 0, count: count + 52)
      for index in bytes.indices {
        bytes[index] = UInt8((index &* 37 &+ count &+ 11) & 0xff)
      }
      let source = InstrumentedBulkSource(bytes: bytes)
      var scratch = BootBlake3Scratch()
      for offset in [0, 7, 52] {
        let length = UInt64(count)
        guard let expected = bootBlake3(
          source, offset: UInt64(offset), length: length, scratch: &scratch)
        else {
          XCTFail("byte-source digest rejected count \(count) at offset \(offset)")
          return
        }
        source.byteReads = 0
        source.bulkReads = 0
        source.maximumBulkRead = 0
        guard let bulk = bootBlake3Bulk(
          source, offset: UInt64(offset), length: length, scratch: &scratch)
        else {
          XCTFail("bulk digest rejected count \(count) at offset \(offset)")
          return
        }
        XCTAssertEqual(digestBytes(bulk), digestBytes(expected), "count \(count), offset \(offset)")
        XCTAssertEqual(source.byteReads, 0, "bulk transport must not fall back to byte reads")
        XCTAssertLessThanOrEqual(source.maximumBulkRead, 1024)
        XCTAssertEqual(source.bulkReads, count == 0 ? 0 : (count + 1023) / 1024)
      }
    }
  }

  func testBulkDigestFailureAndScratchReuseAreExactRefusalBehavior() {
    let count = 2049
    var bytes = [UInt8](repeating: 0, count: count)
    for index in bytes.indices { bytes[index] = UInt8((index &* 41 &+ 3) & 0xff) }
    let source = InstrumentedBulkSource(bytes: bytes)
    var scratch = BootBlake3Scratch()
    guard let digest = bootBlake3Bulk(source, offset: 0, length: UInt64(count), scratch: &scratch)
    else {
      XCTFail("initial bulk digest must succeed")
      return
    }
    digestBytes(digest).withUnsafeBytes { expected in
      XCTAssertTrue(bootMemberDigestMatchesBulk(
        source, offset: 0, length: UInt64(count), expected: expected, scratch: &scratch))
      // Frontier reuse must not alter either digest or comparison behavior.
      XCTAssertTrue(bootMemberDigestMatchesBulk(
        source, offset: 0, length: UInt64(count), expected: expected, scratch: &scratch))
      source.failBulkReads = true
      XCTAssertNil(bootBlake3Bulk(source, offset: 0, length: UInt64(count), scratch: &scratch))
      XCTAssertFalse(bootMemberDigestMatchesBulk(
        source, offset: 0, length: UInt64(count), expected: expected, scratch: &scratch))
      source.failBulkReads = false
      XCTAssertTrue(bootMemberDigestMatchesBulk(
        source, offset: 0, length: UInt64(count), expected: expected, scratch: &scratch))
    }
    XCTAssertNil(bootBlake3Bulk(source, offset: 1, length: UInt64(count), scratch: &scratch))
  }

  func testFourMiBBulkDigestUsesLinearBoundedTransport() {
    let count = 4 << 20
    var bytes = [UInt8](repeating: 0, count: count)
    for index in bytes.indices { bytes[index] = UInt8((index &* 37 &+ 11) & 0xff) }
    let source = InstrumentedBulkSource(bytes: bytes)
    var scratch = BootBlake3Scratch()
    guard let digest = bootBlake3Bulk(source, offset: 0, length: UInt64(count), scratch: &scratch)
    else {
      XCTFail("4 MiB bulk member must hash")
      return
    }
    var nonzero = false
    for byte in digestBytes(digest) where byte != 0 { nonzero = true }
    XCTAssertTrue(nonzero)
    XCTAssertEqual(source.byteReads, 0)
    XCTAssertEqual(source.bulkReads, count / 1024)
    XCTAssertLessThanOrEqual(source.maximumBulkRead, 1024)
  }

  func testBootSetAuthenticationUsesStreamingBlake3Members() {
    let fixture = validInventoryDrivers()
    var archive = inventoryArchive(extraMembers: fixture.members)
    var scratch = BootBlake3Scratch()
    for path in [
      "kernel", "boot.json", "tessera.init", "devicekit.manager", "LibTessera",
      "system.trfs.root", "drivers/nvme", "drivers/ufs",
    ] {
      let name = ArchiveBytes(data: Array(path.utf8), size: UInt64(path.utf8.count))
      let member = findBootMember(archive, name: name)
      XCTAssertTrue(member.validArchive && member.found)
      guard let digest = bootBlake3(
        archive, offset: member.offset, length: member.size, scratch: &scratch)
      else {
        XCTFail("member extent must hash")
        return
      }
      for index in 0..<32 { archive.set(member.digestAt + UInt64(index), value: digest[index]) }
    }

    let driverA = fixture.nvme
    let driverB = fixture.ufs
    let authenticated = driverA.withUnsafeBytes { first in
      driverB.withUnsafeBytes { second in
        [first, second].withUnsafeBufferPointer { drivers in
          var configScratch = [UInt8](repeating: 0, count: 4096)
          return configScratch.withUnsafeMutableBytes { bytes in
            authenticateBootSetWithBlake3(
              archive: archive,
              driverNames: drivers,
              scratch: bytes,
              digestScratch: &scratch,
              allowedKernelOptions: { 0 },
              flagBit: { _ in nil },
              archiveSignature: { $0.byteCount() == archive.byteCount() })
          }
        }
      }
    }
    guard case .authenticated(let bootSet) = authenticated else {
      XCTFail("real BLAKE3 member digests must authenticate the complete inventory")
      return
    }
    XCTAssertEqual(bootSet.inventory.driverCount, 2)
    XCTAssertEqual(bootSet.configuration.securityVersion, 7)

    let kernelName = ArchiveBytes(data: Array("kernel".utf8), size: 6)
    let kernel = findBootMember(archive, name: kernelName)
    archive.set(kernel.offset, value: archive.byteAt(kernel.offset) ^ 1)
    let refused = driverA.withUnsafeBytes { first in
      driverB.withUnsafeBytes { second in
        [first, second].withUnsafeBufferPointer { drivers in
          var configScratch = [UInt8](repeating: 0, count: 4096)
          return configScratch.withUnsafeMutableBytes { bytes in
            authenticateBootSetWithBlake3(
              archive: archive,
              driverNames: drivers,
              scratch: bytes,
              digestScratch: &scratch,
              allowedKernelOptions: { 0 },
              flagBit: { _ in nil },
              archiveSignature: { _ in true })
          }
        }
      }
    }
    guard case .refused(let refusal) = refused else {
      XCTFail("tampering must fail the first real member digest")
      return
    }
    XCTAssertEqual(refusal, .digestInvalid(.kernel))
  }

  func testOneMiBStreamingDigestBenchmarkIsLinearInputWork() {
    let count = 1 << 20
    var bytes = [UInt8](repeating: 0, count: count)
    for index in 0..<count { bytes[index] = UInt8((index &* 37 &+ 11) & 0xff) }
    let archive = ArchiveBytes(data: bytes, size: UInt64(count))
    var scratch = BootBlake3Scratch()
    var digest = InlineArray<32, UInt8>(repeating: 0)
    var best = UInt64.max
    for _ in 0..<3 {
      let start = DispatchTime.now().uptimeNanoseconds
      guard let result = bootBlake3(
        archive, offset: 0, length: UInt64(count), scratch: &scratch)
      else {
        XCTFail("1 MiB member must hash")
        return
      }
      digest = result
      best = min(best, DispatchTime.now().uptimeNanoseconds - start)
    }
    var nonzeroDigest = false
    for index in 0..<32 where digest[index] != 0 { nonzeroDigest = true }
    XCTAssertTrue(nonzeroDigest)
    // Debug hosted scalar code is far slower than the boot-profile optimized
    // build, but even here linear input work is milliseconds while a quadratic
    // member scan at this size would take minutes. The two-second gate is a
    // scale regression gate, not a target-device performance claim.
    XCTAssertLessThan(best, 2_000_000_000, "BLAKE3 must remain linear in member bytes")
  }

  func testOffsetExtentComparisonAndScratchReuse() {
    var bytes = [UInt8](repeating: 0xa5, count: 2100)
    for index in 0..<2048 { bytes[52 + index] = UInt8((index * 37 + 2048) & 0xff) }
    let expectedHex = "e88e47ffc8c77a48bfd0de69f06f6cc2b7d0d18f907bccd08c5fdb89740927ae"
    var expected = [UInt8](repeating: 0, count: 32)
    var position = expectedHex.startIndex
    for index in 0..<32 {
      expected[index] = UInt8(expectedHex[position...expectedHex.index(position, offsetBy: 1)], radix: 16)!
      position = expectedHex.index(position, offsetBy: 2)
    }
    bytes.withUnsafeBytes { buffer in
      struct Source: ByteSource {
        let bytes: UnsafeRawBufferPointer
        func byteCount() -> UInt64 { UInt64(bytes.count) }
        func byteAt(_ offset: UInt64) -> UInt8 { bytes[Int(offset)] }
      }
      let source = Source(bytes: buffer)
      var scratch = BootBlake3Scratch()
      expected.withUnsafeBytes { digest in
        XCTAssertTrue(bootMemberDigestMatches(
          source, offset: 52, length: 2048, expected: digest, scratch: &scratch))
        // Reusing the scratch must not retain frontier state from the first member.
        XCTAssertTrue(bootMemberDigestMatches(
          source, offset: 52, length: 2048, expected: digest, scratch: &scratch))
        var wrong = [UInt8](expected)
        wrong[31] ^= 1
        wrong.withUnsafeBytes { changed in
          XCTAssertFalse(bootMemberDigestMatches(
            source, offset: 52, length: 2048, expected: changed, scratch: &scratch))
        }
      }
      XCTAssertNil(bootBlake3(source, offset: 53, length: 2048, scratch: &scratch))
      XCTAssertNil(bootBlake3(source, offset: UInt64.max - 7, length: 16, scratch: &scratch))
      XCTAssertFalse(bootMemberDigestMatches(
        source, offset: 52, length: 2048, expected: UnsafeRawBufferPointer(start: nil, count: 0),
        scratch: &scratch))
    }
  }
  func testIncrementalDigestMatchesOneShotAcrossChunkBoundaries() {
    struct Source: ByteSource {
      let bytes: UnsafeRawBufferPointer
      func byteCount() -> UInt64 { UInt64(bytes.count) }
      func byteAt(_ offset: UInt64) -> UInt8 { bytes[Int(offset)] }
    }
    for count in [0, 1, 63, 64, 65, 1023, 1024, 1025, 2048, 2049, 4097] {
      var bytes = [UInt8](repeating: 0, count: count)
      for index in 0..<count { bytes[index] = UInt8((index * 37 + count) & 0xff) }
      bytes.withUnsafeBytes { buffer in
        var scratch = BootBlake3Scratch()
        guard let expected = bootBlake3(
          Source(bytes: buffer), offset: 0, length: UInt64(count), scratch: &scratch)
        else {
          XCTFail("one-shot digest rejected length \(count)")
          return
        }
        for pieces in [[1], [64], [1024], [7, 1019, 3, 4096]] {
          var stream = BootBlake3Stream()
          XCTAssertTrue(UnsafeRawBufferPointer(start: nil, count: 0).isEmpty)
          XCTAssertTrue(stream.append(UnsafeRawBufferPointer(start: nil, count: 0)))
          var position = 0
          var pieceIndex = 0
          while position < count {
            let piece = min(pieces[pieceIndex % pieces.count], count - position)
            let end = position + piece
            XCTAssertTrue(stream.append(UnsafeRawBufferPointer(rebasing: buffer[position..<end])))
            position = end
            pieceIndex += 1
          }
          XCTAssertTrue(stream.append(UnsafeRawBufferPointer(start: nil, count: 0)))
          guard let streamed = stream.finish() else {
            XCTFail("stream digest rejected length \(count)")
            return
          }
          var expectedBytes: [UInt8] = []
          var streamedBytes: [UInt8] = []
          for index in 0..<32 {
            expectedBytes.append(expected[index])
            streamedBytes.append(streamed[index])
          }
          XCTAssertEqual(streamedBytes, expectedBytes, "length \(count), pieces \(pieces)")
          XCTAssertNil(stream.finish())
          XCTAssertFalse(stream.append(UnsafeRawBufferPointer(start: nil, count: 0)))
        }
      }
    }
  }

  func testOfficialBlake3DeriveKeyVectors() {
    let context: StaticString = "BLAKE3 2019-12-27 16:29:52 test vectors context"
    for (count, expected) in [
      (0, "2cc39783c223154fea8dfb7c1b1660f2ac2dcbd1c1de8277b0b0dd39b7e50d7d"),
      (63, "b6451e30b953c206e34644c6803724e9d2725e0893039cfc49584f991f451af3"),
      (64, "a5c4a7053fa86b64746d4bb688d06ad1f02a18fce9afd3e818fefaa7126bf73e"),
      (65, "51fd05c3c1cfbc8ed67d139ad76f5cf8236cd2acd26627a30c104dfd9d3ff8a8"),
      (1024, "7356cd7720d5b66b6d0697eb3177d9f8d73a4a5c5e968896eb6a689684302706"),
    ] {
      let material = (0..<count).map { UInt8($0 % 251) }
      material.withUnsafeBytes { bytes in
        guard let cv = bootDeriveSmallBlakeKey(context: context, material: bytes) else {
          XCTFail("derive_key rejected length \(count)")
          return
        }
        let words = [cv.w0, cv.w1, cv.w2, cv.w3, cv.w4, cv.w5, cv.w6, cv.w7]
        let hex = words.flatMap { word in
          (0..<4).map { UInt8(truncatingIfNeeded: word >> (8 * $0)) }
        }.map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(hex, expected, "length \(count)")
      }
    }
    [UInt8](repeating: 0, count: 1025).withUnsafeBytes {
      XCTAssertNil(bootDeriveSmallBlakeKey(context: context, material: $0))
    }
  }

}
