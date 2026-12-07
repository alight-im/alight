import Foundation
import KwiftDB
import Testing

/// The migrator applies pending migrations once, in id order, and leaves the
/// database either fully migrated or exactly as it was.
@Suite("Database migrator")
struct DatabaseMigratorTests {
  /// A migration whose work is a closure, recording that it ran.
  struct ClosureMigration: DatabaseMigration {
    let id: Int
    let name: String
    let runs: RunCounter
    let body: @Sendable (Database) async throws -> Void

    func apply(to database: Database, log: @Sendable (String) -> Void) async throws -> String {
      await runs.record(id)
      try await body(database)
      return "migration \(id) ran"
    }
  }

  actor RunCounter {
    private(set) var order: [Int] = []
    func record(_ id: Int) { order.append(id) }
  }

  struct PlannedFailure: Error {}

  /// A temporary database directory with its checkpoints beside it.
  struct Fixture {
    let root = FileManager.default.temporaryDirectory.appending(path: "migrator-\(UUID().uuidString)")
    var directory: URL { root.appending(path: "data") }
    var checkpoints: URL { root.appending(path: "data/migration-checkpoints") }

    func migrator(_ migrations: [any DatabaseMigration]) throws -> DatabaseMigrator {
      try DatabaseMigrator(directory: directory, checkpoints: checkpoints, migrations: migrations)
    }

    func remove() {
      do { try FileManager.default.removeItem(at: root) } catch { Issue.record("could not remove \(root.path): \(error)") }
    }
  }

  static func put(_ key: String, _ value: String, in database: Database) async throws {
    var batch = WriteBatch()
    batch.put(Array(value.utf8), for: Array(key.utf8))
    try await database.writeBatch(batch)
  }

  static func value(_ key: String, in database: Database) async throws -> String? {
    try await database.readKey(Array(key.utf8)).map { String(decoding: $0, as: UTF8.self) }
  }

  /// Writes enough rounds that the store flushes sorted tables, so restores
  /// are exercised on tables and logs alike.
  static func seed(_ database: Database) async throws {
    for round in 0..<40 {
      var batch = WriteBatch()
      for index in 0..<200 {
        batch.put(Array("seed-\(round)-\(String(repeating: "x", count: 1000))".utf8), for: Array("seed-\(index)".utf8))
      }
      try await database.writeBatch(batch)
    }
    try await put("kept", "before", in: database)
  }

  /// Whether the directory holds a flushed sorted table.
  static func hasTable(_ directory: URL) throws -> Bool {
    try FileManager.default.contentsOfDirectory(atPath: directory.path).contains { $0.hasSuffix(".table") }
  }

  static func migration(_ id: Int, _ runs: RunCounter, _ body: @escaping @Sendable (Database) async throws -> Void = { _ in }) -> ClosureMigration {
    ClosureMigration(id: id, name: "test-\(id)", runs: runs, body: body)
  }

  @Test("pending migrations run once, in id order, and the ledger records them")
  func appliesPendingOnce() async throws {
    let fixture = Fixture()
    defer { fixture.remove() }
    let runs = RunCounter()
    let migrations = [
      Self.migration(1, runs) { try await Self.put("one", "1", in: $0) },
      Self.migration(5, runs) { try await Self.put("five", "5", in: $0) },
    ]
    let first = try await fixture.migrator(migrations).open { _ in }
    #expect(try await Self.value("five", in: first) == "5")
    try await first.close()
    let second = try await fixture.migrator(migrations).open { _ in }
    try await second.close()
    #expect(await runs.order == [1, 5])
    let status = try await fixture.migrator(migrations).status()
    #expect(status.applied.map(\.id) == [1, 5])
    #expect(status.applied.map(\.summary) == ["migration 1 ran", "migration 5 ran"])
    #expect(status.pending.isEmpty)
  }

  @Test("a failing migration restores the database exactly as it was")
  func failureRestores() async throws {
    let fixture = Fixture()
    defer { fixture.remove() }
    let seeded = try Database(directory: fixture.directory)
    try await Self.seed(seeded)
    try await seeded.close()
    #expect(try Self.hasTable(fixture.directory))

    let runs = RunCounter()
    let migrations = [
      Self.migration(1, runs) { try await Self.put("kept", "changed", in: $0) },
      Self.migration(2, runs) { database in
        try await Self.put("partial", "written", in: database)
        throw PlannedFailure()
      },
    ]
    await #expect {
      _ = try await fixture.migrator(migrations).open { _ in }
    } throws: { error in
      guard case MigrationError.failed(let id, _, _, _) = error else { return false }
      return id == 2
    }

