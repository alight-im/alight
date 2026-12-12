/// A 48-bit link-layer (Ethernet) address held inline, first octet most
/// significant.
public struct LinkAddress: Equatable, Sendable {
  public let value: UInt64

  public init(_ value: UInt64) { self.value = value & 0xffff_ffff_ffff }

  /// The six bytes at `at`; nil when they do not lie inside `bytes`.
  public init?(_ bytes: PacketBytes, at: Int = 0) {
    guard at >= 0, at <= bytes.count, bytes.count - at >= 6 else { return nil }
    var value: UInt64 = 0
    var index = 0
    while index < 6 {
      value = value << 8 | UInt64(bytes[at + index])
      index += 1
    }
    self.value = value
  }

  public subscript(index: Int) -> UInt8 {
    precondition(index >= 0 && index < 6)
    return UInt8(truncatingIfNeeded: value >> (40 - 8 * UInt64(index)))
  }

  public static var broadcast: LinkAddress { LinkAddress(0xffff_ffff_ffff) }

  /// A station address: the group bit clear and not all zero.
  public var isUnicast: Bool { value != 0 && (value >> 40) & 1 == 0 }
}

extension PacketWriter {
  public mutating func append(_ address: LinkAddress) -> Bool {
    guard remaining >= 6 else { return false }
    _ = append(word: UInt16(truncatingIfNeeded: address.value >> 32))
    return append(long: UInt32(truncatingIfNeeded: address.value))
  }
}

/// An address a packet may be sent to through a neighbor: unicast, not
/// unspecified and not loopback.
public func validNextHop(_ ip: NetAddress) -> Bool {
  if !ip.isV6 { return ip[0] != 0 && ip[0] != 127 && ip[0] < 224 }
  return ip[0] != 255 && !ip.isUnspecified && !(ip.high == 0 && ip.low == 1)
}

/// The solicited-node multicast address of an IPv6 address (RFC 4291).
public func solicited(_ target: NetAddress) -> NetAddress {
  NetAddress(v6High: 0xff02_0000_0000_0000, low: 0x0000_0001_ff00_0000 | (target.low & 0xff_ffff))
}

/// The Ethernet group address of an IPv6 multicast address (RFC 2464).
public func multicastMac(_ ip: NetAddress) -> LinkAddress {
  LinkAddress(0x3333_0000_0000 | (ip.low & 0xffff_ffff))
}

/// Checksum accumulation of the `n`-byte ICMPv6 message of an Ethernet
/// frame with its pseudo-header; a message that verifies sums to 0xffff.
public func ndSum(_ frame: PacketBytes, _ n: Int) -> UInt32 {
  sumBytes(frame, 54, n, sumBytes(frame, 22, 32, UInt32(n) + 58))
}

/// What the options of a neighbor solicitation or advertisement said.
public struct NdOptions: Equatable, Sendable {
  /// The source (solicitation) or target (advertisement) link address.
  public let link: LinkAddress?

  public init(link: LinkAddress?) { self.link = link }
}

/// Validate an Ethernet frame as a neighbor solicitation (135) or
/// advertisement (136): IPv6, hop limit 255, code 0, checksum, and options
/// that fill the message exactly with at most one link-address option.
public func ndOptions(_ b: PacketBytes, type: UInt8) -> NdOptions? {
  guard b.count >= 78, word(b, 12) == 0x86dd, b[14] >> 4 == 6, b[20] == 58, b[21] == 255,
    b[54] == type, b[55] == 0
  else { return nil }
  let n = Int(word(b, 18))
  guard n >= 24, n <= b.count - 54, ndSum(b, n) == 65535 else { return nil }
  var next = 78
  var link: LinkAddress?
  while next < 54 + n {
    guard next + 2 <= 54 + n else { return nil }
    let bytes = Int(b[next + 1]) * 8
    guard bytes > 0, bytes <= 54 + n - next else { return nil }
    if b[next] == (type == 135 ? 1 : 2) {
      guard link == nil, bytes == 8 else { return nil }
      link = LinkAddress(b, at: next + 2)
    }
    next += bytes
  }
  return NdOptions(link: link)
}

