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
    var failing = false
    func record() { count += 1 }
    func setFailing(_ value: Bool) { failing = value }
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
    try store.saveWorkspace(workspace(root: inProvider))
    let calls = Calls()
    let daemon = Daemon(
      store: store, api: HistoryApi([:]),
      removeFileProviderDomains: { _ in await calls.record() })

    await daemon.leaveFileProvider()

    #expect(await calls.count == 1)
  }

  /// macOS can keep the File Provider service unavailable for hours. A
  /// failure is remembered and the next daemon starts do not multiply the
  /// same domain removal attempt (and its identical log error) by restart
  /// count; once the backoff has expired the cleanup is retried for real.
  @Test func failedDomainCleanupBacksOffAndEventuallyRetries() async throws {
    let (scratch, store) = try home()
    defer { try? FileManager.default.removeItem(at: scratch) }
    let inProvider = scratch.appendingPathComponent("Library/CloudStorage/Cairn/ws")
    try store.saveWorkspace(workspace(root: inProvider))
    let calls = Calls()
    await calls.setFailing(true)
    let daemon = Daemon(
      store: store, api: HistoryApi([:]),
      removeFileProviderDomains: { _ in
        await calls.record()
        if await calls.failing { throw ClientError("file provider unavailable") }
      })

    await daemon.leaveFileProvider()
    await daemon.leaveFileProvider()
    #expect(await calls.count == 1)

    let backoffURL = store.home.appendingPathComponent("file-provider-cleanup.kten")
    let backoff = try #require(store.load(FileProviderCleanupState.self, from: backoffURL))
    try store.save(
      FileProviderCleanupState(
        failures: backoff.failures,
        lastFailureAt: Date().timeIntervalSince1970 - 2 * 24 * 3600),
      to: backoffURL)
    await calls.setFailing(false)

    await daemon.leaveFileProvider()

    #expect(await calls.count == 2)
    #expect(store.load(FileProviderCleanupState.self, from: backoffURL) == nil)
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

  @Test func unmountingAnExistingButDisconnectedFolderKeepsItsRecord() async throws {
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

    await #expect(throws: (any Error).self) {
      _ = try await daemon.handle(
        "unmount", .object(["root": .string(root.path(percentEncoded: false))]))
    }
    #expect(store.loadWorkspaces().count == 1)
  }
}
