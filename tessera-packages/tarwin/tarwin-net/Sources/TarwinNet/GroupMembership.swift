import TarwinNetIPv6
/// IGMPv3 (RFC 3376) / MLDv2 (RFC 3810) host membership state for one
/// interface generation, with the older-version compatibility both
/// documents require: IGMPv1 (RFC 1112), IGMPv2 (RFC 2236) and MLDv1
/// (RFC 2710). Endpoints join groups on sockets; this table is the
/// interface's single copy of what the host has joined, and it owns the
/// wire obligations: state-change reports on join and leave with their
/// robustness retransmissions, randomly delayed answers to general, group
/// and group-and-source queries, and, while an older querier is present,
/// that version's reports, leaves and report suppression.
///
/// Endpoints join a group from any source (LibTessera §15 has no source
/// filter), so every joined group's filter is EXCLUDE of nothing and every
/// other group's is INCLUDE of nothing.
///
/// Times are nanoseconds on the caller's monotonic clock. Produced packets
/// are complete IP datagrams carrying the Router Alert option; the
/// interface transmit path frames them.
///
/// Allocation-free (decisions NET-036, NET-052). All state lives in words
/// the owner supplies, sized by `storageWords(capacity:sources:)`. Copies of
/// this value name the same storage. Each packet is written into a buffer
/// the caller lends for the call (`packetBytes(_:)` bytes) and handed to the
/// caller's `emit` while the call runs.
///
/// Storage layout, in 64-bit words: a header, one record per group slot,
/// the group index (chain heads by address hash), one record per source
/// slot, the source index, and a `TimerHeap` holding one deadline per group
/// that owes something and one for the answer to a general query.

/// The protocol version a host speaks on a link.
public enum GroupVersion: Equatable, Sendable {
  /// IGMPv1: reports only, no leave message.
  case v1
  /// IGMPv2 or MLDv1: per-group reports, suppression, leave/done.
  case v2
  /// IGMPv3 or MLDv2: record reports to the all-routers report address.
  case v3
}

/// What a packet the table hands out says.
public enum GroupMessage: Equatable, Sendable {
  /// A report the interface must transmit.
  case report
  /// The host stopped listening to a group: an IGMPv2 leave, an MLDv1
  /// done, or a change-to-include-nothing report.
  case leave
}

public enum GroupJoin: Equatable, Sendable {
  /// The group was joined now.
  case joined
  /// The group was already joined; nothing changed.
  case held
  /// Not a multicast address of the table's family.
  case invalid
  /// Every group slot holds a joined group; nothing changed.
  case full
}

public struct GroupMembershipTable {
  private let words: UnsafeMutableBufferPointer<UInt64>
  private let timers: TimerHeap
  public let family: IpFamily
  public let capacity: Int
  /// Sources all pending group-and-source answers can record together.
  public let sourceCapacity: Int
  private let buckets: Int
  private let sourceBuckets: Int

  // Header words.
  private static let header = 24
  private static let hFamily = 0, hCapacity = 1, hSources = 2, hSeed = 3
  private static let hJoined = 4, hDeparting = 5
  private static let hJoinedHead = 6, hJoinedTail = 7, hDepartHead = 8, hDepartTail = 9
  private static let hFreeGroup = 10, hFreeSource = 11, hFlags = 12
  private static let hGeneral = 13, hOlderUntil = 14, hOldestUntil = 15
  private static let hRobustness = 16, hInterval = 17, hSourceHigh = 18, hSourceLow = 19
  private static let hOutHead = 20, hOutTail = 21, hSourcesHeld = 22
  private static let generalSet: UInt64 = 1, olderSet: UInt64 = 2, oldestSet: UInt64 = 4

  // Group record words.
  private static let groupWords = 17
  private static let gState = 0, gHigh = 1, gLow = 2, gHash = 3, gPrev = 4, gNext = 5
  private static let gPending = 6, gRepeat = 7, gSourceHead = 13, gSourceTail = 14
  private static let gSourceCount = 15, gOut = 16
  private static let repeatLimit = 6
  // State word: the low two bits say free, joined or departing.
  private static let free: UInt64 = 0, joined: UInt64 = 1, departing: UInt64 = 2
  private static let stateMask: UInt64 = 3
  /// We transmitted the most recent report heard for the group (older
  /// versions only).
  private static let lastReporter: UInt64 = 1 << 8
  private static let pendingSet: UInt64 = 1 << 9
  // What a timer pass owes for the group, cleared before the pass returns.
  private static let onOut: UInt64 = 1 << 10
  private static let wholeOwed: UInt64 = 1 << 11
  private static let sourcesOwed: UInt64 = 1 << 12
  private static let changeShift: UInt64 = 16, leaveShift: UInt64 = 20, repeatShift: UInt64 = 24
  private static let passMask: UInt64 = onOut | wholeOwed | sourcesOwed | 0xff << changeShift

  // Source record words.
  private static let sourceWords = 5
  private static let sHigh = 0, sLow = 1, sOwner = 2, sNext = 3, sHash = 4

  /// Interval within which a state-change report is repeated.
  private static let unsolicitedInterval: UInt64 = 1_000_000_000
  /// Most sources one pending group-and-source response records; beyond it
  /// the response covers the whole group, which answers every source.
  private static let sourceLimit = 1024
  private static let defaultInterval: UInt64 = 125_000_000_000

  /// The largest number of group slots and source slots a table can hold.
  public static var capacityLimit: Int { 1 << 24 }

  /// Bytes of the buffer `join`, `leave` and `timer` write each packet
  /// into: the datagram size every link of the family must pass.
  public static func packetBytes(_ family: IpFamily) -> Int { family == .v4 ? 576 : 1280 }

  private static func slots(for capacity: Int) -> Int {
    guard capacity > 0 else { return 0 }
    var slots = 4
    while slots < capacity * 2 { slots <<= 1 }
    return slots
  }

  /// Words of storage a table of `capacity` groups and `sources` recorded
  /// sources needs; nil for a capacity outside 1...capacityLimit or a source
  /// count outside 0...capacityLimit.
  public static func storageWords(capacity: Int, sources: Int) -> Int? {
    guard capacity >= 1, capacity <= capacityLimit, sources >= 0, sources <= capacityLimit,
      let heap = TimerHeap.storageWords(capacity: capacity + 1)
    else { return nil }
    return header + capacity * groupWords + slots(for: capacity) + sources * sourceWords
      + slots(for: sources) + heap
  }

  private static func timersAt(capacity: Int, sources: Int) -> Int {
    header + capacity * groupWords + slots(for: capacity) + sources * sourceWords
      + slots(for: sources)
  }

  /// Format `storage` as a table with nothing joined. `source` is the
  /// interface address reports carry: the primary IPv4 or the link-local
  /// IPv6 address. `seed` keys the indexes, so that addresses chosen by
  /// another node on the link do not gather in one chain; the owner draws
  /// it from its entropy source. Nil when the storage is too short or the
  /// source is of the other family.
  public init?(
    formatting storage: UnsafeMutableBufferPointer<UInt64>, family: IpFamily, source: NetAddress,
    capacity: Int, sources: Int, seed: UInt64
  ) {
    guard let needed = Self.storageWords(capacity: capacity, sources: sources),
      storage.count >= needed, source.family == family
    else { return nil }
    // Invariant: `needed <= storage.count`, so every word written is inside
    // the owner's storage.
    for i in 0..<needed { storage[i] = 0 }
    let at = Self.timersAt(capacity: capacity, sources: sources)
    guard
      let heap = TimerHeap(
        formatting: UnsafeMutableBufferPointer(rebasing: storage[at..<needed]),
        capacity: capacity + 1)
    else { return nil }
    words = storage
    timers = heap
    self.family = family
    self.capacity = capacity
    sourceCapacity = sources
    buckets = Self.slots(for: capacity)
    sourceBuckets = Self.slots(for: sources)
    words[Self.hFamily] = family == .v4 ? 4 : 6
    words[Self.hCapacity] = UInt64(capacity)
    words[Self.hSources] = UInt64(sources)
    words[Self.hSeed] = seed
    words[Self.hRobustness] = 2
    words[Self.hInterval] = Self.defaultInterval
    words[Self.hSourceHigh] = source.high
    words[Self.hSourceLow] = source.low
    chainFree()
  }

