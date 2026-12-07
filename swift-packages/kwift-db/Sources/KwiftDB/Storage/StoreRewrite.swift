import Foundation

/// Bulk rewrites: the whole store read once and written once as new sorted
/// tables, with the key ranges a ``StoreRewriter`` names passed through it
/// and every other key kept as it is.
///
/// A migration that moves most keys costs, through ordinary writes, a put
/// and a deletion per key, every byte of them flushed and then compacted
/// down every level. A rewrite instead merges the visible pairs straight
/// into tables at the one level their total size fits, so the store is read
/// once and written once, with no log, memory table or compaction between.
///
/// The new tables are written beside the old ones, synchronized and read
/// back; the manifest naming only them is written last, and the old tables
/// are removed after it. A failure or crash before the manifest leaves the
/// store as it was (the unreferenced new files go at the next open); one
/// after it leaves the rewritten store. A checkpoint taken before the
/// rewrite links the old tables, so restoring it undoes the rewrite.
extension Store {
  /// How many new tables are written at once while the merge goes on: the
  /// merge runs on the store's actor, the writes beside it.
  static let rewriteWritesInFlight = 2

  /// Rewrites the store: the visible pairs of each range in `ranges` go
  /// through `rewriter`, and every pair outside them is kept. The result is
  /// committed as one new version.
  ///
  /// The store must be otherwise idle: no `maintain()` loop, no damaged
  /// table. Writes and checkpoints made while it runs are refused.
  ///
  /// - Parameters:
  ///   - ranges: Ascending, disjoint, non-empty ranges. A rewriter's output
  ///     for a range must stay inside it.
  ///   - rewriter: What the pairs of `ranges` become.
  ///   - interval: The least time between two progress reports.
  ///   - progress: Called with the totals so far, at most once per
  ///     `interval`.
  /// - Returns: The rewriter as the rewrite left it, and what was installed.
  /// - Throws: The rewriter's errors, `KwiftDBError.invalidEncoding` for a
  ///   stream that leaves its range or does not ascend, and storage errors;
  ///   after any of them the store keeps its tables.
  public func rewrite<R: StoreRewriter>(
    _ ranges: [KeyRange], with rewriter: R, reportingEvery interval: Duration = .seconds(3),
    progress: @Sendable (StoreRewriteProgress) -> Void = { _ in }
  ) async throws -> (rewriter: R, summary: StoreRewriteSummary) {
    try checkRewrite(ranges, streamCount: rewriter.streamCount)
    // The store's own upkeep finishes its job and waits out the rewrite. A
    // write while it stops may start it again; stop until none runs (no
    // suspension follows before `rewriting` is set).
    while automaticUpkeep != nil {
      await stopAutomaticUpkeep()
    }
    try checkRewrite(ranges, streamCount: rewriter.streamCount)
    try flushMemory()
    rewriting = true
    defer {
      rewriting = false
      startAutomaticUpkeep()
    }
    let sequence = manifest.lastSequence.incremented()
    let firstNumber = manifest.nextFile
    let producer = RewriteProducer(
      segments: Self.segments(ranges, upTo: tables.map(\.record.largest)), tables: tables,
      snapshot: manifest.lastSequence, sequence: sequence, streamCount: rewriter.streamCount)
    do {
      var (finished, written, pairs) = try await writeRewrittenTables(
        producer, rewriter: rewriter, reportingEvery: interval, progress: progress)
      try finished.finish()
      let summary = try installRewrite(written, pairs: pairs, sequence: sequence)
      return (finished, summary)
    } catch {
      // Every file number the rewrite took is at or after `firstNumber`;
      // whatever of them the manifest does not name is not part of the store.
      let installed = Set(manifest.tables.map(\.number))
      var number = firstNumber
      while number < manifest.nextFile {
        if !installed.contains(number) { try removeFile(Self.tableURL(directory, number: number)) }
        number = number.incremented()
      }
      throw error
    }
  }

