import TarwinNetIPv6
/// A mapping a subflow received whole: `length` units of the connection's
/// data sequence space starting at `dsn`, carried from the relative subflow
/// sequence number `ssn`. A DATA_FIN is the last unit and carries no byte.
public struct MpInboundMapping: Equatable, Sendable {
  public var dsn: UInt64
  public var ssn: UInt32
  public var length: UInt16
  public var fin: Bool

  public init(dsn: UInt64, ssn: UInt32, length: UInt16, fin: Bool) {
    self.dsn = dsn
    self.ssn = ssn
    self.length = length
    self.fin = fin
  }
}

/// The peer reset the subflow at the multipath level (MP_TCPRST, RFC 8684
/// section 3.6).
public struct MpSubflowReset: Equatable, Sendable {
  public var transient: Bool
  public var reason: UInt8

  public init(transient: Bool, reason: UInt8) {
    self.transient = transient
    self.reason = reason
  }
}

/// What a segment that acknowledged new subflow data said at the data
/// level: whether it carried a Data ACK, and whether what it acknowledged
/// was payload.
public struct MpAcknowledgmentFact: Equatable, Sendable {
  public var hasDataAck: Bool
  public var forData: Bool

  public init(hasDataAck: Bool, forData: Bool) {
    self.hasDataAck = hasDataAck
    self.forData = forData
  }
}

/// The wire body of one multipath control option held inline. Control
/// bodies are at most thirty-eight octets (what a TCP option carries after
/// kind and length), so copying one into this fixed value is exact and
/// allocation-free. `withBytes` lends only the meaningful prefix as a
/// packet view; the value itself remains the owner of the bytes.
public struct MpControlBody {
  public static var capacity: Int { MpSubflowEvents.controlBodyLimit }

  public private(set) var count = 0
  private var bytes = InlineArray<38, UInt8>(repeating: 0)

  public init() {}

  /// Append one octet. False, changing nothing, beyond the fixed capacity.
  @discardableResult
  public mutating func append(_ byte: UInt8) -> Bool {
    guard count < Self.capacity else { return false }
    bytes[count] = byte
    count += 1
    return true
  }

  public subscript(index: Int) -> UInt8 {
    precondition(index >= 0 && index < count)
    return bytes[index]
  }

  /// Write the body atomically through a packet writer over the inline
  /// storage. False leaves the value empty; a successful write takes the
  /// writer's exact count. This is how fixed-memory composition encodes a
  /// control option without array scratch.
  @discardableResult
  public mutating func write(_ encode: (inout PacketWriter) -> Bool) -> Bool {
    var written = 0
    let ok = withUnsafeMutableBytes(of: &bytes) { raw in
      var writer = PacketWriter(raw)
      guard encode(&writer) else { return false }
      written = writer.count
      return true
    }
    guard ok else {
      count = 0
      return false
    }
    count = written
    return true
  }

  /// Run `body` over the meaningful octets where they lie. The copy inside
  /// this method is inline storage only; it exists because Swift's byte
  /// view of a value needs a stable mutable binding for the call.
  public func withBytes<R>(_ body: (PacketBytes) -> R) -> R {
    var copy = self
    return withUnsafeBytes(of: &copy.bytes) { raw in
      // Invariant: `count <= capacity`, whose inline storage is exactly
      // `raw.count` bytes. The view cannot escape because `body` is
      // nonescaping and the copied storage dies with this call.
      body(PacketBytes(UnsafeRawBufferPointer(rebasing: raw[0..<count])))
    }
  }
}

/// The kinds of fact a subflow reports to its session, each in a queue of
/// its own.
public enum MpSubflowEventKind: Int, Sendable {
  /// Mappings received whole, for the session's receive plane.
  case inbound = 0
  /// Options the session decodes itself: ADD_ADDR, REMOVE_ADDR, MP_PRIO,
  /// MP_FAIL and MP_FASTCLOSE, as they were on the wire.
  case control = 1
  case reset = 2
  case acknowledgment = 3
  /// Data ACKs for the session's send plane to check.
  case dataAck = 4
  /// Data sequence numbers of the mappings whose checksum failed.
  case checksumFailure = 5
}

/// How many events of each kind a queue holds.
public struct MpSubflowEventCapacity: Equatable, Sendable {
  public var inbound: Int
  public var control: Int
  public var resets: Int
  public var acknowledgments: Int
  public var dataAcks: Int
  public var checksumFailures: Int

  public init(
    inbound: Int, control: Int, resets: Int, acknowledgments: Int, dataAcks: Int,
    checksumFailures: Int
  ) {
    self.inbound = inbound
    self.control = control
    self.resets = resets
    self.acknowledgments = acknowledgments
    self.dataAcks = dataAcks
    self.checksumFailures = checksumFailures
  }

