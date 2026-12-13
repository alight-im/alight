import Foundation
import Testing

@testable import CairnExternalFramework

/// File Provider domains belong to the user, shared by every Cairn home on
/// the machine. A daemon removes them only when its own home had a
/// workspace inside one, as part of moving it out; any other daemon (a
/// second home, a fresh build run beside the installed one) leaves them.
@Suite("File Provider cleanup")
struct FileProviderCleanupTests {
  private actor Calls {
    var count = 0
    func record() { count += 1 }
  }

  private func home() throws -> (URL, LocalStore) {
    let scratch = FileManager.default.temporaryDirectory
      .appendingPathComponent("cairn-provider-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    return (scratch, LocalStore(home: scratch.appendingPathComponent("home", isDirectory: true)))
  }

  private func workspace(root: URL) -> WorkspaceState {
    WorkspaceState(
      id: "w-\(UUID().uuidString.prefix(8))", repo: "repo",
      root: root.path(percentEncoded: false), base: 1, populated: [""])
  }

  @Test func aHomeWithoutProviderWorkspacesLeavesTheDomainsAlone() async throws {
    let (scratch, store) = try home()
    defer { try? FileManager.default.removeItem(at: scratch) }
    try store.saveWorkspace(workspace(root: scratch.appendingPathComponent("plain")))
    let calls = Calls()
    let daemon = Daemon(
      store: store, api: HistoryApi([:]),
      removeFileProviderDomains: { _ in await calls.record() })

    await daemon.leaveFileProvider()

    #expect(await calls.count == 0)
  }

  @Test func aHomeWithAProviderWorkspaceRemovesThemAsItMovesOut() async throws {
    let (scratch, store) = try home()
    defer { try? FileManager.default.removeItem(at: scratch) }
    let inProvider = scratch.appendingPathComponent("Library/CloudStorage/Cairn/ws")
    var state = workspace(root: inProvider)
    state.requestedRoot = scratch.appendingPathComponent("requested").path(percentEncoded: false)
    state.files = scratch.appendingPathComponent("backing.files").path(percentEncoded: false)
    try store.saveWorkspace(state)
    let calls = Calls()
    let daemon = Daemon(
      store: store, api: HistoryApi([:]),
      removeFileProviderDomains: { _ in await calls.record() })

    await daemon.leaveFileProvider()

    #expect(await calls.count == 1)
  }

  @Test func aPlainWorkspaceInsideAnotherCloudProviderIsNotMigrated() async throws {
    let (scratch, store) = try home()
    defer { try? FileManager.default.removeItem(at: scratch) }
    let cloud = scratch.appendingPathComponent("Library/CloudStorage/Other/ws")
    var state = workspace(root: cloud)
    state.requestedRoot = cloud.path(percentEncoded: false)
    try store.saveWorkspace(state)
    let calls = Calls()
    let daemon = Daemon(
      store: store, api: HistoryApi([:]),
      removeFileProviderDomains: { _ in await calls.record() })

    let remaining = await daemon.leaveFileProvider()

    #expect(!remaining && store.loadWorkspaces().first?.root == cloud.path(percentEncoded: false))
  }

  @Test func anotherCloudProviderFolderIsNotTheSharedCairnDomain() throws {
    let (scratch, _) = try home()
    defer { try? FileManager.default.removeItem(at: scratch) }
    let cloud = scratch.appendingPathComponent("Library/CloudStorage/Other/ws")
    var state = workspace(root: cloud)
    state.requestedRoot = cloud.path(percentEncoded: false)

    #expect(!inSharedDomain(state))
  }

  /// The retired provider had two layouts. Migration owes the legacy
  /// one-domain-per-workspace root directly below CloudStorage too, not only
  /// the later shared domain's `CloudStorage/Cairn/<workspace>` shape.
  @Test func aLegacyWorkspaceDirectlyUnderCloudStorageMovesOut() async throws {
    let (scratch, store) = try home()
    defer { try? FileManager.default.removeItem(at: scratch) }
    let inProvider = scratch.appendingPathComponent("Library/CloudStorage/ws")
    let requested = scratch.appendingPathComponent("requested")
    var state = workspace(root: inProvider)
    state.requestedRoot = requested.path(percentEncoded: false)
    state.files = scratch.appendingPathComponent("backing.files").path(percentEncoded: false)
    try store.saveWorkspace(state)
    let calls = Calls()
    let daemon = Daemon(
      store: store, api: HistoryApi([:]),
      removeFileProviderDomains: { _ in await calls.record() })

    let remaining = await daemon.leaveFileProvider()

    let removals = await calls.count
    #expect(
      !remaining && store.loadWorkspaces().first?.root == requested.path(percentEncoded: false)
        && removals == 1)
  }

