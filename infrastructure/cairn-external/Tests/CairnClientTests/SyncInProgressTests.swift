import Foundation
import Testing

@testable import CairnExternalFramework

/// A sync keeps its journal until it commits. A status that arrives between
/// its steps waits for it; only a journal that no running sync holds is an
/// interrupted sync, and only that one is reported.
@Suite("status during a sync")
struct SyncInProgressTests {
  @Test func statusWaitsForARunningSyncInsteadOfFailing() async throws {
    let api = HistoryApi([1: ["a.txt": text("a\n")]])
    let fixture = try makeWorkspace(api, base: 1, filled: ["a.txt": text("a\n")])
    defer { try? FileManager.default.removeItem(at: fixture.scratch) }
    let workspace = fixture.workspace

    let opened = AsyncStream<Void>.makeStream()
    let release = AsyncStream<Void>.makeStream()
    let sync = Task {
      try await workspace.withOpenSyncJournal {
        opened.continuation.yield()
        for await _ in release.stream { break }
      }
    }
    for await _ in opened.stream { break }
    let status = Task { try await workspace.status() }
    try await Task.sleep(nanoseconds: 100_000_000)
    release.continuation.yield()
    try await sync.value
    #expect(try await status.value.changes.isEmpty)
  }

  @Test func aJournalNoSyncHoldsIsReported() async throws {
    let api = HistoryApi([1: ["a.txt": text("a\n")]])
    let fixture = try makeWorkspace(api, base: 1, filled: ["a.txt": text("a\n")])
    defer { try? FileManager.default.removeItem(at: fixture.scratch) }
    let state = await fixture.workspace.state()
    _ = try SyncJournal(
      state: state, store: LocalStore(home: fixture.scratch.appendingPathComponent("home", isDirectory: true)))

    await #expect(throws: ClientError.self) { _ = try await fixture.workspace.status() }
  }
}