private func goodArp(_ b: PacketBytes, op: UInt8) -> Bool {
  // Ethernet/IPv4 ARP: type 0x0806, hardware 1, protocol 0x0800, sizes 6
  // and 4, the operation, and a sender hardware address that is the
  // frame's source.
  b.count >= 42 && word(b, 12) == 0x0806 && long(b, 14) == 0x0001_0800 && long(b, 18) == 0x0604_0000 | UInt32(op)
    && LinkAddress(b, at: 6) == LinkAddress(b, at: 22)
}

/// A single Ethernet interface, address and driver epoch. Construct only
/// after DAD/address assignment. Routes select an on-link next hop before
/// lookup. ARP and ND establish reachability, not peer authentication.
///
/// Allocation-free (decision NET-036): frames are written into the
/// caller's `PacketWriter`, and a frame that does not fit writes nothing.
public struct NeighborLink: Equatable, Sendable {
  public let mac: LinkAddress
  public let address: NetAddress

  /// The longest frame this link writes: an Ethernet neighbor solicitation
  /// or advertisement with one link-address option.
  public static var frameBytes: Int { 86 }

  public init?(mac: LinkAddress, address: NetAddress) {
    guard mac.isUnicast, validNextHop(address) else { return nil }
    self.mac = mac
    self.address = address
  }

  private func probeable(_ target: NetAddress) -> Bool {
    target.isV6 == address.isV6 && validNextHop(target) && target != address
  }

  /// First resolution of `target`: an ARP request to the broadcast address
  /// or a neighbor solicitation to the solicited-node group.
  public func writeProbe(_ target: NetAddress, into out: inout PacketWriter) -> Bool {
    guard probeable(target) else { return false }
    if !address.isV6 { return arp(1, to: .broadcast, peer: LinkAddress(0), ip: target, into: &out) }
    let group = solicited(target)
    return nd(135, to: multicastMac(group), ip: group, target: target, flags: 0, into: &out)
  }

  /// Unicast reachability probe for a previously resolved neighbor. NUD
  /// probes go to the cached link address and target address, unlike the
  /// multicast/broadcast solicitation used for first resolution. ARP has
  /// no separate NUD wire type; a unicast ARP request is the equivalent
  /// refresh exchange. The ARP target-hardware field remains zero because
  /// that field is part of the request, not the Ethernet destination.
  public func writeRefreshProbe(
    _ target: NetAddress, mac peer: LinkAddress, into out: inout PacketWriter
  ) -> Bool {
    guard probeable(target), peer.isUnicast, peer != mac else { return false }
    if !address.isV6 { return arp(1, to: peer, peer: LinkAddress(0), ip: target, into: &out) }
    return nd(135, to: peer, ip: target, target: target, flags: 0, into: &out)
  }

  private func arp(
    _ op: UInt8, to: LinkAddress, peer: LinkAddress, ip: NetAddress, into out: inout PacketWriter
  ) -> Bool {
    guard out.remaining >= 42 else { return false }
    _ = out.append(to)
    _ = out.append(mac)
    _ = out.append(word: 0x0806)
    _ = out.append(long: 0x0001_0800)
    _ = out.append(long: 0x0604_0000 | UInt32(op))
    _ = out.append(mac)
    _ = out.append(address)
    _ = out.append(peer)
    return out.append(ip)
  }

  private func nd(
    _ type: UInt8, to: LinkAddress, ip: NetAddress, target: NetAddress, flags: UInt8,
    into out: inout PacketWriter
  ) -> Bool {
    guard out.remaining >= Self.frameBytes else { return false }
    let start = out.count
    _ = out.append(to)
    _ = out.append(mac)
    _ = out.append(word: 0x86dd)
    _ = out.append(long: 0x6000_0000)
    _ = out.append(long: 0x0020_3aff)  // 32 payload bytes, ICMPv6, hop limit 255
    _ = out.append(address)
    _ = out.append(ip)
    _ = out.append(long: UInt32(type) << 24)
    _ = out.append(long: UInt32(flags) << 24)
    _ = out.append(target)
    _ = out.append(type == 135 ? 1 : 2)
    _ = out.append(1)
    _ = out.append(mac)
    // Invariant: the 86 bytes just written start at `start`.
    guard let frame = out.written.suffix(from: start) else { return false }
    out.set(word: start + 56, UInt16(truncatingIfNeeded: 0xffff ^ ndSum(frame, 32)))
    return true
  }

