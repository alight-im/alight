//! Everything the client keeps locally, persisted through Kten: workspace
//! records (`workspaces/<id>.kten`), the per-workspace file-hash cache
//! (`workspaces/<id>.hashes`), and the per-sequence snapshot index
//! (`snapshots/`).
//!
//! This is the Swift analogue of the Rust client's `config::home()` plus the
//! redb-style local files: the *information* persisted matches, the byte
//! format does not — Kten documents replace the JSON on disk everywhere the
//! Rust client was the only writer. A legacy `.json` workspace file left by
//! the Rust daemon is still read (and rewritten as Kten on the next save).
//!
//! Port of the persistence halves of `client/src/config.rs`,
//! `client/src/workspace.rs` and `client/src/view.rs`.

import BLAKE3
import CairnAPIExternalFramework
import Foundation
import Kten

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#endif

/// `eprintln!("cairnd: {e:#}")` — where the Rust code deliberately drops an
/// error (a best-effort cache write, a temp-file cleanup), the failure is
/// still worth a line on stderr.
func noteFailure(_ context: String, _ error: any Error) {
  FileHandle.standardError.write(Data("cairnd: \(context): \(error)\n".utf8))
}

/// BLAKE3 bytes used to authenticate local cache files. The caches are not
/// secret, so a content checksum is enough: a bit flip, truncation or splice
/// is detected before any row can influence a scan.
func cacheDigest(_ bytes: Data, count: Int? = nil) -> Data {
  let hasher = BLAKE3()
  bytes.withUnsafeBytes { buffer in
    if let count, count < buffer.count {
      hasher.update(bytes: UnsafeRawBufferPointer(rebasing: buffer[..<count]))
    } else {
      hasher.update(bytes: buffer)
    }
  }
  return hasher.finalizeData()
}

/// `~/.cairn`: the Kten-backed local store.
///
/// A struct, not an actor: every record lives in its own file written aside
/// and renamed into place, so there is no shared mutable state to serialize.
public struct LocalStore: Sendable {
  /// The root of all client state (`CAIRN_HOME`, else `~/.cairn`).
  public var home: URL

  public init(home: URL = LocalStore.defaultHome()) {
    self.home = home
  }

  /// `crate::config::home()` without the macOS App Group migration — that
  /// belongs to `ClientConfig`. Honors `CAIRN_HOME`, else `~/.cairn`.
  public static func defaultHome() -> URL {
    if let override = ProcessInfo.processInfo.environment["CAIRN_HOME"], !override.isEmpty {
      return URL(fileURLWithPath: override, isDirectory: true)
    }
    return FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent(".cairn", isDirectory: true)
  }

  /// `workspaces/`: one record per mounted workspace.
  public var workspacesDirectory: URL {
    home.appendingPathComponent("workspaces", isDirectory: true)
  }

  /// `snapshots/`: every folder at a sequence, kept so a restarted daemon
  /// needs no request for it.
  public var snapshotsDirectory: URL {
    home.appendingPathComponent("snapshots", isDirectory: true)
  }

  /// `blobs/`: the shared content-addressed download cache (`BlobCache`).
  public var blobsDirectory: URL {
    home.appendingPathComponent("blobs", isDirectory: true)
  }

  // -- generic records -----------------------------------------------------------

  /// Encodes `value` as a Kten document and writes it whole — aside, then
  /// renamed over, so a reader never sees half a record.
  public func save<Value: Encodable>(_ value: Value, to url: URL) throws {
    let bytes = try KtenEncoder().encode(value)
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try writeAtomically(bytes, to: url)
  }

  /// The record at `url`, or `nil` when the file is missing *or* does not
  /// decode — the Rust loaders (`load_all`, `load_hashes`) drop damaged
  /// files the same way.
  public func load<Value: Decodable>(_ type: Value.Type, from url: URL) -> Value? {
    let bytes: Data
    do {
      bytes = try Data(contentsOf: url)
    } catch {
      return nil
    }
    do {
      return try KtenDecoder().decode(type, from: bytes)
    } catch {
      return nil
    }
  }

