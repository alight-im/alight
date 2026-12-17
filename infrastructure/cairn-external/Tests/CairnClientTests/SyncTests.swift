import Foundation
import Testing

@testable import CairnExternalFramework

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#endif

// MARK: - a server with history

/// One file or link of a snapshot.
struct FakeFile: Sendable {
  var bytes: Data
  var link = false
  var executable = false
}

/// A `WorkspaceApi` holding a whole history: one snapshot per sequence. It
/// answers the routes a sync, a push and a status use.
actor HistoryApi: WorkspaceApi {
  var snapshots: [UInt64: [String: FakeFile]]
  var pushedOps: [JSONValue] = []
  /// The body of the last request opened.
  var pushedBody: JSONValue?
  /// What `main` answers; nil means the latest sequence.
  var reportedMain: UInt64?
  private(set) var treeReads: [UInt64] = []
  private(set) var offeredUploads: [String] = []

  let directoryIDs: [UInt64: [String: String]]

  init(_ snapshots: [UInt64: [String: FakeFile]], directoryIDs: [UInt64: [String: String]] = [:]) {
    self.snapshots = snapshots
    self.directoryIDs = directoryIDs
  }

  var latest: UInt64 { snapshots.keys.max() ?? 0 }

  func setReportedMain(_ value: UInt64?) { reportedMain = value }

  private func query(_ path: String, _ name: String) -> String? {
    guard let components = URLComponents(string: "http://x\(path)") else { return nil }
    return components.queryItems?.first(where: { $0.name == name })?.value
  }

  private func blobs() -> [String: Data] {
    var all: [String: Data] = [:]
    for snapshot in snapshots.values {
      for file in snapshot.values { all[blobId(of: file.bytes)] = file.bytes }
    }
    return all
  }

  private func changes(from: UInt64, to: UInt64) -> [JSONValue] {
    let before = snapshots[from] ?? [:]
    let after = snapshots[to] ?? [:]
    return Set(before.keys).union(after.keys).sorted().compactMap { path in
      let old = before[path]
      let new = after[path]
      if old?.bytes == new?.bytes && old?.link == new?.link { return nil }
      var fields: [String: JSONValue] = [
        "path": .string(path),
        "before": old.map { .string(blobId(of: $0.bytes)) } ?? .null,
        "after": new.map { .string(blobId(of: $0.bytes)) } ?? .null,
        "executable": .bool(new?.executable ?? false),
        "size": new.map { .number(Double($0.bytes.count)) } ?? .null,
      ]
      if new?.link == true { fields["link"] = .bool(true) }
      return .object(fields)
    }
  }

  func get(_ path: String) async throws -> JSONValue {
    if path.contains("/files") {
      let at = UInt64(query(path, "at") ?? "") ?? latest
      let root = query(path, "path") ?? ""
      guard let snapshot = snapshots[at] else {
        throw ClientError("sequence \(at) not found", httpStatus: 404)
      }
      let items = snapshot.keys.sorted().filter { root.isEmpty || $0.hasPrefix(root + "/") }
        .map { key -> JSONValue in
          let file = snapshot[key]!
          var fields: [String: JSONValue] = [
            "path": .string(key), "blob": .string(blobId(of: file.bytes)),
            "executable": .bool(file.executable), "size": .number(Double(file.bytes.count)),
          ]
          if file.link { fields["link"] = .bool(true) }
          return .object(fields)
        }
      return .object(["items": .array(items)])
    }
    if path.contains("/changes?") {
      let from = UInt64(query(path, "from") ?? "") ?? 0
      let to = UInt64(query(path, "to") ?? "") ?? latest
      return .object(["items": .array(changes(from: from, to: to))])
    }
    if let range = path.range(of: "/history/") {
      let sequence = UInt64(path[range.upperBound...]) ?? 0
      return .object(["changes": .array(changes(from: sequence - 1, to: sequence))])
    }
    if path.contains("/tree?") {
      let at = UInt64(query(path, "at") ?? "") ?? latest
      treeReads.append(at)
      let folder = query(path, "path") ?? ""
      let snapshot = snapshots[at] ?? [:]
      var names: [String: (kind: String, id: String)] = [:]
      for key in snapshot.keys {
        let rest: Substring
        if folder.isEmpty {
          rest = Substring(key)
        } else if key.hasPrefix(folder + "/") {
          rest = key.dropFirst(folder.count + 1)
        } else {
          continue
        }
        let parts = rest.split(separator: "/", maxSplits: 1)
        let file = snapshot[key]!
        names[String(parts[0])] =
          parts.count > 1
          ? ("dir", directoryIDs[at]?[String(parts[0])] ?? "")
          : (file.link ? "link" : "file", blobId(of: file.bytes))
      }
      if names.isEmpty && !folder.isEmpty {
        throw ClientError("folder not found", httpStatus: 404)
      }
      return .object([
        "entries": .array(
          names.sorted { $0.key < $1.key }.map {
            .object([
              "name": .string($0.key), "kind": .string($0.value.kind),
              "id": .string($0.value.id),
            ])
          })
      ])
    }
    if path.contains("/trees/") {
      // A server without listing by tree id: the workspace lists by path.
      throw ClientError("tree not found", httpStatus: 404)
    }
    return .null
  }

  func post(_ path: String, body: JSONValue) async throws -> JSONValue {
    if path.hasSuffix("/changesets") {
      pushedOps = body["ops"]?.array ?? []
      pushedBody = body
    }
    return .object(["changeset": .object(["id": .number(7)]), "revision": .number(1)])
  }
  func postBytes(_ path: String, _ body: Data) async throws -> JSONValue { .null }
  func bytes(_ path: String) async throws -> Data { Data() }
  func blob(_ id: String) async throws -> Data {
    guard let bytes = blobs()[id] else { throw ClientError("no blob \(id)") }
    return bytes
  }
  func blobsPack(_ ids: [String]) async throws -> [Data]? { nil }
  func uploadMissing(_ files: [(blobId: String, path: URL)]) async throws -> Int {
    offeredUploads.append(contentsOf: files.map(\.blobId))
    return 0
  }
  func main(repo: String) async throws -> UInt64 { reportedMain ?? latest }
  func pushed() -> [JSONValue] { pushedOps }
}

