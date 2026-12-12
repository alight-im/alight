import TarwinNetIPv6
/// Fixed connection-local indexes of one network pump.
///
/// Allocation-free (decisions NET-036 and NET-141). A connection can carry
/// at most one session binding, one pending join session, one multipath
/// token attribution and one egress-retry membership, and can need at most
/// one undrained adoption notification. Every one of those facts is therefore
/// bounded by the connection table's capacity. This file keeps them in exact
/// owner-supplied words instead of dictionaries, sets and arrays whose growth
/// is invisible to the kernel composition owner.
///
/// The tables in `PumpConnectionTables` are independent views into one owner
/// image. Lookup of the keyed facts probes the exact connection key rather
/// than scanning unrelated connections. Retry membership is ordered by
/// connection id because the pump services retries in that deterministic
/// order; adoption notifications are FIFO because endpoint binding observes
/// adoption order.

private struct PumpScalarMap {
  let map: WordMap

  static func storageWords(capacity: Int, valueWords: Int) -> Int? {
    WordMap.storageWords(capacity: capacity, valueWords: valueWords)
  }

  init?(formatting storage: UnsafeMutableBufferPointer<UInt64>, capacity: Int, valueWords: Int) {
    guard let map = WordMap(formatting: storage, capacity: capacity, valueWords: valueWords)
    else { return nil }
    self.map = map
  }

  init?(attaching storage: UnsafeMutableBufferPointer<UInt64>, valueWords: Int) {
    guard let map = WordMap(attaching: storage), map.valueWords == valueWords else { return nil }
    self.map = map
  }

  var count: Int { map.count }
  var capacity: Int { map.capacity }

  func value(of key: UInt64, word: Int) -> UInt64? {
    guard let position = map.position(of: key) else { return nil }
    return map[position, word]
  }

  @discardableResult
  func set(_ first: UInt64, _ second: UInt64 = 0, for key: UInt64) -> Bool {
    guard let position = map.insert(key) else { return false }
    map[position, 0] = first
    if map.valueWords > 1 { map[position, 1] = second }
    return true
  }

  @discardableResult
  func remove(_ key: UInt64) -> Bool { map.remove(key) }

  func take(_ key: UInt64) -> UInt64? {
    guard let value = value(of: key, word: 0) else { return nil }
    _ = remove(key)
    return value
  }
}

/// The session and subflow binding of one attached connection, in fixed
/// exact-key storage. Key presence is the binding's presence, so zero is a
/// valid session or subflow value exactly as it is a valid connection id.
public struct PumpConnectionSubflowTable {
  private let exact: PumpScalarMap

  /// Words needed for at most `capacity` bound connections.
  public static func storageWords(capacity: Int) -> Int? {
    PumpScalarMap.storageWords(capacity: capacity, valueWords: 2)
  }

  /// Format `storage` as an empty binding table.
  public init?(formatting storage: UnsafeMutableBufferPointer<UInt64>, capacity: Int) {
    guard let exact = PumpScalarMap(formatting: storage, capacity: capacity, valueWords: 2)
    else { return nil }
    self.exact = exact
  }

  /// Attach storage already formatted as a binding table.
  public init?(attaching storage: UnsafeMutableBufferPointer<UInt64>) {
    guard let exact = PumpScalarMap(attaching: storage, valueWords: 2) else { return nil }
    self.exact = exact
  }

  public var count: Int { exact.count }
  public var capacity: Int { exact.capacity }

  /// The session and subflow `connection` is bound to, or nil for a plain
  /// connection.
  public func binding(of connection: UInt64) -> (session: UInt64, subflow: UInt64)? {
    guard let position = exact.map.position(of: connection) else { return nil }
    return (exact.map[position, 0], exact.map[position, 1])
  }

  /// Insert or replace one binding atomically at record granularity. False,
  /// changing nothing, means fixed memory is full and the connection was
  /// previously plain. Correct pump geometry cannot reach that refusal: one
  /// binding exists only while its connection occupies one of the same number
  /// of connection-table slots.
  @discardableResult
  public func setBinding(session: UInt64, subflow: UInt64, for connection: UInt64) -> Bool {
    exact.set(session, subflow, for: connection)
  }

  /// Remove the binding. False means the connection was already plain.
  @discardableResult
  public func remove(_ connection: UInt64) -> Bool { exact.remove(connection) }

