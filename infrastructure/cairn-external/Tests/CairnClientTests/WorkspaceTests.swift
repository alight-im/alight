//! Ports of `client/src/workspace.rs`'s `#[cfg(test)]` module — the
//! pure-function tests around pathspecs, push revisions, post-sync checks,
//! build-output detection, combined diffs and conflict codes.

import Foundation
#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#endif
import Testing

@testable import CairnExternalFramework

@Test
func testPathspecsMatchFilesAndFoldersUnderThem() {
  let only = ["a/b", "c.txt"]
  #expect(within("a/b", only: only))
  #expect(within("a/b/c.rs", only: only))
  #expect(within("c.txt", only: only))
  #expect(!within("a/bc", only: only))
  #expect(!within("a", only: only))
  #expect(within("anything", only: []))
}

@Test
func testALimitedPushKeepsTheLatestRevisionsOtherOperations() {
  let request: JSONValue = .object([
    "changeset": .object(["id": .number(7)]),
    "revisions": .array([
      .object([
        "number": .number(1),
        "base": .number(3),
        "ops": .array([
          .object([
            "op": .string("put"), "path": .string("old.txt"), "blob": .string("b0"),
          ]),
        ]),
      ]),
      .object([
        "number": .number(2),
        "base": .number(4),
        "ops": .array([
          .object([
            "op": .string("put"), "path": .string("a.txt"), "blob": .string("b1"),
            "executable": .bool(false),
          ]),
          .object(["op": .string("delete"), "path": .string("dir/gone.txt")]),
          .object([
            "op": .string("put"), "path": .string("dir/kept.txt"), "blob": .string("b2"),
            "executable": .bool(true),
          ]),
        ]),
      ]),
    ]),
  ])
  let latest = latestRevision(request)
  #expect(latest?["number"]?.unsignedInteger == 2)
  let kept = opsOutside(latest ?? .null, only: ["a.txt"]).compactMap { $0["path"]?.string }
  #expect(kept == ["dir/gone.txt", "dir/kept.txt"])
  let keptForDir = opsOutside(latest ?? .null, only: ["dir"]).compactMap {
    $0["path"]?.string
  }
  #expect(keptForDir == ["a.txt"])
  #expect(latestRevision(.object(["changeset": .object(["id": .number(1)])])) == nil)
}

@Test
func testOnlyAConnectionThatNeverOpenedProvesAWriteWasNotSent() {
  #expect(requestProvenNeverSent(URLError(.cannotConnectToHost)))
  #expect(!requestProvenNeverSent(URLError(.networkConnectionLost)))
  #expect(!requestProvenNeverSent(URLError(.timedOut)))
}

@Test
func testAPushedRevisionIsRecognisedByItsWholeIdentity() {
  let ops: [JSONValue] = [
    .object([
      "op": .string("put"), "path": .string("a.txt"), "blob": .string("b1"),
      "executable": .bool(false),
    ]),
    .object(["op": .string("delete"), "path": .string("gone.txt")]),
  ]
  let revision: JSONValue = .object([
    "number": .number(3),
    "base": .number(12),
    "kind": .string("push"),
    "ops": .array(ops),
  ])
  #expect(
    revisionMatches(revision, base: 12, ops: ops, resolution: false, parentRevision: nil))
}

@Test
func testASimilarRevisionIsNotTheLostPush() {
  let ops: [JSONValue] = [
    .object([
      "op": .string("put"), "path": .string("a.txt"), "blob": .string("b1"),
      "executable": .bool(false),
    ])
  ]
  func revision(
    base: Double = 12, kind: String = "push", parent: JSONValue = .null,
    operations: [JSONValue]? = nil
  ) -> JSONValue {
    .object([
      "number": .number(3), "base": .number(base), "kind": .string(kind),
      "parentRevision": parent, "ops": .array(operations ?? ops),
    ])
  }
  let wrongOps: [JSONValue] = [
    .object([
      "op": .string("put"), "path": .string("a.txt"), "blob": .string("other"),
      "executable": .bool(false),
    ])
  ]
  let mismatches = [
    revision(base: 13),
    revision(kind: "rebase"),
    revision(parent: .number(2)),
    revision(operations: wrongOps),
  ]
  #expect(
    mismatches.allSatisfy {
      !revisionMatches($0, base: 12, ops: ops, resolution: false, parentRevision: nil)
    })
}

@Test
func testAResolutionRevisionMatchesItsKindAndParentTip() {
  let ops: [JSONValue] = [
    .object(["op": .string("delete"), "path": .string("conflicted.txt")])
  ]
  let revision: JSONValue = .object([
    "number": .number(4),
    "base": .number(12),
    "kind": .string("resolution"),
    "parentRevision": .number(8),
    "ops": .array(ops),
  ])
  #expect(
    revisionMatches(revision, base: 12, ops: ops, resolution: true, parentRevision: 8))
}

@Test
func testOnlyFoldersThatLostAFileAreCheckedAfterASync() {
  let populated: Set<String> = ["", "a", "a/b", "a/b/c", "keep", "other"]
  let changes: JSONValue = .object([
    "items": .array([
      .object(["path": .string("a/b/c/file.txt"), "after": .null]),
      .object(["path": .string("keep/changed.txt"), "after": .string("blob")]),
      .object(["path": .string("unfilled/x.txt"), "after": .null]),
      .object(["path": .string("top.txt"), "after": .null]),
    ]),
  ])
  let vacated = vacatedFolders(changes, populated: populated)
  #expect(vacated == ["a", "a/b", "a/b/c"])
}

@Test
func testBuildOutputFoldersAreRecognised() throws {
  let scratch = FileManager.default.temporaryDirectory
    .appendingPathComponent("cairn-test-\(UUID().uuidString)")
  defer { try? FileManager.default.removeItem(at: scratch) }
  for name in [
    ".build", ".build-wasm", ".build-linux", ".swiftpm", "DerivedData", "node_modules",
    ".gradle", "__pycache__",
  ] {
    #expect(buildOutput(name, at: scratch.appendingPathComponent(name)), "\(name)")
  }
  let cargo = scratch.appendingPathComponent("target")
  try FileManager.default.createDirectory(at: cargo, withIntermediateDirectories: true)
  #expect(!buildOutput("target", at: cargo), "a plain folder named target is source")
  try Data("Signature: 8a477f597d28d172789f06886806bc55\n".utf8)
    .write(to: cargo.appendingPathComponent("CACHEDIR.TAG"))
  #expect(buildOutput("target", at: cargo), "a tagged cache folder is build output")
  #expect(!buildOutput("Sources", at: scratch.appendingPathComponent("Sources")))
  #expect(!buildOutput("builder", at: scratch.appendingPathComponent("builder")))
}

@Test
func testAPathologicalLineDiffStillTransformsOldIntoNew() throws {
  let oldLines = (0..<4_000).map { "old-\($0)\n" }
  let newLines = (0..<4_000).map { "new-\($0)\n" }
  let operations = try diffLines(from: oldLines, to: newLines)
  var transformed: [String] = []
  var oldAt = 0
  var newAt = 0
  for operation in operations {
    switch operation {
    case .context(let index):
      #expect(index == oldAt)
      transformed.append(oldLines[index])
      oldAt += 1
      newAt += 1
    case .delete(let index):
      #expect(index == oldAt)
      oldAt += 1
    case .insert(let index):
      #expect(index == newAt)
      transformed.append(newLines[index])
      newAt += 1
    }
  }
  #expect(oldAt == oldLines.count)
  #expect(newAt == newLines.count)
  #expect(transformed == newLines)
}

@Test
func testCombinedDiffHasAColumnPerSideAndNoMarkers() throws {
  let ours = "one\ntwo\nthree\n"
  let theirs = "one\n2\nthree\n"
  let text = try combinedDiff(path: "f.txt", ours: ours, theirs: theirs, result: ours)
  // The working file is ours, so the first column is blank; theirs lacks
  // "two" and has "2".
  #expect(
    text.hasPrefix("diff --cc f.txt\n--- a/f.txt\n+++ b/f.txt\n@@@ -1,3 -1,3 +1,3 @@@\n"),
    "\(text)")
  #expect(text.contains("\n  one\n"), "\(text)")
  #expect(text.contains("\n -2\n"), "\(text)")
  #expect(text.contains("\n +two\n"), "\(text)")
  #expect(!text.contains("<<<<<<<"), "\(text)")
}

@Test
func testCombinedDiffOfIdenticalSidesIsOnlyTheHeader() throws {
  #expect(try combinedDiff(path: "f", ours: "x\n", theirs: "x\n", result: "x\n") == "diff --cc f\n")
}

@Test
func testConflictKindsUseGitsCodes() {
  #expect(ConflictKind.bothModified.code == "UU")
  #expect(ConflictKind.deletedByUs.label == "deleted by us")
  let conflict = Conflict(kind: .bothAdded, ours: "o", theirs: "t")
  #expect(conflict.stage(1) == .some(nil))
  #expect(conflict.stage(2) == .some("o"))
  #expect(conflict.stage(3) == .some("t"))
  #expect(conflict.stage(4) == nil)
}


@Test
func testGitignoreExactGlobAndLiteralPrefixPrecedence() {
  var rules = Gitignore()
  rules.addLine("*.o")
  rules.addLine("!keep.o")
  #expect(!rules.isIgnored("keep.o", isDirectory: false))
  #expect(rules.isIgnored("other.o", isDirectory: false))
  #expect(!rules.isIgnored("keep.o", isDirectory: true), "the whitelist is not directory-only")

  var reversed = Gitignore()
  reversed.addLine("!keep.o")
  reversed.addLine("*.o")
  #expect(reversed.isIgnored("keep.o", isDirectory: false), "a newer glob still beats an older exact rule")

  var trees = Gitignore()
  trees.addLine("/build/**")
  #expect(!trees.isIgnored("build", isDirectory: true), "a trailing ** covers contents, not the folder itself")
  #expect(trees.isIgnored("build/output", isDirectory: false))
  #expect(trees.isIgnored("build/nested/output", isDirectory: true))
  #expect(!trees.isIgnored("builder/output", isDirectory: false))

  trees.addLine("!build/output")
  #expect(!trees.isIgnored("build/output", isDirectory: false))
  #expect(trees.isIgnored("build/other", isDirectory: false))

  var globTrees = Gitignore()
  globTrees.addLine("*.d/**")
  #expect(!globTrees.isIgnored("x.d", isDirectory: true), "a trailing ** needs a segment to cover")
  #expect(globTrees.isIgnored("x.d/y", isDirectory: false))
}

@Test
func testGitignoreEscapedHashAndBangAreLiteralPatterns() {
  var rules = Gitignore()
  rules.addLine("\\#notes")
  rules.addLine("*.o")
  rules.addLine("\\!keep.o")
  #expect(rules.isIgnored("#notes", isDirectory: false), "`\\#` escapes a pattern, it is not a comment")
  #expect(rules.isIgnored("!keep.o", isDirectory: false), "`\\!` escapes a pattern, it is not an un-ignore")
  #expect(rules.isIgnored("keep.o", isDirectory: false))
}

@Test
func testGitignoreBasenameDirectoryAndAnchoredGlobShapes() {
  var rules = Gitignore()
  rules.addLine("*.trace/")
  #expect(rules.isIgnored("run.trace", isDirectory: true))
  #expect(!rules.isIgnored("run.trace", isDirectory: false))

  rules.addLine("/logs/*.log")
  #expect(rules.isIgnored("logs/one.log", isDirectory: false))
  #expect(!rules.isIgnored("logs/nested/one.log", isDirectory: false))
  #expect(!rules.isIgnored("other/one.log", isDirectory: false))

  rules.addLine("src/**/generated/*.tmp")
  #expect(rules.isIgnored("src/a/generated/x.tmp", isDirectory: false))
  #expect(rules.isIgnored("src/a/b/generated/x.tmp", isDirectory: false))
  #expect(!rules.isIgnored("src/a/generated/x.txt", isDirectory: false))
}

// MARK: - status scanning fixtures

