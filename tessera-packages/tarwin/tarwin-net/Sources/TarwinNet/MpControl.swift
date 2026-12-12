import TarwinNetIPv6
/// Wire-order multipath control facts and ADD_ADDR echo obligations in
/// fixed owner memory (decision NET-128). These are the session pipe's
/// composition surface and protocol retransmission queue, not per-subflow
/// mechanism state: a composition that stops draining them applies
/// backpressure by leaving further control evidence inside the subflow's
/// bounded event rings rather than growing memory without limit.
///
/// Allocation-free (decision NET-036). Every event is one fixed-width slot
/// in words the owner supplies; copies of the queue values name the same
/// storage. Event order is one ring across every kind, so fast-close,
/// fallback, resets and address control drain in exactly the order the
/// pipe learned them.

/// The kind of one wire-order control fact.
public enum MpControlEventKind: UInt8 {
  case addressAdded = 1
  case addressRemoved = 2
  case priority = 3
  case fastClose = 4
  case fail = 5
  case subflowReset = 6
}

/// One typed control fact, with every variable part held inline. For an
/// address event `addressId`, `address`, `port` and `echo` are meaningful;
/// for a removal `removed` is; for a priority `backup` is; for a subflow
/// reset `subflow`, `transient` and `reason` are.
public struct MpControlEvent: Equatable {
  public let kind: MpControlEventKind
  public let addressId: UInt8
  public let address: NetAddress
  public let port: UInt16?
  public let echo: Bool
  public let removed: MpRemoveAddr
  public let backup: Bool
  public let subflow: UInt64
  public let transient: Bool
  public let reason: UInt8

  private init(
    kind: MpControlEventKind, addressId: UInt8 = 0, address: NetAddress = NetAddress(v4: 0),
    port: UInt16? = nil, echo: Bool = false, removed: MpRemoveAddr = MpRemoveAddr(),
    backup: Bool = false, subflow: UInt64 = 0, transient: Bool = false, reason: UInt8 = 0
  ) {
    self.kind = kind
    self.addressId = addressId
    self.address = address
    self.port = port
    self.echo = echo
    self.removed = removed
    self.backup = backup
    self.subflow = subflow
    self.transient = transient
    self.reason = reason
  }

  public static func addressAdded(
    id: UInt8, address: NetAddress, port: UInt16?, echo: Bool
  ) -> MpControlEvent {
    MpControlEvent(kind: .addressAdded, addressId: id, address: address, port: port, echo: echo)
  }
  public static func addressRemoved(_ ids: MpRemoveAddr) -> MpControlEvent {
    MpControlEvent(kind: .addressRemoved, removed: ids)
  }
  public static func priority(backup: Bool) -> MpControlEvent {
    MpControlEvent(kind: .priority, backup: backup)
  }
  public static var fastClose: MpControlEvent { MpControlEvent(kind: .fastClose) }
  public static var fail: MpControlEvent { MpControlEvent(kind: .fail) }
  public static func subflowReset(id: UInt64, transient: Bool, reason: UInt8) -> MpControlEvent {
    MpControlEvent(kind: .subflowReset, subflow: id, transient: transient, reason: reason)
  }
}

/// A fixed-capacity FIFO of typed control events.
///
/// Storage layout, in 64-bit words:
///   0 capacity, 1 head slot, 2 count; then six words an event. Word 0 of
///   an event is kind in bits 0...7, echo at bit 8, backup at bit 9,
///   transient at bit 10, port-present at bit 11, IPv6 at bit 12, the
///   address identifier in bits 16...23, the reset reason in bits 24...31
///   and the removal count in bits 32...39. For a reset word 1 is the
///   subflow id. For an address addition word 1 is the port and words 2
///   and 3 are the address. For a removal words 1...5 pack as many as 37
///   identifiers in wire order, eight bytes in each word from the high
///   byte downward.
public struct MpControlQueue {
  private let words: UnsafeMutableBufferPointer<UInt64>

  private static let header = 3
  private static let eventWords = 6

