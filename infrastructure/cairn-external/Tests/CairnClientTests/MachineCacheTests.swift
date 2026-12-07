//! The machine cache's policy: which snapshot lists and blobs a trim
//! removes, what it must keep, and the sizes `cairn cache limit` reads.

import Foundation
import Testing

@testable import CairnExternalFramework

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#endif

/// A Cairn home in a temporary folder, removed when the test ends.
private struct TemporaryHome: ~Copyable {
  let store: LocalStore

  init() throws {
    let home = FileManager.default.temporaryDirectory
      .appendingPathComponent("cairn-cache-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    store = LocalStore(home: home)
  }

  deinit {
    do {
      try FileManager.default.removeItem(at: store.home)
    } catch {
      Issue.record("remove temporary home: \(error)")
    }
  }

  /// A blob of `size` bytes last used `age` seconds ago.
  @discardableResult
  func blob(_ seed: Int, size: Int, age: TimeInterval) throws -> String {
    var contents = Data("blob \(seed)".utf8)
    contents.append(Data(repeating: 7, count: max(0, size - contents.count)))
    let id = blobId(of: contents)
    let file = BlobCache.path(of: id, in: store.blobsDirectory)
    try FileManager.default.createDirectory(
      at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try contents.write(to: file)
    let used = Date().addingTimeInterval(-age).timeIntervalSince1970
    var times = [
      timespec(tv_sec: Int(used), tv_nsec: 0),
      timespec(tv_sec: Int(used), tv_nsec: 0),
    ]
    #expect(utimensat(AT_FDCWD, file.path(percentEncoded: false), &times, 0) == 0)
    return id
  }

  func snapshot(_ repo: String, _ sequence: UInt64, prefix: String = "") throws {
    try store.saveSnapshot(
      SnapshotDocument(sequence: sequence, items: []), repo: repo, sequence: sequence,
      prefix: prefix)
  }

  /// A folder-listing cache file last used `age` seconds ago.
  @discardableResult
  func tree(_ seed: Int, age: TimeInterval) throws -> URL {
    let file = store.snapshotsDirectory
      .appendingPathComponent("trees", isDirectory: true)
      .appendingPathComponent("aa", isDirectory: true)
      .appendingPathComponent("bb", isDirectory: true)
      .appendingPathComponent("tree-\(seed).json")
    try FileManager.default.createDirectory(
      at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("listing \(seed)".utf8).write(to: file)
    let used = Date().addingTimeInterval(-age).timeIntervalSince1970
    var times = [
      timespec(tv_sec: Int(used), tv_nsec: 0),
      timespec(tv_sec: Int(used), tv_nsec: 0),
    ]
    #expect(utimensat(AT_FDCWD, file.path(percentEncoded: false), &times, 0) == 0)
    return file
  }
}

/// A policy that ignores the real volume's free space.
private func policy(limit: UInt64, newestKept: Int = 2, treeListingsKept: Int? = nil) -> CachePolicy {
  CachePolicy(
    blobLimit: limit, freeSpaceFloor: 0, newestSnapshotsKept: newestKept,
    treeListingsKept: treeListingsKept ?? CachePolicy.defaultTreeListingsKept,
    // The cap alone: the tests must not depend on this volume's free space.
    budgetFraction: 0)
}

private func workspace(repo: String = "tessera", base: UInt64, merge: MergeState? = nil)
  -> WorkspaceState
{
  WorkspaceState(
    id: String(format: "%016x", UInt64.random(in: 1 ... .max)), repo: repo, root: "/nowhere",
    base: base, merge: merge)
}

/// The policy as clients wrote it before folder listings had a bound.
private struct LegacyCachePolicy: Encodable {
  var blobLimit: UInt64
  var freeSpaceFloor: UInt64
  var newestSnapshotsKept: Int
}

@Test
func testCachePolicySavedBeforeTreeListingsStillLoads() throws {
  let home = try TemporaryHome()
  try home.store.save(
    LegacyCachePolicy(blobLimit: 12_345, freeSpaceFloor: 0, newestSnapshotsKept: 3),
    to: CachePolicy.file(in: home.store))
  let loaded = CachePolicy.load(from: home.store)
  #expect(loaded.blobLimit == 12_345)
  #expect(loaded.newestSnapshotsKept == 3)
}

@Test
func testSnapshotNameIsReadFromTheRight() {
  let record = MachineCache.snapshotRecord(
    file: URL(fileURLWithPath: "/x/my-repo-1248-00000000739d0383.kten"), size: 1)
  #expect(record.repo == "my-repo")
  #expect(record.sequence == 1248)
  #expect(record.prefixHash == "00000000739d0383")
  let legacy = MachineCache.snapshotRecord(
    file: URL(fileURLWithPath: "/x/tessera-1-14650fb0739d0383.json"), size: 1)
  #expect(legacy.repo == nil)
}

@Test
func testTrimKeepsWorkspaceBasesAndTheNewestLists() throws {
  let home = try TemporaryHome()
  for sequence: UInt64 in [10, 11, 12, 13, 14, 15] {
    try home.snapshot("tessera", sequence)
  }
  try home.snapshot("tessera", 11, prefix: "apps")
  try Data("{}".utf8).write(
    to: home.store.snapshotsDirectory.appendingPathComponent("tessera-1-14650fb0739d0383.json"))
  let cache = MachineCache(store: home.store, policy: policy(limit: .max))
  let plan = cache.plan(
    cache.survey(),
    workspaces: [workspace(base: 11), workspace(base: 13, merge: MergeState(from: 10))])
  let removed = Set(plan.removedSnapshots.map(\.file.lastPathComponent))
  // 10, 11 and 13 are needed, 14 and 15 are the newest; 12 goes, and so
  // does the list Cairn no longer reads.
  #expect(removed.count == 2)
  #expect(removed.contains { $0.hasPrefix("tessera-12-") })
  #expect(removed.contains { $0.hasSuffix(".json") })
  cache.trim(plan)
  #expect(cache.survey().snapshots.count == 6)
}

@Test
func testTrimKeepsOnlyTheRecentlyUsedFolderListings() throws {
  let home = try TemporaryHome()
  let oldest = try home.tree(1, age: 9000)
  let older = try home.tree(2, age: 8000)
  let recent = try home.tree(3, age: 10)
  let newest = try home.tree(4, age: 1)
  let cache = MachineCache(store: home.store, policy: policy(limit: .max, treeListingsKept: 2))
  let plan = cache.plan(cache.survey(), workspaces: [])
  #expect(Set(plan.removedTreeListings.map(\.file)) == [oldest, older])
  let outcome = cache.trim(plan)
  #expect(outcome.removedTreeListings == 2)
  #expect(!FileManager.default.fileExists(atPath: oldest.path(percentEncoded: false)))
  #expect(FileManager.default.fileExists(atPath: recent.path(percentEncoded: false)))
  #expect(FileManager.default.fileExists(atPath: newest.path(percentEncoded: false)))
}

@Test
func testTrimEvictsLeastRecentlyUsedBlobsUntilUnderTheLimit() throws {
  let home = try TemporaryHome()
  let oldest = try home.blob(1, size: 1000, age: 9000)
  let older = try home.blob(2, size: 1000, age: 8000)
  let recent = try home.blob(3, size: 1000, age: 10)
  let conflicted = try home.blob(4, size: 1000, age: 99_000)
  let merge = MergeState(
    from: 1, conflicts: ["a.swift": Conflict(kind: .bothModified, ours: conflicted)])
  let cache = MachineCache(store: home.store, policy: policy(limit: 2000))
  let plan = cache.plan(cache.survey(), workspaces: [workspace(base: 2, merge: merge)])
  #expect(plan.evictedBlobs.map(\.id) == [oldest, older])
  #expect(plan.pinnedBlobs.map(\.id) == [conflicted])
  let outcome = cache.trim(plan)
  #expect(outcome.evictedBlobs == 2)
  #expect(Set(cache.survey().blobs.map(\.id)) == [recent, conflicted])
}

@Test
func testTrimKeepsBlobsMadeHere() async throws {
  let home = try TemporaryHome()
  let blobs = BlobCache(directory: home.store.blobsDirectory)
  let made = try await blobs.store(Data("a link target".utf8))
  let cache = MachineCache(store: home.store, policy: policy(limit: 0))
  let plan = cache.plan(cache.survey(), workspaces: [])
  #expect(plan.evictedBlobs.isEmpty)
  #expect(plan.pinnedBlobs.map(\.file.lastPathComponent) == [made.lastPathComponent])
}

@Test
func testTrimLeavesABlobThatIsOpen() async throws {
  let home = try TemporaryHome()
  let id = try home.blob(1, size: 100, age: 9000)
  let blobs = BlobCache(directory: home.store.blobsDirectory)
  let reader = try await blobs.openForReading(api: UnusedApi(), id: id)
  let cache = MachineCache(store: home.store, policy: policy(limit: 0))
  let outcome = cache.trim(workspaces: [])
  #expect(outcome.blobsInUse == 1)
  #expect(try reader.read(at: 0, length: 200).count == 100)
  reader.close()
  #expect(cache.trim(workspaces: []).evictedBlobs == 1)
}

@Test
func testByteSizesReadAsPeopleWriteThem() throws {
  #expect(try parseByteSize("4G") == 4 << 30)
  #expect(try parseByteSize("512M") == 512 << 20)
  #expect(try parseByteSize("1.5GiB") == 3 << 29)
  #expect(try parseByteSize("1048576") == 1 << 20)
  #expect(throws: ClientError.self) { try parseByteSize("lots") }
  #expect(formatByteSize(4 << 30) == "4.0 GiB")
  #expect(formatByteSize(12) == "12 B")
}

/// A `WorkspaceApi` for blobs already in the store: any request fails.
private struct UnusedApi: WorkspaceApi {
  func get(_ path: String) async throws -> JSONValue { throw ClientError("unused") }
  func post(_ path: String, body: JSONValue) async throws -> JSONValue { throw ClientError("unused") }
  func postBytes(_ path: String, _ body: Data) async throws -> JSONValue { throw ClientError("unused") }
  func bytes(_ path: String) async throws -> Data { throw ClientError("unused") }
  func blob(_ id: String) async throws -> Data { throw ClientError("unused") }
  func blobsPack(_ ids: [String]) async throws -> [Data]? { nil }
  func uploadMissing(_ files: [(blobId: String, path: URL)]) async throws -> Int { 0 }
  func main(repo: String) async throws -> UInt64 { 0 }
}