  /// `write_private`: a file a secret should be written — mode `0600`,
  /// created exclusively under a random name, fsynced, then renamed over.
  public func writePrivateFile(_ bytes: Data, to url: URL) throws {
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let name = url.lastPathComponent
    let temporary = url.deletingLastPathComponent()
      .appendingPathComponent(".\(name).tmp-\(randomSuffix())")
    let descriptor = open(
      temporary.path(percentEncoded: false), O_WRONLY | O_CREAT | O_EXCL, 0o600)
    guard descriptor >= 0 else {
      throw posixFailure("create", path: temporary)
    }
    var written: Int = 0
    let all = [UInt8](bytes)
    let result: Int = all.withUnsafeBufferPointer { buffer in
      while written < all.count {
        let count = write(descriptor, buffer.baseAddress! + written, all.count - written)
        if count <= 0 { return -1 }
        written += count
      }
      return 0
    }
    if result != 0 || fsync(descriptor) != 0 {
      let failure = errno
      close(descriptor)
      do {
        try FileManager.default.removeItem(at: temporary)
      } catch {
        noteFailure("remove temporary file", error)
      }
      throw ClientError("write \(temporary.path(percentEncoded: false))", underlying: ClientError(String(cString: strerror(failure))))
    }
    close(descriptor)
    if rename(temporary.path(percentEncoded: false), url.path(percentEncoded: false)) != 0 {
      let failure = errno
      do {
        try FileManager.default.removeItem(at: temporary)
      } catch {
        noteFailure("remove temporary file", error)
      }
      throw ClientError(
        "replace \(url.path(percentEncoded: false))",
        underlying: ClientError(String(cString: strerror(failure))))
    }
  }

  /// Writes bytes whole: a temporary file beside `url`, renamed over it.
  func writeAtomically(_ bytes: Data, to url: URL) throws {
    let name = url.lastPathComponent
    let temporary = url.deletingLastPathComponent()
      .appendingPathComponent(".\(name).tmp-\(randomSuffix())")
    do {
      try bytes.write(to: temporary, options: [])
    } catch {
      throw ClientError("write \(temporary.path(percentEncoded: false))", underlying: error)
    }
    if rename(temporary.path(percentEncoded: false), url.path(percentEncoded: false)) != 0 {
      let failure = errno
      do {
        try FileManager.default.removeItem(at: temporary)
      } catch {
        noteFailure("remove temporary file", error)
      }
      throw ClientError(
        "put \(url.path(percentEncoded: false)) in place",
        underlying: ClientError(String(cString: strerror(failure))))
    }
  }

  /// Runs `body` holding an exclusive `flock` on `url` (created `0600` when
  /// missing). The workspace state file is shared with the File Provider
  /// extension, a separate process: the actor serializes this process, the
  /// lock serializes both.
  public func withExclusiveFileLock<T>(on url: URL, _ body: () throws -> T) throws -> T {
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let descriptor = open(
      url.path(percentEncoded: false), O_RDWR | O_CREAT, 0o600)
    guard descriptor >= 0 else {
      throw posixFailure("lock", path: url)
    }
    guard flock(descriptor, LOCK_EX) == 0 else {
      let failure = errno
      close(descriptor)
      throw ClientError("lock \(url.path(percentEncoded: false))", underlying: ClientError(String(cString: strerror(failure))))
    }
    defer {
      flock(descriptor, LOCK_UN)
      close(descriptor)
    }
    return try body()
  }

  // -- workspace records -----------------------------------------------------------

  /// `workspaces/<id>.kten` — the workspace's state record.
  public func workspaceFile(id workspaceId: String) -> URL {
    workspacesDirectory.appendingPathComponent("\(workspaceId).kten")
  }

  /// `workspaces/<id>.lock` — the cross-process lock `update` holds while
  /// merging and saving state.
  public func workspaceLockFile(id workspaceId: String) -> URL {
    workspacesDirectory.appendingPathComponent("\(workspaceId).lock")
  }

  /// Removes what this machine keeps for a workspace beside its record and
  /// can rebuild: its file-hash cache, and once the record is gone its lock
  /// file. Answers the bytes freed. Nothing of the workspace's own files is
  /// touched.
  @discardableResult
  public func removeDerivedState(id workspaceId: String, includingLock: Bool) -> UInt64 {
    var files = [
      hashesFile(id: workspaceId), scanJournalFile(id: workspaceId), driftCheckFile(id: workspaceId),
    ]
    if includingLock { files.append(workspaceLockFile(id: workspaceId)) }
    var freed: UInt64 = 0
    for file in files {
      let size = statusOf(file)?.size ?? 0
      if unlink(file.path(percentEncoded: false)) == 0 {
        freed += size
      }
    }
    return freed
  }

  /// The state of workspace `workspaceId`, or `nil` when absent or damaged.
  /// A `.json` file left by the Rust daemon still reads.
  public func loadWorkspace(id workspaceId: String) -> WorkspaceState? {
    if let state: WorkspaceState = load(WorkspaceState.self, from: workspaceFile(id: workspaceId)) {
      return state
    }
    let legacy = workspacesDirectory.appendingPathComponent("\(workspaceId).json")
    let bytes: Data
    do {
      bytes = try Data(contentsOf: legacy)
    } catch {
      return nil
    }
    do {
      return try JSONDecoder().decode(WorkspaceState.self, from: bytes)
    } catch {
      return nil
    }
  }

