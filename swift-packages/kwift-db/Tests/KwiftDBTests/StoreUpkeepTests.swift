import Foundation
@testable import KwiftDB
import Testing

/// A store keeps itself in shape: its first write starts its own upkeep, a
/// write never waits for a compaction, a `maintain()` caller takes upkeep
/// over and hands it back, and close, or dropping the store, stops it.
@Suite("Store upkeep")
struct StoreUpkeepTests {
  private func directory() throws -> URL {
    let root = FileManager.default.temporaryDirectory.appending(path: "store-upkeep-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
  }

  @Test("a long compaction into level 1 never stops writes: level-0 merges keep level 0 bounded meanwhile", .timeLimit(.minutes(1)))
  func writesGoOnBesideALongCompaction() async throws {
    let root = try directory()
    defer { try? FileManager.default.removeItem(at: root) }
    // Small tables, so a few hundred KB need many flushes and compactions.
    let tuning = StoreWriteTuning(memoryTableBytes: 64 << 10, tableBytes: 64 << 10, levelZeroTables: 2, levelBytes: 256 << 10)
    let store = try Store(directory: root, writeTuning: tuning)
    // No compaction into level 1 can finish until the gate opens.
    let held = GatedExecutor()
    await store.runCompactions(on: held)
    let value = [UInt8](repeating: 7, count: 1_000)
    let batches = 500
    var mostLevelZero = 0
    // 2 MB is about 30 memory tables, many times the last-resort cap's
    // worth of level-0 tables: every write lands while the compaction is
    // held, and level 0 never reaches that cap.
    for number in 0..<batches {
      var batch = WriteBatch()
      for row in 0..<4 { batch.put(value, for: Array("k-\(String(format: "%05d", number))-\(row)".utf8)) }
      try await store.write(batch)
      mostLevelZero = max(mostLevelZero, await store.tables.filter { $0.record.level == 0 }.count)
    }
    let waits = await store.upkeepWaits()
    #expect(waits.levelZeroMerges > 0)
    #expect(waits.stoppedAtCapSeconds == 0)
    #expect(mostLevelZero < (await store.levelZeroStopTables))
    // Reads see every write, deleted keys stay deleted across merges.
    var deletions = WriteBatch()
    for number in stride(from: 0, to: batches, by: 2) { deletions.delete(Array("k-\(String(format: "%05d", number))-0".utf8)) }
    try await store.write(deletions)
    #expect(try await store.scan(from: Array("k-".utf8), to: Array("k.".utf8)).count == batches * 4 - batches / 2)

    held.open()
    for _ in 0..<1_000 where !(await store.upkeepIsIdle) {
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(await store.upkeepIsIdle)
    try await store.close()
    let reopened = try Store(directory: root)
    #expect(try await reopened.scan(from: Array("k-".utf8), to: Array("k.".utf8)).count == batches * 4 - batches / 2)
    try await reopened.close()
  }

  @Test("a store dropped without close releases its directory once its jobs finish", .timeLimit(.minutes(1)))
  func droppedStoreReleasesItsDirectory() async throws {
    let root = try directory()
    defer { try? FileManager.default.removeItem(at: root) }
    let tuning = StoreWriteTuning(memoryTableBytes: 64 << 10, tableBytes: 64 << 10, levelZeroTables: 2, levelBytes: 256 << 10)
    do {
      let store = try Store(directory: root, writeTuning: tuning)
      let value = [UInt8](repeating: 5, count: 1_000)
      for number in 0..<200 {
        var batch = WriteBatch()
        batch.put(value, for: Array("d-\(String(format: "%05d", number))".utf8))
        try await store.write(batch)
      }
      // Dropped here, upkeep running, never closed.
    }
    // Its upkeep must not keep it, and its directory lock, alive.
    var reopened: Store?
    for _ in 0..<1_000 {
      if let store = try? Store(directory: root, writeTuning: tuning) {
        reopened = store
        break
      }
      try await Task.sleep(for: .milliseconds(10))
    }
    let store = try #require(reopened)
    #expect(try await store.scan(from: Array("d-".utf8), to: Array("d.".utf8)).count == 200)
    try await store.close()
  }

  @Test("maintain() takes upkeep over once and hands it back", .timeLimit(.minutes(1)))
  func maintainTakesOverOnce() async throws {
    let root = try directory()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try Store(directory: root)
    #expect(await store.upkeepOwner == .none)
    var batch = WriteBatch()
    batch.put([1], for: Array("key".utf8))
    try await store.write(batch)
    #expect(await store.upkeepOwner == .automatic)

    let caller = Task { try await store.maintain() }
    for _ in 0..<500 where await store.upkeepOwner != .caller {
      try await Task.sleep(for: .milliseconds(2))
    }
    #expect(await store.upkeepOwner == .caller)
    // A second caller does not start a second loop: it returns at once.
    try await store.maintain()
    #expect(await store.upkeepOwner == .caller)

    caller.cancel()
    _ = await caller.result
    #expect(await store.upkeepOwner == .automatic)
    try await store.close()
  }

  @Test("close stops a maintain() caller and writes its memory tables out", .timeLimit(.minutes(1)))
  func closeWritesOutWhatACallerLeft() async throws {
    let root = try directory()
    defer { try? FileManager.default.removeItem(at: root) }
    let tuning = StoreWriteTuning(memoryTableBytes: 64 << 10, tableBytes: 64 << 10, levelZeroTables: 4, levelBytes: 1 << 20)
    let store = try Store(directory: root, writeTuning: tuning)
    // The caller's upkeep is starved: frozen memory tables pile up.
    let starved = GatedExecutor()
    let caller = Task { try await withTaskExecutorPreference(starved) { try await store.maintain() } }
    for _ in 0..<500 where await store.upkeepOwner != .caller {
      try await Task.sleep(for: .milliseconds(2))
    }
    let value = [UInt8](repeating: 4, count: 1_000)
    for number in 0..<150 {
      var batch = WriteBatch()
      batch.put(value, for: Array("c-\(String(format: "%05d", number))".utf8))
      try await store.write(batch)
      if await store.frozen.count >= 2 { break }
    }
    #expect(await store.frozen.count >= 2)
    let closing = Task { try await store.close() }
    starved.open()
    try await closing.value
    // The caller's call returned, and nothing is left to replay but the
    // live memory table's log.
    try await caller.value
    let logs = try FileManager.default.contentsOfDirectory(atPath: root.path).filter { $0.hasSuffix(".log") }
    #expect(logs.count == 1, "logs left after close: \(logs)")
  }

  @Test("close stops the store's own upkeep", .timeLimit(.minutes(1)))
  func closeStopsUpkeep() async throws {
    let root = try directory()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try Store(directory: root)
    var batch = WriteBatch()
    batch.put([1], for: Array("key".utf8))
    try await store.write(batch)
    #expect(await store.upkeepOwner == .automatic)
    try await store.close()
    #expect(await store.upkeepOwner == .none)
    await #expect(throws: KwiftDBError.self) { try await store.write(batch) }
    // The directory is free again.
    let reopened = try Store(directory: root)
    #expect(try await reopened.get(Array("key".utf8)) == [1])
    try await reopened.close()
  }

  @Test("writes wait for starved upkeep, so memory stays bounded, and go on once it resumes", .timeLimit(.minutes(1)))
  func starvedUpkeepBoundsMemory() async throws {
    let root = try directory()
    defer { try? FileManager.default.removeItem(at: root) }
    let tuning = StoreWriteTuning(memoryTableBytes: 64 << 10, tableBytes: 64 << 10, levelZeroTables: 4, levelBytes: 1 << 20)
    let store = try Store(directory: root, writeTuning: tuning)
    // Upkeep runs under an executor that runs nothing until opened: its
    // first flush starts and cannot finish.
    let starved = GatedExecutor()
    let upkeep = Task {
      try await withTaskExecutorPreference(starved) { try await store.maintain() }
    }
    for _ in 0..<500 where await store.upkeepOwner != .caller {
      try await Task.sleep(for: .milliseconds(2))
    }
    let progress = WriteProgress()
    let value = [UInt8](repeating: 3, count: 1_000)
    let batches = 400
    let writer = Task {
      for number in 0..<batches {
        var batch = WriteBatch()
        for row in 0..<4 { batch.put(value, for: Array("k-\(number)-\(row)".utf8)) }
        try await store.write(batch)
        await progress.advance()
      }
    }
    // 1.6 MB of writes against 64 KB memory tables: unbounded, they would
    // freeze about 25 tables. Writes stall instead, with memory bounded.
    var stalledAt = -1
    for _ in 0..<500 {
      try await Task.sleep(for: .milliseconds(10))
      let done = await progress.count
      if done == stalledAt { break }
      stalledAt = done
    }
    let frozenTables = await store.frozen.count
    let frozenBytes = await store.frozen.reduce(0) { $0 + $1.memory.bytes }
    print("starved upkeep: writes stalled after \(stalledAt) of \(batches) batches, \(frozenTables) frozen tables, \(frozenBytes) bytes")
    #expect(stalledAt < batches)
    #expect(frozenTables <= Store.frozenMemoryLimit + 1)
    #expect(frozenBytes <= (Store.frozenMemoryLimit + 1) * (tuning.memoryTableBytes + 8_000))

    starved.open()
    try await writer.value
    #expect(await progress.count == batches)
    upkeep.cancel()
    _ = await upkeep.result
    try await store.close()
    let reopened = try Store(directory: root)
    #expect(try await reopened.scan(from: Array("k-".utf8), to: Array("k.".utf8)).count == batches * 4)
    try await reopened.close()
  }
}

/// Counts completed writes.
private actor WriteProgress {
  private(set) var count = 0
  func advance() { count += 1 }
}

/// A task executor that runs nothing until ``open()``: upkeep run under it
/// is starved.
private final class GatedExecutor: TaskExecutor, Sendable {
  private let queue = DispatchQueue(label: "gated-upkeep")
  private let gate = DispatchSemaphore(value: 0)

  init() {
    queue.async { [gate] in gate.wait() }
  }

  func open() { gate.signal() }

  func enqueue(_ job: consuming ExecutorJob) {
    let job = UnownedJob(job)
    let executor = asUnownedTaskExecutor()
    queue.async { job.runSynchronously(on: executor) }
  }
}