struct SyncFixture {
  var workspace: Workspace
  var root: URL
  var scratch: URL
}

/// A workspace at `base`, every folder on the way to `filled` filled and
/// its files written whole (as `cairn fetch` would leave them).
func makeWorkspace(
  _ api: HistoryApi, base: UInt64, filled: [String: FakeFile], fetched: Set<String> = [],
  home: URL? = nil
) throws -> SyncFixture {
  let scratch = FileManager.default.temporaryDirectory
    .appendingPathComponent("cairn-sync-\(UUID().uuidString)", isDirectory: true)
  let root = scratch.appendingPathComponent("root", isDirectory: true)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  var populated: Set<String> = [""]
  for (path, file) in filled {
    var folder = parent(path)
    while !folder.isEmpty {
      populated.insert(folder)
      folder = parent(folder)
    }
    let full = root.appendingPathComponent(path)
    try FileManager.default.createDirectory(
      at: full.deletingLastPathComponent(), withIntermediateDirectories: true)
    if file.link {
      try writeLink(full, target: file.bytes)
    } else {
      try file.bytes.write(to: full)
    }
  }
  let state = WorkspaceState(
    id: "sync-\(UUID().uuidString.prefix(8))", repo: "repo",
    root: root.path(percentEncoded: false), base: base, populated: populated,
    fetched: fetched)
  let workspace = Workspace(
    api: api,
    cache: BlobCache(directory: scratch.appendingPathComponent("blobs", isDirectory: true)),
    state: state,
    store: LocalStore(home: home ?? scratch.appendingPathComponent("home", isDirectory: true)))
  return SyncFixture(workspace: workspace, root: root, scratch: scratch)
}

func text(_ string: String) -> FakeFile { FakeFile(bytes: Data(string.utf8)) }
func link(_ target: String) -> FakeFile { FakeFile(bytes: Data(target.utf8), link: true) }

