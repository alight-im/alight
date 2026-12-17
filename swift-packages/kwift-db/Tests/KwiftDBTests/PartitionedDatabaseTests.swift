@testable import KwiftDB
import Foundation
import Testing

/// A database of several partitions (KiraDB specification, 5.8): a commit of
/// one partition stays there; a commit of several is applied everywhere or
/// nowhere, across crashes, and no reader of several partitions sees part
/// of it.
@Suite("Partitioned database")
struct PartitionedDatabaseTests {
  struct Crash: Error {}

  /// Keys route by their first byte.
  static func open(_ directory: URL, partitions: Int = 2, faults: (@Sendable (PartitionCommitStep) throws -> Void)? = nil) throws -> PartitionedDatabase {
    try PartitionedDatabase(
      directory: directory, partitionCount: partitions, logs: .perPartition,
      routeKey: { key in key.first.map { Int($0) % partitions } },
      routeRange: { start, end in
        guard let first = start.first, end.first == first || end == [first + 1] else { return nil }
        return Int(first) % partitions
      },
      faults: faults)
  }

  static func scratch() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("kwiftdb-partitions-\(UUID().uuidString)")
  }

  static func pair(_ value: UInt8) -> [Int: WriteBatch] {
    var first = WriteBatch()
    first.put([value], for: [0, 1])
    var second = WriteBatch()
    second.put([value], for: [1, 1])
    return [0: first, 1: second]
  }

  @Test("a crash at every step of a multi-partition commit leaves it whole or absent")
  func crashAtEveryStep() async throws {
    let steps: [(PartitionCommitStep, applied: Bool)] = [
      (.intentsWritten(2), false), (.committed, true), (.applied(1), true), (.applied(2), true),
    ]
    for (step, applied) in steps {
      let directory = Self.scratch()
      defer { try? FileManager.default.removeItem(at: directory) }
      let crashing = try Self.open(directory, faults: { if $0 == step { throw Crash() } })
      await #expect(throws: Crash.self) { try await crashing.writeAtomic(Self.pair(7)) }
      try await crashing.close()

      let reopened = try Self.open(directory)
      let values = try await reopened.readKeys([[0, 1], [1, 1]])
      #expect(values == (applied ? [[7], [7]] : [nil, nil]), "crash at \(step)")
      // Nothing of the commit is left to recover, and the next commit lands.
      for partition in reopened.partitions {
        #expect(try await partition.scanKeys(from: PartitionedDatabase.intentPrefix, to: PartitionedDatabase.intentPrefix + [0xFF]).isEmpty)
      }
      try await reopened.writeAtomic(Self.pair(8))
      #expect(try await reopened.readKeys([[0, 1], [1, 1]]) == [[8], [8]])
      try await reopened.close()
    }
  }

  @Test("readers of several partitions never see half of a commit")
  func noPartialVisibility() async throws {
    let directory = Self.scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let database = try Self.open(directory)
    try await database.writeAtomic(Self.pair(0))
    try await withThrowingTaskGroup(of: Void.self) { group in
      group.addTask {
        for value in 1...150 { try await database.writeAtomic(Self.pair(UInt8(value))) }
      }
      for _ in 0..<4 {
        group.addTask {
          for _ in 0..<300 {
            let values = try await database.readKeys([[0, 1], [1, 1]])
            #expect(values[0] == values[1])
            var seen: [[UInt8]] = []
            try await database.scan(from: [0], to: [2]) { pair in
              seen.append(pair.value)
              return true
            }
            #expect(seen.count == 2 && seen[0] == seen[1])
          }
        }
      }
      try await group.waitForAll()
    }
    try await database.close()
  }

  @Test("a commit of one partition never touches the coordinator")
  func singlePartitionFastPath() async throws {
    let directory = Self.scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let database = try Self.open(directory, faults: { step in
      Issue.record("a single-partition commit reached \(step)")
    })
    var batch = WriteBatch()
    batch.put([1], for: [1, 9])
    batch.put([2], for: [1, 10])
    let commit = try await database.write(batch)
    #expect(commit.partitions == [1])
    #expect(try await database.readKey([1, 9]) == [1])
    // Commits to different partitions are separate writes too.
    var other = WriteBatch()
    other.put([3], for: [0, 9])
    #expect(try await database.write(other, partition: 0).partitions == [0])
    try await database.close()
  }

  @Test("a merged scan across partitions answers in key order")
  func mergedScansAreOrdered() async throws {
    let directory = Self.scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let database = try Self.open(directory, partitions: 4)
    var batch = WriteBatch()
    for first in 0..<8 as Range<UInt8> {
      for second in 0..<300 as Range<UInt16> { batch.put([first], for: [first, UInt8(second >> 8), UInt8(second & 0xFF)]) }
    }
    try await database.write(batch)
    let all = try await database.scanKeys(from: [0], to: [8])
    #expect(all.count == 8 * 300)
    #expect(zip(all, all.dropFirst()).allSatisfy { $0.key.lexicographicallyPrecedes($1.key) })
    let page = try await database.scanPrefix(from: [2, 0, 5], to: [8], count: 1_000)
    #expect(page.count == 1_000 && page.first?.key == [2, 0, 5])
    try await database.close()
  }
}

