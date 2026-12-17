import Foundation

/// An ordered key/value store backed by a write-ahead log and sorted tables.
///
/// `Store` is the bottom layer of KwiftDB. Each successful non-empty batch is
/// assigned one sequence number, written and synchronized to the active log,
/// then inserted into the memory table. Large memory tables flush to immutable
/// sorted tables and are compacted through levels. Reads observe one sequence
/// snapshot and hide deletions and older versions.
///
/// A write only appends to the log and the memory table. A full memory table
/// is frozen behind a new log, and the frozen tables are written out and
/// compacted by ``maintain()``, which does the writing off the actor so reads
/// and writes never wait for it. Without a running `maintain()`, a write that
/// freezes a memory table does that upkeep itself.
///
/// Separate `Store` instances must not open the same directory at once. An
/// operating-system lock rejects a second opener, including one in another
/// process.
public actor Store {
  #if !os(WASI)
    /// Runs the store's turns off the cooperative pool (``StoreExecutor``).
    private nonisolated let executor = StoreExecutor()
    public nonisolated var unownedExecutor: UnownedSerialExecutor { executor.asUnownedSerialExecutor() }
  #endif
  let directory: URL
  let directoryLock: StoreDirectoryLock
  /// Buffer and level sizes for this store; see ``StoreWriteTuning``.
  let writeTuning: StoreWriteTuning
  /// Bytes of sorted tables flushes and compactions have installed since the
  /// store opened: with the bytes written, the store's write amplification.
  public internal(set) var upkeepBytesWritten: UInt64 = 0
  var manifest: Manifest
  private var log: LogWriter
  var memory: MemoryTable {
    didSet { publishedSnapshot.clear() }
  }
  /// The logs that hold the memory table's writes, oldest first.
  var memoryLogs: [DatabaseUInt]
  /// Full memory tables waiting to be written out, oldest first.
  var frozen: [FrozenMemory] = [] {
    didSet { publishedSnapshot.clear() }
  }
  var tables: [SortedTable] {
    didSet {
      readPins = nil
      publishedSnapshot.clear()
    }
  }
  /// The read snapshot `get` and `scan` answer from without a turn on the
  /// store's executor (``PublishedSnapshot``); cleared, inside the turn that
  /// changes them, whenever memory, the frozen tables or the table list
  /// change, so a caller always reads its own writes.
  nonisolated let publishedSnapshot = PublishedSnapshot()

  // A store dropped without `close()` ends its upkeep lanes: they hold it
  // only while running jobs, so nothing keeps it, or its directory lock,
  // alive after its owner.
  deinit {
    maintenanceWake?.finish()
    compactionWake?.finish()
    mergeWake?.finish()
  }
  /// One pin on every table of ``tables``, shared by every read snapshot
  /// taken while the list stands; nil until the next snapshot after it
  /// changes (``PinnedTables``).
  var readPins: PinnedTables?
  /// Tables retired from the manifest whose files still have read-snapshot
  /// pins. They close and disappear once the last reader releases them.
  var retiringTables: [SortedTable] = []
  var cache = KeptBlocks()
  /// Decoded blocks shared by scans, separate from point reads so a streaming
  /// scan cannot evict the hot point-read set.
  var scanCache = KeptBlocks(count: Tuning.cachedScanBlocks)
  private var closed = false
  /// Wakes the running upkeep loop; nil when none runs.
  var maintenanceWake: AsyncStream<Void>.Continuation?
  /// Wakes the running upkeep loop's compaction lane; nil when none runs.
  var compactionWake: AsyncStream<Void>.Continuation?
  /// Wakes the running upkeep loop's level-0 merge lane; nil when none runs.
  var mergeWake: AsyncStream<Void>.Continuation?
  /// When the next paced write may commit (``waitForFrozenRoom()``).
  var nextPacedWrite = ContinuousClock.now
  /// The store's own upkeep task (``startAutomaticUpkeep()``), nil while a
  /// ``maintain()`` caller runs upkeep, before the first write, and after
  /// close.
  var automaticUpkeep: Task<Void, Never>?
  /// Whether a ``maintain()`` caller runs upkeep.
  var callerMaintains = false
  /// Set while the store's own upkeep is asked to stop between jobs.
  var upkeepStopRequested = false
  /// Set once ``close()`` starts: no upkeep loop starts again.
  var closing = false
  /// Tables an upkeep job in flight is replacing; no other job takes them.
  var tablesInFlight: Set<DatabaseUInt> = []
  /// How long writes waited for upkeep since the store opened.
  var writeWaits = StoreWriteWaits()
  /// ``close()`` waiting for a ``maintain()`` caller's loop to end.
  var callerUpkeepWaiters: [CheckedContinuation<Void, Never>] = []
  /// Writes waiting for upkeep to write a frozen memory table out
  /// (``waitForFrozenRoom()``).
  var frozenRoomWaiters: [CheckedContinuation<Void, Never>] = []
  /// The last flush's failure, nil once one succeeds: a write waiting for
  /// room fails with it rather than wait out a broken disk.
  var flushFailure: (any Error)?
  /// The next rotation's log, made ahead of it (``SpareLog``).
  var spareLog: SpareLog?
  /// The task making ``spareLog``, nil when none runs.
  var spareLogTask: Task<Void, Never>?
  /// Where the store's own compactions run in place of
  /// ``UpkeepThreads/compactions``: a `TaskExecutor`, set by tests to hold
  /// compactions back and show what does not wait for them.
  var compactionExecutorOverride: (any Sendable)?
  /// Where each level's next compaction starts, so levels compact round-robin.
  var compactionPointers: [Int: [UInt8]] = [:]
  /// Damaged tables by file number, found when opening, compacting or
  /// scrubbing (``StorageDamage``).
  var damage: [String: StorageDamage] = [:]
  /// Damage found while opening, published to the first events subscriber.
  var openingDamage: [StorageDamage] = []
  /// Where ``storageEvents()`` delivers; nil until someone subscribes.
  var eventContinuation: AsyncStream<StorageEvent>.Continuation?
  /// The last table number a scrub read, so the scrub walks every table.
  var scrubCursor: DatabaseUInt?
  /// Whether a bulk rewrite (``rewrite(_:with:reportingEvery:progress:)``) is building
  /// the store's new tables: writes, upkeep and checkpoints wait for it.
  var rewriting = false

  /// Opens an existing database directory or creates a new one.
  ///
  /// Recovery loads the manifest, opens its immutable tables, replays every
  /// complete checksummed record in the active log, and truncates any torn
  /// unacknowledged tail before new writes can be appended.
  ///
  /// - Parameters:
  ///   - directory: The directory that owns `MANIFEST`, numbered logs,
  ///     and numbered sorted-table files.
  ///   - writeTuning: Buffer and level sizes; ``StoreWriteTuning/standard``
  ///     unless the store ingests large values.
  /// - Throws: `KwiftDBError.io` for file-system failures or when another
  ///   process already has this directory open, or `KwiftDBError.corruptStorage`
  ///   when a referenced file cannot be decoded.
  public init(directory: URL, writeTuning: StoreWriteTuning = .standard) throws {
    self.writeTuning = writeTuning
    let manager = FileManager.default
    var isDirectory: ObjCBool = false
    if manager.fileExists(atPath: directory.path, isDirectory: &isDirectory) {
      guard isDirectory.boolValue else {
        throw KwiftDBError.io("database path is not a directory: \(directory.path)")
      }
    } else {
      do { try manager.createDirectory(at: directory, withIntermediateDirectories: true) }
      catch { throw KwiftDBError.io("could not create \(directory.path): \(error)") }
    }
    let directoryLock = try StoreDirectoryLock(directory: directory)
    // A restore that did not finish leaves a mix of two databases' files.
    let unfinishedRestore: URL?
    do { unfinishedRestore = try Self.unfinishedRestore(in: directory) } catch {
      try directoryLock.close()
      throw error
    }
    if let unfinishedRestore {
      try directoryLock.close()
      throw KwiftDBError.corruptStorage(
        "restoring checkpoint \(unfinishedRestore.path) into \(directory.path) did not finish; "
          + "finish it with Store.restoreCheckpoint before opening the database")
    }

    let manifestURL = directory.appendingPathComponent(ManifestFile.name, isDirectory: false)
    if !manager.fileExists(atPath: manifestURL.path) {
      let freshManifest = ManifestFile.fresh()
      let logURL = Self.logURL(directory, number: freshManifest.log)
      if manager.fileExists(atPath: logURL.path) {
        do { try manager.removeItem(at: logURL) }
        catch { throw KwiftDBError.io("could not remove \(logURL.path): \(error)") }
      }
      let freshLog = try LogWriter.create(at: logURL)
      do { try ManifestFile.store(freshManifest, in: directory) }
      catch {
        try? freshLog.close()
        try? manager.removeItem(at: logURL)
        throw error
      }
      self.directory = directory
      self.directoryLock = directoryLock
      manifest = freshManifest
      log = freshLog
      memory = MemoryTable()
      memoryLogs = [freshManifest.log]
      tables = []
      return
    }

    var recoveredManifest = try ManifestFile.load(from: directory)
    var recoveredTables: [SortedTable] = []
    var foundDamage: [StorageDamage] = []
    do {
      // A damaged table must not stop the database opening: one with an
      // unreadable filter is read without it, and one that cannot be read at
      // all stays in place as unavailable, so reads reaching its keys fail.
      for record in recoveredManifest.tables {
        let url = Self.tableURL(directory, number: record.number)
        guard FileManager.default.fileExists(atPath: url.path) else {
          let reason = "table file \(url.lastPathComponent) is missing"
          recoveredTables.append(.unavailable(record: record, reason: reason))
          foundDamage.append(StorageDamage(record, kind: .unavailable, reason: reason))
          continue
        }
        do {
          let table = try SortedTable.open(record: record, at: url, toleratingFilter: true)
          if let failure = table.filterFailure { foundDamage.append(StorageDamage(record, kind: .filter, reason: failure)) }
          recoveredTables.append(table)
        } catch KwiftDBError.corruptStorage(let reason) {
          recoveredTables.append(.unavailable(record: record, reason: reason))
          foundDamage.append(StorageDamage(record, kind: .unavailable, reason: reason))
        }
      }
    } catch {
      for table in recoveredTables { try? table.close() }
      throw error
    }

    // Every log from the manifest's on holds writes no table has yet: the
    // memory table's and those of frozen tables not written out.
    let logNumbers: [DatabaseUInt]
    do { logNumbers = try Self.liveLogs(in: directory, from: recoveredManifest.log) }
    catch {
      for table in recoveredTables { try? table.close() }
      throw error
    }
    var recoveredMemory = MemoryTable()
    let recoveredWriter: LogWriter
    do {
      var lastValidBytes: UInt64 = 0
      for number in logNumbers {
        let read = try LogReader.read(at: Self.logURL(directory, number: number))
        for batch in read.batches {
          recoveredMemory.insert(batch)
          if recoveredManifest.lastSequence < batch.sequence {
            recoveredManifest.lastSequence = batch.sequence
          }
        }
        lastValidBytes = read.validByteCount
      }
      recoveredWriter = try LogWriter.openForAppend(
        at: Self.logURL(directory, number: logNumbers.last ?? recoveredManifest.log),
        validByteCount: lastValidBytes
      )
    } catch {
      for table in recoveredTables { try? table.close() }
      throw error
    }

    // A crash can leave a fully or partly written table/log whose allocation
    // was never committed to MANIFEST. Discover those names before allocating
    // again so a durable file number is never reused, then remove files the
    // installed manifest does not own.
    try Self.reconcileFiles(in: directory, manifest: &recoveredManifest)

    self.directory = directory
    self.directoryLock = directoryLock
    manifest = recoveredManifest
    log = recoveredWriter
    memory = recoveredMemory
    memoryLogs = logNumbers.isEmpty ? [recoveredManifest.log] : logNumbers
    tables = Self.newestFirst(recoveredTables)
    damage = Dictionary(foundDamage.map { ($0.table, $0) }, uniquingKeysWith: { first, _ in first })
    openingDamage = foundDamage
  }

  /// Reads the value visible for `key` at the current store sequence.
  ///
  /// - Parameter key: The order-preserving key bytes.
  /// - Returns: Encoded value bytes, or `nil` when the key is absent or deleted.
  /// - Throws: `KwiftDBError` if a table block cannot be read or verified.
  ///
  /// Answers from the store's published read snapshot, on the caller's own
  /// executor: no turn on the store's, unless a write since the last read
  /// means a new snapshot has to be taken first.
  public nonisolated func get(_ key: [UInt8]) async throws -> [UInt8]? {
    try await currentReadSnapshot().get(key)
  }

  /// The last committed sequence, used by synchronization transitions.
  public func version() throws -> Number {
    try ensureOpen()
    return try Number(manifest.lastSequence.description)
  }

  /// Reads visible key/value pairs in the half-open key range `[start, end)`.
  ///
  /// Versions from memory and all overlapping sorted tables are merged by key
  /// ascending and sequence descending. Only the newest version at the read's
  /// captured sequence is returned; tombstones are omitted. The merge streams
  /// its sources, so the whole range's versions are never materialized beside
  /// the result array this API inherently returns.
  ///
  /// - Parameters:
  ///   - start: The inclusive lower key bound.
  ///   - end: The exclusive upper key bound.
  /// - Returns: Visible values in key order.
  /// - Throws: `KwiftDBError` if a relevant table block is corrupt or unreadable.
  ///
  /// Like ``get(_:)``, reads the published snapshot on the caller's executor.
  public nonisolated func scan(from start: [UInt8], to end: [UInt8]) async throws -> [KeyValue] {
    try await currentReadSnapshot().scanPairs(from: start, to: end)
  }

  /// Reads every block of every sorted table, so a corrupt table is found
  /// now rather than by the first read that reaches it.
  ///
  /// - Throws: `KwiftDBError.corruptStorage` for a block whose checksum or
  ///   order is wrong.
  public func verify() throws {
    try ensureOpen()
    for table in tables { try table.validateBlocks(cache: scanCache) }
  }

  /// Materializes every key in the byte keyspace, used when installing a snapshot.
  public func allPairs() throws -> [KeyValue] {
    var result: [KeyValue] = []
    try scanUnbounded { pair in
      result.append(pair)
      return true
    }
    return result
  }

  /// Replaces the visible keyspace with one snapshot batch.
  public func replaceAll(with pairs: [KeyValue]) async throws {
    try ensureOpen()
    var batch = WriteBatch()
    for pair in try allPairs() { batch.delete(pair.key) }
    for pair in pairs { batch.put(pair.value, for: pair.key) }
    try await write(batch)
  }

  /// Commits every operation in `batch` under one new sequence number.
  ///
  /// Empty batches change nothing. A non-empty batch is synchronized to the
  /// active write-ahead log before it becomes visible in memory. A memory table
  /// that passes the configured byte threshold is frozen behind a new log;
  /// writing it out, and compacting, is upkeep's work (``maintain()``, or
  /// the store's own task this write starts), never the write's. While
  /// upkeep is behind by ``frozenMemoryLimit`` memory tables, a write waits
  /// for it to write one out, so memory stays bounded however slow upkeep is.
  ///
  /// - Parameter batch: Ordered puts and deletes to commit atomically.
  /// - Throws: `KwiftDBError.io` if the batch cannot be committed. Upkeep
  ///   failures after the log is synchronized are reported separately.
  public func write(_ batch: WriteBatch) async throws {
    try await write(batch, synchronize: true)
  }

  /// Commits `batch`; with `synchronize` false its log record is not synced
  /// before it becomes visible, and is durable only after a later
  /// ``synchronize()`` (or synced write) of this store. A partitioned
  /// database with a shared log writes its partitions this way: the shared
  /// log already holds the batch durably (KiraDB specification, 5.8).
  public func write(_ batch: WriteBatch, synchronize: Bool) async throws {
    try ensureOpen()
    try ensureNotRewriting()
    guard !batch.isEmpty else { return }
    try await waitForFrozenRoom()
    // Do not grow an already full memory table when its previous rotation
    // failed. Any error here precedes the new batch's durable record.
    if memory.bytes > writeTuning.memoryTableBytes {
      try freeze()
      maintenanceWake?.yield()
    }
    let sequenced = SequencedBatch(
      sequence: manifest.lastSequence.incremented(),
      operations: batch.operations
    )
    try log.append(sequenced, synchronize: synchronize)
    memory.insert(sequenced)
    manifest.lastSequence = sequenced.sequence
    if memory.bytes > writeTuning.memoryTableBytes {
      do {
        try freeze()
      } catch {
        reportMaintenanceFailure(operation: "rotate the write-ahead log", error: error, retryAfterSeconds: 0)
      }
    }
    republishForReaders()
    // The first write starts the store's own upkeep; it flushes and
    // compacts off this actor from then on.
    startAutomaticUpkeep()
    // The next rotation's log is made off the write path.
    prepareSpareLog()
    guard !frozen.isEmpty else { return }
    if let maintenanceWake {
      maintenanceWake.yield()
    } else if upkeepOwner == .none {
      // No loop can run (a bulk rewrite's tail): write the frozen tables
      // here, never compacting, so memory stays bounded.
      do {
        try flushHere()
      } catch {
        reportMaintenanceFailure(operation: "flush the committed store", error: error, retryAfterSeconds: 0)
      }
    }
  }

  /// Moves the memory table to the frozen list and starts a new log for the
  /// writes after it.
  /// Makes every record written so far durable: syncs the active log when
  /// unsynchronized writes went to it.
  public func synchronize() throws {
    try ensureOpen()
    if log.hasUnsynchronizedRecords { try log.synchronize() }
  }

  func freeze() throws {
    // A log is closed only once everything written to it is durable.
    if log.hasUnsynchronizedRecords { try log.synchronize() }
    let (number, newLog) = try takeRotationLog()
    let previousLog = log
    frozen.append(FrozenMemory(memory: memory, logs: memoryLogs))
    log = newLog
    memory = MemoryTable()
    memoryLogs = [number]
    do {
      try previousLog.close()
    } catch {
      // The old log remains on disk until the frozen data is installed.
      // Its descriptor no longer owns writes, even when close fails.
      reportMaintenanceFailure(operation: "close the rotated write-ahead log", error: error, retryAfterSeconds: 0)
    }
  }

  /// The first log any memory still needs, which the manifest records.
  var firstLiveLog: DatabaseUInt { frozen.first?.logs.first ?? memoryLogs.first ?? manifest.log }

  /// Removes a log whose writes are now in a table.
  func removeLog(_ number: DatabaseUInt) throws {
    try removeFile(Self.logURL(directory, number: number))
  }

  /// Closes the active log and all opened sorted tables.
  ///
  /// Upkeep stops first, the store's own or a ``maintain()`` caller's (that
  /// call returns), and the memory tables it had not written out yet are
  /// written now, so the next open reads tables rather than replaying logs.
  ///
  /// The store cannot be used after closing. Calling `close()` more than once
  /// is safe.
  ///
  /// - Throws: The first close failure reported by Foundation.
  public func close() async throws {
    guard !closed else { return }
    // The rewrite is reading the tables; it ends, or fails, before closing.
    try ensureNotRewriting()
    // The store's own upkeep finishes its job and stops, and so does a
    // maintain() caller's loop. The spare log for the next rotation is removed unused. A write while
    // either stops may start it again; stop until neither runs. No
    // suspension follows before `closed` is set, so neither can start after.
    closing = true
    // A maintain() caller's loop is stopped the same way and waited for: its
    // job in flight must not write the frozen table this close writes.
    while callerMaintains {
      upkeepStopRequested = true
      maintenanceWake?.finish()
      await withCheckedContinuation { callerUpkeepWaiters.append($0) }
      upkeepStopRequested = false
    }
    while automaticUpkeep != nil || spareLogTask != nil || spareLog != nil {
      await stopAutomaticUpkeep()
      await discardSpareLog()
    }
    guard !closed else { return }
    try ensureNotRewriting()
    // Frozen memory tables upkeep had not reached yet are written out,
    // whoever ran upkeep, so the next open reads tables instead of
    // replaying their logs. A failure is reported and leaves them to that
    // replay. Never compacts below the level-0 cap.
    do {
      try flushHere()
    } catch {
      reportMaintenanceFailure(operation: "flush the store before closing", error: error, retryAfterSeconds: 0)
    }
    closed = true
    // A maintain() caller's loop ends instead of waiting for a wake.
    maintenanceWake?.finish()
    // Writes waiting for room fail: the store is closed.
    resumeFrozenRoomWaiters()
    // The store's own share of the read pins (``readPins``).
    readPins = nil
    publishedSnapshot.clear()
    // Read snapshots pin every table they use and finish outside this actor.
    // Closing must not pull an immutable file from under one; the pins are
    // short-lived scan/page lifetimes, so wait for them before closing files.
    while tables.contains(where: { !$0.isIdleForClose }) || retiringTables.contains(where: { !$0.isIdleForClose }) {
      try Task.checkCancellation()
      try await Task.sleep(for: .milliseconds(1))
    }
    var firstError: any Error?
    do { try closeIdleRetiredTables() }
    catch { if firstError == nil { firstError = error } }
    for table in tables {
      do { try table.close() }
      catch { if firstError == nil { firstError = error } }
    }
    do {
      if log.hasUnsynchronizedRecords { try log.synchronize() }
      try log.close()
    } catch { if firstError == nil { firstError = error } }
    do { try directoryLock.close() }
    catch { if firstError == nil { firstError = error } }
    if let firstError { throw firstError }
  }

  /// Refuses work that would change or copy the tables a bulk rewrite is
  /// replacing.
  func ensureNotRewriting() throws {
    guard !rewriting else { throw KwiftDBError.io("the store is being rewritten in bulk; try again when the rewrite ends") }
  }

  func ensureOpen() throws {
    if closed { throw KwiftDBError.io("store is closed") }
  }

  func removeFile(_ url: URL) throws {
    do {
      if FileManager.default.fileExists(atPath: url.path) {
        try FileManager.default.removeItem(at: url)
      }
    } catch { throw KwiftDBError.io("could not remove \(url.path): \(error)") }
  }

  private static func keyPrecedes(_ lhs: [UInt8], _ rhs: [UInt8]) -> Bool {
    lhs.lexicographicallyPrecedes(rhs)
  }

  static func newestFirst(_ tables: [SortedTable]) -> [SortedTable] {
    tables.sorted {
      if $0.record.level != $1.record.level { return $0.record.level < $1.record.level }
      return $1.record.number < $0.record.number
    }
  }

  static func sortedRecords(_ records: [TableRecord]) -> [TableRecord] {
    records.sorted {
      if $0.level != $1.level { return $0.level < $1.level }
      return $1.number < $0.number
    }
  }

  static func logURL(_ directory: URL, number: DatabaseUInt) -> URL {
    directory.appendingPathComponent("\(number).log", isDirectory: false)
  }

  static func tableURL(_ directory: URL, number: DatabaseUInt) -> URL {
    directory.appendingPathComponent("\(number).table", isDirectory: false)
  }

  /// The logs numbered from `first` on, oldest first: the manifest's log and
  /// the ones frozen memory tables started after it.
  static func liveLogs(in directory: URL, from first: DatabaseUInt) throws -> [DatabaseUInt] {
    let children: [URL]
    do { children = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) }
    catch { throw KwiftDBError.io("could not list \(directory.path): \(error)") }
    return children.compactMap { child -> DatabaseUInt? in
      let parts = child.lastPathComponent.split(separator: ".", omittingEmptySubsequences: false)
      guard parts.count == 2, parts[1] == "log", let number = try? DatabaseUInt(String(parts[0])),
            !(number < first) else { return nil }
      return number
    }.sorted { $0 < $1 }
  }

  /// Advances past orphaned allocated numbers and removes unreferenced files.
  private static func reconcileFiles(in directory: URL, manifest: inout Manifest) throws {
    let manager = FileManager.default
    let children: [URL]
    do { children = try manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) }
    catch { throw KwiftDBError.io("could not list \(directory.path): \(error)") }

    var highestAllocated: DatabaseUInt?
    for child in children {
      let parts = child.lastPathComponent.split(separator: ".", omittingEmptySubsequences: false)
      guard parts.count == 2, parts[1] == "log" || parts[1] == "table",
            let number = try? DatabaseUInt(String(parts[0])) else { continue }
      if highestAllocated == nil || highestAllocated! < number { highestAllocated = number }
    }
    if let highestAllocated, manifest.nextFile <= highestAllocated {
      manifest.nextFile = highestAllocated.incremented()
      try ManifestFile.store(manifest, in: directory)
    }

    var retained = Set(manifest.tables.map { "\($0.number).table" })
    for number in try liveLogs(in: directory, from: manifest.log) { retained.insert("\(number).log") }
    for child in children {
      let name = child.lastPathComponent
      if name.hasSuffix(".log") || name.hasSuffix(".table") {
        if !retained.contains(name) {
          do { try manager.removeItem(at: child) }
          catch { throw KwiftDBError.io("could not remove \(child.path): \(error)") }
        }
      } else if name == ManifestFile.next {
        try? manager.removeItem(at: child)
      }
    }
  }
}
