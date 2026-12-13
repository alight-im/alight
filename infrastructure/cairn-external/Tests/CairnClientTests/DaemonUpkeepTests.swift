//! The daemon end to end, driven the way the command line drives it: an
//! unmount frees what Cairn kept, build output goes while every source
//! edit and every ignored folder stays, and an idle workspace with nothing unpushed is pruned and
//! mounts again as it was.

import Foundation
import Testing

@testable import CairnExternalFramework

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#endif

/// A repository at sequence 1 holding exactly `files`: enough for mounting,
/// listing folders, status and reading blobs.
private actor RepositoryApi: WorkspaceApi {
  let items: [SnapshotFile]
  let blobs: [String: Data]

  init(files: [String: Data]) {
    blobs = Dictionary(
      files.values.map { (blobId(of: $0), $0) }, uniquingKeysWith: { first, _ in first })
    items = files.keys.sorted().map { path in
      SnapshotFile(
        path: path, blob: blobId(of: files[path] ?? Data()), executable: false,
        size: UInt64(files[path]?.count ?? 0))
    }
  }

  private func query(_ path: String, _ name: String) -> String? {
    URLComponents(string: "http://repository\(path)")?.queryItems?.first { $0.name == name }?.value
  }

  func get(_ path: String) async throws -> JSONValue {
    if path.contains("/files") {
      let root = query(path, "path") ?? ""
      return .object([
        "items": .array(
          items.filter { root.isEmpty || $0.path.hasPrefix(root + "/") }.map { item in
            .object([
              "path": .string(item.path), "blob": .string(item.blob),
              "executable": .bool(false), "size": .number(Double(item.size ?? 0)),
            ])
          })
      ])
    }
    if path.contains("/tree?") {
      let folder = query(path, "path") ?? ""
      let prefix = folder.isEmpty ? "" : folder + "/"
      var entries: [String: JSONValue] = [:]
      for item in items where item.path.hasPrefix(prefix) {
        let rest = item.path.dropFirst(prefix.count)
        if let slash = rest.firstIndex(of: "/") {
          let name = String(rest[..<slash])
          entries[name] = .object(["name": .string(name), "kind": .string("dir"), "id": .string("")])
        } else {
          entries[String(rest)] = .object([
            "name": .string(String(rest)), "kind": .string("file"), "id": .string(item.blob),
            "executable": .bool(false), "size": .number(Double(item.size ?? 0)),
          ])
        }
      }
      if entries.isEmpty && !folder.isEmpty { throw ClientError("not found: \(folder)") }
      return .object(["entries": .array(entries.keys.sorted().compactMap { entries[$0] })])
    }
    return .null
  }

  func post(_ path: String, body: JSONValue) async throws -> JSONValue { .null }
  func postBytes(_ path: String, _ body: Data) async throws -> JSONValue { .null }
  func bytes(_ path: String) async throws -> Data { Data() }
  func blob(_ id: String) async throws -> Data {
    guard let bytes = blobs[id] else { throw ClientError("no blob \(id)") }
    return bytes
  }
  func blobsPack(_ ids: [String]) async throws -> [Data]? { nil }
  func uploadMissing(_ files: [(blobId: String, path: URL)]) async throws -> Int { 0 }
  func main(repo: String) async throws -> UInt64 { 1 }
}

/// A daemon over a temporary Cairn home, and a folder to mount in.
private final class DaemonFixture {
  let scratch: URL
  let store: LocalStore
  let daemon: Daemon
  let root: URL

