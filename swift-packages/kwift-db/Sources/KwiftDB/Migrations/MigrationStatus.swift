/// What ``DatabaseMigrator/status()`` found: the ledger and what is left to run.
public struct MigrationStatus: Sendable {
  /// Every migration the ledger records, by ascending id.
  public var applied: [AppliedMigration]
  /// The ids and names of migrations this build has that the database has
  /// not had applied, in the order they would run.
  public var pending: [(id: Int, name: String)]
}