  /// Use `storage` a table was formatted in. Nil when its header does not
  /// describe a table that fits the storage.
  public init?(attaching storage: UnsafeMutableBufferPointer<UInt64>) {
    guard storage.count >= Self.header,
      storage[Self.hFamily] == 4 || storage[Self.hFamily] == 6,
      storage[Self.hCapacity] <= UInt64(Self.capacityLimit),
      storage[Self.hSources] <= UInt64(Self.capacityLimit)
    else { return nil }
    let capacity = Int(storage[Self.hCapacity])
    let sources = Int(storage[Self.hSources])
    guard let needed = Self.storageWords(capacity: capacity, sources: sources),
      storage.count >= needed
    else { return nil }
    let at = Self.timersAt(capacity: capacity, sources: sources)
    guard
      let heap = TimerHeap(attaching: UnsafeMutableBufferPointer(rebasing: storage[at..<needed])),
      heap.capacity == capacity + 1
    else { return nil }
    words = storage
    timers = heap
    family = storage[Self.hFamily] == 4 ? .v4 : .v6
    self.capacity = capacity
    sourceCapacity = sources
    buckets = Self.slots(for: capacity)
    sourceBuckets = Self.slots(for: sources)
  }

  /// List every group and source slot as free.
  private func chainFree() {
    var slot = capacity
    while slot > 0 {
      slot -= 1
      words[group(slot) + Self.gNext] = words[Self.hFreeGroup]
      words[Self.hFreeGroup] = UInt64(slot + 1)
    }
    slot = sourceCapacity
    while slot > 0 {
      slot -= 1
      words[source(slot) + Self.sNext] = words[Self.hFreeSource]
      words[Self.hFreeSource] = UInt64(slot + 1)
    }
  }

  // Invariant for every accessor below: group slots are below `capacity`,
  // source slots below `sourceCapacity` and buckets below their counts, and
  // both initializers proved the storage holds all of them.
  private func group(_ slot: Int) -> Int { Self.header + slot * Self.groupWords }
  private var bucketsAt: Int { Self.header + capacity * Self.groupWords }
  private var sourcesAt: Int { bucketsAt + buckets }
  private func source(_ slot: Int) -> Int { sourcesAt + slot * Self.sourceWords }
  private var sourceBucketsAt: Int { sourcesAt + sourceCapacity * Self.sourceWords }

  private static func mix(_ value: UInt64) -> UInt64 {
    var x = value &+ 0x9e37_79b9_7f4a_7c15
    x = (x ^ (x >> 30)) &* 0xbf58_476d_1ce4_e5b9
    x = (x ^ (x >> 27)) &* 0x94d0_49bb_1331_11eb
    return x ^ (x >> 31)
  }
  private func hash(_ address: NetAddress) -> UInt64 {
    Self.mix(Self.mix(address.high ^ words[Self.hSeed]) ^ address.low)
  }
  private func bucket(_ address: NetAddress) -> Int {
    bucketsAt + Int(hash(address) & UInt64(buckets - 1))
  }
  private func sourceBucket(_ address: NetAddress, owner: Int) -> Int {
    sourceBucketsAt + Int(Self.mix(hash(address) ^ UInt64(owner)) & UInt64(sourceBuckets - 1))
  }

  private func address(_ slot: Int) -> NetAddress {
    let g = group(slot)
    return family == .v4
      ? NetAddress(v4: UInt32(truncatingIfNeeded: words[g + Self.gHigh] >> 32))
      : NetAddress(v6High: words[g + Self.gHigh], low: words[g + Self.gLow])
  }
  private func state(_ slot: Int) -> UInt64 { words[group(slot) + Self.gState] & Self.stateMask }
  private func has(_ slot: Int, _ flag: UInt64) -> Bool {
    words[group(slot) + Self.gState] & flag != 0
  }
  private func set(_ slot: Int, _ flag: UInt64, _ on: Bool) {
    if on { words[group(slot) + Self.gState] |= flag } else {
      words[group(slot) + Self.gState] &= ~flag
    }
  }
  private func counter(_ slot: Int, _ shift: UInt64) -> Int {
    Int(words[group(slot) + Self.gState] >> shift & 15)
  }
  private func setCounter(_ slot: Int, _ shift: UInt64, _ value: Int) {
    let g = group(slot)
    words[g + Self.gState] = words[g + Self.gState] & ~(15 << shift) | UInt64(value & 15) << shift
  }

  // MARK: slots, lists and the index

  /// The slot holding `address`, joined or departing.
  private func find(_ address: NetAddress) -> Int? {
    var held = words[bucket(address)]
    while held != 0 {
      let g = group(Int(held) - 1)
      if words[g + Self.gHigh] == address.high, words[g + Self.gLow] == address.low {
        return Int(held) - 1
      }
      held = words[g + Self.gHash]
    }
    return nil
  }

  /// Append `slot` to the joined or the departing list.
  private func link(_ slot: Int, departing: Bool) {
    let head = departing ? Self.hDepartHead : Self.hJoinedHead
    let tail = departing ? Self.hDepartTail : Self.hJoinedTail
    let g = group(slot)
    words[g + Self.gPrev] = words[tail]
    words[g + Self.gNext] = 0
    if words[tail] != 0 { words[group(Int(words[tail]) - 1) + Self.gNext] = UInt64(slot + 1) } else {
      words[head] = UInt64(slot + 1)
    }
    words[tail] = UInt64(slot + 1)
    words[departing ? Self.hDeparting : Self.hJoined] += 1
  }

  private func unlink(_ slot: Int, departing: Bool) {
    let head = departing ? Self.hDepartHead : Self.hJoinedHead
    let tail = departing ? Self.hDepartTail : Self.hJoinedTail
    let g = group(slot)
    let prev = words[g + Self.gPrev]
    let next = words[g + Self.gNext]
    if prev != 0 { words[group(Int(prev) - 1) + Self.gNext] = next } else { words[head] = next }
    if next != 0 { words[group(Int(next) - 1) + Self.gPrev] = prev } else { words[tail] = prev }
    words[departing ? Self.hDeparting : Self.hJoined] -= 1
  }

  /// A slot for `address`, off both lists, with nothing owed. When no slot
  /// is free the group that left longest ago gives up its remaining
  /// repeats. Nil when every slot holds a joined group.
  private func claim(_ address: NetAddress) -> Int? {
    if words[Self.hFreeGroup] == 0, words[Self.hDepartHead] != 0 {
      release(Int(words[Self.hDepartHead]) - 1)
    }
    guard words[Self.hFreeGroup] != 0 else { return nil }
    let slot = Int(words[Self.hFreeGroup]) - 1
    let g = group(slot)
    words[Self.hFreeGroup] = words[g + Self.gNext]
    for i in 0..<Self.groupWords { words[g + i] = 0 }
    words[g + Self.gHigh] = address.high
    words[g + Self.gLow] = address.low
    let b = bucket(address)
    words[g + Self.gHash] = words[b]
    words[b] = UInt64(slot + 1)
    return slot
  }

