//! The machine cache's indexed eviction, its budget, and what a workspace
//! leaves behind: eviction never drops what exists only here, an evicted
//! blob reads back whole, choosing victims costs what is evicted, and
//! unmounting frees the workspace's state.

import Foundation
import Testing

@testable import CairnExternalFramework

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#endif

/// Answers `blob(_:)` from memory and counts downloads.
private actor ServerBlobs: WorkspaceApi {
  private(set) var downloads = 0
  private var contents: [String: Data] = [:]

  func put(_ data: Data) -> String {
    let id = blobId(of: data)
    contents[id] = data
    return id
  }

  func get(_ path: String) async throws -> JSONValue { .null }
  func post(_ path: String, body: JSONValue) async throws -> JSONValue { .null }
  func postBytes(_ path: String, _ body: Data) async throws -> JSONValue { .null }
  func bytes(_ path: String) async throws -> Data { Data() }
  func blob(_ id: String) async throws -> Data {
    downloads += 1
    guard let data = contents[id] else { throw ClientError("no blob \(id)") }
    return data
  }
  func blobsPack(_ ids: [String]) async throws -> [Data]? { nil }
  func uploadMissing(_ files: [(blobId: String, path: URL)]) async throws -> Int { 0 }
  func main(repo: String) async throws -> UInt64 { 0 }
}

/// A Cairn home in a temporary folder with its blob store.
private final class Home {
  let store: LocalStore
  let cache: BlobCache
  let server = ServerBlobs()

  init() throws {
    let home = FileManager.default.temporaryDirectory
      .appendingPathComponent("cairn-eviction-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    store = LocalStore(home: home)
    cache = BlobCache(directory: store.blobsDirectory)
  }

  deinit {
    do {
      try FileManager.default.removeItem(at: store.home)
    } catch {
      Issue.record("remove temporary home: \(error)")
    }
  }

  /// A blob the server has, downloaded into the store, last used `hoursAgo`.
  func downloaded(_ seed: Int, size: Int = 1000, hoursAgo: Double) async throws -> String {
    var contents = Data("blob \(seed)\n".utf8)
    contents.append(Data(repeating: UInt8(seed % 251), count: max(0, size - contents.count)))
    let id = await server.put(contents)
    _ = try await cache.get(api: server, id: id)
    try age(cache.path(of: id), hoursAgo: hoursAgo)
    return id
  }

  func age(_ file: URL, hoursAgo: Double) throws {
    let used = Date().addingTimeInterval(-hoursAgo * 3600).timeIntervalSince1970
    var times = [timespec(tv_sec: Int(used), tv_nsec: 0), timespec(tv_sec: Int(used), tv_nsec: 0)]
    guard utimensat(AT_FDCWD, file.path(percentEncoded: false), &times, 0) == 0 else {
      throw ClientError("age \(file.lastPathComponent)")
    }
  }

  /// Journals every entry in the hour it was last used, as a home indexed
  /// after these uses would be.
  func reindex() {
    CacheIndex(store: store).rebuild(from: MachineCache(store: store, policy: CachePolicy()).survey())
  }

  func exists(_ id: String) -> Bool {
    FileManager.default.fileExists(atPath: cache.path(of: id).path(percentEncoded: false))
  }
}

/// A budget of `cap` bytes whatever the volume holds, with no free-space floor.
private func cap(_ bytes: UInt64) -> CachePolicy {
  CachePolicy(blobLimit: bytes, freeSpaceFloor: 0, budgetFraction: 0)
}

private func workspace(merge: MergeState? = nil) -> WorkspaceState {
  WorkspaceState(
    id: String(format: "%016x", UInt64.random(in: 1 ... .max)), repo: "tessera", root: "/nowhere",
    base: 1, merge: merge)
}

@Suite("indexed eviction of the machine cache")
struct CacheEvictionTests {