  /// The most events one queue holds. This is a geometry bound only; the
  /// pipe's hosted creation uses a small fixed capacity.
  public static var capacityLimit: Int { 1 << 16 }

  /// Words a queue of this many events needs, nil outside the bound.
  public static func storageWords(capacity: Int) -> Int? {
    guard capacity >= 1, capacity <= capacityLimit else { return nil }
    return header + capacity * eventWords
  }

  /// Format empty storage. Nil when its length is not exactly the
  /// capacity geometry.
  public init?(formatting words: UnsafeMutableBufferPointer<UInt64>, capacity: Int) {
    guard let needed = Self.storageWords(capacity: capacity), words.count == needed else {
      return nil
    }
    self.words = words
    for index in words.indices { words[index] = 0 }
    words[0] = UInt64(capacity)
  }

  /// Reattach formatted storage, validating the ring geometry.
  public init?(attaching words: UnsafeMutableBufferPointer<UInt64>) {
    guard words.count >= Self.header else { return nil }
    let capacity = words[0]
    guard capacity >= 1, capacity <= UInt64(Self.capacityLimit),
      let needed = Self.storageWords(capacity: Int(capacity)), words.count == needed,
      words[1] < capacity, words[2] <= capacity
    else { return nil }
    self.words = words
  }

  public var capacity: Int { Int(words[0]) }
  public var count: Int { Int(words[2]) }
  public var freeCount: Int { capacity - count }
  public var isEmpty: Bool { count == 0 }
  public var isFull: Bool { count == capacity }

  private func slot(_ index: Int) -> Int { Self.header + index * Self.eventWords }

  private static func byte(_ word: UInt64, at index: Int) -> UInt8 {
    UInt8(truncatingIfNeeded: word >> UInt64((7 - index % 8) * 8))
  }
  private static func withByte(_ word: UInt64, _ byte: UInt8, at index: Int) -> UInt64 {
    let shift = UInt64((7 - index % 8) * 8)
    return (word & ~(UInt64(0xff) << shift)) | UInt64(byte) << shift
  }

  private func write(_ event: MpControlEvent, at slot: Int) {
    var meta = UInt64(event.kind.rawValue)
    if event.echo { meta |= 1 << 8 }
    if event.backup { meta |= 1 << 9 }
    if event.transient { meta |= 1 << 10 }
    if event.port != nil { meta |= 1 << 11 }
    if event.address.isV6 { meta |= 1 << 12 }
    meta |= UInt64(event.addressId) << 16
    meta |= UInt64(event.reason) << 24
    meta |= UInt64(event.removed.count) << 32
    let at = self.slot(slot)
    words[at] = meta
    words[at + 1] = 0
    words[at + 2] = 0
    words[at + 3] = 0
    words[at + 4] = 0
    words[at + 5] = 0
    switch event.kind {
    case .addressAdded:
      words[at + 1] = UInt64(event.port ?? 0)
      words[at + 2] = event.address.high
      words[at + 3] = event.address.low
    case .addressRemoved:
      var index = 0
      while index < event.removed.count {
        let wordIndex = index / 8
        words[at + 1 + wordIndex] = Self.withByte(
          words[at + 1 + wordIndex], event.removed[index], at: index)
        index += 1
      }
    case .subflowReset:
      words[at + 1] = event.subflow
    case .priority, .fastClose, .fail:
      break
    }
  }

