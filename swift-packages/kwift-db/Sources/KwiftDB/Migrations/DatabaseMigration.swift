/// One numbered change to a database's stored data, which ``DatabaseMigrator``
/// applies exactly once, in order, before the database is used.
///
/// A migration runs against the raw database with nothing else open on it,
/// after a checkpoint. It throws when it cannot finish cleanly, including when
/// it meets data it cannot decide about: the migrator then puts the checkpoint
/// back, so a migration never has to undo its own partial work.
///
/// Ids are permanent. A migration keeps its id forever, ids are never reused,
/// and a new migration always takes an id above every existing one.
public protocol DatabaseMigration: Sendable {
  /// The migration's permanent number: positive, unique, and higher than every
  /// migration written before it.
  var id: Int { get }

  /// A short kebab-case name saying what the migration changes, recorded in
  /// the ledger beside its id.
  var name: String { get }

  /// Changes the database. Returns a one-line summary of what it did, which
  /// the ledger keeps.
  ///
  /// - Parameters:
  ///   - database: The database, open and otherwise unused.
  ///   - log: Takes progress lines for the operator.
  /// - Throws: Any error, which rolls the whole run back to its checkpoint.
  func apply(to database: Database, log: @Sendable (String) -> Void) async throws -> String

  /// Checks that the database is in the state ``apply(to:log:)`` promises,
  /// independently of it. Runs after `apply`, before the ledger records the
  /// migration; throwing rolls the run back.
  func verify(_ database: Database) async throws
}

extension DatabaseMigration {
  /// Migrations without a separate postcondition rely on `apply` throwing.
  public func verify(_ database: Database) async throws {}
}