  init(
    files: [String: Data] = [
      "README.md": Data("read me\n".utf8),
      "Sources/App.swift": Data("let app = 1\n".utf8),
      // A tracked folder named like build output is source, never output.
      "Vendor/.build/kept.txt": Data("tracked\n".utf8),
    ],
    removeTreeOperation: @escaping @Sendable (URL) -> UInt64 = { removeTree($0) }
  ) throws {
    scratch = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
      .appendingPathComponent("cairn-daemon-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    // Symlinks resolved, as the daemon records roots.
    let resolved = URL(fileURLWithPath: Control.normKeepCase(scratch.path), isDirectory: true)
    store = LocalStore(home: resolved.appendingPathComponent("home", isDirectory: true))
    daemon = Daemon(
      store: store, api: RepositoryApi(files: files), removeTreeOperation: removeTreeOperation)
    root = resolved.appendingPathComponent("work", isDirectory: true)
  }

  deinit {
    do {
      try FileManager.default.removeItem(at: scratch)
    } catch {
      Issue.record("remove \(scratch.path): \(error)")
    }
  }

  func mount() async throws -> String {
    let answer = try await daemon.handle(
      "mount", .object(["repo": .string("repo"), "root": .string(root.path), "path": .string("")]))
    return try #require(answer["id"]?.string)
  }

  func status() async throws -> JSONValue {
    try await daemon.handle("status", .object(["cwd": .string(root.path)]))
  }

  func write(_ path: String, _ text: String) throws {
    let file = root.appendingPathComponent(path)
    try FileManager.default.createDirectory(
      at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: file)
  }

  func read(_ path: String) throws -> String {
    String(decoding: try Data(contentsOf: root.appendingPathComponent(path)), as: UTF8.self)
  }

  func exists(_ path: String) -> Bool {
    FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path)
  }

  /// Makes workspace `id` look unused for `days`.
  func idle(_ id: String, days: Double) throws {
    let then = Date().addingTimeInterval(-days * 86400).timeIntervalSince1970
    var times = [timespec(tv_sec: Int(then), tv_nsec: 0), timespec(tv_sec: Int(then), tv_nsec: 0)]
    let activity = WorkspaceActivity(store: store)
    for file in [activity.usedFile(id: id), store.workspaceFile(id: id)] {
      if !FileManager.default.fileExists(atPath: file.path) {
        try Data().write(to: file)
      }
      #expect(utimensat(AT_FDCWD, file.path, &times, 0) == 0)
    }
  }
}

/// A synchronously blocked tree removal, released by the test once it has
/// proved control requests still answer.
private final class RemovalGate: @unchecked Sendable {
  private let condition = NSCondition()
  private var started = false
  private var released = false

  var hasStarted: Bool {
    condition.lock()
    defer { condition.unlock() }
    return started
  }

  func remove() -> UInt64 {
    condition.lock()
    started = true
    condition.signal()
    while !released {
      condition.wait()
    }
    condition.unlock()
    return 1
  }

  func waitUntilStarted() async {
    for _ in 0 ..< 200 where !hasStarted {
      try? await Task.sleep(nanoseconds: 10_000_000)
    }
  }

  func release() {
    condition.lock()
    released = true
    condition.signal()
    condition.unlock()
  }
}

/// Whether a fire-and-forget control request has answered.
private final class CompletionFlag: @unchecked Sendable {
  private let lock = NSLock()
  private var answered = false

  var isAnswered: Bool {
    lock.lock()
    defer { lock.unlock() }
    return answered
  }

  func answer() {
    lock.lock()
    answered = true
    lock.unlock()
  }
}

/// An upkeep operation whose selected workspaces can be held open while the
/// others prove the scheduler still reaches them.
private final class UpkeepProbe: @unchecked Sendable {
  private let lock = NSLock()
  private let held: Set<String>
  private var released = false
  private var starts: [String: Int] = [:]
  private var finished: [String] = []

  init(holding held: Set<String>) {
    self.held = held
  }

  func run(_ id: String) async -> String? {
    let hold = lock.withLock {
      starts[id, default: 0] += 1
      return held.contains(id)
    }
    while hold && !isReleased {
      try? await Task.sleep(nanoseconds: 1_000_000)
    }
    lock.withLock {
      finished.append(id)
    }
    return nil
  }

  private var isReleased: Bool {
    lock.withLock { released }
  }

  func release() {
    lock.withLock {
      released = true
    }
  }