  /// Answer a request for our configured address only. No cache entry is
  /// made for an unsolicited sender (including a duplicate probe). False,
  /// writing nothing, when `b` is not such a request or the answer does not
  /// fit.
  public func writeReply(to b: PacketBytes, into out: inout PacketWriter) -> Bool {
    guard let to = LinkAddress(b, at: 0), let sender = LinkAddress(b, at: 6), b.count >= 14,
      sender.isUnicast, sender != mac
    else { return false }
    if !address.isV6 {
      guard goodArp(b, op: 1), to == mac || to == .broadcast,
        NetAddress(b, at: 38, family: .v4) == address,
        let peer = NetAddress(b, at: 28, family: .v4), validNextHop(peer) || peer.isUnspecified
      else { return false }
      return arp(2, to: sender, peer: sender, ip: peer, into: &out)
    }
    guard let opts = ndOptions(b, type: 135), NetAddress(b, at: 62, family: .v6) == address,
      let peer = NetAddress(b, at: 22, family: .v6), let dst = NetAddress(b, at: 38, family: .v6)
    else { return false }
    let group = solicited(address)
    guard (dst == address && to == mac) || (dst == group && to == multicastMac(group)) else {
      return false
    }
    if peer.isUnspecified {
      // Duplicate address detection by another node: defend the address
      // to all nodes, unsolicited.
      guard opts.link == nil, dst == group else { return false }
      let all = NetAddress(v6High: 0xff02_0000_0000_0000, low: 1)
      return nd(136, to: multicastMac(all), ip: all, target: address, flags: 0x20, into: &out)
    }
    guard validNextHop(peer), opts.link == nil || opts.link == sender else { return false }
    return nd(136, to: sender, ip: peer, target: address, flags: 0x60, into: &out)
  }

  /// The neighbor and link address a solicited reply addressed to this
  /// station proves; nil for anything else.
  func confirmation(_ b: PacketBytes) -> (ip: NetAddress, mac: LinkAddress)? {
    guard b.count >= 14, LinkAddress(b, at: 0) == mac, let sender = LinkAddress(b, at: 6),
      sender.isUnicast, sender != mac
    else { return nil }
    if !address.isV6 {
      guard goodArp(b, op: 2), LinkAddress(b, at: 32) == mac,
        NetAddress(b, at: 38, family: .v4) == address, let ip = NetAddress(b, at: 28, family: .v4)
      else { return nil }
      return (ip, sender)
    }
    guard let opts = ndOptions(b, type: 136), b[58] & 0x40 != 0,
      NetAddress(b, at: 38, family: .v6) == address,
      let source = NetAddress(b, at: 22, family: .v6), validNextHop(source), opts.link == sender,
      let ip = NetAddress(b, at: 62, family: .v6)
    else { return nil }
    return (ip, sender)
  }
}

/// RFC 4861 neighbor-unreachability detection state. ARP uses the same
/// cache machinery: ARP itself has no state names, but the reachability
/// problem and refresh exchange are identical on a broadcast link.
public enum NeighborReachability: Equatable {
  /// Address resolution is in progress; no link address is usable.
  case incomplete
  /// A solicited reply or upper-layer forward-progress proof is fresh.
  case reachable
  /// Reachability evidence expired. The cached address remains usable;
  /// the next outbound use enters DELAY rather than discarding it.
  case stale
  /// Traffic is using a stale cached address while reachability
  /// confirmation is given a short chance to arrive from upper layers.
  case delay
  /// Unicast probes are outstanding for the cached address. Traffic may
  /// continue using that address until the attempt budget is exhausted.
  case probe
}

/// What the egress path does with a packet for a neighbor.
public enum NeighborResolution: Equatable {
  /// A solicitation was written into the caller's writer; hold the packet.
  case send
  /// Send to this link address.
  case resolved(LinkAddress)
  /// A solicitation is outstanding; hold the packet.
  case waiting
  /// No neighbor: invalid target, clock, full cache or short writer.
  case unavailable
}

