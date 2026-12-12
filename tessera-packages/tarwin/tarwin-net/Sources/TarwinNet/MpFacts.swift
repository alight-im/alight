import TarwinNetIPv6
/// The per-subflow facts of one multipath pipe (decision NET-127): the
/// retryable reset obligations, MP_FAIL fallback exchange state, removal
/// probe machines and address-id associations each subflow carries.
/// Nothing here allocates: the entries live in words the owner supplies,
/// sized by `storageWords(capacity:)`, and a session has a handful of
/// subflows, so one is found by walking them — the same scan the integrity
/// registry uses. A copy of this value names the same storage.
///
/// One entry exists exactly while its subflow is registered in the pipe's
/// integrity table: registration inserts it, removal drops it before the
/// subflow id can be reused, and the capacity matches the integrity
/// registry's, so correct pipe operation never reaches the full state —
/// insertion failure is owner-memory corruption, never wire pressure.
/// The bound is still explicit memory rather than a growing dictionary.
///
/// Storage layout, in 64-bit words:
///   0 live count, 1 capacity,
///   then `capacity` entries of ten words:
///     0 the subflow's id,
///     1 state bits — bit 0 set while the entry is live, bit 1 a checksum
///       MP_FAIL RST owes emission (word 2 carries the failing DSN), bit 2
///       a locally owed MP_FAIL publication and bit 3 its retransmission
///       state (words 3-5 carry DSN, deadline and interval), bit 4 a
///       reverse MP_FAIL response, bits 5-10 the interference, protocol,
///       peer fast-close, local fast-close, fallback and withdrawal
///       obligations, bits 11-13 the removal probe's owed/awaiting/closing
///       states (words 6-8 carry deadline, interval and activity),
///     2 failing DSN of the owed MP_FAIL RST,
///     3-5 MP_FAIL exchange DSN, deadline and interval,
///     6-8 removal probe deadline, interval and peer activity generation,
///     9 address ids and probe attempts packed in bytes: byte 0 the peer
///       address id plus one (zero absent), byte 1 the local address id
///       plus one, byte 2 the probe attempts already sent.
public struct MpSubflowFacts {
  private let words: UnsafeMutableBufferPointer<UInt64>

  private static let header = 2
  private static let entryWords = 10
  private static var live: UInt64 { 1 }
  private static var failResetBit: UInt64 { 1 << 1 }
  private static var failAckOwedBit: UInt64 { 1 << 2 }
  private static var failAckAwaitingBit: UInt64 { 1 << 3 }
  private static var probeOwedBit: UInt64 { 1 << 11 }
  private static var probeAwaitingBit: UInt64 { 1 << 12 }
  private static var probeClosingBit: UInt64 { 1 << 13 }

  /// The reset-family obligations one subflow can carry, each a single bit
  /// in its entry. Emission order remains the pipe's service logic; the
  /// table only records what is owed.
  public enum OwedMark: UInt8 {
    case reverseFailAck, interferenceReset, protocolReset, fastCloseReset
    case outboundFastCloseReset, fallbackReset, withdrawalClosure

    var bit: UInt64 {
      switch self {
      case .reverseFailAck: return 1 << 4
      case .interferenceReset: return 1 << 5
      case .protocolReset: return 1 << 6
      case .fastCloseReset: return 1 << 7
      case .outboundFastCloseReset: return 1 << 8
      case .fallbackReset: return 1 << 9
      case .withdrawalClosure: return 1 << 10
      }
    }
  }

  /// The single-subflow checksum-fallback exchange of one subflow: a
  /// locally owed MP_FAIL publication, or its retransmission state once
  /// the first copy reached the wire.
  public enum FailAck {
    case none
    case owed(dsn: UInt64)
    case awaiting(dsn: UInt64, deadline: UInt64, interval: UInt64)
  }

  /// The removal-probe machine of one subflow whose peer address was
  /// withdrawn.
  public enum Probe {
    case none
    case owed
    case awaiting(deadline: UInt64, interval: UInt64, attempts: UInt8, activity: UInt64)
    case closing(activity: UInt64)
  }

  /// The largest capacity one table can be formatted with. The capacity
  /// is memory geometry, not a protocol constant, exactly as the integrity
  /// registry's is.
  public static var capacityLimit: Int { 1 << 16 }

  /// Words for this many subflows. Nil beyond the capacity bound.
  public static func storageWords(capacity: Int) -> Int? {
    guard capacity >= 1, capacity <= capacityLimit else { return nil }
    return header + capacity * entryWords
  }

  /// Format an empty table over `words`. Nil when the memory does not
  /// match the capacity's geometry.
  public init?(formatting words: UnsafeMutableBufferPointer<UInt64>, capacity: Int) {
    guard let needed = Self.storageWords(capacity: capacity), words.count == needed else {
      return nil
    }
    self.words = words
    for index in words.indices { words[index] = 0 }
    words[1] = UInt64(capacity)
  }

