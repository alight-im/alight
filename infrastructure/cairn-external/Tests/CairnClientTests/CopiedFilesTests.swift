import Foundation
import Testing

@testable import CairnExternalFramework

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#endif

/// Files copied into a plain-folder workspace are the user's work, however
/// they arrive: into a folder never fetched, over a placeholder with their
/// old modification time, or carrying Cairn's placeholder marker copied from
/// another workspace. Status and push see them, and nothing Cairn does to
/// placeholders (fetch, sync) touches them.
@Suite("copied files")
struct CopiedFilesTests {
  private let base = "base contents\n"
  private let mine = "my work, copied in\n"

  /// A workspace at 1 with `app` fetched (holding a placeholder of
  /// `app/p.txt`) and `lib` unfetched (an empty folder marked unfilled),
  /// as a plain-folder workspace leaves them.
  private func workspace() throws -> (HistoryApi, SyncFixture) {
    let api = HistoryApi([
      1: ["app/a.txt": text("a\n"), "app/p.txt": text(base), "lib/b.txt": text("b\n")]
    ])
    let fixture = try makeWorkspace(api, base: 1, filled: ["app/a.txt": text("a\n")])
    let placeholder = fixture.root.appendingPathComponent("app/p.txt")
    try writeSparsePlaceholder(
      placeholder, blob: blobId(of: Data(base.utf8)), size: UInt64(base.utf8.count),
      executable: false)
    let lib = fixture.root.appendingPathComponent("lib", isDirectory: true)
    try FileManager.default.createDirectory(at: lib, withIntermediateDirectories: false)
    try setXattr(lib, BackingAttributes.unfilled, Data("lib".utf8))
    return (api, fixture)
  }

  /// Writes `contents` over the file at `url` in place, as `cp` into an
  /// existing file does (same inode, its attributes kept), then sets its
  /// modification time back, as `cp -p` does.
  private func overwriteKeepingTime(_ url: URL, _ contents: String) throws {
    let handle = try FileHandle(forWritingTo: url)
    try handle.truncate(atOffset: 0)
    try handle.write(contentsOf: Data(contents.utf8))
    try handle.close()
    try FileManager.default.setAttributes(
      [.modificationDate: Date(timeIntervalSince1970: 1_600_000_000)], ofItemAtPath: url.path)
  }

  private func changedPaths(_ fixture: SyncFixture) async throws -> [String: String] {
    var found: [String: String] = [:]
    for change in try await fixture.workspace.status().changes {
      switch change {
      case .added: found[change.path] = "added"
      case .modified: found[change.path] = "modified"
      case .deleted: found[change.path] = "deleted"
      }
    }
    return found
  }

  @Test func aFileCopiedIntoAnUnfetchedFolderIsAdded() async throws {
    let (api, fixture) = try workspace()
    defer { try? FileManager.default.removeItem(at: fixture.scratch) }
    try Data(mine.utf8).write(to: fixture.root.appendingPathComponent("lib/new.txt"))

    #expect(try await changedPaths(fixture)["lib/new.txt"] == "added")
    _ = try await fixture.workspace.push(title: "t")
    #expect(await api.pushed().contains { $0["path"]?.string == "lib/new.txt" })
  }

  @Test func aPlaceholderOverwrittenWithItsTimeKeptIsModified() async throws {
    let (_, fixture) = try workspace()
    defer { try? FileManager.default.removeItem(at: fixture.scratch) }
    let placeholder = fixture.root.appendingPathComponent("app/p.txt")
    // Scanned once as a placeholder, so a cached answer exists to go stale.
    #expect(try await changedPaths(fixture)["app/p.txt"] == nil)

    try overwriteKeepingTime(placeholder, mine)

    #expect(try await changedPaths(fixture)["app/p.txt"] == "modified")
  }

  @Test func aFileArrivingWithTheMarkerOfAnotherWorkspaceIsAdded() async throws {
    let (_, fixture) = try workspace()
    defer { try? FileManager.default.removeItem(at: fixture.scratch) }
    let copied = fixture.root.appendingPathComponent("app/copied.txt")
    try Data(mine.utf8).write(to: copied)
    try setXattr(copied, BackingAttributes.blob, Data(blobId(of: Data("other".utf8)).utf8))

    #expect(try await changedPaths(fixture)["app/copied.txt"] == "added")
  }