  /// Every workspace on record (`WorkspaceState::load_all`): both Kten
  /// records and JSON files the Rust daemon wrote. A workspace present in
  /// both forms is one workspace, not two: the Kten record is the one the
  /// Swift daemon keeps current, while the JSON remains only for migration.
  public func loadWorkspaces() -> [WorkspaceState] {
    let names: [String]
    do {
      names = try FileManager.default.contentsOfDirectory(
        atPath: workspacesDirectory.path(percentEncoded: false))
    } catch {
      return []
    }
    var migrated: [String: WorkspaceState] = [:]
    var legacy: [String: WorkspaceState] = [:]
    for name in names {
      let url = workspacesDirectory.appendingPathComponent(name)
      if name.hasSuffix(".kten"),
        let state: WorkspaceState = load(WorkspaceState.self, from: url)
      {
        migrated[state.id] = state
      } else if name.hasSuffix(".json") {
        do {
          let bytes = try Data(contentsOf: url)
          let state = try JSONDecoder().decode(WorkspaceState.self, from: bytes)
          legacy[state.id] = state
        } catch {
          continue
        }
      }
    }
    for (workspaceId, state) in legacy where migrated[workspaceId] == nil {
      migrated[workspaceId] = state
    }
    return Array(migrated.values)
  }

  /// Saves a workspace record privately (`0600`), as `save()` did.
  public func saveWorkspace(_ state: WorkspaceState) throws {
    let bytes = try KtenEncoder().encode(state)
    try writePrivateFile(bytes, to: workspaceFile(id: state.id))
  }

  /// `workspaces/<id>.drift`: the last conflict check of the daemon's
  /// upkeep, carried into the next one (``DriftCheck``). Kept out of the
  /// workspace record, which every daemon start decodes.
  public func driftCheckFile(id workspaceId: String) -> URL {
    workspacesDirectory.appendingPathComponent("\(workspaceId).drift")
  }

  /// `workspaces/<id>.scan`: the last whole-workspace status scan and the
  /// file-system event id it covers, so a restarted daemon replays the
  /// changes since then instead of walking the whole tree again.
  public func scanJournalFile(id workspaceId: String) -> URL {
    workspacesDirectory.appendingPathComponent("\(workspaceId).scan")
  }

  /// `workspaces/<id>.hashes`: the file-hash cache the scanner reuses while
  /// size and mtime are unchanged.
  public func hashesFile(id workspaceId: String) -> URL {
    workspacesDirectory.appendingPathComponent("\(workspaceId).hashes")
  }

  /// The cached hashes, keyed by absolute file path; empty when absent.
  /// Current files use the compact binary rows below; rows written by the
  /// Kten version still decode once and are rewritten binary on the next
  /// scan. At monorepo size the difference is the whole daemon-start cost:
  /// Kten repeatedly materializes every field name of every row.
  public func loadFileHashes(id workspaceId: String) -> [String: CachedFileHash] {
    let url = hashesFile(id: workspaceId)
    let bytes: Data
    do {
      bytes = try Data(contentsOf: url)
    } catch {
      return [:]
    }
    if bytes.starts(with: rootedFileHashCacheMagic) {
      guard let (root, rows) = decodeRootedFileHashCache(bytes) else { return [:] }
      return Dictionary(
        rows.map { key, row in
          var row = row
          row.path = joinFileSystemPath(root, key)
          return (row.path, row)
        },
        uniquingKeysWith: { _, last in last })
    }
    if bytes.starts(with: fileHashCacheMagic) {
      return decodeFileHashCache(bytes)
    }
    guard let rows: [CachedFileHash] = load([CachedFileHash].self, from: url)
    else { return [:] }
    return Dictionary(rows.map { ($0.path, $0) }, uniquingKeysWith: { _, last in last })
  }

  /// The cached hashes of the files under `root`, keyed by their path
  /// relative to it: what a workspace keeps in memory. A row's own `path` is
  /// empty, since the key already is that path; a second copy of every path
  /// doubled the cache's string footprint. Rows of files outside `root` (a
  /// workspace whose folder moved) are dropped.
  public func loadFileHashes(id workspaceId: String, root: String) -> [String: CachedFileHash] {
    let bytes: Data
    do {
      bytes = try Data(contentsOf: hashesFile(id: workspaceId))
    } catch {
      return [:]
    }
    if bytes.starts(with: rootedFileHashCacheMagic) {
      guard let (storedRoot, rows) = decodeRootedFileHashCache(bytes), storedRoot == root
      else { return [:] }
      return rows
    }
    var relative: [String: CachedFileHash] = [:]
    for row in loadFileHashes(id: workspaceId).values {
      guard let path = relativeWorkspacePath(row.path, root: root) else { continue }
      var row = row
      row.path = ""
      relative[path] = row
    }
    return relative
  }

