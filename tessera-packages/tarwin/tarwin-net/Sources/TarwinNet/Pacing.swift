import TarwinNetIPv6
// Each flow contributes only its FIFO head. The finish tag is local to
// the interface, in bytes of service; after an idle period a flow starts
// at the current virtual time instead of banking credit.
public struct FlowHead: Equatable {
  public let notBefore: UInt64
  public let background: Bool
  public let finish: UInt64
  public let ordinal: UInt64

  public init(notBefore: UInt64, background: Bool, finish: UInt64, ordinal: UInt64) {
    self.notBefore = notBefore
    self.background = background
    self.finish = finish
    self.ordinal = ordinal
  }
}

public func flowFinish(_ last: UInt64, _ virtualTime: UInt64, _ bytes: UInt32) -> UInt64 {
  let start = last > virtualTime ? last : virtualTime
  if UInt64(bytes) > 0xffff_ffff_ffff_ffff - start { return 0xffff_ffff_ffff_ffff }
  return start + UInt64(bytes)
}

/// The index of the head to transmit next, or -1 when none may depart yet.
public func nextFlow(_ heads: UnsafeBufferPointer<FlowHead>, _ now: UInt64, _ congested: Bool) -> Int {
  var best: Int = -1
  for i in 0..<heads.count {
    let head = heads[i]
    if head.notBefore > now { continue }
    if best >= 0 {
      let old = heads[best]
      if congested && old.background != head.background {
        if head.background { continue }
      } else if head.finish > old.finish
        || (head.finish == old.finish && head.ordinal >= old.ordinal)
      {
        continue
      }
    }
    best = Int(i)
  }
  return best
}

/// Per-flow departure-time pacing (COMPOSITION.md §3): the congestion
/// control law owns the rate; this mechanism turns it into per-packet
/// `notBefore` values for the interface queue. No credit banking — after a
/// quiet spell the flow restarts at `now` instead of bursting.
public struct FlowPacer: Equatable, Sendable {
  /// Bytes per second. Zero is disarmed: schedule() then returns `now`,
  /// placing no pacing constraint — the queue's fairness still applies.
  public private(set) var rate: UInt64
  /// The departure time the next packet would carry if the flow never idles.
  private var next: UInt64 = 0

  public init(rate: UInt64 = 0) { self.rate = rate }

  public mutating func setRate(_ bytesPerSecond: UInt64) { rate = bytesPerSecond }

  /// The `notBefore` for a packet of `bytes` at time `now` (monotonic ns).
  /// Saturating arithmetic: an absurdly small rate delays at most to the
  /// clock ceiling rather than wrapping into the past.
  public mutating func schedule(bytes: UInt32, now: UInt64) -> UInt64 {
    let answer = pacedSchedule(rate: rate, next: next, bytes: bytes, now: now)
    next = answer.next
    return answer.departure
  }
}

/// The arithmetic of `FlowPacer.schedule` over state stored anywhere. A
/// disarmed pacer or an empty packet changes nothing, exactly as the inline
/// pacer does.
private func pacedSchedule(
  rate: UInt64, next: UInt64, bytes: UInt32, now: UInt64
) -> (departure: UInt64, next: UInt64) {
  guard rate > 0, bytes > 0 else { return (now, next) }
  let depart = max(now, next)
  let gap = UInt64(bytes) &* 1_000_000_000 / rate
  return (depart, depart > .max - gap ? .max : depart + gap)
}

/// Per-flow pacers in owner-supplied storage (decision NET-084). The keyed
/// index is a `WordMap`, so setting a rate, scheduling a packet and removing
/// a flow cost the same however many unrelated flows have state. A full
/// table refuses new state rather than allocating or evicting silently: the
/// owning composition either sizes the table for the flows it can carry or
/// moves it into larger storage. Copies of this value name the same storage.
///
/// Each key has two value words: its rate in bytes per second and the next
/// departure its flow would use if it never idled. Key zero is valid state;
/// the index's occupancy bit, not the key's value, says whether it is held.
public struct FlowPacerTable {
  private let map: WordMap

  /// The largest capacity one table can be formatted with.
  public static var capacityLimit: Int { WordMap.capacityLimit }