/// A `WorkspaceApi` whose repository is exactly the files it was given at
/// sequence 1. It is enough for status scans: one `/files` snapshot, blobs
/// by id, and a fixed `main`.
private actor StatusWorkspaceApi: WorkspaceApi {
  var items: [SnapshotFile]
  var blobs: [String: Data]
  var fileRequests: [String] = []
  /// The folders listed through `/tree`, in order.
  var treeRequests: [String] = []
  var corruptPackAnswers = false
  var mainDelayNanoseconds: UInt64 = 0
  var fileSnapshotDelayNanoseconds: UInt64 = 0
  var mainSequence: UInt64 = 1
  var historicalItems: [UInt64: [SnapshotFile]] = [:]
  var changedItems: [JSONValue] = []
  /// How long `/changesets/<id>` hangs before answering, as a wedged
  /// server's does.
  var changesetDelayNanoseconds: UInt64 = 0
  /// The changeset ids asked for, in order.
  var changesetRequests: [UInt64] = []
  /// What `/changesets/<id>` answers: parent and state by id.
  var changesets: [UInt64: (parent: UInt64?, state: String)] = [:]
  /// Immutable folder listings answered by tree id.
  var treeListings: [String: [ViewEntry]] = [:]
  var directoryTreeIds: [String: String] = [:]

  func putTree(_ id: String, entries: [ViewEntry]) {
    treeListings[id] = entries
  }

  func putDirectoryTreeId(_ path: String, _ id: String) {
    directoryTreeIds[path] = id
  }
  /// The revisions each request answers with, as the server stores them.
  var revisions: [UInt64: [JSONValue]] = [:]
  /// The summaries the open-request list answers, by id.
  var changesetSummaries: [UInt64: JSONValue] = [:]
  /// Whether the next revision POST applies its revision and then loses the
  /// answer, as a dropped connection does after the server commits.
  var dropNextRevisionAnswer = false
  /// Whether reading the request back first reveals another writer's newer
  /// revision, as happens between a lost answer and reconciliation.
  var shouldAddConcurrentRevisionOnNextRead = false

  init(files: [String: Data], executable: [String: Bool] = [:]) {
    blobs = Dictionary(
      files.map { (blobId(of: $0.value), $0.value) }, uniquingKeysWith: { first, _ in first })
    items = files.keys.sorted().map { path in
      let bytes = files[path] ?? Data()
      return SnapshotFile(
        path: path, blob: blobId(of: bytes), executable: executable[path] ?? false,
        size: UInt64(bytes.count))
    }
  }

  func get(_ path: String) async throws -> JSONValue {
    let query = URLComponents(string: "http://fake\(path)")?.queryItems
    let at = query?.first(where: { $0.name == "at" })?.value
    let sequence = at.flatMap(UInt64.init) ?? mainSequence
    let snapshot = historicalItems[sequence] ?? items
    if path.contains("/changesets?") {
      return .object([
        "items": .array(changesetSummaries.keys.sorted(by: >).compactMap { changesetSummaries[$0] }),
        "next": .null,
      ])
    }
    if path.contains("/changesets/"),
      let idText = path.components(separatedBy: "/changesets/").last?.split(separator: "/").first,
      let id = UInt64(idText)
    {
      if changesetDelayNanoseconds > 0 {
        try await Task.sleep(nanoseconds: changesetDelayNanoseconds)
      }
      changesetRequests.append(id)
      let entry = changesets[id] ?? (parent: nil, state: "open")
      if shouldAddConcurrentRevisionOnNextRead,
        // The push's first read happens before its POST. The concurrent
        // writer belongs between that POST and reconciliation, so it appears
        // only once the lost revision itself is present.
        !(revisions[id]?.isEmpty ?? true)
      {
        shouldAddConcurrentRevisionOnNextRead = false
        let number = UInt64((revisions[id]?.count ?? 0) + 1)
        revisions[id, default: []].append(.object([
          "number": .number(Double(number)),
          "base": .number(99),
          "kind": .string("push"),
          "parentRevision": .null,
          "ops": .array([]),
        ]))
      }
      var fields: [String: JSONValue] = [:]
      if let summaryValue = changesetSummaries[id], case .object(let summary) = summaryValue {
        fields = summary
      }
      fields["id"] = .number(Double(id))
      fields["parent"] = entry.parent.map { .number(Double($0)) } ?? .null
      fields["state"] = .string(entry.state)
      return .object([
        "changeset": .object(fields),
        "revisions": .array(revisions[id] ?? []),
      ])
    }
    if path.contains("/trees/"), let id = path.components(separatedBy: "/trees/").last {
      guard let listing = treeListings[id] else { throw ClientError("not found: tree") }
      return .object([
        "entries": .array(listing.map { entry in
          .object([
            "name": .string(entry.name),
            "kind": .string(entry.kind),
            "id": .string(entry.id),
            "executable": .bool(entry.executable),
            "size": entry.size.map { .number(Double($0)) } ?? .null,
          ])
        })
      ])
    }
    if path.contains("/files") {
      if fileSnapshotDelayNanoseconds > 0 {
        try await Task.sleep(nanoseconds: fileSnapshotDelayNanoseconds)
      }
      // `path` may be empty (the whole repository) and is followed by
      // `limit`: read it as a query item, not by splitting text.
      let root =
        URLComponents(string: "http://fake\(path)")?.queryItems?
        .first(where: { $0.name == "path" })?.value ?? ""
      fileRequests.append(root)
      let selected = snapshot.filter { item in
        root.isEmpty || item.path.hasPrefix(root + "/")
      }
      return .object([
        "items": .array(selected.map { item in
          .object([
            "path": .string(item.path),
            "blob": .string(item.blob),
            "executable": .bool(item.executable),
            "size": item.size.map { .number(Double($0)) } ?? .null,
          ])
        })
      ])
    }
    if path.contains("/changes?") {
      return .object(["items": .array(changedItems)])
    }
    if path.contains("/tree?") {
      // The folder's listing at the base, as the server's `/tree` answers
      // it: files with their blobs, folders with any tree ids the test
      // installed, and "not found" for a folder that is not there.
      let folder =
        URLComponents(string: "http://fake\(path)")?.queryItems?
        .first(where: { $0.name == "path" })?.value ?? ""
      treeRequests.append(folder)
      let prefix = folder.isEmpty ? "" : folder + "/"
      var entries: [String: JSONValue] = [:]
      for item in snapshot where item.path.hasPrefix(prefix) {
        let rest = item.path.dropFirst(prefix.count)
        if let slash = rest.firstIndex(of: "/") {
          let name = String(rest[..<slash])
          let directoryPath = prefix.isEmpty ? name : prefix + name
          entries[name] = .object([
            "name": .string(name), "kind": .string("dir"),
            "id": .string(directoryTreeIds[directoryPath] ?? ""),
          ])
        } else {
          entries[String(rest)] = .object([
            "name": .string(String(rest)), "kind": .string("file"), "id": .string(item.blob),
            "executable": .bool(item.executable),
            "size": item.size.map { .number(Double($0)) } ?? .null,
          ])
        }
      }
      if entries.isEmpty && !folder.isEmpty {
        throw ClientError("not found: \(folder)")
      }
      return .object(["entries": .array(entries.keys.sorted().compactMap { entries[$0] })])
    }
    return .null
  }

  var posts: [(path: String, body: JSONValue)] = []
  var blobDownloads = 0
  var blobsMissingOnServer: Set<String> = []
  var uploadsReceived: [(blobId: String, path: URL)] = []
  func post(_ path: String, body: JSONValue) async throws -> JSONValue {
    posts.append((path, body))
    if path.contains("/blobs/missing") {
      let asked = body["ids"]?.array?.compactMap(\.string) ?? []
      return .object([
        "missing": .array(asked.filter { blobsMissingOnServer.contains($0) }.map { .string($0) })
      ])
    }
    if path.contains("/revisions"),
      let idText = path.components(separatedBy: "/changesets/").last?.split(separator: "/").first,
      let id = UInt64(idText)
    {
      let number = UInt64((revisions[id]?.count ?? 0) + 1)
      let revision: JSONValue = .object([
        "number": .number(Double(number)),
        "base": body["base"] ?? .null,
        "kind": .string(body["resolution"]?.boolean == true ? "resolution" : "push"),
        "parentRevision": body["parentRevision"] ?? .null,
        "ops": body["ops"] ?? .array([]),
      ])
      revisions[id, default: []].append(revision)
      if dropNextRevisionAnswer {
        dropNextRevisionAnswer = false
        throw URLError(.networkConnectionLost)
      }
      return .object([
        "changeset": .object(["id": .number(Double(id))]),
        "revision": .object(["number": .number(Double(number))]),
      ])
    }
    if path.hasSuffix("/changesets") {
      if dropNextRevisionAnswer {
        dropNextRevisionAnswer = false
        let id = UInt64((changesetSummaries.keys.max() ?? 41) + 1)
        let revision: JSONValue = .object([
          "number": .number(1),
          "base": body["base"] ?? .null,
          "kind": .string("push"),
          "parentRevision": body["parentRevision"] ?? .null,
          "ops": body["ops"] ?? .array([]),
        ])
        revisions[id] = [revision]
        changesetSummaries[id] = .object([
          "id": .number(Double(id)),
          "title": body["title"] ?? .null,
          "description": body["description"] ?? .null,
          "parent": body["parent"] ?? .null,
          "state": .string("open"),
          "createdAt": .number(Date().timeIntervalSince1970),
        ])
        // A request created after the lost one sorts ahead of it; recovery
        // must pass unrelated newer work rather than only inspect the head.
        changesetSummaries[id + 1] = .object([
          "id": .number(Double(id + 1)),
          "title": .string("someone else's request"),
          "description": .string(""),
          "parent": .null,
          "state": .string("open"),
          "createdAt": .number(Date().timeIntervalSince1970),
        ])
        throw URLError(.networkConnectionLost)
      }
      return .object(["changeset": .object(["id": .number(1)])])
    }
    return .object(["changeset": .object(["id": .number(1)])])
  }
  func postBytes(_ path: String, _ body: Data) async throws -> JSONValue { .null }
  func bytes(_ path: String) async throws -> Data { Data() }
  func blob(_ id: String) async throws -> Data {
    blobDownloads += 1
    guard let bytes = blobs[id] else { throw ClientError("no blob \(id)") }
    return bytes
  }
  func blobsPack(_ ids: [String]) async throws -> [Data]? {
    guard corruptPackAnswers else { return nil }
    return ids.map { _ in Data("corrupt server bytes".utf8) }
  }
  func corruptPacks() { corruptPackAnswers = true }
  func markBlobsMissingOnServer(_ ids: Set<String>) { blobsMissingOnServer = ids }
  func uploadMissing(_ files: [(blobId: String, path: URL)]) async throws -> Int {
    uploadsReceived = files
    return files.count
  }
  func main(repo: String) async throws -> UInt64 {
    if mainDelayNanoseconds > 0 {
      try await Task.sleep(nanoseconds: mainDelayNanoseconds)
    }
    return mainSequence
  }
  func delayMain(by nanoseconds: UInt64) { mainDelayNanoseconds = nanoseconds }
  func delayFileSnapshots(by nanoseconds: UInt64) { fileSnapshotDelayNanoseconds = nanoseconds }
  func delayChangesets(by nanoseconds: UInt64) { changesetDelayNanoseconds = nanoseconds }
  func loseNextRevisionAnswer() { dropNextRevisionAnswer = true }
  func setRevisions(_ value: [JSONValue], changeset id: UInt64) {
    revisions[id] = value
    if changesets[id] == nil { changesets[id] = (parent: nil, state: "open") }
  }
  func setChangesetSummary(_ value: JSONValue, changeset id: UInt64) {
    changesetSummaries[id] = value
    if changesets[id] == nil { changesets[id] = (parent: nil, state: "open") }
  }
  func addConcurrentRevisionOnNextRead() { shouldAddConcurrentRevisionOnNextRead = true }
  func stackChangeset(_ id: UInt64, on parent: UInt64) {
    changesets[id] = (parent: parent, state: "open")
    if changesets[parent] == nil { changesets[parent] = (parent: nil, state: "open") }
  }
  func closeChangeset(_ id: UInt64) {
    changesets[id] = (parent: changesets[id]?.parent, state: "landed")
  }
  func abandonChangeset(_ id: UInt64) {
    changesets[id] = (parent: changesets[id]?.parent, state: "abandoned")
  }
  func requestedChangesets() -> [UInt64] { changesetRequests }
  func moveMain(to sequence: UInt64, files: [String: Data], changes: [JSONValue]) {
    historicalItems[mainSequence] = items
    mainSequence = sequence
    for data in files.values { blobs[blobId(of: data)] = data }
    items = files.keys.sorted().map { path in
      let bytes = files[path] ?? Data()
      return SnapshotFile(
        path: path, blob: blobId(of: bytes), executable: false,
        size: UInt64(bytes.count))
    }
    changedItems = changes
  }
  func requestedFileSnapshots() -> [String] { fileRequests }
  func requestedTrees() -> [String] { treeRequests }
}

/// A workspace over `api`'s files; `fetched` is what `cairn fetch` downloaded
/// (everything by default).
private func makeStatusWorkspace(
  scratch: URL, api: StatusWorkspaceApi, id: String = "status-workspace", fetched: Set<String> = [""],
  changeset: UInt64? = nil
) throws -> (workspace: Workspace, store: LocalStore, root: URL) {
  let root = scratch.appendingPathComponent("root", isDirectory: true)
  let home = scratch.appendingPathComponent("home", isDirectory: true)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  let store = LocalStore(home: home)
  let state = WorkspaceState(
    id: id, repo: "repo", root: root.path(percentEncoded: false), base: 1,
    changeset: changeset, populated: [""], fetched: fetched)
  let workspace = Workspace(
    api: api,
    cache: BlobCache(directory: scratch.appendingPathComponent("blobs", isDirectory: true)),
    state: state,
    store: store)
  return (workspace, store, root)
}

