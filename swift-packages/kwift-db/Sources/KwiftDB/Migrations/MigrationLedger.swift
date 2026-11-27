import Foundation

/// The record of applied migrations, kept in the database's catalog keyspace.
///
/// Each applied migration is one key, `("c", "migration", <id>)`, where the id
/// is text of twelve zero-padded digits so the keys sort by id and do not
/// depend on how numbers are encoded in keys. The value is a document with
/// `id`, `name`, `applied` (milliseconds since 1970) and `summary`.
enum MigrationLedger {
  /// Every ledger key starts with this prefix.
  static func prefix() throws -> [UInt8] {
    try KeyEncoder.encodeTuple([.text("c"), .text("migration")])
  }

  /// The ledger key for migration `id`.
  static func key(_ id: Int) throws -> [UInt8] {
    let digits = String(id)
    let padded = String(repeating: "0", count: max(0, 12 - digits.count)) + digits
    return try KeyEncoder.encodeTuple([.text("c"), .text("migration"), .text(padded)])
  }

  /// Every applied migration, by ascending id.
  ///
  /// - Throws: `KwiftDBError.corruptStorage` for a ledger value that is not a
  ///   well-formed record.
  static func read(_ session: some DatabaseSession) async throws -> [AppliedMigration] {
    let prefix = try prefix()
    let end = try DocumentCollection.upperBound(after: prefix)
    var applied: [AppliedMigration] = []
    for entry in try await session.scanKeys(from: prefix, to: end) {
      applied.append(try record(from: entry.value))
    }
    return applied.sorted { $0.id < $1.id }
  }

  /// Records `migration` as applied now.
  static func record(_ migration: some DatabaseMigration, summary: String, in session: some DatabaseSession) async throws {
    let milliseconds = Int64((Date().timeIntervalSince1970 * 1000).rounded())
    let document = try Document([
      DocumentField("id", .number(Number(Int64(migration.id)))),
      DocumentField("name", .text(migration.name)),
      DocumentField("applied", .number(Number(milliseconds))),
      DocumentField("summary", .text(summary)),
    ])
    var batch = WriteBatch()
    batch.put(Array(try ValueCodec.encode(.document(document))), for: try key(migration.id))
    try await session.writeBatch(batch)
  }

  private static func record(from bytes: [UInt8]) throws -> AppliedMigration {
    guard case .document(let document) = try ValueCodec.decode(Data(bytes)),
          case .number(let id)? = document["id"] ?? nil, let idValue = Int(id.description),
          case .text(let name)? = document["name"] ?? nil,
          case .number(let applied)? = document["applied"] ?? nil, let appliedValue = Double(applied.description),
          case .text(let summary)? = document["summary"] ?? nil
    else {
      throw KwiftDBError.corruptStorage("a migration ledger record is malformed")
    }
    return AppliedMigration(
      id: idValue, name: name, applied: Date(timeIntervalSince1970: appliedValue / 1000), summary: summary)
  }
}
