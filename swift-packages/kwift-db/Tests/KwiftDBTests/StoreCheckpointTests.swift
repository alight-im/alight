import Foundation
import KwiftDB
import Testing

/// A checkpoint is a whole database as of the moment it was taken, and
/// restoring it puts exactly that back.
@Suite("Store checkpoints")
struct StoreCheckpointTests {
  static func put(_ key: String, _ value: String, in database: Database) async throws {
    var batch = WriteBatch()
    batch.put(Array(value.utf8), for: Array(key.utf8))
    try await database.writeBatch(batch)
  }

  static func value(_ key: String, in database: Database) async throws -> String? {
    try await database.readKey(Array(key.utf8)).map { String(decoding: $0, as: UTF8.self) }
  }

  @Test("a checkpoint delta reconstructs later writes and rejects a different base")
  func checkpointDeltaRoundTrip() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "checkpoint-delta-\(UUID().uuidString)")
    defer {
      do { try FileManager.default.removeItem(at: root) } catch { Issue.record("could not remove \(root.path): \(error)") }
    }
    let data = root.appending(path: "data")
    let base = root.appending(path: "base")
    let newer = root.appending(path: "newer")
    let delta = root.appending(path: "delta")
    let rebuilt = root.appending(path: "rebuilt")
    let database = try Database(directory: data)
    for round in 0..<40 {
      var batch = WriteBatch()
      for index in 0..<200 {
        batch.put(Array("round-\(round)-\(String(repeating: "z", count: 1000))".utf8),
                  for: Array("key-\(index)".utf8))
      }
      try await database.writeBatch(batch)
    }
    try await Self.put("state", "base", in: database)
    try await database.checkpoint(into: base)
    for round in 0..<40 {
      var batch = WriteBatch()
      for index in 0..<200 {
        batch.put(Array("new-\(round)-\(String(repeating: "q", count: 1000))".utf8),
                  for: Array("new-key-\(index)".utf8))
      }
      try await database.writeBatch(batch)
    }
    try await Self.put("state", "new", in: database)
    try await Self.put("added", "after base", in: database)
    // The store's background upkeep writes a table the base does not have,
    // for the delta to transfer. A checkpoint holds only installed tables (a
    // table still being written is not one), so retake it until it has one.
    let tables = { (directory: URL) in
      Set(try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { $0.hasSuffix(".table") })
    }
    try await database.checkpoint(into: newer)
    for _ in 0..<3_000 where try tables(newer).isSubset(of: tables(base)) {
      try FileManager.default.removeItem(at: newer)
      try await Task.sleep(for: .milliseconds(10))
      try await database.checkpoint(into: newer)
    }
    try await database.close()

    try Store.checkpointDelta(base: base, newer: newer, into: delta)
    try Store.reconstructCheckpoint(base: base, delta: delta, into: rebuilt)
    #expect(try Store.damagedTables(in: rebuilt).isEmpty)
    let copy = try Database(directory: rebuilt)
    #expect(try await Self.value("state", in: copy) == "new")
    #expect(try await Self.value("added", in: copy) == "after base")
    #expect(try await Self.value("key-42", in: copy) != nil)
    try await copy.close()
    #expect(throws: KwiftDBError.self) {
      try Store.reconstructCheckpoint(base: newer, delta: delta, into: root.appending(path: "wrong"))
    }
    let transferred = try #require(
      try FileManager.default.contentsOfDirectory(at: delta, includingPropertiesForKeys: nil)
        .first { $0.pathExtension == "table" })
    try FileManager.default.removeItem(at: transferred)
    #expect(throws: KwiftDBError.self) {
      try Store.reconstructCheckpoint(base: base, delta: delta, into: root.appending(path: "incomplete"))
    }
  }

  @Test("benchmark a production-size checkpoint delta",
        .enabled(if: ProcessInfo.processInfo.environment["KWIFTDB_DELTA_BENCHMARK_BASE"] != nil))
  func benchmarkCheckpointDelta() throws {
    let environment = ProcessInfo.processInfo.environment
    let base = URL(fileURLWithPath: try #require(environment["KWIFTDB_DELTA_BENCHMARK_BASE"]), isDirectory: true)
    let newer = URL(fileURLWithPath: try #require(environment["KWIFTDB_DELTA_BENCHMARK_NEWER"]), isDirectory: true)
    let root = FileManager.default.temporaryDirectory.appending(path: "checkpoint-delta-bench-\(UUID().uuidString)")
    defer {
      do { try FileManager.default.removeItem(at: root) } catch { Issue.record("could not remove \(root.path): \(error)") }
    }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    let delta = root.appending(path: "delta")
    let rebuilt = root.appending(path: "rebuilt")
    let clock = ContinuousClock()
    let start = clock.now
    try Store.checkpointDelta(base: base, newer: newer, into: delta)
    try Store.reconstructCheckpoint(base: base, delta: delta, into: rebuilt)
    print("Production-size checkpoint delta and reconstruction took \(start.duration(to: clock.now))")
    #expect(try Store.damagedTables(in: rebuilt).isEmpty)
  }

  @Test("a checkpoint opens as the database it copied, and restoring it drops later writes")
  func checkpointAndRestore() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "checkpoint-\(UUID().uuidString)")
    defer {
      do { try FileManager.default.removeItem(at: root) } catch { Issue.record("could not remove \(root.path): \(error)") }
    }
    let directory = root.appending(path: "data")
    let checkpoint = root.appending(path: "checkpoint")
    let database = try Database(directory: directory)
    // Enough rounds that sorted tables are flushed beside the log.
    for round in 0..<40 {
      var batch = WriteBatch()
      for index in 0..<200 {
        batch.put(Array("round-\(round)-\(String(repeating: "y", count: 1000))".utf8), for: Array("key-\(index)".utf8))
      }
      try await database.writeBatch(batch)
    }
    try await Self.put("state", "checkpointed", in: database)
    // The store's background upkeep writes the frozen memory tables out.
    let hasTable = { try FileManager.default.contentsOfDirectory(atPath: directory.path).contains { $0.hasSuffix(".table") } }
    for _ in 0..<3_000 where try !hasTable() {
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(try hasTable())
    try await database.checkpoint(into: checkpoint)
    try await Self.put("state", "later", in: database)
    try await Self.put("added", "later", in: database)
    try await database.close()

    let copy = try Database(directory: checkpoint)
    #expect(try await Self.value("state", in: copy) == "checkpointed")
    #expect(try await Self.value("added", in: copy) == nil)
    try await copy.close()

    // Something that is not the store's stays where it is.
    try Data("kept".utf8).write(to: directory.appending(path: "openai-host-id"))
    try Store.restoreCheckpoint(checkpoint, into: directory, displacingInto: root.appending(path: "displaced"))
    #expect(try Store.unfinishedRestore(in: directory) == nil)
    let restored = try Database(directory: directory)
    #expect(try await Self.value("state", in: restored) == "checkpointed")
    #expect(try await Self.value("added", in: restored) == nil)
    #expect(try await Self.value("key-3", in: restored) == "round-39-\(String(repeating: "y", count: 1000))")
    try await restored.verify()
    try await restored.close()
    #expect(FileManager.default.fileExists(atPath: directory.appending(path: "openai-host-id").path))
    #expect(FileManager.default.fileExists(atPath: root.appending(path: "displaced/MANIFEST").path))
  }

  @Test("an interrupted restore finishes when rerun with the same displaced directory")
  func interruptedRestoreRerunSameDisplacedDirectory() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "checkpoint-\(UUID().uuidString)")
    defer {
      do { try FileManager.default.removeItem(at: root) } catch { Issue.record("could not remove \(root.path): \(error)") }
    }
    let directory = root.appending(path: "data")
    let checkpoint = root.appending(path: "checkpoint")
    let displaced = root.appending(path: "displaced")
    let database = try Database(directory: directory)
    try await Self.put("state", "checkpointed", in: database)
    try await database.checkpoint(into: checkpoint)
    try await database.close()

    // Recreate the state a crash leaves after the first attempt has displaced
    // the original store files and copied one checkpoint log back.
    let manager = FileManager.default
    try manager.createDirectory(at: displaced, withIntermediateDirectories: true)
    let originalFiles = try manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
      .filter { $0.lastPathComponent != ".kwiftdb.lock" }
    for file in originalFiles {
      try manager.moveItem(at: file, to: displaced.appending(path: file.lastPathComponent, directoryHint: .notDirectory))
    }
    let checkpointFiles = try manager.contentsOfDirectory(at: checkpoint, includingPropertiesForKeys: nil)
    let partialLog = try #require(checkpointFiles.first { $0.pathExtension == "log" })
    try manager.copyItem(at: partialLog, to: directory.appending(path: partialLog.lastPathComponent, directoryHint: .notDirectory))
    try Data(checkpoint.path.utf8).write(to: directory.appending(path: "RESTORE-IN-PROGRESS"))

    try Store.restoreCheckpoint(checkpoint, into: directory, displacingInto: displaced)

    let restored = try Database(directory: directory)
    #expect(try await Self.value("state", in: restored) == "checkpointed")
    try await restored.close()
  }

  @Test("a directory whose restore did not finish refuses to open")
  func unfinishedRestoreRefusesOpen() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "checkpoint-\(UUID().uuidString)")
    defer {
      do { try FileManager.default.removeItem(at: root) } catch { Issue.record("could not remove \(root.path): \(error)") }
    }
    let directory = root.appending(path: "data")
    let database = try Database(directory: directory)
    try await Self.put("state", "kept", in: database)
    try await database.close()
    try Data("/nowhere".utf8).write(to: directory.appending(path: "RESTORE-IN-PROGRESS"))
    #expect(try Store.unfinishedRestore(in: directory)?.path == "/nowhere")
    #expect(throws: KwiftDBError.self) { _ = try Database(directory: directory) }
  }
}