    let restored = try Database(directory: fixture.directory)
    #expect(try await Self.value("kept", in: restored) == "before")
    #expect(try await Self.value("partial", in: restored) == nil)
    #expect(try await Self.value("seed-7", in: restored) != nil)
    try await restored.verify()
    try await restored.close()
    #expect(try await fixture.migrator(migrations).status().applied.isEmpty)
  }

  @Test("a run interrupted after its checkpoint is rolled back on the next open")
  func interruptedRunRollsBack() async throws {
    let fixture = Fixture()
    defer { fixture.remove() }
    let database = try Database(directory: fixture.directory)
    try await Self.seed(database)
    // What a run does before migrating: a checkpoint, then the marker.
    let checkpoint = fixture.checkpoints.appending(path: "000000000000001-before-1")
    try FileManager.default.createDirectory(at: fixture.checkpoints, withIntermediateDirectories: true)
    try await database.checkpoint(into: checkpoint)
    try Data(checkpoint.lastPathComponent.utf8).write(to: fixture.checkpoints.appending(path: "RUN-IN-PROGRESS"))
    // The migration's half-done work, then the crash.
    try await Self.put("kept", "half-migrated", in: database)
    try await database.close()

    let reopened = try await fixture.migrator([]).open { _ in }
    #expect(try await Self.value("kept", in: reopened) == "before")
    try await reopened.close()
    #expect(!FileManager.default.fileExists(atPath: fixture.checkpoints.appending(path: "RUN-IN-PROGRESS").path))
  }

  @Test("an abandoned interrupted run keeps the writes made after it, and the next open migrates afresh")
  func abandonedRunKeepsLaterWrites() async throws {
    let fixture = Fixture()
    defer { fixture.remove() }
    let database = try Database(directory: fixture.directory)
    try await Self.seed(database)
    let checkpoint = fixture.checkpoints.appending(path: "000000000000001-before-1")
    try FileManager.default.createDirectory(at: fixture.checkpoints, withIntermediateDirectories: true)
    try await database.checkpoint(into: checkpoint)
    try Data(checkpoint.lastPathComponent.utf8).write(to: fixture.checkpoints.appending(path: "RUN-IN-PROGRESS"))
    // The run stopped before writing; the server went on writing.
    try await Self.put("kept", "written later", in: database)
    try await database.close()

    let runs = RunCounter()
    let migrator = try fixture.migrator([Self.migration(1, runs)])
    #expect(try migrator.abandonInterruptedRun { _ in }?.lastPathComponent == checkpoint.lastPathComponent)
    #expect(try migrator.abandonInterruptedRun { _ in } == nil)
    let reopened = try await migrator.open { _ in }
    #expect(try await Self.value("kept", in: reopened) == "written later")
    try await reopened.close()
    #expect(await runs.order == [1])
  }

  @Test("a database migrated by a newer build is refused")
  func unknownAppliedRefused() async throws {
    let fixture = Fixture()
    defer { fixture.remove() }
    let runs = RunCounter()
    try await fixture.migrator([Self.migration(1, runs), Self.migration(2, runs)]).open { _ in }.close()
    await #expect {
      _ = try await fixture.migrator([Self.migration(1, runs)]).open { _ in }
    } throws: { error in
      guard case MigrationError.unknownApplied(let records) = error else { return false }
      return records.map(\.id) == [2]
    }
  }

  @Test("a migration added below an applied one is refused")
  func pendingBelowAppliedRefused() async throws {
    let fixture = Fixture()
    defer { fixture.remove() }
    let runs = RunCounter()
    try await fixture.migrator([Self.migration(2, runs)]).open { _ in }.close()
    await #expect {
      _ = try await fixture.migrator([Self.migration(1, runs), Self.migration(2, runs)]).open { _ in }
    } throws: { error in
      guard case MigrationError.pendingBeforeApplied(let pending, let highest) = error else { return false }
      return pending == [1] && highest == 2
    }
  }

  @Test("ids out of order are refused before anything opens")
  func unorderedIdsRefused() throws {
    let fixture = Fixture()
    let runs = RunCounter()
    #expect(throws: MigrationError.self) {
      _ = try fixture.migrator([Self.migration(2, runs), Self.migration(1, runs)])
    }
  }

  @Test("a rehearsal runs the migrations on a copy and leaves the database untouched")
  func rehearsalLeavesDatabase() async throws {
    let fixture = Fixture()
    defer { fixture.remove() }
    let seeded = try Database(directory: fixture.directory)
    try await Self.seed(seeded)
    try await seeded.close()
    let runs = RunCounter()
    let migrations = [Self.migration(1, runs) { try await Self.put("kept", "migrated", in: $0) }]

    let rehearsed = try await fixture.migrator(migrations).rehearse { _ in }
    #expect(rehearsed.map(\.id) == [1])
    let status = try await fixture.migrator(migrations).status()
    #expect(status.applied.isEmpty)
    #expect(status.pending.map(\.id) == [1])
    let database = try Database(directory: fixture.directory)
    #expect(try await Self.value("kept", in: database) == "before")
    try await database.close()
  }

  @Test("two restores displace the databases they replace into separate directories")
  func restoresUseSeparateDisplacedDirectories() async throws {
    let fixture = Fixture()
    defer { fixture.remove() }
    let migrator = try fixture.migrator([])
    let firstCheckpoint = fixture.checkpoints.appending(path: "first-checkpoint")
    let secondCheckpoint = fixture.checkpoints.appending(path: "second-checkpoint")

    let first = try Database(directory: fixture.directory)
    try await Self.put("state", "first", in: first)
    try await first.close()
    try migrator.checkpoint(into: firstCheckpoint)
    let second = try Database(directory: fixture.directory)
    try await Self.put("state", "second", in: second)
    try await second.close()
    try migrator.checkpoint(into: secondCheckpoint)

    try await migrator.restore(firstCheckpoint) { _ in }
    try await migrator.restore(secondCheckpoint) { _ in }

    let displaced = try FileManager.default.contentsOfDirectory(atPath: fixture.checkpoints.path)
      .filter { $0.contains("-displaced-") }
    #expect(displaced.count == 2)
    #expect(Set(displaced).count == 2)
  }

  @Test("undoing a newer build's migration lets the older build open the database as it was")
  func undoingAMigrationRollsBackToTheOlderBuild() async throws {
    let fixture = Fixture()
    defer { fixture.remove() }
    let runs = RunCounter()
    let older = [Self.migration(1, runs)]
    let newer = older + [Self.migration(2, runs) { try await Self.put("added-by-2", "yes", in: $0) }]

    let first = try await fixture.migrator(older).open { _ in }
    try await Self.put("written", "by the older build", in: first)
    try await first.close()
    let second = try await fixture.migrator(newer).open { _ in }
    try await Self.put("written", "by the newer build", in: second)
    try await second.close()
    await #expect(throws: MigrationError.self) { _ = try await fixture.migrator(older).open { _ in } }

    #expect(try await fixture.migrator(newer).restore(undoingFrom: 2) { _ in } != nil)

    let rolledBack = try await fixture.migrator(older).open { _ in }
    #expect(try await Self.value("written", in: rolledBack) == "by the older build")
    #expect(try await Self.value("added-by-2", in: rolledBack) == nil)
    try await rolledBack.close()
    // The newer build migrates the rolled-back database again.
    let again = try await fixture.migrator(newer).open { _ in }
    #expect(try await Self.value("added-by-2", in: again) == "yes")
    try await again.close()
    #expect(await runs.order == [1, 2, 2])
  }

  @Test("undoing a migration that is not applied changes nothing")
  func undoingAnUnappliedMigrationChangesNothing() async throws {
    let fixture = Fixture()
    defer { fixture.remove() }
    let runs = RunCounter()
    let database = try await fixture.migrator([Self.migration(1, runs)]).open { _ in }
    try await Self.put("kept", "yes", in: database)
    try await database.close()

    #expect(try await fixture.migrator([Self.migration(1, runs), Self.migration(2, runs)]).restore(undoingFrom: 2) { _ in } == nil)
    let reopened = try await fixture.migrator([Self.migration(1, runs)]).open { _ in }
    #expect(try await Self.value("kept", in: reopened) == "yes")
    try await reopened.close()
  }
}