  private func event(at slot: Int) -> MpControlEvent {
    let at = self.slot(slot)
    let meta = words[at]
    // Invariant: only `write` stores events in this storage.
    let kind = MpControlEventKind(rawValue: UInt8(truncatingIfNeeded: meta)) ?? .fail
    switch kind {
    case .addressAdded:
      let address = meta & (1 << 12) != 0
        ? NetAddress(v6High: words[at + 2], low: words[at + 3])
        : NetAddress(v4: UInt32(truncatingIfNeeded: words[at + 2] >> 32))
      return .addressAdded(
        id: UInt8(truncatingIfNeeded: meta >> 16), address: address,
        port: meta & (1 << 11) != 0 ? UInt16(truncatingIfNeeded: words[at + 1]) : nil,
        echo: meta & (1 << 8) != 0)
    case .addressRemoved:
      var removed = MpRemoveAddr()
      let count = Int(truncatingIfNeeded: meta >> 32 & 0xff)
      var index = 0
      while index < count {
        let byte = Self.byte(words[at + 1 + index / 8], at: index)
        guard removed.append(byte) else { preconditionFailure() }
        index += 1
      }
      return .addressRemoved(removed)
    case .priority:
      return .priority(backup: meta & (1 << 9) != 0)
    case .fastClose:
      return .fastClose
    case .fail:
      return .fail
    case .subflowReset:
      return .subflowReset(
        id: words[at + 1], transient: meta & (1 << 10) != 0,
        reason: UInt8(truncatingIfNeeded: meta >> 24))
    }
  }

  /// Append one event. False, changing nothing, when the fixed memory is
  /// full; the pipe treats that as composition backpressure rather than
  /// growth.
  @discardableResult
  public func append(_ event: MpControlEvent) -> Bool {
    guard count < capacity else { return false }
    var slotIndex = Int(words[1]) + count
    if slotIndex >= capacity { slotIndex -= capacity }
    write(event, at: slotIndex)
    words[2] += 1
    return true
  }

  /// The oldest event without removing it.
  public func peek() -> MpControlEvent? {
    guard count != 0 else { return nil }
    return event(at: Int(words[1]))
  }

  /// Take the oldest event.
  public func take() -> MpControlEvent? {
    guard let out = peek() else { return nil }
    let head = Int(words[1])
    words[1] = UInt64(head + 1 == capacity ? 0 : head + 1)
    words[2] -= 1
    if words[2] == 0 { words[1] = 0 }
    return out
  }

  public func removeAll() {
    words[1] = 0
    words[2] = 0
  }
}

/// A fixed-capacity FIFO of validated ADD_ADDR echo bodies awaiting
/// publication. Equal bodies are obligations only once, matching the
/// idempotent echo semantics the pipe already had; a full queue refuses a
/// new distinct obligation instead of growing.
///
/// Storage layout, in 64-bit words:
///   0 capacity, 1 head slot, 2 count; then four words a slot. Word 0 is
///   the body length and words 1...3 pack as many as twenty bytes in wire
///   order, eight bytes in each word from the high byte downward.
public struct MpAddressEchoQueue {
  private let words: UnsafeMutableBufferPointer<UInt64>

  private static let header = 3
  private static let eventWords = 4

  /// The longest echo body: subtype and address identifier, a sixteen
  /// byte address and a port. IPv4 echoes are shorter but use the same
  /// fixed slot.
  public static var bodyLimit: Int { 20 }
  public static var capacityLimit: Int { 1 << 16 }

  public static func storageWords(capacity: Int) -> Int? {
    guard capacity >= 1, capacity <= capacityLimit else { return nil }
    return header + capacity * eventWords
  }

  public init?(formatting words: UnsafeMutableBufferPointer<UInt64>, capacity: Int) {
    guard let needed = Self.storageWords(capacity: capacity), words.count == needed else {
      return nil
    }
    self.words = words
    for index in words.indices { words[index] = 0 }
    words[0] = UInt64(capacity)
  }

  public init?(attaching words: UnsafeMutableBufferPointer<UInt64>) {
    guard words.count >= Self.header else { return nil }
    let capacity = words[0]
    guard capacity >= 1, capacity <= UInt64(Self.capacityLimit),
      let needed = Self.storageWords(capacity: Int(capacity)), words.count == needed,
      words[1] < capacity, words[2] <= capacity
    else { return nil }
    self.words = words
  }

  public var capacity: Int { Int(words[0]) }
  public var count: Int { Int(words[2]) }
  public var freeCount: Int { capacity - count }
  public var isEmpty: Bool { count == 0 }
  public var isFull: Bool { count == capacity }

