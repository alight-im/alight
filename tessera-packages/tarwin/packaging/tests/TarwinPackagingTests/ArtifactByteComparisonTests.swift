import Foundation
import TarwinUpdate
import XCTest

@testable import TarwinPackaging

/// Behavioral coverage for exact artifact comparison: equality is a byte
/// contract, mismatch, size difference and non-file input are no-evidence,
/// and the digest a successful comparison returns is bound to the bytes the
/// comparison pass itself read.
final class ArtifactByteComparisonTests: XCTestCase {
  private func makeOutputDirectory() throws -> URL {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
  }

  private func sha256(_ bytes: [UInt8]) -> Digest256 {
    bytes.withUnsafeBytes { SHA256.hash($0) }
  }

  func testEqualFilesMatchWithDigestOfTheirExactBytes() throws {
    let root = try makeOutputDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    // Content spans several comparison chunks so equality and the digest are
    // established across the streaming loop rather than one short read.
    var content = [UInt8](repeating: 0, count: 3 * 1024 * 1024 + 17)
    for index in content.indices { content[index] = UInt8(truncatingIfNeeded: index &* 13 &+ 5) }
    let first = root.appendingPathComponent("first")
    let second = root.appendingPathComponent("second")
    try Data(content).write(to: first)
    try Data(content).write(to: second)

    guard let result = exactPackagingFileBytesAndDigest(first, second) else {
      XCTFail("equal files must compare exact")
      return
    }
    XCTAssertEqual(result.bytes, UInt64(content.count))
    XCTAssertEqual(result.digest, sha256(content))
    XCTAssertTrue(exactPackagingFileBytes(first, second))
  }

  func testOneChangedByteIsNoEvidence() throws {
    let root = try makeOutputDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    var content = [UInt8](repeating: 0x5A, count: 2 * 1024 * 1024 + 3)
    let first = root.appendingPathComponent("first")
    let second = root.appendingPathComponent("second")
    try Data(content).write(to: first)
    content[1024 * 1024 + 1] = 0x5B
    try Data(content).write(to: second)

    XCTAssertNil(exactPackagingFileBytesAndDigest(first, second))
    XCTAssertFalse(exactPackagingFileBytes(first, second))
  }

  func testSizeDifferenceIsNoEvidence() throws {
    let root = try makeOutputDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let first = root.appendingPathComponent("first")
    let second = root.appendingPathComponent("second")
    try Data([UInt8](repeating: 0x5A, count: 1024)).write(to: first)
    try Data([UInt8](repeating: 0x5A, count: 1025)).write(to: second)

    XCTAssertNil(exactPackagingFileBytesAndDigest(first, second))
    XCTAssertNil(exactPackagingFileBytesAndDigest(second, first))
  }

  func testEmptyFilesMatchWithEmptyDigest() throws {
    let root = try makeOutputDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let first = root.appendingPathComponent("first")
    let second = root.appendingPathComponent("second")
    try Data().write(to: first)
    try Data().write(to: second)

    guard let result = exactPackagingFileBytesAndDigest(first, second) else {
      XCTFail("empty equal files must compare exact")
      return
    }
    XCTAssertEqual(result.bytes, 0)
    XCTAssertEqual(result.digest, sha256([]))
  }

  func testNonFileInputIsNoEvidence() throws {
    let root = try makeOutputDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("file")
    try Data([1]).write(to: file)

    XCTAssertNil(exactPackagingFileBytesAndDigest(file, root))
    XCTAssertNil(exactPackagingFileBytesAndDigest(root, file))
    XCTAssertNil(exactPackagingFileBytesAndDigest(root, root))
  }

  func testSymbolicLinkInputIsNoEvidence() throws {
    #if !os(Windows) && !os(WASI)
      let root = try makeOutputDirectory()
      defer { try? FileManager.default.removeItem(at: root) }
      let file = root.appendingPathComponent("file")
      let link = root.appendingPathComponent("link")
      try Data([1]).write(to: file)
      try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)

      // A link to equal bytes is not the byte object: comparison inputs are
      // regular files, never namespace indirection.
      XCTAssertNil(exactPackagingFileBytesAndDigest(file, link))
      XCTAssertNil(exactPackagingFileBytesAndDigest(link, file))
    #endif
  }

  func testAbsentInputIsNoEvidence() throws {
    let root = try makeOutputDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("file")
    try Data([1]).write(to: file)

    XCTAssertNil(exactPackagingFileBytesAndDigest(file, root.appendingPathComponent("absent")))
    XCTAssertNil(
      exactPackagingFileBytesAndDigest(
        root.appendingPathComponent("absent"), root.appendingPathComponent("also-absent")))
  }

  func testDigestBindsComparisonPassBytesNotLaterMutation() throws {
    let root = try makeOutputDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let content = [UInt8](repeating: 0xC3, count: 100_000)
    let first = root.appendingPathComponent("first")
    let second = root.appendingPathComponent("second")
    try Data(content).write(to: first)
    try Data(content).write(to: second)

    guard let before = exactPackagingFileBytesAndDigest(first, second) else {
      XCTFail("equal files must compare exact")
      return
    }
    // Mutating one side after a successful comparison must not retrovalidate:
    // the files no longer compare exact, and a fresh pass cannot reproduce
    // the earlier digest because the artifact changed.
    try Data([0x00] + content.dropFirst()).write(to: second)
    XCTAssertNil(exactPackagingFileBytesAndDigest(first, second))
    XCTAssertEqual(before.digest, sha256(content))
  }
}
