import Foundation

/// A database session that can read keys, scan ordered ranges, and commit
/// batches. `Database` accesses the durable store directly; a `RecordedRun`
/// implements the same surface while retaining its reads and writes locally.
public protocol DatabaseSession: Sendable {
  /// Reads the current value for an already encoded storage key.
  func readKey(_ key: [UInt8]) async throws -> [UInt8]?
  /// Reads many keys in one operation, answering one value per key in `keys` order.
  ///
  /// Storage-backed sessions implement this as one consistent batched read so
  /// a page of point lookups does not pay one store round trip per key.
  func readKeys(_ keys: [[UInt8]]) async throws -> [[UInt8]?]
  /// Reads visible pairs from the half-open byte range `[start, end)`.
  func scanKeys(from start: [UInt8], to end: [UInt8]) async throws -> [KeyValue]
  /// Reads at most `count` visible pairs from the beginning of `[start, end)`.
  ///
  /// Implementations with a streaming store stop their scan when the page is
  /// full, so a bounded page does not scan the rows after it.
  func scanPrefix(from start: [UInt8], to end: [UInt8], count: Int) async throws -> [KeyValue]
  /// Commits a batch atomically.
  func writeBatch(_ batch: WriteBatch) async throws
}

extension DatabaseSession {
  /// Compatibility implementation for sessions written before batched point
  /// reads were part of the session surface. Storage-backed sessions implement
  /// the requirement directly so the batch shares one consistent store read.
  public func readKeys(_ keys: [[UInt8]]) async throws -> [[UInt8]?] {
    var values: [[UInt8]?] = []
    values.reserveCapacity(keys.count)
    for key in keys { values.append(try await readKey(key)) }
    return values
  }

  /// Compatibility implementation for sessions written before prefix scans
  /// were part of the session surface. New storage-backed sessions implement
  /// the requirement directly so the scan itself is bounded.
  public func scanPrefix(from start: [UInt8], to end: [UInt8], count: Int) async throws -> [KeyValue] {
    guard count > 0, start.lexicographicallyPrecedes(end) else { return [] }
    return Array(try await scanKeys(from: start, to: end).prefix(count))
  }
}