  /// Persists the hash cache of the files under `root`, keyed by their path
  /// relative to it (a row's own `path` is not read). The root is written
  /// once and blob ids as 32 bytes, so a row costs its relative path and 76
  /// bytes: about half of a row that repeats the workspace's absolute path
  /// and a hex id. With fifty mounts of one large repository this is the
  /// per-mount state that adds up. Rows are encoded straight from the sorted
  /// keys, with no second dictionary or copy of every path.
  public func saveFileHashes(
    id workspaceId: String, root: String, relative rows: [String: CachedFileHash]
  ) throws {
    let url = hashesFile(id: workspaceId)
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try writeAtomically(encodeRootedFileHashCache(root: root, rows), to: url)
  }

  /// Persists the hash cache beside the workspace state — written aside and
  /// renamed, like `save_hashes`.
  public func saveFileHashes(id workspaceId: String, _ hashes: [String: CachedFileHash]) throws {
    let rows = hashes.values.sorted { $0.path < $1.path }
    let url = hashesFile(id: workspaceId)
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try writeAtomically(encodeFileHashCache(rows, count: rows.count), to: url)
  }

  // -- the snapshot index -----------------------------------------------------------

  /// The file a sequence's file list is kept in — `view.rs`'s
  /// `snapshots/{repo}-{seq}-{fnv(prefix)}` layout, now Kten.
  public func snapshotFile(repo: String, sequence: UInt64, prefix: String) -> URL {
    snapshotsDirectory.appendingPathComponent(
      "\(sanitize(repo))-\(sequence)-\(String(format: "%016x", fnvHash(prefix))).kten")
  }

  /// A cached snapshot, or `nil` when absent or damaged. Snapshot caches use
  /// a compact row binary: Kten's object-per-field document is fine for small
  /// records, but decoding it for a monorepo file list allocates several times
  /// the data the scan actually keeps. Damaged rows simply miss the cache and
  /// are fetched again, which is the self-repairing behavior the spec asks for.
  public func loadSnapshot(repo: String, sequence: UInt64, prefix: String) -> SnapshotDocument? {
    let url = snapshotFile(repo: repo, sequence: sequence, prefix: prefix)
    if let bytes = try? Data(contentsOf: url),
      let compact = SnapshotRowCodec.decode(bytes, expectedSequence: sequence)
    {
      return compact
    }
    // Snapshots written before the compact cache are still valid immutable
    // answers; read them once, and the next save rewrites the row binary.
    return load(SnapshotDocument.self, from: url)
  }

  /// The newest cached file list of `prefix` at a sequence below `sequence`,
  /// to carry forward by what changed since instead of listing every file
  /// again. Reads the snapshot folder's names, which the cache trim keeps
  /// short, and decodes one list.
  public func newestSnapshot(
    repo: String, before sequence: UInt64, prefix: String
  ) -> SnapshotDocument? {
    let head = "\(sanitize(repo))-"
    let tail = "-\(String(format: "%016x", fnvHash(prefix))).kten"
    guard FileManager.default.fileExists(atPath: snapshotsDirectory.path) else { return nil }
    let names: [String]
    do {
      names = try FileManager.default.contentsOfDirectory(atPath: snapshotsDirectory.path)
    } catch {
      noteFailure("listing cached file snapshots; fetching from the server instead", error)
      return nil
    }
    let older = names.compactMap { name -> UInt64? in
      guard name.hasPrefix(head), name.hasSuffix(tail) else { return nil }
      return UInt64(name.dropFirst(head.count).dropLast(tail.count))
    }.filter { $0 < sequence }
    for candidate in older.sorted(by: >) {
      if let snapshot = loadSnapshot(repo: repo, sequence: candidate, prefix: prefix) {
        return snapshot
      }
    }
    return nil
  }

  /// Keeps a sequence's file list; a sequence never changes.
  public func saveSnapshot(_ snapshot: SnapshotDocument, repo: String, sequence: UInt64, prefix: String) throws {
    try FileManager.default.createDirectory(
      at: snapshotsDirectory, withIntermediateDirectories: true)
    try writeAtomically(
      SnapshotRowCodec.encode(snapshot),
      to: snapshotFile(repo: repo, sequence: sequence, prefix: prefix))
  }
}