  /// Dictionary-shaped access used by the hosted pump while its remaining
  /// owner graph is converted. Assigning nil removes the binding. Capacity
  /// refusal is owner-memory corruption because correct geometry has one
  /// record at most per connection-table slot.
  public subscript(connection: UInt64) -> (session: UInt64, subflow: UInt64)? {
    get { binding(of: connection) }
    nonmutating set {
      if let newValue {
        guard setBinding(session: newValue.session, subflow: newValue.subflow, for: connection)
        else { preconditionFailure() }
      } else {
        _ = remove(connection)
      }
    }
  }
}

/// The session an active joined subflow belongs to while its handshake is
/// incomplete, in fixed exact-key storage.
public struct PumpPendingJoinTable {
  private let exact: PumpScalarMap

  /// Words needed for at most `capacity` pending joined subflows.
  public static func storageWords(capacity: Int) -> Int? {
    PumpScalarMap.storageWords(capacity: capacity, valueWords: 1)
  }

  /// Format `storage` as an empty pending-join table.
  public init?(formatting storage: UnsafeMutableBufferPointer<UInt64>, capacity: Int) {
    guard let exact = PumpScalarMap(formatting: storage, capacity: capacity, valueWords: 1)
    else { return nil }
    self.exact = exact
  }

  /// Attach storage already formatted as a pending-join table.
  public init?(attaching storage: UnsafeMutableBufferPointer<UInt64>) {
    guard let exact = PumpScalarMap(attaching: storage, valueWords: 1) else { return nil }
    self.exact = exact
  }

  public var count: Int { exact.count }
  public var capacity: Int { exact.capacity }

  /// The session this connecting joined subflow must recheck before its
  /// first emission, or nil when the connection is not a pending join.
  public func session(of connection: UInt64) -> UInt64? {
    exact.value(of: connection, word: 0)
  }

  /// Insert or replace the pending session. False, changing nothing, means
  /// fixed memory is full and the connection was absent.
  @discardableResult
  public func setSession(_ session: UInt64, for connection: UInt64) -> Bool {
    exact.set(session, for: connection)
  }

  /// Remove the pending fact. False means it was already absent.
  @discardableResult
  public func remove(_ connection: UInt64) -> Bool { exact.remove(connection) }

  /// Remove and return the pending fact in one serialized operation.
  public func take(_ connection: UInt64) -> UInt64? { exact.take(connection) }

  /// Dictionary-shaped access used by the hosted pump during conversion.
  public subscript(connection: UInt64) -> UInt64? {
    get { session(of: connection) }
    nonmutating set {
      if let newValue {
        guard setSession(newValue, for: connection) else { preconditionFailure() }
      } else {
        _ = remove(connection)
      }
    }
  }
}

/// The receiver token currently reserved by one connection's multipath
/// negotiation. Exact-key storage preserves the distinction between no
/// reservation and a numerically zero token.
public struct PumpConnectionTokenTable {
  private let exact: PumpScalarMap

  /// Words needed for at most `capacity` attributed connections.
  public static func storageWords(capacity: Int) -> Int? {
    PumpScalarMap.storageWords(capacity: capacity, valueWords: 1)
  }

  /// Format `storage` as an empty token-attribution table.
  public init?(formatting storage: UnsafeMutableBufferPointer<UInt64>, capacity: Int) {
    guard let exact = PumpScalarMap(formatting: storage, capacity: capacity, valueWords: 1)
    else { return nil }
    self.exact = exact
  }

  /// Attach storage already formatted as a token-attribution table.
  public init?(attaching storage: UnsafeMutableBufferPointer<UInt64>) {
    guard let exact = PumpScalarMap(attaching: storage, valueWords: 1) else { return nil }
    self.exact = exact
  }

  public var count: Int { exact.count }
  public var capacity: Int { exact.capacity }

  /// The token `connection` currently reserves, or nil when it reserves none.
  public func token(of connection: UInt64) -> UInt32? {
    guard let value = exact.value(of: connection, word: 0) else { return nil }
    return UInt32(truncatingIfNeeded: value)
  }

  /// Insert or replace the token attribution. False, changing nothing, means
  /// fixed memory is full and the connection was absent.
  @discardableResult
  public func setToken(_ token: UInt32, for connection: UInt64) -> Bool {
    exact.set(UInt64(token), for: connection)
  }

  /// Remove the attribution. False means none existed.
  @discardableResult
  public func remove(_ connection: UInt64) -> Bool { exact.remove(connection) }

