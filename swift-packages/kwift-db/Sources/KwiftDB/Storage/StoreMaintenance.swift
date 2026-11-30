import Foundation

extension Store {
  /// Writes frozen memory tables out and compacts crowded levels, off the
  /// store's actor, until the calling task is cancelled.
  ///
  /// While it runs, a write never does this upkeep itself, so no read or
  /// write waits for it. Run one at a time per store, for as long as the store
  /// is open; a job in progress when the task is cancelled still finishes.
  public func maintain() async throws {
    guard maintenanceWake == nil else { return }
    let (wakes, wake) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
    maintenanceWake = wake
    defer { maintenanceWake = nil }
    wake.yield()
    // A failed job must not end upkeep, and with it the service that runs
    // it: corrupt inputs are found and left alone from then on, and any
    // other failure is reported and retried after a growing pause.
    var pause = Duration.seconds(30)
    for await _ in wakes {
      while let job = try nextJob() {
        do {
          let written = try await job.runConcurrently()
          try install(job, written: written)
          pause = .seconds(30)
        } catch is CancellationError {
          throw CancellationError()
        } catch {
          try discardOutputs(of: job)
          if case .compact(let inputs, _) = job.work, case KwiftDBError.corruptStorage = error,
             !locateDamage(in: inputs).isEmpty {
            continue
          }
          reportMaintenanceFailure(operation: job.operationName, error: error, retryAfterSeconds: Int(pause.components.seconds))
          try await Task.sleep(for: pause)
          pause = min(pause * 2, .seconds(600))
        }
      }
    }
  }

  /// Removes whatever files a failed job wrote under its reserved numbers;
  /// none of them is in the manifest.
  private func discardOutputs(of job: MaintenanceJob) throws {
    let installed = Set(manifest.tables.map(\.number))
    for number in job.numbers where !installed.contains(number) {
      try removeFile(Self.tableURL(directory, number: number))
    }
  }

  /// Runs every pending job on the actor, for a store no `maintain()` serves.
  ///
  /// A failing job never fails the write that triggered it: corrupt inputs
  /// are found and left alone, and any other failure is reported and left
  /// for the next write to retry.
  func maintainHere() throws {
    while let job = try nextJob() {
      do {
        try install(job, written: try job.run())
      } catch {
        try discardOutputs(of: job)
        if case .compact(let inputs, _) = job.work, case KwiftDBError.corruptStorage = error,
           !locateDamage(in: inputs).isEmpty {
          continue
        }
        reportMaintenanceFailure(operation: job.operationName, error: error, retryAfterSeconds: 0)
        return
      }
    }
  }

  /// The next upkeep: the oldest frozen memory table, else the most crowded
  /// level's compaction, else nil.
  func nextJob() throws -> MaintenanceJob? {
    try ensureOpen()
    try closeIdleRetiredTables()
    // A bulk rewrite replaces every table when it ends; nothing is planned
    // over the tables it is reading.
    guard !rewriting else { return nil }
    if let oldest = frozen.first {
      return MaintenanceJob(work: .flush(oldest.memory), level: 0, numbers: [manifest.takeFileNumber()], directory: directory)
    }
    guard let level = crowdedLevel() else { return nil }
    let inputs = compactionInputs(level: level)
    guard !inputs.contains(where: compactionBlocked) else { return nil }
    guard !inputs.isEmpty else { return nil }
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
    let count = Int(bytes / UInt64(Tuning.tableBytes)) + 2
    compactionPointers[level] = largest
    return MaintenanceJob(
      work: .compact(inputs: inputs.map(\.record), shadowing: shadowing),
      level: target, numbers: (0..<count).map { _ in manifest.takeFileNumber() }, directory: directory)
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
    case .compact(let inputs, _):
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
    let retiredNumbers = Set(retiredTables.map(\.record.number))
    tables = Self.newestFirst(tables.filter { !retiredNumbers.contains($0.record.number) } + opened)
    retiringTables.append(contentsOf: retiredTables)
    try closeIdleRetiredTables()
    for number in retiredLogs { try removeLog(number) }
    // A compaction can leave the next level crowded.
    maintenanceWake?.yield()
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

  private func crowdedLevel() -> Int? {
    if tables.filter({ $0.record.level == 0 }).count >= Tuning.levelZeroTables { return 0 }
    let deepest = tables.map(\.record.level).max() ?? 0
    guard deepest >= 1 else { return nil }
    var limit = Tuning.levelBytes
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
