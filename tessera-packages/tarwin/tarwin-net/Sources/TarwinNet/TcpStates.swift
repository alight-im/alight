import TarwinNetIPv6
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

/// Ordered connection state transitions in owner-supplied fixed words
/// (decision NET-147). Endpoint completions consume these in emission order,
/// so the log is a ring rather than a keyed table: append and pop are constant
/// however many unrelated connections are active, and capacity is an exact
/// function of connection-table geometry. The TCP machine has thirteen states
/// and never re-enters one on a live connection, so twelve transitions per
/// connection cover every backlog that can exist before composition drains.
///
/// Storage layout, in 64-bit words:
///   0 live count, 1 transition capacity, 2 head slot, 3 tail slot,
///   then one three-word record per slot: connection id, source state and
///   destination state. Copies of this value name the same storage.
public struct TcpTransitionLog {
  private let words: UnsafeMutableBufferPointer<UInt64>

  private static let header = 4
  private static let recordWords = 3
  /// One connection can move through each of the thirteen states at most
  /// once, hence at most twelve moves. Removal can retire the snapshot but
  /// never creates another state, so no later event can exceed this bound.
  public static let transitionsPerConnection = 12

  /// The largest connection count one log can be sized for without storage
  /// arithmetic overflowing. Memory this large is not useful in practice;
  /// the limit exists so invalid geometry fails before multiplication.
  public static var connectionCapacityLimit: Int {
    (Int.max - header) / (recordWords * transitionsPerConnection)
  }

  private static var entryCapacityLimit: Int {
    connectionCapacityLimit * transitionsPerConnection
  }

  /// Words of storage a transition log for `connections` simultaneous
  /// connections needs; nil for zero or arithmetic-out-of-range geometry.
  public static func storageWords(connections: Int) -> Int? {
    guard connections >= 1, connections <= connectionCapacityLimit else { return nil }
    let entries = connections * transitionsPerConnection
    return header + entries * recordWords
  }

  /// Format `storage` as an empty transition log. Nil when the storage is
  /// shorter than `storageWords(connections:)`.
  public init?(formatting storage: UnsafeMutableBufferPointer<UInt64>, connections: Int) {
    guard let needed = Self.storageWords(connections: connections), storage.count >= needed
    else { return nil }
    words = storage
    // Invariant: `needed <= storage.count`, so every word written is inside
    // the owner's storage.
    for i in 0..<needed { words[i] = 0 }
    words[1] = UInt64(connections * Self.transitionsPerConnection)
  }

  /// Use `storage` a transition log was formatted in. Nil when its header
  /// does not describe a ring whose records fit the storage.
  public init?(attaching storage: UnsafeMutableBufferPointer<UInt64>) {
    guard storage.count >= Self.header, storage[1] <= UInt64(Self.entryCapacityLimit)
    else { return nil }
    let capacity = Int(storage[1])
    guard capacity > 0, capacity % Self.transitionsPerConnection == 0,
      storage[0] <= UInt64(capacity), storage[2] < UInt64(capacity),
      storage[3] < UInt64(capacity)
    else { return nil }
    let entries = capacity / Self.transitionsPerConnection
    guard let needed = Self.storageWords(connections: entries), storage.count >= needed
    else { return nil }
    words = storage
  }

  public var count: Int { Int(words[0]) }
  public var capacity: Int { Int(words[1]) }
  public var isEmpty: Bool { words[0] == 0 }

  // Invariant for every accessor below: head/tail are below capacity, and
  // both initializers proved the storage holds capacity three-word records
  // after the header.
  private func record(_ slot: Int) -> Int { Self.header + slot * Self.recordWords }

  /// Append one transition. False, changing nothing, when the fixed backlog
  /// is full; with correct connection accounting that means the state machine
  /// re-entered a state or composition failed to size the log for its table.
  @discardableResult
  public func append(id: UInt64, from: TcpState, to: TcpState) -> Bool {
    guard count < capacity else { return false }
    let tail = Int(words[3])
    let r = record(tail)
    words[r] = id
    words[r + 1] = from.word
    words[r + 2] = to.word
    words[3] = UInt64((tail + 1) % capacity)
    words[0] += 1
    return true
  }

  /// Remove and return the oldest transition. A corrupt state word reads as
  /// an empty log rather than inventing a state; owner memory is otherwise
  /// private and cannot become corrupt under the type's own operations.
  public func popFirst() -> (id: UInt64, from: TcpState, to: TcpState)? {
    guard count > 0 else { return nil }
    let head = Int(words[2])
    let r = record(head)
    guard let from = TcpState(word: words[r + 1]), let to = TcpState(word: words[r + 2])
    else { return nil }
    let id = words[r]
    words[r] = 0
    words[r + 1] = 0
    words[r + 2] = 0
    words[2] = UInt64((head + 1) % capacity)
    words[0] -= 1
    return (id, from, to)
  }

  /// Discard every pending transition without rewriting the records. The
  /// next append overwrites each slot before it can be read.
  public func removeAll() {
    words[0] = 0
    words[2] = 0
    words[3] = 0
  }
}
