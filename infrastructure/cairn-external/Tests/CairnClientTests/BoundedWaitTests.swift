//! The file system core (`Backing`) never lets a network silence hang a
//! caller without a bound: a dead server fails the operation with
//! ETIMEDOUT, operations behind it fail fast instead of each paying the
//! wait, and a probe notices the server's recovery without a restart.

import Foundation
import Testing

@testable import CairnExternalFramework

/// Serves blobs from memory, or hangs forever while `serving` is off:
/// a server that never answers.
private actor HangingBlobApi: WorkspaceApi {
  var contents: [String: Data] = [:]
  var serving = true
  /// Blobs held back until the gate opens: a download in progress, the
  /// shape of a large file coming down a slow link.
  var gated: Set<String> = []
  var gateOpen = false
  /// Pack requests held while this is on: background prefetch that is
  /// slow to come down, while single blobs are still served.
  var packsHeld = false

  func hang() { serving = false }
  func recover() { serving = true }
  func gate(_ id: String) { gated.insert(id) }
  func openGate() { gateOpen = true }
  func holdPacks() { packsHeld = true }
  func releasePacks() { packsHeld = false }

  func put(_ bytes: Data) -> String {
    let id = blobId(of: bytes)
    contents[id] = bytes
    return id
  }

  private func answer(_ id: String) async throws -> Data {
    while !serving || (gated.contains(id) && !gateOpen) {
      try await Task.sleep(for: .milliseconds(50))
    }
    guard let bytes = contents[id] else { throw ClientError("no blob \(id)") }
    return bytes
  }

  func get(_ path: String) async throws -> JSONValue { .null }
  func post(_ path: String, body: JSONValue) async throws -> JSONValue { .null }
  func postBytes(_ path: String, _ body: Data) async throws -> JSONValue { .null }
  func bytes(_ path: String) async throws -> Data { Data() }
  func blob(_ id: String) async throws -> Data { try await answer(id) }
  func blobsPack(_ ids: [String]) async throws -> [Data]? {
    while packsHeld {
      try await Task.sleep(for: .milliseconds(50))
    }
    var out: [Data] = []
    for id in ids {
      out.append(try await answer(id))
    }
    return out
  }
  func uploadMissing(_ files: [(blobId: String, path: URL)]) async throws -> Int { 0 }
  func main(repo: String) async throws -> UInt64 { 0 }
}

struct BoundedWaitTests {
  /// A backing over one placeholder file in a scratch workspace, with the
  /// waits tightened to test scale.
  private func makeBacking(
    scratch: URL, api: HangingBlobApi, contents: Data
  ) async throws -> (Backing, UInt64) {
    let files = scratch.appendingPathComponent("files", isDirectory: true)
    try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
    let id = await api.put(contents)
    try writePlaceholders(
      in: files,
      entries: [ViewEntry(name: "a.swift", kind: "file", id: id, size: UInt64(contents.count))])
    let store = LocalStore(home: scratch.appendingPathComponent("home", isDirectory: true))
    let workspace = Workspace(
      api: api, cache: BlobCache(directory: store.blobsDirectory),
      state: WorkspaceState(
        id: "00000000000000bb", repo: "tessera", root: files.path(percentEncoded: false), base: 1),
      store: store)
    let backing = Backing(
      workspace: workspace, files: files, persistentInodes: false,
      networkTimeouts: MountNetworkTimeouts(
        listing: .milliseconds(300),
        blobFloor: .milliseconds(300),
        blobBytesPerSecond: 256 * 1024,
        serverDownCooldown: .milliseconds(400)))
    return (backing, await backing.inode(for: "a.swift"))
  }

