import Foundation

/// Who runs a store's upkeep (``Store/upkeepOwner``).
enum UpkeepOwner: Sendable, Equatable {
  /// Nobody: the store has not been written since it opened, or it is closed.
  case none
  /// The store's own background task (``Store/startAutomaticUpkeep()``).
  case automatic
  /// A ``Store/maintain()`` caller, on the caller's executor.
  case caller
}

extension Store {
  /// Writes frozen memory tables out and compacts crowded levels, off the
  /// store's actor, on the calling task's executor preference (or, with
  /// none, on KwiftDB's upkeep threads, never the cooperative pool), until
  /// the calling task is cancelled.
  ///
  /// A store keeps itself in shape without it: its first write starts its
  /// own background upkeep, which `close()` stops. Call `maintain()` under
  /// a task executor preference to run that upkeep on threads of your
  /// choosing: the store's own task finishes its current job
  /// and stops, this call takes over, and when it returns the store's own
  /// task resumes. A second concurrent caller returns at once. A write never
  /// compacts, whoever runs upkeep.
  public func maintain() async throws {
    guard !callerMaintains, !closing else { return }
    callerMaintains = true
    defer {
      callerMaintains = false
      let waiting = callerUpkeepWaiters
      callerUpkeepWaiters = []
      for waiter in waiting { waiter.resume() }
      startAutomaticUpkeep()
    }
    await stopAutomaticUpkeep()
    try await Self.runUpkeep(of: WeakStore(self), onUpkeepThreads: !Self.callerChoseExecutor())
  }

  /// Whether the calling task runs under an executor preference of its own;
  /// without one, its jobs would run on the cooperative pool, so upkeep
  /// uses ``UpkeepThreads`` instead.
  private nonisolated static func callerChoseExecutor() -> Bool {
    #if os(WASI)
      return false
    #else
      guard #available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *) else { return false }
      return withUnsafeCurrentTask { $0?.unownedTaskExecutor } != nil
    #endif
  }

  /// Whether upkeep has nothing to do: no frozen memory table to write and
  /// no crowded level to compact.
  var upkeepIsIdle: Bool { frozen.isEmpty && crowdedLevel() == nil }

  /// Who runs upkeep now.
  var upkeepOwner: UpkeepOwner {
    if callerMaintains { return .caller }
    return automaticUpkeep == nil ? .none : .automatic
  }

  /// Starts the store's own upkeep task unless a caller maintains, it runs
  /// already, or the store is closed or being rewritten in bulk.
  func startAutomaticUpkeep() {
    guard automaticUpkeep == nil, !callerMaintains, !upkeepStopRequested, !closing, !rewriting, (try? ensureOpen()) != nil else { return }
    // The task holds the store weakly: it does not keep a dropped store alive.
    let reference = WeakStore(self)
    automaticUpkeep = Task.detached(priority: .utility) {
      do {
        try await Self.runUpkeep(of: reference, onUpkeepThreads: true)
      } catch {
        // Only a closed store ends upkeep with an error; jobs report their
        // own failures (`reportMaintenanceFailure`).
      }
    }
  }