  /// Give a joined or departing slot back, with everything it owed.
  private func release(_ slot: Int) {
    let g = group(slot)
    dropSources(slot)
    timers.disarm(UInt64(slot))
    unlink(slot, departing: state(slot) == Self.departing)
    var at = bucket(address(slot))
    while words[at] != UInt64(slot + 1) { at = group(Int(words[at]) - 1) + Self.gHash }
    words[at] = words[g + Self.gHash]
    words[g + Self.gState] = Self.free
    words[g + Self.gNext] = words[Self.hFreeGroup]
    words[Self.hFreeGroup] = UInt64(slot + 1)
  }

  // MARK: deadlines

  private static func after(_ now: UInt64, _ delay: UInt64) -> UInt64 {
    let sum = now.addingReportingOverflow(delay)
    return sum.overflow ? UInt64.max : sum.partialValue
  }

  private func pushRepeat(_ slot: Int, _ deadline: UInt64) {
    let count = counter(slot, Self.repeatShift)
    guard count < Self.repeatLimit else { return }
    words[group(slot) + Self.gRepeat + count] = deadline
    setCounter(slot, Self.repeatShift, count + 1)
  }

  private func popRepeat(_ slot: Int) {
    let count = counter(slot, Self.repeatShift)
    let g = group(slot) + Self.gRepeat
    var i = 1
    while i < count {
      words[g + i - 1] = words[g + i]
      i += 1
    }
    setCounter(slot, Self.repeatShift, count - 1)
  }

  /// Keep the slot's one timer at the earliest thing it owes.
  private func rearm(_ slot: Int) {
    let g = group(slot)
    var deadline: UInt64?
    if has(slot, Self.pendingSet) { deadline = words[g + Self.gPending] }
    if counter(slot, Self.repeatShift) > 0 {
      deadline = min(deadline ?? UInt64.max, words[g + Self.gRepeat])
    }
    if let deadline {
      // Invariant: the heap holds `capacity + 1` armings and ids are slots
      // or `capacity`, so arming never finds it full.
      _ = timers.arm(UInt64(slot), at: deadline)
    } else {
      timers.disarm(UInt64(slot))
    }
  }

  /// Schedule the robustness retransmissions of a state change, each a
  /// random interval after the one before.
  private func repeatChange(_ slot: Int, from now: UInt64, random: (UInt64) -> UInt64) {
    setCounter(slot, Self.repeatShift, 0)
    var deadline = now
    var remaining = robustness - 1
    while remaining > 0 {
      let delay = 1 + min(random(Self.unsolicitedInterval), Self.unsolicitedInterval - 1)
      deadline = Self.after(deadline, delay)
      pushRepeat(slot, deadline)
      remaining -= 1
    }
  }

  // MARK: recorded sources

  private func holdsSource(_ slot: Int, _ address: NetAddress) -> Bool {
    var held = words[sourceBucket(address, owner: slot)]
    while held != 0 {
      let s = source(Int(held) - 1)
      if words[s + Self.sOwner] == UInt64(slot + 1), words[s + Self.sHigh] == address.high,
        words[s + Self.sLow] == address.low
      {
        return true
      }
      held = words[s + Self.sHash]
    }
    return false
  }

  /// Record `address` for the slot's pending answer. False when the slot
  /// holds its limit or no source slot is free.
  private func addSource(_ slot: Int, _ address: NetAddress) -> Bool {
    // A table formatted without source slots has no source index to probe.
    guard sourceCapacity > 0 else { return false }
    if holdsSource(slot, address) { return true }
    let g = group(slot)
    guard words[g + Self.gSourceCount] < UInt64(Self.sourceLimit), words[Self.hFreeSource] != 0
    else { return false }
    let index = Int(words[Self.hFreeSource]) - 1
    let s = source(index)
    words[Self.hFreeSource] = words[s + Self.sNext]
    words[s + Self.sHigh] = address.high
    words[s + Self.sLow] = address.low
    words[s + Self.sOwner] = UInt64(slot + 1)
    words[s + Self.sNext] = 0
    let b = sourceBucket(address, owner: slot)
    words[s + Self.sHash] = words[b]
    words[b] = UInt64(index + 1)
    if words[g + Self.gSourceTail] != 0 {
      words[source(Int(words[g + Self.gSourceTail]) - 1) + Self.sNext] = UInt64(index + 1)
    } else {
      words[g + Self.gSourceHead] = UInt64(index + 1)
    }
    words[g + Self.gSourceTail] = UInt64(index + 1)
    words[g + Self.gSourceCount] += 1
    words[Self.hSourcesHeld] += 1
    return true
  }

  /// Forget the slot's recorded sources: its answer covers the whole group.
  private func dropSources(_ slot: Int) {
    let g = group(slot)
    var held = words[g + Self.gSourceHead]
    while held != 0 {
      let index = Int(held) - 1
      let s = source(index)
      let address =
        family == .v4
        ? NetAddress(v4: UInt32(truncatingIfNeeded: words[s + Self.sHigh] >> 32))
        : NetAddress(v6High: words[s + Self.sHigh], low: words[s + Self.sLow])
      var at = sourceBucket(address, owner: slot)
      while words[at] != held { at = source(Int(words[at]) - 1) + Self.sHash }
      words[at] = words[s + Self.sHash]
      held = words[s + Self.sNext]
      words[s + Self.sOwner] = 0
      words[s + Self.sNext] = words[Self.hFreeSource]
      words[Self.hFreeSource] = UInt64(index + 1)
      words[Self.hSourcesHeld] -= 1
    }
    words[g + Self.gSourceHead] = 0
    words[g + Self.gSourceTail] = 0
    words[g + Self.gSourceCount] = 0
  }

  /// Record the `count` addresses at `at` in `packet` for the slot's
  /// answer. When they do not all fit, the answer covers the whole group.
  private func addSources(_ slot: Int, _ packet: PacketBytes, at: Int, count: Int) {
    let width = family == .v4 ? 4 : 16
    var i = 0
    while i < count {
      // Invariant: the caller checked that `count` addresses lie in `packet`.
      guard let address = NetAddress(packet, at: at + i * width, family: family),
        addSource(slot, address)
      else {
        dropSources(slot)
        return
      }
      i += 1
    }
  }

  // MARK: state the owner reads

  /// Interface source address: primary IPv4 or link-local IPv6.
  public var source: NetAddress {
    family == .v4
      ? NetAddress(v4: UInt32(truncatingIfNeeded: words[Self.hSourceHigh] >> 32))
      : NetAddress(v6High: words[Self.hSourceHigh], low: words[Self.hSourceLow])
  }

  /// Replace the source address later reports carry. False for an address
  /// of the other family.
  @discardableResult
  public func setSource(_ address: NetAddress) -> Bool {
    guard address.family == family else { return false }
    words[Self.hSourceHigh] = address.high
    words[Self.hSourceLow] = address.low
    return true
  }

  /// Joined groups.
  public var count: Int { Int(words[Self.hJoined]) }
  public var isEmpty: Bool { words[Self.hJoined] == 0 }
  /// Groups left under version 3 whose change report is still repeated.
  public var departingCount: Int { Int(words[Self.hDeparting]) }
  /// Sources recorded for pending answers.
  public var sourcesHeld: Int { Int(words[Self.hSourcesHeld]) }
  /// How many times a state change is transmitted, from the querier.
  public var robustness: Int { Int(words[Self.hRobustness]) }

  public func isJoined(_ group: NetAddress) -> Bool {
    guard let slot = find(group) else { return false }
    return state(slot) == Self.joined
  }

  /// Joined group addresses, in join order.
  public func forEachGroup(_ body: (NetAddress) -> Void) {
    var held = words[Self.hJoinedHead]
    while held != 0 {
      body(address(Int(held) - 1))
      held = words[group(Int(held) - 1) + Self.gNext]
    }
  }