private func writeFile(_ data: Data, at url: URL) throws {
  try FileManager.default.createDirectory(
    at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
  try data.write(to: url)
}

/// A backing placeholder of `size` zero-filled sparse bytes marked as `blob`.
private func writeSparsePlaceholder(size: Int, blob: String, at url: URL) throws {
  try FileManager.default.createDirectory(
    at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
  try Data().write(to: url)
  let handle = try FileHandle(forWritingTo: url)
  try handle.truncate(atOffset: UInt64(size))
  try handle.close()
  try setXattr(url, BackingAttributes.blob, Data(blob.utf8))
}

private final class ScanBudgetProbe: @unchecked Sendable {
  private let lock = NSLock()
  private var activeValue = 0
  private var maximumValue = 0

  var maximum: Int {
    lock.lock()
    defer { lock.unlock() }
    return maximumValue
  }

  func enter() {
    lock.lock()
    activeValue += 1
    maximumValue = max(maximumValue, activeValue)
    lock.unlock()
  }

  func leave() {
    lock.lock()
    activeValue -= 1
    lock.unlock()
  }
}

@Test
func testScanBudgetSharesWorkersAcrossConcurrentScans() async throws {
  let budget = WorkspaceScanBudget(workers: 2)
  let probe = ScanBudgetProbe()
  try await withThrowingTaskGroup(of: Void.self) { group in
    for _ in 0..<10 {
      group.addTask {
        try await budget.withBlockingPermit {
          probe.enter()
          Thread.sleep(forTimeInterval: 0.02)
          probe.leave()
        }
      }
    }
    try await group.waitForAll()
  }
  #expect(probe.maximum == 2)
}

/// A blocking filesystem body that never answers cannot be cancelled, but
/// it also must not consume the only scan worker forever. After its lane is
/// treated as slow, a replacement lane serves the next scan while the first
/// body itself is still awaited and later finishes normally.
@Test
func testWedgedScanLaneIsReplacedForLaterScans() async throws {
  let budget = WorkspaceScanBudget(workers: 1, slowLaneAfterNanoseconds: 20_000_000)
  let probe = ScanBudgetProbe()
  let releaseFirst = DispatchSemaphore(value: 0)
  let first = Task { @Sendable in
    try await budget.withBlockingPermit {
      probe.enter()
      releaseFirst.wait()
      probe.leave()
      return "first"
    }
  }
  while probe.maximum == 0 {
    try await Task.sleep(nanoseconds: 1_000_000)
  }

  let second = try await budget.withBlockingPermit { "second" }

  #expect(second == "second")
  releaseFirst.signal()
  #expect(try await first.value == "first")
}

/// Cancellation while a scan is still waiting for a machine-wide worker
/// removes that waiter rather than letting a dead scan consume a lane later.
@Test
func testCancelledScanBudgetWaiterNeverOccupiesAWorker() async throws {
  let budget = WorkspaceScanBudget(workers: 1)
  let releaseFirst = DispatchSemaphore(value: 0)
  let probe = ScanBudgetProbe()
  let first = Task { @Sendable in
    try await budget.withBlockingPermit {
      probe.enter()
      releaseFirst.wait()
      probe.leave()
      return "first"
    }
  }
  while probe.maximum == 0 {
    try await Task.sleep(nanoseconds: 1_000_000)
  }
  let cancelled = Task { @Sendable in
    try await budget.withBlockingPermit { "cancelled" }
  }
  try await Task.sleep(nanoseconds: 20_000_000)
  cancelled.cancel()

  do {
    _ = try await cancelled.value
    Issue.record("a cancelled scan waiter ran its filesystem body")
  } catch is CancellationError {}

  releaseFirst.signal()
  #expect(try await first.value == "first")
  #expect(try await budget.withBlockingPermit { "second" } == "second")
}

/// Cancelling the asynchronous scan task reaches the synchronous filesystem
/// body on its worker lane. `Task.isCancelled` alone does not cross that
/// dispatch boundary.
@Test
func testCancelledRunningScanStopsItsWorkerBody() async throws {
  let budget = WorkspaceScanBudget(workers: 1)
  let probe = ScanBudgetProbe()
  let running = Task { @Sendable in
    try await budget.withBlockingPermit {
      probe.enter()
      defer { probe.leave() }
      for _ in 0..<2_000 {
        try checkWorkspaceCancellation()
        Thread.sleep(forTimeInterval: 0.001)
      }
      return "finished"
    }
  }
  while probe.maximum == 0 {
    try await Task.sleep(nanoseconds: 1_000_000)
  }
  running.cancel()

  do {
    _ = try await running.value
    Issue.record("a cancelled scan worker ran its whole filesystem body")
  } catch is CancellationError {}
  #expect(try await budget.withBlockingPermit { "after" } == "after")
}

/// Restore the access and modification times after a rewrite. `ctime` still
/// changes — that is exactly what the metadata cache must notice.
private func restoreTimes(of url: URL, to meta: FileStat) throws {
  var times = [
    timespec(tv_sec: time_t(meta.accessedSeconds), tv_nsec: Int(meta.accessedNanoseconds)),
    timespec(tv_sec: time_t(meta.modifiedSeconds), tv_nsec: Int(meta.modifiedNanoseconds)),
  ]
  let result = url.path(percentEncoded: false).withCString { path in
    utimensat(AT_FDCWD, path, &times, 0)
  }
  guard result == 0 else {
    throw posixFailure("set times of", path: url)
  }
}

@Test
func testWorkspaceStateCacheFollowsRepeatedExternalReplacementWrites() async throws {
  let scratch = FileManager.default.temporaryDirectory
    .appendingPathComponent("cairn-test-\(UUID().uuidString)", isDirectory: true)
  defer { try? FileManager.default.removeItem(at: scratch) }
  let api = StatusWorkspaceApi(files: ["file.txt": Data("contents".utf8)])
  let (workspace, store, _) = try makeStatusWorkspace(scratch: scratch, api: api)
  try store.saveWorkspace(await workspace.state())

  // Prime the actor's decoded-state cache, then replace the record twice from
  // outside it, as the File Provider extension does under its state lock.
  _ = await workspace.state()
  var first = await workspace.state()
  first.fetched.insert("external-first")
  try store.saveWorkspace(first)
  #expect(await workspace.state().fetched.contains("external-first"))

  var second = await workspace.state()
  second.fetched.insert("external-second")
  try store.saveWorkspace(second)
  let reread = await workspace.state()
  #expect(reread.fetched.contains("external-first"))
  #expect(reread.fetched.contains("external-second"))
}

@Test
func testPathspecIntersectsOnlyDirectoriesThatCanMatter() {
  let only = ["a/b"]
  #expect(pathspecIntersects("", only: only))
  #expect(pathspecIntersects("a", only: only))
  #expect(pathspecIntersects("a/b", only: only))
  #expect(pathspecIntersects("a/b/c", only: only))
  #expect(!pathspecIntersects("a/bc", only: only))
  #expect(!pathspecIntersects("z", only: only))
  #expect(pathspecIntersects("anything", only: []))
}

@Test
func testMissingFilesAreDeletionsOnlyInFetchedFolders() async throws {
  let scratch = FileManager.default.temporaryDirectory
    .appendingPathComponent("cairn-test-\(UUID().uuidString)", isDirectory: true)
  defer { try? FileManager.default.removeItem(at: scratch) }
  let api = StatusWorkspaceApi(files: [
    "fetched/kept.txt": Data("kept".utf8),
    "fetched/removed.txt": Data("removed".utf8),
    "never/downloaded.txt": Data("never".utf8),
    "never/deeper/also.txt": Data("never".utf8),
  ])
  let (workspace, _, root) = try makeStatusWorkspace(scratch: scratch, api: api, fetched: ["fetched"])
  try writeFile(Data("kept".utf8), at: root.appendingPathComponent("fetched/kept.txt"))
  // The root is open, so its folders are on disk as the projection leaves
  // them: `never` an unfilled placeholder folder, its files never written.
  try writePlaceholders(in: root, entries: [ViewEntry(name: "never", kind: "dir", id: "never-tree")])

  let changes = try await workspace.status().changes
  #expect(
    changes == [.deleted(path: "fetched/removed.txt")],
    "a file missing from a folder that was never fetched was never downloaded, not deleted: \(changes)")
}

/// Exact materialization can write a real folder and only the files it was
/// asked for. Those files compare clean, but the base files beside them that
/// were never written are sparse omissions, not deletions: pushing must not
/// remove them from main.
@Test
func testExactlyMaterializedFilesDoNotMakeNeverWrittenSiblingsDeletions() async throws {
  let scratch = FileManager.default.temporaryDirectory
    .appendingPathComponent("cairn-test-\(UUID().uuidString)", isDirectory: true)
  defer { try? FileManager.default.removeItem(at: scratch) }
  let api = StatusWorkspaceApi(files: [
    "dir/hydrated.txt": Data("hydrated".utf8),
    "dir/never-written.txt": Data("never".utf8),
    "dir/nested/also-never.txt": Data("never".utf8),
  ])
  let (workspace, _, root) = try makeStatusWorkspace(scratch: scratch, api: api, fetched: [])
  try writeFile(Data("hydrated".utf8), at: root.appendingPathComponent("dir/hydrated.txt"))

  let changes = try await workspace.status().changes

  #expect(changes.isEmpty, "exact materialization must not become a delete of the rest of the folder: \(changes)")
  #expect(try await workspace.status().changes.isEmpty, "scanning the real folder must not later turn it into deletion scope")
}

/// Removing a directory that the sparse projection did show is a recursive
/// deletion even when its contents were never materialized individually.
@Test
func testRemovingAVisiblePlaceholderDirectoryDeletesItsContents() async throws {
  let scratch = FileManager.default.temporaryDirectory
    .appendingPathComponent("cairn-test-\(UUID().uuidString)", isDirectory: true)
  defer { try? FileManager.default.removeItem(at: scratch) }
  let api = StatusWorkspaceApi(files: [
    "dir/one.txt": Data("one".utf8),
    "dir/nested/two.txt": Data("two".utf8),
  ])
  let (workspace, _, root) = try makeStatusWorkspace(scratch: scratch, api: api, fetched: [])
  try writePlaceholders(in: root, entries: [ViewEntry(name: "dir", kind: "dir", id: "dir-tree")])
  try FileManager.default.removeItem(at: root.appendingPathComponent("dir", isDirectory: true))

  let changes = try await workspace.status().changes

  #expect(changes == [.deleted(path: "dir/nested/two.txt"), .deleted(path: "dir/one.txt")])
}

@Test
func testLimitedStatusIsFullStatusFiltered() async throws {
  let scratch = FileManager.default.temporaryDirectory
    .appendingPathComponent("cairn-test-\(UUID().uuidString)", isDirectory: true)
  defer { try? FileManager.default.removeItem(at: scratch) }
  let api = StatusWorkspaceApi(files: [
    "keep.txt": Data("keep".utf8),
    "dir/changed.txt": Data("before".utf8),
    "dir/deleted.txt": Data("deleted".utf8),
    "outside/changed.txt": Data("before".utf8),
    "outside/deleted.txt": Data("deleted".utf8),
  ])
  let (workspace, _, root) = try makeStatusWorkspace(scratch: scratch, api: api)
  try writeFile(Data("keep".utf8), at: root.appendingPathComponent("keep.txt"))
  try writeFile(Data("after".utf8), at: root.appendingPathComponent("dir/changed.txt"))
  try writeFile(Data("new".utf8), at: root.appendingPathComponent("dir/added.txt"))
  try writeFile(Data("after".utf8), at: root.appendingPathComponent("outside/changed.txt"))
  try writeFile(Data("new".utf8), at: root.appendingPathComponent("outside/added.txt"))

  let full = try await workspace.status()
  let limited = try await workspace.status(only: ["dir"])
  #expect(limited.changes == full.changes.filter { within($0.path, only: ["dir"]) })
  #expect(Set(limited.changes.map(\.path)) == ["dir/added.txt", "dir/changed.txt", "dir/deleted.txt"])

  let oneFile = try await workspace.status(only: ["dir/changed.txt"])
  #expect(oneFile.changes == full.changes.filter { within($0.path, only: ["dir/changed.txt"]) })
  #expect(oneFile.changes.map(\.path) == ["dir/changed.txt"])
}

/// The daemon resolves pathspecs, and its own working directory is not the
/// caller's: a relative spec must resolve against the `cwd` it was sent.
@Test
func testRelativePathspecsResolveAgainstTheCallersFolder() async throws {
  let scratch = FileManager.default.temporaryDirectory
    .appendingPathComponent("cairn-test-\(UUID().uuidString)", isDirectory: true)
  defer { try? FileManager.default.removeItem(at: scratch) }
  let api = StatusWorkspaceApi(files: ["top.txt": Data("top".utf8), "dir/inner.txt": Data("inner".utf8)])
  let (workspace, _, root) = try makeStatusWorkspace(scratch: scratch, api: api)
  try FileManager.default.createDirectory(
    at: root.appendingPathComponent("dir", isDirectory: true), withIntermediateDirectories: true)
  #expect(FileManager.default.currentDirectoryPath != root.path(percentEncoded: false))

  let rootPath = root.path(percentEncoded: false)
  #expect(try await workspace.pathspecs(cwd: rootPath, ["top.txt", "dir"]) == ["top.txt", "dir"])
  #expect(try await workspace.pathspecs(cwd: rootPath, ["."]) == [])
  let inner = root.appendingPathComponent("dir", isDirectory: true).path(percentEncoded: false)
  #expect(try await workspace.pathspecs(cwd: inner, ["inner.txt"]) == ["dir/inner.txt"])
  #expect(try await workspace.pathspecs(cwd: inner, [".."]) == [])
  await #expect(throws: ClientError.self) {
    try await workspace.pathspecs(cwd: scratch.path(percentEncoded: false), ["elsewhere.txt"])
  }
}

/// `cairn fetch <file>` names one file, not a folder: it is the one file
/// to fetch.
@Test
func testFilePathsOfAFilePathspecIsThatFile() async throws {
  let scratch = FileManager.default.temporaryDirectory
    .appendingPathComponent("cairn-test-\(UUID().uuidString)", isDirectory: true)
  defer { try? FileManager.default.removeItem(at: scratch) }
  let api = StatusWorkspaceApi(files: [
    "top.txt": Data("top".utf8),
    "dir/inner.txt": Data("inner".utf8),
    "dir/deeper/leaf.txt": Data("leaf".utf8),
  ])
  let (workspace, _, root) = try makeStatusWorkspace(scratch: scratch, api: api)
  let names = { (urls: [URL]) in
    urls.map { String($0.path(percentEncoded: false).dropFirst(root.path(percentEncoded: false).count)) }
  }
  #expect(names(try await workspace.filePaths(only: ["top.txt"])) == ["top.txt"])
  #expect(names(try await workspace.filePaths(only: ["dir/inner.txt"])) == ["dir/inner.txt"])
  #expect(names(try await workspace.filePaths(only: ["dir"])) == ["dir/deeper/leaf.txt", "dir/inner.txt"])
}

/// A misspelled fetch path is an actionable error, never a successful empty
/// download that leaves the caller thinking the file is on disk.
@Test
func testFilePathsOfAMissingPathspecExplainTheBase() async throws {
  let scratch = FileManager.default.temporaryDirectory
    .appendingPathComponent("cairn-test-\(UUID().uuidString)", isDirectory: true)
  defer { try? FileManager.default.removeItem(at: scratch) }
  let api = StatusWorkspaceApi(files: ["top.txt": Data("top".utf8)])
  let (workspace, _, _) = try makeStatusWorkspace(scratch: scratch, api: api)

  do {
    _ = try await workspace.filePaths(only: ["missing.txt"])
    Issue.record("a missing fetch path succeeded")
  } catch let error as ClientError {
    #expect(error.description.contains("missing.txt"), "\(error)")
    #expect(error.description.contains("cairn sync"), "\(error)")
  }
}

@Test
func testInformationalMainProbeIsBounded() async throws {
  let scratch = FileManager.default.temporaryDirectory
    .appendingPathComponent("cairn-test-\(UUID().uuidString)", isDirectory: true)
  defer { try? FileManager.default.removeItem(at: scratch) }
  let api = StatusWorkspaceApi(files: [:])
  await api.delayMain(by: 60_000_000_000)
  let (workspace, _, _) = try makeStatusWorkspace(scratch: scratch, api: api)

  #expect(await workspace.fetchMain("repo", boundedNanoseconds: 1_000_000) == nil)
}