  /// Runs the merge on the actor, handing each table's entries to a task
  /// that writes it, at most ``rewriteWritesInFlight`` at once.
  private func writeRewrittenTables<R: StoreRewriter>(
    _ producer: RewriteProducer, rewriter: R, reportingEvery interval: Duration,
    progress: @Sendable (StoreRewriteProgress) -> Void
  ) async throws -> (R, [WrittenTable], Int) {
    let directory = directory
    return try await withThrowingTaskGroup(of: (WrittenTable, Int).self) { group in
      var producer = producer
      var rewriter = rewriter
      var written: [WrittenTable] = []
      var report = StoreRewriteProgress(pairs: 0, bytes: 0)
      let clock = ContinuousClock()
      var lastReport = clock.now
      var inFlight = 0
      while true {
        let entries = try producer.nextTable(rewriter: &rewriter, cache: cache)
        if entries == nil || inFlight >= Self.rewriteWritesInFlight {
          guard let (table, pairs) = try await group.next() else { break }
          inFlight -= 1
          written.append(table)
          report.pairs += pairs
          report.bytes += table.size
          if clock.now - lastReport >= interval {
            lastReport = clock.now
            progress(report)
          }
        }
        guard let entries else { continue }
        let number = manifest.takeFileNumber()
        group.addTask { (try await Self.writeRewrittenTable(entries, number: number, directory: directory), entries.count) }
        inFlight += 1
      }
      return (rewriter, written, report.pairs)
    }
  }

  /// Runs a rewrite's merge and every decision its rewriter makes, exactly
  /// as ``rewrite(_:with:reportingEvery:progress:)`` would, but writes
  /// nothing: no table, no log, no manifest. It answers what the rewrite
  /// would do; the rewriter comes back as the merge left it, and its
  /// ``StoreRewriter/finish()`` is not called, so the caller reads what it
  /// found rather than its refusal.
  ///
  /// It refuses what the rewrite refuses (a running `maintain()`, a damaged
  /// table, bad ranges), so a survey that passes predicts a rewrite that
  /// starts. Unflushed writes are read from memory.
  ///
  /// - Returns: The rewriter, and what the rewrite would write: its pairs,
  ///   how many tables at most, and their raw size. The level is 0.
  /// - Throws: The rewriter's errors from ``StoreRewriter/map(_:inStream:)``
  ///   and ``StoreRewriter/store(_:candidates:)``, and storage errors.
  public func surveyRewrite<R: StoreRewriter>(
    _ ranges: [KeyRange], with rewriter: R, reportingEvery interval: Duration = .seconds(3),
    progress: (StoreRewriteProgress) -> Void = { _ in }
  ) throws -> (rewriter: R, summary: StoreRewriteSummary) {
    try checkRewrite(ranges, streamCount: rewriter.streamCount)
    let snapshot = manifest.lastSequence
    var producer = RewriteProducer(
      segments: Self.segments(ranges, upTo: tables.map(\.record.largest) + memoryLargestKeys()), tables: tables,
      memories: frozen.map(\.memory) + [memory], snapshot: snapshot, sequence: snapshot.incremented(),
      streamCount: rewriter.streamCount)
    var rewriter = rewriter
    var summary = StoreRewriteSummary(pairs: 0, tables: 0, bytes: 0, level: 0)
    let clock = ContinuousClock()
    var lastReport = clock.now
    while let entries = try producer.nextTable(rewriter: &rewriter, cache: cache) {
      summary.pairs += entries.count
      summary.tables += 1
      summary.bytes += entries.reduce(UInt64(0)) { $0 + UInt64($1.key.count + $1.version.valueByteCount) }
      if clock.now - lastReport >= interval {
        lastReport = clock.now
        progress(StoreRewriteProgress(pairs: summary.pairs, bytes: summary.bytes))
      }
    }
    return (rewriter, summary)
  }

  /// The largest key each memory table holds, so a survey's last gap reaches
  /// writes no table holds yet.
  private func memoryLargestKeys() -> [[UInt8]] {
    (frozen.map(\.memory) + [memory]).compactMap { $0.last?.key }
  }

  /// What a rewrite and its survey both refuse before reading anything.
  private func checkRewrite(_ ranges: [KeyRange], streamCount: Int) throws {
    try ensureOpen()
    try ensureNotRewriting()
    // The store's own upkeep steps aside for a rewrite (and a survey reads
    // in one turn of the actor, where no upkeep job installs); a maintain()
    // caller's loop does not.
    guard !callerMaintains else {
      throw KwiftDBError.io("a bulk rewrite needs the store to itself, but maintain() is running")
    }
    guard damage.isEmpty else {
      throw KwiftDBError.corruptStorage("a bulk rewrite needs every table readable; damaged: \(damage.keys.sorted())")
    }
    guard streamCount >= 1 else { throw KwiftDBError.invalidEncoding("a rewriter needs at least one stream") }
    for range in ranges where !range.start.lexicographicallyPrecedes(range.end) {
      throw KwiftDBError.invalidEncoding("a rewrite range must not be empty")
    }
    for (lower, upper) in zip(ranges, ranges.dropFirst()) where upper.start.lexicographicallyPrecedes(lower.end) {
      throw KwiftDBError.invalidEncoding("rewrite ranges must ascend and not overlap")
    }
  }

