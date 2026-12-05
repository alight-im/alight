import Foundation
import Testing

@testable import CairnExternalFramework

/// A server double for corruption-recovery tests.
private actor ChaosWorkspaceApi: WorkspaceApi {
  var items: [SnapshotFile]
  var blobs: [String: Data]
  var malformedFilesAnswer = false
  private(set) var filesRequests = 0

  init(items: [SnapshotFile] = [], blobs: [String: Data] = [:]) {
    self.items = items
    self.blobs = blobs
  }

  func get(_ path: String) async throws -> JSONValue {
    if path.contains("/files?") {
      filesRequests += 1
      if malformedFilesAnswer {
        return .object([
          "items": .array([
            .object([
              "path": .number(1),
              "blob": .string(String(repeating: "f", count: 64)),
              "executable": .bool(false),
              "size": .null,
            ])
          ])
        ])
      }
      return .object([
        "items": .array(items.map { item in
          .object([
            "path": .string(item.path),
            "blob": .string(item.blob),
            "executable": .bool(item.executable),
            "size": item.size.map { .number(Double($0)) } ?? .null,
          ])
        })
      ])
    }
    throw ClientError("unexpected GET \(path)")
  }

  func useMalformedFilesAnswer() {
    malformedFilesAnswer = true
  }

  func post(_ path: String, body: JSONValue) async throws -> JSONValue {
    throw ClientError("unexpected POST \(path)")
  }

  func postBytes(_ path: String, _ body: Data) async throws -> JSONValue {
    throw ClientError("unexpected POST \(path)")
  }

  func bytes(_ path: String) async throws -> Data {
    throw ClientError("unexpected bytes \(path)")
  }

  func blob(_ id: String) async throws -> Data {
    guard let bytes = blobs[id] else { throw ClientError("missing blob \(id)") }
    return bytes
  }

  func blobsPack(_ ids: [String]) async throws -> [Data]? {
    nil
  }

  func uploadMissing(_ files: [(blobId: String, path: URL)]) async throws -> Int {
    0
  }

  func main(repo: String) async throws -> UInt64 {
    7
  }
}

private func chaosHome(_ name: String) throws -> URL {
  let home = FileManager.default.temporaryDirectory
    .appendingPathComponent("cairn-chaos-\(name)-\(UUID().uuidString)", isDirectory: true)
  try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  return home
}

private func corruptingByte(_ bytes: inout Data, at offset: Int) {
  bytes[offset] ^= 0x01
}

@Test
func testBitFlippedSnapshotCacheIsRejectedRefetchedAndRepaired() async throws {
  let home = try chaosHome("snapshot-bitflip")
  defer { try? FileManager.default.removeItem(at: home) }
  let store = LocalStore(home: home)
  let blob = String(repeating: "a", count: 64)
  let document = SnapshotDocument(sequence: 7, items: [
    SnapshotFile(path: "dir/file.txt", blob: blob, executable: false, size: 5)
  ])
  try store.saveSnapshot(document, repo: "mono", sequence: 7, prefix: "")

  let url = store.snapshotFile(repo: "mono", sequence: 7, prefix: "")
  var damaged = try Data(contentsOf: url)
  // The first row's path length begins here. Without authentication this
  // kind of flip can change what the scanner believes about the tree.
  corruptingByte(&damaged, at: 24)
  try damaged.write(to: url)
  #expect(store.loadSnapshot(repo: "mono", sequence: 7, prefix: "") == nil)

  let api = ChaosWorkspaceApi(items: document.items)
  let view = View(repo: "mono", prefix: "", store: store)
  let snapshot = try await view.snapshot(api: api, at: 7)
  #expect(await api.filesRequests == 1)
  #expect(snapshot["dir"]?.map(\.name) == ["file.txt"])
  #expect(store.loadSnapshot(repo: "mono", sequence: 7, prefix: "") == document)
}