/// The open parent is two server round-trips inside `cairn status`. A
/// server that hangs them must not hang the local scan with them: the
/// lookup answers within its grace budget and status reports no parent.
/// Without the budget this test hangs for the full minute the fake
/// endpoint sleeps — the way `cairn status` hung for minutes on every
/// workspace with an open request whenever the server was slow.
@Test
func testInformationalParentProbeIsBounded() async throws {
  let scratch = FileManager.default.temporaryDirectory
    .appendingPathComponent("cairn-test-\(UUID().uuidString)", isDirectory: true)
  defer { try? FileManager.default.removeItem(at: scratch) }
  let api = StatusWorkspaceApi(files: [:])
  await api.delayChangesets(by: 60_000_000_000)
  let (workspace, _, _) = try makeStatusWorkspace(scratch: scratch, api: api, changeset: 5)

  #expect(await workspace.fetchParent(repo: "repo", changeset: 5, boundedNanoseconds: 1_000_000) == nil)
  let status = try await workspace.status()
  #expect(status.parent == nil)
}

/// A repeated status answers the parent from the probe it already has
/// rather than paying two server round-trips again: the parent is display
/// detail, and a few seconds of staleness in it is invisible next to a
/// scan.
@Test
func testParentProbeIsReusedBetweenStatuses() async throws {
  let scratch = FileManager.default.temporaryDirectory
    .appendingPathComponent("cairn-test-\(UUID().uuidString)", isDirectory: true)
  defer { try? FileManager.default.removeItem(at: scratch) }
  let api = StatusWorkspaceApi(files: [:])
  await api.stackChangeset(5, on: 3)
  let (workspace, _, _) = try makeStatusWorkspace(scratch: scratch, api: api, changeset: 5)

  #expect(try await workspace.status().parent == 3)
  let asked = await api.requestedChangesets()
  #expect(try await workspace.status().parent == 3)
  #expect(await api.requestedChangesets() == asked)
}

/// A parent that landed or was abandoned no longer holds the request up:
/// status shows none, exactly as a push onto main does.
@Test
func testLandedParentIsNotReported() async throws {
  let scratch = FileManager.default.temporaryDirectory
    .appendingPathComponent("cairn-test-\(UUID().uuidString)", isDirectory: true)
  defer { try? FileManager.default.removeItem(at: scratch) }
  let api = StatusWorkspaceApi(files: [:])
  await api.stackChangeset(5, on: 3)
  await api.closeChangeset(3)
  let (workspace, _, _) = try makeStatusWorkspace(scratch: scratch, api: api, changeset: 5)

  #expect(try await workspace.status().parent == nil)
}

/// Plain-folder fetch hydrates placeholders in the daemon, but a file that
/// no longer carries the placeholder attribute is a local edit and is left
/// exactly as it is.
@Test
func testPlainFolderFetchHydratesPlaceholdersAndKeepsLocalEdits() async throws {
  let scratch = FileManager.default.temporaryDirectory
    .appendingPathComponent("cairn-test-\(UUID().uuidString)", isDirectory: true)
  defer { try? FileManager.default.removeItem(at: scratch) }
  let api = StatusWorkspaceApi(
    files: [
      "dir/a.txt": Data("server".utf8),
      "dir/keep.txt": Data("base".utf8),
      "dir/run.sh": Data("#!/bin/sh\n".utf8),
      "outside.txt": Data("outside".utf8),
    ],
    executable: ["dir/run.sh": true])
  let (workspace, _, root) = try makeStatusWorkspace(scratch: scratch, api: api, fetched: [])
  try writeFile(Data("local edit".utf8), at: root.appendingPathComponent("dir/keep.txt"))

  let files = try await workspace.hydratePlainFolderFiles(only: ["dir"])

  #expect(files.count == 3)
  #expect(try Data(contentsOf: root.appendingPathComponent("dir/a.txt")) == Data("server".utf8))
  #expect(try Data(contentsOf: root.appendingPathComponent("dir/keep.txt")) == Data("local edit".utf8))
  #expect(placeholderBlob(root.appendingPathComponent("dir/a.txt")) == nil)
  #expect(FileManager.default.isExecutableFile(atPath: root.appendingPathComponent("dir/run.sh").path(percentEncoded: false)))
  #expect(!pathExistsOnDisk(root.appendingPathComponent("outside.txt")))
  #expect((await workspace.state()).fetched.contains("dir"))
}

/// A failed download has not kept the recursive promise `fetched` records:
/// the same fetch can be retried, and sync does not treat missing contents
/// as covered.
@Test
func testPlainFolderFetchRecordsNothingWhenDownloadFails() async throws {
  let scratch = FileManager.default.temporaryDirectory
    .appendingPathComponent("cairn-test-\(UUID().uuidString)", isDirectory: true)
  defer { try? FileManager.default.removeItem(at: scratch) }
  let api = StatusWorkspaceApi(files: ["dir/a.txt": Data("server".utf8)])
  await api.corruptPacks()
  let (workspace, _, _) = try makeStatusWorkspace(scratch: scratch, api: api, fetched: [])

  await #expect(throws: ClientError.self) {
    try await workspace.hydratePlainFolderFiles(only: ["dir"])
  }
  #expect((await workspace.state()).fetched.isEmpty)
}

/// A fetched folder is a recursive promise: when main changes a file there
/// or adds one under a folder made later, sync puts readable bytes down
/// directly rather than replacing the folder with zero-filled placeholders.
@Test
func testSyncMaterializesChangedAndNewFilesUnderFetchedFolders() async throws {
  let scratch = FileManager.default.temporaryDirectory
    .appendingPathComponent("cairn-test-\(UUID().uuidString)", isDirectory: true)
  defer { try? FileManager.default.removeItem(at: scratch) }
  let before = Data("before".utf8)
  let after = Data("after".utf8)
  let child = Data("new child".utf8)
  let api = StatusWorkspaceApi(files: ["pkg/Sources/old.txt": before])
  let (workspace, _, root) = try makeStatusWorkspace(scratch: scratch, api: api, fetched: [])
  _ = try await workspace.hydratePlainFolderFiles(only: ["pkg/Sources"])
  #expect(try Data(contentsOf: root.appendingPathComponent("pkg/Sources/old.txt")) == before)

  await api.moveMain(
    to: 2,
    files: [
      "pkg/Sources/old.txt": after,
      "pkg/Sources/generated/new.txt": child,
    ],
    changes: [
      .object(["path": .string("pkg/Sources/old.txt"), "after": .string(blobId(of: after))]),
      .object(["path": .string("pkg/Sources/generated/new.txt"), "after": .string(blobId(of: child))]),
    ])

  let result = try await workspace.sync()

  #expect(try Data(contentsOf: root.appendingPathComponent("pkg/Sources/old.txt")) == after)
  #expect(try Data(contentsOf: root.appendingPathComponent("pkg/Sources/generated/new.txt")) == child)
  #expect(placeholderBlob(root.appendingPathComponent("pkg/Sources/old.txt")) == nil)
  #expect(placeholderBlob(root.appendingPathComponent("pkg/Sources/generated/new.txt")) == nil)
  #expect(Set(result["hydrate"]?.array?.compactMap(\.string) ?? []) == [
    "pkg/Sources/generated/new.txt", "pkg/Sources/old.txt",
  ])
}

@Test
func testSyncRollsBackWritesAfterALaterPathFails() async throws {
  let scratch = FileManager.default.temporaryDirectory
    .appendingPathComponent("cairn-test-\(UUID().uuidString)", isDirectory: true)
  defer {
    do {
      try FileManager.default.removeItem(at: scratch)
    } catch {
      Issue.record("remove sync test workspace: \(error)")
    }
  }
  let original = Data("before sync".utf8)
  let updated = Data("main updated the file".utf8)
  let added = Data("main added another file".utf8)
  let api = StatusWorkspaceApi(files: ["a.txt": original])
  let (workspace, store, root) = try makeStatusWorkspace(scratch: scratch, api: api)
  try store.saveWorkspace(await workspace.state())
  let originalFile = root.appendingPathComponent("a.txt")
  let addedFile = root.appendingPathComponent("b.txt")
  try writeFile(original, at: originalFile)

  let changes: [JSONValue] = [
    .object(["path": .string("a.txt"), "after": .string(blobId(of: updated))]),
    .object(["path": .string("b.txt"), "after": .string(blobId(of: added))]),
  ]
  // The blob is on the server, but the second file's metadata is temporarily
  // unavailable. Sync has already written a.txt by the time it encounters it.
  await api.moveMain(
    to: 2, files: ["a.txt": updated, "other.txt": added], changes: changes)
  await #expect(throws: ClientError.self) {
    try await workspace.sync()
  }

  let afterFailure = try await workspace.status()
  #expect(afterFailure.base < (afterFailure.main ?? 0))
  #expect(afterFailure.changes.isEmpty)
  #expect(try Data(contentsOf: originalFile) == original)
  #expect(!FileManager.default.fileExists(atPath: addedFile.path(percentEncoded: false)))

  await api.moveMain(to: 3, files: ["a.txt": updated, "b.txt": added], changes: changes)
  let retry = try await workspace.sync()
  #expect(retry["from"]?.unsignedInteger == afterFailure.base)
  #expect(try Data(contentsOf: originalFile) == updated)
  #expect(try Data(contentsOf: addedFile) == added)
  #expect(try await workspace.status().changes.isEmpty)
}

@Test
func testSyncRestoresAnInterruptedSyncBeforeReadingChanges() async throws {
  let scratch = FileManager.default.temporaryDirectory
    .appendingPathComponent("cairn-test-\(UUID().uuidString)", isDirectory: true)
  defer {
    do {
      try FileManager.default.removeItem(at: scratch)
    } catch {
      Issue.record("remove sync test workspace: \(error)")
    }
  }
  let baseContents = Data("at the saved base".utf8)
  let localContents = Data("a local edit".utf8)
  let api = StatusWorkspaceApi(files: ["a.txt": baseContents])
  let (workspace, store, root) = try makeStatusWorkspace(scratch: scratch, api: api)
  let state = await workspace.state()
  try store.saveWorkspace(state)
  let edited = root.appendingPathComponent("a.txt")
  let newPath = "generated/new.txt"
  let newFile = root.appendingPathComponent(newPath)
  try writeFile(localContents, at: edited)
  var journal = try SyncJournal(state: state, store: store)
  try journal.recordFile("a.txt")
  try Data("interrupted write".utf8).write(to: edited)
  try journal.createDirectory("generated")
  try journal.recordFile(newPath)
  try writeFile(Data("never committed".utf8), at: newFile)

  let restarted = Workspace(api: api, cache: await workspace.cache, state: state, store: store)
  _ = try await restarted.sync()

  #expect(try Data(contentsOf: edited) == localContents)
  #expect(!FileManager.default.fileExists(atPath: newFile.deletingLastPathComponent().path(percentEncoded: false)))
  #expect(try await restarted.status().changes.count == 1)
}

@Test
func testSyncRejectsAMainOlderThanTheWorkspace() async throws {
  let scratch = FileManager.default.temporaryDirectory
    .appendingPathComponent("cairn-test-\(UUID().uuidString)", isDirectory: true)
  defer {
    do {
      try FileManager.default.removeItem(at: scratch)
    } catch {
      Issue.record("remove sync test workspace: \(error)")
    }
  }
  let current = Data("current workspace".utf8)
  let api = StatusWorkspaceApi(files: ["file.txt": current])
  let (workspace, _, root) = try makeStatusWorkspace(scratch: scratch, api: api)
  let file = root.appendingPathComponent("file.txt")
  try writeFile(current, at: file)
  let base = await workspace.state().base
  await api.moveMain(
    to: base - 1, files: [:],
    changes: [.object(["path": .string("file.txt"), "after": .null])])

  await #expect(throws: ClientError.self) {
    try await workspace.sync()
  }
  #expect(await workspace.state().base == base)
  #expect(try Data(contentsOf: file) == current)
}

@Test
func testPushTurnsDeletedFilesIntoDeleteOps() async throws {
  let scratch = FileManager.default.temporaryDirectory
    .appendingPathComponent("cairn-test-\(UUID().uuidString)", isDirectory: true)
  defer { try? FileManager.default.removeItem(at: scratch) }
  let api = StatusWorkspaceApi(files: [
    "keep.txt": Data("keep".utf8),
    "gone.txt": Data("gone".utf8),
    "changed.txt": Data("before".utf8),
  ])
  let (workspace, _, root) = try makeStatusWorkspace(scratch: scratch, api: api)
  try writeFile(Data("keep".utf8), at: root.appendingPathComponent("keep.txt"))
  try writeFile(Data("after".utf8), at: root.appendingPathComponent("changed.txt"))

  _ = try await workspace.push(title: "deletions", target: .new)

  let body = try #require(await api.posts.last?.body)
  let ops = try #require(body["ops"]?.array)
  #expect(
    ops.contains { $0["op"]?.string == "delete" && $0["path"]?.string == "gone.txt" },
    "a file missing on disk must reach the request as a delete op")
  #expect(ops.contains { $0["op"]?.string == "put" && $0["path"]?.string == "changed.txt" })
  #expect(!ops.contains { $0["path"]?.string == "keep.txt" })
}

/// Pushing a placeholder the server already knows is only metadata: the
/// sparse file is never downloaded just to upload bytes the server has.
@Test
func testPushOfMovedPlaceholderDoesNotDownloadBlobServerAlreadyHas() async throws {
  let scratch = FileManager.default.temporaryDirectory
    .appendingPathComponent("cairn-test-\(UUID().uuidString)", isDirectory: true)
  defer { try? FileManager.default.removeItem(at: scratch) }
  let contents = Data(repeating: 3, count: 128)
  let id = blobId(of: contents)
  let api = StatusWorkspaceApi(files: ["origin.bin": contents])
  let (workspace, _, root) = try makeStatusWorkspace(scratch: scratch, api: api, fetched: [])
  let moved = root.appendingPathComponent("moved.bin")
  try writeSparsePlaceholder(size: contents.count, blob: id, at: moved)

  _ = try await workspace.push(title: "move placeholder", target: .new)

  let upload = try #require(await api.uploadsReceived.first)
  #expect(upload.blobId == id)
  #expect(upload.path == moved)
  #expect(await api.blobDownloads == 0)
  let body = try #require(await api.posts.last?.body)
  #expect(body["ops"]?.array?.contains {
    $0["op"]?.string == "put" && $0["path"]?.string == "moved.bin" && $0["blob"]?.string == id
  } == true)
}

