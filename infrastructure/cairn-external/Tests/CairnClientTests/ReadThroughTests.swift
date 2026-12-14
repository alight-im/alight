//! The file system core (`Backing`) reads a file not downloaded yet from
//! the blob store, never as zeros and without copying it into the
//! workspace; a write turns it into a local file; bulk reads under a
//! folder ask for the rest of it.

import Foundation
import Testing

@testable import CairnExternalFramework

/// Serves blobs from memory and counts the requests.
private actor MemoryBlobApi: WorkspaceApi {
  var contents: [String: Data] = [:]
  var singleRequests = 0
  var packRequests = 0
  var servesPacks = true
  /// Sizes each pack request claims, by the sizes given to the prefetch.
  var claimedSizes: [String: Int] = [:]
  var packBytes: [Int] = []
  /// Every id a pack answer was asked for, in request order. Overlapping
  /// prefetches must not duplicate one immutable id across concurrent packs.
  var packedIds: [String] = []
  var inFlightBytes = 0
  var peakInFlightBytes = 0
  var packDelay: Duration = .zero
  /// Packs of more blobs than this stop short, as a busy server's do.
  var cutsPacksAbove = Int.max

  func cutPacks(above count: Int) {
    cutsPacksAbove = count
  }

  /// A blob whose every pack comes back undecodable.
  var undecodable: String?

  func packUndecodably(_ id: String) {
    undecodable = id
  }

  func claim(_ sizes: [String: Int], delay: Duration) {
    claimedSizes = sizes
    packDelay = delay
  }

  func withoutPacks() {
    servesPacks = false
  }

  func put(_ bytes: Data) -> String {
    let id = blobId(of: bytes)
    contents[id] = bytes
    return id
  }

  func get(_ path: String) async throws -> JSONValue { .null }
  func post(_ path: String, body: JSONValue) async throws -> JSONValue { .null }
  func postBytes(_ path: String, _ body: Data) async throws -> JSONValue { .null }
  func bytes(_ path: String) async throws -> Data { Data() }
  func blob(_ id: String) async throws -> Data {
    singleRequests += 1
    guard let bytes = contents[id] else { throw ClientError("no blob \(id)") }
    return bytes
  }
  func blobsPack(_ ids: [String]) async throws -> [Data]? {
    packRequests += 1
    guard servesPacks else { return nil }
    guard ids.count <= cutsPacksAbove else { throw BlobPackCutShort(receivedBytes: 0) }
    if let undecodable, ids.contains(undecodable) {
      throw BlobPackUndecodable(reason: "the LZFSE stream is damaged", bytes: 0)
    }
    let bytes = ids.reduce(0) { $0 + (claimedSizes[$1] ?? 0) }
    packBytes.append(bytes)
    packedIds.append(contentsOf: ids)
    inFlightBytes += bytes
    peakInFlightBytes = max(peakInFlightBytes, inFlightBytes)
    try await Task.sleep(for: packDelay)
    inFlightBytes -= bytes
    return try ids.map { id in
      guard let bytes = contents[id] else { throw ClientError("no blob \(id)") }
      return bytes
    }
  }
  func uploadMissing(_ files: [(blobId: String, path: URL)]) async throws -> Int { 0 }
  func main(repo: String) async throws -> UInt64 { 0 }
}

struct ReadThroughTests {
  @Test func pageReadsRevalidateReplacedAndRewrittenBlobs() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer {
      do { try FileManager.default.removeItem(at: root) }
      catch { Issue.record("cleanup: \(error)") }
    }
    let cache = BlobCache(directory: root)
    let api = MemoryBlobApi()
    let bytes = Data(repeating: 42, count: (1 << 20) + 13)
    let id = await api.put(bytes)
    let path = cache.path(of: id)
    func lastPage() async throws -> Data {
      let reader = try await cache.openForReading(api: api, id: id)
      defer { reader.close() }
      return try reader.read(at: 1 << 20, length: 4096)
    }
    for _ in 0..<4 { #expect(try await lastPage() == bytes.suffix(13)) }
    #expect(await api.singleRequests == 1)
    for options: Data.WritingOptions in [[], .atomic] {
      try Data(repeating: 7, count: bytes.count).write(to: path, options: options)
      #expect(try await lastPage() == bytes.suffix(13))
    }
    #expect(await api.singleRequests == 3)
  }

