import Foundation
import Testing

@testable import CairnExternalFramework

/// Restore behavior across the dozens of workspaces one fleet machine
/// carries. The controlled projection stands in for FUSE, File Provider or
/// FSKit registration without needing those kernel services in a test.
@Suite("daemon reconnect")
struct DaemonReconnectTests {
  @Test func registrationOwnershipTracksAliasesDuplicatesAndPruning() {
    var directory = MountDirectory()
    let path = Control.norm(FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).path(percentEncoded: false))
    let alias = path + "-alias"
    directory.record(id: "a", roots: [path, alias])
    directory.record(id: "b", roots: [alias])
    #expect(directory.overlaps(path))
    #expect(directory.overlaps(alias + "\\subfolder"))
    #expect(directory.candidates(containing: path + "\\subfolder") == ["a", "b"])
    #expect(directory.candidates(containing: path + "-sibling").isEmpty)
    #expect(!directory.overlaps(path + "-sibling"))
    directory.remove(id: "a")
    #expect(!directory.overlaps(path))
    #expect(directory.overlaps(alias))
    let original = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString).path(percentEncoded: false)
    let key = Control.norm(original)
    directory.record(WorkspaceState(
      id: "b", repo: "repo", root: original, prefix: "src", base: 1, pruned: 1))
    #expect(!directory.overlaps(alias))
    #expect(!directory.overlaps(key))
    #expect(directory.revival(root: key, repo: "other", prefix: "src") == nil)
    #expect(directory.revival(root: key, repo: "repo", prefix: "") == nil)
    #expect(directory.revival(root: key, repo: "repo", prefix: "src") == "b")
    #expect(directory.candidates(containing: key) == ["b"])
    directory.record(id: "b", roots: [key])
    #expect(directory.revival(root: key, repo: "repo", prefix: "src") == nil)
    #expect(directory.overlaps(key))
  }

  @Test func mountAdmissionAtScale() {
    var directory = MountDirectory()
    let count = 50_000
    for index in 0..<count {
      directory.record(id: String(index), roots: ["\\work\\\(index)\\tree"])
    }
    var conflicts = 0
    let elapsed = ContinuousClock().measure {
      for index in 0..<count {
        if directory.overlaps("\\work\\\(index)") { conflicts += 1 }
        if directory.overlaps("\\work\\\(index)\\tree\\nested") { conflicts += 1 }
        if directory.overlaps("\\work\\\(index)\\sibling") { conflicts += 1 }
      }
    }
    #expect(conflicts == count * 2)
    #expect(directory.candidates(containing: "\\work\\9\\tree\\nested") == ["9"])
    print("Mount admission, \(count * 3) lookups \(elapsed)")
    for index in 0..<count { directory.remove(id: String(index)) }
    #expect(!directory.overlaps("\\work"))
  }

  @Test func unmountReleasesOwnershipForANewMount() async throws {
    let (scratch, store, _, daemon) = try fixture(
      "remount", workspaces: 1, api: HistoryApi([1: [:]]))
    defer { try? FileManager.default.removeItem(at: scratch) }
    await daemon.restore()
    let old = try #require(store.loadWorkspaces().first)
    _ = try await daemon.handle("unmount", .object(["root": .string(old.root)]))
    let reply = try await daemon.handle("mount", .object([
      "root": .string(old.root), "repo": .string(old.repo),
    ]))
    let id = try #require(reply["id"]?.string)
    #expect(id != old.id)
    #expect(store.loadWorkspace(id: old.id) == nil)
    #expect(try await daemon.find(old.root).workspaceId == id)
  }

  private actor Registrations {
    var attempts = 0
    var active = 0
    var mostActive = 0
    var failuresRemaining = 0
    var delayNanoseconds: UInt64 = 1_000_000
    var holdRegistration = false

    func begin() {
      attempts += 1
      active += 1
      mostActive = max(mostActive, active)
    }

    func end() {
      active -= 1
    }

    func failThisOne() -> Bool {
      guard failuresRemaining > 0 else { return false }
      failuresRemaining -= 1
      return true
    }

    func setFailures(_ count: Int) {
      failuresRemaining = count
    }

    func setDelay(nanoseconds: UInt64) {
      delayNanoseconds = nanoseconds
    }

    var heldIds: Set<String> = []

    func setHoldRegistration(_ hold: Bool) {
      holdRegistration = hold
    }

    func hold(id: String, _ held: Bool) {
      if held { heldIds.insert(id) } else { heldIds.remove(id) }
    }

    func waitWhileHeld(id: String) async {
      while holdRegistration || heldIds.contains(id) {
        try? await Task.sleep(nanoseconds: 1_000_000)
      }
    }
  }

  /// A server wrapper that holds the `main` answer open long enough for a
  /// second overlapping mount to enter. That window is before the first
  /// mount has a stored workspace record, so only the daemon's mount
  /// reservation can reject the second one.
  private actor SlowMainApi: WorkspaceApi {
    let inner: HistoryApi
    let delayNanoseconds: UInt64
    private(set) var mainCalls = 0

    init(inner: HistoryApi, delayNanoseconds: UInt64) {
      self.inner = inner
      self.delayNanoseconds = delayNanoseconds
    }

    func get(_ path: String) async throws -> JSONValue {
      try await inner.get(path)
    }

    func post(_ path: String, body: JSONValue) async throws -> JSONValue {
      try await inner.post(path, body: body)
    }

    func postBytes(_ path: String, _ body: Data) async throws -> JSONValue {
      try await inner.postBytes(path, body)
    }

    func bytes(_ path: String) async throws -> Data {
      try await inner.bytes(path)
    }

    func blob(_ id: String) async throws -> Data {
      try await inner.blob(id)
    }

    func blobsPack(_ ids: [String]) async throws -> [Data]? {
      try await inner.blobsPack(ids)
    }

    func uploadMissing(_ files: [(blobId: String, path: URL)]) async throws -> Int {
      try await inner.uploadMissing(files)
    }

    func main(repo: String) async throws -> UInt64 {
      mainCalls += 1
      try await Task.sleep(nanoseconds: delayNanoseconds)
      return try await inner.main(repo: repo)
    }
  }

  private struct ControlledPlatform: WorkspacePlatform {
    let backing: BackingPlatform
    let registrations: Registrations

    func register(root: URL, id: String) async throws -> URL? {
      await registrations.begin()
      do {
        await registrations.waitWhileHeld(id: id)
        let delay = await registrations.delayNanoseconds
        try await Task.sleep(nanoseconds: delay)
        if await registrations.failThisOne() {
          throw ClientError("registration is unavailable")
        }
        let answer = try await backing.register(root: root, id: id)
        await registrations.end()
        return answer
      } catch {
        await registrations.end()
        throw error
      }
    }

    func userVisibleRoot(root: URL, id: String) async throws -> URL {
      try await backing.userVisibleRoot(root: root, id: id)
    }

    func unregister(root: URL, id: String, files: URL?) async throws {
      try await backing.unregister(root: root, id: id, files: files)
    }

    func createPlaceholders(in directory: URL, entries: [ViewEntry]) async throws {
      try await backing.createPlaceholders(in: directory, entries: entries)
    }

    func fillDirectory(_ directory: URL, entries: [ViewEntry]) async throws {
      try await backing.fillDirectory(directory, entries: entries)
    }

    func updateFile(
      at file: URL, path: String, entry: ViewEntry,
      fetch: @Sendable () async throws -> Data
    ) async throws {
      try await backing.updateFile(at: file, path: path, entry: entry, fetch: fetch)
    }

    func changed(workspace: Workspace) async {
      await backing.changed(workspace: workspace)
    }

    func isDehydrated(file: URL, metadata: FileStat) -> Bool {
      backing.isDehydrated(file: file, metadata: metadata)
    }
  }

  private func fixture(
    _ name: String, workspaces: Int, retryDelay: Double = 0.01,
    api: (any WorkspaceApi)? = nil
  ) throws -> (URL, LocalStore, Registrations, Daemon) {
    let scratch = FileManager.default.temporaryDirectory
      .appendingPathComponent("cairn-reconnect-\(name)-\(UUID().uuidString)", isDirectory: true)
    let store = LocalStore(home: scratch.appendingPathComponent("home", isDirectory: true))
    for index in 0..<workspaces {
      let root = scratch.appendingPathComponent("w\(index)", isDirectory: true)
      try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
      try store.saveWorkspace(WorkspaceState(
        id: "w\(index)", repo: "repo", root: root.path(percentEncoded: false), base: 1,
        populated: [""]))
    }
    let registrations = Registrations()
    let platform = ControlledPlatform(
      backing: BackingPlatform(store: store), registrations: registrations)
    let daemon = Daemon(
      store: store, api: api ?? HistoryApi([:]),
      removeFileProviderDomains: { _ in },
      removeTreeOperation: { removeTree($0) },
      treeBytesOperation: { treeBytes($0) },
      platform: platform,
      reconnectDelaySeconds: { _ in retryDelay })
    return (scratch, store, registrations, daemon)
  }

  private func liveCount(_ daemon: Daemon) async throws -> Int {
    try await daemon.handle("workspaces", .object([:])).array?.count ?? 0
  }

  @Test func oneSyncReportsTheUpdatedBaseAndRemainingLocalFiles() async throws {
    let (scratch, store, _, daemon) = try fixture(
      "sync-status", workspaces: 1, api: HistoryApi([1: [:], 2: [:]]))
    defer { try? FileManager.default.removeItem(at: scratch) }
    let record = try #require(store.loadWorkspaces().first)
    await daemon.restore()
    let file = (try #require(store.loadWorkspaces().first)).filesRootURL.appendingPathComponent("edit")
    try Data("local".utf8).write(to: file)
    let result = try await daemon.handle("sync", .object([
      "cwd": .string(record.root), "theirs": .bool(true), "status": .bool(true), "json": .bool(true),
    ]))
    let status = try #require(result["status"])
    #expect(result["to"]?.unsignedInteger == 2)
    #expect(status["base"] == result["to"])
    #expect(status["main"] == status["base"])
    #expect(status["changes"]?.array?.first?["path"]?.string == "edit")
    #expect(status["conflicts"]?.array?.isEmpty == true)
    #expect(status["projection"]?.string == record.projection.rawValue)
  }

  @Test func firstCommandWaitsForTheRegistryAndLooksUpOnlyPathComponents() async throws {
    let (scratch, _, _, daemon) = try fixture("first-command", workspaces: 12)
    defer { try? FileManager.default.removeItem(at: scratch) }
    let target = scratch.appendingPathComponent("w11")
    let folder = target.appendingPathComponent("folder")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    let root = target.path(percentEncoded: false)
    await daemon.startRestore()
    let mount = try await daemon.find(folder.path(percentEncoded: false))
    #expect(mount.workspaceId == "w11")
    await #expect(throws: ClientError.self) { _ = try await daemon.find(root + "-sibling") }
    _ = try await daemon.handle("unmount", .object(["root": .string(root)]))
    await #expect(throws: ClientError.self) { _ = try await daemon.find(root) }
  }

  /// A transient projection failure no longer strands the workspace until
  /// somebody mounts it again by hand. Restore finishes, the independent
  /// retry runs, and the workspace joins the daemon's live list.
  @Test func aFailedReconnectRetriesUntilTheWorkspaceIsLive() async throws {
    let (scratch, _, registrations, daemon) = try fixture("retry", workspaces: 1)
    defer { try? FileManager.default.removeItem(at: scratch) }
    await registrations.setFailures(1)

    await daemon.restore()
    #expect(try await liveCount(daemon) == 0)

    var live = 0
    for _ in 0..<200 where live == 0 {
      live = try await liveCount(daemon)
      if live == 0 {
        try await Task.sleep(nanoseconds: 10_000_000)
      }
    }

    #expect(live == 1)
    #expect(await registrations.attempts >= 2)
  }

  /// Unmounting is the escape hatch for a restore that cannot finish. It
  /// neither waits behind the wedged registration nor lets that registration
  /// write the workspace back after the owner forgot it.
  @Test func unmountingAReconnectingWorkspaceWinsOverTheInFlightConnect() async throws {
    let (scratch, store, registrations, daemon) = try fixture("unmount-race", workspaces: 1)
    defer { try? FileManager.default.removeItem(at: scratch) }
    await registrations.setHoldRegistration(true)
    let restore = Task { await daemon.restore() }
    var registrationStarted = false
    for _ in 0..<5_000 {
      if await registrations.attempts != 0 {
        registrationStarted = true
        break
      }
      try await Task.sleep(nanoseconds: 1_000_000)
    }
    #expect(registrationStarted)
    let root = store.loadWorkspaces().first?.root ?? ""

    let answer = try await daemon.handle("unmount", .object(["root": .string(root)]))

    #expect(answer["repo"]?.string == "repo")
    #expect(store.loadWorkspaces().isEmpty)
    await registrations.setHoldRegistration(false)
    await restore.value
    #expect(try await liveCount(daemon) == 0)
    #expect(store.loadWorkspaces().isEmpty)
  }

  /// Backoff is waiting, not reconnecting. A command for a workspace whose
  /// next retry is only asleep learns at once that the workspace is not live;
  /// it does not pay the two-minute in-flight reconnect wait behind a timer.
  @Test func aSleepingReconnectBackoffDoesNotHoldCommands() async throws {
    let (scratch, store, registrations, daemon) = try fixture(
      "backoff-command", workspaces: 1, retryDelay: 60)
    defer { try? FileManager.default.removeItem(at: scratch) }
    await registrations.setFailures(1)
    await daemon.restore()
    let root = try #require(store.loadWorkspaces().first?.root)

    let started = ContinuousClock.now
    await #expect(throws: (any Error).self) {
      _ = try await daemon.find(root)
    }
    #expect(ContinuousClock.now - started < .seconds(5))
  }

  /// A registered workspace is one owner of its tree even while it is not
  /// live. Mounting over the same folder manually must be refused rather
  /// than racing the reconnect retry for ownership of the tree.
  @Test func aStoredWorkspaceOverlapsManualMountsWhileReconnecting() async throws {
    let (scratch, store, _, daemon) = try fixture("overlap", workspaces: 1)
    defer { try? FileManager.default.removeItem(at: scratch) }
    let state = try #require(store.loadWorkspaces().first)
    let root = state.root

    await #expect(throws: (any Error).self) {
      _ = try await daemon.handle("mount", .object([
        "repo": .string("repo"), "root": .string(root),
      ]))
    }
  }

  /// Duplicate records left by older daemons have one stable owner, decided
  /// by the registration that still carries the user's work rather than by
  /// dictionary order. Root spelling differences (here the trailing slash)
  /// cannot split the duplicates into two projections over one tree.
  @Test func duplicateRegistrationsAtOneRootRestoreOnlyTheirStableOwner() async throws {
    let (scratch, store, _, daemon) = try fixture("duplicates", workspaces: 0)
    defer { try? FileManager.default.removeItem(at: scratch) }
    let root = scratch.appendingPathComponent("shared", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let path = root.path(percentEncoded: false)
    try store.saveWorkspace(WorkspaceState(
      id: "0000000000000001", repo: "repo", root: path, base: 7,
      populated: [""]))
    try store.saveWorkspace(WorkspaceState(
      id: "ffffffffffffffff", repo: "repo", root: path + "/", base: 7,
      changeset: 42, populated: [""]))

    await daemon.restore()

    let workspaces = try await daemon.handle("workspaces", .object([:])).array ?? []
    #expect(workspaces.map { $0["id"]?.string ?? "" } == ["ffffffffffffffff"])
  }

  /// First-time mounts reserve their root for the whole slow registration,
  /// not only for the instant of the overlap check. Two overlapping mounts
  /// cannot both become owners when their registrations interleave.
  @Test func overlappingFirstTimeMountsCannotRaceRegistration() async throws {
    let history = HistoryApi([1: [:]])
    let api = SlowMainApi(inner: history, delayNanoseconds: 50_000_000)
    let (scratch, store, _, daemon) = try fixture("mount-race", workspaces: 0, api: api)
    defer { try? FileManager.default.removeItem(at: scratch) }
    let root = scratch.appendingPathComponent("mounted", isDirectory: true)
      .path(percentEncoded: false)
    let first = Task {
      try await daemon.handle("mount", .object([
        "repo": .string("repo"), "root": .string(root),
      ]))
    }
    var mainStarted = false
    for _ in 0..<5_000 {
      if await api.mainCalls != 0 {
        mainStarted = true
        break
      }
      try await Task.sleep(nanoseconds: 1_000_000)
    }
    #expect(mainStarted)

    await #expect(throws: (any Error).self) {
      _ = try await daemon.handle("mount", .object([
        "repo": .string("repo"), "root": .string(root),
      ]))
    }
    _ = try await first.value
    #expect(store.loadWorkspaces().count == 1)
  }

  /// Dozens of registrations are independent: a bounded wave runs them
  /// together rather than making a machine with many workspaces pay one
  /// slow projection timeout after another.
  @Test func restoreConnectsIndependentWorkspacesConcurrently() async throws {
    let (scratch, _, registrations, daemon) = try fixture("parallel", workspaces: 12)
    defer { try? FileManager.default.removeItem(at: scratch) }
    await registrations.setDelay(nanoseconds: 20_000_000)

    await daemon.restore()

    #expect(try await liveCount(daemon) == 12)
    #expect(await registrations.mostActive > 1)
  }

  /// Unmounting leaves nothing of Cairn's beside the folder: the inode
  /// journal and port file of a workspace served from its own folder go too.
  @Test func unmountRemovesTheProjectionFilesBesideTheFolder() async throws {
    let (scratch, store, _, daemon) = try fixture("sidecars", workspaces: 1)
    defer { try? FileManager.default.removeItem(at: scratch) }
    await daemon.restore()
    let state = try #require(store.loadWorkspaces().first)
    let journal = siblingURL(state.filesRootURL, extension: "inodes")
    let port = siblingURL(state.filesRootURL, extension: "port")
    try Data().write(to: journal)
    try Data().write(to: port)

    _ = try await daemon.handle("unmount", .object(["root": .string(state.root)]))

    #expect(!FileManager.default.fileExists(atPath: journal.path(percentEncoded: false)))
    #expect(!FileManager.default.fileExists(atPath: port.path(percentEncoded: false)))
    #expect(FileManager.default.fileExists(atPath: state.root))
  }

  /// One workspace whose registration never answers (a volume whose
  /// extension is wedged) neither holds the restore open nor keeps the
  /// workspaces behind it from connecting; it is retried once it answers.
  @Test func aHungReconnectDoesNotHoldTheOthers() async throws {
    let (scratch, _, registrations, daemon) = try fixture("hung-one", workspaces: 6)
    defer { try? FileManager.default.removeItem(at: scratch) }
    await registrations.hold(id: "w0", true)
    await daemon.setReconnectLimit(.milliseconds(200))

    await daemon.restore()

    #expect(try await liveCount(daemon) == 5)
    let ping = await daemon.pingAnswer(.object([:]))
    #expect(ping["restoring"]?.boolean == false)
    #expect(ping["restoreDone"]?.unsignedInteger == 6)
    #expect(ping["restoreTotal"]?.unsignedInteger == 6)

    await registrations.hold(id: "w0", false)
    var live = 0
    for _ in 0..<300 where live < 6 {
      live = try await liveCount(daemon)
      if live < 6 { try await Task.sleep(nanoseconds: 10_000_000) }
    }
    #expect(live == 6)
  }

  /// While workspaces are still reconnecting, `ping` answers at once and
  /// says so, with how far the restore has come, instead of reporting a
  /// daemon with no workspaces.
  @Test func pingReportsARestoreInProgress() async throws {
    let (scratch, _, registrations, daemon) = try fixture("ping-restoring", workspaces: 3)
    defer { try? FileManager.default.removeItem(at: scratch) }
    await registrations.setHoldRegistration(true)
    await daemon.startRestore()

    var restoring = false
    var total: UInt64 = 0
    for _ in 0..<3_000 where !(restoring && total == 3) {
      let ping = try await withinBoundedWait(.seconds(2), timeout: ClientError("ping waited")) {
        await daemon.pingAnswer(.object([:]))
      }
      restoring = ping["restoring"]?.boolean == true
      total = ping["restoreTotal"]?.unsignedInteger ?? 0
      if !(restoring && total == 3) { try await Task.sleep(nanoseconds: 10_000_000) }
    }
    #expect(restoring)
    #expect(total == 3)
    // Listing says the restore is still running rather than "no workspaces".
    await daemon.setWorkspaceListRestoreWait(.milliseconds(100))
    await #expect(throws: ClientError.self) { _ = try await liveCount(daemon) }

    await registrations.setHoldRegistration(false)
    var live = 0
    for _ in 0..<300 where live < 3 {
      live = (try? await liveCount(daemon)) ?? 0
      if live < 3 { try await Task.sleep(nanoseconds: 10_000_000) }
    }
    #expect(live == 3)
    #expect(await daemon.pingAnswer(.object([:]))["restoring"]?.boolean == false)
  }
}