func read(_ url: URL) throws -> String {
  String(decoding: try Data(contentsOf: url), as: UTF8.self)
}

// MARK: - move-aware sync

private let toastBase = """
  import SwiftUI

  /// A short message shown at the top of the window.
  @MainActor
  @Observable
  final class ToastCenter {
    /// The message on screen, or `nil`.
    private(set) var message: String?

    /// Shows `text`, replacing any message on screen.
    func show(_ text: String) {
      withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) { message = text }
    }

    /// Hides the message.
    func dismiss() {
      withAnimation(.easeOut(duration: 0.22)) { message = nil }
    }
  }

  """

@Suite("move-aware sync")
struct MoveAwareSyncTests {
  /// Main moves `Support/ToastCenter.swift` into another package (made
  /// public on the way) while the workspace edits it: the edits land in
  /// the new file and no conflict is left.
  @Test(arguments: [false, true])
  func testEditsFollowAFileMovedIntoAnotherPackage(takeTheirs: Bool) async throws {
    let oldPath = "apps/app/Support/ToastCenter.swift"
    let newPath = "packages/ui/Sources/UI/Banners/ToastCenter.swift"
    let moved = toastBase
      .replacingOccurrences(of: "final class", with: "public final class")
      .replacingOccurrences(of: "  func show", with: "  public func show")
    let api = HistoryApi([
      1: [oldPath: text(toastBase), "apps/app/Other.swift": text("let other = 1\n")],
      2: [
        newPath: text(moved), "packages/ui/Package.swift": text("// package\n"),
        "apps/app/Other.swift": text("let other = 1\n"),
      ],
      3: [
        newPath: text(moved), "packages/ui/Package.swift": text("// package\n"),
        "apps/app/Other.swift": text("let other = 2\n"),
      ],
    ])
    let edited = toastBase.replacingOccurrences(
      of: ".easeOut(duration: 0.22)", with: ".snappy(duration: 0.2)")
    let fixture = try makeWorkspace(
      api, base: 1, filled: [oldPath: text(edited), "apps/app/Other.swift": text("let other = 1\n")])
    defer { try? FileManager.default.removeItem(at: fixture.scratch) }

    let result = try await fixture.workspace.sync(takeTheirs: takeTheirs)
    if takeTheirs { #expect(await api.offeredUploads.isEmpty) }
    #expect((result["conflicts"]?.array ?? []).isEmpty)
    #expect(result["moved"]?.array?.first?["to"]?.array?.first?.string == newPath)
    let carried = try read(fixture.root.appendingPathComponent(newPath))
    #expect(carried.contains("public final class ToastCenter"))
    #expect(carried.contains("public func show"))
    #expect(carried.contains(".snappy(duration: 0.2)"))
    #expect(!FileManager.default.fileExists(
      atPath: fixture.root.appendingPathComponent(oldPath).path(percentEncoded: false)))
    let status = try await fixture.workspace.status()
    #expect(status.conflicts.isEmpty)
    #expect(status.changes.map(\.path) == [newPath])
  }

  /// The package was created by one change and the old file deleted by the
  /// next, as #330 and #331 did: the destination is not in the deleting
  /// change, but in the one before it.
  @Test func testEditsFollowAMoveSplitAcrossTwoChanges() async throws {
    let oldPath = "apps/app/Support/ToastCenter.swift"
    let newPath = "packages/ui/Banners/ToastCenter.swift"
    let moved = toastBase.replacingOccurrences(of: "final class", with: "public final class")
    let api = HistoryApi([
      1: [oldPath: text(toastBase), "apps/app/Root.swift": text("import SwiftUI\n")],
      2: [oldPath: text(toastBase), newPath: text(moved), "apps/app/Root.swift": text("import SwiftUI\n")],
      3: [newPath: text(moved), "apps/app/Root.swift": text("import SwiftUI\nimport UI\n")],
    ])
    let edited = toastBase.replacingOccurrences(
      of: ".easeOut(duration: 0.22)", with: ".snappy(duration: 0.2)")
    let fixture = try makeWorkspace(api, base: 1, filled: [oldPath: text(edited)])
    defer { try? FileManager.default.removeItem(at: fixture.scratch) }

    let result = try await fixture.workspace.sync()
    #expect((result["conflicts"]?.array ?? []).isEmpty)
    let carried = try read(fixture.root.appendingPathComponent(newPath))
    #expect(carried.contains("public final class ToastCenter"))
    #expect(carried.contains(".snappy(duration: 0.2)"))
  }

  /// When both sides changed the same lines, the conflict stays but names
  /// where the content went.
  @Test func testOverlappingEditsPointAtTheNewLocation() async throws {
    let oldPath = "apps/app/Support/ToastCenter.swift"
    let newPath = "packages/ui/Banners/ToastCenter.swift"
    let moved = toastBase.replacingOccurrences(
      of: ".easeOut(duration: 0.22)", with: ".smooth")
    let api = HistoryApi([1: [oldPath: text(toastBase)], 2: [newPath: text(moved)]])
    let edited = toastBase.replacingOccurrences(
      of: ".easeOut(duration: 0.22)", with: ".snappy(duration: 0.2)")
    let fixture = try makeWorkspace(api, base: 1, filled: [oldPath: text(edited)])
    defer { try? FileManager.default.removeItem(at: fixture.scratch) }

    let result = try await fixture.workspace.sync()
    let conflict = try #require(result["conflicts"]?.array?.first)
    #expect(conflict["path"]?.string == oldPath)
    #expect(conflict["kind"]?.string == "deleted_by_them")
    #expect(conflict["movedTo"]?.array?.first?.string == newPath)
    let status = try await fixture.workspace.status()
    #expect(StatusText.render(status).contains("moved to \(newPath)"))
    // The working file keeps ours.
    #expect(try read(fixture.root.appendingPathComponent(oldPath)) == edited)
  }

  /// The workspace renamed a file that main went on editing: main's edit
  /// follows into the renamed file.
  @Test func testMainEditsFollowAFileTheWorkspaceRenamed() async throws {
    let oldPath = "Sources/Toast.swift"
    let newPath = "Sources/Banners/ToastCenter.swift"
    let mainVersion = toastBase.replacingOccurrences(
      of: "/// Hides the message.", with: "/// Hides the message at once.")
    let api = HistoryApi([1: [oldPath: text(toastBase)], 2: [oldPath: text(mainVersion)]])
    let fixture = try makeWorkspace(api, base: 1, filled: [newPath: text(toastBase)])
    defer { try? FileManager.default.removeItem(at: fixture.scratch) }

    let result = try await fixture.workspace.sync()
    #expect((result["conflicts"]?.array ?? []).isEmpty)
    #expect(try read(fixture.root.appendingPathComponent(newPath)).contains("at once."))
    #expect(!FileManager.default.fileExists(
      atPath: fixture.root.appendingPathComponent(oldPath).path(percentEncoded: false)))
  }
}

