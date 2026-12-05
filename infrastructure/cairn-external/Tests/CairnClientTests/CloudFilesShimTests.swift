//! The Cloud Files shim's portable surface — `cloud.rs`'s identity wire
//! format compiles on every host even though `CairnCloudFiles` itself
//! only builds on Windows, so it is unit-tested here.

import Testing

@testable import CairnExternalFramework

@Suite("cloud files shim")
struct CloudFilesShimTests {
  /// `dir_identity`: `d\0<path>`.
  @Test
  func testDirIdentity() {
    #expect(dirIdentity("a/b") == [0x64, 0] + Array("a/b".utf8))
    #expect(dirIdentity("") == [0x64, 0])
  }

  /// `file_identity`: `f\0<blob>`.
  @Test
  func testFileIdentity() {
    #expect(fileIdentity("b1") == [0x66, 0] + Array("b1".utf8))
    #expect(fileIdentity("") == [0x66, 0])
  }

  /// `parse_identity` round-trips what the encoders write, and an empty
  /// identity is the sync root's own directory.
  @Test
  func testParseIdentityRoundTrips() {
    #expect(parseCloudIdentity([]) == .directory(""))
    #expect(parseCloudIdentity(dirIdentity("a/b")) == .directory("a/b"))
    #expect(parseCloudIdentity(fileIdentity("b1")) == .file(blob: "b1"))
    // `d` with no separator is still the empty directory path.
    #expect(parseCloudIdentity([0x64]) == .directory(""))
    // A bare `f` never parsed as a file — the separator is required.
    #expect(parseCloudIdentity([0x66]) == nil)
    #expect(parseCloudIdentity([0x66, 0]) == .file(blob: ""))
    // An unknown tag, a missing separator and non-UTF8 payloads refuse.
    #expect(parseCloudIdentity([0x78, 0] + Array("x".utf8)) == nil)
    #expect(parseCloudIdentity([0x64, 0x41]) == nil)
    #expect(parseCloudIdentity([0x66, 0, 0xFF, 0xFE]) == nil)
  }

  /// `identity_for`: directory entries carry their repository path, file
  /// entries their blob, and `dir` joins through `join`.
  @Test
  func testIdentityFor() {
    let file = ViewEntry(name: "f.txt", kind: "file", id: "b1")
    let directory = ViewEntry(name: "d", kind: "dir", id: "t1")
    #expect(cloudIdentityFor(dir: "a", entry: file) == fileIdentity("b1"))
    #expect(cloudIdentityFor(dir: "a", entry: directory) == dirIdentity("a/d"))
    #expect(cloudIdentityFor(dir: "", entry: directory) == dirIdentity("d"))
    // A file keeps its blob identity even in a nested folder.
    let nested = ViewEntry(name: "g", kind: "file", id: "b2")
    #expect(cloudIdentityFor(dir: "a/d", entry: nested) == fileIdentity("b2"))
  }
}
