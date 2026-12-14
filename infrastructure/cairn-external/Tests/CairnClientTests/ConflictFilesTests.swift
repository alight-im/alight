import CairnMerge
import Foundation
import Testing

@testable import CairnExternalFramework

/// Conflicts written into the files the way git leaves them, resolved by
/// editing: diff3 markers in text, `path~ours` / `path~theirs` beside
/// anything else, push refusing while either remains, one-shot sides, an
/// exact abort, and resolutions replayed (rerere).
@Suite("conflicts as files")
struct ConflictFilesTests {
  private let base = "1\n2\n3\n"
  private let mainText = "1\nmain\n3\n"
  private let mine = "1\nmine\n3\n"

  /// A workspace at 1 holding `mine` in a.txt, main at 2 with `mainText`.
  private func conflicted(home: URL? = nil) async throws -> (HistoryApi, SyncFixture) {
    let api = HistoryApi([1: ["a.txt": text(base)], 2: ["a.txt": text(mainText)]])
    let fixture = try makeWorkspace(api, base: 1, filled: ["a.txt": text(mine)], home: home)
    return (api, fixture)
  }

  private func exists(_ fixture: SyncFixture, _ path: String) -> Bool {
    FileManager.default.fileExists(atPath: fixture.root.appendingPathComponent(path).path(percentEncoded: false))
  }

  @Test func preferMainResolvesPendingAndNewConflictsWithoutDiscardingCleanEdits() async throws {
    let first = ["pending": text(base), "new": text(base), "clean": text(base)]
    var second = first
    second["pending"] = text(mainText)
    var third = second
    third["new"] = text(mainText)
    third["clean"] = text("remote\n2\n3\n")
    let api = HistoryApi([1: first, 2: second, 3: third])
    await api.setReportedMain(2)
    let fixture = try makeWorkspace(api, base: 1, filled: [
      "pending": text(mine), "new": text(mine), "clean": text("1\n2\nlocal\n"), "extra": text(mine),
    ])
    defer { try? FileManager.default.removeItem(at: fixture.scratch) }
    _ = try await fixture.workspace.sync()
    #expect(fixture.workspace.conflicts(only: []).map(\.path) == ["pending"])
    await api.setReportedMain(3)
    let result = try await fixture.workspace.sync(takeTheirs: true)
    #expect(Set(result["resolved"]?.array?.compactMap(\.string) ?? []) == ["pending", "new"])
    for path in ["pending", "new"] {
      #expect(try read(fixture.root.appendingPathComponent(path)) == mainText)
    }
    #expect(try read(fixture.root.appendingPathComponent("clean")) == "remote\n2\nlocal\n")
    #expect(try read(fixture.root.appendingPathComponent("extra")) == mine)
    let status = try await fixture.workspace.status()
    #expect(status.base == 3 && status.conflicts.isEmpty)
    #expect(Set(status.changes.map(\.path)) == ["clean", "extra"])
  }

  @Test func preferMainRestoresModesLinksAndDeletionsWithoutSideFiles() async throws {
    let api = HistoryApi([
      1: ["gone": text(base), "restored": text(base), "link": text(base)],
      2: ["restored": FakeFile(bytes: Data(mainText.utf8), executable: true), "link": link("destination"),
          "asset": FakeFile(bytes: Data([0, 7]))],
    ])
    let fixture = try makeWorkspace(api, base: 1, filled: [
      "gone": text(mine), "link": text(mine), "asset": FakeFile(bytes: Data([0, 9])),
    ])
    defer { try? FileManager.default.removeItem(at: fixture.scratch) }
    _ = try await fixture.workspace.sync(takeTheirs: true)
    let root = fixture.root
    #expect(await api.offeredUploads.isEmpty)
    #expect(!exists(fixture, "gone"))
    #expect(try read(root.appendingPathComponent("restored")) == mainText)
    #expect(try FileStat.lookup(root.appendingPathComponent("restored"))?.isExecutable == true)
    #expect(try FileManager.default.destinationOfSymbolicLink(atPath: root.appendingPathComponent("link").path) == "destination")
    #expect(try Data(contentsOf: root.appendingPathComponent("asset")) == Data([0, 7]))
    #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).allSatisfy { !$0.contains("~") })
    #expect(fixture.workspace.conflicts(only: []).isEmpty)
  }

