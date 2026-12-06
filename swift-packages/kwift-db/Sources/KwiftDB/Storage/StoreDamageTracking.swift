import Logging

private let storageLogger = Logger(label: "kwiftdb.storage")

/// Damage the store has found and works around, the events that report it,
/// and the scrub that looks for it before a read trips on it.
extension Store {
  /// Every damaged table the store knows of, by file number.
  public func knownDamage() -> [StorageDamage] {
    damage.values.sorted { $0.table.count == $1.table.count ? $0.table < $1.table : $0.table.count < $1.table.count }
  }

  /// The store's events: damage found while opening comes first, then each
  /// new damage and each failed upkeep job as it happens. One subscriber; a
  /// new call replaces the previous stream, which finishes.
  public func storageEvents() -> AsyncStream<StorageEvent> {
    eventContinuation?.finish()
    let (stream, continuation) = AsyncStream.makeStream(of: StorageEvent.self, bufferingPolicy: .bufferingNewest(256))
    eventContinuation = continuation
    for found in openingDamage { continuation.yield(.damage(found)) }
    openingDamage = []
    return stream
  }

  /// Records damage once and reports it.
  func recordDamage(_ found: StorageDamage) {
    guard damage[found.table] == nil else { return }
    damage[found.table] = found
    if let eventContinuation { eventContinuation.yield(.damage(found)) } else { openingDamage.append(found) }
  }

  /// Reports a failed upkeep job.
  func reportMaintenanceFailure(operation: String, error: any Error, retryAfterSeconds: Int) {
    storageLogger.warning(
      "\(operation) failed: \(error)", metadata: ["retryAfterSeconds": "\(retryAfterSeconds)"])
    eventContinuation?.yield(.maintenanceFailed(operation: operation, error: "\(error)", retryAfterSeconds: retryAfterSeconds))
  }

  /// Reads every block of each table in `records` and records the ones that
  /// fail. Returns what it found.
  func locateDamage(in records: [TableRecord]) -> [StorageDamage] {
    var found: [StorageDamage] = []
    let scratch = KeptBlocks()
    for record in records {
      guard let table = tables.first(where: { $0.record.number == record.number }) else { continue }
      do {
        try table.validateBlocks(cache: scratch)
      } catch {
        let kind: StorageDamage.Kind = table.unavailable == nil ? .blocks : .unavailable
        let damaged = StorageDamage(record, kind: kind, reason: "\(error)")
        recordDamage(damaged)
        found.append(damaged)
      }
    }
    return found
  }

  /// Reads every block of the next table, in file-number order, wrapping
  /// around: called at a steady pace it checks the whole database, so damage
  /// is found before a read trips on it. Tables already known damaged are
  /// skipped. Reads use their own cache, so the scrub does not evict blocks
  /// that serve requests.
  public func scrubNext() throws -> ScrubStep {
    try ensureOpen()
    let candidates = tables.filter { damage["\($0.record.number)"] == nil }
      .sorted { $0.record.number < $1.record.number }
    guard !candidates.isEmpty else { return ScrubStep(table: nil, damage: nil, passFinished: true, tables: tables.count) }
    let next = scrubCursor.flatMap { cursor in candidates.first { cursor < $0.record.number } } ?? candidates[0]
    scrubCursor = next.record.number
    let scratch = KeptBlocks()
    var found: StorageDamage?
    do {
      try next.validateBlocks(cache: scratch)
    } catch {
      let damaged = StorageDamage(next.record, kind: next.unavailable == nil ? .blocks : .unavailable, reason: "\(error)")
      recordDamage(damaged)
      found = damaged
    }
    return ScrubStep(
      table: "\(next.record.number)", damage: found,
      passFinished: next.record.number == candidates[candidates.count - 1].record.number, tables: tables.count)
  }

  /// Whether compaction must leave the table alone.
  func compactionBlocked(_ table: SortedTable) -> Bool {
    damage["\(table.record.number)"]?.blocksCompaction ?? (table.unavailable != nil)
  }
}