  /// Remove and return the token attribution in one serialized operation.
  public func take(_ connection: UInt64) -> UInt32? {
    guard let value = exact.take(connection) else { return nil }
    return UInt32(truncatingIfNeeded: value)
  }

  /// Dictionary-shaped access used by the hosted pump during conversion.
  public subscript(connection: UInt64) -> UInt32? {
    get { token(of: connection) }
    nonmutating set {
      if let newValue {
        guard setToken(newValue, for: connection) else { preconditionFailure() }
      } else {
        _ = remove(connection)
      }
    }
  }
}

/// A fixed exact membership of connection ids. Iteration is probe order,
/// matching the unspecified iteration order of the hosted Set it replaces;
/// service order is not a protocol fact. Lookup, insertion and removal are
/// exact-key operations whose cost does not shift unrelated members.
public struct PumpOrderedIdSet {
  private let exact: WordMap

  /// Words needed for at most `capacity` members; nil outside the explicit
  /// configuration bound.
  public static func storageWords(capacity: Int) -> Int? {
    WordMap.storageWords(capacity: capacity, valueWords: 0)
  }

  /// Format `storage` as an empty exact membership.
  public init?(formatting storage: UnsafeMutableBufferPointer<UInt64>, capacity: Int) {
    guard let exact = WordMap(formatting: storage, capacity: capacity, valueWords: 0)
    else { return nil }
    self.exact = exact
  }

  /// Attach storage already formatted as an exact membership.
  public init?(attaching storage: UnsafeMutableBufferPointer<UInt64>) {
    guard let exact = WordMap(attaching: storage), exact.valueWords == 0 else { return nil }
    self.exact = exact
  }

  public var count: Int { exact.count }
  public var capacity: Int { exact.capacity }
  public var isEmpty: Bool { count == 0 }

  /// Whether `key` is a member.
  public func contains(_ key: UInt64) -> Bool { exact.contains(key) }

  /// Insert `key`. True is idempotent success when it was already a member;
  /// false, changing nothing, means the fixed membership is full.
  @discardableResult
  public func insert(_ key: UInt64) -> Bool { exact.insert(key) != nil }

  /// Remove `key`. False means it was absent.
  @discardableResult
  public func remove(_ key: UInt64) -> Bool { exact.remove(key) }

  /// Visit members in the same unspecified probe order a Set exposes.
  /// Mutation during visitation is an owner serialization error.
  public func forEach(_ body: (UInt64) -> Void) {
    exact.forEachPosition { body(exact.key(at: $0)) }
  }

  /// Move every member into empty compatible storage. False, changing
  /// nothing, when the destination cannot hold them or is not empty.
  @discardableResult
  public func move(into other: PumpOrderedIdSet) -> Bool {
    exact.move(into: other.exact)
  }
}

/// A fixed FIFO of connection ids. The pump uses it for adoption
/// notifications, whose order is the order endpoint bindings must observe.
public struct PumpIdFifo {
  private let words: UnsafeMutableBufferPointer<UInt64>

  private static let header = 4

  /// The largest number of connection ids one FIFO can hold.
  public static var capacityLimit: Int { 1 << 24 }

  /// Words needed for at most `capacity` undrained identifiers.
  public static func storageWords(capacity: Int) -> Int? {
    guard capacity > 0, capacity <= capacityLimit, capacity <= Int.max - header else { return nil }
    return header + capacity
  }

  /// Format `storage` as an empty FIFO.
  public init?(formatting storage: UnsafeMutableBufferPointer<UInt64>, capacity: Int) {
    guard let needed = Self.storageWords(capacity: capacity), storage.count >= needed
    else { return nil }
    words = storage
    for index in 0..<needed { words[index] = 0 }
    words[1] = UInt64(capacity)
  }

  /// Attach storage already formatted as a FIFO.
  public init?(attaching storage: UnsafeMutableBufferPointer<UInt64>) {
    guard storage.count >= Self.header, storage[1] > 0,
      storage[1] <= UInt64(Self.capacityLimit)
    else { return nil }
    let capacity = Int(storage[1])
    guard let needed = Self.storageWords(capacity: capacity), storage.count >= needed,
      storage[0] <= storage[1], storage[2] < storage[1], storage[3] < storage[1]
    else { return nil }
    words = storage
  }

