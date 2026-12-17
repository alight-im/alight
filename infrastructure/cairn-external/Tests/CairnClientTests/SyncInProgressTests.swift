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

  /// Rolling back a folder the interrupted sync created removes the
  /// placeholders filled into it since; real files stop the rollback and
  /// stay where they are.
  @Test func rollbackRemovesPlaceholdersButNeverRealFiles() async throws {
    let api = HistoryApi([1: ["a.txt": text("a\n")]])
    let fixture = try makeWorkspace(api, base: 1, filled: ["a.txt": text("a\n")])
    defer { try? FileManager.default.removeItem(at: fixture.scratch) }
    let state = await fixture.workspace.state()
    let store = LocalStore(home: fixture.scratch.appendingPathComponent("home", isDirectory: true))
    let created = fixture.root.appendingPathComponent("new", isDirectory: true)

    var journal = try SyncJournal(state: state, store: store)
    try journal.createDirectory("new")
    let nested = created.appendingPathComponent("deeper", isDirectory: true)
    try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
    for (folder, name) in [(created, "one.swift"), (nested, "two.swift")] {
      try writeSparsePlaceholder(
        folder.appendingPathComponent(name), blob: blobId(of: Data(name.utf8)), size: 100,
        executable: false)
    }
    try SyncJournal.recover(state: state, store: store)
    #expect(!FileManager.default.fileExists(atPath: created.path(percentEncoded: false)))
    #expect(!SyncJournal.requiresRecovery(for: state, store: store))

    var second = try SyncJournal(state: state, store: store)
    try second.createDirectory("new")
    let work = created.appendingPathComponent("mine.txt")
    try Data("work\n".utf8).write(to: work)
    #expect(throws: ClientError.self) { try SyncJournal.recover(state: state, store: store) }
    #expect(try Data(contentsOf: work) == Data("work\n".utf8))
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
