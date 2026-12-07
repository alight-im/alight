//! The machine cache's eviction index: what makes choosing what to evict
//! cost what is evicted, never what the cache holds.
//!
//! It lives in `<blobs>/.index` and has two parts:
//!
//! - `bytes`: a ledger of the bytes the indexed entries hold, changed under
//!   a lock by every process that adds or removes one. A budget check is one
//!   read of it.
//! - `uses/<hour>`: one append-only journal per hour. Adding an entry, and
//!   serving one whose recorded use is older than the hour, appends its path
//!   (relative to the Cairn home) to the current hour's journal and sets the
//!   file's access time. A line is *live* while the file's access time still
//!   falls in that hour; a later use leaves it stale.
//!
//! Eviction reads the oldest journals first and removes each live entry
//! until enough bytes are free. A stale line costs one `lstat` and is
//! dropped, or moved to the hour its file was last used when nothing else
//! recorded it there; every journal line is read once, so the cost is in
//! proportion to the uses recorded, not to the store.
//!
//! Content-addressed entries are indexed: blobs and folder listings, which
//! are downloaded again when needed. Blobs made here (`BlobCache.store`)
//! count in the ledger but are never in a journal, so no eviction sees them.

import CairnAPIExternalFramework
import Foundation

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#endif

/// The eviction index of one Cairn home's cache.
public struct CacheIndex: Sendable {
  /// The directory entry paths are relative to: the Cairn home.
  public let root: URL
  /// `<blobs>/.index`.
  public let directory: URL

  /// The index for the blob store at `blobsDirectory`; entries anywhere
  /// under its parent (the home) can be indexed.
  public init(blobsDirectory: URL) {
    root = blobsDirectory.deletingLastPathComponent()
    directory = blobsDirectory.appendingPathComponent(".index", isDirectory: true)
  }

  public init(store: LocalStore) {
    self.init(blobsDirectory: store.blobsDirectory)
  }

  var ledgerFile: URL { directory.appendingPathComponent("bytes") }
  var usesDirectory: URL { directory.appendingPathComponent("uses", isDirectory: true) }
  var evictionLock: URL { directory.appendingPathComponent("evict.lock") }

  /// Whether the index was ever built here. A home from before it is
  /// indexed once (`rebuild`) before eviction trusts it.
  public var exists: Bool {
    FileManager.default.fileExists(atPath: ledgerFile.path(percentEncoded: false))
  }

  /// The hour a time falls in: the journal it belongs to.
  static func hour(of date: Date) -> Int64 {
    Int64((date.timeIntervalSince1970 / 3600).rounded(.down))
  }

  /// Journal names sort as numbers.
  static func journalName(_ hour: Int64) -> String {
    let digits = String(max(0, hour))
    return String(repeating: "0", count: max(0, 10 - digits.count)) + digits
  }

  private func relative(_ file: URL) -> String? {
    let rootPath = root.path(percentEncoded: false)
    let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
    let path = file.path(percentEncoded: false)
    guard path.hasPrefix(prefix) else { return nil }
    let tail = String(path.dropFirst(prefix.count))
    return tail.isEmpty || tail.contains("\n") ? nil : tail
  }

  // MARK: - recording

  /// A new entry of `size` bytes at `file`. `evictable: false` counts it
  /// in the ledger without journaling it (a blob made here).
  public func added(_ file: URL, size: UInt64, evictable: Bool = true) {
    adjustLedger(by: Int64(clamping: size))
    if evictable {
      journal(file, at: Date())
    }
  }

  /// An entry of `size` bytes left the cache.
  public func removed(size: UInt64) {
    adjustLedger(by: -Int64(clamping: size))
  }

  /// `file` was used now: journaled in this hour. Callers do this only
  /// when they move its access time, so a use costs at most one line an
  /// hour.
  public func used(_ file: URL) {
    journal(file, at: Date())
  }

  private func journal(_ file: URL, at date: Date) {
    guard let line = relative(file) else { return }
    append([line], toHour: Self.hour(of: date))
  }

