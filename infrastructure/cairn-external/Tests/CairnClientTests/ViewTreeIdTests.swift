@testable import CairnExternalFramework
import Foundation
import Testing

/// A repository of two sequences: `b` changed between them, `a` (and
/// `a/deep` under it) did not, so their tree ids are the same in both.
private let rootListings: [UInt64: (id: String, entries: [(String, String, String)])] = [
  1: ("R1", [("a", "dir", "A1"), ("b", "dir", "B1")]),
  2: ("R2", [("a", "dir", "A1"), ("b", "dir", "B2")]),
]
private let trees: [String: [(String, String, String)]] = [
  "A1": [("deep", "dir", "D1")],
  "D1": [("f.txt", "file", "blob-f")],
  "B1": [("old.txt", "file", "blob-old")],
  "B2": [("new.txt", "file", "blob-new")],
]
/// What listing by path answers, for a server that refuses folders by id.
private let pathListings: [String: [(String, String, String)]] = [
  "a": [("deep", "dir", "D1")],
  "a/deep": [("f.txt", "file", "blob-f")],
]

private func entriesJSON(_ entries: [(String, String, String)]) -> JSONValue {
  .array(entries.map { name, kind, id in
    .object(["name": .string(name), "kind": .string(kind), "id": .string(id), "executable": .bool(false)])
  })
}

/// A `WorkspaceApi` answering folder listings from the repository above and
/// recording every path it was asked for.
private actor RecordingApi: WorkspaceApi {
  private(set) var requests: [String] = []
  private var transientTreeFailures = 0
  let foldersById: Bool

  init(foldersById: Bool = true) {
    self.foldersById = foldersById
  }

  func failTreesTransiently() {
    transientTreeFailures += 1
  }

  func get(_ path: String) async throws -> JSONValue {
    requests.append(path)
    if let range = path.range(of: "/trees/") {
      guard foldersById else { throw ClientError("403 forbidden: list by path") }
      if transientTreeFailures > 0 {
        transientTreeFailures -= 1
        throw ClientError("502 bad gateway")
      }
      let treeId = String(path[range.upperBound...])
      guard let entries = trees[treeId] else { throw ClientError("404 not found") }
      return .object(["id": .string(treeId), "entries": entriesJSON(entries)])
    }
    let query = URLComponents(string: "https://cairn.test\(path)")?.queryItems ?? []
    let folder = query.first { $0.name == "path" }?.value ?? ""
    let sequence = UInt64(query.first { $0.name == "at" }?.value ?? "") ?? 0
    if folder.isEmpty, let root = rootListings[sequence] {
      return .object(["id": .string(root.id), "entries": entriesJSON(root.entries)])
    }
    guard let entries = pathListings[folder] else { throw ClientError("not found") }
    return .object(["entries": entriesJSON(entries)])
  }

  func post(_ path: String, body: JSONValue) async throws -> JSONValue { throw ClientError("unused") }
  func postBytes(_ path: String, _ body: Data) async throws -> JSONValue { throw ClientError("unused") }
  func bytes(_ path: String) async throws -> Data { throw ClientError("unused") }
  func blob(_ id: String) async throws -> Data { throw ClientError("unused") }
  func blobsPack(_ ids: [String]) async throws -> [Data]? { nil }
  func uploadMissing(_ files: [(blobId: String, path: URL)]) async throws -> Int { 0 }
  func main(repo: String) async throws -> UInt64 { 2 }
}

/// A Cairn home in a temporary folder, removed when the test ends.
private struct TemporaryHome: ~Copyable {
  let store: LocalStore

  init() throws {
    let home = FileManager.default.temporaryDirectory
      .appendingPathComponent("cairn-view-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    store = LocalStore(home: home)
  }

  deinit {
    do {
      try FileManager.default.removeItem(at: store.home)
    } catch {
      Issue.record("remove temporary home: \(error)")
    }
  }
}

@Suite("Folders by tree id")
struct ViewTreeIdTests {
  /// Moving to a sequence where a folder did not change costs nothing for it:
  /// only the new root is asked for.
  @Test func testUnchangedFoldersAreNotFetchedAgainAtANewSequence() async throws {
    let home = try TemporaryHome()
    let api = RecordingApi()
    let view = View(repo: "r", prefix: "", store: home.store)

    let first = try await view.list(api: api, at: 1, directory: "a/deep")
    #expect(first.map(\.name) == ["f.txt"])
    #expect(await api.requests == ["/repos/r/tree?path=&at=1", "/repos/r/trees/A1", "/repos/r/trees/D1"])

    let second = try await view.list(api: api, at: 2, directory: "a/deep")
    #expect(second == first)
    #expect(await api.requests.count == 4)
    #expect(await api.requests.last == "/repos/r/tree?path=&at=2")

    // The folder that did change is fetched once, by its new id.
    #expect(try await view.list(api: api, at: 2, directory: "b").map(\.name) == ["new.txt"])
    #expect(await api.requests.last == "/repos/r/trees/B2")
  }

  /// Folders kept on disk outlive the view: a restarted daemon asks only for
  /// the root of the sequence it lists.
  @Test func testFoldersKeptOnDiskSurviveARestart() async throws {
    let home = try TemporaryHome()
    _ = try await View(repo: "r", prefix: "", store: home.store)
      .list(api: RecordingApi(), at: 1, directory: "a/deep")

    let api = RecordingApi()
    let restarted = View(repo: "r", prefix: "", store: home.store)
    #expect(try await restarted.list(api: api, at: 2, directory: "a/deep").map(\.name) == ["f.txt"])
    #expect(await api.requests == ["/repos/r/tree?path=&at=2"])
  }

  /// A server that will not list folders by id (an older one, or an account
  /// without read access to everything) is asked by path, as before.
  @Test func testFoldersAreListedByPathWhenTheServerRefusesIds() async throws {
    let home = try TemporaryHome()
    let api = RecordingApi(foldersById: false)
    let view = View(repo: "r", prefix: "", store: home.store)

    #expect(try await view.list(api: api, at: 1, directory: "a/deep").map(\.name) == ["f.txt"])
    let asked = await api.requests
    #expect(asked.contains("/repos/r/tree?path=a%2Fdeep&at=1") || asked.contains("/repos/r/tree?path=a/deep&at=1"))
    // Once refused, the view stops asking by id.
    let byId = await api.requests.filter { $0.contains("/trees/") }.count
    _ = try await view.list(api: api, at: 2, directory: "a/deep")
    #expect(await api.requests.filter { $0.contains("/trees/") }.count == byId)
  }

  /// A dropped tree-listing response is transient, never proof that the
  /// server lacks the route. It propagates honestly, and the next immutable
  /// listing asks by the same tree id again.
  @Test func testATransientTreeListingFailureDoesNotDisableTreeIds() async throws {
    let home = try TemporaryHome()
    let api = RecordingApi()
    await api.failTreesTransiently()
    let view = View(repo: "r", prefix: "", store: home.store)

    do {
      _ = try await view.listing(api: api, treeId: "A1")
      Issue.record("a transient tree-listing failure was swallowed")
    } catch {
      #expect(String(describing: error).contains("502"))
    }
    #expect(try await view.listing(api: api, treeId: "A1")?.map(\.name) == ["deep"])
    #expect(await api.requests.filter { $0.contains("/trees/") }.count == 2)
  }
}