// MARK: - sparse sync hydration

@Suite("sync downloads into fetched folders")
struct SyncHydrationTests {
  @Test func syncAdvancesUnopenedTreesWithoutCreatingPhantomChanges() async throws {
    let before = String(repeating: "a", count: 64)
    let after = String(repeating: "b", count: 64)
    let api = HistoryApi([
      1: ["src/sub/file": text("old"), "gone/file": text("old")],
      2: ["src/sub/file": text("new"), "src/added": text("new")],
    ], directoryIDs: [1: ["src": before, "gone": before], 2: ["src": after]])
    let fixture = try makeWorkspace(api, base: 1, filled: [:])
    defer { try? FileManager.default.removeItem(at: fixture.scratch) }
    let source = fixture.root.appendingPathComponent("src")
    let gone = fixture.root.appendingPathComponent("gone")
    for folder in [source, gone] {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
      try setXattr(folder, BackingAttributes.unfilled, Data(before.utf8))
    }
    _ = try await fixture.workspace.sync()
    #expect(try await fixture.workspace.status().changes.isEmpty)
    #expect(getXattr(source, BackingAttributes.unfilled) == Data(after.utf8))
    #expect(try FileManager.default.contentsOfDirectory(atPath: source.path).isEmpty)
    #expect(!FileManager.default.fileExists(atPath: gone.path))
  }