  @Test func testPlaceholderReadsFromTheStoreAndStaysAPlaceholder() async throws {
    let scratch = FileManager.default.temporaryDirectory
      .appendingPathComponent("cairn-read-through-\(UUID().uuidString)", isDirectory: true)
    let files = scratch.appendingPathComponent("files", isDirectory: true)
    try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
    defer {
      do {
        try FileManager.default.removeItem(at: scratch)
      } catch {
        Issue.record("remove scratch: \(error)")
      }
    }
    let api = MemoryBlobApi()
    let contents = Data("let answer = 42\n".utf8)
    let id = await api.put(contents)
    try writePlaceholders(
      in: files,
      entries: [ViewEntry(name: "a.swift", kind: "file", id: id, size: UInt64(contents.count))])
    let store = LocalStore(home: scratch.appendingPathComponent("home", isDirectory: true))
    let workspace = Workspace(
      api: api, cache: BlobCache(directory: store.blobsDirectory),
      state: WorkspaceState(
        id: "00000000000000aa", repo: "tessera", root: files.path(percentEncoded: false), base: 1),
      store: store)
    let backing = Backing(workspace: workspace, files: files)
    let inode = await backing.inode(for: "a.swift")

    try await backing.open(inode)
    #expect(try await backing.read(inode, offset: 0, size: 100) == contents)
    #expect(try await backing.read(inode, offset: 4, size: 6) == Data("answer".utf8))
    await backing.release(inode)
    let file = files.appendingPathComponent("a.swift")
    #expect(placeholderBlob(file) == id, "a read leaves the placeholder in place")

    try await backing.write(inode, offset: 14, data: Data("7".utf8))
    #expect(placeholderBlob(file) == nil, "a write makes it a local file")
    #expect(try Data(contentsOf: file) == Data("let answer = 47\n".utf8))
    #expect(
      try Data(contentsOf: BlobCache.path(of: id, in: store.blobsDirectory)) == contents,
      "the blob never changes")
  }

  @Test func testBulkReadsUnderAFolderTriggerItsPrefetch() async {
    let prefetcher = ReadPatternPrefetcher()
    #expect(await prefetcher.noteRead(of: "Sources/A/one.swift").isEmpty)
    #expect(await prefetcher.noteRead(of: "Sources/A/two.swift").isEmpty)
    #expect(await prefetcher.noteRead(of: "Sources/A/two.swift").isEmpty)
    #expect(await prefetcher.noteRead(of: "Sources/A/three.swift").isEmpty)
    #expect(await prefetcher.noteRead(of: "Sources/A/four.swift") == ["Sources/A"])
    #expect(await prefetcher.noteRead(of: "Sources/A/five.swift").isEmpty, "once per folder")
    for name in ["one", "two", "three"] {
      #expect(await prefetcher.noteRead(of: "Sources/B/\(name).swift").isEmpty)
    }
    // The second busy folder under Sources prefetches Sources itself.
    #expect(await prefetcher.noteRead(of: "Sources/B/four.swift") == ["Sources/B", "Sources"])
  }

  @Test func testPrefetchFallsBackToSingleBlobRequests() async throws {
    let scratch = FileManager.default.temporaryDirectory
      .appendingPathComponent("cairn-prefetch-\(UUID().uuidString)", isDirectory: true)
    defer {
      do {
        try FileManager.default.removeItem(at: scratch)
      } catch {
        Issue.record("remove scratch: \(error)")
      }
    }
    let api = MemoryBlobApi()
    var ids: [String] = []
    for index in 0 ..< 12 {
      ids.append(await api.put(Data("file \(index)".utf8)))
    }
    await api.withoutPacks()
    let cache = BlobCache(directory: scratch)
    let downloaded = try await cache.prefetch(api: api, ids: ids)
    #expect(downloaded == ids.count)
    #expect(await api.singleRequests == ids.count)
    for id in ids {
      #expect(FileManager.default.fileExists(atPath: BlobCache.path(of: id, in: scratch).path(percentEncoded: false)))
    }
  }

  /// A pack the server stops short is asked for again in halves until the
  /// halves come through, so every blob still arrives through packs.
  @Test func testPrefetchHalvesPacksTheServerCutsShort() async throws {
    let scratch = FileManager.default.temporaryDirectory
      .appendingPathComponent("cairn-prefetch-\(UUID().uuidString)", isDirectory: true)
    defer {
      do {
        try FileManager.default.removeItem(at: scratch)
      } catch {
        Issue.record("remove scratch: \(error)")
      }
    }
    let api = MemoryBlobApi()
    var ids: [String] = []
    for index in 0 ..< 600 {
      ids.append(await api.put(Data("file \(index)".utf8)))
    }
    await api.cutPacks(above: 40)
    let cache = BlobCache(directory: scratch)
    #expect(try await cache.prefetch(api: api, ids: ids) == 600)
    #expect(await api.singleRequests == 0)
    for id in ids {
      #expect(try await cache.get(api: api, id: id) == api.contents[id])
    }
    #expect(await api.singleRequests == 0)
  }

  /// A blob the server cannot pack readably is found by halving and then
  /// downloaded alone, unpacked; every other blob still arrives in packs.
  @Test func testPrefetchDownloadsABlobWhosePackNeverUnpacksAlone() async throws {
    let scratch = FileManager.default.temporaryDirectory
      .appendingPathComponent("cairn-prefetch-\(UUID().uuidString)", isDirectory: true)
    defer {
      do {
        try FileManager.default.removeItem(at: scratch)
      } catch {
        Issue.record("remove scratch: \(error)")
      }
    }
    let api = MemoryBlobApi()
    var ids: [String] = []
    for index in 0 ..< 100 {
      ids.append(await api.put(Data("file \(index)".utf8)))
    }
    await api.packUndecodably(ids[37])
    let cache = BlobCache(directory: scratch)
    #expect(try await cache.prefetch(api: api, ids: ids) == 100)
    #expect(await api.singleRequests == 1)
    for id in ids {
      #expect(try await cache.get(api: api, id: id) == api.contents[id])
    }
    #expect(await api.singleRequests == 1)
  }

  @Test func testPrefetchAsksForMissingBlobsInPacks() async throws {
    let scratch = FileManager.default.temporaryDirectory
      .appendingPathComponent("cairn-prefetch-\(UUID().uuidString)", isDirectory: true)
    defer {
      do {
        try FileManager.default.removeItem(at: scratch)
      } catch {
        Issue.record("remove scratch: \(error)")
      }
    }
    let api = MemoryBlobApi()
    var ids: [String] = []
    for index in 0 ..< 600 {
      ids.append(await api.put(Data("file \(index)".utf8)))
    }
    let cache = BlobCache(directory: scratch)
    _ = try await cache.get(api: api, id: ids[0])
    let downloaded = try await cache.prefetch(api: api, ids: ids + ids)
    #expect(downloaded == 599)
    #expect(await api.packRequests == 3)
    #expect(await api.singleRequests == 1)
  }

  /// Two workspaces catching up at once join one immutable pack download.
  /// The overlapping rows are never packed twice, while rows only the second
  /// workspace needs still go into a pack of their own.
  @Test func testOverlappingPrefetchesNeverPackTheSameBlobTwice() async throws {
    let scratch = FileManager.default.temporaryDirectory
      .appendingPathComponent("cairn-prefetch-\(UUID().uuidString)", isDirectory: true)
    defer {
      do {
        try FileManager.default.removeItem(at: scratch)
      } catch {
        Issue.record("remove scratch: \(error)")
      }
    }
    let api = MemoryBlobApi()
    var ids: [String] = []
    for index in 0 ..< 400 {
      ids.append(await api.put(Data("file \(index)".utf8)))
    }
    // Keep the first packs in flight long enough that the second prefetch
    // certainly overlaps them rather than merely following them.
    await api.claim(Dictionary(uniqueKeysWithValues: ids.map { ($0, 1) }), delay: .milliseconds(50))
    let cache = BlobCache(directory: scratch)
    let firstIds = Array(ids[..<300])
    let firstTask = Task { @Sendable in
      try await cache.prefetch(api: api, ids: firstIds)
    }
    var packStarted = false
    for _ in 0 ..< 100 {
      if await api.packRequests > 0 {
        packStarted = true
        break
      }
      try await Task.sleep(nanoseconds: 1_000_000)
    }
    #expect(packStarted)
    let overlappingId = ids[150]
    let reader = Task { @Sendable in
      try await cache.get(api: api, id: overlappingId)
    }
    let second = try await cache.prefetch(api: api, ids: Array(ids[100...]))
    let first = try await firstTask.value
    #expect(try await reader.value == Data("file 150".utf8))
    #expect(first == 300)
    #expect(second == 300)
    let packed = await api.packedIds
    #expect(Set(packed).count == packed.count, "one immutable blob is never packed twice")
    #expect(await api.singleRequests == 0)
  }

  /// Packs are cut by bytes as well as by count, and the bytes in flight
  /// across the cache stay bounded: a catch-up of large files never asks
  /// the server for hundreds of megabytes at once.
  @Test func prefetchCutsPacksByBytesAndBoundsTheBytesInFlight() async throws {
    let scratch = FileManager.default.temporaryDirectory
      .appendingPathComponent("cairn-prefetch-\(UUID().uuidString)", isDirectory: true)
    defer {
      do {
        try FileManager.default.removeItem(at: scratch)
      } catch {
        Issue.record("remove scratch: \(error)")
      }
    }
    let api = MemoryBlobApi()
    var ids: [String] = []
    for index in 0 ..< 40 {
      ids.append(await api.put(Data("large file \(index)".utf8)))
    }
    let large = 6 << 20
    await api.claim(Dictionary(uniqueKeysWithValues: ids.map { ($0, large) }), delay: .milliseconds(20))
    let cache = BlobCache(directory: scratch)
    let downloaded = try await cache.prefetch(
      api: api, ids: ids, sizes: Dictionary(uniqueKeysWithValues: ids.map { ($0, UInt64(large)) }))
    #expect(downloaded == ids.count)
    let packs = await api.packBytes
    #expect(packs.allSatisfy { $0 <= BlobCache.packByteLimit })
    #expect(packs.reduce(0, +) == ids.count * large)
    #expect(await api.peakInFlightBytes <= BlobCache.maximumRunningPackBytes)
  }
}
