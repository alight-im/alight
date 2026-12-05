import Foundation

/// The bounded, ordered entry buffer behind ``HTTPLogShipper``.
///
/// Entries live here, not in an unbounded asynchronous stream, while the
/// shipper waits for the service. Writes are synchronous and lock-protected
/// because a logging backend cannot suspend. Once the buffer is full the
/// oldest entry is dropped before the new one is admitted. The head offset
/// and periodic compaction keep both appending and dropping amortized O(1)
/// while capping the array at twice the entry limit.
final class BoundedLogEntries: @unchecked Sendable {
  private let lock = NSLock()
  private var stored: [String] = []
  private var head = 0
  private var finished = false
  private var dropped = 0

  /// The most entries the buffer holds.
  let limit: Int

  init(limit: Int) {
    precondition(limit > 0, "a log shipping buffer must hold at least one entry")
    self.limit = limit
  }

  /// Entries currently waiting, including ones whose first send failed.
  var count: Int {
    lock.lock()
    defer { lock.unlock() }
    return stored.count - head
  }

  /// Entries dropped because the buffer was full, since startup.
  var droppedCount: Int {
    lock.lock()
    defer { lock.unlock() }
    return dropped
  }

  /// Appends `entry`. When full, the oldest waiting entry is dropped first.
  /// Returns false only after the shipper has finished accepting entries.
  @discardableResult
  func append(_ entry: String) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    guard !finished else { return false }
    if stored.count - head >= limit {
      head += 1
      dropped += 1
      compactLocked()
    }
    stored.append(entry)
    return true
  }

  /// Takes up to `limit` oldest entries in send order for one network
  /// attempt. They leave the buffer while in flight so a full buffer cannot
  /// drop them underneath the attempt; a failed attempt puts them back with
  /// ``requeueFront(_:)``.
  func takeFirst(limit: Int) -> [String] {
    lock.lock()
    defer { lock.unlock() }
    let count = min(limit, stored.count - head)
    guard count > 0 else { return [] }
    let batch = Array(stored[head..<(head + count)])
    head += count
    compactLocked()
    return batch
  }

  /// Puts a failed batch back ahead of every entry admitted while it was in
  /// flight. The batch is older than those entries, so excess capacity is
  /// reclaimed from the newest end and the retry never reorders or drops its
  /// own entries.
  func requeueFront(_ batch: [String]) {
    guard !batch.isEmpty else { return }
    lock.lock()
    defer { lock.unlock() }
    if head >= limit { compactLocked() }
    if batch.count <= head {
      let start = head - batch.count
      stored.replaceSubrange(start..<head, with: batch)
      head = start
    } else {
      stored.insert(contentsOf: batch, at: head)
    }
    while stored.count - head > limit {
      stored.removeLast()
      dropped += 1
    }
  }

  /// Stops accepting new entries. Entries already buffered remain readable so
  /// a shutdown flush can send them.
  func finish() {
    lock.lock()
    finished = true
    lock.unlock()
  }

  /// Compacts only after copying past the live entries would matter. During
  /// a full-buffer outage this keeps the backing array bounded even though
  /// removal happens at the head; an empty buffer is reset at once so taking
  /// an acknowledged batch stays O(1) in the common case.
  private func compactLocked() {
    if head == stored.count {
      stored.removeAll(keepingCapacity: true)
      head = 0
    } else if head >= limit {
      stored.removeFirst(head)
      head = 0
    }
  }
}