  @Test func interruptedTreeAdvanceRestoresThePreviousMarker() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = LocalStore(home: root.appendingPathComponent("home"))
    let state = WorkspaceState(id: "test", repo: "repo", root: root.path, base: 1)
    let child = root.appendingPathComponent("child")
    try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
    try setXattr(child, BackingAttributes.unfilled, Data("previous".utf8))
    var journal = try SyncJournal(state: state, store: store)
    try journal.advanceTree("child", from: "previous", to: "changed")
    try SyncJournal.recover(state: state, store: store)
    #expect(getXattr(child, BackingAttributes.unfilled) == Data("previous".utf8))
  }

  @Test func abortReturnsAnUnopenedDirectoryToItsOriginalTree() async throws {
    let before = String(repeating: "a", count: 64)
    let after = String(repeating: "b", count: 64)
    let api = HistoryApi([
      1: ["src/file": text("old"), "edited": text("base\n")],
      2: ["src/file": text("new"), "edited": text("main\n")],
    ], directoryIDs: [1: ["src": before], 2: ["src": after]])
    let fixture = try makeWorkspace(api, base: 1, filled: ["edited": text("mine\n")])
    defer { try? FileManager.default.removeItem(at: fixture.scratch) }
    let source = fixture.root.appendingPathComponent("src")
    try FileManager.default.createDirectory(at: source, withIntermediateDirectories: false)
    try setXattr(source, BackingAttributes.unfilled, Data(before.utf8))
    _ = try await fixture.workspace.sync()
    _ = try await fixture.workspace.abortSync()
    #expect(getXattr(source, BackingAttributes.unfilled) == Data(before.utf8))
    #expect(try FileManager.default.contentsOfDirectory(atPath: source.path).isEmpty)
    #expect(try await fixture.workspace.status().changes.map(\.path) == ["edited"])
  }

  @Test func testNewAndChangedFilesInFetchedFoldersAreDownloaded() async throws {
    let api = HistoryApi([
      1: ["lib/a.swift": text("a1\n"), "other/x.swift": text("x\n")],
      2: [
        "lib/a.swift": text("a2\n"), "lib/b.swift": text("b2\n"),
        "lib/deep/c.swift": text("c2\n"), "other/x.swift": text("x\n"),
        "other/y.swift": text("y\n"),
      ],
    ])
    let fixture = try makeWorkspace(
      api, base: 1, filled: ["lib/a.swift": text("a1\n")], fetched: ["lib"])
    defer { try? FileManager.default.removeItem(at: fixture.scratch) }

    let result = try await fixture.workspace.sync()
    let hydrate = Set((result["hydrate"]?.array ?? []).compactMap(\.string))
    #expect(hydrate == ["lib/a.swift", "lib/b.swift", "lib/deep/c.swift"])
    // What the daemon does with the list: the files' contents on disk.
    let backing = Backing(workspace: fixture.workspace, files: fixture.root)
    for path in hydrate {
      try await fixture.workspace.ensureDirectory(parent(path))
      try await backing.hydrate(path)
    }
    #expect(try read(fixture.root.appendingPathComponent("lib/a.swift")) == "a2\n")
    #expect(try read(fixture.root.appendingPathComponent("lib/b.swift")) == "b2\n")
    #expect(try read(fixture.root.appendingPathComponent("lib/deep/c.swift")) == "c2\n")
    #expect(!hydrate.contains("other/y.swift"))
  }

  @Test func testFoldersDownloadedBeforeFetchWasRecordedCountToo() async throws {
    let api = HistoryApi([
      1: ["lib/a.swift": text("a1\n")],
      2: ["lib/a.swift": text("a1\n"), "lib/b.swift": text("b2\n")],
    ])
    // No `fetched` record: the folder's files are simply all downloaded.
    let fixture = try makeWorkspace(api, base: 1, filled: ["lib/a.swift": text("a1\n")])
    defer { try? FileManager.default.removeItem(at: fixture.scratch) }
    let result = try await fixture.workspace.sync()
    #expect((result["hydrate"]?.array ?? []).compactMap(\.string) == ["lib/b.swift"])
  }
}