/// Compact binary encoding of one immutable `/files` answer.
///
/// Layout is little endian: an eight-byte magic/version, the sequence, the
/// row count, then rows of `[path length, blob length, flags, size-or-max]`
/// (flags: bit 0 executable, bit 1 a symbolic link)
/// followed by their UTF-8 bytes and a BLAKE3 digest of every preceding
/// byte. The format is deliberately trivial to validate: any truncation or
/// inconsistent length rejects the whole cache,
/// after which the caller fetches the immutable snapshot again.
enum SnapshotRowCodec {
  /// Version 3 added the link bit; version 2 caches lost it, so they are
  /// not read (the snapshot is fetched again).
  private static let magic = Array("CSNAP003".utf8)

  static func encode(_ document: SnapshotDocument) -> Data {
    var out = Data()
    out.reserveCapacity(24 + 32 + document.items.count * 96)
    out.append(contentsOf: magic)
    appendLittleEndian(document.sequence, to: &out)
    appendLittleEndian(UInt64(document.items.count), to: &out)
    for item in document.items {
      let path = Array(item.path.utf8)
      let blob = Array(item.blob.utf8)
      appendLittleEndian(UInt32(path.count), to: &out)
      appendLittleEndian(UInt32(blob.count), to: &out)
      out.append((item.executable ? 1 : 0) | (item.link ? 2 : 0))
      appendLittleEndian(item.size ?? UInt64.max, to: &out)
      out.append(contentsOf: path)
      out.append(contentsOf: blob)
    }
    out.append(cacheDigest(out))
    return out
  }

  static func decode(_ bytes: Data, expectedSequence: UInt64) -> SnapshotDocument? {
    if bytes.count < 24 + 32 { return nil }
    let decoded = bytes.withUnsafeBytes { buffer -> SnapshotDocument? in
      guard let base = buffer.baseAddress else { return nil }
      func byte(_ offset: Int) -> UInt8 {
        base.load(fromByteOffset: offset, as: UInt8.self)
      }
      func integer<T: FixedWidthInteger>(_ type: T.Type, at offset: Int) -> T {
        T(littleEndian: base.loadUnaligned(fromByteOffset: offset, as: T.self))
      }
      for index in 0..<magic.count where byte(index) != magic[index] { return nil }
      let contentCount = bytes.count - 32
      let digest = BLAKE3()
      digest.update(bytes: UnsafeRawBufferPointer(rebasing: buffer[..<contentCount]))
      let expected = digest.finalizeData()
      guard expected.count == 32 else { return nil }
      var digestDifference = 0
      for index in 0..<32 {
        digestDifference |= Int(byte(contentCount + index) ^ expected[index])
      }
      guard digestDifference == 0 else { return nil }
      let sequence = integer(UInt64.self, at: 8)
      guard sequence == expectedSequence else { return nil }
      let count64 = integer(UInt64.self, at: 16)
      guard count64 <= UInt64(Int.max) else { return nil }
      let count = Int(count64)
      // A row is at least seventeen fixed bytes, so an impossible count is
      // corrupt no matter what the variable lengths claim. This also bounds
      // the reserve below before hostile lengths can allocate memory.
      guard count <= max(0, contentCount - 24) / 17 else { return nil }
      var items: [SnapshotFile] = []
      items.reserveCapacity(count)
      var offset = 24
      for _ in 0..<count {
        guard offset + 17 <= contentCount else { return nil }
        let pathLength = Int(integer(UInt32.self, at: offset))
        let blobLength = Int(integer(UInt32.self, at: offset + 4))
        let flags = byte(offset + 8)
        let executable = flags & 1 != 0
        let link = flags & 2 != 0
        let sizeValue = integer(UInt64.self, at: offset + 9)
        offset += 17
        guard pathLength <= contentCount - offset,
          blobLength <= contentCount - offset - pathLength
        else { return nil }
        guard let path = String(
          bytes: buffer[offset..<(offset + pathLength)], encoding: .utf8),
          !path.isEmpty
        else { return nil }
        offset += pathLength
        guard let blob = String(
          bytes: buffer[offset..<(offset + blobLength)], encoding: .utf8),
          isBlobId(blob)
        else { return nil }
        offset += blobLength
        items.append(
          SnapshotFile(
            path: path,
            blob: blob,
            executable: executable,
            size: sizeValue == UInt64.max ? nil : sizeValue,
            link: link))
      }
      guard offset == contentCount else { return nil }
      return SnapshotDocument(sequence: sequence, items: items)
    }
    return decoded
  }

  private static func appendLittleEndian<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
    var value = value.littleEndian
    withUnsafeBytes(of: &value) { data.append(contentsOf: $0) }
  }
}