  /// A migration failure is exactly when the domains must stay: the
  /// workspace is still inside one, and its backing shadow is preserved
  /// rather than overwritten. Removing the domain then would hide the
  /// workspace while leaving its migration impossible to see or finish.
  @Test func aFailedMigrationKeepsTheProviderDomainsRegistered() async throws {
    let (scratch, store) = try home()
    defer { try? FileManager.default.removeItem(at: scratch) }
    let inProvider = scratch.appendingPathComponent("Library/CloudStorage/Cairn/ws")
    let root = scratch.appendingPathComponent("restored")
    let files = scratch.appendingPathComponent("backing.files")
    try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try Data("backing edit".utf8).write(to: files.appendingPathComponent("edited.txt"))
    try Data("already there".utf8).write(to: root.appendingPathComponent("edited.txt"))
    var state = workspace(root: inProvider)
    state.requestedRoot = root.path(percentEncoded: false)
    state.files = files.path(percentEncoded: false)
    try store.saveWorkspace(state)
    let calls = Calls()
    let daemon = Daemon(
      store: store, api: HistoryApi([:]),
      removeFileProviderDomains: { _ in await calls.record() })

    let remaining = await daemon.leaveFileProvider()

    #expect(remaining)
    #expect(await calls.count == 0)
    #expect(store.loadWorkspaces().first?.root == inProvider.path(percentEncoded: false))
  }