  private func slot(_ index: Int) -> Int { Self.header + index * Self.eventWords }
  private static func byte(_ word: UInt64, at index: Int) -> UInt8 {
    UInt8(truncatingIfNeeded: word >> UInt64((7 - index % 8) * 8))
  }
  private static func withByte(_ word: UInt64, _ byte: UInt8, at index: Int) -> UInt64 {
    let shift = UInt64((7 - index % 8) * 8)
    return (word & ~(UInt64(0xff) << shift)) | UInt64(byte) << shift
  }

  private func body(at slotIndex: Int, into body: inout PacketWriter) -> Bool {
    let at = slot(slotIndex)
    let length = Int(words[at])
    guard body.remaining >= length else { return false }
    var index = 0
    while index < length {
      _ = body.append(Self.byte(words[at + 1 + index / 8], at: index))
      index += 1
    }
    return true
  }

  private func equals(at slotIndex: Int, _ body: PacketBytes) -> Bool {
    let at = slot(slotIndex)
    guard Int(words[at]) == body.count else { return false }
    var index = 0
    while index < body.count {
      if Self.byte(words[at + 1 + index / 8], at: index) != body[index] { return false }
      index += 1
    }
    return true
  }

  /// Whether exactly this echo body is already owed.
  public func contains(_ body: PacketBytes) -> Bool {
    var offset = 0
    while offset < count {
      var slotIndex = Int(words[1]) + offset
      if slotIndex >= capacity { slotIndex -= capacity }
      if equals(at: slotIndex, body) { return true }
      offset += 1
    }
    return false
  }

  /// Add an echo obligation. A duplicate is already satisfied by the
  /// existing obligation and returns true without changing order. False,
  /// changing nothing, when the body is empty, longer than an ADD_ADDR
  /// echo can be, or no fixed slot is free.
  @discardableResult
  public func append(_ body: PacketBytes) -> Bool {
    guard body.count > 0, body.count <= Self.bodyLimit else { return false }
    if contains(body) { return true }
    guard count < capacity else { return false }
    var slotIndex = Int(words[1]) + count
    if slotIndex >= capacity { slotIndex -= capacity }
    let at = slot(slotIndex)
    words[at] = UInt64(body.count)
    words[at + 1] = 0
    words[at + 2] = 0
    words[at + 3] = 0
    var index = 0
    while index < body.count {
      let wordIndex = index / 8
      words[at + 1 + wordIndex] = Self.withByte(words[at + 1 + wordIndex], body[index], at: index)
      index += 1
    }
    words[2] += 1
    return true
  }

  /// The oldest echo in fixed inline form, still queued. This is the
  /// kernel composition surface: at most twenty bytes cross the queue
  /// boundary, and they cross them without array or writer scratch.
  public func peek() -> MpControlBody? {
    guard count != 0 else { return nil }
    let at = slot(Int(words[1]))
    let length = Int(words[at])
    var body = MpControlBody()
    var index = 0
    while index < length {
      // Invariant: append checked `length <= bodyLimit`, which is below
      // `MpControlBody.capacity`.
      precondition(body.append(Self.byte(words[at + 1 + index / 8], at: index)))
      index += 1
    }
    return body
  }

  /// Write the oldest echo without removing it. False when none is owed
  /// or the writer has no room. This writer form is a compatibility
  /// adapter over the fixed inline primitive.
  public func peek(into writer: inout PacketWriter) -> Bool {
    guard count != 0 else { return false }
    return body(at: Int(words[1]), into: &writer)
  }

  /// Drop the oldest echo after publication succeeds.
  public func dropFirst() {
    guard count != 0 else { return }
    let head = Int(words[1])
    words[1] = UInt64(head + 1 == capacity ? 0 : head + 1)
    words[2] -= 1
    if words[2] == 0 { words[1] = 0 }
  }

  public func removeAll() {
    words[1] = 0
    words[2] = 0
  }
}
