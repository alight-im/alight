import Foundation

/// Applies a database's pending migrations, all or nothing.
///
/// ``open(log:)`` is how a server opens its database: it finishes or undoes
/// any run a crash interrupted, opens the database, and when migrations are
/// pending it
///
/// 1. reads every stored block (``Database/verify()``), so damage is found
///    before anything is changed,
/// 2. takes a checkpoint (``Database/checkpoint(into:)``) and writes the run
///    marker naming it,
/// 3. applies each pending migration in id order, checks it
///    (``DatabaseMigration/verify(_:)``), and records it in the ledger,
/// 4. reads every block again, removes the run marker and prunes old
///    checkpoints.
///
/// Any failure in steps 3 and 4 closes the database, restores the checkpoint
/// and throws, so the database is either fully migrated or exactly as it was.
/// A crash at any point leaves the run marker, and the next `open` restores
/// the checkpoint before doing anything else.
public struct DatabaseMigrator: Sendable {
  /// The database directory.
  public let directory: URL
  /// Where checkpoints and the run marker live. Keep it on the database's
  /// file system so checkpoints link tables instead of copying them.
  public let checkpoints: URL
  /// Every migration, by ascending id.
  public let migrations: [any DatabaseMigration]
  /// How many checkpoints (and displaced databases from restores) to keep.
  public let keptCheckpoints: Int

  /// The marker that exists while a run is between its checkpoint and its end.
  static let runMarkerName = "RUN-IN-PROGRESS"

  /// Creates a migrator after checking the migration list.
  ///
  /// - Throws: ``MigrationError/invalidMigrationList(_:)`` when an id is not
  ///   positive or the ids are not strictly ascending.
  public init(directory: URL, checkpoints: URL, migrations: [any DatabaseMigration], keptCheckpoints: Int = 3) throws {
    var previous = 0
    for migration in migrations {
      guard migration.id > previous else {
        throw MigrationError.invalidMigrationList(
          "migration \(migration.id) \(migration.name) must have an id above \(previous)")
      }
      guard !migration.name.isEmpty else {
        throw MigrationError.invalidMigrationList("migration \(migration.id) has no name")
      }
      previous = migration.id
    }
    guard keptCheckpoints >= 1 else {
      throw MigrationError.invalidMigrationList("at least one checkpoint must be kept")
    }
    self.directory = directory
    self.checkpoints = checkpoints
    self.migrations = migrations
    self.keptCheckpoints = keptCheckpoints
  }

  /// Opens the database with every migration applied.
  ///
  /// - Parameter log: Takes progress lines for the operator.
  /// - Returns: The open database, fully migrated.
  /// - Throws: ``MigrationError`` when the ledger and the migration list
  ///   disagree or a migration failed (the database is restored), and
  ///   `KwiftDBError` when the database cannot be read.
  public func open(log: @Sendable (String) -> Void) async throws -> Database {
    try recoverInterruptedRun(log: log)
    let database = try Database(directory: directory)
    let pending: [any DatabaseMigration]
    do {
      pending = try await plan(database).pending
      guard !pending.isEmpty else { return database }
      log("migrations pending: \(pending.map { "\($0.id) \($0.name)" }.joined(separator: ", "))")
      log("reading every stored block before migrating")
      try await database.verify()
    } catch {
      try await close(database, after: error)
    }

    let checkpoint = try await takeCheckpoint(of: database, before: pending[0], log: log)
    do {
      for migration in pending { try await apply(migration, to: database, log: log) }
      log("reading every stored block after migrating")
      try await database.verify()
    } catch {
      let failing = await currentMigration(pending, database: database)
      log("migration run failed, restoring \(checkpoint.path): \(error)")
      try await rollBack(database, to: checkpoint, reason: "\(error)")
      // A server that keeps failing restarts again and again: prune here too,
      // or every attempt's checkpoint and displaced files stay on disk.
      try pruneCheckpoints(log: log)
      throw MigrationError.failed(id: failing.id, name: failing.name, reason: "\(error)", restoredFrom: checkpoint)
    }
    try removeRunMarker()
    try pruneCheckpoints(log: log)
    log("migrations applied: \(pending.map { "\($0.id) \($0.name)" }.joined(separator: ", "))")
    return database
  }

  /// The ledger and the pending migrations, read from a database no one has
  /// open. Changes nothing.
  public func status() async throws -> MigrationStatus {
    try refuseInterruptedRun()
    let database = try Database(directory: directory)
    do {
      let plan = try await plan(database)
      try await database.close()
      return MigrationStatus(applied: plan.applied, pending: plan.pending.map { ($0.id, $0.name) })
    } catch {
      try await close(database, after: error)
    }
  }