/// One row of the `<id>.hashes` cache: a file's blob id, good while the
/// metadata that can observe a rewrite stays the same. Size and `mtime` are
/// the compatibility pair from the Rust cache; inode, `ctime` and mode close
/// the holes they leave (a mode-only edit, or a replacement written with the
/// old times).
public struct CachedFileHash: Codable, Sendable, Equatable {
  /// The absolute path of the file on disk.
  public var path: String
  /// `st_size`.
  public var length: UInt64
  /// Whole seconds of `mtime` since the epoch.
  public var seconds: Int64
  /// The nanosecond part of `mtime`.
  public var nanoseconds: UInt32
  /// `st_ino`, where the filesystem supplies one.
  public var inode: UInt64
  /// Whole seconds of `ctime` since the epoch.
  public var changedSeconds: Int64
  /// The nanosecond part of `ctime`.
  public var changedNanoseconds: UInt32
  /// `st_mode & 0o7777` — the executable bit included.
  public var mode: UInt32
  /// The BLAKE3 id of the contents.
  public var blobId: String

  public init(
    path: String, length: UInt64, seconds: Int64, nanoseconds: UInt32,
    inode: UInt64 = 0, changedSeconds: Int64 = 0, changedNanoseconds: UInt32 = 0,
    mode: UInt32 = 0, blobId: String
  ) {
    // One repository layout means every workspace scans the same relative
    // paths; interning keeps the path and blob bytes once per daemon.
    self.path = StringInterner.intern(path)
    self.length = length
    self.seconds = seconds
    self.nanoseconds = nanoseconds
    self.inode = inode
    self.changedSeconds = changedSeconds
    self.changedNanoseconds = changedNanoseconds
    self.mode = mode
    self.blobId = StringInterner.intern(blobId)
  }

  private enum CodingKeys: String, CodingKey {
    case path, length, seconds, nanoseconds, inode, changedSeconds, changedNanoseconds, mode, blobId
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    path = StringInterner.intern(try container.decode(String.self, forKey: .path))
    length = try container.decode(UInt64.self, forKey: .length)
    seconds = try container.decode(Int64.self, forKey: .seconds)
    nanoseconds = try container.decode(UInt32.self, forKey: .nanoseconds)
    // Rows written before the metadata cache carried identity decode as
    // zeroes. No live file has inode zero, so they miss once and are then
    // rewritten with the full stamp.
    inode = try container.decodeIfPresent(UInt64.self, forKey: .inode) ?? 0
    changedSeconds = try container.decodeIfPresent(Int64.self, forKey: .changedSeconds) ?? 0
    changedNanoseconds = try container.decodeIfPresent(UInt32.self, forKey: .changedNanoseconds) ?? 0
    mode = try container.decodeIfPresent(UInt32.self, forKey: .mode) ?? 0
    blobId = StringInterner.intern(try container.decode(String.self, forKey: .blobId))
  }
}

// MARK: - compact file-hash cache rows

/// `CAIRNH02`: fixed-width little-endian rows plus a BLAKE3 digest. This is
/// a local cache, not an interchange document; keeping it opaque and
/// length-prefixed lets a
/// daemon load hundreds of thousands of rows without a generic document
/// decoder on the daemon-start path.
private let fileHashCacheMagic = Data([0x43, 0x41, 0x49, 0x52, 0x4E, 0x48, 0x30, 0x32])

private func appendLittleEndian<Integer: FixedWidthInteger>(
  _ value: Integer, to bytes: inout Data
) {
  var little = value.littleEndian
  withUnsafeBytes(of: &little) { raw in
    bytes.append(contentsOf: raw)
  }
}

private func appendLengthPrefixed(_ text: String, to bytes: inout Data) {
  let utf8 = Array(text.utf8)
  appendLittleEndian(UInt32(utf8.count), to: &bytes)
  bytes.append(contentsOf: utf8)
}

private func encodeFileHashCache<Rows: Sequence>(
  _ rows: Rows, count: Int
) -> Data where Rows.Element == CachedFileHash {
  var bytes = Data()
  bytes.reserveCapacity(1024 + count * 128)
  bytes.append(fileHashCacheMagic)
  appendLittleEndian(UInt64(count), to: &bytes)
  for row in rows {
    appendLengthPrefixed(row.path, to: &bytes)
    appendLengthPrefixed(row.blobId, to: &bytes)
    appendLittleEndian(row.length, to: &bytes)
    appendLittleEndian(row.seconds, to: &bytes)
    appendLittleEndian(row.nanoseconds, to: &bytes)
    appendLittleEndian(row.inode, to: &bytes)
    appendLittleEndian(row.changedSeconds, to: &bytes)
    appendLittleEndian(row.changedNanoseconds, to: &bytes)
    appendLittleEndian(row.mode, to: &bytes)
  }
  bytes.append(cacheDigest(bytes))
  return bytes
}

/// Version 3: `CAIRNH03`, the root once, then rows with paths relative to
/// it and binary blob ids, and the BLAKE3 digest of all of it.
private let rootedFileHashCacheMagic = Data([0x43, 0x41, 0x49, 0x52, 0x4E, 0x48, 0x30, 0x33])

