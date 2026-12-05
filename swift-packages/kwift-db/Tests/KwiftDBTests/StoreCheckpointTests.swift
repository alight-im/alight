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
    #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).contains { $0.hasSuffix(".table") })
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
