import Foundation

/// Scans own their table exclusively. Between operations, idle tables share
/// a process-wide allowance. Eviction only discards validated hash hints.
/// The key belongs to a single live Workspace instance, even after a remount.
final class IdleHashTables: @unchecked Sendable {
  typealias Rows = [String: CachedFileHash]
  static let shared = IdleHashTables(rowLimit: 700_000, tableLimit: 12)

  private let lock = NSLock()
  private let rowLimit: Int
  private let tableLimit: Int
  private var count = 0
  private var tables: [UUID: Rows] = [:]
  private var order: [UUID] = []

  init(rowLimit: Int, tableLimit: Int) {
    self.rowLimit = rowLimit
    self.tableLimit = tableLimit
  }

  /// Taking a table removes the shared reference before the first write.
  func take(_ key: UUID) -> Rows? {
    lock.lock()
    defer { lock.unlock() }
    guard let rows = tables.removeValue(forKey: key) else { return nil }
    count -= rows.count
    order.removeAll { $0 == key }
    return rows
  }

  func park(_ rows: Rows, for key: UUID) {
    var dropped: [Rows] = []
    lock.lock()
    if let previous = tables.removeValue(forKey: key) {
      count -= previous.count
      order.removeAll { $0 == key }
      dropped.append(previous)
    }
    if rows.count <= rowLimit && tableLimit > 0 {
      while count + rows.count > rowLimit || order.count >= tableLimit {
        if let old = tables.removeValue(forKey: order.removeFirst()) {
          count -= old.count
          dropped.append(old)
        }
      }
      order.append(key)
      tables[key] = rows
      count += rows.count
    }
    lock.unlock()
    // Releasing millions of strings under the lock stalls unrelated mounts.
    withExtendedLifetime(dropped) {}
  }
}
