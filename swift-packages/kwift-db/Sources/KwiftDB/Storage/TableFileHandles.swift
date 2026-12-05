import Foundation

/// A process-wide bound on immutable table descriptors. A table's index and
/// filter remain usable with its descriptor closed, and snapshots already
/// prevent the store from removing the table's path while it can be read.
///
/// The synchronous storage API borrows a reader only for the duration of a
/// read. A shard's condition protects its handle ownership and lets misses
/// wait if every descriptor is borrowed. The lock is released before
/// positional I/O, so independent reads can proceed on the same descriptor.
internal final class TableFileHandles: Sendable {
  static let shared = TableFileHandles(shards: 16, capacityPerShard: 8)

  private final class Shard: @unchecked Sendable {
    struct Entry {
      let file: StorageFile
      var borrowers: Int
      var lastUse: UInt64
    }

    let condition = NSCondition()
    let capacity: Int
    // Both fields are protected by condition.
    var entries: [URL: Entry] = [:]
    var serial: UInt64 = 0

    init(capacity: Int) { self.capacity = capacity }
  }

  private let shards: [Shard]

  init(shards: Int, capacityPerShard: Int) {
    precondition(shards > 0 && capacityPerShard > 0)
    self.shards = (0..<shards).map { _ in Shard(capacity: capacityPerShard) }
  }

  private func shard(for url: URL) -> Shard {
    shards[Int(UInt(bitPattern: url.hashValue) % UInt(shards.count))]
  }

  func withReader<Result>(at url: URL, _ read: (StorageFile) throws -> Result) throws -> Result {
    let shard = shard(for: url)
    let file = try borrow(at: url, from: shard)
    defer {
      shard.condition.lock()
      shard.entries[url]?.borrowers -= 1
      if shard.entries[url]?.borrowers == 0 { shard.condition.broadcast() }
      shard.condition.unlock()
    }
    return try read(file)
  }

  private func borrow(at url: URL, from shard: Shard) throws -> StorageFile {
    shard.condition.lock()
    defer { shard.condition.unlock() }
    while true {
      if var entry = shard.entries[url] {
        shard.serial &+= 1
        entry.lastUse = shard.serial
        entry.borrowers += 1
        shard.entries[url] = entry
        return entry.file
      }
      if shard.entries.count < shard.capacity { break }
      let oldestIdle = shard.entries
        .lazy.filter { $0.value.borrowers == 0 }
        .min { $0.value.lastUse < $1.value.lastUse }
      if let (path, entry) = oldestIdle {
        shard.entries.removeValue(forKey: path)
        try entry.file.close()
        break
      }
      shard.condition.wait()
    }
    let file = try StorageFile.openUncachedReader(at: url)
    shard.serial &+= 1
    shard.entries[url] = Shard.Entry(file: file, borrowers: 1, lastUse: shard.serial)
    return file
  }

  /// Evicts the cached descriptor before its owning table is removed. An
  /// active borrow keeps the descriptor open through the end of its read.
  func invalidate(_ url: URL) throws {
    let shard = shard(for: url)
    shard.condition.lock()
    defer { shard.condition.unlock() }
    while let entry = shard.entries[url], entry.borrowers > 0 {
      shard.condition.wait()
    }
    if let removed = shard.entries.removeValue(forKey: url) {
      shard.condition.broadcast()
      try removed.file.close()
    }
  }

  var openCount: Int {
    shards.reduce(0) { count, shard in
      shard.condition.lock()
      defer { shard.condition.unlock() }
      return count + shard.entries.count
    }
  }
}