// MARK: - status against main

@Suite("status and main")
struct StatusMainTests {
  /// Right after landing, a stale main (one below the base) must never be
  /// shown as "main is behind: sync".
  @Test func testStaleMainBelowBaseIsAskedAgain() async throws {
    let api = HistoryApi([1: ["a": text("a\n")], 2: ["a": text("b\n")]])
    let fixture = try makeWorkspace(api, base: 1, filled: ["a": text("a\n")])
    defer { try? FileManager.default.removeItem(at: fixture.scratch) }
    await api.setReportedMain(1)
    _ = try await fixture.workspace.status()  // caches main = 1
    await api.setReportedMain(nil)
    _ = try await fixture.workspace.sync()  // base moves to 2
    let status = try await fixture.workspace.status()
    #expect(status.base == 2)
    #expect(status.main == 2)
    #expect(!StatusText.render(status).contains("cairn sync"))
  }

  @Test func testMainBehindBaseIsReportedPlainly() {
    var status = Status(
      repo: "r", root: "/r", prefix: "", base: 525, main: 488, changeset: nil, parent: nil,
      task: nil, populated: 1, full: false, downloading: 0, changes: [], ignored: [],
      conflicts: [], mergingFrom: nil)
    #expect(StatusText.render(status).contains("behind this workspace's base"))
    status.main = 530
    #expect(StatusText.render(status).contains("(main is 530: `cairn sync`)"))
  }
}

// MARK: - drift

@Suite("drift")
struct DriftTests {
  @Test func testCleanSyncHappensInTheBackground() async throws {
    let api = HistoryApi([
      1: ["a.txt": text("1\n2\n3\n"), "b.txt": text("b\n")],
      2: ["a.txt": text("1\n2\nTHREE\n"), "b.txt": text("b\n")],
    ])
    let fixture = try makeWorkspace(
      api, base: 1, filled: ["a.txt": text("ONE\n2\n3\n"), "b.txt": text("b\n")])
    defer { try? FileManager.default.removeItem(at: fixture.scratch) }
    let note = await fixture.workspace.keepCurrent()
    #expect(note?.contains("in the background") == true)
    #expect(await fixture.workspace.state().base == 2)
    #expect(try read(fixture.root.appendingPathComponent("a.txt")) == "ONE\n2\nTHREE\n")
  }

  @Test func testWouldBeConflictsAreRecordedNotMade() async throws {
    let api = HistoryApi([1: ["a.txt": text("1\n")], 2: ["a.txt": text("main\n")]])
    let fixture = try makeWorkspace(api, base: 1, filled: ["a.txt": text("ours\n")])
    defer { try? FileManager.default.removeItem(at: fixture.scratch) }
    _ = await fixture.workspace.keepCurrent()
    let state = await fixture.workspace.state()
    #expect(state.base == 1)
    #expect(state.merge == nil)
    #expect(state.drift?.wouldConflict == ["a.txt"])
    let status = try await fixture.workspace.status()
    #expect(status.warnings.contains { $0.contains("would conflict in a.txt") })
    #expect(try read(fixture.root.appendingPathComponent("a.txt")) == "ours\n")
  }

