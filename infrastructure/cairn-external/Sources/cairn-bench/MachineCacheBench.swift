// `cairn-bench machine-cache`: what fifty mounts of one large repository
// cost on disk, and what choosing eviction victims costs as the cache grows.
//
// Three measurements, each one JSON line on stdout:
//
// - `per-mount-state`: every mount's file-hash cache, written for real in
//   the format before (absolute paths, hex ids) and after (root once,
//   relative paths, binary ids), at a Group Containers–length root.
// - `shared-store`: every mount reads the same files through one
//   `BlobCache`; the store's bytes on disk against one copy per mount.
// - `eviction`: a store of N entries spread over hourly journals, held to a
//   budget 1% under what it holds. Victims chosen by the full measurement
//   (`survey` + `plan`, what the daemon ran before) and by the index
//   (`maintain`), at N/10 and N entries.

import CairnExternalFramework
import Foundation

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#endif

private struct MachineCacheBenchOptions {
  var root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(
    "cairn-machine-cache-bench-\(UUID().uuidString)", isDirectory: true)
  var mounts = 50
  var files = 150_000
  var sharedBlobs = 5_000
  var blobBytes = 4_096
  var entries = 100_000
  var outputObjects = 200
}

private func machineCacheUsage() -> Never {
  FileHandle.standardError.write(Data("""
  usage: cairn-bench machine-cache [--mounts N] [--files N] [--shared-blobs N]
                                   [--blob-bytes N] [--entries N] [--output-objects N]
                                   [--root DIR]

  Simulates N mounts of a repository of --files files: per-mount state
  before and after, the shared blob store, and eviction time at --entries/10
  and --entries cache entries.

  """.utf8))
  exit(2)
}

private func parseMachineCacheOptions(_ arguments: ArraySlice<String>) -> MachineCacheBenchOptions {
  var options = MachineCacheBenchOptions()
  var arguments = arguments
  while let argument = arguments.popFirst() {
    func number() -> Int {
      guard let text = arguments.popFirst(), let value = Int(text), value > 0 else { machineCacheUsage() }
      return value
    }
    switch argument {
    case "--mounts": options.mounts = number()
    case "--files": options.files = number()
    case "--shared-blobs": options.sharedBlobs = number()
    case "--blob-bytes": options.blobBytes = number()
    case "--entries": options.entries = number()
    case "--output-objects": options.outputObjects = number()
    case "--root":
      guard let text = arguments.popFirst() else { machineCacheUsage() }
      options.root = URL(fileURLWithPath: text, isDirectory: true)
    default: machineCacheUsage()
    }
  }
  return options
}

private func sizeOf(_ url: URL) -> UInt64 {
  var raw = stat()
  guard lstat(url.path(percentEncoded: false), &raw) == 0 else { return 0 }
  return UInt64(raw.st_size)
}

/// Bytes the files under `folder` take on disk (allocated blocks).
private func allocatedBytes(under folder: URL) -> UInt64 {
  var total: UInt64 = 0
  guard let walker = FileManager.default.enumerator(atPath: folder.path(percentEncoded: false)) else {
    return 0
  }
  while let name = walker.nextObject() as? String {
    var raw = stat()
    if lstat(folder.appendingPathComponent(name).path(percentEncoded: false), &raw) == 0,
      (raw.st_mode & S_IFMT) == S_IFREG
    {
      total += UInt64(raw.st_blocks) * 512
    }
  }
  return total
}

private func milliseconds(_ duration: Duration) -> Double {
  Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
}

private func timed<T>(_ body: () throws -> T) rethrows -> (T, Double) {
  let clock = ContinuousClock()
  let start = clock.now
  let result = try body()
  return (result, milliseconds(start.duration(to: clock.now)))
}

