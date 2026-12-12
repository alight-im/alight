import TarwinNetIPv6
/// The first-transmission assignments one multipath pipe has taken from
/// its send scheduler but not yet written whole into a subflow (decision
/// NET-126). One subflow can hold one such assignment: TCP output corking
/// makes publication retry, and a partial write is already session-fatal
/// rather than a queueing shape. The table therefore needs only the
/// subflow capacity of the pipe, and it never grows.
///
/// Allocation-free (decision NET-036). Entries live in words the owner
/// supplies, sized by `storageWords(capacity:)`; a copy of this value
/// names the same storage. Payload bytes themselves are not copied here:
/// an entry names its scheduler mapping, and the pipe reconstructs the
/// byte view from the send stream whose both-levels acknowledgment rule
/// keeps that memory lent while the assignment exists.
///
/// Storage layout, in 64-bit words:
///   0 live count, 1 capacity,
///   then `capacity` entries of four words: subflow id, mapping data
///   sequence number, payload byte count, and state bits — bit 0 live,
///   bit 1 DATA_FIN, bit 2 installed into the subflow mapping table.
public struct MpPendingTable {
  private let words: UnsafeMutableBufferPointer<UInt64>

  private static let header = 2
  private static let entryWords = 4
  private static var liveBit: UInt64 { 1 }
  private static var finBit: UInt64 { 2 }
  private static var installedBit: UInt64 { 4 }

  /// The largest capacity one table can be formatted with. This is only
  /// a geometry bound; a pipe sizes the table to its subflow table.
  public static var capacityLimit: Int { 1 << 16 }
  /// The longest payload one entry names, matching the send stream's
  /// ring bound.
  public static var payloadLimit: Int { 1 << 30 }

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
      let needed = Self.storageWords(capacity: Int(capacity)), words.count == needed,
      words[0] <= capacity
    else { return nil }
    self.words = words
  }

  private var capacity: Int { Int(words[1]) }
  /// Live assignment count.
  public var count: Int { Int(words[0]) }
  public var isEmpty: Bool { count == 0 }

  private func entry(_ index: Int) -> Int { Self.header + index * Self.entryWords }

  private func slot(of id: UInt64) -> Int? {
    var index = 0
    while index < capacity {
      let at = entry(index)
      if words[at + 3] & Self.liveBit != 0, words[at] == id { return index }
      index += 1
    }
    return nil
  }

  public func contains(_ id: UInt64) -> Bool { slot(of: id) != nil }

  private func valid(_ mapping: MpMapping) -> Bool {
    mapping.payloadBytes >= 0 && mapping.payloadBytes <= Self.payloadLimit
  }

  /// The assignment held for one subflow, nil when none is held.
  public func mapping(of id: UInt64) -> MpMapping? {
    guard let index = slot(of: id) else { return nil }
    let at = entry(index)
    return MpMapping(
      dsn: words[at + 1], subflow: words[at], payloadBytes: Int(words[at + 2]),
      dataFin: words[at + 3] & Self.finBit != 0)
  }

  /// Whether the assignment's mapping was installed into the subflow's
  /// outbound mapping table. False when no assignment is held.
  public func installed(_ id: UInt64) -> Bool {
    guard let index = slot(of: id) else { return false }
    return words[entry(index) + 3] & Self.installedBit != 0
  }

  /// Hold a newly taken assignment. False, changing nothing, when the
  /// subflow already holds one, the mapping does not name that subflow,
  /// the payload is outside the send-stream bound, or the table is full.
  /// In correct pipe geometry the last case cannot occur: the table is
  /// sized to the live-subflow capacity and removal precedes reuse.
  @discardableResult
  public mutating func insert(_ mapping: MpMapping) -> Bool {
    guard valid(mapping), slot(of: mapping.subflow) == nil, count < capacity else { return false }
    var index = 0
    while index < capacity {
      let at = entry(index)
      if words[at + 3] & Self.liveBit == 0 {
        words[at] = mapping.subflow
        words[at + 1] = mapping.dsn
        words[at + 2] = UInt64(mapping.payloadBytes)
        words[at + 3] = Self.liveBit | (mapping.dataFin ? Self.finBit : 0)
        words[0] &+= 1
        return true
      }
      index += 1
    }
    // Invariant: count < capacity means a free entry exists.
    preconditionFailure()
  }

  /// Replace the mapping of a held assignment, used when an unpublished
  /// assignment is shortened before publication. The subflow identity
  /// cannot change. False, changing nothing, when no assignment exists or
  /// the replacement is not valid for it.
  @discardableResult
  public mutating func store(_ mapping: MpMapping, installed: Bool) -> Bool {
    guard valid(mapping), let index = slot(of: mapping.subflow) else { return false }
    let at = entry(index)
    words[at + 1] = mapping.dsn
    words[at + 2] = UInt64(mapping.payloadBytes)
    words[at + 3] = Self.liveBit | (mapping.dataFin ? Self.finBit : 0)
      | (installed ? Self.installedBit : 0)
    return true
  }

  /// Change only the installation bit of a held assignment. False when
  /// the subflow holds none.
  @discardableResult
  public mutating func markInstalled(_ id: UInt64, _ installed: Bool) -> Bool {
    guard let index = slot(of: id) else { return false }
    let at = entry(index)
    if installed { words[at + 3] |= Self.installedBit }
    else { words[at + 3] &= ~Self.installedBit }
    return true
  }

  /// Drop a subflow's assignment. False when it held none.
  @discardableResult
  public mutating func remove(_ id: UInt64) -> Bool {
    guard let index = slot(of: id) else { return false }
    let at = entry(index)
    words[at] = 0
    words[at + 1] = 0
    words[at + 2] = 0
    words[at + 3] = 0
    words[0] &-= 1
    return true
  }
}