  @Test func preferMainAtCurrentBaseKeepsManualResolution() async throws {
    let (_, fixture) = try await conflicted()
    defer { try? FileManager.default.removeItem(at: fixture.scratch) }
    _ = try await fixture.workspace.sync()
    let file = fixture.root.appendingPathComponent("a.txt")
    try Data("chosen\n".utf8).write(to: file)
    _ = try await fixture.workspace.sync(takeTheirs: true)
    #expect(try read(file) == "chosen\n")
    #expect(fixture.workspace.conflicts(only: []).isEmpty)
  }

  @Test func takingCachedMainDoesNotAskForItsDirectoryAgain() async throws {
    let (api, fixture) = try await conflicted()
    defer { try? FileManager.default.removeItem(at: fixture.scratch) }
    _ = try await fixture.workspace.sync()
    let before = await api.treeReads
    _ = try await fixture.workspace.takeSide(only: [], theirs: true)
    #expect(await api.treeReads == before)
    #expect(try read(fixture.root.appendingPathComponent("a.txt")) == mainText)
  }

  @Test func failedCheckoutPreservesBothSidesAndTheObstructingDirectory() async throws {
    let api = HistoryApi([1: [:], 2: ["asset": FakeFile(bytes: Data([0, 1]))]])
    let fixture = try makeWorkspace(api, base: 1, filled: ["asset": FakeFile(bytes: Data([0, 2]))])
    defer { try? FileManager.default.removeItem(at: fixture.scratch) }
    _ = try await fixture.workspace.sync()
    let file = fixture.root.appendingPathComponent("asset")
    try FileManager.default.removeItem(at: file)
    try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
    try Data("keep".utf8).write(to: file.appendingPathComponent("child"))
    await #expect(throws: ClientError.self) {
      _ = try await fixture.workspace.takeSide(only: [], theirs: true)
    }
    #expect(exists(fixture, "asset~ours") && exists(fixture, "asset~theirs"))
    #expect(try read(file.appendingPathComponent("child")) == "keep")
    #expect(fixture.workspace.conflicts(only: []).map(\.path) == ["asset"])
  }

  @Test func aTextConflictHoldsTheMarkersAThreeWayMergeGives() async throws {
    let (_, fixture) = try await conflicted()
    defer { try? FileManager.default.removeItem(at: fixture.scratch) }

    let result = try await fixture.workspace.sync()
    #expect(result["conflicts"]?.array?.count == 1)

    let expected = threeWay(
      base: Data(base.utf8), main: Data(mainText.utf8), ours: Data(mine.utf8),
      labels: MergeLabels(main: "main (seq 2)", base: "base", ours: "your change"))
    guard case .conflict(let marked?) = expected else {
      Issue.record("the inputs should conflict")
      return
    }
    #expect(try Data(contentsOf: fixture.root.appendingPathComponent("a.txt")) == marked)
    let status = StatusText.render(try await fixture.workspace.status())
    #expect(status.contains("both modified:") && status.contains("a.txt"))
    #expect(status.contains("conflict markers"))
  }

  @Test func pushRefusesWhileMarkersRemainThenTakesTheEditedFile() async throws {
    let (api, fixture) = try await conflicted()
    defer { try? FileManager.default.removeItem(at: fixture.scratch) }
    _ = try? await fixture.workspace.sync()

    await #expect(throws: ClientError.self) {
      _ = try await fixture.workspace.push(title: "t")
    }
    try Data("1\nmain and mine\n3\n".utf8).write(to: fixture.root.appendingPathComponent("a.txt"))
    _ = try await fixture.workspace.push(title: "t")

    let pushed = await api.pushed()
    #expect(pushed.first?["blob"]?.string == blobId(of: Data("1\nmain and mine\n3\n".utf8)))
    #expect(try await fixture.workspace.status().conflicts.isEmpty)
  }

  @Test func aBinaryConflictKeepsBothSidesBesideTheFile() async throws {
    let api = HistoryApi([
      1: ["image.bin": FakeFile(bytes: Data([0, 1]))],
      2: ["image.bin": FakeFile(bytes: Data([0, 2]))],
    ])
    let fixture = try makeWorkspace(api, base: 1, filled: ["image.bin": FakeFile(bytes: Data([0, 3]))])
    defer { try? FileManager.default.removeItem(at: fixture.scratch) }
    _ = try? await fixture.workspace.sync()

    let root = fixture.root
    #expect(try Data(contentsOf: root.appendingPathComponent("image.bin~ours")) == Data([0, 3]))
    #expect(try Data(contentsOf: root.appendingPathComponent("image.bin~theirs")) == Data([0, 2]))
    #expect(try Data(contentsOf: root.appendingPathComponent("image.bin")) == Data([0, 3]))
    let status = try await fixture.workspace.status()
    // The side files are the conflict, not changes to push.
    #expect(!status.changes.contains { $0.path.contains("~") })
    await #expect(throws: ClientError.self) { _ = try await fixture.workspace.push(title: "t") }

    try Data([0, 2, 3]).write(to: root.appendingPathComponent("image.bin"))
    try FileManager.default.removeItem(at: root.appendingPathComponent("image.bin~ours"))
    try FileManager.default.removeItem(at: root.appendingPathComponent("image.bin~theirs"))
    _ = try await fixture.workspace.push(title: "t")
    #expect(await api.pushed().first?["blob"]?.string == blobId(of: Data([0, 2, 3])))
  }

  @Test func anEditMainDeletedKeepsTheEditAndItsSideFile() async throws {
    let api = HistoryApi([1: ["a.txt": text(base)], 2: [:]])
    let fixture = try makeWorkspace(api, base: 1, filled: ["a.txt": text(mine)])
    defer { try? FileManager.default.removeItem(at: fixture.scratch) }
    _ = try? await fixture.workspace.sync()

    #expect(try read(fixture.root.appendingPathComponent("a.txt")) == mine)
    #expect(try read(fixture.root.appendingPathComponent("a.txt~ours")) == mine)
    #expect(!exists(fixture, "a.txt~theirs"))
    let status = StatusText.render(try await fixture.workspace.status())
    #expect(status.contains("deleted by them:") && status.contains("a.txt~ours"))
  }

  @Test func takingASideWritesItAndEndsTheConflict() async throws {
    let (_, fixture) = try await conflicted()
    defer { try? FileManager.default.removeItem(at: fixture.scratch) }
    _ = try? await fixture.workspace.sync()

    _ = try await fixture.workspace.takeSide(only: ["a.txt"], theirs: true)

    #expect(try read(fixture.root.appendingPathComponent("a.txt")) == mainText)
    #expect(try await fixture.workspace.status().conflicts.isEmpty)
  }

  @Test func abortPutsBackExactlyWhatWasThereBeforeTheSync() async throws {
    let api = HistoryApi([
      1: ["a.txt": text(base), "b.txt": text("b\n"), "image.bin": FakeFile(bytes: Data([0, 1]))],
      2: ["a.txt": text(mainText), "b.txt": text("B\n"), "image.bin": FakeFile(bytes: Data([0, 2]))],
    ])
    let fixture = try makeWorkspace(
      api, base: 1,
      filled: ["a.txt": text(mine), "b.txt": text("b\n"), "image.bin": FakeFile(bytes: Data([0, 3]))])
    defer { try? FileManager.default.removeItem(at: fixture.scratch) }
    func snapshot() throws -> [String: Data] {
      var files: [String: Data] = [:]
      for name in try FileManager.default.contentsOfDirectory(atPath: fixture.root.path(percentEncoded: false)) {
        files[name] = try Data(contentsOf: fixture.root.appendingPathComponent(name))
      }
      return files
    }
    let before = try snapshot()
    _ = try? await fixture.workspace.sync()
    #expect(try snapshot() != before)

    _ = try await fixture.workspace.abortSync()

    #expect(try snapshot() == before)
    #expect(await fixture.workspace.state().base == 1)
    #expect(await fixture.workspace.state().merge == nil)
  }

  @Test func aResolvedHunkIsResolvedTheSameWayWhenItComesBack() async throws {
    let home = FileManager.default.temporaryDirectory
      .appendingPathComponent("cairn-rerere-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: home) }
    let (_, first) = try await conflicted(home: home)
    defer { try? FileManager.default.removeItem(at: first.scratch) }
    _ = try? await first.workspace.sync()
    try Data("1\nmain and mine\n3\n".utf8).write(to: first.root.appendingPathComponent("a.txt"))
    _ = try await first.workspace.push(title: "t")

    // The same conflict in another workspace on this machine.
    let (_, second) = try await conflicted(home: home)
    defer { try? FileManager.default.removeItem(at: second.scratch) }
    let result = try await second.workspace.sync()

    #expect((result["conflicts"]?.array ?? []).isEmpty)
    #expect(try read(second.root.appendingPathComponent("a.txt")) == "1\nmain and mine\n3\n")
  }

  @Test func aRevertPlanIsWrittenAsEditsAndConflictsAndPushedWithItsOrigin() async throws {
    let api = HistoryApi([
      1: ["a.txt": text(base), "b.txt": text("b\n")],
      2: ["a.txt": text(mainText), "b.txt": text("b\n")],
    ])
    let fixture = try makeWorkspace(
      api, base: 2, filled: ["a.txt": text(mainText), "b.txt": text("b\n")])
    defer { try? FileManager.default.removeItem(at: fixture.scratch) }
    let reverted = blobId(of: Data("B\n".utf8))
    _ = try await fixture.workspace.cache.store(Data("B\n".utf8))
    let plan: JSONValue = .object([
      "direction": .string("revert"),
      "sequences": .array([.number(5)]),
      "changesets": .array([.number(40)]),
      "title": .string("Revert: something"),
      "onto": .number(2),
      "ops": .array([
        .object(["op": .string("put"), "path": .string("b.txt"), "blob": .string(reverted), "executable": .bool(false)])
      ]),
      "conflicts": .array([
        .object([
          "path": .string("a.txt"), "kind": .string("content"),
          "base": .string(blobId(of: Data(base.utf8))),
          "main": .string(blobId(of: Data(mainText.utf8))),
          "ours": .string(blobId(of: Data(mine.utf8))),
        ])
      ]),
      "moves": .array([]),
    ])
    _ = try await fixture.workspace.cache.store(Data(mine.utf8))

    let applied = try await fixture.workspace.applyRevert(plan)

    #expect(applied["conflicts"]?.array?.count == 1)
    #expect(try read(fixture.root.appendingPathComponent("b.txt")) == "B\n")
    let marked = try read(fixture.root.appendingPathComponent("a.txt"))
    #expect(marked.contains("<<<<<<< main (seq 2)") && marked.contains(">>>>>>> revert of 5"))
    try Data("1\nresolved\n3\n".utf8).write(to: fixture.root.appendingPathComponent("a.txt"))
    _ = try await fixture.workspace.push()

    let body = try #require(await api.pushedBody)
    #expect(body["title"]?.string == "Revert: something")
    #expect(body["origin"]?["sequences"]?.array?.first?.unsignedInteger == 5)
    #expect(await fixture.workspace.state().origin == nil)
  }
}