/// Bounded solicited-only neighbor cache with RFC 4861 NUD state. The owner
/// serializes per-interface calls using one monotonic clock and discards
/// the cache on readdress or restart.
///
/// Allocation-free (decisions NET-036, NET-041). All state lives in words
/// the owner supplies, sized by `storageWords(limit:)`; copies of this
/// value name the same storage. Nothing scans the cache: a neighbor is
/// found through a keyed index (`FlowTable`), every pending deadline is one
/// arming in a `TimerHeap` (the next retransmission in INCOMPLETE and
/// PROBE, reachability expiry in REACHABLE, the first unicast probe in
/// DELAY), and STALE neighbors, which have no deadline, wait on a list in
/// the order they went stale, which is the order a full cache gives them
/// up.
///
/// Storage layout, in 64-bit words:
///   0 last time seen, 1 first stale slot (index + 1, 0 none), 2 last
///   stale slot, 3 unused, then the index, then the deadlines, then one
///   entry of four words per slot: link address (low 48 bits), state
///   (bits 48...51), probes sent this round (bits 52...59) and whether a
///   link address is held (bit 60); the deadline; the stale list's previous
///   and next slots.
public struct NeighborCache {
  public let link: NeighborLink
  private let words: UnsafeMutableBufferPointer<UInt64>
  private let index: FlowTable
  private let timers: TimerHeap
  private let entries: Int
  private let limit: Int, retry: UInt64, lifetime: UInt64, delay: UInt64, maximum: Int

  private static let header = 4
  private static let entryWords = 4
  private static let hasMac: UInt64 = 1 << 60

  /// The most neighbors one cache can be formatted for.
  public static var limitBound: Int { 4096 }

  /// Words of storage a cache of `limit` neighbors needs; nil outside
  /// 1...limitBound.
  public static func storageWords(limit: Int) -> Int? {
    guard limit >= 1, limit <= limitBound, let index = FlowTable.storageWords(capacity: limit),
      let timers = TimerHeap.storageWords(capacity: limit)
    else { return nil }
    return header + index + timers + limit * entryWords
  }

  /// Format `storage` as an empty cache. `key` keys the neighbor index; the
  /// owner draws it from its entropy source. Nil when a parameter is out
  /// of range or the storage is shorter than `storageWords(limit:)`.
  public init?(
    formatting storage: UnsafeMutableBufferPointer<UInt64>, link: NeighborLink, limit: Int,
    retryNs: UInt64, reachableNs: UInt64, attempts: Int = 3, delayNs: UInt64 = 5_000_000_000,
    key: (UInt64, UInt64)
  ) {
    guard let needed = Self.storageWords(limit: limit), storage.count >= needed, retryNs > 0,
      reachableNs > 0, attempts >= 1, attempts <= 8, delayNs > 0,
      let indexWords = FlowTable.storageWords(capacity: limit),
      let timerWords = TimerHeap.storageWords(capacity: limit)
    else { return nil }
    // Invariant: `needed <= storage.count`; the index, the deadlines and
    // the entries are disjoint ranges below `needed`.
    let indexStart = Self.header
    let timerStart = indexStart + indexWords
    guard
      let index = FlowTable(
        formatting: UnsafeMutableBufferPointer(rebasing: storage[indexStart..<timerStart]),
        capacity: limit, key: key),
      let timers = TimerHeap(
        formatting: UnsafeMutableBufferPointer(
          rebasing: storage[timerStart..<timerStart + timerWords]), capacity: limit)
    else { return nil }
    words = storage
    self.index = index
    self.timers = timers
    entries = timerStart + timerWords
    self.link = link
    self.limit = limit
    retry = retryNs
    lifetime = reachableNs
    delay = delayNs
    maximum = attempts
    for i in 0..<Self.header { words[i] = 0 }
  }

  /// Neighbors held, in any state.
  public var count: Int { index.count }

  // Invariant for the accessors below: `slot < limit`, so the four words
  // of its entry lie inside the storage checked at formatting.
  private func entry(_ slot: Int) -> Int { entries + slot * Self.entryWords }

