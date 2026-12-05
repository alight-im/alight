//! `client/src/cache.rs` carries no `#[test]`s; these cover what the port
//! promises: the server's BLAKE3 address, blob-id validation, on-disk
//! reuse and one download per blob.

import Foundation
import Testing

@testable import CairnExternalFramework

/// A `WorkspaceApi` that answers `blob(_:)` from memory and counts calls.
private actor FakeApi: WorkspaceApi {
  var calls = 0
  var contents: [String: Data] = [:]

  func put(_ id: String, _ data: Data) {
    contents[id] = data
  }

  func get(_ path: String) async throws -> JSONValue { .null }
  func post(_ path: String, body: JSONValue) async throws -> JSONValue { .null }
  func postBytes(_ path: String, _ body: Data) async throws -> JSONValue { .null }
  func bytes(_ path: String) async throws -> Data { Data() }
  func blob(_ id: String) async throws -> Data {
    calls += 1
    // Give a second concurrent reader time to join the same download.
    try await Task.sleep(nanoseconds: 50_000_000)
    guard let data = contents[id] else { throw ClientError("no blob \(id)") }
    return data
  }
  func blobsPack(_ ids: [String]) async throws -> [Data]? { nil }
  func uploadMissing(_ files: [(blobId: String, path: URL)]) async throws -> Int { 0 }
  func main(repo: String) async throws -> UInt64 { 0 }
}

@Test
func testBlobIdIsTheServersAddress() {
  // BLAKE3 of "hello" — the same address the server computes.
  #expect(
    blobId(of: Data("hello".utf8))
      == "ea8f163db38682925e4491c5e58d4bb3506ef8c14eb78a86e908c5624a67200f")
}

@Test
func testIsBlobId() {
  #expect(isBlobId("ea8f163db38682925e4491c5e58d4bb3506ef8c14eb78a86e908c5624a67200f"))
  #expect(!isBlobId("ea8f"))
  #expect(!isBlobId("z" + String(repeating: "0", count: 63)))
  #expect(!isBlobId("G" + String(repeating: "a", count: 63)))
}

@Test
func testBlobCacheCachesAndCoalesces() async throws {
  let directory = FileManager.default.temporaryDirectory
    .appendingPathComponent("cairn-test-\(UUID().uuidString)")
  defer { try? FileManager.default.removeItem(at: directory) }
  let cache = BlobCache(directory: directory)
  let api = FakeApi()
  let payload = Data("contents".utf8)
  let id = blobId(of: payload)
  await api.put(id, payload)
  // Two readers of the same blob share one download.
  async let first: Data = cache.get(api: api, id: id)
  async let second: Data = cache.get(api: api, id: id)
  let (a, b) = try await (first, second)
  #expect(a == payload)
  #expect(b == payload)
  #expect(await api.calls == 1)
  // A later read comes from disk, not the api.
  _ = try await cache.get(api: api, id: id)
  #expect(await api.calls == 1)
  // Not a blob id at all.
  await #expect(throws: (any Error).self) {
    _ = try await cache.get(api: api, id: "not-a-blob")
  }
}
