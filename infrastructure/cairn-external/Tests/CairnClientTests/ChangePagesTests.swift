import Foundation
import Testing

@testable import CairnExternalFramework

/// Answers `/changes` from `paths` a page of two at a time, after the `after`
/// path it is asked with, and records each query.
private actor PagingApi: WorkspaceApi {
  let paths: [String]
  private(set) var queries: [String] = []

  init(paths: [String]) { self.paths = paths }

  func get(_ path: String) async throws -> JSONValue {
    queries.append(path)
    guard let components = URLComponents(string: path) else { throw ClientError("bad query \(path)") }
    let after = components.queryItems?.first { $0.name == "after" }?.value
    let start = after.flatMap { paths.firstIndex(of: $0).map { $0 + 1 } } ?? 0
    let page = Array(paths[start..<min(start + 2, paths.count)])
    var answer: [String: JSONValue] = [
      "items": .array(page.map { .object(["path": .string($0)]) })
    ]
    if start + 2 < paths.count, let last = page.last { answer["next"] = .string(last) }
    return .object(answer)
  }
  func post(_ path: String, body: JSONValue) async throws -> JSONValue { .null }
  func postBytes(_ path: String, _ body: Data) async throws -> JSONValue { .null }
  func bytes(_ path: String) async throws -> Data { Data() }
  func blob(_ id: String) async throws -> Data { throw ClientError("no blobs here") }
  func blobsPack(_ ids: [String]) async throws -> [Data]? { nil }
  func uploadMissing(_ files: [(blobId: String, path: URL)]) async throws -> Int { 0 }
  func main(repo: String) async throws -> UInt64 { 0 }
}

@Suite("following /changes pages")
struct ChangePagesTests {
  /// Every page is asked for in turn, from the `next` path of the one before,
  /// and the rows come back whole and in order.
  @Test func everyPageIsFollowed() async throws {
    let paths = ["a/1", "a/c 2", "a-b", "k/x", "m"]
    let api = PagingApi(paths: paths)
    let rows = try await changeRows(api: api, repo: "repo", from: 1, to: 9, path: "")
    #expect(rows.compactMap { $0["path"]?.string } == paths)
    #expect(await api.queries.count == 3)
  }
}