  /// The deferred retry is the whole lifecycle, not only the file move:
  /// while migration is impossible the daemon must not connect the backing
  /// shadow as though it were a plain workspace; once the collision is gone,
  /// the same daemon finishes the move and can connect the real folder.
  @Test func aFailedMigrationDoesNotConnectUntilItFinishes() async throws {
    let (scratch, store) = try home()
    defer { try? FileManager.default.removeItem(at: scratch) }
    let inProvider = scratch.appendingPathComponent("Library/CloudStorage/Cairn/ws")
    let root = scratch.appendingPathComponent("restored")
    let files = scratch.appendingPathComponent("backing.files")
    try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try Data("backing edit".utf8).write(to: files.appendingPathComponent("edited.txt"))
    let collision = root.appendingPathComponent("edited.txt")
    try Data("already there".utf8).write(to: collision)
    var state = workspace(root: inProvider)
    state.requestedRoot = root.path(percentEncoded: false)
    state.files = files.path(percentEncoded: false)
    try store.saveWorkspace(state)
    let daemon = Daemon(
      store: store, api: HistoryApi([:]),
      removeFileProviderDomains: { _ in },
      removeTreeOperation: { _ in 0 }, treeBytesOperation: { _ in 0 },
      platform: BackingPlatform(store: store),
      reconnectDelaySeconds: { _ in 0.01 })
    func liveCount() async throws -> Int {
      try await daemon.handle("workspaces", .object([:])).array?.count ?? 0
    }

    await daemon.restore()
    #expect(try await liveCount() == 0)

    try FileManager.default.removeItem(at: collision)
    #expect(await daemon.leaveFileProvider() == false)
    let deadline = ContinuousClock.now + .seconds(2)
    while try await liveCount() == 0 {
      guard ContinuousClock.now < deadline else {
        throw ClientError("the migrated workspace did not reconnect")
      }
      try await Task.sleep(for: .milliseconds(10))
    }

    #expect(try await liveCount() == 1)
    #expect(
      try String(contentsOf: root.appendingPathComponent("edited.txt"), encoding: .utf8)
        == "backing edit")
  }

  /// Unmount is the other way a pending migration can finish: the backing
  /// is released to the requested folder without the record ever becoming a
  /// live plain workspace. When that was the last provider workspace, its
  /// domains still have to leave with it.
  @Test func unmountingTheLastProviderWorkspaceRemovesTheDomains() async throws {
    let (scratch, store) = try home()
    defer { try? FileManager.default.removeItem(at: scratch) }
    let inProvider = scratch.appendingPathComponent("Library/CloudStorage/Cairn/ws")
    let root = scratch.appendingPathComponent("restored")
    let files = scratch.appendingPathComponent("backing.files")
    try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
    try Data("backing edit".utf8).write(to: files.appendingPathComponent("edited.txt"))
    var state = workspace(root: inProvider)
    state.requestedRoot = root.path(percentEncoded: false)
    state.files = files.path(percentEncoded: false)
    try store.saveWorkspace(state)
    let calls = Calls()
    let daemon = Daemon(
      store: store, api: HistoryApi([:]),
      removeFileProviderDomains: { _ in await calls.record() },
      removeTreeOperation: { _ in 0 }, treeBytesOperation: { _ in 0 },
      platform: BackingPlatform(store: store),
      reconnectDelaySeconds: { _ in 0.01 })

    _ = try await daemon.handle("unmount", .object(["root": .string(root.path(percentEncoded: false))]))

    #expect(await calls.count == 1)
  }

  @Test func unmountingOneProviderWorkspaceWhileAnotherRemainsKeepsTheDomains() async throws {
    let (scratch, store) = try home()
    defer { try? FileManager.default.removeItem(at: scratch) }
    var first = workspace(
      root: scratch.appendingPathComponent("Library/CloudStorage/Cairn/first"))
    let firstRoot = scratch.appendingPathComponent("first-restored")
    let firstFiles = scratch.appendingPathComponent("first.files")
    try FileManager.default.createDirectory(at: firstFiles, withIntermediateDirectories: true)
    first.requestedRoot = firstRoot.path(percentEncoded: false)
    first.files = firstFiles.path(percentEncoded: false)
    var second = workspace(
      root: scratch.appendingPathComponent("Library/CloudStorage/Cairn/second"))
    second.requestedRoot = scratch.appendingPathComponent("second-restored").path(percentEncoded: false)
    second.files = scratch.appendingPathComponent("second.files").path(percentEncoded: false)
    try store.saveWorkspace(first)
    try store.saveWorkspace(second)
    let calls = Calls()
    let daemon = Daemon(
      store: store, api: HistoryApi([:]),
      removeFileProviderDomains: { _ in await calls.record() },
      removeTreeOperation: { _ in 0 }, treeBytesOperation: { _ in 0 },
      platform: BackingPlatform(store: store),
      reconnectDelaySeconds: { _ in 0.01 })

    _ = try await daemon.handle(
      "unmount", .object(["root": .string(firstRoot.path(percentEncoded: false))]))

    #expect(await calls.count == 0)
  }

  /// The projection owns the cleanup backoff record and schedule. The
  /// daemon's part is narrower: once this home started such a cleanup, the
  /// record must keep the retry alive even after every workspace has moved
  /// out of the provider. Otherwise the successful migration would make the
  /// domains it exists to remove unreachable.
  @Test func aCleanupBackoffRecordKeepsRetryingAfterWorkspacesMoveOut() async throws {
    let (scratch, store) = try home()
    defer { try? FileManager.default.removeItem(at: scratch) }
    let inProvider = scratch.appendingPathComponent("Library/CloudStorage/Cairn/ws")
    var state = workspace(root: inProvider)
    state.requestedRoot = scratch.appendingPathComponent("requested").path(percentEncoded: false)
    state.files = scratch.appendingPathComponent("backing.files").path(percentEncoded: false)
    try store.saveWorkspace(state)
    let backoffURL = store.home.appendingPathComponent("file-provider-cleanup.kten")
    let calls = Calls()
    let daemon = Daemon(
      store: store, api: HistoryApi([:]),
      removeFileProviderDomains: { store in
        await calls.record()
        try FileManager.default.createDirectory(
          at: store.home, withIntermediateDirectories: true)
        try Data().write(to: backoffURL)
        throw ClientError("file provider unavailable")
      })

    await daemon.leaveFileProvider()
    #expect(await calls.count == 1)

    state.root = scratch.appendingPathComponent("plain").path(percentEncoded: false)
    try store.saveWorkspace(state)
    await daemon.leaveFileProvider()

    #expect(await calls.count == 2)
  }
}