  private func state(_ slot: Int) -> NeighborReachability {
    switch (words[entry(slot)] >> 48) & 0xf {
    case 0: return .incomplete
    case 1: return .reachable
    case 2: return .stale
    case 3: return .delay
    default: return .probe
    }
  }

  private func setState(_ slot: Int, _ state: NeighborReachability) {
    let code: UInt64
    switch state {
    case .incomplete: code = 0
    case .reachable: code = 1
    case .stale: code = 2
    case .delay: code = 3
    case .probe: code = 4
    }
    words[entry(slot)] = words[entry(slot)] & ~(0xf << 48) | code << 48
  }

  private func tries(_ slot: Int) -> Int { Int((words[entry(slot)] >> 52) & 0xff) }

  private func setTries(_ slot: Int, _ tries: Int) {
    words[entry(slot)] = words[entry(slot)] & ~(0xff << 52) | UInt64(tries) << 52
  }

  private func mac(_ slot: Int) -> LinkAddress? {
    let word = words[entry(slot)]
    return word & Self.hasMac != 0 ? LinkAddress(word) : nil
  }

  private func deadline(_ slot: Int) -> UInt64 { words[entry(slot) + 1] }

  /// Give `slot` a deadline. The deadlines hold one arming per slot and
  /// were formatted for `limit` slots, so arming never fails.
  private func arm(_ slot: Int, at deadline: UInt64) {
    words[entry(slot) + 1] = deadline
    _ = timers.arm(UInt64(slot), at: deadline)
  }

  private func key(_ ip: NetAddress) -> TcpFlow {
    TcpFlow(local: ip, remote: .unspecified(ip.family), localPort: 0, remotePort: 0)
  }

  private func slot(of ip: NetAddress) -> Int? {
    guard let id = index.find(key(ip)) else { return nil }
    return index.slot(of: id)
  }

  private func address(_ slot: Int) -> NetAddress? {
    guard let id = index.id(atSlot: slot) else { return nil }
    return index.flow(of: id)?.local
  }

  /// Put `slot` at the end of the stale list without changing its state.
  private func appendStaleList(_ slot: Int) {
    let e = entry(slot)
    words[e + 2] = words[2]
    words[e + 3] = 0
    if words[2] == 0 { words[1] = UInt64(slot + 1) } else {
      words[entry(Int(words[2]) - 1) + 3] = UInt64(slot + 1)
    }
    words[2] = UInt64(slot + 1)
  }

  /// Put `slot` at the end of the stale list; it has no deadline there.
  private func goStale(_ slot: Int) {
    timers.disarm(UInt64(slot))
    setState(slot, .stale)
    appendStaleList(slot)
  }

  /// Take a STALE `slot` off the stale list.
  private func leaveStale(_ slot: Int) {
    let e = entry(slot)
    let previous = words[e + 2]
    let next = words[e + 3]
    if previous == 0 { words[1] = next } else { words[entry(Int(previous) - 1) + 3] = next }
    if next == 0 { words[2] = previous } else { words[entry(Int(next) - 1) + 2] = previous }
  }

  private func remove(_ slot: Int) {
    if state(slot) == .stale { leaveStale(slot) } else { timers.disarm(UInt64(slot)) }
    forget(slot)
  }

  /// Drop the neighbor in `slot`, whose deadline is already disarmed and
  /// which is not on the stale list.
  private func forget(_ slot: Int) {
    if let id = index.id(atSlot: slot) { _ = index.remove(id) }
  }

  private func usable(_ ip: NetAddress, now: UInt64) -> Bool {
    now <= UInt64.max - max(retry, max(lifetime, delay)) && ip.isV6 == link.address.isV6
      && validNextHop(ip) && ip != link.address
  }

  /// Advance only timer-driven state, never retransmitting: REACHABLE past
  /// its deadline is STALE. Retransmission in PROBE/INCOMPLETE is the
  /// service pass's job because it writes frames.
  private func advance(_ slot: Int, now: UInt64) {
    if state(slot) == .reachable, deadline(slot) <= now { goStale(slot) }
  }

  /// Current NUD state for a cached target, nil when absent. REACHABLE
  /// expiry is lazy: the state reported here has already been advanced to
  /// STALE when its deadline passed.
  public func state(of ip: NetAddress, now: UInt64) -> NeighborReachability? {
    guard let slot = slot(of: ip) else { return nil }
    advance(slot, now: now)
    return state(slot)
  }

