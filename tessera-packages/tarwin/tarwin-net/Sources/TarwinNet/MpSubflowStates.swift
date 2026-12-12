import TarwinNetIPv6
/// The per-subflow integrity machines of one multipath pipe (decision
/// NET-123): which subflows the session carries, and the RFC 8684 §3.7
/// fallback decision each has reached. Nothing here allocates: the entries
/// live in words the owner supplies, sized by `storageWords(capacity:)`,
/// and a session has a handful of subflows, so one is found by walking
/// them — the same scan the coupled scheduler's flight words use. A copy
/// of this value names the same storage.
///
/// A full table refuses a further registration. That is memory geometry,
/// not wire pressure: the composition sizes the memory for the subflows a
/// session may carry, and a join beyond it is refused exactly as the
/// connection table refuses a connection beyond its slots.
///
/// Storage layout, in 64-bit words:
///   0 live count, 1 capacity,
///   then `capacity` entries of two words: the subflow's id, then its
///   state bits — bit 0 set while the entry is live, bit 1 for a joined
///   subflow's role, bit 2 once a data acknowledgment confirmed the path,
///   bit 3 once the machine closed to further events.
public struct MpIntegrityTable {
  private let words: UnsafeMutableBufferPointer<UInt64>

  private static let header = 2
  private static let entryWords = 2
  private static var live: UInt64 { 1 }
  private static var joinedBit: UInt64 { 2 }
  private static var confirmedBit: UInt64 { 4 }
  private static var closedBit: UInt64 { 8 }

  /// The largest capacity one table can be formatted with. Sessions carry
  /// single-digit subflow counts in practice; the bound only refuses
  /// geometry mistakes.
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

  private var capacity: Int { Int(words[1]) }
  /// Live subflow count.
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

  public func contains(_ id: UInt64) -> Bool { slot(of: id) != nil }

  /// Register a subflow. Re-registration of a live id restarts its machine
  /// exactly as overwriting the hosted dictionary entry did: the wire
  /// contract is established anew, so earlier fallback decisions cannot
  /// bind it. False, changing nothing, when the id is new and the table is
  /// full.
  @discardableResult
  public mutating func insert(_ id: UInt64, role: MpSubflowIntegrity.Role) -> Bool {
    if let index = slot(of: id) {
      let entry = Self.header + index * Self.entryWords
      words[entry + 1] = Self.live | (role == .joined ? Self.joinedBit : 0)
      return true
    }
    guard count < capacity else { return false }
    var index = 0
    while index < capacity {
      let entry = Self.header + index * Self.entryWords
      if words[entry + 1] & Self.live == 0 {
        words[entry] = id
        words[entry + 1] = Self.live | (role == .joined ? Self.joinedBit : 0)
        words[0] &+= 1
        return true
      }
      index += 1
    }
    // Invariant: count < capacity means a free entry exists.
    preconditionFailure()
  }

  /// Remove a subflow's machine. False when it was not registered.
  @discardableResult
  public mutating func remove(_ id: UInt64) -> Bool {
    guard let index = slot(of: id) else { return false }
    let entry = Self.header + index * Self.entryWords
    words[entry] = 0
    words[entry + 1] = 0
    words[0] &-= 1
    return true
  }

  /// The machine carried for one subflow, reconstructed for mutation; nil
  /// when the subflow is not registered.
  public func machine(of id: UInt64) -> MpSubflowIntegrity? {
    guard let index = slot(of: id) else { return nil }
    let entry = Self.header + index * Self.entryWords
    let bits = words[entry + 1]
    return MpSubflowIntegrity(
      restoring: bits & Self.joinedBit != 0 ? .joined : .initial,
      confirmed: bits & Self.confirmedBit != 0,
      closed: bits & Self.closedBit != 0)
  }

  /// Carry a mutated machine's decisions back into the entry. False when
  /// the subflow is not registered: the pipe's write-back is conditional
  /// exactly as the hosted dictionary's was.
  @discardableResult
  public mutating func store(_ machine: MpSubflowIntegrity, for id: UInt64) -> Bool {
    guard let index = slot(of: id) else { return false }
    let entry = Self.header + index * Self.entryWords
    var bits = Self.live
    if machine.carriedRole == .joined { bits |= Self.joinedBit }
    if machine.carriedConfirmed { bits |= Self.confirmedBit }
    if machine.carriedClosed { bits |= Self.closedBit }
    words[entry + 1] = bits
    return true
  }

  /// Every live subflow id, in slot order. Ordering was never protocol
  /// state — the hosted dictionary's order was arbitrary — so the scan's
  /// determinism is strictly stronger than what it replaces.
  public func forEach(_ body: (UInt64) -> Void) {
    var index = 0
    while index < capacity {
      let entry = Self.header + index * Self.entryWords
      if words[entry + 1] & Self.live != 0 { body(words[entry]) }
      index += 1
    }
  }
}
