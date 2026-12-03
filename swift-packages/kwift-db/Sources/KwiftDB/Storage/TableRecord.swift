/// The manifest entry for one immutable sorted table.
internal struct TableRecord: Sendable, Equatable {
  /// The leveled-compaction level that owns the table.
  var level: Int
  /// The never-reused file number that names the table.
  var number: DatabaseUInt
  /// The smallest key in the table, inclusive.
  var smallest: [UInt8]
  /// The largest key in the table, inclusive.
  var largest: [UInt8]

  /// Whether this table's inclusive key range contains `key`.
  func covers(_ key: [UInt8]) -> Bool {
    !KeyOrder.precedes(key, smallest) && !KeyOrder.precedes(largest, key)
  }

  /// Whether this table intersects an inclusive key range.
  func overlaps(_ lower: [UInt8], _ upper: [UInt8]) -> Bool {
    overlaps(lower, below: upper)
  }

  /// Whether this table can hold keys at or after `lower`, bounded by `upper`
  /// when one exists. A nil upper covers the unbounded byte keyspace.
  func overlaps(_ lower: [UInt8], below upper: [UInt8]?) -> Bool {
    if let upper, KeyOrder.precedes(upper, smallest) { return false }
    return !KeyOrder.precedes(largest, lower)
  }
}
