import TarwinNetIPv6
/// Endpoint-independent closing streams in owner-supplied fixed words
/// (decision NET-149). A stream whose endpoint object closed still drains or
/// aborts by its Linger deadline, so the worker tracks it by connection with
/// the deadline it must not outlive and the application it is attributed to
/// for §21.3 rule 2 denial: revoking an application silences its orphaned
/// streams exactly as its live endpoints. The session word records the
/// multipath shape the stream belonged to when orphaned; zero is ordinary
/// TCP, as pump session ordinals start at one.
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
    WordMap.storageWords(capacity: capacity, valueWords: 3)
  }

  /// Format `storage` as an empty table. Nil when the storage is shorter
  /// than `storageWords(capacity:)`.
  public init?(formatting storage: UnsafeMutableBufferPointer<UInt64>, capacity: Int) {
    guard let map = WordMap(formatting: storage, capacity: capacity, valueWords: 3)
    else { return nil }
    self.map = map
  }

  /// Use `storage` a table was formatted in. Nil when it is not a three-value
  /// word map that fits the storage.
  public init?(attaching storage: UnsafeMutableBufferPointer<UInt64>) {
    guard let map = WordMap(attaching: storage), map.valueWords == 3 else { return nil }
    self.map = map
  }

  public var count: Int { map.count }
  public var capacity: Int { map.capacity }
  public var isEmpty: Bool { map.count == 0 }
  public func contains(_ connection: UInt64) -> Bool { map.contains(connection) }

  /// Track `connection` closing with `deadline`, `application` and the
  /// session it belonged to when orphaned (zero for ordinary TCP). An
  /// existing record is replaced; false, changing nothing, means the
  /// connection is new and the table is full.
  @discardableResult
  public func track(connection: UInt64, deadline: UInt64, application: UInt64, session: UInt64 = 0) -> Bool {
    guard let position = map.insert(connection) else { return false }
    map[position, 0] = deadline
    map[position, 1] = application
    map[position, 2] = session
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

  /// The session shape recorded when the connection was orphaned; nil when
  /// absent and zero when it was ordinary TCP.
  public func session(of connection: UInt64) -> UInt64? {
    guard let position = map.position(of: connection) else { return nil }
    return map[position, 2]
  }

  /// Stop tracking one stream. False when it was absent.
  @discardableResult
  public func forget(_ connection: UInt64) -> Bool { map.remove(connection) }

  /// Visit every tracked connection exactly once with its deadline,
  /// application and orphaned-session word. Positions are probe-table slots,
  /// not insertion order; the closure runs synchronously and must not mutate
  /// the table it is visiting.
  public func forEach(_ body: (UInt64, UInt64, UInt64, UInt64) -> Void) {
    map.forEachPosition { position in
      body(map.key(at: position), map[position, 0], map[position, 1], map[position, 2])
    }
  }

  /// Move every record into `other`, which must be empty and hold at least
  /// `count`; false, changing nothing, otherwise. This table is empty
  /// afterwards.
  public func move(into other: ClosingStreamTable) -> Bool {
    map.move(into: other.map)
  }
}

/// Fixed first-in-first-out snapshot of closing-stream records for one
/// service pass (decision NET-175). Servicing can forget or rewrite the
/// record being handled, while the table visitor contract forbids mutation
/// during its walk. Copying whole records preserves the pass-start deadline,
/// attribution and orphaned-session shape exactly; copying only ids would
/// let reentrant service of one record change what a later record means.
///
/// Capacity is exactly the closing table's connection geometry. Copies of
/// this value name the same storage and all use is serialized by the worker
/// owning it. Storage layout is capacity, live count and head slot, then
/// connection, deadline, application and session words for each circular
/// slot.
public struct ClosingStreamSnapshot {
  private let words: UnsafeMutableBufferPointer<UInt64>

  private static let header = 3
  private static let recordWords = 4

  /// Words needed for `capacity` records, nil when the geometry cannot be
  /// represented in addressable memory.
  public static func storageWords(capacity: Int) -> Int? {
    guard capacity > 0, capacity <= (Int.max - header) / recordWords else { return nil }
    return header + capacity * recordWords
  }

  /// Format empty snapshot storage. Nil when the storage cannot hold the
  /// measured image.
  public init?(formatting words: UnsafeMutableBufferPointer<UInt64>, capacity: Int) {
    guard let needed = Self.storageWords(capacity: capacity), words.count >= needed
    else { return nil }
    self.words = words
    words[0] = UInt64(capacity)
    words[1] = 0
    words[2] = 0
  }

  /// Attach storage previously formatted as this snapshot. Nil when its
  /// header is impossible for the storage length.
  public init?(attaching words: UnsafeMutableBufferPointer<UInt64>) {
    guard words.count >= Self.header, words[0] >= 1, words[0] <= UInt64(Int.max)
    else { return nil }
    let capacity = Int(words[0])
    guard let needed = Self.storageWords(capacity: capacity), words.count >= needed,
      words[1] <= words[0], words[2] < words[0]
    else { return nil }
    self.words = words
  }

  public var capacity: Int { Int(words[0]) }
  public var count: Int { Int(words[1]) }
  public var isEmpty: Bool { count == 0 }
  private var head: Int { Int(words[2]) }

  private func slot(_ index: Int) -> Int { Self.header + index * Self.recordWords }

  /// Circular position `count` live records after head, without relying on
  /// their sum fitting Int when a composition asks for extreme geometry.
  private func appendPosition() -> Int {
    let tail = capacity - head
    return count < tail ? head + count : count - tail
  }

  /// Append one record after the live records, or false when every fixed
  /// slot is occupied.
  @discardableResult
  public func append(connection: UInt64, deadline: UInt64, application: UInt64, session: UInt64) -> Bool {
    guard count < capacity else { return false }
    let at = slot(appendPosition())
    words[at] = connection
    words[at + 1] = deadline
    words[at + 2] = application
    words[at + 3] = session
    words[1] += 1
    return true
  }

  /// Remove and return the oldest live record, nil when empty.
  public func popFirst() -> (connection: UInt64, deadline: UInt64, application: UInt64, session: UInt64)? {
    guard count != 0 else { return nil }
    let at = slot(head)
    let record = (
      connection: words[at], deadline: words[at + 1], application: words[at + 2],
      session: words[at + 3])
    words[2] = UInt64((head + 1) % capacity)
    words[1] -= 1
    return record
  }

  /// Forget every live record. Records are scalar words, so owner memory
  /// release needs no destruction walk.
  public func removeAll() {
    words[1] = 0
    words[2] = 0
  }
}
