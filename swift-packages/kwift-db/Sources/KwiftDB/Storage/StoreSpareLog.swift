import Foundation

/// A write-ahead log created and made durable ahead of the rotation that
/// will use it (``Store/prepareSpareLog()``).
///
/// A rotation used to create its new log inside the write that filled the
/// memory table, and that log's first append paid for the new file: its
/// `fsync` also made the file's creation durable, up to half a second on a
/// busy disk (measured 2026-12-07), all on one durable write. Now the file
/// is created, synchronized and entered in the directory off the write path,
/// and a rotation only swaps it in.
final class SpareLog: @unchecked Sendable {
  /// The file number the log was created under.
  let number: DatabaseUInt
  /// The empty log, ready for its first append. Owned by whoever holds this.
  let writer: LogWriter

  init(number: DatabaseUInt, writer: LogWriter) {
    self.number = number
    self.writer = writer
  }

  /// Creates an empty log at `url`, synchronizes it and its directory, off
  /// the store's executor.
  @concurrent static func create(number: DatabaseUInt, at url: URL) async throws -> SpareLog {
    let writer = try LogWriter.create(at: url)
    do {
      try writer.synchronize()
      try synchronizeDirectory(url.deletingLastPathComponent())
    } catch {
      try? writer.close()
      try? FileManager.default.removeItem(at: url)
      throw error
    }
    return SpareLog(number: number, writer: writer)
  }
}

extension Store {
  /// Starts creating the next rotation's log unless one is ready or being
  /// made. An empty spare log left by a crash is harmless: recovery replays
  /// it as an empty live log.
  func prepareSpareLog() {
    guard spareLog == nil, spareLogTask == nil, (try? ensureOpen()) != nil else { return }
    let number = manifest.takeFileNumber()
    let url = Self.logURL(directory, number: number)
    // Held weakly, like upkeep: a dropped store is not kept alive by it.
    let reference = WeakStore(self)
    spareLogTask = Task {
      do {
        let spare = try await SpareLog.create(number: number, at: url)
        if let store = reference.store {
          await store.adoptSpareLog(spare)
        } else {
          try? spare.writer.close()
          try? FileManager.default.removeItem(at: url)
        }
      } catch {
        await reference.store?.spareLogFailed(error)
      }
    }
  }

  /// Keeps a finished spare log for the next rotation; removes it when the
  /// store closed meanwhile.
  private func adoptSpareLog(_ spare: SpareLog) {
    spareLogTask = nil
    if (try? ensureOpen()) == nil {
      discard(spare)
      return
    }
    spareLog = spare
  }

  private func spareLogFailed(_ error: any Error) {
    spareLogTask = nil
    // The next rotation creates its log itself, as before spare logs.
    reportMaintenanceFailure(operation: "create the next write-ahead log", error: error, retryAfterSeconds: 0)
  }

  /// The log for a rotation: the spare one when ready, otherwise a new one
  /// created here; either way the next spare log starts being made.
  func takeRotationLog() throws -> (number: DatabaseUInt, writer: LogWriter) {
    defer { prepareSpareLog() }
    if let spare = spareLog {
      spareLog = nil
      return (spare.number, spare.writer)
    }
    let number = manifest.takeFileNumber()
    return (number, try LogWriter.create(at: Self.logURL(directory, number: number)))
  }

  /// Waits for a spare log being made and removes the unused spare, so a
  /// closed store leaves no log beyond the ones its writes are in.
  func discardSpareLog() async {
    if let task = spareLogTask { await task.value }
    if let spare = spareLog {
      spareLog = nil
      discard(spare)
    }
  }

  private func discard(_ spare: SpareLog) {
    try? spare.writer.close()
    try? removeFile(Self.logURL(directory, number: spare.number))
  }
}