  /// Runs `job` on ``UpkeepThreads``, never the cooperative pool, where its
  /// seconds of synchronous file work would hold a thread every other task
  /// needs. Only the job moves: the store actor's turns before and after
  /// it stay off those threads, so a write never queues behind another
  /// store's compaction. WASI has no threads to move it to.
  private nonisolated static func runOnUpkeepThreads(_ job: MaintenanceJob, compactionOverride: (any Sendable)? = nil) async throws -> [WrittenTable] {
    #if os(WASI)
      try await job.runConcurrently()
    #else
      if #available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *) {
        // A level-0 merge is short and keeps flushes going: it runs with
        // them, never behind a long compaction.
        let threads: any TaskExecutor = if case .compact = job.work {
          (compactionOverride as? any TaskExecutor) ?? UpkeepThreads.compactions
        } else {
          UpkeepThreads.flushes
        }
        return try await withTaskExecutorPreference(threads) { try await job.runConcurrently() }
      } else {
        return try await job.runConcurrently()
      }
    #endif
  }

  /// Stops the store's own upkeep task between jobs and waits for it, so
  /// nothing it started is left half done.
  func stopAutomaticUpkeep() async {
    guard let task = automaticUpkeep else { return }
    automaticUpkeep = nil
    upkeepStopRequested = true
    maintenanceWake?.finish()
    await task.value
    upkeepStopRequested = false
    // Writes waiting for room look again: with no loop running now, they
    // flush themselves or wait for the next owner.
    resumeFrozenRoomWaiters()
  }

  /// The upkeep loop, for whichever owner runs it. The store's own task
  /// runs each job on ``UpkeepThreads``; a `maintain()` caller runs it on
  /// its own executor.
  ///
  /// Flushes and compactions run in two lanes side by side, so a flush never
  /// waits behind a long compaction: memory tables keep being written out,
  /// and writes waiting for room (``waitForFrozenRoom()``) wait for a
  /// compaction only once level 0 reaches its cap (``levelZeroFull``). Each
  /// lane runs its jobs one at a time; their installs take turns on the
  /// actor.
  ///
  /// The lanes hold the store only while they run jobs, never while they
  /// wait for work: a store its owner drops without closing is deallocated
  /// once its jobs in flight finish (its `deinit` ends the lanes), releasing
  /// its directory lock, rather than kept alive by its own upkeep.
  nonisolated static func runUpkeep(of reference: WeakStore, onUpkeepThreads: Bool) async throws {
    guard let lanes = await reference.store?.beginUpkeep() else { return }
    defer {
      lanes.compactionWake.finish()
      lanes.mergeWake.finish()
    }
    try await withThrowingTaskGroup(of: Void.self) { group in
      group.addTask {
        // Writes, stops and the store's deinit end the flush lane; the
        // compaction and merge lanes end with it, after their jobs.
        defer {
          lanes.compactionWake.finish()
          lanes.mergeWake.finish()
        }
        try await runLane(.flushes, wakes: lanes.flushWakes, of: reference, onUpkeepThreads: onUpkeepThreads)
      }
      group.addTask {
        try await runLane(.compactions, wakes: lanes.compactionWakes, of: reference, onUpkeepThreads: onUpkeepThreads)
      }
      group.addTask {
        try await runLane(.merges, wakes: lanes.mergeWakes, of: reference, onUpkeepThreads: onUpkeepThreads)
      }
      try await group.waitForAll()
    }
    await reference.store?.endUpkeep()
  }

  /// Installs the wakes of a new upkeep loop, or nil when one runs already
  /// or a stop is requested.
  private func beginUpkeep() -> UpkeepLanes? {
    guard maintenanceWake == nil, !upkeepStopRequested else { return nil }
    let (flushWakes, flushWake) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
    let (compactionWakes, compactionWake) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
    let (mergeWakes, mergeWake) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
    maintenanceWake = flushWake
    self.compactionWake = compactionWake
    self.mergeWake = mergeWake
    flushWake.yield()
    compactionWake.yield()
    return UpkeepLanes(
      flushWakes: flushWakes, compactionWakes: compactionWakes, compactionWake: compactionWake,
      mergeWakes: mergeWakes, mergeWake: mergeWake)
  }

  /// Removes the ended loop's wakes.
  private func endUpkeep() {
    maintenanceWake = nil
    compactionWake = nil
    mergeWake = nil
  }

  /// One lane of upkeep: on each wake, runs `lane`'s jobs while there are
  /// any; ends when its wakes finish, a stop is requested or the store is
  /// gone.
  private nonisolated static func runLane(
    _ lane: UpkeepLane, wakes: AsyncStream<Void>, of reference: WeakStore, onUpkeepThreads: Bool
  ) async throws {
    // A failed job must not end upkeep, and with it the service that runs
    // it: corrupt inputs are found and left alone from then on, and any
    // other failure is reported and retried after a growing pause.
    var pause = Duration.seconds(30)
    for await _ in wakes {
      guard let store = reference.store else { return }
      guard let next = try await store.runJobs(lane, onUpkeepThreads: onUpkeepThreads, pause: pause) else { return }
      pause = next
    }
  }

  /// Runs `lane`'s jobs until none is left; nil when a stop was requested.
  /// Returns the pause before retrying the next failure.
  private func runJobs(_ lane: UpkeepLane, onUpkeepThreads: Bool, pause: Duration) async throws -> Duration? {
    var pause = pause
    if upkeepStopRequested { return nil }
    while !upkeepStopRequested, let job = try nextJob(lane: lane) {
      do {
        let written = try await onUpkeepThreads
          ? Self.runOnUpkeepThreads(job, compactionOverride: compactionExecutorOverride)
          : job.runConcurrently()
        try install(job, written: written)
        flushed(job, failure: nil)
        pause = .seconds(30)
      } catch is CancellationError {
        try discardOutputs(of: job)
        throw CancellationError()
      } catch {
        try discardOutputs(of: job)
        flushed(job, failure: error)
        if case KwiftDBError.corruptStorage = error, !locateDamage(in: job.inputs).isEmpty {
          continue
        }
        reportMaintenanceFailure(operation: job.operationName, error: error, retryAfterSeconds: Int(pause.components.seconds))
        // Pause in short steps, so a handover or close does not wait out
        // the whole pause.
        let resume = ContinuousClock.now + pause
        while !upkeepStopRequested, ContinuousClock.now < resume {
          try await Task.sleep(for: .milliseconds(100))
        }
        pause = min(pause * 2, .seconds(600))
      }
    }
    return upkeepStopRequested ? nil : pause
  }

  /// Removes whatever files a failed job wrote under its reserved numbers;
  /// none of them is in the manifest.
  private func discardOutputs(of job: MaintenanceJob) throws {
    tablesInFlight.subtract(job.inputs.map(\.number))
    let installed = Set(manifest.tables.map(\.number))
    for number in job.numbers where !installed.contains(number) {
      try removeFile(Self.tableURL(directory, number: number))
    }
  }

  /// Writes frozen memory tables out on the actor, for the moment no upkeep
  /// loop runs (before the store's own task starts, during a handover).
  /// Compacts only while level 0 is at its cap (``levelZeroFull``), the one
  /// case a flush must wait for a compaction; otherwise a write's cost is
  /// bounded by one memory table, whatever the store holds.
  ///
  /// A failing job never fails the write that triggered it: it is reported
  /// and left for upkeep or the next write to retry.
  func flushHere() throws {
    while !frozen.isEmpty, let job = try nextJob() {
      do {
        try install(job, written: try job.run())
        flushed(job, failure: nil)
      } catch {
        try discardOutputs(of: job)
        flushed(job, failure: error)
        if case KwiftDBError.corruptStorage = error, !locateDamage(in: job.inputs).isEmpty {
          continue
        }
        reportMaintenanceFailure(operation: job.operationName, error: error, retryAfterSeconds: 0)
        return
      }
    }
  }

  /// The next upkeep: a merge of the newest level-0 tables when level 0
  /// grows beside a compaction in flight, else the oldest frozen memory
  /// table, else the most crowded level's compaction, else nil.
  ///
  /// Level 0 is kept small without stopping writes: a compaction into level
  /// 1 rewrites every level-1 table its keys overlap, which can take long,
  /// so the level-0 tables flushed meanwhile are merged among themselves
  /// (``levelZeroMergeJob()``), at a cost bounded by level 0. Writes are
  /// paced if merges still fall behind (``waitForFrozenRoom()``), and stop
  /// only at the last-resort cap (``levelZeroFull``).
  ///
  /// - Parameter lane: Only that lane's kind of job; nil for either.
  func nextJob(lane: UpkeepLane? = nil) throws -> MaintenanceJob? {
    try ensureOpen()
    try closeIdleRetiredTables()
    // A bulk rewrite replaces every table when it ends; nothing is planned
    // over the tables it is reading.
    guard !rewriting else { return nil }
    // Merges have a lane of their own, so neither a merge nor a flush
    // waits behind the other.
    if lane == .merges { return levelZeroMergeJob() }
    // Level 0 at its last-resort cap takes no more flushes until a
    // compaction drains it, and writes wait at ``frozenMemoryLimit``.
    if lane != .compactions, !levelZeroFull, let oldest = frozen.first {
      return MaintenanceJob(work: .flush(oldest.memory), level: 0, numbers: [manifest.takeFileNumber()], directory: directory)
    }
    guard lane != .flushes else { return nil }
    guard let level = crowdedLevel() else { return nil }
    let inputs = compactionInputs(level: level)
    guard !inputs.contains(where: compactionBlocked) else { return nil }
    guard !inputs.isEmpty else { return nil }
    // A level-0 merge in flight finishes first; its install wakes this lane.
    guard !inputs.contains(where: { tablesInFlight.contains($0.record.number) }) else { return nil }
    tablesInFlight.formUnion(inputs.map(\.record.number))
    let target = level + 1
    let selected = Set(inputs.map(\.record.number))
    let smallest = inputs.map(\.record.smallest).min { $0.lexicographicallyPrecedes($1) }!
    let largest = inputs.map(\.record.largest).max { $0.lexicographicallyPrecedes($1) }!
    // A deletion still hides something only while a deeper table holds its
    // key. The job receives those overlapping deeper tables so it can answer
    // that question key by key instead of keeping every tombstone in the range.
    let shadowing = tables.filter {
      $0.record.level > target && !selected.contains($0.record.number) && $0.record.overlaps(smallest, largest)
    }.map(\.record)
    let bytes = inputs.reduce(UInt64(0)) { $0 + $1.size }
    let count = Int(bytes / UInt64(writeTuning.tableBytes)) + 2
    compactionPointers[level] = largest
    return MaintenanceJob(
      work: .compact(inputs: inputs.map(\.record), shadowing: shadowing),
      level: target, numbers: (0..<count).map { _ in manifest.takeFileNumber() }, directory: directory,
      tableBytes: writeTuning.tableBytes)
  }

  /// Puts a finished job's tables in the manifest and removes what they replace.
  func install(_ job: MaintenanceJob, written: [WrittenTable]) throws {
    try ensureOpen()
    var opened: [SortedTable] = []
    do {
      for table in written {
        opened.append(try SortedTable.open(record: table.record, at: Self.tableURL(directory, number: table.record.number)))
      }
    } catch {
      for table in opened { try? table.close() }
      throw error
    }
    var proposed = manifest
    var retiredTables: [SortedTable] = []
    var retiredLogs: [DatabaseUInt] = []
    var flushed: FrozenMemory?
    switch job.work {
    case .flush:
      let memory = frozen.removeFirst()
      flushed = memory
      retiredLogs = memory.logs
    case .compact(let inputs, _), .mergeLevelZero(let inputs):
      let numbers = Set(inputs.map(\.number))
      retiredTables = tables.filter { numbers.contains($0.record.number) }
      proposed.tables.removeAll { numbers.contains($0.number) }
    }
    proposed.tables = Self.sortedRecords(proposed.tables + written.map(\.record))
    proposed.log = firstLiveLog
    do {
      try ManifestFile.store(proposed, in: directory)
    } catch {
      // Not installed: the flushed memory still holds the only copy of its
      // writes (its table is about to be discarded), so it goes back for
      // the next flush to retry.
      if let flushed { frozen.insert(flushed, at: 0) }
      for table in opened { try? table.close() }
      throw error
    }
    manifest = proposed
    tablesInFlight.subtract(job.inputs.map(\.number))
    if case .mergeLevelZero = job.work { writeWaits.levelZeroMerges += 1 }
    for table in written { upkeepBytesWritten &+= table.size }
    let retiredNumbers = Set(retiredTables.map(\.record.number))
    tables = Self.newestFirst(tables.filter { !retiredNumbers.contains($0.record.number) } + opened)
    retiringTables.append(contentsOf: retiredTables)
    try closeIdleRetiredTables()
    for number in retiredLogs { try removeLog(number) }
    republishForReaders()
    // A flush can crowd level 0, and a compaction the next level; either
    // can give the merge lane work.
    compactionWake?.yield()
    mergeWake?.yield()
    // A compaction that drained level 0 makes room for the flushes it held,
    // and frees tables a level-0 merge may take.
    if case .compact = job.work { maintenanceWake?.yield() }
    // Writes paced by level 0's size look again.
    if case .flush = job.work {} else { resumeFrozenRoomWaiters() }
  }

  /// Closes and removes retired tables no read snapshot still uses. A pinned
  /// table stays in `retiringTables` for a later upkeep pass; its bytes remain
  /// valid for the snapshot because immutable table files are not closed
  /// underneath a reader.
  func closeIdleRetiredTables() throws {
    guard !retiringTables.isEmpty else { return }
    var waiting: [SortedTable] = []
    var firstFailure: (table: SortedTable, error: any Error)?
    for table in retiringTables {
      guard table.isIdleForClose else {
        waiting.append(table)
        continue
      }
      do {
        try table.close()
        try removeFile(Self.tableURL(directory, number: table.record.number))
      } catch {
        waiting.append(table)
        if firstFailure == nil { firstFailure = (table, error) }
      }
    }
    retiringTables = waiting
    if let firstFailure {
      throw KwiftDBError.io("could not retire table \(firstFailure.table.record.number): \(firstFailure.error)")
    }
  }

  /// Level-0 tables past which flushes wait for a compaction, the last
  /// resort (``nextJob(lane:)``).
  var levelZeroStopTables: Int { writeTuning.levelZeroTables * Tuning.levelZeroStopMultiple }

  /// Whether level 0 holds ``levelZeroStopTables`` tables or more beside
  /// those a compaction in flight is already draining, and a compaction can
  /// drain it. Counting the drained tables would stop writes for the whole
  /// of a long compaction that took many of them, which is the stall merges
  /// and pacing exist to avoid; what a read merges stays bounded by twice
  /// the cap. While a damaged table blocks that compaction, flushes go on:
  /// waiting would stop writes until the salvage.
  var levelZeroFull: Bool {
    freeLevelZero.count >= levelZeroStopTables
      && !compactionInputs(level: 0).contains(where: compactionBlocked)
  }

  /// The level-0 tables no job in flight is replacing, newest first: those
  /// flushed since the compaction in flight took level 0.
  private var freeLevelZero: [SortedTable] {
    tables.filter { $0.record.level == 0 && !tablesInFlight.contains($0.record.number) }
  }

  /// A merge of the newest level-0 tables into one, or nil when level 0 is
  /// small or no compaction is in flight (the compaction lane takes level 0
  /// itself then).
  ///
  /// The merged tables are a run of the newest, all newer than any table
  /// left out, so the merged table, numbered after them, keeps every key's
  /// newest version on top. The run takes a table only while it is at most
  /// twice what the run holds so far, so a large merged table is rewritten
  /// only once as much has arrived again: the merges' cost stays a small
  /// multiple of what is flushed, however long the compaction runs. The
  /// merge streams its output (``MaintenanceJob/Work/mergeLevelZero(inputs:)``),
  /// so its memory does not grow with its inputs.
  private func levelZeroMergeJob() -> MaintenanceJob? {
    guard !tablesInFlight.isEmpty else { return nil }
    let free = freeLevelZero
    guard free.count >= writeTuning.levelZeroTables * Tuning.levelZeroMergeMultiple else { return nil }
    var run: [SortedTable] = []
    var bytes: UInt64 = 0
    for table in free {
      if compactionBlocked(table) { break }
      if run.count >= 2, table.size > bytes * 2 { break }
      run.append(table)
      bytes += table.size
    }
    guard run.count >= 2 else { return nil }
    tablesInFlight.formUnion(run.map(\.record.number))
    return MaintenanceJob(
      work: .mergeLevelZero(inputs: run.map(\.record)), level: 0,
      numbers: [manifest.takeFileNumber()], directory: directory, tableBytes: .max)
  }

  /// The spacing between writes while level-0 merges fall behind, zero
  /// otherwise. Writes commit one per interval, whoever writes, so the
  /// interval bounds the store's write rate, not one writer's: it starts at
  /// ``Tuning/levelZeroSlowdownStep`` and doubles every two free level-0
  /// tables past the slowdown, up to ``Tuning/levelZeroSlowdownLimit``.
  var levelZeroPace: Duration {
    let past = freeLevelZero.count - writeTuning.levelZeroTables * Tuning.levelZeroSlowdownMultiple
    guard past >= 0 else { return .zero }
    let doublings = min(past / 2, 30)
    return min(Tuning.levelZeroSlowdownStep * (1 << doublings), Tuning.levelZeroSlowdownLimit)
  }

  private func crowdedLevel() -> Int? {
    if tables.filter({ $0.record.level == 0 }).count >= writeTuning.levelZeroTables { return 0 }
    let deepest = tables.map(\.record.level).max() ?? 0
    guard deepest >= 1 else { return nil }
    var limit = writeTuning.levelBytes
    for level in 1...deepest {
      if level > 1 { limit = limit > UInt64.max / 10 ? UInt64.max : limit * 10 }
      let bytes = tables.filter { $0.record.level == level }.reduce(UInt64(0)) { $0 &+ $1.size }
      if bytes > limit { return level }
    }
    return nil
  }

  /// Level 0's tables overlap, so all of them go down together; a deeper
  /// level sends one table, the next after the last one sent. Either way the
  /// tables of the next level that overlap them join the merge, and no other.
  private func compactionInputs(level: Int) -> [SortedTable] {
    let sources: [SortedTable]
    if level == 0 {
      sources = tables.filter { $0.record.level == 0 }
    } else {
      // A damaged table, or one whose merge would read a damaged table,
      // waits for its salvage; the level's other tables still compact.
      let candidates = tables.filter { $0.record.level == level && !compactionBlocked($0) }
        .filter { candidate in
          !tables.contains { $0.record.level == level + 1 && compactionBlocked($0) && $0.record.overlaps(candidate.record.smallest, candidate.record.largest) }
        }
        .sorted { $0.record.smallest.lexicographicallyPrecedes($1.record.smallest) }
      let after = compactionPointers[level]
      guard let next = candidates.first(where: { after.map($0.record.smallest.lexicographicallyPrecedes) == false && $0.record.smallest != after })
        ?? candidates.first else { return [] }
      sources = [next]
    }
    guard !sources.isEmpty else { return [] }
    let smallest = sources.map(\.record.smallest).min { $0.lexicographicallyPrecedes($1) }!
    let largest = sources.map(\.record.largest).max { $0.lexicographicallyPrecedes($1) }!
    let overlapping = tables.filter { $0.record.level == level + 1 && $0.record.overlaps(smallest, largest) }
    return sources + overlapping
  }
}