  /// Nothing joined, nothing owed and no older querier remembered: the
  /// table carries no state worth keeping.
  public func isIdle(at now: UInt64) -> Bool {
    words[Self.hJoined] == 0 && words[Self.hDeparting] == 0 && version(at: now) == .v3
  }

  /// The version spoken at `now`: the oldest whose querier is present.
  public func version(at now: UInt64) -> GroupVersion {
    if words[Self.hFlags] & Self.oldestSet != 0, now < words[Self.hOldestUntil] { return .v1 }
    if words[Self.hFlags] & Self.olderSet != 0, now < words[Self.hOlderUntil] { return .v2 }
    return .v3
  }

  /// The earliest time a report or a repeat is owed; nil when none is.
  public var nextDeadline: UInt64? { timers.nextDeadline() }

  /// Whether the group is ever named on the wire. The all-hosts and
  /// all-nodes groups and IPv6 groups of interface-local or reserved scope
  /// are joined without any message (RFC 3376 §5, RFC 3810 §6).
  private func reportable(_ group: NetAddress) -> Bool {
    if family == .v4 { return group != Self.allHosts4 }
    return group[1] & 0x0f >= 2 && group != Self.allNodes6
  }

  private static var allHosts4: NetAddress { NetAddress(v4: 0xe000_0001) }
  private static var allRouters4: NetAddress { NetAddress(v4: 0xe000_0002) }
  private static var reports4: NetAddress { NetAddress(v4: 0xe000_0016) }
  private static var allNodes6: NetAddress { NetAddress(v6High: 0xff02 << 48, low: 1) }
  private static var allRouters6: NetAddress { NetAddress(v6High: 0xff02 << 48, low: 2) }
  private static var reports6: NetAddress { NetAddress(v6High: 0xff02 << 48, low: 0x16) }

  // MARK: wire encoding

  /// One packet under construction in the caller's buffer.
  private struct Packet {
    let scratch: UnsafeMutableRawBufferPointer
    let family: IpFamily
    let source: NetAddress
    var writer: PacketWriter
    /// Where the IGMP or MLD message starts.
    var message = 0
    /// Group records written into a version 3 report.
    var records = 0
    var first: NetAddress

    init(_ scratch: UnsafeMutableRawBufferPointer, family: IpFamily, source: NetAddress) {
      precondition(
        scratch.count >= GroupMembershipTable.packetBytes(family))
      self.scratch = scratch
      self.family = family
      self.source = source
      writer = PacketWriter(scratch)
      first = source
    }

    private static func fold(_ sum: UInt32) -> UInt32 {
      var sum = sum
      while sum > 0xffff { sum = (sum >> 16) + (sum & 0xffff) }
      return sum
    }

    /// Start a datagram: an IPv4 header with TTL 1, protocol 2 and, for
    /// every version but the first, the Router Alert option; or an IPv6
    /// header with hop limit 1 and a Hop-by-Hop header carrying Router
    /// Alert for MLD, which routers require. Every write fits: the buffer
    /// holds the largest datagram the table builds.
    mutating func open(to destination: NetAddress, alert: Bool = true, tos: UInt8 = 0) {
      writer = PacketWriter(scratch)
      records = 0
      if family == .v4 {
        _ = writer.append(alert ? 0x46 : 0x45)
        _ = writer.append(tos)
        _ = writer.append(zeros: 6)
        _ = writer.append(1)
        _ = writer.append(2)
        _ = writer.append(zeros: 2)
        _ = writer.append(source)
        _ = writer.append(destination)
        if alert { _ = writer.append(long: 0x9404_0000) }
      } else {
        _ = writer.append(long: 0x6000_0000)
        _ = writer.append(zeros: 3)
        _ = writer.append(1)
        _ = writer.append(source)
        _ = writer.append(destination)
        _ = writer.append(long: 0x3a00_0502)
        _ = writer.append(long: 0x0000_0100)
      }
      message = writer.count
    }

    /// A message of an older version: type, zeros up to the group, group.
    mutating func older(_ type: UInt8, _ group: NetAddress) {
      _ = writer.append(type)
      _ = writer.append(zeros: family == .v4 ? 3 : 7)
      _ = writer.append(group)
    }

    /// The head of a version 3 report; `close` fills in the record count.
    mutating func reportHead() {
      _ = writer.append(family == .v4 ? 0x22 : 143)
      _ = writer.append(zeros: 7)
    }

    /// Fill in the lengths, the record count and the checksums.
    mutating func close(report: Bool) -> PacketBytes {
      let length = writer.count - message
      if report { writer.set(word: message + 6, UInt16(truncatingIfNeeded: records)) }
      if family == .v4 {
        writer.set(word: 2, UInt16(truncatingIfNeeded: writer.count))
        let sum = Self.fold(sumBytes(writer.written, message, length, 0))
        writer.set(word: message + 2, UInt16(truncatingIfNeeded: ~sum))
        let head = Self.fold(sumBytes(writer.written, 0, message, 0))
        writer.set(word: 10, UInt16(truncatingIfNeeded: ~head))
      } else {
        writer.set(word: 4, UInt16(truncatingIfNeeded: length + 8))
        let pseudo = Self.fold(sumBytes(writer.written, 8, 32, 0) + UInt32(length) + 58)
        let sum = Self.fold(sumBytes(writer.written, message, length, pseudo))
        writer.set(word: message + 2, UInt16(truncatingIfNeeded: ~sum))
      }
      return writer.written
    }
  }

  /// Most sources one record carries so that it fits a minimum-size link.
  private var sourcesPerRecord: Int { family == .v4 ? 128 : 64 }
  /// Record bytes one report carries: what fits beside the headers in a
  /// datagram every link of the family must pass (576 and 1280 bytes).
  private var recordBudget: Int { family == .v4 ? 576 - 24 - 8 : 1280 - 48 - 8 }

  /// Add one group record to the version 3 report being built, sending the
  /// report first when the record does not fit beside what it holds. The
  /// record names `sources` addresses starting at source slot `from`;
  /// returns the slot after the last one written.
  private func addRecord(
    _ packet: inout Packet, type: UInt8, group: NetAddress, from: UInt64 = 0, sources: Int = 0,
    emit: (GroupMessage, NetAddress, PacketBytes) -> Void
  ) -> UInt64 {
    let width = family == .v4 ? 4 : 16
    let size = 4 + width + sources * width
    if packet.records > 0, packet.writer.count - packet.message - 8 + size > recordBudget {
      flush(&packet, emit: emit)
    }
    if packet.records == 0 {
      packet.open(to: family == .v4 ? Self.reports4 : Self.reports6, tos: family == .v4 ? 0xc0 : 0)
      packet.reportHead()
      packet.first = group
    }
    _ = packet.writer.append(type)
    _ = packet.writer.append(0)
    _ = packet.writer.append(word: UInt16(truncatingIfNeeded: sources))
    _ = packet.writer.append(group)
    var held = from
    var left = sources
    while left > 0, held != 0 {
      let s = source(Int(held) - 1)
      _ = packet.writer.append(
        family == .v4
          ? NetAddress(v4: UInt32(truncatingIfNeeded: words[s + Self.sHigh] >> 32))
          : NetAddress(v6High: words[s + Self.sHigh], low: words[s + Self.sLow]))
      held = words[s + Self.sNext]
      left -= 1
    }
    packet.records += 1
    return held
  }

  /// Send the version 3 report being built, if it holds a record.
  private func flush(
    _ packet: inout Packet, as message: GroupMessage = .report,
    emit: (GroupMessage, NetAddress, PacketBytes) -> Void
  ) {
    guard packet.records > 0 else { return }
    emit(message, packet.first, packet.close(report: true))
    packet.records = 0
  }