  /// Appends whole lines to an hour's journal. `O_APPEND` writes under the
  /// pipe buffer size are not interleaved, so processes never tear a line.
  private func append(_ lines: [String], toHour hour: Int64) {
    guard !lines.isEmpty else { return }
    let file = usesDirectory.appendingPathComponent(Self.journalName(hour))
    var descriptor = open(file.path(percentEncoded: false), O_WRONLY | O_APPEND | O_CREAT, 0o600)
    if descriptor < 0 && errno == ENOENT {
      makeDirectories(usesDirectory)
      descriptor = open(file.path(percentEncoded: false), O_WRONLY | O_APPEND | O_CREAT, 0o600)
    }
    guard descriptor >= 0 else {
      noteFailure("journal a cache use", ClientError(String(cString: strerror(errno))))
      return
    }
    defer { close(descriptor) }
    var batch = Data()
    for line in lines {
      let bytes = Data((line + "\n").utf8)
      if batch.count + bytes.count > 4000 {
        writeAll(descriptor, batch)
        batch.removeAll(keepingCapacity: true)
      }
      batch.append(bytes)
    }
    writeAll(descriptor, batch)
  }

  private func writeAll(_ descriptor: Int32, _ data: Data) {
    guard !data.isEmpty else { return }
    data.withUnsafeBytes { raw in
      guard let base = raw.baseAddress else { return }
      var written = 0
      while written < raw.count {
        let result = write(descriptor, base + written, raw.count - written)
        if result < 0 {
          if errno == EINTR { continue }
          return
        }
        written += result
      }
    }
  }

  // MARK: - the ledger

  /// The bytes the indexed entries hold, as recorded.
  public func bytes() -> UInt64 {
    let descriptor = open(ledgerFile.path(percentEncoded: false), O_RDONLY)
    guard descriptor >= 0 else { return 0 }
    defer { close(descriptor) }
    _ = flock(descriptor, LOCK_SH)
    return UInt64(max(0, readLedger(descriptor)))
  }

  /// Sets the ledger: after a full measurement (`rebuild`, `cairn cache`).
  public func setBytes(_ value: UInt64) {
    withLedger { _ in Int64(clamping: value) }
  }

  private func adjustLedger(by delta: Int64) {
    withLedger { current in max(0, current &+ delta) }
  }

  private func withLedger(_ change: (Int64) -> Int64) {
    var descriptor = open(ledgerFile.path(percentEncoded: false), O_RDWR | O_CREAT, 0o600)
    if descriptor < 0 && errno == ENOENT {
      makeDirectories(directory)
      descriptor = open(ledgerFile.path(percentEncoded: false), O_RDWR | O_CREAT, 0o600)
    }
    guard descriptor >= 0 else {
      noteFailure("update the cache ledger", ClientError(String(cString: strerror(errno))))
      return
    }
    defer { close(descriptor) }
    guard flock(descriptor, LOCK_EX) == 0 else { return }
    var value = change(readLedger(descriptor)).littleEndian
    _ = withUnsafeBytes(of: &value) { raw in pwrite(descriptor, raw.baseAddress, 8, 0) }
  }

  private func readLedger(_ descriptor: Int32) -> Int64 {
    var value: Int64 = 0
    let count = withUnsafeMutableBytes(of: &value) { raw in pread(descriptor, raw.baseAddress, 8, 0) }
    return count == 8 ? Int64(littleEndian: value) : 0
  }

  // MARK: - eviction

  /// What an eviction did.
  public struct Eviction: Sendable, Equatable {
    public var removed = 0
    public var removedBytes: UInt64 = 0
    /// Live entries kept because they are pinned or open.
    public var kept = 0
    /// Journal lines read: the work the eviction did.
    public var linesRead = 0
    public var failures: [String] = []
  }