  public subscript(kind: MpSubflowEventKind) -> Int {
    get {
      switch kind {
      case .inbound: return inbound
      case .control: return control
      case .reset: return resets
      case .acknowledgment: return acknowledgments
      case .dataAck: return dataAcks
      case .checksumFailure: return checksumFailures
      }
    }
    set {
      switch kind {
      case .inbound: inbound = newValue
      case .control: control = newValue
      case .reset: resets = newValue
      case .acknowledgment: acknowledgments = newValue
      case .dataAck: dataAcks = newValue
      case .checksumFailure: checksumFailures = newValue
      }
    }
  }
}

/// The facts an MPTCP subflow has learned from its input and its session
/// has not yet taken: the session reads them after the subflow's input,
/// each kind in the order it arrived.
///
/// Allocation-free (decision NET-036). All state lives in words the owner
/// supplies, sized by `storageWords(_:)`: one ring per kind, so a burst of
/// one kind never displaces another. A full ring refuses an event and
/// changes nothing; the owner moves the queue into larger storage with
/// `move(into:)` or answers the refusal. Every operation costs the same
/// whatever the queue holds. Copies of this value name the same storage.
///
/// Storage layout, in 64-bit words:
///   three words per kind (capacity, head slot, count), kinds in the
///   order of `MpSubflowEventKind`; then each kind's slots in the same
///   order. A mapping is two words (the data sequence number; the subflow
///   sequence number in the high half, DATA_FIN in bit 16 and the length
///   below it); a control option is six (subtype in the low byte and the
///   body length in the next; then the body's bytes); every other event is
///   one word.
public struct MpSubflowEvents {
  private let words: UnsafeMutableBufferPointer<UInt64>

  private static let kinds = 6
  private static let header = kinds * 3
  private static let controlWords = 6

  /// The longest body of a control option: what a TCP option holds after
  /// its kind and length.
  public static var controlBodyLimit: Int { 38 }
  /// The most events of one kind a queue can be formatted for.
  public static var capacityLimit: Int { 1 << 32 }

  private static func width(_ kind: Int) -> Int {
    kind == MpSubflowEventKind.inbound.rawValue
      ? 2 : kind == MpSubflowEventKind.control.rawValue ? controlWords : 1
  }

  private static func capacity(_ capacity: MpSubflowEventCapacity, _ kind: Int) -> Int {
    // Invariant: `kind` is one of the six raw values at every call.
    capacity[MpSubflowEventKind(rawValue: kind)!]
  }

  /// Words of storage a queue of `capacity` needs; nil when a kind's
  /// capacity is outside 1...capacityLimit.
  public static func storageWords(_ capacity: MpSubflowEventCapacity) -> Int? {
    var total = header
    var kind = 0
    while kind < kinds {
      let events = Self.capacity(capacity, kind)
      guard events >= 1, events <= capacityLimit else { return nil }
      total += events * width(kind)
      kind += 1
    }
    return total
  }

  /// Format `storage` as an empty queue. Nil when the storage is shorter
  /// than `storageWords(_:)`.
  public init?(
    formatting storage: UnsafeMutableBufferPointer<UInt64>, _ capacity: MpSubflowEventCapacity
  ) {
    guard let needed = Self.storageWords(capacity), storage.count >= needed else { return nil }
    words = storage
    // Invariant: `needed <= storage.count`, and the header is its first
    // words; no slot is read before it is written.
    var kind = 0
    while kind < Self.kinds {
      words[kind * 3] = UInt64(Self.capacity(capacity, kind))
      words[kind * 3 + 1] = 0
      words[kind * 3 + 2] = 0
      kind += 1
    }
  }

  /// Attach to storage a queue was formatted in. Nil when the header does
  /// not describe a queue that fits the storage.
  public init?(attaching storage: UnsafeMutableBufferPointer<UInt64>) {
    guard storage.count >= Self.header else { return nil }
    var total = Self.header
    var kind = 0
    while kind < Self.kinds {
      let events = storage[kind * 3]
      guard events >= 1, events <= UInt64(Self.capacityLimit), storage[kind * 3 + 1] < events,
        storage[kind * 3 + 2] <= events
      else { return nil }
      total += Int(events) * Self.width(kind)
      kind += 1
    }
    guard storage.count >= total else { return nil }
    words = storage
  }

  /// How many events of each kind the queue holds when full.
  public var capacity: MpSubflowEventCapacity {
    var out = MpSubflowEventCapacity(
      inbound: 0, control: 0, resets: 0, acknowledgments: 0, dataAcks: 0, checksumFailures: 0)
    var kind = 0
    while kind < Self.kinds {
      out[MpSubflowEventKind(rawValue: kind)!] = Int(words[kind * 3])
      kind += 1
    }
    return out
  }

