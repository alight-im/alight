import Foundation
@testable import KwiftDB
import Testing

/// Manifest installation publishes the completely written replacement file and
/// leaves no partially installed inventory behind.
@Suite("Manifest installation")
struct ManifestFileTests {
  @Test("installing a replacement publishes its complete contents")
  func replacementPublishesCompleteContents() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "manifest-\(UUID().uuidString)")
    defer {
      do { try FileManager.default.removeItem(at: root) } catch { Issue.record("could not remove \(root.path): \(error)") }
    }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

    var first = ManifestFile.fresh()
    try ManifestFile.store(first, in: root)
    first.nextFile = DatabaseUInt(41)
    first.lastSequence = DatabaseUInt(40)
    first.log = DatabaseUInt(39)
    try ManifestFile.store(first, in: root)

    let loaded = try ManifestFile.load(from: root)
    #expect(loaded.text() == first.text())
    #expect(!FileManager.default.fileExists(atPath: root.appending(path: ManifestFile.next).path))
  }

  @Test("the file move replaces an existing destination")
  func moveReplacesExistingDestination() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "manifest-move-\(UUID().uuidString)")
    defer {
      do { try FileManager.default.removeItem(at: root) } catch { Issue.record("could not remove \(root.path): \(error)") }
    }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let source = root.appending(path: "replacement")
    let destination = root.appending(path: "current")
    try Data("old".utf8).write(to: destination)
    try Data("new".utf8).write(to: source)

    try AtomicFileMove.move(source: source, to: destination)

    #expect(try Data(contentsOf: destination) == Data("new".utf8))
    #expect(!FileManager.default.fileExists(atPath: source.path))
  }
}