/// The shared-log variant for one machine: every commit is one synced record
/// of the shared log, and partitions apply it without syncing their own.
@Suite("Partitioned database, shared log")
struct SharedLogPartitionTests {
  struct Crash: Error {}

  static func open(_ directory: URL, faults: (@Sendable (PartitionCommitStep) throws -> Void)? = nil) throws -> PartitionedDatabase {
    try PartitionedDatabase(
      directory: directory, partitionCount: 2, logs: .shared,
      routeKey: { key in key.first.map { Int($0) % 2 } },
      routeRange: { start, end in
        guard let first = start.first, end.first == first || end == [first + 1] else { return nil }
        return Int(first) % 2
      },
      faults: faults)
  }

  @Test("a crash before or after the shared record leaves a commit absent or whole")
  func crashAroundTheRecord() async throws {
    for (step, applied) in [(PartitionCommitStep.intentsWritten(0), false), (.committed, true), (.applied(2), true)] {
      let directory = PartitionedDatabaseTests.scratch()
      defer { try? FileManager.default.removeItem(at: directory) }
      let crashing = try Self.open(directory, faults: { if $0 == step { throw Crash() } })
      #expect(crashing.logs == .shared)
      await #expect(throws: Crash.self) { try await crashing.writeAtomic(PartitionedDatabaseTests.pair(5)) }
      try await crashing.close()
      let reopened = try Self.open(directory)
      #expect(try await reopened.readKeys([[0, 1], [1, 1]]) == (applied ? [[5], [5]] : [nil, nil]), "crash at \(step)")
      try await reopened.writeAtomic(PartitionedDatabaseTests.pair(6))
      #expect(try await reopened.readKeys([[0, 1], [1, 1]]) == [[6], [6]])
      try await reopened.close()
    }
  }

  @Test("commits replay in order after reopening, and readers never see half of one")
  func replayAndVisibility() async throws {
    let directory = PartitionedDatabaseTests.scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let database = try Self.open(directory)
    try await withThrowingTaskGroup(of: Void.self) { group in
      group.addTask {
        for value in 1...120 { try await database.writeAtomic(PartitionedDatabaseTests.pair(UInt8(value))) }
      }
      group.addTask {
        for _ in 0..<300 {
          let values = try await database.readKeys([[0, 1], [1, 1]])
          #expect(values[0] == values[1])
        }
      }
      try await group.waitForAll()
    }
    var single = WriteBatch()
    single.put([9], for: [1, 2])
    #expect(try await database.write(single).partitions == [1])
    try await database.close()
    let reopened = try Self.open(directory)
    #expect(try await reopened.readKeys([[0, 1], [1, 1], [1, 2]]) == [[120], [120], [9]])
    try await reopened.close()
  }
}