  /// Writes a checkpoint of the database, which no one may have open, into
  /// `destination`: tables are hard-linked where the file system allows, so
  /// it takes seconds and the database can be served again at once, while
  /// ``rehearse(log:)`` or a survey works on the copy.
  ///
  /// - Throws: ``MigrationError/interrupted(_:)`` while a restore or a
  ///   migration run is unfinished (the copy would not be the database the
  ///   server serves), and `KwiftDBError.io` when the directory is open
  ///   elsewhere or `destination` exists.
  public func checkpoint(into destination: URL) throws {
    try refuseInterruptedRun()
    try Store.checkpoint(closedDirectory: directory, into: destination)
  }

  /// Applies the pending migrations to a checkpoint copy of the database and
  /// throws away the copy: a full dress rehearsal that never changes the
  /// database itself.
  ///
  /// - Returns: What each pending migration would record.
  /// - Throws: Whatever the real run would throw.
  public func rehearse(log: @Sendable (String) -> Void) async throws -> [AppliedMigration] {
    try refuseInterruptedRun()
    let source = try Database(directory: directory)
    let copy = checkpoints.appending(path: "\(Self.timestamp())-rehearsal", directoryHint: .isDirectory)
    let pending: Set<Int>
    do {
      pending = Set(try await plan(source).pending.map(\.id))
      try createCheckpointsDirectory()
      try await source.checkpoint(into: copy)
      try await source.close()
    } catch {
      try await close(source, after: error)
    }
    do {
      let rehearsal = try DatabaseMigrator(
        directory: copy, checkpoints: copy.appending(path: "checkpoints", directoryHint: .isDirectory),
        migrations: migrations, keptCheckpoints: keptCheckpoints)
      let database = try await rehearsal.open(log: log)
      let applied: [AppliedMigration]
      do { applied = try await MigrationLedger.read(database) } catch { try await close(database, after: error) }
      try await database.close()
      try Self.removeItem(copy)
      return applied.filter { pending.contains($0.id) }
    } catch {
      do { try Self.removeItem(copy) } catch let removeError {
        log("could not remove the rehearsal copy \(copy.path): \(removeError)")
      }
      throw error
    }
  }

  // MARK: - Planning

  private struct Plan {
    var applied: [AppliedMigration]
    var pending: [any DatabaseMigration]
  }

  /// Compares the ledger with the migration list.
  private func plan(_ database: Database) async throws -> Plan {
    let applied = try await MigrationLedger.read(database)
    let known = Set(migrations.map(\.id))
    let unknown = applied.filter { !known.contains($0.id) }
    guard unknown.isEmpty else { throw MigrationError.unknownApplied(unknown) }
    let appliedIds = Set(applied.map(\.id))
    let pending = migrations.filter { !appliedIds.contains($0.id) }
    if let highest = applied.last?.id {
      let early = pending.filter { $0.id < highest }.map(\.id)
      guard early.isEmpty else { throw MigrationError.pendingBeforeApplied(pending: early, highestApplied: highest) }
    }
    return Plan(applied: applied, pending: pending)
  }

  // MARK: - Running

  private func apply(_ migration: any DatabaseMigration, to database: Database, log: @Sendable (String) -> Void) async throws {
    log("migration \(migration.id) \(migration.name): applying")
    let summary = try await migration.apply(to: database, log: log)
    try await migration.verify(database)
    try await MigrationLedger.record(migration, summary: summary, in: database)
    log("migration \(migration.id) \(migration.name): applied, \(summary)")
  }

  /// The first pending migration the ledger does not record yet: the one a
  /// failed run was on.
  private func currentMigration(_ pending: [any DatabaseMigration], database: Database) async -> (id: Int, name: String) {
    let recorded: Set<Int>
    do { recorded = Set(try await MigrationLedger.read(database).map(\.id)) } catch {
      return (pending[0].id, pending[0].name)
    }
    let current = pending.first { !recorded.contains($0.id) } ?? pending[pending.count - 1]
    return (current.id, current.name)
  }

  private func takeCheckpoint(of database: Database, before first: any DatabaseMigration, log: @Sendable (String) -> Void) async throws -> URL {
    let checkpoint = checkpoints.appending(path: "\(Self.timestamp())-before-\(first.id)", directoryHint: .isDirectory)
    do {
      try createCheckpointsDirectory()
      try await database.checkpoint(into: checkpoint)
      try writeRunMarker(naming: checkpoint)
    } catch {
      try await close(database, after: error)
    }
    log("checkpoint taken: \(checkpoint.path)")
    return checkpoint
  }

  /// Closes the database, puts `checkpoint` back, and clears the run marker.
  private func rollBack(_ database: Database, to checkpoint: URL, reason: String) async throws {
    do {
      try await database.close()
      try Store.restoreCheckpoint(checkpoint, into: directory, displacingInto: displacedDirectory())
      try removeRunMarker()
    } catch {
      throw MigrationError.restoreFailed(reason: reason, restoreError: "\(error)", checkpoint: checkpoint)
    }
  }