  /// Writes the memory table and every frozen one out as level-zero
  /// tables, so the store's whole state is in tables.
  func flushMemory() throws {
    if !memory.isEmpty { try freeze() }
    while let oldest = frozen.first {
      let job = MaintenanceJob(
        work: .flush(oldest.memory), level: 0, numbers: [manifest.takeFileNumber()], directory: directory)
      try install(job, written: try job.run())
    }
  }

  /// The ranges, and the gaps around them up to the largest key the
  /// tables hold, in key order: what the rewrite reads, range by range.
  static func segments(_ ranges: [KeyRange], upTo largestKeys: [[UInt8]]) -> [RewriteSegment] {
    var segments: [RewriteSegment] = []
    var position: [UInt8] = []
    for range in ranges {
      if position.lexicographicallyPrecedes(range.start) {
        segments.append(RewriteSegment(range: KeyRange(start: position, end: range.start), rewritten: false))
      }
      segments.append(RewriteSegment(range: range, rewritten: true))
      position = range.end
    }
    if let largest = largestKeys.max(by: { $0.lexicographicallyPrecedes($1) }) {
      let end = largest + [0]
      if position.lexicographicallyPrecedes(end) {
        segments.append(RewriteSegment(range: KeyRange(start: position, end: end), rewritten: false))
      }
    }
    return segments
  }

  /// Writes one new table, synchronized and read back, off the actor.
  @concurrent static func writeRewrittenTable(_ entries: [Entry], number: DatabaseUInt, directory: URL) async throws -> WrittenTable {
    let url = tableURL(directory, number: number)
    let artifact = try SortedTable.write(entries: entries, level: 0, number: number, at: url)
    try SortedTable.readBack(artifact.record, at: url)
    return WrittenTable(record: artifact.record, size: artifact.size)
  }

  /// Puts the new tables in the manifest in place of every old one, at the
  /// shallowest level whose size limit holds them all, then removes the old.
  private func installRewrite(_ written: [WrittenTable], pairs: Int, sequence: DatabaseUInt) throws -> StoreRewriteSummary {
    let total = written.reduce(UInt64(0)) { $0 + $1.size }
    var level = 1
    var limit = Tuning.levelBytes
    while limit < total {
      level += 1
      limit = limit > UInt64.max / 10 ? UInt64.max : limit * 10
    }
    let records = written.map { table in
      var record = table.record
      record.level = level
      return record
    }
    var opened: [SortedTable] = []
    do {
      for record in records { opened.append(try SortedTable.open(record: record, at: Self.tableURL(directory, number: record.number))) }
    } catch {
      try Self.close(opened, after: error)
    }
    var proposed = manifest
    proposed.tables = Self.sortedRecords(records)
    proposed.lastSequence = sequence
    proposed.log = firstLiveLog
    do {
      try ManifestFile.store(proposed, in: directory)
    } catch {
      try Self.close(opened, after: error)
    }
    manifest = proposed
    let retired = tables
    tables = Self.newestFirst(opened)
    cache = KeptBlocks()
    compactionPointers = [:]
    retiringTables.append(contentsOf: retired)
    try closeIdleRetiredTables()
    return StoreRewriteSummary(pairs: pairs, tables: records.count, bytes: total, level: level)
  }
  /// Closes tables opened for a rewrite that is failing with `error`, then
  /// rethrows it, reporting a failed close alongside it.
  private static func close(_ tables: [SortedTable], after error: any Error) throws -> Never {
    var closeFailures: [String] = []
    for table in tables {
      do { try table.close() } catch { closeFailures.append("\(error)") }
    }
    guard closeFailures.isEmpty else {
      throw KwiftDBError.io("\(error); and closing the rewrite's new tables failed: \(closeFailures.joined(separator: "; "))")
    }
    throw error
  }
}

/// A stretch of the keyspace a rewrite reads: a range its rewriter
/// rewrites, or a gap whose pairs are kept.
struct RewriteSegment {
  var range: KeyRange
  var rewritten: Bool

}
