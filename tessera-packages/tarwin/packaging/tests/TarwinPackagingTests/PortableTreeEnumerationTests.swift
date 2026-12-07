import Foundation
import XCTest

#if !os(Windows) && !os(WASI)
  #if canImport(Darwin)
    import Darwin
  #elseif canImport(Glibc)
    import Glibc
  #elseif canImport(Musl)
    import Musl
  #elseif canImport(Bionic)
    import Bionic
  #endif
#endif

@testable import TarwinPackaging

/// Behavioral coverage for portable namespace enumeration: canonical `/`
/// object paths on every host, exact rejection of links and special objects
/// and the component boundary rules that keep host path spelling out of the
/// archive namespace.
final class PortableTreeEnumerationTests: XCTestCase {
  private func makeOutputDirectory() throws -> URL {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
  }

  func testNestedTreeEnumeratesCanonicalSlashPaths() throws {
    let root = try makeOutputDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(
      at: root.appendingPathComponent("TRAIN/FROM-AA"), withIntermediateDirectories: true)
    try Data([1]).write(to: root.appendingPathComponent("TRAIN-A.MAN"))
    try Data([2]).write(to: root.appendingPathComponent("TRAIN/IMAGE-A.TDL"))
    try Data([3]).write(to: root.appendingPathComponent("TRAIN/FROM-AA/IMAGE-A.TDL"))

    let objects = try enumeratePortableTree(root: root)
    let paths = objects.sorted { $0.path < $1.path }
    XCTAssertEqual(
      paths.map(\.path),
      ["TRAIN", "TRAIN-A.MAN", "TRAIN/FROM-AA", "TRAIN/FROM-AA/IMAGE-A.TDL", "TRAIN/IMAGE-A.TDL"]
      .sorted())
    XCTAssertEqual(
      paths.first { $0.path == "TRAIN" }?.isDirectory, true)
    XCTAssertEqual(
      paths.first { $0.path == "TRAIN/FROM-AA/IMAGE-A.TDL" }?.isDirectory, false)
  }

  func testSymbolicLinkInsideTreeIsNonRegularDamage() throws {
    #if !os(Windows) && !os(WASI)
      let root = try makeOutputDirectory()
      defer { try? FileManager.default.removeItem(at: root) }
      try Data([1]).write(to: root.appendingPathComponent("TRAIN-A.MAN"))
      try FileManager.default.createDirectory(
        at: root.appendingPathComponent("TRAIN"), withIntermediateDirectories: true)
      try FileManager.default.createSymbolicLink(
        at: root.appendingPathComponent("TRAIN/LINK.TDL"),
        withDestinationURL: root.appendingPathComponent("TRAIN-A.MAN"))

      XCTAssertThrowsError(try enumeratePortableTree(root: root)) { error in
        guard case PortableTreeEnumerationError.nonRegularObject(let path) = error else {
          XCTFail("expected nonRegularObject, got \(error)")
          return
        }
        // The failure names the offending object by its canonical namespace
        // path, not a host spelling.
        XCTAssertEqual(path, "TRAIN/LINK.TDL")
      }
    #endif
  }

  func testSymbolicLinkToAbsentTargetIsNonRegularDamage() throws {
    #if !os(Windows) && !os(WASI)
      let root = try makeOutputDirectory()
      defer { try? FileManager.default.removeItem(at: root) }
      try FileManager.default.createSymbolicLink(
        at: root.appendingPathComponent("DANGLING"),
        withDestinationURL: root.appendingPathComponent("absent-target"))

      XCTAssertThrowsError(try enumeratePortableTree(root: root)) { error in
        guard case PortableTreeEnumerationError.nonRegularObject = error else {
          XCTFail("expected nonRegularObject, got \(error)")
          return
        }
      }
    #endif
  }

  func testSpecialObjectInsideTreeIsNonRegularDamage() throws {
    #if !os(Windows) && !os(WASI)
      let root = try makeOutputDirectory()
      defer { try? FileManager.default.removeItem(at: root) }
      guard mkfifo(root.appendingPathComponent("PIPE").path, 0o600) == 0 else {
        throw XCTSkip("mkfifo is unavailable on this host")
      }

      XCTAssertThrowsError(try enumeratePortableTree(root: root)) { error in
        guard case PortableTreeEnumerationError.nonRegularObject(let path) = error else {
          XCTFail("expected nonRegularObject, got \(error)")
          return
        }
        XCTAssertEqual(path, "PIPE")
      }
    #endif
  }

  func testAbsentRootIsUnreadableRoot() throws {
    let root = try makeOutputDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    XCTAssertThrowsError(try enumeratePortableTree(root: root.appendingPathComponent("absent"))) {
      error in
      guard case PortableTreeEnumerationError.unreadableRoot = error else {
        XCTFail("expected unreadableRoot, got \(error)")
        return
      }
    }
  }

  func testBackslashFilenameRemainsOneComponent() throws {
    #if !os(Windows) && !os(WASI)
      let root = try makeOutputDirectory()
      defer { try? FileManager.default.removeItem(at: root) }
      // A POSIX filename may carry a literal backslash. That byte is part of
      // the one component: it must never enumerate as a nested directory path
      // the way a host separator spelling would.
      try Data([1]).write(to: root.appendingPathComponent("A\\B"))
      let objects = try enumeratePortableTree(root: root)
      XCTAssertEqual(objects.count, 1)
      XCTAssertEqual(objects.first?.path, "A\\B")
      XCTAssertEqual(objects.first?.isDirectory, false)
    #endif
  }

  func testDirectoryNestedBelowFileNameIsNotTraversedAsDirectory() throws {
    let root = try makeOutputDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    // Enumeration order is deliberately unspecified, but depth and kind are
    // exact: a nested directory yields its own object plus the objects it
    // contains, each carrying the complete component chain.
    try FileManager.default.createDirectory(
      at: root.appendingPathComponent("outer/inner"), withIntermediateDirectories: true)
    try Data([1]).write(to: root.appendingPathComponent("outer/inner/object"))
    let objects = try enumeratePortableTree(root: root)
    XCTAssertEqual(objects.count, 3)
    XCTAssertEqual(
      Set(objects.map(\.path)), ["outer", "outer/inner", "outer/inner/object"])
  }
}