  /// Send a report of an older version, addressed to the group itself.
  private func olderReport(
    _ packet: inout Packet, _ group: NetAddress, _ version: GroupVersion,
    emit: (GroupMessage, NetAddress, PacketBytes) -> Void
  ) {
    packet.open(to: group, alert: family == .v6 || version != .v1)
    packet.older(family == .v6 ? 131 : version == .v1 ? 0x12 : 0x16, group)
    emit(.report, group, packet.close(report: false))
  }

  // MARK: host operations

  /// Join a group. The first membership emits an unsolicited report and
  /// arms its retransmissions; repeated joins are idempotent.
  /// `random(bound)` must return a uniform value in [0, bound). `scratch`
  /// holds at least `packetBytes(family)` bytes.
  @discardableResult
  public func join(
    _ group: NetAddress, at now: UInt64, scratch: UnsafeMutableRawBufferPointer,
    random: (UInt64) -> UInt64, emit: (GroupMessage, NetAddress, PacketBytes) -> Void
  ) -> GroupJoin {
    guard group.family == family, group.isMulticast else { return .invalid }
    let slot: Int
    if let held = find(group) {
      guard state(held) == Self.departing else { return .held }
      // Joining again ends the repeats of the leave.
      unlink(held, departing: true)
      timers.disarm(UInt64(held))
      slot = held
    } else {
      guard let claimed = claim(group) else { return .full }
      slot = claimed
    }
    let version = version(at: now)
    words[self.group(slot) + Self.gState] = Self.joined | (version != .v3 ? Self.lastReporter : 0)
    link(slot, departing: false)
    guard reportable(group) else { return .joined }
    var packet = Packet(scratch, family: family, source: source)
    if version == .v3 {
      repeatChange(slot, from: now, random: random)
      rearm(slot)
      _ = addRecord(&packet, type: 4, group: group, emit: emit)
      flush(&packet, emit: emit)
    } else {
      // Older versions: one repeat, so one loss does not cost membership
      // until the next query.
      pushRepeat(slot, Self.after(now, Self.unsolicitedInterval))
      rearm(slot)
      olderReport(&packet, group, version, emit: emit)
    }
    return .joined
  }

  /// Leave a group. Version 3 reports the change and repeats it. Under an
  /// IGMPv2/MLDv1 querier the leave message is owed only when we were the
  /// last host to report, and IGMPv1 has none. False when the group was
  /// not joined.
  @discardableResult
  public func leave(
    _ group: NetAddress, at now: UInt64, scratch: UnsafeMutableRawBufferPointer,
    random: (UInt64) -> UInt64, emit: (GroupMessage, NetAddress, PacketBytes) -> Void
  ) -> Bool {
    guard let slot = find(group), state(slot) == Self.joined else { return false }
    let last = has(slot, Self.lastReporter)
    let version = version(at: now)
    guard reportable(group), version != .v1 else {
      release(slot)
      return true
    }
    var packet = Packet(scratch, family: family, source: source)
    if version == .v2 {
      release(slot)
      guard last else { return true }
      packet.open(to: family == .v4 ? Self.allRouters4 : Self.allRouters6)
      packet.older(family == .v4 ? 0x17 : 132, group)
      emit(.leave, group, packet.close(report: false))
      return true
    }
    dropSources(slot)
    unlink(slot, departing: false)
    words[self.group(slot) + Self.gState] = Self.departing
    link(slot, departing: true)
    repeatChange(slot, from: now, random: random)
    if counter(slot, Self.repeatShift) > 0 { rearm(slot) } else { release(slot) }
    _ = addRecord(&packet, type: 3, group: group, emit: emit)
    flush(&packet, as: .leave, emit: emit)
    return true
  }

  /// Drop a group without telling the link. The routers' own membership
  /// timeout ends delivery.
  public func forget(_ group: NetAddress) {
    if let slot = find(group) { release(slot) }
  }

  // MARK: wire input

  /// A code of the exponential form both protocols use for long times.
  private static func decode(_ code: UInt64, bits: UInt64) -> UInt64 {
    let top: UInt64 = 1 << (bits - 1)
    guard code >= top else { return code }
    let mantissaBits = bits - 4
    let mantissa = code & ((1 << mantissaBits) - 1) | (1 << mantissaBits)
    return mantissa << ((code >> mantissaBits) & 7 + 3)
  }

  private struct Query {
    var version: GroupVersion
    /// nil for a general query.
    var group: NetAddress?
    /// Where the query's source addresses start in the packet, and how many.
    var sourcesAt = 0
    var sources = 0
    var maxResponse: UInt64
    var robustness = 0
    var interval: UInt64 = 0
  }

  private static func fold(_ sum: UInt32) -> UInt32 {
    var sum = sum
    while sum > 0xffff { sum = (sum >> 16) + (sum & 0xffff) }
    return sum
  }

  /// One IGMP/MLD packet received on this interface. Queries schedule
  /// randomly delayed reports; under an older querier other hosts' reports
  /// suppress ours. `random(bound)` must return a uniform value in
  /// [0, bound). Packets that fail the protocol's checks are ignored.
  public func input(_ packet: PacketBytes, at now: UInt64, random: (UInt64) -> UInt64) {
    if family == .v4 {
      guard packet.count >= 28, packet[0] >> 4 == 4, packet[9] == 2 else { return }
      let head = Int(packet[0] & 15) * 4
      let total = Int(word(packet, 2))
      guard head >= 20, total <= packet.count, total >= head + 8 else { return }
      let length = total - head
      guard Self.fold(sumBytes(packet, head, length, 0)) == 0xffff,
        let group = NetAddress(packet, at: head + 4, family: .v4)
      else { return }
      switch packet[head] {
      case 0x11:
        let only = group.isUnspecified ? nil : group
        let code = UInt64(packet[head + 1])
        if length == 8 {
          // Eight bytes: version 1 when the response time is zero (it then
          // means ten seconds), version 2 otherwise.
          query(
            code == 0
              ? Query(version: .v1, group: only, maxResponse: 10_000_000_000)
              : Query(version: .v2, group: only, maxResponse: code * 100_000_000),
            packet, at: now, random: random)
          return
        }
        guard length >= 12 else { return }
        let count = Int(word(packet, head + 10))
        guard length >= 12 + 4 * count else { return }
        query(
          Query(
            version: .v3, group: only, sourcesAt: head + 12, sources: count,
            maxResponse: Self.decode(code, bits: 8) * 100_000_000,
            robustness: Int(packet[head + 8] & 7),
            interval: Self.decode(UInt64(packet[head + 9]), bits: 8) * 1_000_000_000),
          packet, at: now, random: random)
      case 0x12, 0x16:
        suppress(group, at: now)
      default: return
      }
      return
    }
    // MLD arrives with hop limit 1 behind a Hop-by-Hop header carrying the
    // Router Alert option; anything else did not come from this link's
    // querier or listeners (RFC 3810 §6.2).
    guard packet.count >= 72, packet[0] >> 4 == 6, packet[6] == 0, packet[7] == 1 else { return }
    let end = 40 + Int(word(packet, 4))
    let start = 40 + (Int(packet[41]) + 1) * 8
    guard packet[40] == 58, end <= packet.count, end - start >= 24 else { return }
    var alert = false
    var option = 42
    while option < start {
      if packet[option] == 0 {
        option += 1
        continue
      }
      guard option + 1 < start else { return }
      let size = Int(packet[option + 1])
      guard option + 2 + size <= start else { return }
      if packet[option] == 5, size == 2, packet[option + 2] == 0, packet[option + 3] == 0 {
        alert = true
      }
      option += 2 + size
    }
    guard alert else { return }
    let length = end - start
    let pseudo = Self.fold(sumBytes(packet, 8, 32, 0) + UInt32(length) + 58)
    guard Self.fold(sumBytes(packet, start, length, pseudo)) == 0xffff,
      let group = NetAddress(packet, at: start + 8, family: .v6)
    else { return }
    switch packet[start] {
    case 130:
      // A query's source is a link-local address.
      guard packet[8] == 0xfe, packet[9] & 0xc0 == 0x80 else { return }
      let only = group.isUnspecified ? nil : group
      let code = UInt64(word(packet, start + 4))
      if length == 24 {
        query(
          Query(version: .v2, group: only, maxResponse: code * 1_000_000), packet, at: now,
          random: random)
        return
      }
      guard length >= 28 else { return }
      let count = Int(word(packet, start + 26))
      guard length >= 28 + 16 * count else { return }
      query(
        Query(
          version: .v3, group: only, sourcesAt: start + 28, sources: count,
          maxResponse: Self.decode(code, bits: 16) * 1_000_000,
          robustness: Int(packet[start + 24] & 7),
          interval: Self.decode(UInt64(packet[start + 25]), bits: 8) * 1_000_000_000),
        packet, at: now, random: random)
    case 131:
      // MLDv1 has no leave suppression; only reports suppress.
      suppress(group, at: now)
    default: return
    }
  }