  public func count(_ kind: MpSubflowEventKind) -> Int { Int(words[kind.rawValue * 3 + 2]) }
  public func isEmpty(_ kind: MpSubflowEventKind) -> Bool { words[kind.rawValue * 3 + 2] == 0 }
  public func isFull(_ kind: MpSubflowEventKind) -> Bool {
    words[kind.rawValue * 3 + 2] == words[kind.rawValue * 3]
  }

  /// No event of any kind is held.
  public var isEmpty: Bool {
    var kind = 0
    while kind < Self.kinds {
      if words[kind * 3 + 2] != 0 { return false }
      kind += 1
    }
    return true
  }

  /// Forget the events of `kind`.
  public func removeAll(_ kind: MpSubflowEventKind) {
    words[kind.rawValue * 3 + 1] = 0
    words[kind.rawValue * 3 + 2] = 0
  }

  /// Forget every event.
  public func removeAll() {
    var kind = 0
    while kind < Self.kinds {
      words[kind * 3 + 1] = 0
      words[kind * 3 + 2] = 0
      kind += 1
    }
  }

  /// The first word of the slots of `kind`.
  private func region(_ kind: Int) -> Int {
    var at = Self.header
    var before = 0
    while before < kind {
      at += Int(words[before * 3]) * Self.width(before)
      before += 1
    }
    return at
  }

  /// The word index of the slot a new event of `kind` takes, counted in;
  /// nil when the ring is full. The slot lies inside the storage the
  /// header was checked against.
  private func push(_ kind: MpSubflowEventKind) -> Int? {
    let at = kind.rawValue * 3
    let capacity = words[at]
    let count = words[at + 2]
    guard count < capacity else { return nil }
    var slot = words[at + 1] + count
    if slot >= capacity { slot -= capacity }
    words[at + 2] = count + 1
    return region(kind.rawValue) + Int(slot) * Self.width(kind.rawValue)
  }

  /// The word index of the oldest event of `kind`; nil when there is none.
  private func first(_ kind: MpSubflowEventKind) -> Int? {
    let at = kind.rawValue * 3
    guard words[at + 2] != 0 else { return nil }
    return region(kind.rawValue) + Int(words[at + 1]) * Self.width(kind.rawValue)
  }

  /// Drop the oldest event of `kind`, which the caller has just read.
  private func pop(_ kind: MpSubflowEventKind) {
    let at = kind.rawValue * 3
    words[at + 1] = words[at + 1] + 1 == words[at] ? 0 : words[at + 1] + 1
    words[at + 2] -= 1
  }

  private static let finBit: UInt64 = 1 << 16

  /// False, changing nothing, when no mapping slot is free.
  public func append(_ mapping: MpInboundMapping) -> Bool {
    guard let at = push(.inbound) else { return false }
    words[at] = mapping.dsn
    words[at + 1] =
      UInt64(mapping.ssn) << 32 | (mapping.fin ? Self.finBit : 0) | UInt64(mapping.length)
    return true
  }

  private func inbound(_ at: Int) -> MpInboundMapping {
    let packed = words[at + 1]
    return MpInboundMapping(
      dsn: words[at], ssn: UInt32(truncatingIfNeeded: packed >> 32),
      length: UInt16(truncatingIfNeeded: packed), fin: packed & Self.finBit != 0)
  }

  /// The oldest mapping, still queued. Session flow control uses this to
  /// admit a complete mapping only when its bytes fit the receive plane.
  public func peekInbound() -> MpInboundMapping? {
    guard let at = first(.inbound) else { return nil }
    return inbound(at)
  }

  /// The oldest mapping, removed.
  public func takeInbound() -> MpInboundMapping? {
    guard let at = first(.inbound) else { return nil }
    let mapping = inbound(at)
    pop(.inbound)
    return mapping
  }

  /// Hold the body of a control option of `subtype` as it was on the wire.
  /// False, changing nothing, when no slot is free or the body is longer
  /// than `controlBodyLimit`.
  public func appendControl(subtype: UInt8, body: PacketBytes) -> Bool {
    guard body.count <= Self.controlBodyLimit, let at = push(.control) else { return false }
    words[at] = UInt64(subtype) | UInt64(body.count) << 8
    var word = 1
    var index = 0
    while word < Self.controlWords {
      var packed: UInt64 = 0
      var shift: UInt64 = 0
      while shift < 64, index < body.count {
        packed |= UInt64(body[index]) << shift
        shift += 8
        index += 1
      }
      words[at + word] = packed
      word += 1
    }
    return true
  }