/// A durable KwiftDB database with document and table faces.
///
/// A `Database` owns one `Store` actor for its directory. It serializes commits
/// through that actor and offers `runRecorded` for functions that need an
/// isolated read/write view. Close the database when its owning service stops;
/// a closed instance cannot be reopened, but the same directory can be opened
/// by a new instance after close completes.
public actor Database: DatabaseSession {
  private let store: Store

  /// Opens or creates a database directory and recovers its committed state.
  ///
  /// - Parameters:
  ///   - directory: A directory dedicated to this database instance.
  ///   - writeTuning: Buffer and level sizes; see ``StoreWriteTuning``.
  /// - Throws: `KwiftDBError` when recovery or file creation fails.
  public init(directory: URL, writeTuning: StoreWriteTuning = .standard) throws {
    store = try Store(directory: directory, writeTuning: writeTuning)
  }

  /// Reads the bytes stored for an encoded storage key.
  ///
  /// The store actor supplies only a consistent immutable snapshot; decoding
  /// and merging happen outside it, so reads do not queue behind writes or
  /// other readers.
  public nonisolated func readKey(_ key: [UInt8]) async throws -> [UInt8]? {
    let snapshot = try await store.currentReadSnapshot()
    return try snapshot.get(key)
  }

  /// Reads many keys in one turn of the store, answering in `keys` order.
  ///
  /// A service that needs a page of records by key (a query's candidates,
  /// a change feed's records) pays one actor hop for the page instead of one
  /// per key, and every read sees the same committed state.
  public nonisolated func readKeys(_ keys: [[UInt8]]) async throws -> [[UInt8]?] {
    let snapshot = try await store.currentReadSnapshot()
    return try snapshot.getAll(keys)
  }

  /// Visits every visible pair in `[start, end)` in key order without
  /// materializing the range, for passes over databases whose values are
  /// large (``Store/scanEach(from:to:_:)``).
  public nonisolated func scanEach(from start: [UInt8], to end: [UInt8], _ visit: sending (KeyValue) throws -> Void) async throws {
    let snapshot = try await store.currentReadSnapshot()
    try snapshot.scanEach(from: start, to: end, visit)
  }

  /// Visits visible pairs in `[start, end)` in key order until `visit`
  /// answers false (``Store/scan(from:to:visitingWhile:)``).
  public nonisolated func scan(from start: [UInt8], to end: [UInt8], visitingWhile visit: sending (KeyValue) throws -> Bool) async throws {
    let snapshot = try await store.currentReadSnapshot()
    try snapshot.scan(from: start, to: end, visitingWhile: visit)
  }

  /// Rewrites the database in bulk: the pairs of `ranges` go through
  /// `rewriter`, every other pair is kept, and the result replaces every
  /// table at once (``Store/rewrite(_:with:reportingEvery:progress:)``).
  public func rewrite<R: StoreRewriter>(
    _ ranges: [KeyRange], with rewriter: R, reportingEvery interval: Duration = .seconds(3),
    progress: @Sendable (StoreRewriteProgress) -> Void = { _ in }
  ) async throws -> (rewriter: R, summary: StoreRewriteSummary) {
    try await store.rewrite(ranges, with: rewriter, reportingEvery: interval, progress: progress)
  }

  /// Runs a bulk rewrite's merge and decisions without writing anything
  /// (``Store/surveyRewrite(_:with:reportingEvery:progress:)``).
  public func surveyRewrite<R: StoreRewriter>(
    _ ranges: [KeyRange], with rewriter: R, reportingEvery interval: Duration = .seconds(3),
    progress: @Sendable (StoreRewriteProgress) -> Void = { _ in }
  ) async throws -> (rewriter: R, summary: StoreRewriteSummary) {
    try await store.surveyRewrite(ranges, with: rewriter, reportingEvery: interval, progress: progress)
  }

  /// Scans the encoded-key range `[start, end)` in byte order.
  public nonisolated func scanKeys(from start: [UInt8], to end: [UInt8]) async throws -> [KeyValue] {
    let snapshot = try await store.currentReadSnapshot()
    return try snapshot.scanPairs(from: start, to: end)
  }

  /// Reads at most `count` pairs from the beginning of `[start, end)`.
  ///
  /// The store scan stops as soon as the page is full. This is the live-store
  /// counterpart of ``RecordedRun/scanPrefix(from:to:count:)``: the scan does
  /// not continue through the rows after a bounded page.
  public nonisolated func scanPrefix(from start: [UInt8], to end: [UInt8], count: Int) async throws -> [KeyValue] {
    guard count > 0, start.lexicographicallyPrecedes(end) else { return [] }
    let snapshot = try await store.currentReadSnapshot()
    var page: [KeyValue] = []
    try snapshot.scan(from: start, to: end) { pair in
      page.append(pair)
      return page.count < count
    }
    return page
  }

  /// Captures the committed store state for an internal consumer that scans
  /// it in pieces outside both actors. Replication pins the result while it
  /// streams one consistent snapshot.
  func storageSnapshot() async throws -> StoreReadSnapshot {
    try await store.currentReadSnapshot()
  }

  /// Commits the supplied operations as one durable sequence.
  public func writeBatch(_ batch: WriteBatch) async throws {
    try await store.write(batch)
  }

  /// Commits `batch`, syncing the log only when `synchronize` is true
  /// (``Store/write(_:synchronize:)``).
  public func writeBatch(_ batch: WriteBatch, synchronize: Bool) async throws {
    try await store.write(batch, synchronize: synchronize)
  }

  /// Makes every write so far durable (``Store/synchronize()``).
  public func synchronize() async throws {
    try await store.synchronize()
  }

  /// Returns the sequence number of the latest committed storage batch.
  public func version() async throws -> Number { try await store.version() }

  /// Reads the full current keyspace in order for snapshot creation.
  public func allPairs() async throws -> [KeyValue] { try await store.allPairs() }

  /// Replaces the visible keyspace with a snapshot as one write batch.
  public func replaceAll(with pairs: [KeyValue]) async throws {
    try await store.replaceAll(with: pairs)
  }

  /// Creates a document collection handle using this database as its session.
  ///
  /// Collections are logical namespaces. Their keys share the document prefix
  /// and remain disjoint from catalog, index, and synchronization records.
  public nonisolated func collection(named name: String) -> DocumentCollection {
    DocumentCollection(session: self, name: name)
  }

  /// Creates the catalog and query API for this database.
  public nonisolated func tables() -> TableCatalog { TableCatalog(session: self) }

  /// Creates the durable stream API for this database.
  public nonisolated func streams() -> DurableStreams { DurableStreams(session: self) }

  /// Runs a database operation against a repeatable, locally buffered view.
  ///
  /// Reads observe writes already held by the run. Each point read and range
  /// scan is recorded as a key range. A successful body commits all held writes
  /// as one batch; a throwing body discards them and returns its error text in
  /// the result while preserving the ranges for synchronization callers.
  /// Set `commitWrites` to `false` to capture a mutation for a higher-level
  /// transaction, such as sync's write-plus-cursor batch. Set `readOnly` to
  /// reject every attempted mutation, as required for query functions. Storage
  /// failures while committing are thrown from this method.
  ///
  /// - Parameter operation: An async operation that uses only the supplied
  ///   `RecordedRun` for database access.
  /// - Returns: The operation result, ranges read, and writes committed (or
  ///   discarded when the operation failed).
  public func runRecorded<T: Sendable>(
    commitWrites: Bool = true,
    readOnly: Bool = false,
    isolateCatalog: Bool = false,
    _ operation: @Sendable (RecordedRun) async throws -> T
  ) async throws -> RecordedRunResult<T> {
    let run = RecordedRun(store: store, readOnly: readOnly, isolateCatalog: isolateCatalog)
    let outcome: Result<T, any Error>
    do {
      outcome = .success(try await operation(run))
    } catch {
      outcome = .failure(error)
    }

    switch outcome {
    case .success(let value):
      let capture = await run.finish()
      if commitWrites { try await store.write(capture.batch) }
      return RecordedRunResult(
        outcome: .success(value),
        ranges: capture.ranges,
        writes: capture.batch.operations
      )
    case .failure(let error):
      let capture = await run.finish()
      return RecordedRunResult(
        outcome: .failure(error),
        ranges: capture.ranges,
        writes: []
      )
    }
  }

  /// Runs the store's flushes and compactions on the calling task's executor
  /// until it is cancelled (``Store/maintain()``). Optional: the store keeps
  /// itself in shape in the background from its first write until
  /// ``close()``, and no write ever compacts; call this only to choose where
  /// upkeep runs. The store's own upkeep hands over to it and resumes after.
  public nonisolated func maintain() async throws { try await store.maintain() }

  /// Closes the database's log and table handles.
  public func close() async throws { try await store.close() }

  /// Reads all stored data once to check it (``Store/verify()``).
  public func verify() async throws { try await store.verify() }

  /// Every damaged table the store knows of (``Store/knownDamage()``).
  public func knownDamage() async -> [StorageDamage] { await store.knownDamage() }

  /// How long writes waited for upkeep since the database opened: pacing
  /// while level 0 grows, and waits for frozen memory tables to be written.
  public func upkeepWaits() async -> StoreWriteWaits { await store.upkeepWaits() }

  /// What this database holds in memory tables (``StoreMemoryUse``): for a
  /// server's memory report, beside ``BlockCacheBudget/heldBytes``.
  public func memoryUse() async -> StoreMemoryUse { await store.memoryUse() }

  /// Damage and failed upkeep as they happen (``Store/storageEvents()``).
  public func storageEvents() async -> AsyncStream<StorageEvent> { await store.storageEvents() }

  /// Reads every block of the next table (``Store/scrubNext()``).
  public func scrubNext() async throws -> ScrubStep { try await store.scrubNext() }

  /// Whether a database is open on `directory` now, in this process or
  /// another: its directory lock is held. A tool that removes a folder of
  /// old stores checks every store in it first, so a live one is never
  /// removed.
  public static func isOpen(directory: URL) throws -> Bool {
    let lock: StoreDirectoryLock
    do {
      lock = try StoreDirectoryLock(directory: directory)
    } catch KwiftDBError.io(let message) where message.hasPrefix("database directory is already open") {
      return true
    }
    try lock.close()
    return false
  }

  /// Writes a consistent copy of the database's files into `destination`
  /// (``Store/checkpoint(into:)``).
  public func checkpoint(into destination: URL) async throws {
    try await store.checkpoint(into: destination)
  }
}