extension Store {
  /// How many frozen memory tables upkeep may fall behind by before writes
  /// wait for it: memory stays within this many memory tables (each about
  /// ``StoreWriteTuning/memoryTableBytes``) beyond the live one.
  static let frozenMemoryLimit = 4

  /// Waits until upkeep is less than ``frozenMemoryLimit`` memory tables
  /// behind, so a write never grows memory without bound. Flushes stop
  /// while level 0 is at its cap (``levelZeroFull``), so writes then wait
  /// for a compaction too. With no upkeep loop to wait for, does that work
  /// here instead (``flushHere()``).
  ///
  /// - Throws: The store's state errors once it closes or a bulk rewrite
  ///   starts, and the last flush's failure while flushes fail.
  func waitForFrozenRoom() async throws {
    startAutomaticUpkeep()
    let pace = upkeepOwner == .none ? .zero : levelZeroPace
    if pace > .zero {
      let now = ContinuousClock.now
      let slot = max(now, nextPacedWrite)
      nextPacedWrite = slot + pace
      if slot > now {
        writeWaits.paced += 1
        writeWaits.pacedSeconds += (slot - now).seconds
        try await Task.sleep(until: slot)
        try ensureOpen()
        try ensureNotRewriting()
      }
    }
    guard frozen.count >= Self.frozenMemoryLimit else { return }
    let waiting = ContinuousClock.now
    let atCap = levelZeroFull
    defer {
      let seconds = (ContinuousClock.now - waiting).seconds
      writeWaits.stopped += 1
      writeWaits.stoppedSeconds += seconds
      if atCap { writeWaits.stoppedAtCapSeconds += seconds }
      writeWaits.longestStopSeconds = max(writeWaits.longestStopSeconds, seconds)
    }
    while frozen.count >= Self.frozenMemoryLimit {
      if let flushFailure {
        throw KwiftDBError.io("upkeep is \(frozen.count) memory tables behind and cannot write them out: \(flushFailure)")
      }
      if maintenanceWake == nil, upkeepOwner == .none {
        try flushHere()
        if let flushFailure { throw KwiftDBError.io("cannot write frozen memory tables out: \(flushFailure)") }
        return
      }
      maintenanceWake?.yield()
      await withCheckedContinuation { frozenRoomWaiters.append($0) }
      try ensureOpen()
      try ensureNotRewriting()
    }
  }