  public var count: Int { Int(words[0]) }
  public var capacity: Int { Int(words[1]) }
  public var isEmpty: Bool { count == 0 }
  private var head: Int { Int(words[2]) }
  private var tail: Int { Int(words[3]) }
  private func entryIndex(_ index: Int) -> Int { Self.header + index }

  /// Append `id` as the newest entry. False, changing nothing, means every
  /// fixed entry is occupied.
  @discardableResult
  public func append(_ id: UInt64) -> Bool {
    guard count < capacity else { return false }
    words[entryIndex(tail)] = id
    words[3] = UInt64((tail + 1) % capacity)
    words[0] += 1
    return true
  }

  /// The oldest entry without removing it.
  public func first() -> UInt64? {
    guard count > 0 else { return nil }
    return words[entryIndex(head)]
  }

  /// Remove and return the oldest entry.
  public func popFirst() -> UInt64? {
    guard let first = first() else { return nil }
    words[entryIndex(head)] = 0
    words[2] = UInt64((head + 1) % capacity)
    words[0] -= 1
    return first
  }

  /// Whether `id` is currently queued. This linear scan is deliberate:
  /// adoption is rare and the scan prevents duplicate notifications without
  /// adding a second index to the fixed image.
  public func contains(_ id: UInt64) -> Bool {
    var index = head
    var scanned = 0
    while scanned < count {
      if words[entryIndex(index)] == id { return true }
      index = (index + 1) % capacity
      scanned += 1
    }
    return false
  }

  /// Visit entries oldest first. Mutation during visitation is an owner
  /// serialization error.
  public func forEach(_ body: (UInt64) -> Void) {
    var index = head
    var scanned = 0
    while scanned < count {
      body(words[entryIndex(index)])
      index = (index + 1) % capacity
      scanned += 1
    }
  }

  /// Move every entry into empty compatible storage, preserving FIFO order.
  /// False, changing nothing, when the destination cannot hold them or is not
  /// empty.
  @discardableResult
  public func move(into other: PumpIdFifo) -> Bool {
    guard other.count == 0, other.capacity >= count,
      other.words.baseAddress != words.baseAddress
    else { return false }
    var index = head
    var scanned = 0
    while scanned < count {
      guard other.append(words[entryIndex(index)]) else { preconditionFailure() }
      index = (index + 1) % capacity
      scanned += 1
    }
    words[0] = 0
    words[2] = 0
    words[3] = 0
    return true
  }
}

/// One owner-memory image of the pump's connection-local indexes.
///
/// The capacity is the connection table's capacity. Correct geometry makes
/// keyed insertion refusal impossible because each fact belongs to a live
/// connection slot, while the adoption FIFO is deduplicated before append.
/// Compositions must preserve that invariant rather than treating capacity
/// refusal as packet loss.
public struct PumpConnectionTables {
  /// Connection-to-session/subflow bindings.
  public let subflows: PumpConnectionSubflowTable
  /// Connection-to-session facts of joins whose handshakes are incomplete.
  public let pendingJoins: PumpPendingJoinTable
  /// Connection-to-receiver-token attribution for the multipath token multiset.
  public let multipathTokens: PumpConnectionTokenTable
  /// Connections whose output must be retried after egress backpressure.
  public let egressRetries: PumpOrderedIdSet
  /// Connections whose automatic multipath adoption is awaiting composition.
  public let multipathAdoptions: PumpIdFifo

  private static let header = 1

  private static func addStorage(_ amount: Int, to total: inout Int) -> Bool {
    guard amount <= Int.max - total else { return false }
    total += amount
    return true
  }

  private static func sectionWords(capacity: Int) -> (
    subflows: Int, pendingJoins: Int, tokens: Int, retries: Int, adoptions: Int, total: Int
  )? {
    guard capacity > 0, capacity <= WordMap.capacityLimit,
      let subflows = PumpConnectionSubflowTable.storageWords(capacity: capacity),
      let pendingJoins = PumpPendingJoinTable.storageWords(capacity: capacity),
      let tokens = PumpConnectionTokenTable.storageWords(capacity: capacity),
      let retries = PumpOrderedIdSet.storageWords(capacity: capacity),
      let adoptions = PumpIdFifo.storageWords(capacity: capacity)
    else { return nil }
    var total = header
    guard addStorage(subflows, to: &total), addStorage(pendingJoins, to: &total),
      addStorage(tokens, to: &total), addStorage(retries, to: &total),
      addStorage(adoptions, to: &total)
    else { return nil }
    return (subflows, pendingJoins, tokens, retries, adoptions, total)
  }

