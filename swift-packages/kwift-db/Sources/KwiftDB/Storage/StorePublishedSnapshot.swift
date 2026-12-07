import Foundation

/// The read snapshot a store publishes for `get` and `scan`, so a read never
/// waits for a turn on the store's executor behind writes and upkeep
/// installs, nor pays the hop there and back.
///
/// A change clears it, and the store turn that made the change publishes a
/// new one when reads asked since (``Store/republishForReaders()``);
/// otherwise the next read takes one in a store turn
/// (``Store/currentReadSnapshot()``). A store nobody reads stops taking
/// snapshots after one change.
final class PublishedSnapshot: @unchecked Sendable {
  private let lock = NSLock()
  private var snapshot: StoreReadSnapshot?
  /// Whether a read asked for the snapshot since the last change took it.
  private var read = false

  /// The published snapshot, or nil when the store changed since.
  var current: StoreReadSnapshot? {
    lock.lock()
    defer { lock.unlock() }
    read = true
    return snapshot
  }

  /// Whether a read asked since the last call; resets the answer.
  func takeRead() -> Bool {
    lock.lock()
    defer { lock.unlock() }
    defer { read = false }
    return read
  }

  /// Publishes `snapshot`, taken in the store turn that calls this.
  func publish(_ snapshot: StoreReadSnapshot) {
    lock.lock()
    defer { lock.unlock() }
    self.snapshot = snapshot
  }

  /// Drops the published snapshot; called in the store turn that changes
  /// what reads see, so the next read takes a new one.
  func clear() {
    lock.lock()
    defer { lock.unlock() }
    snapshot = nil
  }
}

extension Store {
  /// The snapshot reads answer from: the published one, or a new one taken
  /// in a store turn when the store changed since.
  nonisolated func currentReadSnapshot() async throws -> StoreReadSnapshot {
    if let snapshot = publishedSnapshot.current { return snapshot }
    return try await takePublishedSnapshot()
  }

  /// Publishes a new snapshot at the end of a store turn that changed what
  /// reads see, when reads asked for one since the last change: a store
  /// that is read while it is written then answers every read from a
  /// published snapshot, rather than sending the first read after each
  /// write onto the store's queue behind the writes and their syncs. A store
  /// only written stops paying after one change.
  func republishForReaders() {
    guard publishedSnapshot.takeRead(), let snapshot = try? readSnapshot() else { return }
    publishedSnapshot.publish(snapshot)
  }

  /// Takes a read snapshot and publishes it for the reads after this one.
  private func takePublishedSnapshot() throws -> StoreReadSnapshot {
    if let snapshot = publishedSnapshot.current { return snapshot }
    let snapshot = try readSnapshot()
    publishedSnapshot.publish(snapshot)
    return snapshot
  }
}
