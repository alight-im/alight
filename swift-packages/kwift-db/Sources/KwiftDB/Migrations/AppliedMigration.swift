import Foundation

/// The ledger's record of one migration a database has had applied.
public struct AppliedMigration: Sendable, Equatable {
  /// The migration's permanent id.
  public var id: Int
  /// The migration's name when it was applied.
  public var name: String
  /// When the migration was applied, to the millisecond.
  public var applied: Date
  /// The migration's own summary of what it did.
  public var summary: String

  /// Creates a ledger record.
  public init(id: Int, name: String, applied: Date, summary: String) {
    self.id = id
    self.name = name
    self.applied = applied
    self.summary = summary
  }
}