  /// The conflict check carried between upkeeps stays out of the workspace
  /// record, which every daemon start decodes, and still carries: a second
  /// upkeep reaches the same answer from it.
  @Test func theCarriedConflictCheckStaysOutOfTheRecord() async throws {
    let api = HistoryApi([1: ["a.txt": text("1\n")], 2: ["a.txt": text("main\n")]])
    let fixture = try makeWorkspace(api, base: 1, filled: ["a.txt": text("ours\n")])
    defer { try? FileManager.default.removeItem(at: fixture.scratch) }
    let store = LocalStore(home: fixture.scratch.appendingPathComponent("home", isDirectory: true))
    _ = await fixture.workspace.keepCurrent()
    let id = await fixture.workspace.state().id

    let record = try #require(store.loadWorkspace(id: id))
    #expect(record.drift?.wouldConflict == ["a.txt"])
    #expect(record.drift?.check == nil)
    let carried = try #require(store.load(DriftCheck.self, from: store.driftCheckFile(id: id)))
    #expect(carried.conflicting == ["a.txt"])

    _ = await fixture.workspace.keepCurrent()
    #expect(await fixture.workspace.state().drift?.wouldConflict == ["a.txt"])
  }

  @Test func testOldUnlandedChangesAndFarBehindWarn() {
    var state = WorkspaceState(id: "w", repo: "r", root: "/r", base: 10)
    state.drift = Drift(changesSince: Date(timeIntervalSinceNow: -3 * 24 * 3600))
    let warnings = driftWarnings(state: state, main: 40, hasChanges: true, now: Date())
    #expect(warnings.contains { $0.contains("30 sequences behind main") })
    #expect(warnings.contains { $0.contains("waiting 3 days") })
    #expect(driftWarnings(state: state, main: 12, hasChanges: false, now: Date()).isEmpty)
  }
}

// MARK: - symbolic links

@Suite("symbolic links in workspaces")
struct WorkspaceLinkTests {
  @Test func testSyncMakesRealLinksAndStatusSeesNoChange() async throws {
    let api = HistoryApi([
      1: ["skills/s/SKILL.md": text("# skill\n")],
      2: [
        "skills/s/SKILL.md": text("# skill\n"),
        ".claude/skills/s": link("../../skills/s"),
      ],
    ])
    let fixture = try makeWorkspace(
      api, base: 1, filled: ["skills/s/SKILL.md": text("# skill\n")], fetched: [".claude"])
    defer { try? FileManager.default.removeItem(at: fixture.scratch) }
    try FileManager.default.createDirectory(
      at: fixture.root.appendingPathComponent(".claude"), withIntermediateDirectories: true)
    try await fixture.workspace.markPopulated(".claude")
    let result = try await fixture.workspace.sync()
    // Nothing to download for a link: the sync makes it.
    let hydrated = (result["hydrate"]?.array ?? []).compactMap(\.string)
    #expect(!hydrated.contains(".claude/skills/s"))
    try await fixture.workspace.ensureDirectory(".claude/skills")
    let fetchable = try await fixture.workspace.filePaths(only: [".claude"])
    #expect(fetchable.isEmpty)
    let linkPath = fixture.root.appendingPathComponent(".claude/skills/s").path(percentEncoded: false)
    #expect(try FileManager.default.destinationOfSymbolicLink(atPath: linkPath) == "../../skills/s")
    // Followed, the link reaches the skill.
    #expect(try read(fixture.root.appendingPathComponent(".claude/skills/s/SKILL.md")) == "# skill\n")
    let status = try await fixture.workspace.status()
    #expect(status.changes.isEmpty)
  }

  @Test func testPushSendsALinkOpWithTheTargetVerbatim() async throws {
    let api = HistoryApi([1: ["a.txt": text("a\n")]])
    let fixture = try makeWorkspace(api, base: 1, filled: ["a.txt": text("a\n")])
    defer { try? FileManager.default.removeItem(at: fixture.scratch) }
    try writeLink(fixture.root.appendingPathComponent("to-a"), target: Data("a.txt".utf8))
    try writeLink(fixture.root.appendingPathComponent("abs"), target: Data("/etc/hosts".utf8))
    _ = try await fixture.workspace.push(title: "links")
    let ops = await api.pushed()
    let byPath = Dictionary(uniqueKeysWithValues: ops.map { ($0["path"]?.string ?? "", $0) })
    #expect(byPath["to-a"]?["op"]?.string == "link")
    #expect(byPath["to-a"]?["blob"]?.string == blobId(of: Data("a.txt".utf8)))
    #expect(byPath["abs"]?["blob"]?.string == blobId(of: Data("/etc/hosts".utf8)))
  }

