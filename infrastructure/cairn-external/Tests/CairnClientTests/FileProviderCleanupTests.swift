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
    try store.saveWorkspace(workspace(root: inProvider))
    let calls = Calls()
    let daemon = Daemon(
      store: store, api: HistoryApi([:]),
      removeFileProviderDomains: { _ in await calls.record() })

    await daemon.leaveFileProvider()

    #expect(await calls.count == 1)
  }
}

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
}
