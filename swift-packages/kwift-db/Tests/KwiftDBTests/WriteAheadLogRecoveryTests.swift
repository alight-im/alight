import Foundation
@testable import KwiftDB
import Testing

@Suite("Write-ahead log recovery")
struct WriteAheadLogRecoveryTests {
  @Test func aPartialWALWriteDoesNotPoisonTheNextAppend() throws {
    try expectRetryDiscardsUnacknowledgedRecord(after: .partialWrite)
  }

  @Test func aFailedWALSyncDoesNotReplayTheUnacknowledgedRecord() throws {
    try expectRetryDiscardsUnacknowledgedRecord(after: .synchronize)
  }

  @Test func aFailedTailRepairLeavesTheWalBlockedUntilItCanBeRepaired() throws {
    try expectRetryDiscardsUnacknowledgedRecord(after: .partialWrite, failFirstRepair: true)
  }

  @Test func aFailedLogRotationDoesNotFailAnAlreadyCommittedBatch() async throws {
    let directory = try makeDirectory()
    defer { removeDirectory(directory) }
    let store = try Store(directory: directory)
    let nextLog = Store.logURL(directory, number: await store.manifest.nextFile)
    try FileManager.default.createDirectory(at: nextLog, withIntermediateDirectories: false)
    let originalKey = Array("committed".utf8)
    let originalValue = [UInt8](repeating: 1, count: Tuning.memoryTableBytes + 1)
    var original = WriteBatch()
    original.put(originalValue, for: originalKey)

    // The active WAL can accept the record, but creating its successor fails.
    try await store.write(original)
    #expect(try await store.get(originalKey) == originalValue)
    try FileManager.default.removeItem(at: nextLog)

    var subsequent = WriteBatch()
    let subsequentKey = Array("next write".utf8)
    subsequent.put([2], for: subsequentKey)
    try await store.write(subsequent)
    try await store.close()

    let reopened = try Store(directory: directory)
    #expect(try await reopened.get(originalKey) == originalValue)
    #expect(try await reopened.get(subsequentKey) == [2])
    try await reopened.close()
  }

  private func expectRetryDiscardsUnacknowledgedRecord(
    after failure: FaultyLogFile.Failure, failFirstRepair: Bool = false
  ) throws {
    let directory = try makeDirectory()
    defer { removeDirectory(directory) }
    let path = directory.appending(path: "active.log")
    let file = FaultyLogFile(backing: try StorageFile.createNew(at: path))
    let writer = LogWriter(file: file, end: 0)
    let prefix = SequencedBatch(sequence: DatabaseUInt(1), operations: [.put(key: [1], value: [1])])
    let unacknowledged = SequencedBatch(sequence: DatabaseUInt(2), operations: [.put(key: [2], value: [2])])
    let replacement = SequencedBatch(sequence: unacknowledged.sequence, operations: [.put(key: [3], value: [3])])
    try writer.append(prefix)
    file.failure = failure

    #expect(throws: KwiftDBError.self) {
      try writer.append(unacknowledged)
    }
    if failFirstRepair {
      let sizeBeforeRepair = try file.size()
      file.failure = .truncate
      #expect(throws: KwiftDBError.self) {
        try writer.append(replacement)
      }
      #expect(try file.size() == sizeBeforeRepair)
    }
    try writer.append(replacement)
    try writer.close()

    #expect(try LogReader.read(at: path).batches == [prefix, replacement])
  }

  private func makeDirectory() throws -> URL {
    let directory = FileManager.default.temporaryDirectory.appending(path: "wal-recovery-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    return directory
  }

  private func removeDirectory(_ directory: URL) {
    do {
      try FileManager.default.removeItem(at: directory)
    } catch {
      Issue.record("could not remove \(directory.path): \(error)")
    }
  }
}

/// Fails one operation against a real WAL in a temporary directory.
private final class FaultyLogFile: LogWritableFile {
  enum Failure: Equatable {
    case partialWrite
    case synchronize
    case truncate
  }

  let backing: StorageFile
  var failure: Failure?

  init(backing: StorageFile) { self.backing = backing }

  func append(_ data: Data) throws -> UInt64 {
    if failure == .partialWrite {
      failure = nil
      _ = try backing.append(Data(data.prefix(LogRecord.headerBytes)))
      throw KwiftDBError.io("no space left while appending the test record")
    }
    return try backing.append(data)
  }

  func synchronize() throws {
    if failure == .synchronize {
      failure = nil
      throw KwiftDBError.io("no space left while synchronizing the test record")
    }
    try backing.synchronize()
  }

  func truncate(to offset: UInt64) throws {
    if failure == .truncate {
      failure = nil
      throw KwiftDBError.io("no space left while repairing the test log")
    }
    try backing.truncate(to: offset)
  }

  func size() throws -> UInt64 { try backing.size() }

  func close() throws { try backing.close() }
}