  /// Words of storage a table of `capacity` flows needs; nil when capacity
  /// is outside `1...capacityLimit`.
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
  public func contains(_ key: UInt64) -> Bool { map.contains(key) }

  /// Add a disarmed flow. Adding an existing one succeeds without resetting
  /// its pacing state; false, changing nothing, means the table is full.
  @discardableResult
  public func insert(_ key: UInt64) -> Bool {
    if map.contains(key) { return true }
    return map.insert(key) != nil
  }

  /// Remove one flow's state. False when it was absent.
  @discardableResult
  public func remove(_ key: UInt64) -> Bool { map.remove(key) }

  /// The rate of a flow present in the table.
  public func rate(of key: UInt64) -> UInt64? {
    guard let position = map.position(of: key) else { return nil }
    return map[position, 0]
  }

  /// Set the rate of a flow already present. False when it is absent; the
  /// caller decides whether absence means insertion or no pacing state.
  @discardableResult
  public func setRate(_ key: UInt64, bytesPerSecond: UInt64) -> Bool {
    guard let position = map.position(of: key) else { return false }
    map[position, 0] = bytesPerSecond
    return true
  }

  /// The `notBefore` of one packet on a present flow, advancing exactly the
  /// state `FlowPacer.schedule` would. Nil means the flow is absent.
  public func schedule(_ key: UInt64, bytes: UInt32, now: UInt64) -> UInt64? {
    guard let position = map.position(of: key) else { return nil }
    let answer = pacedSchedule(
      rate: map[position, 0], next: map[position, 1], bytes: bytes, now: now)
    map[position, 1] = answer.next
    return answer.departure
  }

  /// Move every flow into `other`, which must be empty and hold at least
  /// `count`; false, changing nothing, otherwise. This table is empty
  /// afterwards.
  public func move(into other: FlowPacerTable) -> Bool {
    map.move(into: other.map)
  }
}

/// Congestion-control pacing rate in bytes per second: window over smoothed
/// RTT, the conversion every window-based law shares. Headroom policy (how
/// far above the exact rate the law allows) belongs to the control law, not
/// here. Zero RTT is meaningless input and yields zero (disarmed).
public func pacingRate(windowBytes: UInt64, srttNanos: UInt64) -> UInt64 {
  guard srttNanos > 0 else { return 0 }
  return windowBytes &* 1_000_000_000 / srttNanos
}

/// 5-tuple flow identity for fair queuing: a deterministic mixer over
/// family, addresses, ports and protocol. Collisions share a queue slot —
/// they degrade fairness between two flows, never correctness.
public func flowKey(
  source: NetAddress, destination: NetAddress, sourcePort: UInt16, destinationPort: UInt16,
  transportProtocol: UInt8
) -> UInt64 {
  var key = FlowKeyMixer(family: source.family)
  var at = 0
  while at < source.count {
    key.absorb(source[at])
    at += 1
  }
  at = 0
  while at < destination.count {
    key.absorb(destination[at])
    at += 1
  }
  return key.finish(
    sourcePort: sourcePort, destinationPort: destinationPort, transportProtocol: transportProtocol)
}

/// The mixer behind `flowKey`: address bytes in order, then ports and
/// protocol.
struct FlowKeyMixer {
  private var acc: UInt64

  init(family: IpFamily) { acc = family == .v4 ? 4 : 6 }

  private static func mix(_ z: UInt64) -> UInt64 {
    var x = z &+ 0x9e37_79b9_7f4a_7c15
    x = (x ^ (x >> 30)) &* 0xbf58_476d_1ce4_e5b9
    x = (x ^ (x >> 27)) &* 0x94d0_49bb_1331_11eb
    return x ^ (x >> 31)
  }

  mutating func absorb(_ byte: UInt8) { acc = Self.mix(acc &+ UInt64(byte)) }

  mutating func finish(sourcePort: UInt16, destinationPort: UInt16, transportProtocol: UInt8)
    -> UInt64
  {
    acc = Self.mix(acc &+ UInt64(sourcePort) &<< 16 &+ UInt64(destinationPort))
    acc = Self.mix(acc &+ UInt64(transportProtocol))
    return acc == 0 ? 1 : acc
  }
}