@Test
func testMalformedFilesAnswerFailsInsteadOfBecomingAnEmptyTree() async throws {
  let home = try chaosHome("malformed-files")
  defer { try? FileManager.default.removeItem(at: home) }
  let store = LocalStore(home: home)
  let api = ChaosWorkspaceApi()
  await api.useMalformedFilesAnswer()
  let view = View(repo: "mono", prefix: "", store: store)

  do {
    _ = try await view.snapshot(api: api, at: 3)
    Issue.record("a malformed files row should have failed")
  } catch let error as ClientError {
    #expect(error.description == "a files row is malformed")
  }
  #expect(store.loadSnapshot(repo: "mono", sequence: 3, prefix: "") == nil)
}

@Test
func testTruncatedSnapshotCacheIsRejectedRatherThanPartiallyTrusted() async throws {
  let home = try chaosHome("snapshot-truncate")
  defer { try? FileManager.default.removeItem(at: home) }
  let store = LocalStore(home: home)
  let blob = String(repeating: "b", count: 64)
  try store.saveSnapshot(
    SnapshotDocument(sequence: 9, items: [
      SnapshotFile(path: "one.txt", blob: blob, executable: false, size: 3)
    ]),
    repo: "mono", sequence: 9, prefix: "")

  let url = store.snapshotFile(repo: "mono", sequence: 9, prefix: "")
  var damaged = try Data(contentsOf: url)
  damaged.removeLast()
  try damaged.write(to: url)
  #expect(store.loadSnapshot(repo: "mono", sequence: 9, prefix: "") == nil)
}

@Test
func testBitFlippedFileHashCacheIsRejectedAndCanBeRewritten() throws {
  let home = try chaosHome("hash-bitflip")
  defer { try? FileManager.default.removeItem(at: home) }
  let store = LocalStore(home: home)
  let blob = String(repeating: "c", count: 64)
  let row = CachedFileHash(
    path: "/workspace/file.txt", length: 5, seconds: 10, nanoseconds: 11,
    inode: 12, changedSeconds: 13, changedNanoseconds: 14, mode: 0o644, blobId: blob)
  try store.saveFileHashes(id: "workspace", [row.path: row])

  let url = store.hashesFile(id: "workspace")
  var damaged = try Data(contentsOf: url)
  corruptingByte(&damaged, at: 20)
  try damaged.write(to: url)
  #expect(store.loadFileHashes(id: "workspace").isEmpty)

  try store.saveFileHashes(id: "workspace", [row.path: row])
  #expect(store.loadFileHashes(id: "workspace")[row.path] == row)
}

@Test
func testCorruptCachedBlobIsNotTrustedAndIsReplacedByAVerifiedDownload() async throws {
  let home = try chaosHome("blob-cache")
  defer { try? FileManager.default.removeItem(at: home) }
  let cache = BlobCache(directory: home.appendingPathComponent("blobs", isDirectory: true))
  let bytes = Data("correct contents".utf8)
  let id = blobId(of: bytes)
  let path = await cache.path(of: id)
  try FileManager.default.createDirectory(
    at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
  try Data("garbage".utf8).write(to: path)

  let api = ChaosWorkspaceApi(blobs: [id: bytes])
  #expect(try await cache.get(api: api, id: id) == bytes)
  #expect(try Data(contentsOf: path) == bytes)
}

@Test
func testDamagedServerBlobFailsClearlyAndIsNeverWrittenToCache() async throws {
  let home = try chaosHome("damaged-server-blob")
  defer { try? FileManager.default.removeItem(at: home) }
  let cache = BlobCache(directory: home.appendingPathComponent("blobs", isDirectory: true))
  let wanted = blobId(of: Data("wanted".utf8))
  let api = ChaosWorkspaceApi(blobs: [wanted: Data("wrong".utf8)])

  do {
    _ = try await cache.get(api: api, id: wanted)
    Issue.record("a blob whose bytes do not hash to its id should fail")
  } catch let error as ClientError {
    #expect(error.description == "blob \(wanted) arrived damaged")
  }
  let path = await cache.path(of: wanted)
  #expect(!FileManager.default.fileExists(atPath: path.path(percentEncoded: false)))
}
