import Foundation

/// Why ``DatabaseMigrator`` refused to run or stopped.
public enum MigrationError: Error, Sendable, CustomStringConvertible {
  /// The migration list breaks the id rules: ids must be positive and
  /// strictly ascending.
  case invalidMigrationList(String)
  /// The ledger names migrations this build does not have: a newer build
  /// migrated the database.
  case unknownApplied([AppliedMigration])
  /// Migrations this build has are pending below the highest applied id, so
  /// they would run out of order.
  case pendingBeforeApplied(pending: [Int], highestApplied: Int)
  /// A migration failed; the database was put back to the checkpoint taken
  /// before the run.
  case failed(id: Int, name: String, reason: String, restoredFrom: URL)
  /// The run failed and putting the checkpoint back failed too. The next open
  /// retries the restore.
  case restoreFailed(reason: String, restoreError: String, checkpoint: URL)
  /// Another task holds the migrator's markers in a state it cannot act on.
  case interrupted(String)

  public var description: String {
    switch self {
    case .invalidMigrationList(let reason):
      "the migration list is invalid: \(reason)"
    case .unknownApplied(let records):
      "the database has migrations this build does not know, so a newer build migrated it: "
        + records.map { "\($0.id) \($0.name)" }.joined(separator: ", ")
    case .pendingBeforeApplied(let pending, let highest):
      "migrations \(pending.map(String.init).joined(separator: ", ")) are pending below the highest applied migration \(highest); "
        + "a new migration must take an id above every existing one"
    case .failed(let id, let name, let reason, let checkpoint):
      "migration \(id) \(name) failed and the database was restored from \(checkpoint.path): \(reason)"
    case .restoreFailed(let reason, let restoreError, let checkpoint):
      "the migration run failed (\(reason)) and restoring \(checkpoint.path) failed too (\(restoreError)); "
        + "the next start retries the restore"
    case .interrupted(let reason):
      reason
    }
  }
}