  /// Void every pending response and retransmission, as a change of the
  /// version spoken requires (RFC 3376 §7.2.1, RFC 3810 §8.2.1).
  private func cancelPending() {
    words[Self.hFlags] &= ~Self.generalSet
    timers.disarm(UInt64(capacity))
    while words[Self.hDepartHead] != 0 { release(Int(words[Self.hDepartHead]) - 1) }
    var held = words[Self.hJoinedHead]
    while held != 0 {
      let slot = Int(held) - 1
      set(slot, Self.pendingSet, false)
      setCounter(slot, Self.repeatShift, 0)
      dropSources(slot)
      timers.disarm(UInt64(slot))
      held = words[group(slot) + Self.gNext]
    }
  }

  /// Under an older querier: owe the group's report at `deadline` unless
  /// one is owed sooner.
  private func answer(_ slot: Int, by deadline: UInt64) {
    guard state(slot) == Self.joined, reportable(address(slot)) else { return }
    let g = group(slot)
    if has(slot, Self.pendingSet), words[g + Self.gPending] <= deadline { return }
    words[g + Self.gPending] = deadline
    set(slot, Self.pendingSet, true)
    dropSources(slot)
    rearm(slot)
  }

  private func query(
    _ query: Query, _ packet: PacketBytes, at now: UInt64, random: (UInt64) -> UInt64
  ) {
    let before = version(at: now)
    switch query.version {
    case .v3:
      // The querier's robustness and interval; zero means the default.
      words[Self.hRobustness] = query.robustness == 0 ? 2 : UInt64(query.robustness)
      words[Self.hInterval] = query.interval == 0 ? Self.defaultInterval : query.interval
    case .v2, .v1:
      // An older querier is present for robustness × query interval plus
      // one response interval after its last query.
      let timeout = Self.after(
        words[Self.hRobustness].multipliedReportingOverflow(by: words[Self.hInterval]).partialValue,
        query.maxResponse)
      if query.version == .v1 {
        words[Self.hOldestUntil] = Self.after(now, timeout)
        words[Self.hFlags] |= Self.oldestSet
      } else {
        words[Self.hOlderUntil] = Self.after(now, timeout)
        words[Self.hFlags] |= Self.olderSet
      }
    }
    let version = version(at: now)
    if version != before { cancelPending() }
    // A response time of zero asks for an answer at once.
    let delay = query.maxResponse == 0 ? 0 : min(random(query.maxResponse), query.maxResponse)
    let deadline = Self.after(now, delay)
    if version != .v3 {
      // The older protocols know general and group queries only; a query
      // that arrives while a report is pending merely tightens the deadline.
      if let only = query.group {
        if let slot = find(only) { answer(slot, by: deadline) }
      } else {
        // A general query is answered for every group: its cost is the
        // number of groups it asks about.
        var held = words[Self.hJoinedHead]
        while held != 0 {
          answer(Int(held) - 1, by: deadline)
          held = words[group(Int(held) - 1) + Self.gNext]
        }
      }
      return
    }
    // RFC 3376 §5.2 / RFC 3810 §6.2. A general response already owed
    // sooner answers everything.
    if words[Self.hFlags] & Self.generalSet != 0, words[Self.hGeneral] <= deadline { return }
    guard let only = query.group else {
      words[Self.hGeneral] = deadline
      words[Self.hFlags] |= Self.generalSet
      _ = timers.arm(UInt64(capacity), at: deadline)
      return
    }
    guard let slot = find(only), state(slot) == Self.joined, reportable(only) else { return }
    let g = group(slot)
    if has(slot, Self.pendingSet) {
      // A group query, or a pending answer for the whole group, makes the
      // answer cover the whole group; otherwise the source lists merge.
      if query.sources == 0 || words[g + Self.gSourceCount] == 0 {
        dropSources(slot)
      } else {
        addSources(slot, packet, at: query.sourcesAt, count: query.sources)
      }
      if deadline < words[g + Self.gPending] { words[g + Self.gPending] = deadline }
    } else {
      words[g + Self.gPending] = deadline
      set(slot, Self.pendingSet, true)
      addSources(slot, packet, at: query.sourcesAt, count: query.sources)
    }
    rearm(slot)
  }

  /// Another host's report under an older querier: ours is not needed.
  private func suppress(_ group: NetAddress, at now: UInt64) {
    guard version(at: now) != .v3, let slot = find(group), state(slot) == Self.joined else {
      return
    }
    set(slot, Self.pendingSet, false)
    set(slot, Self.lastReporter, false)
    rearm(slot)
  }

  // MARK: timer

  /// Note that the pass owes a packet for `slot`.
  private func enqueue(_ slot: Int) {
    guard !has(slot, Self.onOut) else { return }
    set(slot, Self.onOut, true)
    words[group(slot) + Self.gOut] = 0
    if words[Self.hOutTail] != 0 {
      words[group(Int(words[Self.hOutTail]) - 1) + Self.gOut] = UInt64(slot + 1)
    } else {
      words[Self.hOutHead] = UInt64(slot + 1)
    }
    words[Self.hOutTail] = UInt64(slot + 1)
  }