/// The 32 bytes a 64-digit hex blob id stands for.
private func blobIdBytes(_ id: String) -> [UInt8]? {
  guard isBlobId(id) else { return nil }
  var bytes: [UInt8] = []
  bytes.reserveCapacity(32)
  var high: UInt8?
  for unit in id.utf8 {
    let nibble: UInt8
    switch unit {
    case 48 ... 57: nibble = unit - 48
    case 65 ... 70: nibble = unit - 55
    default: nibble = unit - 87
    }
    if let first = high {
      bytes.append(first << 4 | nibble)
      high = nil
    } else {
      high = nibble
    }
  }
  return bytes
}

private func encodeRootedFileHashCache(root: String, _ rows: [String: CachedFileHash]) -> Data {
  var bytes = Data()
  bytes.reserveCapacity(1024 + rows.count * 120)
  bytes.append(rootedFileHashCacheMagic)
  appendLengthPrefixed(root, to: &bytes)
  let kept = rows.keys.sorted().compactMap { path in
    rows[path].flatMap { row in blobIdBytes(row.blobId).map { (path, row, $0) } }
  }
  appendLittleEndian(UInt64(kept.count), to: &bytes)
  for (path, row, id) in kept {
    appendLengthPrefixed(path, to: &bytes)
    bytes.append(contentsOf: id)
    appendLittleEndian(row.length, to: &bytes)
    appendLittleEndian(row.seconds, to: &bytes)
    appendLittleEndian(row.nanoseconds, to: &bytes)
    appendLittleEndian(row.inode, to: &bytes)
    appendLittleEndian(row.changedSeconds, to: &bytes)
    appendLittleEndian(row.changedNanoseconds, to: &bytes)
    appendLittleEndian(row.mode, to: &bytes)
  }
  bytes.append(cacheDigest(bytes))
  return bytes
}

/// The root and the rows keyed by relative path (each row's own `path`
/// empty), or nil when the file is damaged.
private func decodeRootedFileHashCache(_ bytes: Data) -> (String, [String: CachedFileHash])? {
  guard bytes.count >= rootedFileHashCacheMagic.count + 4 + 8 + 32 else { return nil }
  let contentCount = bytes.count - 32
  let expected = cacheDigest(bytes, count: contentCount)
  guard expected.count == 32 else { return nil }
  var digestDifference = 0
  for index in 0..<32 {
    digestDifference |= Int(bytes[bytes.startIndex + contentCount + index] ^ expected[index])
  }
  guard digestDifference == 0 else { return nil }
  var reader = FileHashCacheReader(
    bytes: bytes, offset: rootedFileHashCacheMagic.count, end: contentCount)
  guard let root = reader.readText(), let count = reader.read(UInt64.self) else { return nil }
  // A row is at least a one-byte path with its prefix, 32 id bytes and 44
  // metadata bytes (81 in all).
  guard count <= UInt64(max(0, contentCount - reader.offset) / 81) else { return nil }
  let hex = Array("0123456789abcdef".utf8)
  var rows: [String: CachedFileHash] = [:]
  rows.reserveCapacity(Int(count))
  for _ in 0 ..< count {
    guard let path = reader.readText(), !path.isEmpty, reader.offset + 32 <= contentCount
    else { return nil }
    var idText = [UInt8]()
    idText.reserveCapacity(64)
    for index in reader.offset ..< reader.offset + 32 {
      let byte = bytes[bytes.startIndex + index]
      idText.append(hex[Int(byte >> 4)])
      idText.append(hex[Int(byte & 0x0F)])
    }
    reader.offset += 32
    guard let length = reader.read(UInt64.self),
      let seconds = reader.read(Int64.self),
      let nanoseconds = reader.read(UInt32.self),
      let inode = reader.read(UInt64.self),
      let changedSeconds = reader.read(Int64.self),
      let changedNanoseconds = reader.read(UInt32.self),
      let mode = reader.read(UInt32.self)
    else { return nil }
    rows[StringInterner.intern(path)] = CachedFileHash(
      path: "", length: length, seconds: seconds, nanoseconds: nanoseconds,
      inode: inode, changedSeconds: changedSeconds,
      changedNanoseconds: changedNanoseconds, mode: mode,
      blobId: String(decoding: idText, as: UTF8.self))
  }
  guard reader.offset == contentCount else { return nil }
  return (root, rows)
}

private struct FileHashCacheReader {
  var bytes: Data
  var offset = 0
  var end: Int