  private func makeScratch(_ name: String) throws -> URL {
    let scratch = FileManager.default.temporaryDirectory
      .appendingPathComponent("cairn-\(name)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    return scratch
  }

  /// A read through a server that never answers fails with ETIMEDOUT in
  /// bounded time instead of hanging without one.
  @Test func testAReadThroughADeadServerTimesOut() async throws {
    let scratch = try makeScratch("bounded-wait")
    defer { try? FileManager.default.removeItem(at: scratch) }
    let api = HangingBlobApi()
    let contents = Data("let answer = 42\n".utf8)
    let (backing, inode) = try await makeBacking(scratch: scratch, api: api, contents: contents)
    await api.hang()

    let started = ContinuousClock.now
    do {
      _ = try await backing.read(inode, offset: 0, size: 100)
      Issue.record("the read hung or succeeded through a dead server")
      return
    } catch let failure as FileSystemFailure {
      #expect(failure.code == ETIMEDOUT)
    }
    let elapsed = ContinuousClock.now - started
    #expect(elapsed < .seconds(10), "the wait is bounded: \(elapsed)")
  }

  /// Once the server has timed out, the operations behind it fail fast —
  /// a `rm -rf` over unfilled folders errors through rather than paying
  /// one full timeout per folder — and after the cooldown a probe finds
  /// the recovered server and serves again, with no restart.
  @Test func testOperationsFailFastThenAProbeNoticesRecovery() async throws {
    let scratch = try makeScratch("fail-fast")
    defer { try? FileManager.default.removeItem(at: scratch) }
    let api = HangingBlobApi()
    let contents = Data("let answer = 42\n".utf8)
    let (backing, inode) = try await makeBacking(scratch: scratch, api: api, contents: contents)
    await api.hang()

    // The first read pays the bounded wait and trips the outage.
    _ = try? await backing.read(inode, offset: 0, size: 100)

    // Behind it, reads fail fast: well under the floor, nothing close to
    // another bounded wait each.
    let started = ContinuousClock.now
    for _ in 0 ..< 5 {
      do {
        _ = try await backing.read(inode, offset: 0, size: 100)
        Issue.record("a read through a dead server answered")
      } catch let failure as FileSystemFailure {
        #expect(failure.code == ETIMEDOUT)
      }
    }
    let fastFails = ContinuousClock.now - started
    #expect(fastFails < .milliseconds(300), "five fail-fast reads took \(fastFails)")

    // The server recovers; past the cooldown a probe is allowed through
    // and the mount serves again without a restart.
    await api.recover()
    try await Task.sleep(for: .milliseconds(600))
    #expect(try await backing.read(inode, offset: 0, size: 100) == contents)
  }

  /// A file whose blob is already in the store reads while the server is
  /// believed down: it needs no network, so the outage gate never fails it.
  @Test func testAStoredBlobReadsWhileTheServerIsBelievedDown() async throws {
    let scratch = try makeScratch("stored-during-outage")
    defer { try? FileManager.default.removeItem(at: scratch) }
    let api = HangingBlobApi()
    let stored = Data("let stored = 1\n".utf8)
    let (backing, storedInode) = try await makeBacking(scratch: scratch, api: api, contents: stored)
    let missing = Data("let missing = 2\n".utf8)
    let missingId = await api.put(missing)
    try writePlaceholders(
      in: backing.files,
      entries: [ViewEntry(name: "b.swift", kind: "file", id: missingId, size: UInt64(missing.count))])
    let missingInode = await backing.inode(for: "b.swift")

    // The first file comes down; then the server stops answering and a
    // read of the second trips the outage.
    #expect(try await backing.read(storedInode, offset: 0, size: 100) == stored)
    await api.hang()
    _ = try? await backing.read(missingInode, offset: 0, size: 100)

    #expect(try await backing.read(storedInode, offset: 0, size: 100) == stored)
    await api.recover()
  }

  /// One download slower than its bound while the server keeps answering
  /// other operations is a slow download, not an outage: it times out
  /// alone, and the reads after it still reach the server.
  @Test func testASlowDownloadAloneDoesNotFailOtherReads() async throws {
    let scratch = try makeScratch("slow-not-down")
    defer { try? FileManager.default.removeItem(at: scratch) }
    let api = HangingBlobApi()
    let slow = Data("let slow = 1\n".utf8)
    let (backing, slowInode) = try await makeBacking(scratch: scratch, api: api, contents: slow)
    let quick = Data("let quick = 2\n".utf8)
    let later = Data("let later = 3\n".utf8)
    let quickId = await api.put(quick)
    let laterId = await api.put(later)
    try writePlaceholders(
      in: backing.files,
      entries: [
        ViewEntry(name: "quick.swift", kind: "file", id: quickId, size: UInt64(quick.count)),
        ViewEntry(name: "later.swift", kind: "file", id: laterId, size: UInt64(later.count)),
      ])
    let quickInode = await backing.inode(for: "quick.swift")
    let laterInode = await backing.inode(for: "later.swift")

    await api.gate(blobId(of: slow))
    let slowRead = Task { try await backing.read(slowInode, offset: 0, size: 100) }
    try await Task.sleep(for: .milliseconds(50))
    // The server answers this one while the slow download is under way.
    #expect(try await backing.read(quickInode, offset: 0, size: 100) == quick)
    do {
      _ = try await slowRead.value
      Issue.record("the gated download answered inside its bound")
    } catch let failure as FileSystemFailure {
      #expect(failure.code == ETIMEDOUT)
    }

    #expect(try await backing.read(laterInode, offset: 0, size: 100) == later)
    await api.openGate()
  }

  /// A reader never waits behind prefetch packs still queued for their
  /// turn: its blob comes down on its own while the packs ahead of it
  /// are held.
  @Test func testAReaderDoesNotQueueBehindPrefetchPacks() async throws {
    let scratch = try makeScratch("reader-before-prefetch")
    defer { try? FileManager.default.removeItem(at: scratch) }
    let api = HangingBlobApi()
    let cache = BlobCache(directory: scratch.appendingPathComponent("blobs", isDirectory: true))
    let bulky = await api.put(Data("bulky\n".utf8))
    let wanted = Data("let wanted = 1\n".utf8)
    let wantedId = await api.put(wanted)
    await api.holdPacks()

    // A pack counted larger than the cache's whole in-flight bound runs
    // alone and is held; the next pack queues behind it.
    let ahead = Task {
      try await cache.prefetch(api: api, ids: [bulky], sizes: [bulky: UInt64(BlobCache.maximumRunningPackBytes) + 1])
    }
    try await Task.sleep(for: .milliseconds(200))
    let queued = Task {
      try await cache.prefetch(api: api, ids: [wantedId], sizes: [wantedId: UInt64(wanted.count)])
    }
    try await Task.sleep(for: .milliseconds(200))

    let bytes = try await withinBoundedWait(
      .seconds(5), timeout: FileSystemFailure(ETIMEDOUT, "the reader queued behind prefetch")
    ) {
      try await cache.get(api: api, id: wantedId)
    }
    #expect(bytes == wanted)

    await api.releasePacks()
    _ = try await ahead.value
    _ = try await queued.value
  }

  /// A cancellation-insensitive synchronous wait, kept out of the async
  /// closure so the test can deliberately model a kernel wait that cancellation
  /// cannot interrupt.
  private static func sleepSynchronouslyForTest(seconds: TimeInterval) {
    Thread.sleep(forTimeInterval: seconds)
  }

  /// `withinBoundedWait` drops the loser of the race: a worker stuck in a
  /// synchronous wait cancellation cannot end does not hold the caller.
  /// The sleeper wakes eventually so the test suite is not left with a
  /// permanently busy cooperative thread.
  @Test func testTheBoundedWaitDoesNotWaitForTheLoser() async throws {
    let started = ContinuousClock.now
    do {
      let _: Int = try await withinBoundedWait(
        .milliseconds(200),
        timeout: FileSystemFailure(ETIMEDOUT, "test")
      ) {
        // A synchronous sleep answers task cancellation no more than a
        // kernel wait does: the caller must still hear the timeout.
        Self.sleepSynchronouslyForTest(seconds: 2)
        return 42
      }
      Issue.record("a worker that never answers answered")
    } catch let failure as FileSystemFailure {
      #expect(failure.code == ETIMEDOUT)
    }
    #expect(ContinuousClock.now - started < .seconds(1))
  }

  /// A worker inside the bound answers normally.
  @Test func testTheBoundedWaitPassesAnswersThrough() async throws {
    let answer: Int = try await withinBoundedWait(
      .seconds(5),
      timeout: FileSystemFailure(ETIMEDOUT, "test")
    ) {
      42
    }
    #expect(answer == 42)
  }

  /// One file's download in progress never queues another file's hydrate
  /// behind it, even when the two paths share a stripe lock. Before the
  /// download moved out of the lock, the second hydrate waited in the
  /// kernel for the whole first download — the shape of the `rm -rf`
  /// wedge, one unlucky stripe collision at a time.
  @Test func testADownloadNeverQueuesTheStripesOtherOperations() async throws {
    let scratch = try makeScratch("stripe-queue")
    defer { try? FileManager.default.removeItem(at: scratch) }
    let api = HangingBlobApi()

    // Two file names whose paths fold into one stripe.
    var byStripe: [Int: String] = [:]
    var pair: (slow: String, fast: String)?
    for index in 0 ..< 300 {
      let name = "f\(index).swift"
      if let other = byStripe[backingStripe(name)] {
        pair = (other, name)
        break
      }
      byStripe[backingStripe(name)] = name
    }
    let (slowName, fastName) = try #require(pair, "300 names never share a stripe")

    let files = scratch.appendingPathComponent("files", isDirectory: true)
    try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
    let slowContents = Data("let slow = 1\n".utf8)
    let fastContents = Data("let fast = 2\n".utf8)
    let slowId = await api.put(slowContents)
    let fastId = await api.put(fastContents)
    try writePlaceholders(
      in: files,
      entries: [
        ViewEntry(name: slowName, kind: "file", id: slowId, size: UInt64(slowContents.count)),
        ViewEntry(name: fastName, kind: "file", id: fastId, size: UInt64(fastContents.count)),
      ])
    let store = LocalStore(home: scratch.appendingPathComponent("home", isDirectory: true))
    let workspace = Workspace(
      api: api, cache: BlobCache(directory: store.blobsDirectory),
      state: WorkspaceState(
        id: "00000000000000bb", repo: "tessera", root: files.path(percentEncoded: false), base: 1),
      store: store)
    // The bounds stay long: the slow download is in progress for the
    // whole test rather than timing out of it.
    let backing = Backing(
      workspace: workspace, files: files, persistentInodes: false,
      networkTimeouts: MountNetworkTimeouts(
        listing: .seconds(30),
        blobFloor: .seconds(30),
        blobBytesPerSecond: 256 * 1024,
        serverDownCooldown: .seconds(30)))

    await api.gate(slowId)
    let slowHydrate = Task { try? await backing.hydrate(slowName) }
    // Let the slow hydrate reach its download before the fast one starts.
    try await Task.sleep(for: .milliseconds(300))

    let started = ContinuousClock.now
    try await backing.hydrate(fastName)
    let elapsed = ContinuousClock.now - started
    #expect(elapsed < .seconds(5), "the fast hydrate queued behind the download: \(elapsed)")
    #expect(
      try Data(contentsOf: files.appendingPathComponent(fastName)) == fastContents)

    await api.openGate()
    _ = await slowHydrate.value
    #expect(
      try Data(contentsOf: files.appendingPathComponent(slowName)) == slowContents)
  }
}