  @Test func placeholderAppearsAtomicallyWithItsMarker() async throws {
    let scratch = FileManager.default.temporaryDirectory
      .appendingPathComponent("placeholder-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: scratch) }
    let file = scratch.appendingPathComponent("p.txt")
    let blob = blobId(of: Data(base.utf8))
    try writeSparsePlaceholder(file, blob: blob, size: UInt64(base.utf8.count), executable: false)

    let metadata = try FileStat.lookup(file)
    #expect(metadata != nil)
    #expect(isPlaceholder(file, metadata!))
    #expect(getXattr(file, BackingAttributes.blob).flatMap { String(data: $0, encoding: .utf8) } == blob)
    #expect((listDirectory(scratch) ?? []).allSatisfy { !$0.hasSuffix(".cairn-tmp") })
    #expect(throws: (any Error).self) {
      try writeSparsePlaceholder(file, blob: blob, size: UInt64(base.utf8.count), executable: false)
    }
  }

  @Test func fetchNeverOverwritesAMarkedFileHoldingWork() async throws {
    let (_, fixture) = try workspace()
    defer { try? FileManager.default.removeItem(at: fixture.scratch) }
    let placeholder = fixture.root.appendingPathComponent("app/p.txt")
    try overwriteKeepingTime(placeholder, mine)

    _ = try await fixture.workspace.hydratePlainFolderFiles(only: ["app"])

    #expect(try read(placeholder) == mine)
    #expect(try await changedPaths(fixture)["app/p.txt"] == "modified")
  }

  @Test func fetchStillFillsRealPlaceholders() async throws {
    let (_, fixture) = try workspace()
    defer { try? FileManager.default.removeItem(at: fixture.scratch) }

    _ = try await fixture.workspace.hydratePlainFolderFiles(only: ["app"])

    #expect(try read(fixture.root.appendingPathComponent("app/p.txt")) == base)
    #expect(try await changedPaths(fixture).isEmpty)
  }

  /// A placeholder whose size was written out as NUL bytes, its marker
  /// kept (a copy across file systems did that), holds nothing of anyone's:
  /// it is no change, it becomes a placeholder again, and fetch fills it.
  @Test func aZeroFilledPlaceholderIsNoChangeAndFillsAgain() async throws {
    let (_, fixture) = try workspace()
    defer { try? FileManager.default.removeItem(at: fixture.scratch) }
    let placeholder = fixture.root.appendingPathComponent("app/p.txt")
    let handle = try FileHandle(forWritingTo: placeholder)
    try handle.write(contentsOf: Data(repeating: 0, count: base.utf8.count))
    try handle.close()
    let written = try #require(try FileStat.lookup(placeholder))
    #expect(written.allocatedBytes > 0)

    #expect(try await changedPaths(fixture).isEmpty)
    let after = try #require(try FileStat.lookup(placeholder))
    #expect(isPlaceholder(placeholder, after))

    _ = try await fixture.workspace.hydratePlainFolderFiles(only: ["app"])
    #expect(try read(placeholder) == base)
    #expect(try await changedPaths(fixture).isEmpty)
  }

  /// NUL bytes the user wrote are still the user's: without a marker they
  /// are an ordinary new file.
  @Test func aZeroFilledFileWithoutAMarkerIsAdded() async throws {
    let (_, fixture) = try workspace()
    defer { try? FileManager.default.removeItem(at: fixture.scratch) }
    try Data(repeating: 0, count: 64).write(to: fixture.root.appendingPathComponent("app/zeros.bin"))

    #expect(try await changedPaths(fixture)["app/zeros.bin"] == "added")
  }
}

/// A fetch that does not finish (its command killed or timed out, a
/// download failing) is never mistaken for one that did: status says
/// files may still read as zeros until a fetch completes.
@Suite("unfinished fetch")
struct UnfinishedFetchTests {
  @Test func aFailedFetchShowsInStatusUntilAFetchFinishes() async throws {
    let api = HistoryApi([1: ["app/a.txt": text("a\n"), "app/p.txt": text("real\n")]])
    let fixture = try makeWorkspace(api, base: 1, filled: ["app/a.txt": text("a\n")])
    defer { try? FileManager.default.removeItem(at: fixture.scratch) }
    let placeholder = fixture.root.appendingPathComponent("app/p.txt")
    // A placeholder whose blob the server cannot give: the download fails.
    try writeSparsePlaceholder(
      placeholder, blob: blobId(of: Data("unavailable".utf8)), size: 11, executable: false)

    await #expect(throws: (any Error).self) {
      _ = try await fixture.workspace.hydratePlainFolderFiles(only: ["app"])
    }
    let warned = try await fixture.workspace.status().warnings
    #expect(warned.contains { $0.contains("app") && $0.contains("did not finish") })

    // The placeholder made right, the next fetch finishes and clears it.
    try FileManager.default.removeItem(at: placeholder)
    try writeSparsePlaceholder(
      placeholder, blob: blobId(of: Data("real\n".utf8)), size: 5, executable: false)
    _ = try await fixture.workspace.hydratePlainFolderFiles(only: ["app"])
    #expect(try await fixture.workspace.status().warnings.allSatisfy { !$0.contains("did not finish") })
    #expect(try read(placeholder) == "real\n")
  }
}