  mutating func read<Integer: FixedWidthInteger>(_ type: Integer.Type) -> Integer? {
    let width = Integer.bitWidth / 8
    guard offset + width <= end else { return nil }
    var value = UInt64(0)
    for index in 0 ..< width {
      value |= UInt64(bytes[offset + index]) << UInt64(index * 8)
    }
    offset += width
    return Integer(truncatingIfNeeded: value)
  }

  mutating func readText() -> String? {
    guard let count = read(UInt32.self), Int(count) <= end - offset else { return nil }
    let start = offset
    offset += Int(count)
    return String(bytes: bytes[start ..< offset], encoding: .utf8)
  }
}

private func decodeFileHashCache(_ bytes: Data) -> [String: CachedFileHash] {
  guard bytes.count >= fileHashCacheMagic.count + 8 + 32 else { return [:] }
  let contentCount = bytes.count - 32
  let expected = cacheDigest(bytes, count: contentCount)
  guard expected.count == 32 else { return [:] }
  var digestDifference = 0
  for index in 0..<32 {
    digestDifference |= Int(bytes[contentCount + index] ^ expected[index])
  }
  guard digestDifference == 0 else { return [:] }
  var reader = FileHashCacheReader(
    bytes: bytes, offset: fileHashCacheMagic.count, end: contentCount)
  guard let count = reader.read(UInt64.self), count < UInt64(Int.max) else { return [:] }
  // A row is at least a one-byte path, a 64-byte blob id, both length
  // prefixes, and 44 fixed metadata bytes (117 in all). Reject impossible
  // counts before reserveCapacity trusts them.
  guard count <= UInt64(max(0, contentCount - fileHashCacheMagic.count - 8) / 117) else {
    return [:]
  }
  var rows: [String: CachedFileHash] = [:]
  rows.reserveCapacity(Int(count))
  for _ in 0 ..< count {
    guard let path = reader.readText(),
      let blobId = reader.readText(),
      let length = reader.read(UInt64.self),
      let seconds = reader.read(Int64.self),
      let nanoseconds = reader.read(UInt32.self),
      let inode = reader.read(UInt64.self),
      let changedSeconds = reader.read(Int64.self),
      let changedNanoseconds = reader.read(UInt32.self),
      let mode = reader.read(UInt32.self)
    else { return [:] }
    guard !path.isEmpty, isBlobId(blobId) else { return [:] }
    rows[StringInterner.intern(path)] = CachedFileHash(
      path: path, length: length, seconds: seconds, nanoseconds: nanoseconds,
      inode: inode, changedSeconds: changedSeconds,
      changedNanoseconds: changedNanoseconds, mode: mode, blobId: blobId)
  }
  guard reader.offset == contentCount else { return [:] }
  return rows
}

/// One file of a cached snapshot, a row of the server's `/files` answer.
public struct SnapshotFile: Codable, Sendable, Equatable {
  public var path: String
  /// The contents, or a link's target.
  public var blob: String
  public var executable: Bool
  public var size: UInt64?
  /// A symbolic link.
  public var link: Bool

  public init(
    path: String, blob: String, executable: Bool, size: UInt64? = nil, link: Bool = false
  ) {
    self.path = StringInterner.intern(path)
    self.blob = StringInterner.intern(blob)
    self.executable = executable
    self.size = size
    self.link = link
  }

  private enum CodingKeys: String, CodingKey { case path, blob, executable, size, link }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    path = StringInterner.intern(try container.decode(String.self, forKey: .path))
    blob = StringInterner.intern(try container.decode(String.self, forKey: .blob))
    executable = try container.decode(Bool.self, forKey: .executable)
    size = try container.decodeIfPresent(UInt64.self, forKey: .size)
    // Snapshots kept before links existed have none.
    link = try container.decodeIfPresent(Bool.self, forKey: .link) ?? false
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(path, forKey: .path)
    try container.encode(blob, forKey: .blob)
    try container.encode(executable, forKey: .executable)
    try container.encodeIfPresent(size, forKey: .size)
    try container.encode(link, forKey: .link)
  }
}

/// A sequence's whole file list on disk (`view::snapshot`'s kept request).
public struct SnapshotDocument: Codable, Sendable, Equatable {
  public var sequence: UInt64
  public var items: [SnapshotFile]

  public init(sequence: UInt64, items: [SnapshotFile]) {
    self.sequence = sequence
    self.items = items
  }
}

/// `sanitize`: a repository name safe inside a filename.
func sanitize(_ name: String) -> String {
  String(name.map { character in
    character.isASCII && (character.isLetter || character.isNumber) || character == "-"
      || character == "_" ? character : "_"
  })
}

/// `.{name}.{hex}`-style entropy for temporary names — Rust's `rand::random`.
func randomSuffix() -> String {
  String(format: "%016x", UInt64.random(in: UInt64.min ... UInt64.max))
}