/// When the destination server does not have a moved placeholder's blob,
/// the upload reads that immutable blob from the content cache (downloading
/// it first), never the placeholder's sparse zero fill.
@Test
func testPushOfMovedPlaceholderUploadsItsRealBlobWhenMissing() async throws {
  let scratch = FileManager.default.temporaryDirectory
    .appendingPathComponent("cairn-test-\(UUID().uuidString)", isDirectory: true)
  defer { try? FileManager.default.removeItem(at: scratch) }
  let contents = Data(repeating: 4, count: 128)
  let id = blobId(of: contents)
  let api = StatusWorkspaceApi(files: ["origin.bin": contents])
  await api.markBlobsMissingOnServer([id])
  let (workspace, _, root) = try makeStatusWorkspace(scratch: scratch, api: api, fetched: [])
  try writeSparsePlaceholder(
    size: contents.count, blob: id, at: root.appendingPathComponent("moved.bin"))

  _ = try await workspace.push(title: "move placeholder", target: .new)

  let upload = try #require(await api.uploadsReceived.first)
  let cache = await workspace.cache
  #expect(upload.blobId == id)
  #expect(upload.path == cache.path(of: id))
  #expect(try Data(contentsOf: upload.path) == contents)
  #expect(await api.blobDownloads == 1)
}

@Test
func testACancelledQueuedOperationDoesNotTakeTheGate() async throws {
  let scratch = FileManager.default.temporaryDirectory
    .appendingPathComponent("cairn-test-\(UUID().uuidString)", isDirectory: true)
  defer { try? FileManager.default.removeItem(at: scratch) }
  let api = StatusWorkspaceApi(files: ["file.txt": Data("before".utf8)])
  let (workspace, _, _) = try makeStatusWorkspace(scratch: scratch, api: api)
  try await workspace.acquireOperation()
  let waiting = Task {
    try await workspace.acquireOperation()
  }
  try await Task.sleep(nanoseconds: 20_000_000)
  waiting.cancel()

  await #expect(throws: CancellationError.self) {
    try await waiting.value
  }

  await workspace.releaseOperation()
  try await workspace.acquireOperation()
  await workspace.releaseOperation()
}

@Test
func testPushRecoversTheRevisionWhoseAnswerWasLost() async throws {
  let scratch = FileManager.default.temporaryDirectory
    .appendingPathComponent("cairn-test-\(UUID().uuidString)", isDirectory: true)
  defer { try? FileManager.default.removeItem(at: scratch) }
  let api = StatusWorkspaceApi(files: ["file.txt": Data("before".utf8)])
  let (workspace, _, root) = try makeStatusWorkspace(scratch: scratch, api: api)
  try writeFile(Data("after".utf8), at: root.appendingPathComponent("file.txt"))
  await api.loseNextRevisionAnswer()
  await api.addConcurrentRevisionOnNextRead()

  let pushed = try await workspace.push(target: .to(41))

  #expect(pushed["revision"]?.unsignedInteger == 1)
}

@Test
func testRepeatingTheSamePushDoesNotWriteADuplicateRevision() async throws {
  let scratch = FileManager.default.temporaryDirectory
    .appendingPathComponent("cairn-test-\(UUID().uuidString)", isDirectory: true)
  defer { try? FileManager.default.removeItem(at: scratch) }
  let api = StatusWorkspaceApi(files: ["file.txt": Data("before".utf8)])
  let (workspace, _, root) = try makeStatusWorkspace(scratch: scratch, api: api)
  try writeFile(Data("after".utf8), at: root.appendingPathComponent("file.txt"))

  let first = try await workspace.push(target: .to(41))
  let second = try await workspace.push(target: .to(41))

  #expect(first["revision"] == second["revision"])
  let posts = await api.posts
  #expect(posts.filter { $0.path.contains("/revisions") }.count == 1)
}

@Test
func testNewPushRecoversTheChangesetWhoseAnswerWasLost() async throws {
  let scratch = FileManager.default.temporaryDirectory
    .appendingPathComponent("cairn-test-\(UUID().uuidString)", isDirectory: true)
  defer { try? FileManager.default.removeItem(at: scratch) }
  let api = StatusWorkspaceApi(files: ["file.txt": Data("before".utf8)])
  let (workspace, _, root) = try makeStatusWorkspace(scratch: scratch, api: api)
  try writeFile(Data("after".utf8), at: root.appendingPathComponent("file.txt"))
  await api.loseNextRevisionAnswer()

  let pushed = try await workspace.push(title: "recovered request", target: .new)

  #expect(pushed["changeset"]?.unsignedInteger == 42)
}

@Test
func testAnInterruptedPushIsReconciledEvenAfterTheRequestCloses() async throws {
  for closedState in ["landed", "abandoned"] {
    let scratch = FileManager.default.temporaryDirectory
      .appendingPathComponent("cairn-test-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: scratch) }
    let api = StatusWorkspaceApi(files: ["file.txt": Data("before".utf8)])
    let (workspace, store, root) = try makeStatusWorkspace(scratch: scratch, api: api)
    try writeFile(Data("before".utf8), at: root.appendingPathComponent("file.txt"))
    let after = Data("after".utf8)
    let op: JSONValue = .object([
      "op": .string("put"), "path": .string("file.txt"), "blob": .string(blobId(of: after)),
      "executable": .bool(false),
    ])
    let revision: JSONValue = .object([
      "number": .number(1), "base": .number(1), "kind": .string("push"),
      "parentRevision": .null, "ops": .array([op]),
    ])
    await api.setRevisions([revision], changeset: 42)
    await api.setChangesetSummary(.object([
      "id": .number(42), "title": .string("interrupted"), "description": .string(""),
      "parent": .null, "state": .string(closedState), "createdAt": .number(Date().timeIntervalSince1970),
    ]), changeset: 42)
    if closedState == "landed" {
      await api.closeChangeset(42)
    } else {
      await api.abandonChangeset(42)
    }
    try store.save(
      InterruptedPush(
        changeset: nil, title: "interrupted", description: "", base: 1, ops: [op],
        resolution: false, parent: nil, parentRevision: nil, origin: nil, attemptedAt: Date(),
        creationScanFloor: 0),
      to: store.workspacesDirectory.appendingPathComponent("status-workspace.push.kten"))

    await #expect(throws: (any Error).self) {
      try await workspace.push(title: "would duplicate", target: .new)
    }

    #expect(await workspace.state().changeset == 42)
    #expect(await api.posts.isEmpty)
    #expect(!FileManager.default.fileExists(
      atPath: store.workspacesDirectory.appendingPathComponent("status-workspace.push.kten")
        .path(percentEncoded: false)))
  }
}

@Test
func testSyncSettlesAnInterruptedPushBeforeRebasing() async throws {
  let scratch = FileManager.default.temporaryDirectory
    .appendingPathComponent("cairn-test-\(UUID().uuidString)", isDirectory: true)
  defer { try? FileManager.default.removeItem(at: scratch) }
  let before = Data("before".utf8)
  let api = StatusWorkspaceApi(files: ["file.txt": before])
  let (workspace, store, root) = try makeStatusWorkspace(scratch: scratch, api: api)
  let after = Data("after".utf8)
  try writeFile(after, at: root.appendingPathComponent("file.txt"))
  let op: JSONValue = .object([
    "op": .string("put"), "path": .string("file.txt"), "blob": .string(blobId(of: after)),
    "executable": .bool(false),
  ])
  await api.setRevisions([
    .object([
      "number": .number(1), "base": .number(1), "kind": .string("push"),
      "parentRevision": .null, "ops": .array([op]),
    ])
  ], changeset: 42)
  await api.setChangesetSummary(.object([
    "id": .number(42), "title": .string("interrupted"), "description": .string(""),
    "parent": .null, "state": .string("open"), "createdAt": .number(Date().timeIntervalSince1970),
  ]), changeset: 42)
  let journal = store.workspacesDirectory.appendingPathComponent("status-workspace.push.kten")
  try store.save(
    InterruptedPush(
      changeset: nil, title: "interrupted", description: "", base: 1, ops: [op],
      resolution: false, parent: nil, parentRevision: nil, origin: nil, attemptedAt: Date(),
      creationScanFloor: 0),
    to: journal)

  let unrelated = Data("main moved independently".utf8)
  await api.moveMain(
    to: 2,
    files: ["file.txt": before, "other.txt": unrelated],
    changes: [
      .object(["path": .string("other.txt"), "after": .string(blobId(of: unrelated))])
    ])

  _ = try await workspace.sync()

  let synced = await workspace.state()
  #expect(synced.base == 2)
  #expect(synced.changeset == 42)
  #expect(!FileManager.default.fileExists(atPath: journal.path(percentEncoded: false)))
}

@Test
func testSyncUsesARecoveredLandedPushAsItsMergeBase() async throws {
  let scratch = FileManager.default.temporaryDirectory
    .appendingPathComponent("cairn-test-\(UUID().uuidString)", isDirectory: true)
  defer { try? FileManager.default.removeItem(at: scratch) }
  let before = Data("before".utf8)
  let pushed = Data("pushed".utf8)
  let mainAfter = Data("main after the landing".utf8)
  let api = StatusWorkspaceApi(files: ["file.txt": before])
  let (workspace, store, root) = try makeStatusWorkspace(scratch: scratch, api: api)
  try writeFile(pushed, at: root.appendingPathComponent("file.txt"))
  let op: JSONValue = .object([
    "op": .string("put"), "path": .string("file.txt"), "blob": .string(blobId(of: pushed)),
    "executable": .bool(false),
  ])
  await api.setRevisions([
    .object([
      "number": .number(1), "base": .number(1), "kind": .string("push"),
      "parentRevision": .null, "ops": .array([op]),
    ])
  ], changeset: 42)
  await api.setChangesetSummary(.object([
    "id": .number(42), "title": .string("interrupted"), "description": .string(""),
    "parent": .null, "state": .string("landed"), "landedAs": .number(2),
    "createdAt": .number(Date().timeIntervalSince1970),
  ]), changeset: 42)
  await api.closeChangeset(42)
  let journal = store.workspacesDirectory.appendingPathComponent("status-workspace.push.kten")
  try store.save(
    InterruptedPush(
      changeset: nil, title: "interrupted", description: "", base: 1, ops: [op],
      resolution: false, parent: nil, parentRevision: nil, origin: nil, attemptedAt: Date(),
      creationScanFloor: 0),
    to: journal)
  await api.moveMain(
    to: 2,
    files: ["file.txt": pushed],
    changes: [
      .object(["path": .string("file.txt"), "after": .string(blobId(of: pushed))])
    ])
  await api.moveMain(
    to: 3,
    files: ["file.txt": mainAfter],
    changes: [
      .object(["path": .string("file.txt"), "after": .string(blobId(of: mainAfter))])
    ])

  let result = try await workspace.sync()

  #expect(result["conflicts"]?.array?.isEmpty == true)
  #expect(try Data(contentsOf: root.appendingPathComponent("file.txt")) == mainAfter)
  let synced = await workspace.state()
  #expect(synced.base == 3)
  #expect(synced.changeset == nil)
}

@Test
func testAnUnreadableInterruptedPushJournalBlocksABlindRetry() async throws {
  let scratch = FileManager.default.temporaryDirectory
    .appendingPathComponent("cairn-test-\(UUID().uuidString)", isDirectory: true)
  defer { try? FileManager.default.removeItem(at: scratch) }
  let api = StatusWorkspaceApi(files: ["file.txt": Data("before".utf8)])
  let (workspace, store, root) = try makeStatusWorkspace(scratch: scratch, api: api)
  try writeFile(Data("before".utf8), at: root.appendingPathComponent("file.txt"))
  let journal = store.workspacesDirectory.appendingPathComponent("status-workspace.push.kten")
  try FileManager.default.createDirectory(at: journal.deletingLastPathComponent(), withIntermediateDirectories: true)
  try Data("not kten".utf8).write(to: journal)

  await #expect(throws: ClientError.self) {
    try await workspace.push(title: "would duplicate", target: .new)
  }

  #expect(await api.posts.isEmpty)
}

/// A full workspace is not a second copy of the machine's content store:
/// downloads are verified into the shared cache and cloned out from there,
/// so another workspace at the same base uses the same blob rather than
/// downloading or storing it again.
@Test
func testFullWorkspaceDownloadsThroughTheSharedBlobCache() async throws {
  let scratch = FileManager.default.temporaryDirectory
    .appendingPathComponent("cairn-test-\(UUID().uuidString)", isDirectory: true)
  defer { try? FileManager.default.removeItem(at: scratch) }
  let bytes = Data("shared".utf8)
  let id = blobId(of: bytes)
  let api = StatusWorkspaceApi(files: ["shared.txt": bytes])
  let root = scratch.appendingPathComponent("root", isDirectory: true)
  let blobStore = scratch.appendingPathComponent("blobs", isDirectory: true)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  let workspace = Workspace(
    api: api,
    cache: BlobCache(directory: blobStore),
    state: WorkspaceState(
      id: "full-workspace", repo: "repo", root: root.path(percentEncoded: false),
      base: 1, populated: [], full: true),
    store: LocalStore(home: scratch.appendingPathComponent("home", isDirectory: true)))

  try await workspace.downloadEverything()

  #expect(try Data(contentsOf: root.appendingPathComponent("shared.txt")) == bytes)
  #expect(FileManager.default.fileExists(atPath: BlobCache(directory: blobStore).path(of: id).path(percentEncoded: false)))
  #expect(await workspace.downloading == 0)
}

@Test
func testCorruptPackedBlobIsRejectedBeforeHydratingTheWorkspace() async throws {
  let scratch = FileManager.default.temporaryDirectory
    .appendingPathComponent("cairn-test-\(UUID().uuidString)", isDirectory: true)
  defer { try? FileManager.default.removeItem(at: scratch) }
  let bytes = Data("correct".utf8)
  let api = StatusWorkspaceApi(files: ["packed.txt": bytes])
  await api.corruptPacks()
  let root = scratch.appendingPathComponent("root", isDirectory: true)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  let workspace = Workspace(
    api: api,
    cache: BlobCache(directory: scratch.appendingPathComponent("blobs", isDirectory: true)),
    state: WorkspaceState(
      id: "full-workspace", repo: "repo", root: root.path(percentEncoded: false),
      base: 1, populated: [], full: true),
    store: LocalStore(home: scratch.appendingPathComponent("home", isDirectory: true)))

  do {
    try await workspace.downloadEverything()
    Issue.record("a corrupt packed blob should have failed hydration")
  } catch let error as ClientError {
    #expect(error.description.contains("arrived damaged"))
  }
  #expect(
    !FileManager.default.fileExists(
      atPath: root.appendingPathComponent("packed.txt").path(percentEncoded: false)))
  #expect(await workspace.downloading == 0, "a failed prefetch must not leave phantom downloads in status")
}

