/// A single Ethernet interface, address and driver epoch. Construct only
/// after DAD/address assignment. Routes select an on-link next hop before
/// lookup. ARP and ND establish reachability, not peer authentication.
public struct NeighborInterface: Equatable {
  public let mac: [UInt8], address: [UInt8]
  public init?(mac: [UInt8], address: [UInt8]) {
    guard unicastMac(mac), validNextHop(address) else { return nil }
    self.mac = mac
    self.address = address
  }
  public func probe(_ target: [UInt8]) -> [UInt8]? {
    guard target.count == address.count, validNextHop(target), target != address else { return nil }
    if address.count == 4 { return arp(1, to: broadcast, peer: [0, 0, 0, 0, 0, 0], ip: target) }
    let dst = solicited(target)
    return nd(135, to: multicastMac(dst), ip: dst, target: target, flags: 0)
  }

  /// Unicast reachability probe for a previously resolved neighbor. NUD
  /// probes go to the cached link address and target address, unlike the
  /// multicast/broadcast solicitation used for first resolution. ARP has
  /// no separate NUD wire type; a unicast ARP request is the equivalent
  /// refresh exchange. The ARP target-hardware field remains zero because
  /// that field is part of the request, not the Ethernet destination.
  public func refreshProbe(_ target: [UInt8], mac peerMac: [UInt8]) -> [UInt8]? {
    guard target.count == address.count, validNextHop(target), target != address,
      unicastMac(peerMac), peerMac != mac
    else { return nil }
    if address.count == 4 { return arp(1, to: peerMac, peer: [0, 0, 0, 0, 0, 0], ip: target) }
    return nd(135, to: peerMac, ip: target, target: target, flags: 0)
  }
  private func arp(_ op: UInt8, to: [UInt8], peer: [UInt8], ip: [UInt8]) -> [UInt8] {
    var b = to + mac
    b += [8, 6, 0, 1, 8, 0, 6, 4, 0, op]
    b += mac
    b += address
    b += peer
    b += ip
    return b
  }
  private func nd(_ type: UInt8, to: [UInt8], ip: [UInt8], target: [UInt8], flags: UInt8) -> [UInt8]
  {
    var b = to + mac
    b += [0x86, 0xdd, 0x60, 0, 0, 0, 0, 32, 58, 255]
    b += address
    b += ip
    b += [type, 0, 0, 0, flags, 0, 0, 0]
    b += target
    b += [type == 135 ? 1 : 2, 1]
    b += mac
    putWord(&b, 56, 0xffff ^ ndSum(b, 32))
    return b
  }
  /// Only answer requests for our configured address. Do not create a
  /// cache entry for an unsolicited sender (including a duplicate probe).
  public func reply(_ b: [UInt8]) -> [UInt8]? {
    guard b.count >= 14 else { return nil }
    let sender = Array(b[6..<12])
    let to = Array(b[0..<6])
    guard unicastMac(sender), sender != mac else { return nil }
    if address.count == 4 {
      guard goodArp(b, op: 1), to == mac || to == broadcast, b[38..<42].elementsEqual(address)
      else { return nil }
      let peer = Array(b[28..<32])
      guard validNextHop(peer) || peer == [0, 0, 0, 0] else { return nil }
      return arp(2, to: sender, peer: sender, ip: peer)
    }
    guard let opts = ndOptions(b, type: 135), b[62..<78].elementsEqual(address) else { return nil }
    let peer = Array(b[22..<38])
    let dst = Array(b[38..<54])
    let group = solicited(address)
    guard (dst == address && to == mac) || (dst == group && to == multicastMac(group)) else {
      return nil
    }
    if peer.allSatisfy({ $0 == 0 }) {
      guard opts.link == nil, dst == group else { return nil }
      let all: [UInt8] = [0xff, 2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1]
      return nd(136, to: multicastMac(all), ip: all, target: address, flags: 0x20)
    }
    guard validNextHop(peer), opts.link == nil || opts.link == sender else { return nil }
    return nd(136, to: sender, ip: peer, target: address, flags: 0x60)
  }
  fileprivate func confirmation(_ b: [UInt8]) -> (ip: [UInt8], mac: [UInt8])? {
    guard b.count >= 14, b[0..<6].elementsEqual(mac) else { return nil }
    let sender = Array(b[6..<12])
    guard unicastMac(sender), sender != mac else { return nil }
    if address.count == 4 {
      guard goodArp(b, op: 2), b[32..<38].elementsEqual(mac), b[38..<42].elementsEqual(address)
      else { return nil }
      return (Array(b[28..<32]), sender)
    }
    guard let opts = ndOptions(b, type: 136), b[58] & 0x40 != 0, b[38..<54].elementsEqual(address),
      validNextHop(Array(b[22..<38])), opts.link == sender
    else { return nil }
    return (Array(b[62..<78]), sender)
  }
}
private let broadcast: [UInt8] = [255, 255, 255, 255, 255, 255]
func unicastMac(_ m: [UInt8]) -> Bool {
  m.count == 6 && m[0] & 1 == 0 && m.contains(where: { $0 != 0 })
}
func validNextHop(_ ip: [UInt8]) -> Bool {
  if ip.count == 4 { return ip[0] != 0 && ip[0] != 127 && ip[0] < 224 }
  return ip.count == 16 && ip[0] != 255 && ip.contains(where: { $0 != 0 })
    && !(ip.prefix(15).allSatisfy { $0 == 0 } && ip[15] == 1)
}
func solicited(_ target: [UInt8]) -> [UInt8] {
  [0xff, 2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0xff] + target.suffix(3)
}
func multicastMac(_ ip: [UInt8]) -> [UInt8] { [0x33, 0x33] + ip.suffix(4) }
private func goodArp(_ b: [UInt8], op: UInt8) -> Bool {
  b.count >= 42 && b[12..<22].elementsEqual([8, 6, 0, 1, 8, 0, 6, 4, 0, op])
    && b[6..<12].elementsEqual(b[22..<28])
}
func ndSum(_ b: [UInt8], _ n: Int) -> UInt32 {
  let sum = sumBytes(b, 22, 32, UInt32(n) + 58)
  return sumBytes(b, 54, n, sum)
}
struct NdOptions { let link: [UInt8]? }
func ndOptions(_ b: [UInt8], type: UInt8) -> NdOptions? {
  guard b.count >= 78, word(b, 12) == 0x86dd, b[14] >> 4 == 6, b[20] == 58, b[21] == 255,
    b[54] == type, b[55] == 0
  else { return nil }
  let n = Int(word(b, 18))
  guard n >= 24, n <= b.count - 54, ndSum(b, n) == 65535 else { return nil }
  var next = 78
  var link: [UInt8]?
  while next < 54 + n {
    guard next + 2 <= 54 + n else { return nil }
    let bytes = Int(b[next + 1]) * 8
    guard bytes > 0, bytes <= 54 + n - next else { return nil }
    if b[next] == (type == 135 ? 1 : 2) {
      guard link == nil, bytes == 8 else { return nil }
      link = Array(b[(next + 2)..<(next + 8)])
    }
    next += bytes
  }
  return NdOptions(link: link)
}
public enum NeighborStep: Equatable {
  case send([UInt8])
  case resolved([UInt8])
  case waiting, unavailable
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

/// Bounded solicited-only cache with RFC 4861 NUD state. The owner
/// serializes per-interface calls using one monotonic clock and discards
/// the table on readdress or restart. `deadline` is state-specific: the
/// next retransmission in INCOMPLETE/PROBE, reachability expiry in
/// REACHABLE, and the first unicast probe time in DELAY.
public struct NeighborTable {
  private struct Entry {
    let ip: [UInt8]
    var mac: [UInt8]?
    var state: NeighborReachability
    var deadline: UInt64
    /// Probes already transmitted in the current resolution/probe round.
    var tries: Int
  }
  public let interface: NeighborInterface
  private let limit: Int, retry: UInt64, lifetime: UInt64, delay: UInt64, maximum: Int
  private var entries: [Entry] = [], last: UInt64 = 0
  public init?(
    interface: NeighborInterface, limit: Int, retryNs: UInt64, reachableNs: UInt64,
    attempts: Int = 3, delayNs: UInt64 = 5_000_000_000
  ) {
    guard (1...4096).contains(limit), retryNs > 0, reachableNs > 0,
      (1...8).contains(attempts), delayNs > 0
    else { return nil }
    self.interface = interface
    self.limit = limit
    retry = retryNs
    lifetime = reachableNs
    self.delay = delayNs
    maximum = attempts
  }