  func startCount(of id: String) -> Int {
    lock.withLock { starts[id] ?? 0 }
  }

  func finishedIds() -> Set<String> {
    lock.withLock { Set(finished) }
  }
}

/// A daemon with several tiny live workspaces whose upkeep operation is the
/// probe rather than a real scan.
private func upkeepSchedulerFixture(
  workspaces: Int, probe: UpkeepProbe
) throws -> (scratch: URL, daemon: Daemon) {
  let scratch = FileManager.default.temporaryDirectory
    .appendingPathComponent("cairn-upkeep-\(UUID().uuidString)", isDirectory: true)
  let store = LocalStore(home: scratch.appendingPathComponent("home", isDirectory: true))
  for index in 0..<workspaces {
    let root = scratch.appendingPathComponent("w\(index)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try store.saveWorkspace(WorkspaceState(
      id: "w\(index)", repo: "repo", root: root.path(percentEncoded: false), base: 1,
      populated: [""]))
  }
  let daemon = Daemon(
    store: store, api: HistoryApi([:]),
    workspaceUpkeep: { workspace in
      await probe.run(workspace.workspaceId)
    })
  return (scratch, daemon)
}

@Suite("the daemon frees what workspaces leave", .serialized)
struct DaemonUpkeepTests {

  @Test func anUnmountThroughTheDaemonLeavesNothingOfCairnsBehind() async throws {
    let fixture = try DaemonFixture()
    let id = try await fixture.mount()
    _ = try await fixture.status()
    let store = fixture.store
    let activity = WorkspaceActivity(store: store)
    #expect(FileManager.default.fileExists(atPath: store.workspaceFile(id: id).path))

    _ = try await fixture.daemon.handle("unmount", .object(["root": .string(fixture.root.path)]))

    for file in [
      store.workspaceFile(id: id), store.hashesFile(id: id), store.workspaceLockFile(id: id),
      activity.usedFile(id: id), activity.outputsFile(id: id),
    ] {
      #expect(!FileManager.default.fileExists(atPath: file.path), "\(file.lastPathComponent) stayed")
    }
    #expect(try await fixture.daemon.handle("workspaces", .object([:])).array?.isEmpty == true)
  }

  @Test func buildOutputGoesAndEverySourceEditStays() async throws {
    let fixture = try DaemonFixture()
    _ = try await fixture.mount()
    try fixture.write("README.md", "an edit of a tracked file\n")
    try fixture.write("Sources/New.swift", "let untracked = 2\n")
    try fixture.write(".gitignore", "secrets.txt\nlogs/\n")
    try fixture.write("secrets.txt", "an ignored local file\n")
    try fixture.write("logs/run.log", "ignored, so kept\n")
    try fixture.write(".build/debug/App.o", String(repeating: "x", count: 50_000))
    try fixture.write("Sources/node_modules/left-pad/index.js", "module.exports = 1\n")
    _ = try await fixture.status()

    let removal = await fixture.daemon.freeOutput(bytesToFree: nil, minimumIdle: 0)

    #expect(Set(removal.folders.map(\.path)) == [".build", "Sources/node_modules"])
    #expect(removal.freed > 50_000)
    #expect(!fixture.exists(".build") && !fixture.exists("Sources/node_modules"))
    // Only the ignore rules name `logs/`: nothing says a build makes it again.
    #expect(try fixture.read("logs/run.log") == "ignored, so kept\n")
    #expect(try fixture.read("README.md") == "an edit of a tracked file\n")
    #expect(try fixture.read("Sources/New.swift") == "let untracked = 2\n")
    #expect(try fixture.read("secrets.txt") == "an ignored local file\n")
    #expect(try fixture.read(".gitignore") == "secrets.txt\nlogs/\n")
    // Status still sees exactly the edits.
    let changes = try await fixture.status()["changes"]?.array?.compactMap { $0["path"]?.string } ?? []
    #expect(Set(changes) == ["README.md", "Sources/New.swift", ".gitignore"])
  }