@Test
func testCleanPlaceholderIsTrustedAndModeEditIsNotReadAsContent() async throws {
  let scratch = FileManager.default.temporaryDirectory
    .appendingPathComponent("cairn-test-\(UUID().uuidString)", isDirectory: true)
  defer { try? FileManager.default.removeItem(at: scratch) }
  let contents = Data(repeating: 7, count: 128)
  let id = blobId(of: contents)
  let api = StatusWorkspaceApi(files: ["placeholder.bin": contents])
  let (workspace, store, root) = try makeStatusWorkspace(scratch: scratch, api: api)
  let file = root.appendingPathComponent("placeholder.bin")
  try writeSparsePlaceholder(size: contents.count, blob: id, at: file)

  // The sparse zero bytes are never opened: hashing them would not produce
  // the base blob, yet a clean placeholder is no change. It is remembered as
  // a metadata-bound clean file too, so later scans need neither content nor
  // another xattr probe.
  #expect(try await workspace.status().changes.isEmpty)
  #expect(try await workspace.status().changes.isEmpty)
  #expect(store.loadFileHashes(id: "status-workspace")[file.path(percentEncoded: false)]?.blobId == id)

  // A mode-only edit is still a change, and it is reported with the same
  // content blob rather than by reading the placeholder's zero fill.
  #expect(chmod(file.path(percentEncoded: false), 0o755) == 0)
  let changed = try await workspace.status()
  #expect(changed.changes == [.modified(path: "placeholder.bin", blob: id)])
  #expect(
    try await workspace.diff(only: [])
      == "diff --git a/placeholder.bin b/placeholder.bin\nold mode 100644\nnew mode 100755\n")
}

/// Moving or copying a placeholder moves the immutable content reference,
/// not the sparse zero bytes that represent it on disk. Both a file directly
/// under a filled folder and one inside a wholly added tree answer with the
/// marked blob without reading those zero bytes.
@Test
func testMovedAndCopiedPlaceholdersKeepTheirImmutableBlob() async throws {
  let scratch = FileManager.default.temporaryDirectory
    .appendingPathComponent("cairn-test-\(UUID().uuidString)", isDirectory: true)
  defer { try? FileManager.default.removeItem(at: scratch) }
  let contents = Data(repeating: 9, count: 256)
  let id = blobId(of: contents)
  let api = StatusWorkspaceApi(files: ["origin.bin": contents])
  let (workspace, _, root) = try makeStatusWorkspace(scratch: scratch, api: api, fetched: [])
  try writeSparsePlaceholder(
    size: contents.count, blob: id, at: root.appendingPathComponent("origin.bin"))
  try writeSparsePlaceholder(
    size: contents.count, blob: id, at: root.appendingPathComponent("copied.bin"))
  try writeSparsePlaceholder(
    size: contents.count, blob: id, at: root.appendingPathComponent("moved/inner.bin"))

  let expected: [Change] = [
    .added(path: "copied.bin", blob: id),
    .added(path: "moved/inner.bin", blob: id),
  ]
  #expect(try await workspace.status().changes == expected)
  #expect(try await workspace.status().changes == expected)
}

/// A moved unfilled directory is logically the immutable tree its marker
/// names even though its backing shadow is physically empty. Status must
/// structure that tree before scanning it; otherwise a move becomes a
/// delete-only edit and loses the tree from the repository.
@Test
func testMovedUnfilledDirectoryScansItsImmutableTree() async throws {
  let scratch = FileManager.default.temporaryDirectory
    .appendingPathComponent("cairn-test-\(UUID().uuidString)", isDirectory: true)
  defer { try? FileManager.default.removeItem(at: scratch) }
  let inner = Data("inner".utf8)
  let deep = Data("deep".utf8)
  let innerBlob = blobId(of: inner)
  let deepBlob = blobId(of: deep)
  let api = StatusWorkspaceApi(files: [
    "tree/inner.txt": inner,
    "tree/nested/deep.txt": deep,
  ])
  let tree = String(repeating: "a", count: 64)
  let nestedTree = String(repeating: "b", count: 64)
  await api.putTree(tree, entries: [
    ViewEntry(name: "inner.txt", kind: "file", id: innerBlob, size: UInt64(inner.count)),
    ViewEntry(name: "nested", kind: "dir", id: nestedTree),
  ])
  await api.putTree(nestedTree, entries: [
    ViewEntry(name: "deep.txt", kind: "file", id: deepBlob, size: UInt64(deep.count))
  ])
  let (workspace, _, root) = try makeStatusWorkspace(scratch: scratch, api: api)
  let moved = root.appendingPathComponent("moved", isDirectory: true)
  try FileManager.default.createDirectory(at: moved, withIntermediateDirectories: true)
  try setXattr(moved, BackingAttributes.unfilled, Data(tree.utf8))

  let changes = try await workspace.status().changes

  #expect(changes.contains(.added(path: "moved/inner.txt", blob: innerBlob)))
  #expect(changes.contains(.added(path: "moved/nested/deep.txt", blob: deepBlob)))
  #expect(changes.contains(.deleted(path: "tree/inner.txt")))
  #expect(changes.contains(.deleted(path: "tree/nested/deep.txt")))
  #expect(await api.blobDownloads == 0)
}

/// An unfilled directory still at its base path is usually the unchanged
/// original. Its tree id is compared with the base parent's immutable id:
/// equality must not materialize a whole sparse tree on every status.
@Test
func testUnchangedUnfilledBaseDirectoryIsNotMaterialized() async throws {
  let scratch = FileManager.default.temporaryDirectory
    .appendingPathComponent("cairn-test-\(UUID().uuidString)", isDirectory: true)
  defer { try? FileManager.default.removeItem(at: scratch) }
  let contents = Data("target".utf8)
  let blob = blobId(of: contents)
  let tree = String(repeating: "c", count: 64)
  let api = StatusWorkspaceApi(files: ["target/file.txt": contents])
  await api.putTree(tree, entries: [
    ViewEntry(name: "file.txt", kind: "file", id: blob, size: UInt64(contents.count))
  ])
  await api.putDirectoryTreeId("target", tree)
  let (workspace, _, root) = try makeStatusWorkspace(scratch: scratch, api: api)
  let target = root.appendingPathComponent("target", isDirectory: true)
  try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
  try setXattr(target, BackingAttributes.unfilled, Data(tree.utf8))

  #expect(try await workspace.status().changes.isEmpty)
  #expect(getXattr(target, BackingAttributes.unfilled) != nil)
  #expect(await api.blobDownloads == 0)
}

/// Copying a different unfilled tree over a directory that exists in the
/// base is an edit, not a clean no-op and never a delete-only loss of the
/// replacement. The scan materializes only that differing skeleton and the
/// ordinary base comparator reports the differing file as a modification.
@Test
func testUnfilledTreeReplacingBaseDirectoryScansAsModification() async throws {
  let scratch = FileManager.default.temporaryDirectory
    .appendingPathComponent("cairn-test-\(UUID().uuidString)", isDirectory: true)
  defer { try? FileManager.default.removeItem(at: scratch) }
  let old = Data("old".utf8)
  let new = Data("new".utf8)
  let oldBlob = blobId(of: old)
  let newBlob = blobId(of: new)
  let baseTree = String(repeating: "d", count: 64)
  let replacementTree = String(repeating: "e", count: 64)
  let api = StatusWorkspaceApi(files: ["target/file.txt": old])
  await api.putTree(baseTree, entries: [
    ViewEntry(name: "file.txt", kind: "file", id: oldBlob, size: UInt64(old.count))
  ])
  await api.putTree(replacementTree, entries: [
    ViewEntry(name: "file.txt", kind: "file", id: newBlob, size: UInt64(new.count))
  ])
  await api.putDirectoryTreeId("target", baseTree)
  let (workspace, _, root) = try makeStatusWorkspace(scratch: scratch, api: api)
  let target = root.appendingPathComponent("target", isDirectory: true)
  try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
  try setXattr(target, BackingAttributes.unfilled, Data(replacementTree.utf8))

  let changes = try await workspace.status().changes

  #expect(changes == [.modified(path: "target/file.txt", blob: newBlob)])
  #expect(await api.blobDownloads == 0)
}

/// A placeholder holds no bytes of anyone's, whatever its marker names: one
/// whose marker names another blob (copied from another workspace, or left
/// by an interrupted sync) is still no change, so push never sends its NUL
/// bytes; a marker that is no blob id at all proves nothing, and the file's
/// bytes are what it holds.
@Test
func testAPlaceholderMarkerForAnotherBlobIsNoChange() async throws {
  let scratch = FileManager.default.temporaryDirectory
    .appendingPathComponent("cairn-test-\(UUID().uuidString)", isDirectory: true)
  defer { try? FileManager.default.removeItem(at: scratch) }
  let contents = Data(repeating: 5, count: 128)
  let id = blobId(of: contents)
  let api = StatusWorkspaceApi(files: ["placeholder.bin": contents])
  let (workspace, _, root) = try makeStatusWorkspace(scratch: scratch, api: api, fetched: [])
  let file = root.appendingPathComponent("placeholder.bin")
  let zeroHash = blobId(of: Data(repeating: 0, count: contents.count))

  try writeSparsePlaceholder(size: contents.count, blob: blobId(of: Data("other".utf8)), at: file)
  #expect(try await workspace.status().changes.isEmpty)

  try FileManager.default.removeItem(at: file)
  try writeSparsePlaceholder(size: contents.count, blob: id, at: file)
  try setXattr(file, BackingAttributes.blob, Data([0xff]))
  #expect(try await workspace.status().changes == [.modified(path: "placeholder.bin", blob: zeroHash)])
}

@Test
func testHydratedModeOnlyEditIsStillDetectedAfterACacheHit() async throws {
  let scratch = FileManager.default.temporaryDirectory
    .appendingPathComponent("cairn-test-\(UUID().uuidString)", isDirectory: true)
  defer { try? FileManager.default.removeItem(at: scratch) }
  let contents = Data("#!/bin/sh\nexit 0\n".utf8)
  let id = blobId(of: contents)
  let api = StatusWorkspaceApi(files: ["script.sh": contents])
  let (workspace, _, root) = try makeStatusWorkspace(scratch: scratch, api: api)
  let file = root.appendingPathComponent("script.sh")
  try writeFile(contents, at: file)

  // The first scan hashes and caches the unchanged file; the second answers
  // from metadata. chmod then changes no byte and no size/mtime need be
  // relied on: mode+ctime invalidate the row and the executable edit is
  // reported with the unchanged content blob.
  #expect(try await workspace.status().changes.isEmpty)
  #expect(try await workspace.status().changes.isEmpty)
  #expect(chmod(file.path(percentEncoded: false), 0o755) == 0)
  #expect(try await workspace.status().changes == [.modified(path: "script.sh", blob: id)])
  #expect(
    try await workspace.diff(only: [])
      == "diff --git a/script.sh b/script.sh\nold mode 100644\nnew mode 100755\n")
}

@Test
func testEventOverflowRacingAScanStaysDirty() {
  var dirty = DirtyPaths(limit: 2)
  dirty.record("a", at: 1)
  dirty.record("b", at: 2)
  dirty.record("a", at: 3)
  dirty.clear(through: 2)
  #expect(dirty.paths == ["a"])
  dirty.record("b", at: 4)
  dirty.record("c", at: 5)
  #expect(dirty.paths.isEmpty && dirty.overflow != nil)
  dirty.record("during-scan", at: 6)
  dirty.clear(through: 5)
  #expect(dirty.overflow != nil)
  dirty.clear(through: 6)
  dirty.record("after-scan", at: 7)
  #expect(dirty.overflow == nil && dirty.paths == ["after-scan"])
}

@Test
func testIdleObservationsEvictByCoverageAndChanges() async {
  let pool = Workspace.IdleObservations(rowLimit: 5, workspaceLimit: 3)
  let first = UUID(), second = UUID(), third = UUID()
  let result = Workspace.ScanObservation(
    base: 1, changes: ["a": .deleted(path: "a")], ignored: [],
    coverage: [""], sortedChangePaths: ["a"], sortedIgnored: [])
  await pool.park(result, for: first)
  await pool.park(result, for: second)
  #expect(await pool.take(first)?.changes == result.changes)
  #expect(await pool.take(first) == nil)
  await pool.park(result, for: first)
  await pool.park(result, for: third)
  #expect(await pool.take(second) == nil)
  var large = result
  large.coverage = ["a", "b", "c", "d", "e"]
  await pool.park(large, for: first)
  #expect(await pool.take(first) == nil)
  #expect(await pool.take(third)?.changes == result.changes)
}

@Test
func testScopedScanLeavesFullHashCacheAndUnrelatedInvalidationsIntact() async throws {
  let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  let original = Data("before".utf8)
  let edited = Data("after".utf8)
  let api = StatusWorkspaceApi(files: ["scope/item": original, "other/item": original])
  let (warm, store, root) = try makeStatusWorkspace(scratch: scratch, api: api)
  let selected = root.appendingPathComponent("scope/item")
  let other = root.appendingPathComponent("other/item")
  try writeFile(original, at: selected)
  try writeFile(original, at: other)
  #expect(try await warm.status().changes.isEmpty)
  let persisted = store.hashesFile(id: warm.workspaceId)
  let stamp = try #require(try FileStat.lookup(persisted))
  let (cold, _, _) = try makeStatusWorkspace(scratch: scratch, api: api)
  try writeFile(edited, at: selected)
  #expect(try await cold.status(only: ["scope"]).changes == [
    .modified(path: "scope/item", blob: blobId(of: edited))
  ])
  #expect(try FileStat.lookup(persisted)?.inode == stamp.inode)
  #expect(try await cold.status().changes.map(\.path) == ["scope/item"])
  try writeFile(edited, at: other)
  let before = await api.requestedFileSnapshots()
  #expect(try await cold.status(only: ["scope"]).changes.map(\.path) == ["scope/item"])
  let additional = await api.requestedFileSnapshots().dropFirst(before.count)
  #expect(!additional.contains("other") && !additional.contains("other/item"))
  #expect(try await cold.status().changes.map(\.path) == ["other/item", "scope/item"])
  try FileManager.default.removeItem(at: scratch)
}