  @Test func testAPathspecNamingALinkMeansTheLink() async throws {
    let api = HistoryApi([1: ["skills/s/SKILL.md": text("# s\n")]])
    let fixture = try makeWorkspace(api, base: 1, filled: ["skills/s/SKILL.md": text("# s\n")])
    defer { try? FileManager.default.removeItem(at: fixture.scratch) }
    try FileManager.default.createDirectory(
      at: fixture.root.appendingPathComponent("tool/skills"), withIntermediateDirectories: true)
    try writeLink(
      fixture.root.appendingPathComponent("tool/skills/s"), target: Data("../../skills/s".utf8))
    let root = fixture.root.path(percentEncoded: false)
    #expect(try await fixture.workspace.pathspecs(cwd: root, ["tool/skills/s"]) == ["tool/skills/s"])
    #expect(try await fixture.workspace.pathspecs(cwd: root, ["."]) == [])
    _ = try await fixture.workspace.push(title: "link", only: ["tool/skills/s"])
    let ops = await api.pushed()
    #expect(ops.map { $0["path"]?.string } == ["tool/skills/s"])
    #expect(ops.first?["op"]?.string == "link")
  }

  @Test func testFileTurnedIntoLinkWithTheSameBytesIsAChange() async throws {
    let api = HistoryApi([1: ["x": text("a.txt")]])
    let fixture = try makeWorkspace(api, base: 1, filled: ["x": text("a.txt")])
    defer { try? FileManager.default.removeItem(at: fixture.scratch) }
    try writeLink(fixture.root.appendingPathComponent("x"), target: Data("a.txt".utf8))
    let status = try await fixture.workspace.status()
    #expect(status.changes.map(\.path) == ["x"])
  }

  @Test func testNothingIsWrittenThroughALocalLink() async throws {
    let outside = FileManager.default.temporaryDirectory
      .appendingPathComponent("cairn-outside-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: outside) }
    let api = HistoryApi([
      1: ["dir/a.txt": text("a\n")],
      2: ["dir/a.txt": text("a\n"), "dir/new.txt": text("new\n")],
    ])
    let fixture = try makeWorkspace(api, base: 1, filled: ["dir/a.txt": text("a\n")])
    defer { try? FileManager.default.removeItem(at: fixture.scratch) }
    // Locally the folder became a link to somewhere else.
    try FileManager.default.removeItem(at: fixture.root.appendingPathComponent("dir"))
    try writeLink(
      fixture.root.appendingPathComponent("dir"),
      target: Data(outside.path(percentEncoded: false).utf8))
    _ = try await fixture.workspace.sync()
    #expect(!FileManager.default.fileExists(
      atPath: outside.appendingPathComponent("new.txt").path(percentEncoded: false)))
  }
}

@Suite("diff line endings")
struct DiffLineEndingTests {
  @Test func testCrlfFilesSplitIntoLines() {
    #expect(linesKeepingEnd("a\r\nb\r\nc") == ["a\r\n", "b\r\n", "c"])
  }
}

@Suite("snapshot cache")
struct SnapshotCacheTests {
  /// The on-disk snapshot cache keeps which entries are links; it used to
  /// drop the flag, so every link read back as a changed file.
  @Test func testLinksSurviveTheSnapshotCache() throws {
    let link = SnapshotFile(
      path: ".claude/skills/s", blob: blobId(of: Data("../../s".utf8)), executable: false,
      size: 7, link: true)
    let file = SnapshotFile(
      path: "tool", blob: blobId(of: Data("x".utf8)), executable: true, size: 1)
    let encoded = SnapshotRowCodec.encode(SnapshotDocument(sequence: 9, items: [link, file]))
    let decoded = try #require(SnapshotRowCodec.decode(encoded, expectedSequence: 9))
    #expect(decoded.items == [link, file])
  }
}