  @Test func outputRemovalNeverHoldsTheDaemonControlActor() async throws {
    let gate = RemovalGate()
    let fixture = try DaemonFixture(removeTreeOperation: { _ in gate.remove() })
    _ = try await fixture.mount()
    try fixture.write(".build/debug/App.o", "object\n")
    _ = try await fixture.status()

    // Capture the daemon actor alone: the test fixture itself is not a
    // concurrency-safe value, while the actor is what both tasks use.
    let daemon = fixture.daemon
    let removalTask = Task {
      await daemon.freeOutput(bytesToFree: nil, minimumIdle: 0)
    }
    await gate.waitUntilStarted()
    #expect(gate.hasStarted)

    let pingAnswered = CompletionFlag()
    Task {
      if let answer = try? await daemon.handle("ping", .object([:])),
        answer["ok"]?.boolean == true
      {
        pingAnswered.answer()
      }
    }
    for _ in 0 ..< 100 where !pingAnswered.isAnswered {
      try await Task.sleep(nanoseconds: 10_000_000)
    }
    gate.release()

    #expect(pingAnswered.isAnswered)
    let removal = await removalTask.value
    #expect(removal.folders.map(\.path) == [".build"])
  }

  @Test func outputOfTheWorkspaceUsedMostRecentlyIsSpared() async throws {
    let fixture = try DaemonFixture()
    let id = try await fixture.mount()
    try fixture.write(".build/debug/App.o", "object\n")
    _ = try await fixture.status()
    // Used just now: a build may be running there.
    let removal = await fixture.daemon.freeOutput(bytesToFree: nil, minimumIdle: 3600)
    #expect(removal.folders.isEmpty)
    #expect(fixture.exists(".build/debug/App.o"))

    try fixture.idle(id, days: 1)
    let later = await fixture.daemon.freeOutput(bytesToFree: nil, minimumIdle: 3600)
    #expect(later.folders.map(\.path) == [".build"])
  }

  @Test func anIdleCleanWorkspaceIsPrunedAndMountsAgainAsItWas() async throws {
    let fixture = try DaemonFixture()
    let id = try await fixture.mount()
    try fixture.write(".build/debug/App.o", String(repeating: "x", count: 20_000))
    _ = try await fixture.status()
    try fixture.idle(id, days: 10)

    let results = await fixture.daemon.prune(idle: 7 * 86400, dryRun: false)

    #expect(results.map(\.pruned) == [true])
    #expect(!FileManager.default.fileExists(atPath: fixture.root.path))
    let record = try #require(fixture.store.loadWorkspace(id: id))
    #expect(record.pruned != nil)
    #expect(try await fixture.daemon.handle("workspaces", .object([:])).array?.isEmpty == true)

    let again = try await fixture.mount()
    #expect(again == id)
    #expect(fixture.store.loadWorkspace(id: id)?.pruned == nil)
    #expect(FileManager.default.fileExists(atPath: fixture.root.path))
    #expect(try await fixture.status()["changes"]?.array?.isEmpty == true)
  }

  @Test func anIdleWorkspaceWithUnpushedWorkIsKeptAndReported() async throws {
    let fixture = try DaemonFixture()
    let id = try await fixture.mount()
    try fixture.write("Sources/Unpushed.swift", "let work = 3\n")
    _ = try await fixture.status()
    try fixture.idle(id, days: 10)

    let results = await fixture.daemon.prune(idle: 7 * 86400, dryRun: false)

    #expect(results.map(\.pruned) == [false])
    #expect(results.first?.reason?.contains("unpushed") == true)
    #expect(try fixture.read("Sources/Unpushed.swift") == "let work = 3\n")
    #expect(fixture.store.loadWorkspace(id: id)?.pruned == nil)
  }