/// One half-open byte range observed during a recorded database run.
public struct KeyRange: Sendable, Equatable, Hashable {
  /// Inclusive first key in the range.
  public var start: [UInt8]
  /// Exclusive upper bound.
  public var end: [UInt8]

  /// Creates a range `[start, end)`.
  public init(start: [UInt8], end: [UInt8]) {
    self.start = start
    self.end = end
  }
}

/// The outcome and database effects captured by one recorded run.
public struct RecordedRunResult<Value: Sendable>: Sendable {
  /// A successful return value or the error the operation threw.
  public enum Outcome: Sendable {
    /// The operation returned normally.
    case success(Value)
    /// The operation threw; held writes were discarded.
    case failure(any Error)
  }

  /// The operation's result.
  public let outcome: Outcome
  /// Ordered ranges read by the operation, including reads before a failure.
  public let ranges: [KeyRange]
  /// Mutations committed for success, or an empty array after failure.
  public let writes: [WriteOperation]
}

extension RecordedRunResult.Outcome {
  /// The failure as clients read it: a `LocalizedError`'s own description,
  /// otherwise the error's description. Nil on success.
  public var failureText: String? {
    guard case .failure(let error) = self else { return nil }
    return (error as? any LocalizedError)?.errorDescription ?? String(describing: error)
  }
}