  /// Make room in a full cache, preferring useless state: a resolution or
  /// probe round whose deadline has passed, then the neighbor that has
  /// been stale longest; never a fresh reachable or unresolved one. False
  /// when nothing may be given up.
  private func evict(now: UInt64) -> Bool {
    while let due = timers.nextDeadline(), due <= now, let id = timers.popDue(now: now) {
      let slot = Int(id)
      switch state(slot) {
      case .incomplete, .probe:
        forget(slot)
        return true
      case .reachable:
        goStale(slot)
      case .delay, .stale:
        // DELAY's first probe belongs to the service pass: leave it due.
        _ = timers.arm(id, at: deadline(slot))
        return evictStale()
      }
    }
    return evictStale()
  }

  private func evictStale() -> Bool {
    guard words[1] != 0 else { return false }
    remove(Int(words[1]) - 1)
    return true
  }

  /// Egress-side lookup. A cached address is returned in REACHABLE,
  /// STALE, DELAY and PROBE: NUD never blackholes traffic merely because
  /// confirmation is aging. The first use of a STALE entry enters DELAY;
  /// the service pass starts unicast probing when that delay expires.
  /// `.send` wrote one solicitation into `out`, which must have room for
  /// `NeighborLink.frameBytes`; with less, a lookup that would solicit is
  /// `.unavailable` and changes nothing.
  public func resolve(_ ip: NetAddress, now: UInt64, into out: inout PacketWriter)
    -> NeighborResolution
  {
    guard now >= words[0], usable(ip, now: now) else { return .unavailable }
    words[0] = now
    if let slot = slot(of: ip) {
      advance(slot, now: now)
      switch state(slot) {
      case .incomplete:
        if deadline(slot) > now { return .waiting }
        guard out.remaining >= NeighborLink.frameBytes else { return .unavailable }
        guard tries(slot) < maximum else {
          remove(slot)
          return .unavailable
        }
        setTries(slot, tries(slot) + 1)
        arm(slot, at: now + retry)
        return link.writeProbe(ip, into: &out) ? .send : .unavailable
      case .reachable, .delay, .probe:
        guard let mac = mac(slot) else { return .unavailable }
        return .resolved(mac)
      case .stale:
        guard let mac = mac(slot) else { return .unavailable }
        leaveStale(slot)
        setState(slot, .delay)
        arm(slot, at: now + delay)
        return .resolved(mac)
      }
    }
    guard out.remaining >= NeighborLink.frameBytes else { return .unavailable }
    if index.count == limit { guard evict(now: now) else { return .unavailable } }
    guard let id = index.insert(key(ip)), let slot = index.slot(of: id) else { return .unavailable }
    words[entry(slot)] = 1 << 52  // INCOMPLETE, one probe sent, no link address
    arm(slot, at: now + retry)
    return link.writeProbe(ip, into: &out) ? .send : .unavailable
  }

  /// Begin a service pass at `now`; false when the clock went backwards.
  /// Follow with `serviceNext(into:)` until it returns false.
  public func startService(now: UInt64) -> Bool {
    guard now >= words[0] else { return false }
    words[0] = now
    return true
  }

  /// Timer-driven retransmission and state advance, in deadline order.
  /// True when one due probe was written into `out`: send it and call
  /// again. False when nothing more is due, or when `out` has less room
  /// than `NeighborLink.frameBytes` (nothing changes; what is due stays
  /// due). Failed resolutions and dead neighbors are removed after the same
  /// bounded attempt count; callers observe `.unavailable` on their next
  /// resolution attempt. The cost is per due deadline, whatever the cache
  /// holds.
  public func serviceNext(into out: inout PacketWriter) -> Bool {
    guard out.remaining >= NeighborLink.frameBytes else { return false }
    let now = words[0]
    while let id = timers.popDue(now: now) {
      let slot = Int(id)
      guard let ip = address(slot) else { continue }
      switch state(slot) {
      case .incomplete:
        guard tries(slot) < maximum else {
          forget(slot)
          continue
        }
        setTries(slot, tries(slot) + 1)
        arm(slot, at: now + retry)
        if link.writeProbe(ip, into: &out) { return true }
      case .reachable:
        goStale(slot)
      case .stale:
        break
      case .delay:
        guard let mac = mac(slot) else { continue }
        setState(slot, .probe)
        setTries(slot, 1)
        arm(slot, at: now + retry)
        if link.writeRefreshProbe(ip, mac: mac, into: &out) { return true }
      case .probe:
        guard let mac = mac(slot), tries(slot) < maximum else {
          forget(slot)
          continue
        }
        setTries(slot, tries(slot) + 1)
        arm(slot, at: now + retry)
        if link.writeRefreshProbe(ip, mac: mac, into: &out) { return true }
      }
    }
    return false
  }