  /// The oldest control option in inline form, removed. This is the kernel
  /// composition surface: the body leaves the packed owner words exactly
  /// once, in fixed inline storage, with no array or writer scratch.
  public func takeControl() -> (subtype: UInt8, body: MpControlBody)? {
    guard let at = first(.control) else { return nil }
    let length = Int(truncatingIfNeeded: words[at] >> 8 & 0xff)
    var body = MpControlBody()
    var index = 0
    while index < length {
      // Invariant: an appended control body was checked against
      // `controlBodyLimit`, which is `MpControlBody.capacity`.
      precondition(body.append(UInt8(
        truncatingIfNeeded: words[at + 1 + index / 8] >> UInt64(index % 8 * 8))))
      index += 1
    }
    pop(.control)
    return (UInt8(truncatingIfNeeded: words[at]), body)
  }

  /// The oldest control option, removed: its subtype, and its body written
  /// to `body`. Nil, changing nothing, when there is none or `body` has no
  /// room for it. This writer-shaped form is a compatibility adapter over
  /// the fixed inline primitive.
  public func takeControl(into body: inout PacketWriter) -> UInt8? {
    guard let at = first(.control) else { return nil }
    let length = Int(truncatingIfNeeded: words[at] >> 8 & 0xff)
    guard body.remaining >= length else { return nil }
    var index = 0
    while index < length {
      _ = body.append(UInt8(truncatingIfNeeded: words[at + 1 + index / 8] >> UInt64(index % 8 * 8)))
      index += 1
    }
    pop(.control)
    return UInt8(truncatingIfNeeded: words[at])
  }

  /// False, changing nothing, when no reset slot is free.
  public func append(_ reset: MpSubflowReset) -> Bool {
    guard let at = push(.reset) else { return false }
    words[at] = UInt64(reset.reason) | (reset.transient ? 1 << 8 : 0)
    return true
  }

  /// The oldest reset, removed.
  public func takeReset() -> MpSubflowReset? {
    guard let at = first(.reset) else { return nil }
    pop(.reset)
    return MpSubflowReset(
      transient: words[at] & 1 << 8 != 0, reason: UInt8(truncatingIfNeeded: words[at]))
  }

  /// False, changing nothing, when no acknowledgment slot is free.
  public func append(_ fact: MpAcknowledgmentFact) -> Bool {
    guard let at = push(.acknowledgment) else { return false }
    words[at] = (fact.hasDataAck ? 1 : 0) | (fact.forData ? 2 : 0)
    return true
  }

  /// The oldest acknowledgment fact, removed.
  public func takeAcknowledgment() -> MpAcknowledgmentFact? {
    guard let at = first(.acknowledgment) else { return nil }
    pop(.acknowledgment)
    return MpAcknowledgmentFact(hasDataAck: words[at] & 1 != 0, forData: words[at] & 2 != 0)
  }

  /// Hold a Data ACK the peer sent. False, changing nothing, when no slot
  /// is free.
  public func appendDataAck(_ value: UInt64) -> Bool {
    guard let at = push(.dataAck) else { return false }
    words[at] = value
    return true
  }

  /// The oldest Data ACK, removed.
  public func takeDataAck() -> UInt64? {
    guard let at = first(.dataAck) else { return nil }
    pop(.dataAck)
    return words[at]
  }

  /// Hold the data sequence number of a mapping whose checksum failed.
  /// False, changing nothing, when no slot is free.
  public func appendChecksumFailure(_ dsn: UInt64) -> Bool {
    guard let at = push(.checksumFailure) else { return false }
    words[at] = dsn
    return true
  }

  /// The oldest checksum failure, removed.
  public func takeChecksumFailure() -> UInt64? {
    guard let at = first(.checksumFailure) else { return nil }
    pop(.checksumFailure)
    return words[at]
  }

  /// Copy every event into `other`, each kind in order, leaving this queue
  /// as it is. False, leaving `other` empty, when a kind does not fit.
  public func move(into other: MpSubflowEvents) -> Bool {
    other.removeAll()
    var kind = 0
    while kind < Self.kinds {
      guard other.words[kind * 3] >= words[kind * 3 + 2] else { return false }
      kind += 1
    }
    kind = 0
    while kind < Self.kinds {
      let width = Self.width(kind)
      let from = region(kind)
      let to = other.region(kind)
      let capacity = Int(words[kind * 3])
      let count = Int(words[kind * 3 + 2])
      var slot = Int(words[kind * 3 + 1])
      var index = 0
      while index < count {
        var word = 0
        while word < width {
          // Invariant: `slot < capacity` and `index < count <=
          // other.capacity`, so both slots lie in their regions.
          other.words[to + index * width + word] = words[from + slot * width + word]
          word += 1
        }
        slot = slot + 1 == capacity ? 0 : slot + 1
        index += 1
      }
      other.words[kind * 3 + 2] = UInt64(count)
      kind += 1
    }
    return true
  }
}
