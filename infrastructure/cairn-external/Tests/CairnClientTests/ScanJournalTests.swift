import Foundation
import Testing

@testable import CairnExternalFramework

#if os(macOS)
  /// A restarted daemon resumes status from the scan an earlier one stored
  /// and the file-system events since, instead of walking the whole tree.
  /// What it answers must be exactly what a fresh walk would answer.
  @Suite("status journal")
  struct ScanJournalTests {
    private func store(_ fixture: SyncFixture) -> LocalStore {
      LocalStore(home: fixture.scratch.appendingPathComponent("home", isDirectory: true))
    }

    private func changed(_ workspace: Workspace) async throws -> [String: String] {
      var found: [String: String] = [:]
      for change in try await workspace.status().changes {
        switch change {
        case .added: found[change.path] = "added"
        case .modified: found[change.path] = "modified"
        case .deleted: found[change.path] = "deleted"
        }
      }
      return found
    }

    /// The same workspace served by a new daemon: a new actor over the same
    /// record and store, with nothing in memory.
    private func restarted(_ fixture: SyncFixture, api: HistoryApi) async -> Workspace {
      Workspace(
        api: api,
        cache: BlobCache(directory: fixture.scratch.appendingPathComponent("blobs", isDirectory: true)),
        state: await fixture.workspace.state(),
        store: store(fixture))
    }

    @Test func aRestartedDaemonSeesEditsMadeWhileItWasDown() async throws {
      let api = HistoryApi([
        1: ["a/one.txt": text("one\n"), "b/two.txt": text("two\n"), "c/three.txt": text("three\n")]
      ])
      let fixture = try makeWorkspace(
        api, base: 1,
        filled: ["a/one.txt": text("one\n"), "b/two.txt": text("two\n"), "c/three.txt": text("three\n")])
      defer { try? FileManager.default.removeItem(at: fixture.scratch) }

      try Data("edited before\n".utf8).write(to: fixture.root.appendingPathComponent("a/one.txt"))
      #expect(try await changed(fixture.workspace) == ["a/one.txt": "modified"])
      let journal = store(fixture).scanJournalFile(id: await fixture.workspace.state().id)
      #expect(FileManager.default.fileExists(atPath: journal.path(percentEncoded: false)))

      // Edits while no daemon runs, then a new daemon.
      try Data("edited while down\n".utf8).write(to: fixture.root.appendingPathComponent("b/two.txt"))
      try FileManager.default.removeItem(at: fixture.root.appendingPathComponent("c/three.txt"))
      try Data("new\n".utf8).write(to: fixture.root.appendingPathComponent("a/new.txt"))
      let next = await restarted(fixture, api: api)

      let expected = [
        "a/one.txt": "modified", "b/two.txt": "modified", "c/three.txt": "deleted",
        "a/new.txt": "added",
      ]
      #expect(try await changed(next) == expected)
      // And a third daemon, from the journal the second one stored.
      #expect(try await changed(await restarted(fixture, api: api)) == expected)
    }

    /// A stored scan of another base says nothing about this one.
    @Test func aJournalOfAnotherBaseIsNotUsed() async throws {
      let api = HistoryApi([1: ["a.txt": text("a\n")], 2: ["a.txt": text("a\n")]])
      let fixture = try makeWorkspace(api, base: 1, filled: ["a.txt": text("a\n")])
      defer { try? FileManager.default.removeItem(at: fixture.scratch) }
      let id = await fixture.workspace.state().id
      let journal = Workspace.ScanJournal(
        base: 2, eventId: 0, volume: "another", changes: ["a.txt": .deleted(path: "a.txt")],
        ignored: [])
      try store(fixture).save(journal, to: store(fixture).scanJournalFile(id: id))

      #expect(try await changed(fixture.workspace).isEmpty)
    }
  }
#endif