  @Test func theLeastRecentlyUsedGoFirstAndAnEvictedBlobReadsBackWhole() async throws {
    let home = try Home()
    var ids: [String] = []
    for seed in 0 ..< 6 {
      ids.append(try await home.downloaded(seed, hoursAgo: Double(10 - seed)))
    }
    home.reindex()
    let downloadsBefore = await home.server.downloads

    let outcome = MachineCache(store: home.store, policy: cap(3000)).maintain(workspaces: [])

    #expect(outcome.eviction.removed == 3)
    #expect(ids.prefix(3).allSatisfy { !home.exists($0) })
    #expect(ids.suffix(3).allSatisfy { home.exists($0) })
    #expect(CacheIndex(store: home.store).bytes() == 3000)

    let bytes = try await home.cache.get(api: home.server, id: ids[0])
    #expect(blobId(of: bytes) == ids[0])
    #expect(await home.server.downloads == downloadsBefore + 1)
    #expect(CacheIndex(store: home.store).bytes() == 4000)
  }

  @Test func evictionNeverDropsWhatExistsOnlyHereOrAConflictNeeds() async throws {
    let home = try Home()
    let old = try await home.downloaded(1, hoursAgo: 30)
    let conflicted = try await home.downloaded(2, hoursAgo: 40)
    // A link target made here: the server may not have it.
    let madeHere = try await home.cache.store(Data("made on this machine".utf8))
    try home.age(madeHere, hoursAgo: 50)
    // An edit in a workspace's folder is a file there, never a blob.
    let edit = home.store.workspacesDirectory
      .appendingPathComponent("abc.files/Sources/Edited.swift")
    try FileManager.default.createDirectory(
      at: edit.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("an unpushed edit".utf8).write(to: edit)
    home.reindex()

    let merge = MergeState(
      from: 1, conflicts: ["a.swift": Conflict(kind: .bothModified, ours: conflicted)])
    // Nothing may stay by the budget: only what must stay does.
    _ = MachineCache(store: home.store, policy: cap(0))
      .maintain(workspaces: [workspace(merge: merge)])

    #expect(!home.exists(old))
    #expect(home.exists(conflicted))
    #expect(FileManager.default.fileExists(atPath: madeHere.path(percentEncoded: false)))
    #expect(try Data(contentsOf: edit) == Data("an unpushed edit".utf8))
  }

  @Test func aBlobInUseIsNotEvicted() async throws {
    let home = try Home()
    let open = try await home.downloaded(1, hoursAgo: 20)
    home.reindex()
    let reader = try await home.cache.openForReading(api: home.server, id: open)
    defer { reader.close() }
    try home.age(home.cache.path(of: open), hoursAgo: 20)
    home.reindex()

    let outcome = MachineCache(store: home.store, policy: cap(0)).maintain(workspaces: [])

    #expect(outcome.eviction.kept == 1)
    #expect(home.exists(open))
  }

  @Test func choosingWhatToEvictReadsWhatIsEvictedNotTheWholeCache() async throws {
    let home = try Home()
    // Two thousand entries, all in the same old hour, and room for all but five.
    for seed in 0 ..< 2000 {
      _ = try await home.downloaded(seed, size: 100, hoursAgo: 5)
    }
    home.reindex()

    let outcome = MachineCache(store: home.store, policy: cap(1995 * 100)).maintain(workspaces: [])

    #expect(outcome.eviction.removed == 5)
    #expect(outcome.eviction.linesRead == 5)
  }

  @Test func aUseMovesAnEntryBehindEverythingOlder() async throws {
    let home = try Home()
    let first = try await home.downloaded(1, hoursAgo: 9)
    let second = try await home.downloaded(2, hoursAgo: 8)
    home.reindex()
    // `first` is used again: it is now the most recent, journaled this hour.
    try home.age(home.cache.path(of: first), hoursAgo: 1)
    _ = try await home.cache.get(api: home.server, id: first)

    _ = MachineCache(store: home.store, policy: cap(1000)).maintain(workspaces: [])

    #expect(home.exists(first))
    #expect(!home.exists(second))
  }

  @Test func theBudgetShrinksWithTheFreeSpace() {
    let policy = CachePolicy(blobLimit: 4 << 30, freeSpaceFloor: 0, budgetFraction: 0.2)
    // Plenty of room: the cap holds.
    #expect(policy.budget(cached: 1 << 30, available: 100 << 30) == 4 << 30)
    // A filling volume: a fifth of free space plus the cache.
    #expect(policy.budget(cached: 1 << 30, available: 4 << 30) == UInt64(Double(5 << 30) * 0.2))
    #expect(policy.bytesToFree(cached: 2 << 30, available: 3 << 30) == (2 << 30) - (1 << 30))
  }
}

@Suite("what a workspace keeps on the machine")
struct WorkspaceStateCleanupTests {