  private func usable(_ ip: [UInt8], now: UInt64) -> Bool {
    now <= UInt64.max - max(retry, max(lifetime, delay)) && ip.count == interface.address.count
      && validNextHop(ip) && ip != interface.address
  }

  /// Current NUD state for a cached target, nil when absent. REACHABLE
  /// expiry is lazy: the state reported here has already been advanced to
  /// STALE when its deadline passed.
  public mutating func state(of ip: [UInt8], now: UInt64) -> NeighborReachability? {
    guard let i = entries.firstIndex(where: { $0.ip == ip }) else { return nil }
    advanceTimerState(at: i, now: now)
    return entries.indices.contains(i) ? entries[i].state : nil
  }

  /// Advance only timer-driven state, never retransmitting.
  /// PROBE/INCOMPLETE retransmission is the
  /// service loop's job because it emits frames; resolve() still handles
  /// its own first-use transitions.
  private mutating func advanceTimerState(at index: Int, now: UInt64) {
    guard entries.indices.contains(index) else { return }
    if entries[index].state == .reachable, entries[index].deadline <= now {
      entries[index].state = .stale
      entries[index].deadline = now
    }
  }

  /// Egress-side lookup. A cached address is returned in REACHABLE,
  /// STALE, DELAY and PROBE: NUD never blackholes traffic merely because
  /// confirmation is aging. The first use of a STALE entry enters DELAY;
  /// service() starts unicast probing when that delay expires.
  public mutating func resolve(_ ip: [UInt8], now: UInt64) -> NeighborStep {
    guard now >= last, usable(ip, now: now) else { return .unavailable }
    last = now
    if let i = entries.firstIndex(where: { $0.ip == ip }) {
      advanceTimerState(at: i, now: now)
      switch entries[i].state {
      case .incomplete:
        if entries[i].deadline > now { return .waiting }
        guard entries[i].tries < maximum else {
          entries.remove(at: i)
          return .unavailable
        }
        entries[i].tries += 1
        entries[i].deadline = now + retry
        guard let frame = interface.probe(ip) else { return .unavailable }
        return .send(frame)
      case .reachable:
        guard let mac = entries[i].mac else { return .unavailable }
        return .resolved(mac)
      case .stale:
        entries[i].state = .delay
        entries[i].deadline = now + delay
        guard let mac = entries[i].mac else { return .unavailable }
        return .resolved(mac)
      case .delay, .probe:
        guard let mac = entries[i].mac else { return .unavailable }
        return .resolved(mac)
      }
    }
    if entries.count == limit {
      // Eviction prefers useless state: first entries that have already
      // timed out, then stale cached mappings, never a fresh reachable or
      // unresolved entry ahead of them.
      let victim = entries.firstIndex(where: {
        ($0.state == .incomplete || $0.state == .probe) && $0.deadline <= now
      }) ?? entries.firstIndex(where: { $0.state == .stale })
      guard let i = victim else { return .unavailable }
      entries.remove(at: i)
    }
    entries.append(
      Entry(ip: ip, mac: nil, state: .incomplete, deadline: now + retry, tries: 1))
    guard let frame = interface.probe(ip) else { return .unavailable }
    return .send(frame)
  }