  /// Timer pump: due query responses and state-change retransmissions
  /// transmit. The cost is the number of deadlines that have come due, and
  /// for a general query's answer the number of groups it reports. Reports
  /// name groups in the order their answers came due, a general answer in
  /// join order. `scratch` holds at least `packetBytes(family)` bytes.
  public func timer(
    at now: UInt64, scratch: UnsafeMutableRawBufferPointer,
    emit: (GroupMessage, NetAddress, PacketBytes) -> Void
  ) {
    let version = version(at: now)
    var everything = false
    while let id = timers.popDue(now: now) {
      if id == UInt64(capacity) {
        words[Self.hFlags] &= ~Self.generalSet
        everything = version == .v3
        continue
      }
      let slot = Int(id)
      let g = group(slot)
      let repeats = counter(slot, Self.repeatShift)
      if state(slot) == Self.departing {
        popRepeat(slot)
        if version == .v3 {
          setCounter(slot, Self.leaveShift, counter(slot, Self.leaveShift) + 1)
          enqueue(slot)
        } else if repeats <= 1 {
          release(slot)
          continue
        }
        rearm(slot)
        continue
      }
      let pending: UInt64? = has(slot, Self.pendingSet) ? words[g + Self.gPending] : nil
      guard pending != nil || repeats > 0 else { continue }
      if let pending, repeats == 0 || pending <= words[g + Self.gRepeat] {
        set(slot, Self.pendingSet, false)
        set(slot, Self.lastReporter, version != .v3)
        if version == .v3, words[g + Self.gSourceCount] > 0 {
          // Our filter excludes nothing, so every queried source is wanted.
          set(slot, Self.sourcesOwed, true)
        } else {
          dropSources(slot)
          set(slot, Self.wholeOwed, true)
        }
      } else {
        popRepeat(slot)
        if version == .v3 {
          setCounter(slot, Self.changeShift, counter(slot, Self.changeShift) + 1)
        } else {
          set(slot, Self.lastReporter, true)
          set(slot, Self.wholeOwed, true)
        }
      }
      enqueue(slot)
      rearm(slot)
    }
    guard everything || words[Self.hOutHead] != 0 else { return }
    var packet = Packet(scratch, family: family, source: source)
    if version != .v3 {
      var held = words[Self.hOutHead]
      while held != 0 {
        let slot = Int(held) - 1
        held = words[group(slot) + Self.gOut]
        if has(slot, Self.wholeOwed) { olderReport(&packet, address(slot), version, emit: emit) }
        words[group(slot) + Self.gState] &= ~Self.passMask
      }
      words[Self.hOutHead] = 0
      words[Self.hOutTail] = 0
      return
    }
    // The state of whole groups. The answer to a general query states every
    // group, so it replaces the whole-group answers that came due with it.
    if everything {
      var held = words[Self.hJoinedHead]
      while held != 0 {
        let group = address(Int(held) - 1)
        if reportable(group) { _ = addRecord(&packet, type: 2, group: group, emit: emit) }
        held = words[self.group(Int(held) - 1) + Self.gNext]
      }
    } else {
      var held = words[Self.hOutHead]
      while held != 0 {
        let slot = Int(held) - 1
        if has(slot, Self.wholeOwed) {
          _ = addRecord(&packet, type: 2, group: address(slot), emit: emit)
        }
        held = words[group(slot) + Self.gOut]
      }
    }
    // Answers naming sources, and repeated changes.
    var held = words[Self.hOutHead]
    while held != 0 {
      let slot = Int(held) - 1
      let g = group(slot)
      if has(slot, Self.sourcesOwed) {
        var from = words[g + Self.gSourceHead]
        var left = Int(words[g + Self.gSourceCount])
        while left > 0 {
          let n = min(left, sourcesPerRecord)
          from = addRecord(
            &packet, type: 1, group: address(slot), from: from, sources: n, emit: emit)
          left -= n
        }
        dropSources(slot)
      }
      var changes = counter(slot, Self.changeShift)
      while changes > 0 {
        _ = addRecord(&packet, type: 4, group: address(slot), emit: emit)
        changes -= 1
      }
      held = words[g + Self.gOut]
    }
    flush(&packet, emit: emit)
    // Repeated leaves, each a report of its own, and the end of the pass.
    held = words[Self.hOutHead]
    while held != 0 {
      let slot = Int(held) - 1
      let g = group(slot)
      held = words[g + Self.gOut]
      var leaves = counter(slot, Self.leaveShift)
      while leaves > 0 {
        _ = addRecord(&packet, type: 3, group: address(slot), emit: emit)
        flush(&packet, as: .leave, emit: emit)
        leaves -= 1
      }
      words[g + Self.gState] &= ~Self.passMask
      if state(slot) == Self.departing, counter(slot, Self.repeatShift) == 0 { release(slot) }
    }
    words[Self.hOutHead] = 0
    words[Self.hOutTail] = 0
  }

  // MARK: growth

  /// Move everything into `other`, which must be of the same family, hold
  /// nothing, and have room for this table's groups and recorded sources.
  /// Join order and every deadline are kept; `other` keeps its own seed.
  /// False, changing nothing, otherwise. This table is empty afterwards.
  public func move(into other: GroupMembershipTable) -> Bool {
    guard other.family == family, other.words.baseAddress != words.baseAddress,
      other.words[Self.hJoined] == 0, other.words[Self.hDeparting] == 0,
      other.capacity >= count + departingCount, other.sourceCapacity >= sourcesHeld
    else { return false }
    for i in Self.hFlags...Self.hSourceLow { other.words[i] = words[i] }
    if words[Self.hFlags] & Self.generalSet != 0 {
      _ = other.timers.arm(UInt64(other.capacity), at: words[Self.hGeneral])
    } else {
      other.timers.disarm(UInt64(other.capacity))
    }
    guard moveList(into: other, departing: false), moveList(into: other, departing: true) else {
      return false
    }
    words[Self.hFlags] &= ~Self.generalSet
    timers.disarm(UInt64(capacity))
    return true
  }
  private func moveList(into other: GroupMembershipTable, departing: Bool) -> Bool {
    var held = words[departing ? Self.hDepartHead : Self.hJoinedHead]
    while held != 0 {
      let slot = Int(held) - 1
      let g = group(slot)
      held = words[g + Self.gNext]
      // Invariant: `other` has a free slot for every group moved.
      guard let to = other.claim(address(slot)) else { return false }
      let t = other.group(to)
      other.words[t + Self.gState] = words[g + Self.gState] & ~Self.passMask
      other.words[t + Self.gPending] = words[g + Self.gPending]
      for i in 0..<Self.repeatLimit {
        other.words[t + Self.gRepeat + i] = words[g + Self.gRepeat + i]
      }
      other.link(to, departing: departing)
      var from = words[g + Self.gSourceHead]
      while from != 0 {
        let s = source(Int(from) - 1)
        _ = other.addSource(
          to,
          family == .v4
            ? NetAddress(v4: UInt32(truncatingIfNeeded: words[s + Self.sHigh] >> 32))
            : NetAddress(v6High: words[s + Self.sHigh], low: words[s + Self.sLow]))
        from = words[s + Self.sNext]
      }
      other.rearm(to)
      release(slot)
    }
    return true
  }
}


/// Fixed host-membership tables for one address family across a bounded
/// interface population. Each interface that speaks IGMP or MLD receives at
/// most one `GroupMembershipTable`; the table is formatted lazily on first
/// use so an interface with no multicast control state costs only index
/// presence, while every table it can occupy is already measured in the
/// owner's storage. Releasing an idle interface returns its slot to the free
/// chain. Copies of this value name the same storage.
///
/// The interface index is exact, not a hash: `WordMap` resolves the slot in
/// a short probe however many unrelated interfaces exist. Interface numbers
/// use the full sixty-four-bit namespace. Storage layout is a header, the
/// `WordMap`, then uniform table storage for every simultaneous interface.
/// The first word of a free table slot chains the next free slot; formatting
/// a table overwrites it.
public struct GroupMembershipSet {
  private let words: UnsafeMutableBufferPointer<UInt64>
  private let map: WordMap
  public let family: IpFamily
  public let interfaceCapacity: Int
  public let groupCapacity: Int
  public let sourceCapacity: Int
  private let tableWords: Int
  private let tableBase: Int

  private static let header = 6
  private static let hCapacity = 0, hGroups = 1, hSources = 2, hFree = 3
  private static let hSeed = 4, hFamily = 5

  /// The largest simultaneous-interface geometry one set can describe.
  /// Beyond this the index itself is outside `WordMap`'s contract; practical
  /// compositions are far smaller because every interface slot measures a
  /// complete membership table.
  public static var interfaceCapacityLimit: Int { WordMap.capacityLimit }

  /// Words of storage for `interfaces` simultaneous interface states, each
  /// able to hold `groups` multicast groups and `sources` query sources.
  /// Nil for arithmetic outside the component tables' contracts.
  public static func storageWords(interfaces: Int, groups: Int, sources: Int) -> Int? {
    guard interfaces >= 1, interfaces <= interfaceCapacityLimit,
      let mapWords = WordMap.storageWords(capacity: interfaces, valueWords: 1),
      let oneTable = GroupMembershipTable.storageWords(capacity: groups, sources: sources)
    else { return nil }
    let (tables, tableOverflow) = oneTable.multipliedReportingOverflow(by: interfaces)
    let (withMap, mapOverflow) = mapWords.addingReportingOverflow(tables)
    let (total, headerOverflow) = withMap.addingReportingOverflow(header)
    guard !tableOverflow, !mapOverflow, !headerOverflow else { return nil }
    return total
  }