  @Test func unmountingFreesTheHashCacheAndTheLock() throws {
    let home = try Home()
    let id = "0123456789abcdef"
    let row = CachedFileHash(
      path: "Sources/A.swift", length: 1, seconds: 1, nanoseconds: 0, inode: 1,
      changedSeconds: 1, changedNanoseconds: 0, mode: 0o644,
      blobId: blobId(of: Data("a".utf8)))
    try home.store.saveFileHashes(id: id, root: "/work", relative: [row.path: row])
    try Data().write(to: home.store.workspaceLockFile(id: id))

    let freed = home.store.removeDerivedState(id: id, includingLock: true)

    #expect(freed > 0)
    #expect(!FileManager.default.fileExists(atPath: home.store.hashesFile(id: id).path))
    #expect(!FileManager.default.fileExists(atPath: home.store.workspaceLockFile(id: id).path))
  }

  @Test func theHashCacheKeepsItsRootOnceAndReadsBackByEitherKey() throws {
    let home = try Home()
    let root = "/Users/someone/Library/Group Containers/example/Cairn/workspaces/0123.files"
    var rows: [String: CachedFileHash] = [:]
    for index in 0 ..< 500 {
      let path = "apps/harmony-swift/App/Sources/Feature\(index)/View\(index).swift"
      rows[path] = CachedFileHash(
        path: path, length: UInt64(index), seconds: 1_700_000_000, nanoseconds: 5, inode: UInt64(index),
        changedSeconds: 1_700_000_001, changedNanoseconds: 6, mode: 0o644,
        blobId: blobId(of: Data("\(index)".utf8)))
    }
    try home.store.saveFileHashes(id: "rooted", root: root, relative: rows)
    let absolute = Dictionary(uniqueKeysWithValues: rows.values.map { row in
      var row = row
      row.path = root + "/" + row.path
      return (row.path, row)
    })
    try home.store.saveFileHashes(id: "absolute", absolute)

    // In memory a row's own path is empty: its key is the path.
    let inMemory = rows.mapValues { row in
      var row = row
      row.path = ""
      return row
    }
    #expect(home.store.loadFileHashes(id: "rooted", root: root) == inMemory)
    #expect(home.store.loadFileHashes(id: "rooted") == absolute)
    // A workspace whose folder moved keeps nothing stale.
    #expect(home.store.loadFileHashes(id: "rooted", root: "/elsewhere").isEmpty)
    // Older files still read, by their new relative keys.
    #expect(home.store.loadFileHashes(id: "absolute", root: root) == inMemory)
    let rootedSize = try #require(statusOf(home.store.hashesFile(id: "rooted"))?.size)
    let absoluteSize = try #require(statusOf(home.store.hashesFile(id: "absolute"))?.size)
    #expect(rootedSize < absoluteSize)
  }

  @Test func theDaemonLogIsRotatedOnceItIsOverItsLimit() throws {
    let home = try Home()
    let log = home.store.home.appendingPathComponent("daemon.log")
    try Data("small\n".utf8).write(to: log)
    #expect(!Control.rotateDaemonLog(home: home.store.home, reopenOutput: false))

    try Data(count: Int(Control.daemonLogLimit) + 1).write(to: log)
    #expect(Control.rotateDaemonLog(home: home.store.home, reopenOutput: false))
    #expect(!FileManager.default.fileExists(atPath: log.path))
    #expect(FileManager.default.fileExists(atPath: log.path + ".1"))
  }