#if canImport(FileProvider)
  /// Cleanup of the machine-wide provider domains retries an unavailable
  /// provider service later, not on every daemon start.
  @Suite("File Provider cleanup backoff")
  struct FileProviderCleanupBackoffTests {
    @Test func aFailureSkipsCleanupOnlyUntilItsRetry() {
      let now = 1_000.0
      let backoff = FileProviderProjection.cleanupBackoff(after: nil, now: now)

      #expect(FileProviderProjection.shouldSkipCleanup(prior: backoff, now: now + 1))
      #expect(!FileProviderProjection.shouldSkipCleanup(prior: backoff, now: backoff.retryAfter))
    }

    @Test func consecutiveFailuresBackOffFurther() {
      let now = 1_000.0
      let first = FileProviderProjection.cleanupBackoff(after: nil, now: now)
      let second = FileProviderProjection.cleanupBackoff(after: first, now: first.retryAfter)

      #expect(second.failures == first.failures + 1)
      #expect(second.retryAfter - first.retryAfter > first.retryAfter - now)
    }

    @Test func aCorruptFarFutureBackoffDoesNotSuppressCleanup() {
      let corrupt = FileProviderCleanupBackoff(failures: 1, retryAfter: 1_000_000_000_000)

      #expect(!FileProviderProjection.shouldSkipCleanup(prior: corrupt, now: 1_000))
    }
  }
#endif

/// Right after a start, commands wait only for their own workspace to
/// reconnect, never for the whole restore.
@Suite("daemon start")
struct DaemonStartTests {
  @Test func aCommandOutsideEveryReconnectingWorkspaceIsAnsweredAtOnce() async throws {
    let scratch = FileManager.default.temporaryDirectory
      .appendingPathComponent("cairn-start-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: scratch) }
    // A daemon that has not finished (or started) restoring.
    let daemon = Daemon(
      store: LocalStore(home: scratch.appendingPathComponent("home", isDirectory: true)),
      api: HistoryApi([:]))

    let started = ContinuousClock.now
    await #expect(throws: (any Error).self) {
      _ = try await daemon.find(scratch.path(percentEncoded: false))
    }
    #expect(ContinuousClock.now - started < .seconds(5))
  }

  @Test func idleExitWaitsForRestoreBeforeTreatingLiveWorkspacesAsEmpty() async throws {
    let scratch = FileManager.default.temporaryDirectory
      .appendingPathComponent("cairn-start-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: scratch) }
    let daemon = Daemon(
      store: LocalStore(home: scratch.appendingPathComponent("home", isDirectory: true)),
      api: HistoryApi([:]))

    #expect(await daemon.liveIsEmptyForIdleExit() == false)
    await daemon.restore()
    #expect(await daemon.liveIsEmptyForIdleExit())
  }

  @Test func unmountingAGoneWorkspaceForgetsItsRecord() async throws {
    let scratch = FileManager.default.temporaryDirectory
      .appendingPathComponent("cairn-unmount-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: scratch) }
    let store = LocalStore(home: scratch.appendingPathComponent("home", isDirectory: true))
    let missing = scratch.appendingPathComponent("missing", isDirectory: true)
    try store.saveWorkspace(WorkspaceState(
      id: "w-gone", repo: "repo", root: missing.path(percentEncoded: false), base: 1,
      populated: [""]))
    let daemon = Daemon(store: store, api: HistoryApi([:]))

    let result = try await daemon.handle(
      "unmount", .object(["root": .string(missing.path(percentEncoded: false))]))

    #expect(result["repo"]?.string == "repo")
    #expect(store.loadWorkspaces().isEmpty)
  }

  @Test func unmountingAnExistingButDisconnectedFolderForgetsItsRecord() async throws {
    let scratch = FileManager.default.temporaryDirectory
      .appendingPathComponent("cairn-unmount-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: scratch) }
    let store = LocalStore(home: scratch.appendingPathComponent("home", isDirectory: true))
    let root = scratch.appendingPathComponent("present", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try store.saveWorkspace(WorkspaceState(
      id: "w-present", repo: "repo", root: root.path(percentEncoded: false), base: 1,
      populated: [""]))
    let daemon = Daemon(store: store, api: HistoryApi([:]))

    let result = try await daemon.handle(
      "unmount", .object(["root": .string(root.path(percentEncoded: false))]))

    #expect(result["repo"]?.string == "repo")
    #expect(store.loadWorkspaces().isEmpty)
  }
}