  /// Timer-driven retransmission and state advance. Returns one send step
  /// for every probe due in this service invocation. Failed resolutions
  /// and dead neighbors are removed after the same bounded attempt count;
  /// callers observe `.unavailable` on their next resolution attempt.
  /// Scan cost is bounded by the fixed cache limit and happens only at a
  /// deadline the caller already had to service.
  public mutating func service(now: UInt64) -> [NeighborStep] {
    guard now >= last else { return [] }
    last = now
    var out: [NeighborStep] = []
    var i = 0
    while i < entries.count {
      switch entries[i].state {
      case .incomplete:
        guard entries[i].deadline <= now else { i += 1; continue }
        guard entries[i].tries < maximum else { entries.remove(at: i); continue }
        entries[i].tries += 1
        entries[i].deadline = now + retry
        if let frame = interface.probe(entries[i].ip) { out.append(.send(frame)) }
      case .reachable:
        if entries[i].deadline <= now {
          entries[i].state = .stale
          entries[i].deadline = now
        }
      case .stale:
        break
      case .delay:
        guard entries[i].deadline <= now, let mac = entries[i].mac else { i += 1; continue }
        entries[i].state = .probe
        entries[i].tries = 1
        entries[i].deadline = now + retry
        if let frame = interface.refreshProbe(entries[i].ip, mac: mac) { out.append(.send(frame)) }
      case .probe:
        guard entries[i].deadline <= now else { i += 1; continue }
        guard let mac = entries[i].mac, entries[i].tries < maximum else {
          entries.remove(at: i)
          continue
        }
        entries[i].tries += 1
        entries[i].deadline = now + retry
        if let frame = interface.refreshProbe(entries[i].ip, mac: mac) { out.append(.send(frame)) }
      }
      i += 1
    }
    return out
  }