  /// Words required for the complete fixed image of a pump whose connection
  /// table holds at most `capacity` connections.
  public static func storageWords(capacity: Int) -> Int? {
    guard let sections = sectionWords(capacity: capacity) else { return nil }
    return sections.total
  }

  /// Format `storage` as the empty complete image. Nil when the memory does
  /// not cover the exact measured layout or the capacity is outside the
  /// connection-index bounds.
  public init?(formatting storage: UnsafeMutableBufferPointer<UInt64>, capacity: Int) {
    guard let sections = Self.sectionWords(capacity: capacity), storage.count >= sections.total,
      let base = storage.baseAddress
    else { return nil }
    storage[0] = UInt64(capacity)
    var offset = Self.header
    let subflowStorage = UnsafeMutableBufferPointer<UInt64>(
      start: base.advanced(by: offset), count: sections.subflows)
    offset += sections.subflows
    let pendingStorage = UnsafeMutableBufferPointer<UInt64>(
      start: base.advanced(by: offset), count: sections.pendingJoins)
    offset += sections.pendingJoins
    let tokenStorage = UnsafeMutableBufferPointer<UInt64>(
      start: base.advanced(by: offset), count: sections.tokens)
    offset += sections.tokens
    let retryStorage = UnsafeMutableBufferPointer<UInt64>(
      start: base.advanced(by: offset), count: sections.retries)
    offset += sections.retries
    let adoptionStorage = UnsafeMutableBufferPointer<UInt64>(
      start: base.advanced(by: offset), count: sections.adoptions)
    guard let subflows = PumpConnectionSubflowTable(
      formatting: subflowStorage, capacity: capacity),
      let pendingJoins = PumpPendingJoinTable(formatting: pendingStorage, capacity: capacity),
      let multipathTokens = PumpConnectionTokenTable(formatting: tokenStorage, capacity: capacity),
      let egressRetries = PumpOrderedIdSet(formatting: retryStorage, capacity: capacity),
      let multipathAdoptions = PumpIdFifo(formatting: adoptionStorage, capacity: capacity)
    else { return nil }
    self.subflows = subflows
    self.pendingJoins = pendingJoins
    self.multipathTokens = multipathTokens
    self.egressRetries = egressRetries
    self.multipathAdoptions = multipathAdoptions
  }

  /// Attach storage already formatted as a complete image. Nil when its
  /// capacity header or any component layout is inconsistent with the memory.
  public init?(attaching storage: UnsafeMutableBufferPointer<UInt64>) {
    guard storage.count > 0, storage[0] > 0, storage[0] <= UInt64(WordMap.capacityLimit)
    else { return nil }
    let capacity = Int(storage[0])
    guard let sections = Self.sectionWords(capacity: capacity), storage.count >= sections.total,
      let base = storage.baseAddress
    else { return nil }
    var offset = Self.header
    let subflowStorage = UnsafeMutableBufferPointer<UInt64>(
      start: base.advanced(by: offset), count: sections.subflows)
    offset += sections.subflows
    let pendingStorage = UnsafeMutableBufferPointer<UInt64>(
      start: base.advanced(by: offset), count: sections.pendingJoins)
    offset += sections.pendingJoins
    let tokenStorage = UnsafeMutableBufferPointer<UInt64>(
      start: base.advanced(by: offset), count: sections.tokens)
    offset += sections.tokens
    let retryStorage = UnsafeMutableBufferPointer<UInt64>(
      start: base.advanced(by: offset), count: sections.retries)
    offset += sections.retries
    let adoptionStorage = UnsafeMutableBufferPointer<UInt64>(
      start: base.advanced(by: offset), count: sections.adoptions)
    guard let subflows = PumpConnectionSubflowTable(attaching: subflowStorage),
      let pendingJoins = PumpPendingJoinTable(attaching: pendingStorage),
      let multipathTokens = PumpConnectionTokenTable(attaching: tokenStorage),
      let egressRetries = PumpOrderedIdSet(attaching: retryStorage),
      let multipathAdoptions = PumpIdFifo(attaching: adoptionStorage)
    else { return nil }
    self.subflows = subflows
    self.pendingJoins = pendingJoins
    self.multipathTokens = multipathTokens
    self.egressRetries = egressRetries
    self.multipathAdoptions = multipathAdoptions
  }

  /// Connection capacity this complete image was formatted for.
  public var capacity: Int { subflows.capacity }
}
