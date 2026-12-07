@testable import KwiftDB
import Foundation
import Testing

/// The replication log persists its newest position with the entries that
/// move it. Recovery therefore reads one metadata record instead of scanning
/// a retained log whose length grows without bound.
@Suite("Replication log positions")
struct ReplicationPositionTests {
  @Test func legacyPositionMigrationRecoversTipAndMembership() async throws {
    let directory = try Self.makeDirectory(named: "migration")
    defer { Self.remove(directory) }

    let original = [Member(id: "one", address: "one")]
    let changed = [Member(id: "one", address: "one"), Member(id: "two", address: "two")]
    let log = try ReplicationLog(directory: directory)
    try await log.append(Self.entry(index: 1, members: original))
    try await log.append(Self.entry(index: 2))
    try await log.append(Self.entry(index: 3, members: changed))
    try await log.close()

    // Remove the position record through the storage database, producing the
    // state of a log written before positions were durable.
    try await Self.removePosition(in: directory)

    let migrated = try ReplicationLog(directory: directory)
    let position = try await migrated.position()

    #expect(position.index == Number(3))
    #expect(position.membershipIndex == Number(3))
    #expect(position.members == changed)
    try await migrated.close()
  }

  @Test func firstAppendToLegacyLogMigratesBeforeMovingTip() async throws {
    let directory = try Self.makeDirectory(named: "legacy-append")
    defer { Self.remove(directory) }

    let original = [Member(id: "one", address: "one")]
    let log = try ReplicationLog(directory: directory)
    try await log.append(Self.entry(index: 1, members: original))
    try await log.append(Self.entry(index: 2))
    try await log.close()
    try await Self.removePosition(in: directory)

    let migrated = try ReplicationLog(directory: directory)
    try await migrated.append(Self.entry(index: 3))
    let position = try await migrated.position()

    #expect(position == ReplicationLogPosition(index: Number(3), term: Number(1), membershipIndex: Number(1), members: original))
    try await migrated.close()
  }

  @Test func legacySnapshotCompactionKeepsLiveTailPosition() async throws {
    let directory = try Self.makeDirectory(named: "legacy-compaction")
    defer { Self.remove(directory) }

    let original = [Member(id: "one", address: "one")]
    let log = try ReplicationLog(directory: directory)
    try await log.append(Self.entry(index: 1, members: original))
    try await log.append(Self.entry(index: 2))
    try await log.append(Self.entry(index: 3))
    try await log.close()
    try await Self.removePosition(in: directory)

    let migrated = try ReplicationLog(directory: directory)
    try await migrated.store(snapshot: ReplicationSnapshot(index: Number(2), term: Number(1), members: original))
    let position = try await migrated.position()

    #expect(position == ReplicationLogPosition(index: Number(3), term: Number(1), membershipIndex: nil, members: nil))
    try await migrated.close()
  }

  @Test func truncationRollsPositionBackToPriorMembership() async throws {
    let directory = try Self.makeDirectory(named: "truncate")
    defer { Self.remove(directory) }

    let original = [Member(id: "one", address: "one")]
    let changed = [Member(id: "one", address: "one"), Member(id: "two", address: "two")]
    let log = try ReplicationLog(directory: directory)
    try await log.append(Self.entry(index: 1, members: original))
    try await log.append(Self.entry(index: 2))
    try await log.append(Self.entry(index: 3, members: changed))

    try await log.truncate(from: Number(3))
    let position = try await log.position()

    #expect(position.index == Number(2))
    #expect(position.membershipIndex == Number(1))
    #expect(position.members == original)
    try await log.close()
  }

  @Test func snapshotInstallationDiscardsDivergentRetainedSuffix() async throws {
    let directory = try Self.makeDirectory(named: "install")
    defer { Self.remove(directory) }

    let members = [Member(id: "one", address: "one")]
    let log = try ReplicationLog(directory: directory)
    try await log.store(snapshot: ReplicationSnapshot(index: Number(1), term: Number(1), members: members))
    try await log.append(Self.entry(index: 2))
    try await log.append(Self.entry(index: 3))

    try await log.install(snapshot: ReplicationSnapshot(index: Number(4), term: Number(2), members: members))

    #expect(try await log.entries(after: .zero).isEmpty)
    let position = try await log.position()
    #expect(position.index == Number(4))
    #expect(position.term == Number(2))
    try await log.close()
  }

  @Test("restart uses the durable position rather than scanning a long log")
  func restartUsesDurablePositionOverLongLog() async throws {
    // What a restart reads must not grow with the log: the same rows on a
    // 100-entry log as on one twelve times as long.
    let short = try await Self.rowsReadByRestart(logLength: 100)
    let long = try await Self.rowsReadByRestart(logLength: 1_199)
    #expect(long == short, "a restart read \(long) rows of a 1,199-entry log, \(short) of a 100-entry one")
  }

  /// Rows a follower's log reads while the node opens and starts over a
  /// retained log of `logLength` entries.
  private static func rowsReadByRestart(logLength: Int64) async throws -> Int {
    let root = FileManager.default.temporaryDirectory.appending(path: "restart-position-\(UUID().uuidString)")
    defer {
      do { try FileManager.default.removeItem(at: root) } catch { Issue.record("could not remove \(root.path): \(error)") }
    }

    let members = [Member(id: "candidate", address: "candidate"), Member(id: "follower", address: "follower")]
    let logDirectory = root.appending(path: "follower-log")
    let log = try ReplicationLog(directory: logDirectory)
    var entries: [ReplicationEntry] = []
    for index in Int64(1)...logLength {
      var writes = WriteBatch()
      let byte = UInt8(index % 251)
      writes.put(Array(repeating: byte, count: 2_048), for: [byte])
      entries.append(ReplicationEntry(index: Number(index), term: Number(index == logLength ? 2 : 1), batch: writes))
    }
    try await log.append(contentsOf: entries)
    try await log.close()

    let database = try Database(directory: root.appending(path: "follower-data"))
    let follower = try ReplicationNode(
      group: try Group(members: members, me: "follower"),
      database: database,
      replicationDirectory: logDirectory
    )
    try await follower.start(at: Date(timeIntervalSince1970: 8_000))
    let rows = follower.log.rowsRead.count
    #expect(await follower.status().last == Number(logLength))

    try await follower.close()
    try await database.close()
    return rows
  }

  private static func entry(index: Int64, members: [Member]? = nil) -> ReplicationEntry {
    var batch = WriteBatch()
    let byte = UInt8(index % 251)
    batch.put([byte], for: [byte])
    return ReplicationEntry(index: Number(index), term: Number(1), batch: batch, members: members)
  }

  private static func removePosition(in directory: URL) async throws {
    let positionKey = KeyEncoder.encodeTextTuple(["r", "position"])
    let storage = try Database(directory: directory)
    var removal = WriteBatch()
    removal.delete(positionKey)
    try await storage.writeBatch(removal)
    try await storage.close()
  }

  private static func makeDirectory(named name: String) throws -> URL {
    let directory = FileManager.default.temporaryDirectory.appending(path: "replication-position-\(name)-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
  }

  private static func remove(_ directory: URL) {
    do { try FileManager.default.removeItem(at: directory) }
    catch { Issue.record("could not remove \(directory.path): \(error)") }
  }
}