  /// Reattach existing storage, validating its geometry. A table value is
  /// a view: formatting happens once, attaching only renames the memory.
  public init?(attaching words: UnsafeMutableBufferPointer<UInt64>) {
    guard words.count >= Self.header else { return nil }
    let capacity = words[1]
    guard capacity >= 1, capacity <= UInt64(Self.capacityLimit),
      let needed = Self.storageWords(capacity: Int(capacity)), words.count == needed
    else { return nil }
    self.words = words
  }

  /// Subflows one table entries can carry; the pipe sizes this memory to
  /// the integrity registry's capacity.
  public var capacity: Int { Int(words[1]) }
  /// Live entry count.
  public var count: Int { Int(words[0]) }
  public var isEmpty: Bool { count == 0 }

  private func slot(of id: UInt64) -> Int? {
    var index = 0
    while index < capacity {
      let entry = Self.header + index * Self.entryWords
      if words[entry + 1] & Self.live != 0, words[entry] == id { return index }
      index += 1
    }
    return nil
  }

  private func freeSlot() -> Int? {
    var index = 0
    while index < capacity {
      let entry = Self.header + index * Self.entryWords
      if words[entry + 1] & Self.live == 0 { return index }
      index += 1
    }
    return nil
  }

  public func contains(_ id: UInt64) -> Bool { slot(of: id) != nil }

  /// Every live subflow id, in slot order. The scan walks the entries
  /// once; a fact-carrying pipe holds a handful of subflows.
  public func forEach(_ body: (UInt64) -> Void) {
    var index = 0
    while index < capacity {
      let entry = Self.header + index * Self.entryWords
      if words[entry + 1] & Self.live != 0 { body(words[entry]) }
      index += 1
    }
  }

  /// Open a fresh entry for a newly registered subflow. False, changing
  /// nothing, when the id is already present or the table is full; the
  /// pipe's registration geometry makes both owner-memory corruption.
  @discardableResult
  public mutating func insert(_ id: UInt64) -> Bool {
    guard slot(of: id) == nil, let index = freeSlot() else { return false }
    let entry = Self.header + index * Self.entryWords
    words[entry] = id
    for offset in 2..<Self.entryWords { words[entry + offset] = 0 }
    words[entry + 1] = Self.live
    words[0] &+= 1
    return true
  }

  /// Drop a subflow's facts. False when it was not registered.
  @discardableResult
  public mutating func remove(_ id: UInt64) -> Bool {
    guard let index = slot(of: id) else { return false }
    let entry = Self.header + index * Self.entryWords
    for offset in 0..<Self.entryWords { words[entry + offset] = 0 }
    words[0] &-= 1
    return true
  }

  private func bits(of id: UInt64) -> UInt64? {
    guard let index = slot(of: id) else { return nil }
    return words[Self.header + index * Self.entryWords + 1]
  }

  private mutating func writeBits(_ bits: UInt64, for index: Int) {
    words[Self.header + index * Self.entryWords + 1] = bits
  }

  /// True when the subflow carries the obligation. False for an
  /// unregistered id, exactly as an absent dictionary key was.
  public func marked(_ id: UInt64, _ mark: OwedMark) -> Bool {
    guard let bits = bits(of: id) else { return false }
    return bits & mark.bit != 0
  }

  /// Record the obligation. False when the subflow is not registered:
  /// facts exist only for live registrations, so the pipe never marks a
  /// subflow the geometry does not carry.
  @discardableResult
  public mutating func mark(_ id: UInt64, _ markKind: OwedMark) -> Bool {
    guard let index = slot(of: id) else { return false }
    writeBits(bits(of: id)! | markKind.bit, for: index)
    return true
  }

  /// Clear the obligation, as a successful emission or a reset consumes
  /// it. False when the subflow is not registered.
  @discardableResult
  public mutating func unmark(_ id: UInt64, _ markKind: OwedMark) -> Bool {
    guard let index = slot(of: id) else { return false }
    writeBits(bits(of: id)! & ~markKind.bit, for: index)
    return true
  }

  /// The failing DSN an MP_FAIL RST owes for, or nil.
  public func failResetDsn(of id: UInt64) -> UInt64? {
    guard let bits = bits(of: id), bits & Self.failResetBit != 0,
      let index = slot(of: id) else { return nil }
    return words[Self.header + index * Self.entryWords + 2]
  }

  @discardableResult
  public mutating func setFailReset(_ id: UInt64, dsn: UInt64) -> Bool {
    guard let index = slot(of: id) else { return false }
    words[Self.header + index * Self.entryWords + 2] = dsn
    writeBits(bits(of: id)! | Self.failResetBit, for: index)
    return true
  }