/// Answers every blob from memory, as a server would.
private actor MemoryServer: WorkspaceApi {
  private var contents: [String: Data] = [:]
  private(set) var downloads = 0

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

private func hashRows(files: Int) -> [String: CachedFileHash] {
  var rows: [String: CachedFileHash] = [:]
  rows.reserveCapacity(files)
  for index in 0 ..< files {
    // Paths shaped like the monorepo's: a few levels, ~85 bytes.
    let path =
      "apps/harmony-swift/App/Sources/Feature\(index / 400)/Component\(index / 20)/File\(index).swift"
    rows[path] = CachedFileHash(
      path: path, length: UInt64(index % 9000), seconds: 1_765_000_000 + Int64(index),
      nanoseconds: UInt32(index % 1_000_000_000), inode: UInt64(1_000_000 + index),
      changedSeconds: 1_765_000_000 + Int64(index), changedNanoseconds: 7, mode: 0o644,
      blobId: blobId(of: Data("\(index)".utf8)))
  }
  return rows
}

func runMachineCacheBench(_ arguments: ArraySlice<String>) async throws {
  let options = parseMachineCacheOptions(arguments)
  try FileManager.default.createDirectory(at: options.root, withIntermediateDirectories: true)
  defer {
    do {
      try FileManager.default.removeItem(at: options.root)
    } catch {
      FileHandle.standardError.write(Data("cairn-bench: remove \(options.root.path): \(error)\n".utf8))
    }
  }

  // -- per-mount state ---------------------------------------------------------------
  let stateStore = LocalStore(home: options.root.appendingPathComponent("state", isDirectory: true))
  let rows = hashRows(files: options.files)
  var before: UInt64 = 0
  var after: UInt64 = 0
  var saveMs = 0.0
  for mount in 0 ..< options.mounts {
    let id = String(format: "%016x", mount + 1)
    // As long as the macOS App Group home's backing folders are.
    let root = options.root.appendingPathComponent("Library/Group Containers/F3U5976KWH.com.sundaycloud.cairn/Library/Application Support/Cairn/workspaces/\(id).files").path
    let absolute = Dictionary(uniqueKeysWithValues: rows.values.map { row in
      var row = row
      row.path = root + "/" + row.path
      return (row.path, row)
    })
    try stateStore.saveFileHashes(id: id, absolute)
    before += sizeOf(stateStore.hashesFile(id: id))
    let (_, milliseconds) = try timed {
      try stateStore.saveFileHashes(id: id, root: root, relative: rows)
    }
    saveMs += milliseconds
    after += sizeOf(stateStore.hashesFile(id: id))
    // Only the bytes are kept: fifty mounts of either would fill a small disk.
    _ = stateStore.removeDerivedState(id: id, includingLock: true)
  }
  print("""
  {"case":"per-mount-state","mounts":\(options.mounts),"files":\(options.files),"bytesBefore":\(before),"bytesAfter":\(after),"perMountBefore":\(before / UInt64(options.mounts)),"perMountAfter":\(after / UInt64(options.mounts)),"saveMsPerMount":\(saveMs / Double(options.mounts))}
  """)

  // -- the shared store --------------------------------------------------------------
  let sharedHome = options.root.appendingPathComponent("shared", isDirectory: true)
  let sharedBlobs = sharedHome.appendingPathComponent("blobs", isDirectory: true)
  let shared = BlobCache(directory: sharedBlobs)
  let server = MemoryServer()
  var ids: [String] = []
  for index in 0 ..< options.sharedBlobs {
    var contents = Data("shared \(index)\n".utf8)
    contents.append(Data(repeating: UInt8(index % 251), count: max(0, options.blobBytes - contents.count)))
    ids.append(await server.put(contents))
  }
  let clock = ContinuousClock()
  let readStart = clock.now
  for _ in 0 ..< options.mounts {
    for id in ids {
      _ = try await shared.get(api: server, id: id)
    }
  }
  let readMs = milliseconds(readStart.duration(to: clock.now))
  let storeBytes = allocatedBytes(under: sharedBlobs)
  let downloads = await server.downloads
  print("""
  {"case":"shared-store","mounts":\(options.mounts),"blobs":\(options.sharedBlobs),"blobBytes":\(options.blobBytes),"bytesOnDisk":\(storeBytes),"bytesIfPerMount":\(storeBytes * UInt64(options.mounts)),"downloads":\(downloads),"readMs":\(readMs),"ledgerBytes":\(shared.index.bytes())}
  """)

  // FSKit's uncached read callback opens a locked reader for each page.
  for size in [1 << 20, 48 << 20] {
    let id = await server.put(Data(repeating: 42, count: size))
    _ = try await shared.get(api: server, id: id)
    let start = clock.now
    var bytes = 0
    for offset in stride(from: 0, to: size, by: 4096) {
      let reader = try await shared.openForReading(api: server, id: id)
      defer { reader.close() }
      bytes += try reader.read(at: UInt64(offset), length: 4096).count
    }
    print("page reads \(bytes) bytes in \(milliseconds(start.duration(to: clock.now))) ms")
  }

  // -- build output of idle workspaces --------------------------------------------------
  do {
    let home = options.root.appendingPathComponent("output", isDirectory: true)
    let store = LocalStore(home: home.appendingPathComponent("home", isDirectory: true))
    let activity = WorkspaceActivity(store: store)
    let roots = home.appendingPathComponent("roots", isDirectory: true)
    let objectBytes = Data(repeating: 9, count: 64 * 1024)
    let objectsPerMount = options.outputObjects
    var states: [WorkspaceState] = []
    let (_, populateMs) = try timed {
      for mount in 0 ..< options.mounts {
        let id = String(format: "%016x", mount + 1)
        let root = roots.appendingPathComponent("w\(mount)", isDirectory: true)
        // Sources a build reads, and the build's output beside them.
        for file in 0 ..< 20 {
          let source = root.appendingPathComponent("Sources/App/File\(file).swift")
          try FileManager.default.createDirectory(
            at: source.deletingLastPathComponent(), withIntermediateDirectories: true)
          try Data("let value\(file) = \(file)\n".utf8).write(to: source)
        }
        for object in 0 ..< objectsPerMount {
          let file = root.appendingPathComponent(
            ".build/arm64-apple-macosx/debug/App.build/Object\(object).o")
          if object == 0 {
            try FileManager.default.createDirectory(
              at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
          }
          try objectBytes.write(to: file)
        }
        let state = WorkspaceState(id: id, repo: "tessera", root: root.path, base: 1)
        try store.saveWorkspace(state)
        activity.record(LocalOutputs(folders: [".build"]), id: id)
        // Mount 0 is the idlest: used 50 hours ago, the last one an hour ago.
        let used = Date().addingTimeInterval(-Double(options.mounts - mount) * 3600)
          .timeIntervalSince1970
        let stamp = activity.usedFile(id: id)
        try Data().write(to: stamp)
        var times = [timespec(tv_sec: Int(used), tv_nsec: 0), timespec(tv_sec: Int(used), tv_nsec: 0)]
        _ = utimensat(AT_FDCWD, stamp.path, &times, 0)
        _ = utimensat(AT_FDCWD, store.workspaceFile(id: id).path, &times, 0)
        states.append(state)
      }
    }
    let before = allocatedBytes(under: roots)
    // Choosing by walking every workspace for build folders, as a scan of
    // the trees would, against reading the records.
    let (walked, walkMs) = timed { allocatedBytes(under: roots) }
    let (order, chooseMs) = timed {
      outputEvictionOrder(store.loadWorkspaces(), activity: activity, minimumIdle: 0)
    }
    // Free half of the output, idlest workspace first.
    let target = walked / 2
    let (freed, removeMs) = timed { () -> UInt64 in
      var freed: UInt64 = 0
      for candidate in order where freed < target {
        for folder in candidate.folders {
          freed += removeOutputFolder(root: candidate.root, folder: folder)
        }
      }
      return freed
    }
    let after = allocatedBytes(under: roots)
    let sourcesLeft = (0 ..< options.mounts).allSatisfy { mount in
      FileManager.default.fileExists(
        atPath: roots.appendingPathComponent("w\(mount)/Sources/App/File0.swift").path)
    }
    print("""
    {"case":"build-output","mounts":\(options.mounts),"objectsPerMount":\(objectsPerMount),"populateMs":\(populateMs),"bytesBefore":\(before),"bytesAfter":\(after),"freed":\(freed),"walkAllTreesMs":\(walkMs),"chooseFromRecordsMs":\(chooseMs),"removeMs":\(removeMs),"idlestFirst":\(order.first?.id == String(format: "%016x", 1)),"sourcesKept":\(sourcesLeft)}
    """)
    do {
      try FileManager.default.removeItem(at: home)
    } catch {
      FileHandle.standardError.write(Data("cairn-bench: remove \(home.path): \(error)\n".utf8))
    }
  }

  // -- eviction at scale ---------------------------------------------------------------
  for entries in [max(1, options.entries / 10), options.entries] {
    let home = options.root.appendingPathComponent("evict-\(entries)", isDirectory: true)
    let store = LocalStore(home: home)
    let entryBytes = 512
    let filler = Data(repeating: 1, count: entryBytes - 16)
    let (_, populateMs) = try timed {
      for index in 0 ..< entries {
        var contents = Data(String(format: "%016x", index).utf8)
        contents.append(filler)
        let id = blobId(of: contents)
        let file = store.blobsDirectory
          .appendingPathComponent(String(id.prefix(2)), isDirectory: true)
          .appendingPathComponent(id)
        if index % 4096 == 0 || !FileManager.default.fileExists(atPath: file.deletingLastPathComponent().path) {
          try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        try contents.write(to: file)
        // Spread the uses over the last 200 hours, oldest first.
        let used = Date().addingTimeInterval(-Double(200 - index * 200 / entries) * 3600 - 7200)
          .timeIntervalSince1970
        var times = [timespec(tv_sec: Int(used), tv_nsec: 0), timespec(tv_sec: Int(used), tv_nsec: 0)]
        _ = utimensat(AT_FDCWD, file.path(percentEncoded: false), &times, 0)
      }
    }
    let total = UInt64(entries * entryBytes)
    // 1% over budget, whatever the volume holds.
    let policy = CachePolicy(
      blobLimit: total - total / 100, freeSpaceFloor: 0, budgetFraction: 0)
    let cache = MachineCache(store: store, policy: policy)

    let (fullPlan, fullMs) = timed { cache.plan(cache.survey(), workspaces: []) }
    let (_, indexBuildMs) = timed { CacheIndex(store: store).rebuild(from: cache.survey()) }
    let (outcome, indexedMs) = timed { cache.maintain(workspaces: []) }
    print("""
    {"case":"eviction","entries":\(entries),"entryBytes":\(entryBytes),"populateMs":\(populateMs),"fullScanChooseMs":\(fullMs),"fullScanVictims":\(fullPlan.evictedBlobs.count),"indexBuildOnceMs":\(indexBuildMs),"indexedEvictMs":\(indexedMs),"indexedEvicted":\(outcome.eviction.removed),"indexedLinesRead":\(outcome.eviction.linesRead),"ledgerAfter":\(CacheIndex(store: store).bytes())}
    """)
    do {
      try FileManager.default.removeItem(at: home)
    } catch {
      FileHandle.standardError.write(Data("cairn-bench: remove \(home.path): \(error)\n".utf8))
    }
  }
}