  private static func mapWords(interfaces: Int) -> Int? {
    WordMap.storageWords(capacity: interfaces, valueWords: 1)
  }

  private static func firstTable(interfaces: Int) -> Int? {
    guard let map = mapWords(interfaces: interfaces) else { return nil }
    let (at, overflow) = map.addingReportingOverflow(header)
    return overflow ? nil : at
  }

  /// Format `storage` as an empty set. `seed` keys each membership table,
  /// mixed with the exact interface number so interfaces do not share probe
  /// chains. Nil when the geometry or storage length is outside
  /// `storageWords(interfaces:groups:sources:)`.
  public init?(
    formatting storage: UnsafeMutableBufferPointer<UInt64>, family: IpFamily,
    interfaces: Int, groups: Int, sources: Int, seed: UInt64
  ) {
    guard let needed = Self.storageWords(interfaces: interfaces, groups: groups, sources: sources),
      storage.count >= needed, let oneTable = GroupMembershipTable.storageWords(
        capacity: groups, sources: sources), let first = Self.firstTable(interfaces: interfaces),
      let mapByteCount = Self.mapWords(interfaces: interfaces)
    else { return nil }
    for i in 0..<needed { storage[i] = 0 }
    guard
      let map = WordMap(
        formatting: UnsafeMutableBufferPointer(
          rebasing: storage[Self.header..<Self.header + mapByteCount]),
        capacity: interfaces, valueWords: 1)
    else { return nil }
    words = storage
    self.map = map
    self.family = family
    interfaceCapacity = interfaces
    groupCapacity = groups
    sourceCapacity = sources
    tableWords = oneTable
    tableBase = first
    words[Self.hCapacity] = UInt64(interfaces)
    words[Self.hGroups] = UInt64(groups)
    words[Self.hSources] = UInt64(sources)
    words[Self.hSeed] = seed
    words[Self.hFamily] = family == .v4 ? 4 : 6
    var slot = interfaces
    while slot > 0 {
      slot -= 1
      let at = first + slot * oneTable
      words[at] = slot + 1 < interfaces ? UInt64(slot + 2) : 0
      if slot == 0 { words[Self.hFree] = 1 }
    }
  }

  /// Use `storage` a set was formatted in. Nil when its header, index or
  /// measured table geometry does not fit the storage.
  public init?(attaching storage: UnsafeMutableBufferPointer<UInt64>) {
    guard storage.count >= Self.header,
      storage[Self.hFamily] == 4 || storage[Self.hFamily] == 6,
      storage[Self.hCapacity] >= 1, storage[Self.hCapacity] <= UInt64(Self.interfaceCapacityLimit),
      storage[Self.hGroups] <= UInt64(GroupMembershipTable.capacityLimit),
      storage[Self.hSources] <= UInt64(GroupMembershipTable.capacityLimit)
    else { return nil }
    let interfaces = Int(storage[Self.hCapacity])
    let groups = Int(storage[Self.hGroups])
    let sources = Int(storage[Self.hSources])
    guard let needed = Self.storageWords(interfaces: interfaces, groups: groups, sources: sources),
      storage.count >= needed, let oneTable = GroupMembershipTable.storageWords(
        capacity: groups, sources: sources), let first = Self.firstTable(interfaces: interfaces),
      let mapByteCount = Self.mapWords(interfaces: interfaces),
      let map = WordMap(
        attaching: UnsafeMutableBufferPointer(
          rebasing: storage[Self.header..<Self.header + mapByteCount])),
      map.capacity == interfaces, map.valueWords == 1,
      storage[Self.hFree] <= UInt64(interfaces)
    else { return nil }
    words = storage
    self.map = map
    family = storage[Self.hFamily] == 4 ? .v4 : .v6
    interfaceCapacity = interfaces
    groupCapacity = groups
    sourceCapacity = sources
    tableWords = oneTable
    tableBase = first
    var coherent = true
    map.forEachPosition { position in
      let slot = map[position, 0]
      guard slot >= 1 && slot <= UInt64(interfaces) else {
        coherent = false
        return
      }
      let at = first + (Int(slot) - 1) * oneTable
      if GroupMembershipTable(
        attaching: UnsafeMutableBufferPointer(rebasing: storage[at..<at + oneTable])) == nil
      {
        coherent = false
      }
    }
    guard coherent else { return nil }
  }

  public var count: Int { map.count }

  // Invariant for the slot accessors below: values in the map are slot
  // numbers plus one, formatting linked exactly `interfaceCapacity` slots,
  // and both initializers proved the table memory fits the storage.
  private func tableAt(_ slot: Int) -> UnsafeMutableBufferPointer<UInt64> {
    let at = tableBase + slot * tableWords
    return UnsafeMutableBufferPointer(rebasing: words[at..<at + tableWords])
  }

  private func tableSeed(_ interface: UInt64) -> UInt64 {
    words[Self.hSeed] ^ (interface &* 0x9e37_79b9_7f4a_7c15)
  }

  /// The membership table of `interface`, when one is formatted.
  public func table(for interface: UInt64) -> GroupMembershipTable? {
    guard let position = map.position(of: interface) else { return nil }
    let slot = Int(map[position, 0]) - 1
    return GroupMembershipTable(attaching: tableAt(slot))
  }

  /// The table of `interface`, formatting a free slot with `source` when
  /// the interface has none. Nil means every simultaneous-interface slot is
  /// already owned; nothing changes in that case.
  public func ensure(interface: UInt64, source: NetAddress) -> GroupMembershipTable? {
    if let held = table(for: interface) { return held }
    guard source.family == family, let position = map.insert(interface) else { return nil }
    guard words[Self.hFree] != 0 else {
      _ = map.remove(interface)
      return nil
    }
    let slot = Int(words[Self.hFree]) - 1
    let storage = tableAt(slot)
    words[Self.hFree] = storage[0]
    guard
      let table = GroupMembershipTable(
        formatting: storage, family: family, source: source, capacity: groupCapacity,
        sources: sourceCapacity, seed: tableSeed(interface))
    else { preconditionFailure() }
    map[position, 0] = UInt64(slot + 1)
    return table
  }

  /// Release the interface's table slot. False when it has none. The wire
  /// state owner decides idleness; this operation only makes memory reusable.
  @discardableResult
  public func release(interface: UInt64) -> Bool {
    guard let position = map.position(of: interface) else { return false }
    let slot = Int(map[position, 0]) - 1
    _ = map.remove(interface)
    let at = tableBase + slot * tableWords
    words[at] = words[Self.hFree]
    words[Self.hFree] = UInt64(slot + 1)
    return true
  }

  /// Visit every live interface exactly once with its table. Positions are
  /// probe order rather than interface or creation order; multicast control
  /// ordering is per-interface, so this aggregate order is not semantic. The
  /// closure must not insert or release interfaces during the walk.
  public func forEach(_ body: (UInt64, GroupMembershipTable) -> Void) {
    map.forEachPosition { position in
      let slot = Int(map[position, 0]) - 1
      if let table = GroupMembershipTable(attaching: tableAt(slot)) {
        body(map.key(at: position), table)
      }
    }
  }

  /// The earliest timer owed by any live interface, if any.
  public var nextDeadline: UInt64? {
    var next: UInt64?
    forEach { _, table in
      if let due = table.nextDeadline { next = min(next ?? due, due) }
    }
    return next
  }
}