  /// Earliest timer the caller must service, nil when no neighbor has a
  /// pending deadline. STALE has no timer until traffic uses it, exactly
  /// as RFC 4861 specifies.
  public func nextDeadline() -> UInt64? { timers.nextDeadline() }

  /// Install link-address evidence that is not a solicited reachability
  /// confirmation, such as the target link-layer option of a validated
  /// ICMPv6 Redirect. RFC 4861 uses that evidence as address resolution,
  /// not as proof of bidirectional reachability: a new or changed mapping
  /// becomes STALE, while an unchanged stronger state is left alone. False,
  /// changing nothing, for an unusable neighbor or link address, a backward
  /// clock, or a full cache with nothing it may evict.
  @discardableResult
  public func learn(_ ip: NetAddress, mac peer: LinkAddress, now: UInt64) -> Bool {
    guard now >= words[0], usable(ip, now: now), peer.isUnicast, peer != link.mac else {
      return false
    }
    words[0] = now
    if let slot = slot(of: ip) {
      if mac(slot) == peer { return true }
      if state(slot) != .stale { goStale(slot) }
      words[entry(slot)] = peer.value | Self.hasMac | 2 << 48  // STALE, no probes sent
      return true
    }
    if index.count == limit { guard evict(now: now) else { return false } }
    guard let id = index.insert(key(ip)), let slot = index.slot(of: id) else { return false }
    words[entry(slot)] = peer.value | Self.hasMac | 2 << 48  // STALE, no probes sent
    words[entry(slot) + 1] = 0
    appendStaleList(slot)
    return true
  }

  /// A wire-level solicited reply confirms reachability. Confirmations
  /// are accepted only while resolution or probing is outstanding; an
  /// unsolicited reply never creates or replaces a reachable mapping.
  /// ARP cannot carry a solicited bit, so the outstanding-probe check is
  /// the entire proof.
  public func confirm(_ frame: PacketBytes, now: UInt64) -> Bool {
    guard now >= words[0], now <= UInt64.max - lifetime else { return false }
    words[0] = now
    guard let c = link.confirmation(frame), let slot = slot(of: c.ip) else { return false }
    // INCOMPLETE and PROBE are the only states with a solicitation actually
    // on the wire. Their deadline is the next retransmission, not a point at
    // which a reply to the previous probe stops being evidence; the bounded
    // service pass still removes the entry when the attempt budget ends.
    // DELAY has no probe yet, so a neighbor reply cannot prove anything.
    guard state(slot) == .incomplete || state(slot) == .probe else { return false }
    words[entry(slot)] = c.mac.value | Self.hasMac | 1 << 48  // REACHABLE, no probes sent
    arm(slot, at: now + lifetime)
    return true
  }

  /// Upper-layer forward-progress confirmation (for example TCP ACK
  /// advancement) proves reachability without a neighbor probe. It never
  /// creates an entry and never completes first resolution: only a cached
  /// mapping with a link address can be confirmed this way.
  public func confirmReachability(_ ip: NetAddress, now: UInt64) -> Bool {
    guard now >= words[0], now <= UInt64.max - lifetime else { return false }
    words[0] = now
    guard let slot = slot(of: ip), mac(slot) != nil, state(slot) != .incomplete else {
      return false
    }
    if state(slot) == .stale { leaveStale(slot) }
    setState(slot, .reachable)
    setTries(slot, 0)
    arm(slot, at: now + lifetime)
    return true
  }
}