  @Test func anIgnoredLocalFileKeepsAnIdleWorkspace() async throws {
    // The ignore rule is the repository's own, so the ignored file is the
    // only thing local to this workspace.
    let fixture = try DaemonFixture(files: [
      ".gitignore": Data("secrets.txt\n".utf8),
      "Sources/App.swift": Data("let app = 1\n".utf8),
    ])
    let id = try await fixture.mount()
    // A plain folder fills a file when it is written; the same bytes are
    // no change, and the rules now read from disk.
    try fixture.write(".gitignore", "secrets.txt\n")
    try fixture.write("secrets.txt", "nothing makes this again\n")
    let changes = try await fixture.status()["changes"]?.array ?? []
    #expect(changes.isEmpty, "\(changes)")
    try fixture.idle(id, days: 10)

    let results = await fixture.daemon.prune(idle: 7 * 86400, dryRun: false)

    #expect(results.map(\.pruned) == [false])
    #expect(results.first?.reason?.contains("ignored") == true)
    #expect(try fixture.read("secrets.txt") == "nothing makes this again\n")
  }

  @Test func anIgnoredFolderSurvivesOutputFreeingAndPruning() async throws {
    let fixture = try DaemonFixture(files: [
      ".gitignore": Data("secrets/\n".utf8),
      "Sources/App.swift": Data("let app = 1\n".utf8),
    ])
    let id = try await fixture.mount()
    try fixture.write(".gitignore", "secrets/\n")
    try fixture.write("secrets/key.pem", "nothing makes this again\n")
    try fixture.write(".build/debug/App.o", String(repeating: "x", count: 20_000))
    let changes = try await fixture.status()["changes"]?.array ?? []
    #expect(changes.isEmpty, "\(changes)")
    try fixture.idle(id, days: 10)

    let removal = await fixture.daemon.freeOutput(bytesToFree: nil, minimumIdle: 0)
    #expect(removal.folders.map(\.path) == [".build"])
    #expect(try fixture.read("secrets/key.pem") == "nothing makes this again\n")

    let results = await fixture.daemon.prune(idle: 7 * 86400, dryRun: false)
    #expect(results.map(\.pruned) == [false])
    #expect(results.first?.reason?.contains("secrets") == true)
    #expect(try fixture.read("secrets/key.pem") == "nothing makes this again\n")
    #expect(fixture.store.loadWorkspace(id: id)?.pruned == nil)
  }

  /// A permanent wedge in the first workspace is one occupied worker, not a
  /// verdict on every workspace after it. Fleet machines carry dozens of
  /// workspaces; their upkeep must be independent at that scale.
  @Test func upkeepBehindAPermanentlyHungWorkspaceStillRuns() async throws {
    let probe = UpkeepProbe(holding: ["w0"])
    let (scratch, daemon) = try upkeepSchedulerFixture(workspaces: 3, probe: probe)
    defer {
      probe.release()
      try? FileManager.default.removeItem(at: scratch)
    }
    await daemon.restore()

    await daemon.scheduleWorkspaceUpkeep()
    var reached = false
    for _ in 0..<300 where !reached {
      reached = probe.finishedIds().isSuperset(of: ["w1", "w2"])
      if !reached {
        try await Task.sleep(nanoseconds: 10_000_000)
      }
    }

    #expect(reached)
  }

  /// A timer round that fires while the previous round is still running
  /// must not pile another scan or sync onto the same workspace.
  @Test func overlappingUpkeepRoundsDoNotDuplicateRunningWork() async throws {
    let probe = UpkeepProbe(holding: ["w0"])
    let (scratch, daemon) = try upkeepSchedulerFixture(workspaces: 1, probe: probe)
    defer {
      probe.release()
      try? FileManager.default.removeItem(at: scratch)
    }
    await daemon.restore()

    await daemon.scheduleWorkspaceUpkeep()
    for _ in 0..<300 where probe.startCount(of: "w0") == 0 {
      try await Task.sleep(nanoseconds: 10_000_000)
    }
    await daemon.scheduleWorkspaceUpkeep()
    try await Task.sleep(nanoseconds: 20_000_000)

    #expect(probe.startCount(of: "w0") == 1)
  }
}
