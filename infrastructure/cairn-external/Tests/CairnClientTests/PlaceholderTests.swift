//! `siblingURL` builds the files a directory URL gets from `with_extension`
//! — `toy` → `toy.inodes`, `toy.tmp-…`. A directory URL that keeps its
//! directory flag makes `open(2)` fail with `ENOTDIR`; these tests cover
//! the shape hydrate and the inode journal depend on.

import Foundation
import Testing
@testable import CairnExternalFramework

struct PlaceholderTests {
  @Test func testSiblingOfADirectoryUrlIsAFileUrl() throws {
    let scratch = FileManager.default.temporaryDirectory
      .appendingPathComponent("cairn-test-\(UUID().uuidString)")
    let files = scratch.appendingPathComponent("toy", isDirectory: true)
    try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: scratch) }

    var filesPath = files.path(percentEncoded: false)
    if filesPath.hasSuffix("/") { filesPath.removeLast() }
    for ext in ["inodes", "port", "tmp-\(randomSuffix())", "inodes-tmp"] {
      let sibling = siblingURL(files, extension: ext)
      #expect(sibling.path(percentEncoded: false) == "\(filesPath).\(ext)")
      #expect(!sibling.hasDirectoryPath)
      try Data("x".utf8).write(to: sibling)
      try FileManager.default.removeItem(at: sibling)
    }
  }

  @Test func releasingABackingRemovesItsProjectionSidecars() throws {
    let scratch = FileManager.default.temporaryDirectory
      .appendingPathComponent("cairn-test-\(UUID().uuidString)")
    let files = scratch.appendingPathComponent("toy.files", isDirectory: true)
    let root = scratch.appendingPathComponent("toy", isDirectory: true)
    try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: scratch) }
    try Data("local work".utf8).write(to: files.appendingPathComponent("edited.txt"))
    let journal = siblingURL(files, extension: "inodes")
    let port = siblingURL(files, extension: "port")
    try Data("journal".utf8).write(to: journal)
    try Data("port".utf8).write(to: port)

    try releaseBacking(root: root, files: files)

    #expect(
      !FileManager.default.fileExists(atPath: journal.path(percentEncoded: false))
        && !FileManager.default.fileExists(atPath: port.path(percentEncoded: false))
        && FileManager.default.fileExists(
          atPath: root.appendingPathComponent("edited.txt").path(percentEncoded: false)))
  }

  @Test func testSiblingUrlReplacesAnExtensionLikeRustsWithExtension() {
    let journal = URL(fileURLWithPath: "/tmp/x/toy.inodes", isDirectory: false)
    #expect(
      siblingURL(journal, extension: "inodes-tmp").path(percentEncoded: false)
        == "/tmp/x/toy.inodes-tmp")
  }
}