@Test
func testIdleHashTablesHandOffAndEvictColdWorkspaces() {
  let pool = IdleHashTables(rowLimit: 2, tableLimit: 2)
  let first = UUID(), second = UUID(), third = UUID()
  let row = CachedFileHash(path: "a", length: 1, seconds: 1, nanoseconds: 0, blobId: blobId(of: Data([1])))
  let rows = ["a": row]
  pool.park(rows, for: first)
  pool.park(rows, for: second)
  #expect(pool.take(first) == rows)
  #expect(pool.take(first) == nil)
  pool.park(rows, for: first)
  pool.park(rows, for: third)
  #expect(pool.take(second) == nil)
  #expect(pool.take(first) == rows)
  pool.park(["a": row, "b": row, "c": row], for: first)
  #expect(pool.take(first) == nil)
  #expect(pool.take(third) == rows)
}

@Test
func testFileHashCacheLoadsOnDemandAndChecksChangedMetadata() async throws {
  let scratch = FileManager.default.temporaryDirectory
    .appendingPathComponent("cairn-test-\(UUID().uuidString)", isDirectory: true)
  defer { try? FileManager.default.removeItem(at: scratch) }
  let api = StatusWorkspaceApi(files: [:])
  let (workspace, store, root) = try makeStatusWorkspace(scratch: scratch, api: api)
  let file = root.appendingPathComponent("mutable.txt")
  let one = Data("one".utf8)
  let two = Data("two".utf8)
  try writeFile(one, at: file)
  let originalMeta = try #require(try FileStat.lookup(file))

  // A second view reconnects before the first view publishes its scan.
  // Its first lookup must see the newly published hash without a remount.
  let (cleanRestart, _, _) = try makeStatusWorkspace(scratch: scratch, api: api)
  let first = try await workspace.status()
  #expect(first.changes == [.added(path: "mutable.txt", blob: blobId(of: one))])
  let key = file.path(percentEncoded: false)
  let row = try #require(store.loadFileHashes(id: "status-workspace")[key])
  #expect(row.inode == originalMeta.inode)
  #expect(row.changedSeconds == originalMeta.changedSeconds)
  #expect(row.mode == originalMeta.mode)
  #expect(await cleanRestart.cachedFileHash(file, originalMeta) == blobId(of: one))
  for mutate in [
    { (meta: inout FileStat) in meta.size += 1 },
    { (meta: inout FileStat) in meta.modifiedSeconds += 1 },
    { (meta: inout FileStat) in meta.modifiedNanoseconds += 1 },
    { (meta: inout FileStat) in meta.inode += 1 },
    { (meta: inout FileStat) in meta.changedSeconds += 1 },
    { (meta: inout FileStat) in meta.changedNanoseconds += 1 },
    { (meta: inout FileStat) in meta.mode ^= 0o111 },
  ] {
    var changed = originalMeta
    mutate(&changed)
    #expect(await cleanRestart.cachedFileHash(file, changed) == nil)
  }

  // Same inode, same size and exactly the same mtime: size+mtime alone
  // would reuse the old hash. `ctime` must invalidate it, even across a
  // daemon restart (a new Workspace loading the persisted cache).
  try writeFile(two, at: file)
  try restoreTimes(of: file, to: originalMeta)
  let (restarted, _, _) = try makeStatusWorkspace(scratch: scratch, api: api)
  let second = try await restarted.status()
  #expect(second.changes == [.added(path: "mutable.txt", blob: blobId(of: two))])
}

@Test
func testPathspecScansDirectoryReplacementsExactly() async throws {
  let scratch = FileManager.default.temporaryDirectory
    .appendingPathComponent("cairn-test-\(UUID().uuidString)", isDirectory: true)
  defer { try? FileManager.default.removeItem(at: scratch) }
  let api = StatusWorkspaceApi(files: [
    "target/base.txt": Data("base".utf8),
    "swap": Data("file".utf8),
    "lost/base.txt": Data("lost".utf8),
    "outside/base.txt": Data("outside".utf8),
  ])
  let (workspace, _, root) = try makeStatusWorkspace(scratch: scratch, api: api)
  // `target` was a folder at the base but is a file now; `swap` was a file
  // but is a folder now; `lost` is gone altogether.
  try writeFile(Data("replacement".utf8), at: root.appendingPathComponent("target"))
  try writeFile(Data("new".utf8), at: root.appendingPathComponent("swap/child.txt"))

  let full = try await workspace.status()
  for spec in ["target", "swap", "lost"] {
    let limited = try await workspace.status(only: [spec])
    #expect(
      limited.changes == full.changes.filter { within($0.path, only: [spec]) },
      "\(spec): \(limited.changes) != \(full.changes)")
  }
  let target = try await workspace.status(only: ["target"])
  #expect(target.changes.map(\.path) == ["target", "target/base.txt"])
  let swap = try await workspace.status(only: ["swap"])
  #expect(swap.changes.map(\.path) == ["swap", "swap/child.txt"])
  let lost = try await workspace.status(only: ["lost"])
  #expect(lost.changes.map(\.path) == ["lost/base.txt"])
}

@Test
func testStatusScanReadsOneFileSnapshotRatherThanATreePerDirectory() async throws {
  let scratch = FileManager.default.temporaryDirectory
    .appendingPathComponent("cairn-test-\(UUID().uuidString)", isDirectory: true)
  defer { try? FileManager.default.removeItem(at: scratch) }
  let api = StatusWorkspaceApi(files: [
    "a/one.txt": Data("one".utf8),
    "a/b/two.txt": Data("two".utf8),
    "c/three.txt": Data("three".utf8),
  ])
  let (workspace, _, root) = try makeStatusWorkspace(scratch: scratch, api: api)
  try writeFile(Data("one".utf8), at: root.appendingPathComponent("a/one.txt"))
  try writeFile(Data("two".utf8), at: root.appendingPathComponent("a/b/two.txt"))
  try writeFile(Data("three".utf8), at: root.appendingPathComponent("c/three.txt"))

  #expect(try await workspace.status().changes.isEmpty)

  let requests = await api.requestedFileSnapshots()
  #expect(requests == [""], "one immutable file snapshot answers the whole scan: \(requests)")
  let listed = await api.requestedTrees()
  #expect(listed.isEmpty, "a scan must not list every base directory separately: \(listed)")
}

@Test
func testConcurrentStatusesShareOneWorkspaceScan() async throws {
  let scratch = FileManager.default.temporaryDirectory
    .appendingPathComponent("cairn-test-\(UUID().uuidString)", isDirectory: true)
  defer { try? FileManager.default.removeItem(at: scratch) }
  let api = StatusWorkspaceApi(files: [
    "a/one.txt": Data("one".utf8),
    "a/b/two.txt": Data("two".utf8),
    "c/three.txt": Data("three".utf8),
  ])
  await api.delayFileSnapshots(by: 150_000_000)
  let (workspace, _, root) = try makeStatusWorkspace(scratch: scratch, api: api)
  try writeFile(Data("one".utf8), at: root.appendingPathComponent("a/one.txt"))
  try writeFile(Data("two".utf8), at: root.appendingPathComponent("a/b/two.txt"))
  try writeFile(Data("three".utf8), at: root.appendingPathComponent("c/three.txt"))

  let first = Task { try await workspace.status() }
  let second = Task { try await workspace.status() }
  let firstStatus = try await first.value
  let secondStatus = try await second.value

  #expect(firstStatus.changes.isEmpty)
  #expect(secondStatus.changes.isEmpty)
  let requests = await api.requestedFileSnapshots()
  #expect(
    requests == [""],
    "a concurrent duplicate status waits for the scan already running, then reuses it: \(requests)")
}

@Test
func testPathspecSnapshotFetchesOnlyTheRequestedRoot() async throws {
  let scratch = FileManager.default.temporaryDirectory
    .appendingPathComponent("cairn-test-\(UUID().uuidString)", isDirectory: true)
  defer { try? FileManager.default.removeItem(at: scratch) }
  let api = StatusWorkspaceApi(files: [
    "dir/changed.txt": Data("before".utf8),
    "outside/changed.txt": Data("before".utf8),
  ])
  let (workspace, _, root) = try makeStatusWorkspace(scratch: scratch, api: api)
  try writeFile(Data("after".utf8), at: root.appendingPathComponent("dir/changed.txt"))
  try writeFile(Data("after".utf8), at: root.appendingPathComponent("outside/changed.txt"))

  let limited = try await workspace.status(only: ["dir"])
  #expect(limited.changes.map(\.path) == ["dir/changed.txt"])
  // The base comes from the requested root's immutable file rows, never the
  // whole monorepo's list and never one folder-listing request per directory.
  let requests = await api.requestedFileSnapshots()
  #expect(!requests.contains(""), "a scoped scan must not read the whole monorepo snapshot: \(requests)")
  #expect(requests.allSatisfy { $0 == "dir" || $0.hasPrefix("dir/") }, "\(requests)")
  let listed = await api.requestedTrees()
  #expect(listed.isEmpty, "a scoped scan must not list folders one at a time: \(listed)")
}

@Test
func testFilePathspecSnapshotFallsBackToItsParentDirectory() async throws {
  let scratch = FileManager.default.temporaryDirectory
    .appendingPathComponent("cairn-test-\(UUID().uuidString)", isDirectory: true)
  defer { try? FileManager.default.removeItem(at: scratch) }
  let api = StatusWorkspaceApi(files: [
    "dir/changed.txt": Data("before".utf8),
    "dir/sibling.txt": Data("sibling".utf8),
  ])
  let (workspace, _, root) = try makeStatusWorkspace(scratch: scratch, api: api)
  try writeFile(Data("after".utf8), at: root.appendingPathComponent("dir/changed.txt"))

  let limited = try await workspace.status(only: ["dir/changed.txt"])
  #expect(limited.changes.map(\.path) == ["dir/changed.txt"])
  // The file's base row comes from its parent's immutable file rows; nothing
  // wider is read, and the sibling is never looked at.
  let requests = await api.requestedFileSnapshots()
  #expect(!requests.contains(""), "a scoped scan must not read the whole monorepo snapshot: \(requests)")
  #expect(requests.allSatisfy { $0 == "dir" || $0.hasPrefix("dir/") }, "\(requests)")
  let listed = await api.requestedTrees()
  #expect(listed.isEmpty, "the parent supplies the base row without folder listings: \(listed)")
}

@Test
func testColdPathspecSnapshotPreservesReplacedDirectoryDeletions() async throws {
  let scratch = FileManager.default.temporaryDirectory
    .appendingPathComponent("cairn-test-\(UUID().uuidString)", isDirectory: true)
  defer { try? FileManager.default.removeItem(at: scratch) }
  let api = StatusWorkspaceApi(files: [
    "target/base.txt": Data("base".utf8),
    "outside/base.txt": Data("outside".utf8),
  ])
  let (workspace, _, root) = try makeStatusWorkspace(scratch: scratch, api: api)
  try writeFile(Data("replacement".utf8), at: root.appendingPathComponent("target"))

  let limited = try await workspace.status(only: ["target"])
  #expect(limited.changes.map(\.path) == ["target", "target/base.txt"])
  #expect(await api.requestedFileSnapshots() == ["target"])
  #expect(await api.requestedTrees().isEmpty)
}

@Test
func testFullStatusScansTheBaseFromOneSnapshot() async throws {
  let scratch = FileManager.default.temporaryDirectory
    .appendingPathComponent("cairn-test-\(UUID().uuidString)", isDirectory: true)
  defer { try? FileManager.default.removeItem(at: scratch) }
  var files: [String: Data] = [:]
  for index in 0..<24 {
    files["deep/branch-\(index % 4)/file-\(index).txt"] = Data("contents \(index)".utf8)
  }
  let api = StatusWorkspaceApi(files: files)
  let (workspace, _, root) = try makeStatusWorkspace(scratch: scratch, api: api)
  for (path, bytes) in files {
    try writeFile(bytes, at: root.appendingPathComponent(path))
  }

  #expect(try await workspace.status().changes.isEmpty)
  #expect(await api.requestedFileSnapshots() == [""])
  #expect(await api.requestedTrees().isEmpty, "a full scan must not list every folder one at a time")
}

@Test
func testParallelAddedTreeScanFindsEveryNestedAddition() async throws {
  let scratch = FileManager.default.temporaryDirectory
    .appendingPathComponent("cairn-test-\(UUID().uuidString)", isDirectory: true)
  defer { try? FileManager.default.removeItem(at: scratch) }
  let api = StatusWorkspaceApi(files: [:])
  let (workspace, _, root) = try makeStatusWorkspace(scratch: scratch, api: api)
  var expected: [String: String] = [:]
  for branch in 0..<6 {
    for depth in 0..<5 {
      for file in 0..<3 {
        let components = (0...depth).map { "d\($0)" }.joined(separator: "/")
        let path = "tree-\(branch)/\(components)/file-\(file).txt"
        let bytes = Data("branch \(branch) depth \(depth) file \(file)".utf8)
        try writeFile(bytes, at: root.appendingPathComponent(path))
        expected[path] = blobId(of: bytes)
      }
    }
  }

  let status = try await workspace.status()
  #expect(status.changes.count == expected.count)
  for change in status.changes {
    guard case .added(let path, let blob) = change else {
      Issue.record("unexpected change \(change)")
      continue
    }
    #expect(expected[path] == blob)
  }
}