/// A rollback point for writes held by a recorded run.
///
/// Read ranges remain recorded when writes are rolled back, which is required
/// for subscriptions whose function fails after reading some keys.
public struct RecordedRunMark: Sendable {
  fileprivate let runID: UUID
  fileprivate let operations: [WriteOperation]
}

/// A recorded read/write view layered over a durable store.
///
/// Instances are created by `Database.runRecorded`. The actor keeps point and
/// range reads consistent with its held writes, coalesces repeated writes to a
/// key, and can be finished only once by the owning database.
public actor RecordedRun: DatabaseSession {
  private let store: Store
  private var readOnly: Bool
  private let isolateCatalog: Bool
  private let runID = UUID()
  private var held = HeldWrites()
  private var ranges: [KeyRange] = []
  private var finished = false

  internal init(store: Store, readOnly: Bool = false, isolateCatalog: Bool = false) {
    self.store = store
    self.readOnly = readOnly
    self.isolateCatalog = isolateCatalog
  }

  /// Reads a key and records the single-key range that contains it.
  public func readKey(_ key: [UInt8]) async throws -> [UInt8]? {
    try ensureActive()
    let storageKey = isolateCatalog ? CatalogKeySpace.remoteKey(key) : key
    recordPointRead(of: key)
    if let operation = held.operation(for: storageKey) {
      if case .put(_, let value) = operation { return value }
      return nil
    }
    let snapshot = try await store.currentReadSnapshot()
    return try snapshot.get(storageKey)
  }

  /// Reads many keys against one committed snapshot, overlaying held writes.
  ///
  /// Every key still records its own invalidation range, but the committed
  /// reads share one store snapshot instead of queueing one store turn each.
  public func readKeys(_ keys: [[UInt8]]) async throws -> [[UInt8]?] {
    try ensureActive()
    guard !keys.isEmpty else { return [] }
    let snapshot = try await store.currentReadSnapshot()
    var values: [[UInt8]?] = []
    values.reserveCapacity(keys.count)
    for key in keys {
      let storageKey = isolateCatalog ? CatalogKeySpace.remoteKey(key) : key
      recordPointRead(of: key)
      if let operation = held.operation(for: storageKey) {
        if case .put(_, let value) = operation {
          values.append(value)
        } else {
          values.append(nil)
        }
      } else {
        values.append(try snapshot.get(storageKey))
      }
    }
    return values
  }

  /// Scans a range and overlays all held puts and deletes on the store result.
  public func scanKeys(from start: [UInt8], to end: [UInt8]) async throws -> [KeyValue] {
    try ensureActive()
    guard start.lexicographicallyPrecedes(end) else { return [] }
    let range = KeyRange(start: start, end: end)
    ranges.append(isolateCatalog ? CatalogKeySpace.remoteRange(range) : range)
    let storageRange = isolateCatalog ? CatalogKeySpace.remoteRange(range) : range
    let snapshot = try await store.currentReadSnapshot()
    var values = Dictionary(
      uniqueKeysWithValues: try snapshot.scanPairs(from: storageRange.start, to: storageRange.end).map { (Data($0.key), $0.value) }
    )
    var pending = held.operations(from: storageRange.start, below: storageRange.end)
    while let operation = pending.current {
      switch operation {
      case .put(let key, let value): values[Data(key)] = value
      case .delete(let key): values.removeValue(forKey: Data(key))
      }
      pending.advance()
    }
    return values.map {
      let key = Array($0.key)
      return KeyValue(key: isolateCatalog ? CatalogKeySpace.localKey(key) : key, value: $0.value)
    }
      .sorted { $0.key.lexicographicallyPrecedes($1.key) }
  }

  /// Reads the beginning of a range while recording only the keys needed to
  /// keep that prefix current. A following insertion or deletion invalidates
  /// the page, but rows after the first `count` keys are not replicated.
  ///
  /// The storage scan is merged with the pending writes as it streams and
  /// stops as soon as the page is full, so pending writes later in the range
  /// never make the page read unrequested committed rows.
  public func scanPrefix(from start: [UInt8], to end: [UInt8], count: Int) async throws -> [KeyValue] {
    try ensureActive()
    guard count > 0, start.lexicographicallyPrecedes(end) else { return [] }
    let range = KeyRange(start: start, end: end)
    let storageRange = isolateCatalog ? CatalogKeySpace.remoteRange(range) : range
    // Held writes are read in key order from the range's start, one at a
    // time, so a page visits only the held writes before its last key.
    var pending = held.operations(from: storageRange.start, below: storageRange.end)
    let snapshot = try await store.currentReadSnapshot()
    var page: [KeyValue] = []
    try snapshot.scan(from: storageRange.start, to: storageRange.end) { pair in
      while let operation = pending.current, KeyOrder.precedes(operation.key, pair.key) {
        if case .put(let key, let value) = operation {
          page.append(KeyValue(key: key, value: value))
          guard page.count < count else { return false }
        }
        pending.advance()
      }
      if let operation = pending.current, operation.key == pair.key {
        if case .put(_, let value) = operation {
          page.append(KeyValue(key: pair.key, value: value))
        }
        pending.advance()
      } else {
        page.append(pair)
      }
      return page.count < count
    }
    while page.count < count, let operation = pending.current {
      if case .put(let key, let value) = operation {
        page.append(KeyValue(key: key, value: value))
      }
      pending.advance()
    }
    var scannedEnd = storageRange.end
    if page.count == count, let last = page.last { scannedEnd = last.key + [0] }
    ranges.append(KeyRange(start: storageRange.start, end: scannedEnd))
    return page.map { KeyValue(
      key: isolateCatalog ? CatalogKeySpace.localKey($0.key) : $0.key,
      value: $0.value
    ) }
  }

  /// Holds a put for this run; a later put or delete replaces it in place.
  public func put(_ value: [UInt8], for key: [UInt8]) throws {
    try ensureActive()
    try ensureWritable()
    held.put(value, for: isolateCatalog ? CatalogKeySpace.remoteKey(key) : key)
  }

  /// Holds a delete for this run; a later put replaces it in place.
  public func delete(_ key: [UInt8]) throws {
    try ensureActive()
    try ensureWritable()
    held.delete(isolateCatalog ? CatalogKeySpace.remoteKey(key) : key)
  }

  /// Adds every operation from a batch to the run's local write set.
  public func writeBatch(_ batch: WriteBatch) async throws {
    try ensureActive()
    try ensureWritable()
    for operation in batch.operations {
      switch operation {
      case .put(let key, let value): held.put(value, for: isolateCatalog ? CatalogKeySpace.remoteKey(key) : key)
      case .delete(let key): held.delete(isolateCatalog ? CatalogKeySpace.remoteKey(key) : key)
      }
    }
  }

  /// How many reads the run has recorded so far; ``ranges(since:)`` takes
  /// the ones after this point.
  public func readCount() -> Int { ranges.count }

  /// The ranges read since `readCount()` answered `start`.
  public func ranges(since start: Int) -> [KeyRange] { Array(ranges[min(start, ranges.count)...]) }

  /// The operations held so far, in order.
  public func heldOperations() -> [WriteOperation] { held.operations }

  /// Captures the current write set so failed speculative work can be undone.
  public func mark() throws -> RecordedRunMark {
    try ensureActive()
    return RecordedRunMark(runID: runID, operations: held.operations)
  }

  /// Restores the held writes from a mark while keeping all read ranges.
  public func rollback(to mark: RecordedRunMark) throws {
    try ensureActive()
    guard mark.runID == runID else { throw KwiftDBError.table("recorded-run mark belongs to another run") }
    held = HeldWrites()
    for operation in mark.operations {
      switch operation {
      case .put(let key, let value): held.put(value, for: key)
      case .delete(let key): held.delete(key)
      }
    }
  }

  /// Prevents any later write in this run while preserving its held changes.
  ///
  /// Replica views use this after applying pending mutations so subscribed
  /// query functions can read the projected state but cannot alter it.
  public func restrictWrites() throws {
    try ensureActive()
    readOnly = true
  }

  /// Creates table operations over this run's buffered view.
  public func tables() -> TableCatalog { TableCatalog(session: self) }

  /// Opens a document collection over this run's buffered view.
  ///
  /// Reads are recorded as the run's ranges, so a query that reads a document
  /// is re-run when that document changes; writes are held until the run ends
  /// and apply only when the function answers successfully.
  public func collection(named name: String) -> DocumentCollection {
    DocumentCollection(session: self, name: name)
  }

  /// Creates stream operations over this run's buffered view.
  public func streams() -> DurableStreams { DurableStreams(session: self) }

  fileprivate func finish() -> (ranges: [KeyRange], batch: WriteBatch) {
    finished = true
    return (ranges, held.batch)
  }

  /// Records the invalidation range of one public key, translating it when
  /// this run is reading the remote catalog keyspace.
  private func recordPointRead(of key: [UInt8]) {
    let range = KeyRange(start: key, end: key + [0])
    ranges.append(isolateCatalog ? CatalogKeySpace.remoteRange(range) : range)
  }

  private func ensureActive() throws {
    if finished { throw KwiftDBError.io("recorded run is already finished") }
  }

  private func ensureWritable() throws {
    if readOnly { throw KwiftDBError.table("this recorded run is read-only") }
  }
}
