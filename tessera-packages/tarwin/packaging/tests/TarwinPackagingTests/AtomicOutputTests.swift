import Foundation
import XCTest

@testable import TarwinPackaging

final class AtomicOutputTests: XCTestCase {
  private func makeOutputDirectory() throws -> URL {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
  }

  func testMovePublishesOutputAndNeverReplacesExistingBytes() throws {
    let root = try makeOutputDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let staging = root.appendingPathComponent("staging")
    let final = root.appendingPathComponent("output")

    try Data([1, 2, 3]).write(to: staging)
    XCTAssertTrue(moveAtomicOutputIntoPlace(staging: staging, final: final))
    XCTAssertEqual(try Data(contentsOf: final), Data([1, 2, 3]))
    XCTAssertFalse(FileManager.default.fileExists(atPath: staging.path))

    try Data([9]).write(to: staging)
    XCTAssertFalse(moveAtomicOutputIntoPlace(staging: staging, final: final))
    XCTAssertEqual(try Data(contentsOf: final), Data([1, 2, 3]))
    XCTAssertEqual(try Data(contentsOf: staging), Data([9]))
  }

  func testMoveNeverReplacesDanglingSymbolicLink() throws {
    #if !os(Windows) && !os(WASI)
      let root = try makeOutputDirectory()
      defer { try? FileManager.default.removeItem(at: root) }
      let staging = root.appendingPathComponent("staging")
      let final = root.appendingPathComponent("output")
      try Data([1]).write(to: staging)
      try FileManager.default.createSymbolicLink(
        at: final, withDestinationURL: root.appendingPathComponent("absent-target"))

      XCTAssertFalse(moveAtomicOutputIntoPlace(staging: staging, final: final))
      let attributes = try FileManager.default.attributesOfItem(atPath: final.path)
      XCTAssertEqual(attributes[.type] as? FileAttributeType, .typeSymbolicLink)
      XCTAssertEqual(try Data(contentsOf: staging), Data([1]))
    #endif
  }
}