@Test
func testSymlinkedDirectoryIsNeverScannedThrough() async throws {
  let scratch = FileManager.default.temporaryDirectory
    .appendingPathComponent("cairn-test-\(UUID().uuidString)", isDirectory: true)
  defer { try? FileManager.default.removeItem(at: scratch) }
  // The projection has filled these base directories. They are on the
  // persisted scan queue before the link replaces one of them.
  let api = StatusWorkspaceApi(files: [
    "skills/tool/file.txt": Data("original".utf8),
    "skills/tool/agents/openai.yaml": Data("agents".utf8),
  ])
  let (workspace, _, root) = try makeStatusWorkspace(scratch: scratch, api: api)
  try writeFile(Data("original".utf8), at: root.appendingPathComponent("skills/tool/file.txt"))
  try writeFile(Data("agents".utf8), at: root.appendingPathComponent("skills/tool/agents/openai.yaml"))
  for path in ["skills", "skills/tool", "skills/tool/agents"] {
    await workspace.markPopulated(path)
  }
  #expect(try await workspace.status().changes.isEmpty)

  // Replace the directory with a symlink to an unrelated real directory.
  // A scan that follows the link re-creates the target's tree as phantom
  // nested additions under the link's path.
  try writeFile(Data("target".utf8), at: root.appendingPathComponent("real/target.txt"))
  try FileManager.default.removeItem(at: root.appendingPathComponent("skills/tool"))
  try FileManager.default.createSymbolicLink(
    atPath: root.appendingPathComponent("skills/tool").path(percentEncoded: false),
    withDestinationPath: root.appendingPathComponent("real").path(percentEncoded: false))

  let changes = try await workspace.status().changes
  #expect(
    !changes.contains { change in
      guard change.path.hasPrefix("skills/tool/") else { return false }
      if case .deleted = change { return false }
      return true
    },
    "nothing may be added or modified under a symlinked directory: \(changes)")
  #expect(
    changes.contains { change in
      if case .added(let path, _) = change { return path == "skills/tool" }
      return false
    },
    "the link itself is the one addition at its path: \(changes)")
  #expect(
    !(await workspace.state().populated.contains("skills/tool")),
    "a path that is no longer a directory must leave the scan queue")
  #expect(
    !(await workspace.state().populated.contains("skills/tool/agents")),
    "a path under a symlink must leave the scan queue even though it still resolves through the link")
}

@Test
func testRealBaseFoldersAreScannedWithoutMarkingThemProjectionFilled() async throws {
  let scratch = FileManager.default.temporaryDirectory
    .appendingPathComponent("cairn-test-\(UUID().uuidString)", isDirectory: true)
  defer { try? FileManager.default.removeItem(at: scratch) }
  let api = StatusWorkspaceApi(files: ["dir/child/file.txt": Data("before".utf8)])
  let (workspace, _, root) = try makeStatusWorkspace(scratch: scratch, api: api)
  try writeFile(Data("after".utf8), at: root.appendingPathComponent("dir/child/file.txt"))

  let status = try await workspace.status()
  #expect(status.changes == [.modified(path: "dir/child/file.txt", blob: blobId(of: Data("after".utf8)))])
  #expect(!(await workspace.state().populated.contains("dir")))
  #expect(!(await workspace.state().populated.contains("dir/child")))
}

@Test
func testParallelHashingKeepsEveryAdditionExact() async throws {
  let scratch = FileManager.default.temporaryDirectory
    .appendingPathComponent("cairn-test-\(UUID().uuidString)", isDirectory: true)
  defer { try? FileManager.default.removeItem(at: scratch) }
  let api = StatusWorkspaceApi(files: [:])
  let (workspace, _, root) = try makeStatusWorkspace(scratch: scratch, api: api)
  var expected: [String: String] = [:]
  for index in 0..<32 {
    let bytes = Data((0..<1024).map { UInt8((index + $0) % 251) })
    let path = "file-\(index).bin"
    try writeFile(bytes, at: root.appendingPathComponent(path))
    expected[path] = blobId(of: bytes)
  }

  let status = try await workspace.status()
  #expect(status.changes.count == expected.count)
  for change in status.changes {
    guard case .added(let path, let blob) = change else {
      Issue.record("expected an addition, got \(change)")
      continue
    }
    #expect(blob == expected[path])
  }
}





#if os(macOS)
@Test
func testWatchedWorkspaceThroughSymlinkSeesPhysicalWrites() async throws {
  let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  let real = scratch.appendingPathComponent("real")
  let alias = scratch.appendingPathComponent("alias")
  try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: scratch) }
  try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: real)
  let watch = try #require(WorkspaceDirectoryWatch(rootPath: alias.path(percentEncoded: false)))
  try await watch.install()
  for index in 0..<12 {
    let name = "edit-\(index)"
    try Data("changed".utf8).write(to: real.appendingPathComponent(name))
    let events = await watch.drain()
    try #require(!events.failed)
    #expect(events.paths.contains(name) || events.scanEverything || events.overflowed)
    await watch.clearScanned(scanGeneration: events.generation)
  }
}
#endif

@Test
func testWatchedStatusDetectsExternalWriteCreateAndDelete() async throws {
  let scratch = FileManager.default.temporaryDirectory
    .appendingPathComponent("cairn-test-\(UUID().uuidString)", isDirectory: true)
  defer { try? FileManager.default.removeItem(at: scratch) }
  let before = Data("before".utf8)
  let after = Data("after".utf8)
  let api = StatusWorkspaceApi(files: ["dir/file.txt": before])
  let (workspace, _, root) = try makeStatusWorkspace(scratch: scratch, api: api)
  let file = root.appendingPathComponent("dir/file.txt")
  try writeFile(before, at: file)

  #expect(try await workspace.status().changes.isEmpty)
  try writeFile(after, at: file)
  #expect(
    try await workspace.status().changes
      == [.modified(path: "dir/file.txt", blob: blobId(of: after))],
    "an external write inside coverage must invalidate the cached scan")
  #expect(
    try await workspace.status().changes
      == [.modified(path: "dir/file.txt", blob: blobId(of: after))],
    "the dirty scan's result must itself remain cached while unchanged")

  let added = root.appendingPathComponent("dir/new/child.txt")
  let addedBytes = Data("added".utf8)
  try writeFile(addedBytes, at: added)
  #expect(
    Set(try await workspace.status().changes.map(\.path))
      == ["dir/file.txt", "dir/new/child.txt"],
    "mkdir plus a file write must be detected even though the directory watch did not exist when the file was written")

  try FileManager.default.removeItem(at: root.appendingPathComponent("dir/new"))
  #expect(
    try await workspace.status().changes
      == [.modified(path: "dir/file.txt", blob: blobId(of: after))],
    "removing a dirty added tree must remove its cached additions")

  try FileManager.default.removeItem(at: file)
  #expect(
    try await workspace.status().changes == [.deleted(path: "dir/file.txt")],
    "an external unlink must be detected")
}

@Test
func testWatchedStatusDetectsDirectoryRename() async throws {
  let scratch = FileManager.default.temporaryDirectory
    .appendingPathComponent("cairn-test-\(UUID().uuidString)", isDirectory: true)
  defer { try? FileManager.default.removeItem(at: scratch) }
  let api = StatusWorkspaceApi(files: [:])
  let (workspace, _, root) = try makeStatusWorkspace(scratch: scratch, api: api)
  let bytes = Data("payload".utf8)
  try writeFile(bytes, at: root.appendingPathComponent("before/child.txt"))
  #expect(
    try await workspace.status().changes
      == [.added(path: "before/child.txt", blob: blobId(of: bytes))])

  try FileManager.default.moveItem(
    at: root.appendingPathComponent("before"),
    to: root.appendingPathComponent("after"))
  #expect(
    try await workspace.status().changes
      == [.added(path: "after/child.txt", blob: blobId(of: bytes))],
    "a watched directory rename must rekey the watch and the cached scan")

  let later = Data("later".utf8)
  try writeFile(later, at: root.appendingPathComponent("after/child.txt"))
  #expect(
    try await workspace.status().changes
      == [.added(path: "after/child.txt", blob: blobId(of: later))],
    "events after the rename must report the new path, not the old watch path")
}

@Test
func testWatchedPathspecDetectsMovesIntoAndOutOfCoverage() async throws {
  let scratch = FileManager.default.temporaryDirectory
    .appendingPathComponent("cairn-test-\(UUID().uuidString)", isDirectory: true)
  defer { try? FileManager.default.removeItem(at: scratch) }
  let api = StatusWorkspaceApi(files: [:])
  let (workspace, _, root) = try makeStatusWorkspace(scratch: scratch, api: api)
  let baseBytes = Data("base".utf8)
  let movedBytes = Data("moved".utf8)
  try writeFile(baseBytes, at: root.appendingPathComponent("covered/base.txt"))
  try writeFile(movedBytes, at: root.appendingPathComponent("outside/child.txt"))
  #expect(
    Set(try await workspace.status(only: ["covered"]).changes.map(\.path)) == ["covered/base.txt"])

  try FileManager.default.moveItem(
    at: root.appendingPathComponent("outside"),
    to: root.appendingPathComponent("covered/imported"))
  #expect(
    Set(try await workspace.status(only: ["covered"]).changes.map(\.path))
      == ["covered/base.txt", "covered/imported/child.txt"],
    "a directory moved into scanned coverage must be found without a full rescan")

  let later = Data("later".utf8)
  try writeFile(later, at: root.appendingPathComponent("covered/imported/child.txt"))
  #expect(
    try await workspace.status(only: ["covered"]).changes
      == [
        .added(path: "covered/base.txt", blob: blobId(of: baseBytes)),
        .added(path: "covered/imported/child.txt", blob: blobId(of: later)),
      ],
    "the moved directory's watch must report later writes at its new path")

  try FileManager.default.moveItem(
    at: root.appendingPathComponent("covered/imported"),
    to: root.appendingPathComponent("escaped"))
  #expect(
    Set(try await workspace.status(only: ["covered"]).changes.map(\.path)) == ["covered/base.txt"],
    "a directory moved out of scanned coverage must disappear from that scoped answer")
  #expect(
    Set(try await workspace.status().changes.map(\.path))
      == ["covered/base.txt", "escaped/child.txt"],
    "the moved-out directory remains visible to a later full scan")
}

@Test
func testIgnoreFileEditForcesAFullRescan() async throws {
  let scratch = FileManager.default.temporaryDirectory
    .appendingPathComponent("cairn-test-\(UUID().uuidString)", isDirectory: true)
  defer { try? FileManager.default.removeItem(at: scratch) }
  let api = StatusWorkspaceApi(files: [:])
  let (workspace, _, root) = try makeStatusWorkspace(scratch: scratch, api: api)
  let object = root.appendingPathComponent("object.o")
  try writeFile(Data("object".utf8), at: object)
  #expect(try await workspace.status().changes.map(\.path) == ["object.o"])

  try writeFile(Data("*.o\n".utf8), at: root.appendingPathComponent(".gitignore"))
  let paths = try await workspace.status().changes.map(\.path)
  #expect(!paths.contains("object.o"), "a new ignore rule must hide previously scanned additions")
  #expect(paths.contains(".gitignore"))
}

/// A named pipe (or a socket's name) is never a change: status neither
/// lists it nor opens it to hash it, which would wait for a writer forever.
@Test
func testNamedPipesNeverShowAsChanges() async throws {
  let scratch = FileManager.default.temporaryDirectory
    .appendingPathComponent("cairn-test-\(UUID().uuidString)", isDirectory: true)
  defer {
    do {
      try FileManager.default.removeItem(at: scratch)
    } catch {
      Issue.record("remove scratch: \(error)")
    }
  }
  let api = StatusWorkspaceApi(files: [:])
  let (workspace, _, root) = try makeStatusWorkspace(scratch: scratch, api: api)
  try writeFile(Data("let x = 1\n".utf8), at: root.appendingPathComponent("Sources/x.swift"))
  #expect(mkfifo(root.appendingPathComponent("top.pipe").path(percentEncoded: false), 0o600) == 0)
  #expect(mkfifo(root.appendingPathComponent("Sources/build.pipe").path(percentEncoded: false), 0o600) == 0)
  #expect(try await workspace.status().changes.map(\.path) == ["Sources/x.swift"])
}

/// Build folders a workspace grows (`.build`, `.swiftpm`, `DerivedData`)
/// are never walked by status: a pipe inside one would hang a walk that
/// went in, and their files never show.
@Test
func testBuildFoldersAreNeverWalkedByStatus() async throws {
  let scratch = FileManager.default.temporaryDirectory
    .appendingPathComponent("cairn-test-\(UUID().uuidString)", isDirectory: true)
  defer {
    do {
      try FileManager.default.removeItem(at: scratch)
    } catch {
      Issue.record("remove scratch: \(error)")
    }
  }
  let api = StatusWorkspaceApi(files: [:])
  let (workspace, _, root) = try makeStatusWorkspace(scratch: scratch, api: api)
  try writeFile(Data("// package\n".utf8), at: root.appendingPathComponent("Probe/Package.swift"))
  for folder in ["Probe/.build/debug", "Probe/.swiftpm/xcode", "Probe/DerivedData/Build"] {
    try writeFile(Data("product".utf8), at: root.appendingPathComponent("\(folder)/product.o"))
    #expect(mkfifo(root.appendingPathComponent("\(folder)/lock.pipe").path(percentEncoded: false), 0o600) == 0)
  }
  #expect(try await workspace.status().changes.map(\.path) == ["Probe/Package.swift"])
}

#if os(Linux)
  @Test
  func testInotifyQueueOverflowIsReportedForFullScanFallback() async throws {
    let scratch = FileManager.default.temporaryDirectory
      .appendingPathComponent("cairn-test-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: scratch) }
    let root = scratch.appendingPathComponent("root", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    var files: [URL] = []
    for index in 0..<32 {
      let file = root.appendingPathComponent("file-\(index).txt")
      try writeFile(Data("x".utf8), at: file)
      files.append(file)
    }
    let watch = try #require(
      WorkspaceDirectoryWatch(rootPath: root.path(percentEncoded: false)))
    try await watch.install()

    let limitText = try String(contentsOfFile: "/proc/sys/fs/inotify/max_queued_events", encoding: .utf8)
    let limit = try #require(Int(limitText.trimmingCharacters(in: .whitespacesAndNewlines)))
    // One chmod is one IN_ATTRIB event. Alternating the mode ensures the
    // kernel cannot coalesce repeated writes to the same small file set.
    for index in 0..<(limit + 128) {
      let file = files[index % files.count]
      #expect(chmod(file.path(percentEncoded: false), index % 2 == 0 ? 0o644 : 0o600) == 0)
    }
    let invalidation = await watch.drain()
    #expect(invalidation.overflowed, "an overfull kernel queue must force the scanner's full-walk fallback")
    #expect(!invalidation.failed)
  }
#endif
