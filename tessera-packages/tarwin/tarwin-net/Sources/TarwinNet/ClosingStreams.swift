import TarwinNetIPv6
/// Endpoint-independent closing streams in owner-supplied fixed words
/// (decision NET-149). A stream whose endpoint object closed still drains or
/// aborts by its Linger deadline, so the worker tracks it by connection with
/// the deadline it must not outlive and the application it is attributed to
/// for §21.3 rule 2 denial: revoking an application silences its orphaned
/// streams exactly as its live endpoints.
///
/// The index is a `WordMap`, so tracking, forgetting or reading one stream
/// costs a keyed probe rather than a scan of unrelated orphans, and the
/// application reverse lookup the revocation path needs is a bounded scan of
/// fixed memory rather than a second growing index. Copies of this value
/// name the same storage.
public struct ClosingStreamTable {
  private let map: WordMap

  /// The largest capacity one table can be formatted with.
  public static var capacityLimit: Int { WordMap.capacityLimit }

  /// Words of storage a table of `capacity` closing streams needs; nil when
  /// capacity is outside `1...capacityLimit`.
  public static func storageWords(capacity: Int) -> Int? {
    WordMap.storageWords(capacity: capacity, valueWords: 2)
  }

  /// Format `storage` as an empty table. Nil when the storage is shorter
  /// than `storageWords(capacity:)`.
  public init?(formatting storage: UnsafeMutableBufferPointer<UInt64>, capacity: Int) {
    guard let map = WordMap(formatting: storage, capacity: capacity, valueWords: 2)
    else { return nil }
    self.map = map
  }

  /// Use `storage` a table was formatted in. Nil when it is not a two-value
  /// word map that fits the storage.
  public init?(attaching storage: UnsafeMutableBufferPointer<UInt64>) {
    guard let map = WordMap(attaching: storage), map.valueWords == 2 else { return nil }
    self.map = map
  }

  public var count: Int { map.count }
  public var capacity: Int { map.capacity }
  public var isEmpty: Bool { map.count == 0 }
  public func contains(_ connection: UInt64) -> Bool { map.contains(connection) }

  /// Track `connection` closing with `deadline` and `application`. An
  /// existing record is replaced; false, changing nothing, means the
  /// connection is new and the table is full.
  @discardableResult
  public func track(connection: UInt64, deadline: UInt64, application: UInt64) -> Bool {
    guard let position = map.insert(connection) else { return false }
    map[position, 0] = deadline
    map[position, 1] = application
    return true
  }

  /// Replace the deadline of a connection already tracked. False when it is
  /// absent; tracking one is the caller's decision, never implied here.
  @discardableResult
  public func setDeadline(_ connection: UInt64, to deadline: UInt64) -> Bool {
    guard let position = map.position(of: connection) else { return false }
    map[position, 0] = deadline
    return true
  }

  /// The Linger deadline of one tracked connection; nil when absent.
  public func deadline(of connection: UInt64) -> UInt64? {
    guard let position = map.position(of: connection) else { return nil }
    return map[position, 0]
  }

  /// The application one tracked connection is attributed to; nil when
  /// absent.
  public func application(of connection: UInt64) -> UInt64? {
    guard let position = map.position(of: connection) else { return nil }
    return map[position, 1]
  }

  /// Stop tracking one stream. False when it was absent.
  @discardableResult
  public func forget(_ connection: UInt64) -> Bool { map.remove(connection) }

  /// Visit every tracked connection exactly once with its deadline and
  /// application. Positions are probe-table slots, not insertion order; the
  /// closure runs synchronously and must not mutate the table it is
  /// visiting.
  public func forEach(_ body: (UInt64, UInt64, UInt64) -> Void) {
    map.forEachPosition { position in
      body(map.key(at: position), map[position, 0], map[position, 1])
    }
  }

  /// Move every record into `other`, which must be empty and hold at least
  /// `count`; false, changing nothing, otherwise. This table is empty
  /// afterwards.
  public func move(into other: ClosingStreamTable) -> Bool {
    map.move(into: other.map)
  }
}