  @Test func leftoversOfDeadDownloadsAreRemovedWithoutWalkingTheStore() async throws {
    let home = try Home()
    let partial = BlobCache.partialDirectory(in: home.store.blobsDirectory)
    try FileManager.default.createDirectory(at: partial, withIntermediateDirectories: true)
    let stale = partial.appendingPathComponent("\(String(repeating: "a", count: 64)).99.1.part")
    let running = partial.appendingPathComponent("\(String(repeating: "b", count: 64)).98.1.part")
    try Data(count: 10).write(to: stale)
    try Data(count: 10).write(to: running)
    try home.age(stale, hoursAgo: 3)

    let outcome = MachineCache(store: home.store, policy: cap(.max)).maintain(workspaces: [])

    #expect(outcome.removedStrayFiles == 1)
    #expect(!FileManager.default.fileExists(atPath: stale.path))
    #expect(FileManager.default.fileExists(atPath: running.path))
  }
}

/// Controls one deliberately unfinished snapshot fetch.
private actor SnapshotFetchGate {
  private(set) var invocations = 0
  private(set) var started = false
  private var released = false

  func start() {
    invocations += 1
    started = true
  }

  func waitForRelease() async throws {
    while !released {
      try await Task.sleep(nanoseconds: 1_000_000)
    }
  }

  func release() {
    released = true
  }
}

/// A blob server whose one answer stays unfinished until the test releases it.
private actor BlockingBlobServer: WorkspaceApi {
  private let gate = SnapshotFetchGate()
  private let answer: Data

  init(answer: Data) {
    self.answer = answer
  }

  func invocations() async -> Int { await gate.invocations }
  func started() async -> Bool { await gate.started }

  func release() async {
    await gate.release()
  }

  func get(_ path: String) async throws -> JSONValue { .null }
  func post(_ path: String, body: JSONValue) async throws -> JSONValue { .null }
  func postBytes(_ path: String, _ body: Data) async throws -> JSONValue { .null }
  func bytes(_ path: String) async throws -> Data { Data() }
  func blob(_ id: String) async throws -> Data {
    await gate.start()
    try await gate.waitForRelease()
    return answer
  }
  func blobsPack(_ ids: [String]) async throws -> [Data]? { nil }
  func uploadMissing(_ files: [(blobId: String, path: URL)]) async throws -> Int { 0 }
  func main(repo: String) async throws -> UInt64 { 0 }
}

@Suite("daemon-wide immutable snapshot fetches")
struct SharedSnapshotFetchTests {
  @Test func leastRecentlyUsedImmutableAnswersEvictBeyondTheDaemonMemoryBound() {
    let cache = SharedSnapshotItems(retainedRowLimit: 4)
    let row = SnapshotFile(path: "dir/file.txt", blob: blobId(of: Data("contents".utf8)), executable: false)
    for path in ["a", "b", "c", "d"] {
      cache.store([row], scope: "scope", repo: "repo", sequence: 1, path: path)
    }
    cache.storeSnapshot(
      Snapshot(items: [row]), scope: "scope", repo: "repo", sequence: 1, path: "c")

    // Uses protect `d` and `a` even though they were stored first; the two
    // coldest answers leave when `e` crosses the four-row bound.
    #expect(cache.items(scope: "scope", repo: "repo", sequence: 1, path: "d") != nil)
    #expect(cache.items(scope: "scope", repo: "repo", sequence: 1, path: "a") != nil)
    cache.store([row], scope: "scope", repo: "repo", sequence: 1, path: "e")

    #expect(cache.items(scope: "scope", repo: "repo", sequence: 1, path: "b") == nil)
    #expect(cache.snapshot(scope: "scope", repo: "repo", sequence: 1, path: "c") == nil)
    #expect(cache.items(scope: "scope", repo: "repo", sequence: 1, path: "c") == nil)
    for path in ["a", "d", "e"] {
      #expect(cache.items(scope: "scope", repo: "repo", sequence: 1, path: path) != nil)
    }
    #expect(cache.retainedRowCount == 3)
  }