  /// Earliest timer the caller must service, nil when every entry is in a
  /// state with no pending deadline. STALE has no timer until traffic uses
  /// it, exactly as RFC 4861 specifies.
  public func nextDeadline() -> UInt64? {
    var result: UInt64?
    for entry in entries {
      switch entry.state {
      case .incomplete, .reachable, .delay, .probe:
        result = min(result ?? .max, entry.deadline)
      case .stale:
        break
      }
    }
    return result == .max ? nil : result
  }

  /// A wire-level solicited reply confirms reachability. Confirmations
  /// are accepted only while resolution or probing is outstanding; an
  /// unsolicited reply never creates or replaces a reachable mapping.
  /// ARP cannot carry a solicited bit, so the outstanding-probe check is
  /// the entire proof.
  public mutating func confirm(_ frame: [UInt8], now: UInt64) -> Bool {
    guard now >= last, now <= UInt64.max - lifetime else { return false }
    last = now
    guard let c = interface.confirmation(frame),
      let i = entries.firstIndex(where: { $0.ip == c.ip })
    else { return false }
    let state = entries[i].state
    // INCOMPLETE and PROBE are the only states with a solicitation actually
    // on the wire. Their deadline is the next retransmission, not a point at
    // which a reply to the previous probe stops being evidence; the bounded
    // service loop still removes the entry when the attempt budget ends.
    // DELAY has no probe yet, so a neighbor reply cannot prove anything.
    guard state == .incomplete || state == .probe else { return false }
    entries[i].mac = c.mac
    entries[i].state = .reachable
    entries[i].deadline = now + lifetime
    entries[i].tries = 0
    return true
  }

  /// Upper-layer forward-progress confirmation (for example TCP ACK
  /// advancement) proves reachability without a neighbor probe. It never
  /// creates an entry and never completes first resolution: only a cached
  /// mapping with a link address can be confirmed this way.
  public mutating func confirmReachability(_ ip: [UInt8], now: UInt64) -> Bool {
    guard now >= last, now <= UInt64.max - lifetime else { return false }
    last = now
    guard let i = entries.firstIndex(where: { $0.ip == ip }), entries[i].mac != nil
    else { return false }
    switch entries[i].state {
    case .reachable, .stale, .delay, .probe:
      entries[i].state = .reachable
      entries[i].deadline = now + lifetime
      entries[i].tries = 0
      return true
    case .incomplete:
      return false
    }
  }
}
