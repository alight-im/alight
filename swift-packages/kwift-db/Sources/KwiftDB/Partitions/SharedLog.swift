import Foundation

/// The shared write-ahead log of a partitioned database on one machine
/// (KiraDB specification, 5.8): every commit, of one partition or several,
/// is one record of this log, synced once, and then applied to its
/// partitions without syncing their own logs. A round of writes to every
/// partition costs one sync, and the record is the commit's atomic commit
/// point.
///
/// A record is a log batch whose sequence is the commit timestamp and whose
/// keys are each prefixed with their partition (two bytes, high byte first).
/// Each partition remembers the last timestamp applied to it under a
/// reserved key, written in the same batch as the writes, so recovery
/// replays exactly the records a partition is missing.
actor SharedLog {
  private let directory: URL
  private var writer: LogWriter
  private var number: Int
  private var bytes: UInt64 = 0
  /// Commits run one at a time, so the log's order is the timestamps' order
  /// and the order each partition applies them in; recovery relies on it.
  private var busy = false
  private var waiting: [CheckedContinuation<Void, Never>] = []
  /// Records past this many bytes since the last checkpoint make every
  /// partition sync its own log, after which the shared log starts afresh.
  static let checkpointBytes: UInt64 = 64 << 20

  /// The reserved key under which a partition keeps its last applied
  /// timestamp.
  static let appliedKey: [UInt8] = [0xFF, 0xFF, 0x61]

  private init(directory: URL, writer: LogWriter, number: Int) {
    self.directory = directory
    self.writer = writer
    self.number = number
  }

  static func logURL(_ directory: URL, _ number: Int) -> URL { directory.appendingPathComponent("\(number).log") }

  /// The log files under `directory`, oldest first.
  static func files(in directory: URL) -> [(number: Int, url: URL)] {
    let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
    return names.compactMap { name -> (Int, URL)? in
      guard name.hasSuffix(".log"), let number = Int(name.dropLast(4)) else { return nil }
      return (number, directory.appendingPathComponent(name))
    }.sorted { $0.0 < $1.0 }
  }

  /// Replays every record a partition is missing, makes every partition
  /// durable, and opens a fresh log. Answers the log and the highest
  /// timestamp seen.
  static func recover(directory: URL, partitions: [Database]) async throws -> (SharedLog, UInt64) {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try synchronizeDirectory(directory.deletingLastPathComponent())
    var applied: [UInt64] = []
    for partition in partitions {
      applied.append(try await partition.readKey(appliedKey).map(UInt64.init(bigEndianKeyBytes:)) ?? 0)
    }
    var highest = applied.max() ?? 0
    let existing = files(in: directory)
    for file in existing {
      for record in try LogReader.read(at: file.url).batches {
        let timestamp = UInt64(String(decoding: record.sequence.digits, as: UTF8.self)) ?? 0
        highest = max(highest, timestamp)
        for (index, batch) in split(record.operations, partitions: partitions.count) where timestamp > applied[index] {
          var apply = batch
          apply.put(timestamp.bigEndianKeyBytes, for: appliedKey)
          try await partitions[index].writeBatch(apply, synchronize: false)
          applied[index] = timestamp
        }
      }
    }
    for partition in partitions { try await partition.synchronize() }
    let next = (existing.last?.number ?? 0) + 1
    let writer = try LogWriter.create(at: logURL(directory, next))
    try writer.synchronize()
    try synchronizeDirectory(directory)
    for file in existing { try FileManager.default.removeItem(at: file.url) }
    return (SharedLog(directory: directory, writer: writer, number: next), highest)
  }

  /// A record's operations by partition, the prefixes removed.
  static func split(_ operations: [WriteOperation], partitions: Int) -> [(Int, WriteBatch)] {
    var byPartition: [Int: [WriteOperation]] = [:]
    for operation in operations {
      let key = operation.key
      guard key.count >= 2 else { continue }
      let index = Int(key[0]) << 8 | Int(key[1])
      guard index < partitions else { continue }
      let stripped = Array(key.dropFirst(2))
      switch operation {
      case .put(_, let value): byPartition[index, default: []].append(.put(key: stripped, value: value))
      case .delete: byPartition[index, default: []].append(.delete(key: stripped))
      }
    }
    return byPartition.sorted { $0.key < $1.key }.map { ($0.key, WriteBatch(distinct: $0.value)) }
  }

  /// Commits `batches` at `timestamp`: one synced record, then each
  /// partition's writes applied unsynced (under `gate` exclusively when they
  /// span partitions). Commits are applied in timestamp order.
  func commit(
    _ batches: [Int: WriteBatch], clock: TimestampClock, partitions: [Database], gate: VisibilityGate,
    faults: (@Sendable (PartitionCommitStep) throws -> Void)?
  ) async throws -> UInt64 {
    if busy {
      await withCheckedContinuation { waiting.append($0) }
    } else {
      busy = true
    }
    defer {
      if waiting.isEmpty { busy = false } else { waiting.removeFirst().resume() }
    }
    let timestamp = clock.next()
    var operations: [WriteOperation] = []
    for (index, batch) in batches.sorted(by: { $0.key < $1.key }) {
      let prefix = [UInt8(truncatingIfNeeded: index >> 8), UInt8(truncatingIfNeeded: index)]
      for operation in batch.operations {
        switch operation {
        case .put(let key, let value): operations.append(.put(key: prefix + key, value: value))
        case .delete(let key): operations.append(.delete(key: prefix + key))
        }
      }
    }
    let record = SequencedBatch(sequence: DatabaseUInt(timestamp), operations: operations)
    // Nothing of the commit is durable yet.
    try faults?(.intentsWritten(0))
    try writer.append(record)
    bytes += UInt64(operations.reduce(0) { total, operation in
      if case .put(let key, let value) = operation { return total + key.count + value.count + 8 }
      return total + operation.key.count + 8
    })
    try faults?(.committed)
    let participants = batches.keys.sorted()
    let apply = { @Sendable (index: Int) async throws in
      var batch = WriteBatch(distinct: batches[index]!.operations)
      batch.put(timestamp.bigEndianKeyBytes, for: SharedLog.appliedKey)
      try await partitions[index].writeBatch(batch, synchronize: false)
    }
    if participants.count == 1 {
      try await apply(participants[0])
      try faults?(.applied(1))
    } else {
      try await gate.exclusive {
        try await withThrowingTaskGroup(of: Void.self) { group in
          for index in participants { group.addTask { try await apply(index) } }
          try await group.waitForAll()
        }
        try faults?(.applied(participants.count))
      }
    }
    if bytes >= Self.checkpointBytes { try await checkpointHere(partitions: partitions) }
    return timestamp
  }

  /// Makes every partition durable on its own, then starts a new shared
  /// log and removes the old one: nothing in it is needed any more.
  func checkpoint(partitions: [Database]) async throws {
    if busy {
      await withCheckedContinuation { waiting.append($0) }
    } else {
      busy = true
    }
    defer {
      if waiting.isEmpty { busy = false } else { waiting.removeFirst().resume() }
    }
    try await checkpointHere(partitions: partitions)
  }

  private func checkpointHere(partitions: [Database]) async throws {
    for partition in partitions { try await partition.synchronize() }
    let next = number + 1
    let fresh = try LogWriter.create(at: Self.logURL(directory, next))
    try fresh.synchronize()
    try synchronizeDirectory(directory)
    let old = Self.logURL(directory, number)
    try writer.close()
    writer = fresh
    number = next
    bytes = 0
    try FileManager.default.removeItem(at: old)
  }

  func close() throws { try writer.close() }
}