  @discardableResult
  public mutating func clearFailReset(_ id: UInt64) -> Bool {
    guard let index = slot(of: id) else { return false }
    writeBits(bits(of: id)! & ~Self.failResetBit, for: index)
    return true
  }

  /// The MP_FAIL exchange state of one subflow.
  public func failAck(of id: UInt64) -> FailAck {
    guard let bits = bits(of: id), let index = slot(of: id) else { return .none }
    let entry = Self.header + index * Self.entryWords
    if bits & Self.failAckAwaitingBit != 0 {
      return .awaiting(
        dsn: words[entry + 3], deadline: words[entry + 4], interval: words[entry + 5])
    }
    if bits & Self.failAckOwedBit != 0 { return .owed(dsn: words[entry + 3]) }
    return .none
  }

  /// Replace the exchange state. `.none` clears it. False when the
  /// subflow is not registered.
  @discardableResult
  public mutating func setFailAck(_ id: UInt64, _ state: FailAck) -> Bool {
    guard let index = slot(of: id) else { return false }
    let entry = Self.header + index * Self.entryWords
    var bits = bits(of: id)! & ~(Self.failAckOwedBit | Self.failAckAwaitingBit)
    switch state {
    case .none:
      break
    case .owed(let dsn):
      words[entry + 3] = dsn
      bits |= Self.failAckOwedBit
    case .awaiting(let dsn, let deadline, let interval):
      words[entry + 3] = dsn
      words[entry + 4] = deadline
      words[entry + 5] = interval
      bits |= Self.failAckAwaitingBit
    }
    writeBits(bits, for: index)
    return true
  }

  /// The removal-probe machine of one subflow.
  public func probe(of id: UInt64) -> Probe {
    guard let bits = bits(of: id), let index = slot(of: id) else { return .none }
    let entry = Self.header + index * Self.entryWords
    if bits & Self.probeClosingBit != 0 { return .closing(activity: words[entry + 8]) }
    if bits & Self.probeAwaitingBit != 0 {
      return .awaiting(
        deadline: words[entry + 6], interval: words[entry + 7],
        attempts: UInt8(truncatingIfNeeded: words[entry + 9] >> 18),
        activity: words[entry + 8])
    }
    if bits & Self.probeOwedBit != 0 { return .owed }
    return .none
  }

  /// Replace the removal-probe machine. `.none` clears it. False when the
  /// subflow is not registered.
  @discardableResult
  public mutating func setProbe(_ id: UInt64, _ state: Probe) -> Bool {
    guard let index = slot(of: id) else { return false }
    let entry = Self.header + index * Self.entryWords
    var bits = bits(of: id)! & ~(Self.probeOwedBit | Self.probeAwaitingBit | Self.probeClosingBit)
    switch state {
    case .none:
      break
    case .owed:
      bits |= Self.probeOwedBit
    case .awaiting(let deadline, let interval, let attempts, let activity):
      words[entry + 6] = deadline
      words[entry + 7] = interval
      words[entry + 8] = activity
      words[entry + 9] = (words[entry + 9] & 0x3FFFF) | (UInt64(attempts) << 18)
      bits |= Self.probeAwaitingBit
    case .closing(let activity):
      words[entry + 8] = activity
      bits |= Self.probeClosingBit
    }
    writeBits(bits, for: index)
    return true
  }

  /// The peer address id a joined subflow was authenticated with, or nil.
  public func peerId(of id: UInt64) -> UInt8? {
    guard let index = slot(of: id) else { return nil }
    let packed = words[Self.header + index * Self.entryWords + 9] & 0x1FF
    return packed == 0 ? nil : UInt8(truncatingIfNeeded: packed &- 1)
  }

  /// The local address id a joined subflow was authenticated with, or nil.
  public func localId(of id: UInt64) -> UInt8? {
    guard let index = slot(of: id) else { return nil }
    let packed = (words[Self.header + index * Self.entryWords + 9] >> 9) & 0x1FF
    return packed == 0 ? nil : UInt8(truncatingIfNeeded: packed &- 1)
  }

  /// Record the address-id association of a joined subflow. Absent ids
  /// stay absent. False when the subflow is not registered.
  @discardableResult
  public mutating func setAddressIds(_ id: UInt64, peer: UInt8?, local: UInt8?) -> Bool {
    guard let index = slot(of: id) else { return false }
    let entry = Self.header + index * Self.entryWords
    var packed = words[entry + 9]
    if let peer { packed = (packed & ~UInt64(0x1FF)) | (UInt64(peer) &+ 1) }
    if let local { packed = (packed & ~UInt64(0x1FF << 9)) | ((UInt64(local) &+ 1) << 9) }
    words[entry + 9] = packed
    return true
  }
}
