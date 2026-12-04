/// RFC 9293 connection state. The machine itself is `TcpConnection`; the
/// small value is what timers, endpoint notifications and transition events
/// compare and carry.
public enum TcpState: Equatable {
  case idle, synSent, synReceived, established, closeWait, finWait1, finWait2, closing, lastAck,
    timeWait,
    closed, reset, timedOut
}

extension TcpState {
  /// Stable storage spelling inside a `TcpStateTable`. This is not a wire
  /// number and never leaves the kernel image.
  fileprivate var word: UInt64 {
    switch self {
    case .idle: return 0
    case .synSent: return 1
    case .synReceived: return 2
    case .established: return 3
    case .closeWait: return 4
    case .finWait1: return 5
    case .finWait2: return 6
    case .closing: return 7
    case .lastAck: return 8
    case .timeWait: return 9
    case .closed: return 10
    case .reset: return 11
    case .timedOut: return 12
    }
  }

  fileprivate init?(word: UInt64) {
    switch word {
    case 0: self = .idle
    case 1: self = .synSent
    case 2: self = .synReceived
    case 3: self = .established
    case 4: self = .closeWait
    case 5: self = .finWait1
    case 6: self = .finWait2
    case 7: self = .closing
    case 8: self = .lastAck
    case 9: self = .timeWait
    case 10: self = .closed
    case 11: self = .reset
    case 12: self = .timedOut
    default: return nil
    }
  }
}

/// Last rendered transport state of each live connection, in owner-supplied
/// storage (decision NET-085). The index is a `WordMap`, so reading or
/// replacing one connection's state costs the same however many unrelated
/// connections the pump carries. Copies of this value name the same storage.
///
/// The table records snapshots, not transitions: `upsert` is exactly the
/// dictionary-store semantics the pump's snapshot index has, and removal is
/// explicit when the connection leaves the table.
public struct TcpStateTable {
  private let map: WordMap

  /// The largest capacity one table can be formatted with.
  public static var capacityLimit: Int { WordMap.capacityLimit }

  /// Words of storage a table of `capacity` connections needs; nil when
  /// capacity is outside `1...capacityLimit`.
  public static func storageWords(capacity: Int) -> Int? {
    WordMap.storageWords(capacity: capacity, valueWords: 1)
  }

  /// Format `storage` as an empty table. Nil when the storage is shorter
  /// than `storageWords(capacity:)`.
  public init?(formatting storage: UnsafeMutableBufferPointer<UInt64>, capacity: Int) {
    guard let map = WordMap(formatting: storage, capacity: capacity, valueWords: 1)
    else { return nil }
    self.map = map
  }

  /// Use `storage` a table was formatted in. Nil when it is not a one-value
  /// word map that fits the storage.
  public init?(attaching storage: UnsafeMutableBufferPointer<UInt64>) {
    guard let map = WordMap(attaching: storage), map.valueWords == 1 else { return nil }
    self.map = map
  }

  public var count: Int { map.count }
  public var capacity: Int { map.capacity }
  public func contains(_ key: UInt64) -> Bool { map.contains(key) }

  /// Store the latest snapshot of `key`. An existing state is replaced;
  /// false, changing nothing, means the key is new and the table is full.
  @discardableResult
  public func upsert(_ key: UInt64, _ state: TcpState) -> Bool {
    guard let position = map.insert(key) else { return false }
    map[position, 0] = state.word
    return true
  }

  /// The latest snapshot stored for `key`; nil when it is absent. A corrupt
  /// state word also reads as absent rather than inventing a state.
  public func state(of key: UInt64) -> TcpState? {
    guard let position = map.position(of: key) else { return nil }
    return TcpState(word: map[position, 0])
  }

  /// Remove one connection's snapshot. False when it was absent.
  @discardableResult
  public func remove(_ key: UInt64) -> Bool { map.remove(key) }

  /// Move every snapshot into `other`, which must be empty and hold at least
  /// `count`; false, changing nothing, otherwise. This table is empty
  /// afterwards.
  public func move(into other: TcpStateTable) -> Bool {
    map.move(into: other.map)
  }
}
