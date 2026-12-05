//! Ports of `client/src/offline.rs`'s `#[cfg(test)]` module — the archive
//! round-trip and the malicious-path rejection.

import Foundation
import Testing

@testable import CairnExternalFramework

@Test
func testPatchBinaryRoundtripAndDelta() throws {
  let dir = FileManager.default.temporaryDirectory
    .appendingPathComponent("cairn-test-\(UUID().uuidString)")
  defer { try? FileManager.default.removeItem(at: dir) }
  let root = dir.appendingPathComponent("work")
  let bytes = Data([0, 0xff, 0, 3, 5])
  let id = blobId(of: bytes)
  let manifest = Manifest(
    kind: "snapshot", repo: "tessera", base: 0, sequence: 7,
    files: [ArchiveFile(path: "a.bin", blob: id, executable: false)])
  let snapshot = dir.appendingPathComponent("snapshot.zst")
  try Offline.encode(manifest: manifest, blobs: [id: bytes], to: snapshot)
  _ = try Offline.unpack(archive: snapshot, to: root)
  try Data([8, 0, 7]).write(to: root.appendingPathComponent("a.bin"))
  try Data("hello".utf8).write(to: root.appendingPathComponent("b.txt"))
  let patchFile = dir.appendingPathComponent("patch.zst")
  _ = try Offline.patch(root: root, to: patchFile, title: "test", description: "")
  let (result, blobs) = try Offline.decode(archive: patchFile)
  #expect(result.files.count == 2)
  #expect(blobs.count == 2)
  #expect(result.base == 7)
  try Data([0, 0xff, 0, 3, 5]).write(to: root.appendingPathComponent("a.bin"))
  try FileManager.default.removeItem(at: root.appendingPathComponent("b.txt"))
  let next = Data([42, 0])
  let nextId = blobId(of: next)
  let delta = Manifest(
    kind: "delta", repo: "tessera", base: 7, sequence: 9,
    files: [ArchiveFile(path: "a.bin", blob: nextId, executable: false)])
  let deltaFile = dir.appendingPathComponent("delta.zst")
  try Offline.encode(manifest: delta, blobs: [nextId: next], to: deltaFile)
  _ = try Offline.unpack(archive: deltaFile, to: root)
  #expect(try Data(contentsOf: root.appendingPathComponent("a.bin")) == Data([42, 0]))
  #expect(try Offline.current(at: root).sequence == 9)
}

@Test
func testMaliciousArchivePathIsRejected() throws {
  let dir = FileManager.default.temporaryDirectory
    .appendingPathComponent("cairn-test-\(UUID().uuidString)")
  defer { try? FileManager.default.removeItem(at: dir) }
  let id = blobId(of: Data("x".utf8))
  let manifest = Manifest(
    kind: "snapshot", repo: "mono", base: 0, sequence: 1,
    files: [ArchiveFile(path: "../outside", blob: id, executable: false)])
  let archive = dir.appendingPathComponent("bad.zst")
  try Offline.encode(manifest: manifest, blobs: [id: Data("x".utf8)], to: archive)
  #expect(throws: (any Error).self) {
    _ = try Offline.unpack(archive: archive, to: dir.appendingPathComponent("root"))
  }
}
