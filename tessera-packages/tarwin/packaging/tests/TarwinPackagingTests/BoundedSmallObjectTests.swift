import Foundation
import XCTest

@testable import TarwinPackaging

/// Behavioral coverage for bounded small-object input: allocation is decided
/// by the format maximum rather than the host file's size, exact-boundary
/// objects are accepted, one byte past the maximum is oversize damage and
/// unreadable input is one uniform failure.
final class BoundedSmallObjectTests: XCTestCase {
  private enum TestReadError: Error, Equatable {
    case unreadable
    case oversized
  }

  private func makeOutputDirectory() throws -> URL {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
  }

  private func readBounded(_ path: String, maximum: Int) throws -> [UInt8] {
    try readBoundedSmallObject(
      path: path, maximumBytes: maximum,
      unreadable: { _ in TestReadError.unreadable }, oversized: { TestReadError.oversized })
  }

  func testExactMaximumObjectIsAccepted() throws {
    let root = try makeOutputDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let object = root.appendingPathComponent("object")
    let content = [UInt8](repeating: 0xAB, count: 4096)
    try Data(content).write(to: object)

    XCTAssertEqual(try readBounded(object.path, maximum: 4096), content)
  }

  func testOneBytePastMaximumIsOversize() throws {
    let root = try makeOutputDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let object = root.appendingPathComponent("object")
    try Data([UInt8](repeating: 0xAB, count: 4097)).write(to: object)

    XCTAssertThrowsError(try readBounded(object.path, maximum: 4096)) { error in
      XCTAssertEqual(error as? TestReadError, .oversized)
    }
  }

  func testEmptyObjectIsAcceptedWithinAnyBound() throws {
    let root = try makeOutputDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let object = root.appendingPathComponent("object")
    try Data().write(to: object)

    XCTAssertEqual(try readBounded(object.path, maximum: 1), [])
  }

  func testAbsentObjectIsUniformUnreadableFailure() throws {
    let root = try makeOutputDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    XCTAssertThrowsError(try readBounded(root.appendingPathComponent("absent").path, maximum: 16)) {
      error in
      XCTAssertEqual(error as? TestReadError, .unreadable)
    }
  }

  func testTruncatedAndOversizedDoNotShareFailureIdentity() throws {
    let root = try makeOutputDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let object = root.appendingPathComponent("object")
    // Content well past the bound still fails as oversize, never as
    // unreadable: the two contract failures stay distinguishable.
    try Data([UInt8](repeating: 0x01, count: 1 << 20)).write(to: object)
    XCTAssertThrowsError(try readBounded(object.path, maximum: 128)) { error in
      XCTAssertEqual(error as? TestReadError, .oversized)
    }
  }

  func testLargeExactBoundContentReadsComplete() throws {
    let root = try makeOutputDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let object = root.appendingPathComponent("object")
    // A object exactly at a large bound exercises the repeated-read loop:
    // partial host reads must accumulate rather than truncating acceptance.
    var content = [UInt8](repeating: 0, count: 300_000)
    for index in content.indices { content[index] = UInt8(truncatingIfNeeded: index &* 31 &+ 7) }
    try Data(content).write(to: object)

    XCTAssertEqual(try readBounded(object.path, maximum: 300_000), content)
    XCTAssertThrowsError(try readBounded(object.path, maximum: 299_999)) { error in
      XCTAssertEqual(error as? TestReadError, .oversized)
    }
  }
}