  @Test func aCancelledBlobCallerNeitherAbandonsNorDuplicatesTheSharedDownload() async throws {
    let home = try Home()
    let answer = Data("the blob every reader is waiting for".utf8)
    let server = BlockingBlobServer(answer: answer)
    let cache = home.cache
    let id = blobId(of: answer)
    let first = Task { @Sendable in
      try await cache.get(api: server, id: id)
    }
    var started = false
    for _ in 0..<1_000 {
      if await server.started() {
        started = true
        break
      }
      try await Task.sleep(nanoseconds: 1_000_000)
    }
    #expect(started)

    first.cancel()
    let second = Task { @Sendable in
      try await cache.get(api: server, id: id)
    }
    #expect(await server.invocations() == 1)
    await server.release()

    #expect(try await second.value == answer)
    #expect(await server.invocations() == 1)
    #expect(try await home.cache.get(api: server, id: id) == answer)
    #expect(await server.invocations() == 1)
  }

  @Test func concurrentWorkspacesShareOneInFlightFetchEvenAfterACallerLeaves() async throws {
    let scope = "shared-fetch-\(UUID().uuidString)"
    let expected = [SnapshotFile(path: "dir/file.txt", blob: blobId(of: Data("contents".utf8)), executable: false)]
    let gate = SnapshotFetchGate()
    let operation: @Sendable () async throws -> [SnapshotFile] = {
      await gate.start()
      try await gate.waitForRelease()
      return expected
    }
    let first = Task { @Sendable in
      try await SharedSnapshotItems.shared.fetch(
        scope: scope, repo: "repo", sequence: 1, path: "", operation: operation)
    }
    var started = false
    for _ in 0..<1_000 {
      if await gate.started {
        started = true
        break
      }
      try await Task.sleep(nanoseconds: 1_000_000)
    }
    #expect(started)

    // The first caller going away (a timeout or command cancellation) is not
    // a reason to abandon immutable work every other workspace is waiting for.
    first.cancel()
    let second = Task { @Sendable in
      try await SharedSnapshotItems.shared.fetch(
        scope: scope, repo: "repo", sequence: 1, path: "", operation: operation)
    }
    await gate.release()

    #expect(try await second.value == expected)
    #expect(await gate.invocations == 1)
  }

  @Test func concurrentWorkspacesShareOneSnapshotIndexConstruction() async throws {
    let scope = "shared-index-\(UUID().uuidString)"
    let items = [SnapshotFile(path: "dir/file.txt", blob: blobId(of: Data("contents".utf8)), executable: false)]
    let gate = SnapshotFetchGate()
    let operation: @Sendable () async throws -> Snapshot = {
      await gate.start()
      try await gate.waitForRelease()
      return Snapshot(items: items)
    }
    let first = Task { @Sendable in
      try await SharedSnapshotItems.shared.fetchSnapshot(
        scope: scope, repo: "repo", sequence: 1, path: "", operation: operation)
    }
    var started = false
    for _ in 0..<1_000 {
      if await gate.started {
        started = true
        break
      }
      try await Task.sleep(nanoseconds: 1_000_000)
    }
    #expect(started)
    let second = Task { @Sendable in
      try await SharedSnapshotItems.shared.fetchSnapshot(
        scope: scope, repo: "repo", sequence: 1, path: "", operation: operation)
    }
    await gate.release()

    let firstSnapshot = try await first.value
    let secondSnapshot = try await second.value
    #expect(firstSnapshot.count == secondSnapshot.count)
    #expect(await gate.invocations == 1)
  }
}