  /// Removes least recently used entries, oldest hour first, until
  /// `bytesToFree` are gone. `keep` answers whether an entry (its path
  /// relative to the home) must stay: a pinned or conflicted blob. An entry
  /// a reader holds open stays too. The current hour is never evicted.
  public func evict(bytesToFree: UInt64, keep: (String) -> Bool = { _ in false }) -> Eviction {
    var outcome = Eviction()
    guard bytesToFree > 0 else { return outcome }
    // One eviction at a time: two would both rewrite the same journal.
    makeDirectories(directory)
    let lockDescriptor = open(evictionLock.path(percentEncoded: false), O_RDWR | O_CREAT, 0o600)
    guard lockDescriptor >= 0 else { return outcome }
    defer { close(lockDescriptor) }
    guard flock(lockDescriptor, LOCK_EX | LOCK_NB) == 0 else { return outcome }

    let currentHour = Self.hour(of: Date())
    for name in (listDirectory(usesDirectory) ?? []).sorted() {
      guard outcome.removedBytes < bytesToFree else { break }
      guard let hour = Int64(name), hour < currentHour else { continue }
      let journalFile = usesDirectory.appendingPathComponent(name)
      let lines = readLines(journalFile)
      var remaining: [String] = []
      var movedLater: [Int64: [String]] = [:]
      var seen = Set<String>()
      for (position, line) in lines.enumerated() {
        if outcome.removedBytes >= bytesToFree {
          remaining.append(contentsOf: lines[position...].filter { seen.insert($0).inserted })
          break
        }
        outcome.linesRead += 1
        guard seen.insert(line).inserted else { continue }
        let file = root.appendingPathComponent(line)
        guard let status = statusOf(file), status.isFile else { continue }
        let usedHour = Self.hour(of: status.accessed)
        if usedHour > hour {
          // Used again later. When that use was not journaled (the system
          // moved the access time), the entry is moved there, so it is
          // never lost to eviction.
          movedLater[usedHour, default: []].append(line)
          continue
        }
        if keep(line) {
          outcome.kept += 1
          remaining.append(line)
          continue
        }
        switch BlobCache.removeUnlessOpen(file) {
        case .removed:
          outcome.removed += 1
          outcome.removedBytes += status.size
          removed(size: status.size)
          removeEmptyParents(of: file)
        case .inUse:
          outcome.kept += 1
          remaining.append(line)
        case .failed(let reason):
          outcome.failures.append(reason)
          remaining.append(line)
        }
      }
      for (laterHour, moved) in movedLater {
        append(moved, toHour: min(laterHour, currentHour))
      }
      rewrite(journalFile, with: remaining)
    }
    return outcome
  }

  /// Journal lines (entries) at or before `hour`, without reading files:
  /// what a report or a benchmark counts.
  public func journalLineCount() -> Int {
    (listDirectory(usesDirectory) ?? []).reduce(0) { total, name in
      total + readLines(usesDirectory.appendingPathComponent(name)).count
    }
  }

  private func readLines(_ file: URL) -> [String] {
    do {
      let text = String(decoding: try Data(contentsOf: file), as: UTF8.self)
      return text.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
    } catch {
      return []
    }
  }

  private func rewrite(_ file: URL, with lines: [String]) {
    let path = file.path(percentEncoded: false)
    if lines.isEmpty {
      _ = unlink(path)
      return
    }
    let temporary = path + ".tmp"
    do {
      try Data(lines.map { $0 + "\n" }.joined().utf8).write(to: URL(fileURLWithPath: temporary))
      if rename(temporary, path) != 0 {
        _ = unlink(temporary)
      }
    } catch {
      noteFailure("rewrite a cache journal", error)
    }
  }

  /// Removes the shard folders a removed entry leaves empty, up to the
  /// store's own folder. `rmdir` refuses a folder with anything in it.
  private func removeEmptyParents(of file: URL) {
    var folder = file.deletingLastPathComponent()
    for _ in 0 ..< 2 {
      guard folder.lastPathComponent != "blobs", folder.lastPathComponent != "trees",
        rmdir(folder.path(percentEncoded: false)) == 0
      else { return }
      folder = folder.deletingLastPathComponent()
    }
  }

  // MARK: - building it

  /// Indexes a cache from before the index, from one full measurement:
  /// every blob and folder listing is journaled in the hour it was last
  /// used, and the ledger is set to what was measured. Run once per home
  /// (the daemon's first maintenance, `cairn cache trim`), never on the
  /// eviction path.
  public func rebuild(from survey: MachineCache.Survey) {
    do {
      try FileManager.default.removeItem(at: usesDirectory)
    } catch {
      // No journals yet.
    }
    var byHour: [Int64: [String]] = [:]
    var total: UInt64 = 0
    for blob in survey.blobs {
      total += blob.size
      guard !blob.isLocal, let line = relative(blob.file) else { continue }
      byHour[Self.hour(of: blob.lastUse), default: []].append(line)
    }
    for listing in survey.treeListings {
      total += listing.size
      guard let line = relative(listing.file) else { continue }
      byHour[Self.hour(of: listing.lastUse), default: []].append(line)
    }
    for (hour, lines) in byHour {
      append(lines, toHour: hour)
    }
    setBytes(total)
  }
}

private func makeDirectories(_ url: URL) {
  do {
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
  } catch {
    // The open that follows reports the failure.
  }
}