  /// Closes `database` after `error` and rethrows it, reporting a failed close
  /// alongside it.
  private func close(_ database: Database, after error: any Error) async throws -> Never {
    do { try await database.close() } catch let closeError {
      throw KwiftDBError.io("\(error); and closing the database failed: \(closeError)")
    }
    throw error
  }

  // MARK: - Interrupted runs

  /// Finishes an interrupted restore and undoes an interrupted run, in that
  /// order, before the database is opened.
  private func recoverInterruptedRun(log: @Sendable (String) -> Void) throws {
    if let checkpoint = try Store.unfinishedRestore(in: directory) {
      log("finishing the interrupted restore of \(checkpoint.path)")
      try Store.restoreCheckpoint(checkpoint, into: directory, displacingInto: displacedDirectory())
    }
    if let checkpoint = try runMarkerCheckpoint() {
      log("a migration run was interrupted; restoring \(checkpoint.path)")
      try Store.restoreCheckpoint(checkpoint, into: directory, displacingInto: displacedDirectory())
      try removeRunMarker()
    }
    try removePartialCheckpoints()
    try pruneCheckpoints(log: log)
  }

  /// Ends an interrupted run without restoring its checkpoint: the database
  /// stays exactly as it is now and the run marker goes away, so the next
  /// ``open(log:)`` starts a fresh run with a fresh checkpoint.
  ///
  /// This is for an operator who knows the interrupted run changed nothing,
  /// such as a run stopped while its first migration was still only reading,
  /// after which the server went on writing to the database. Restoring the
  /// checkpoint then would throw those writes away. The interrupted run's
  /// checkpoint is kept and pruned with the others.
  ///
  /// - Returns: The checkpoint the interrupted run took, or nil when no run
  ///   was interrupted.
  /// - Throws: ``MigrationError/interrupted(_:)`` while a restore is
  ///   unfinished, which only finishing it resolves.
  @discardableResult
  public func abandonInterruptedRun(log: @Sendable (String) -> Void) throws -> URL? {
    if let checkpoint = try Store.unfinishedRestore(in: directory) {
      throw MigrationError.interrupted("a restore of \(checkpoint.path) is unfinished; starting the server finishes it")
    }
    guard let checkpoint = try runMarkerCheckpoint() else { return nil }
    try removeRunMarker()
    log("abandoned the interrupted run; the database is kept as it is and \(checkpoint.path) is no longer restored")
    return checkpoint
  }

  /// Puts `checkpoint` back as the database, moving the current files aside
  /// into a displaced directory beside the checkpoints (pruned with them),
  /// so the restore itself can be undone. For a stopped server: the
  /// database's directory lock refuses while anyone has it open.
  ///
  /// - Throws: ``MigrationError/interrupted(_:)`` while a run or restore is
  ///   unfinished, and `KwiftDBError` when the database is open elsewhere or
  ///   `checkpoint` is not a complete database.
  public func restore(_ checkpoint: URL, log: @Sendable (String) -> Void) async throws {
    try refuseInterruptedRun()
    guard FileManager.default.fileExists(atPath: checkpoint.appending(path: "MANIFEST").path) else {
      throw KwiftDBError.io("\(checkpoint.path) holds no database (no MANIFEST)")
    }
    // Opening takes the directory lock, so a running server refuses this.
    let database = try Database(directory: directory)
    try await database.close()
    let displaced = displacedDirectory()
    try Store.restoreCheckpoint(checkpoint, into: directory, displacingInto: displaced)
    log("restored \(checkpoint.path); the database it replaced is in \(displaced.path)")
  }