  /// Records a job's outcome for writes waiting for room: a flush that
  /// installed or failed wakes them; a compaction does not change room.
  func flushed(_ job: MaintenanceJob, failure: (any Error)?) {
    guard case .flush = job.work else { return }
    flushFailure = failure
    resumeFrozenRoomWaiters()
  }

  /// Wakes every write waiting for room to look again.
  func resumeFrozenRoomWaiters() {
    let waiters = frozenRoomWaiters
    frozenRoomWaiters = []
    for waiter in waiters { waiter.resume() }
  }
}

/// The two lanes upkeep runs side by side (``Store/nextJob(lane:)``).
enum UpkeepLane: Sendable {
  /// Writing frozen memory tables out, oldest first.
  case flushes
  /// Merging crowded levels down.
  case compactions
  /// Merging the newest level-0 tables beside a compaction in flight.
  case merges
}

/// A store held weakly by its upkeep loop (``Store/runUpkeep(of:onUpkeepThreads:)``).
final class WeakStore: Sendable {
  nonisolated(unsafe) weak var store: Store?

  init(_ store: Store) { self.store = store }
}

/// A new upkeep loop's wakes (``Store/beginUpkeep()``).
struct UpkeepLanes: Sendable {
  let flushWakes: AsyncStream<Void>
  let compactionWakes: AsyncStream<Void>
  let compactionWake: AsyncStream<Void>.Continuation
  let mergeWakes: AsyncStream<Void>
  let mergeWake: AsyncStream<Void>.Continuation
}

extension Store {
  /// Runs the store's own compactions on `executor` (a `TaskExecutor`)
  /// instead of ``UpkeepThreads/compactions``; for tests that hold
  /// compactions back to show what does not wait for them.
  func runCompactions(on executor: any Sendable) {
    compactionExecutorOverride = executor
  }
}

/// How long a store's writes waited for its upkeep since it opened
/// (``Store/upkeepWaits()``).
public struct StoreWriteWaits: Sendable, Equatable {
  /// Writes paced while level-0 merges fell behind, and their pauses.
  public var paced = 0
  public var pacedSeconds = 0.0
  /// Writes that waited for upkeep to write frozen memory tables out.
  public var stopped = 0
  public var stoppedSeconds = 0.0
  /// The part of ``stoppedSeconds`` spent while level 0 was at its
  /// last-resort cap.
  public var stoppedAtCapSeconds = 0.0
  /// The longest such wait.
  public var longestStopSeconds = 0.0
  /// Level-0 merges installed.
  public var levelZeroMerges = 0

  public init() {}
}

extension Store {
  /// How long writes waited for upkeep since the store opened.
  public func upkeepWaits() -> StoreWriteWaits { writeWaits }
}
