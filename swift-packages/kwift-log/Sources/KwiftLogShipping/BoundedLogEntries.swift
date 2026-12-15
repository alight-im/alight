import Foundation

/// A synchronous logging backend cannot suspend. The lock protects only
/// the ring and its counters. Retired slots release their strings at once,
/// including during a prolonged outage with no reader.
final class BoundedLogEntries: @unchecked Sendable {
  private let lock = NSLock()
  private var stored: [String?]
  private var head = 0
  private var count = 0
  private var bytes = 0
  private var finished = false
  private var dropped = 0
  private let byteLimit: Int
  private let entryLimit: Int

  init(limit: Int, byteLimit: Int = 2 << 20, entryLimit: Int = 4 << 10) {
    precondition(limit > 0 && byteLimit > 0 && entryLimit > 0)
    stored = Array(repeating: nil, count: limit)
    self.byteLimit = byteLimit
    self.entryLimit = min(entryLimit, byteLimit)
  }

  /// Entries evicted by either the byte or the count bound.
  var droppedCount: Int {
    lock.lock()
    defer { lock.unlock() }
    return dropped
  }

  /// Keep the beginning of an oversized event, ending at a scalar boundary.
  /// The original stays available on the process's standard error.
  private func bounded(_ entry: String) -> String {
    guard entry.utf8.count > entryLimit else { return entry }
    let marker = entryLimit >= 3 ? "…" : ""
    var result = ""
    var remaining = entryLimit - marker.utf8.count
    for scalar in entry.unicodeScalars {
      remaining -= scalar.utf8.count
      if remaining < 0 { break }
      result.unicodeScalars.append(scalar)
    }
    return result + marker
  }

  @discardableResult
  func append(_ entry: String) -> Bool {
    let line = bounded(entry)
    let size = line.utf8.count
    lock.lock()
    defer { lock.unlock() }
    guard !finished else { return false }
    while count == stored.count || size > byteLimit - bytes {
      removeFirst()
      dropped += 1
    }
    stored[(head + count) % stored.count] = line
    count += 1
    bytes += size
    return true
  }

  private func removeFirst() {
    bytes -= stored[head]?.utf8.count ?? 0
    stored[head] = nil
    head = (head + 1) % stored.count
    count -= 1
  }

  /// Upper bound for one JSON string, including quotes and a separator.
  /// Measure only as a line leaves the buffer. Most entries during a
  /// sustained outage will be evicted without any encoding work.
  private static func encodedSize(_ line: String) -> Int {
    line.utf8.reduce(3) { size, byte in
      switch byte {
      case 0...31: size + 6
      case 34, 47, 92: size + 2
      default: size + 1
      }
    }
  }

  /// The caller reserves space for the envelope and retains the encoded
  /// batch separately until accepted or retired.
  func takeFirst(limit: Int, encodedByteLimit: Int = .max) -> [String] {
    lock.lock()
    defer { lock.unlock() }
    var remaining = encodedByteLimit
    var batch: [String] = []
    while batch.count < limit, let line = stored[head] {
      let cost = Self.encodedSize(line)
      guard cost <= remaining else { break }
      remaining -= cost
      batch.append(line)
      removeFirst()
    }
    return batch
  }

  /// Stops accepting new entries but leaves the queue readable.
  func finish() {
    lock.lock()
    finished = true
    lock.unlock()
  }
}