  /// Undoes migration `id` and every later one: puts back the checkpoint
  /// the run that applied `id` took just before it started, so a build that
  /// knows only the migrations below `id` opens the database as it was at
  /// that moment. This is how a release is rolled back once a newer one has
  /// migrated its database. For a stopped server, like ``restore(_:log:)``.
  ///
  /// Everything written after that run started is undone with it, and so
  /// are the run's own migrations below `id`, which the earlier build applies
  /// again. The replaced database is kept in a displaced directory beside the
  /// checkpoints, so the undo itself can be undone.
  ///
  /// - Parameter id: The first migration to undo.
  /// - Returns: The checkpoint restored, or `nil` when the ledger does not
  ///   record migration `id` (there is nothing to undo).
  /// - Throws: ``MigrationError/interrupted(_:)`` while a run or restore is
  ///   unfinished, and `KwiftDBError` when the database is open elsewhere or
  ///   the checkpoint taken before that run is no longer kept.
  @discardableResult
  public func restore(undoingFrom id: Int, log: @Sendable (String) -> Void) async throws -> URL? {
    let applied = try await status().applied
    guard let undone = applied.first(where: { $0.id == id }) else {
      log("migration \(id) is not applied; nothing to undo")
      return nil
    }
    // The run that applied `id` took the newest checkpoint before `id` was
    // applied; any later run took (and keeps) a newer one, since pruning
    // removes the oldest first.
    let appliedAt = Int64((undone.applied.timeIntervalSince1970 * 1000).rounded())
    let names = FileManager.default.fileExists(atPath: checkpoints.path)
      ? try FileManager.default.contentsOfDirectory(atPath: checkpoints.path) : []
    let taken = names.compactMap { name -> (at: Int64, first: Int, url: URL)? in
      let parts = name.components(separatedBy: "-before-")
      guard parts.count == 2, let at = Int64(parts[0]), let first = Int(parts[1]) else { return nil }
      return (at, first, checkpoints.appending(path: name, directoryHint: .isDirectory))
    }
    guard let run = taken.filter({ $0.at <= appliedAt && $0.first <= id }).max(by: { $0.at < $1.at }),
          applied.allSatisfy({ $0.id >= run.first || Int64(($0.applied.timeIntervalSince1970 * 1000).rounded()) <= run.at })
    else {
      throw KwiftDBError.io("no kept checkpoint in \(checkpoints.path) was taken before migration \(id) \(undone.name) was applied")
    }
    try await restore(run.url, log: log)
    return run.url
  }

  /// Status and rehearsals never change the database, so they refuse to run
  /// while a run or restore is unfinished.
  private func refuseInterruptedRun() throws {
    if let checkpoint = try Store.unfinishedRestore(in: directory) {
      throw MigrationError.interrupted("a restore of \(checkpoint.path) is unfinished; starting the server finishes it")
    }
    if let checkpoint = try runMarkerCheckpoint() {
      throw MigrationError.interrupted("a migration run was interrupted; starting the server restores \(checkpoint.path)")
    }
  }

  private var runMarker: URL { checkpoints.appending(path: Self.runMarkerName, directoryHint: .notDirectory) }

  private func runMarkerCheckpoint() throws -> URL? {
    guard FileManager.default.fileExists(atPath: runMarker.path) else { return nil }
    let name: String
    do {
      name = try String(contentsOf: runMarker, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
    } catch {
      throw KwiftDBError.io("could not read the run marker \(runMarker.path): \(error)")
    }
    return checkpoints.appending(path: name, directoryHint: .isDirectory)
  }

  private func writeRunMarker(naming checkpoint: URL) throws {
    do { try DurableFile.store(Data(checkpoint.lastPathComponent.utf8), at: runMarker) }
    catch let error as KwiftDBError { throw error }
    catch { throw KwiftDBError.io("could not write the run marker \(runMarker.path): \(error)") }
  }

  private func removeRunMarker() throws {
    try DurableFile.remove(runMarker)
  }

  // MARK: - Checkpoint directory

  private func createCheckpointsDirectory() throws {
    try DurableFile.createDirectory(checkpoints)
  }

  private func displacedDirectory() -> URL {
    checkpoints.appending(
      path: "\(Self.timestamp())-displaced-\(UUID().uuidString.lowercased())",
      directoryHint: .isDirectory)
  }

  private func checkpointEntries() throws -> [URL] {
    guard FileManager.default.fileExists(atPath: checkpoints.path) else { return [] }
    do {
      return try FileManager.default.contentsOfDirectory(at: checkpoints, includingPropertiesForKeys: nil)
        .filter { $0.lastPathComponent != Self.runMarkerName }
    } catch {
      throw KwiftDBError.io("could not list \(checkpoints.path): \(error)")
    }
  }

  /// Removes checkpoints a crash left half-written.
  private func removePartialCheckpoints() throws {
    for entry in try checkpointEntries() where entry.lastPathComponent.hasSuffix(".partial") {
      try Self.removeItem(entry)
    }
  }

  /// Keeps the newest checkpoints and displaced databases, by name, which
  /// starts with the time they were made.
  private func pruneCheckpoints(log: @Sendable (String) -> Void) throws {
    let entries = try checkpointEntries().sorted { $0.lastPathComponent > $1.lastPathComponent }
    for entry in entries.dropFirst(keptCheckpoints) {
      log("removing old checkpoint \(entry.path)")
      try Self.removeItem(entry)
    }
  }

  /// Milliseconds since 1970, zero-padded so names sort by time.
  private static func timestamp() -> String {
    let milliseconds = String(Int64((Date().timeIntervalSince1970 * 1000).rounded()))
    return String(repeating: "0", count: max(0, 15 - milliseconds.count)) + milliseconds
  }

  private static func removeItem(_ url: URL) throws {
    do { try FileManager.default.removeItem(at: url) }
    catch { throw KwiftDBError.io("could not remove \(url.path): \(error)") }
  }
}
