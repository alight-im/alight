private let allNodes: [UInt8] = [255, 2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1]
private let allRouters: [UInt8] = [255, 2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2]
private let unspecified = [UInt8](repeating: 0, count: 16)
private func linkLocal(_ a: [UInt8]) -> Bool {
  a.count == 16 && a[0] == 0xfe && (a[1] & 0xc0) == 0x80
}
private func solicitation(mac: [UInt8], source: [UInt8], destination: [UInt8], body: [UInt8])
  -> [UInt8]
{
  var bytes = multicastMac(destination) + mac
  bytes += [0x86, 0xdd, 0x60, 0, 0, 0, 0, UInt8(body.count), 58, 255]
  bytes += source
  bytes += destination
  bytes += body
  putWord(&bytes, 56, 0xffff ^ ndSum(bytes, body.count))
  return bytes
}
private func expiry(_ now: UInt64, _ seconds: UInt32) -> UInt64 {
  if seconds == UInt32.max || UInt64(seconds) > UInt64.max - now { return .max }
  return now + UInt64(seconds)
}
private func expiry64(_ now: UInt64, _ seconds: UInt64) -> UInt64 {
  seconds > UInt64.max - now ? .max : now + seconds
}
private struct PrefixOffer { let prefix: [UInt8], valid: UInt32, preferred: UInt32 }
private struct Advertisement {
  let router: [UInt8], lifetime: UInt32, offers: [PrefixOffer]
  init?(_ b: [UInt8], link: NeighborInterface, allowRouter: ([UInt8], [UInt8]) -> Bool) {
    guard b.count >= 70, word(b, 12) == 0x86dd, b[14] >> 4 == 6, b[20] == 58, b[21] == 255,
      b[54] == 134, b[55] == 0
    else { return nil }
    let n = Int(word(b, 18))
    let ip = Array(b[22..<38])
    let mac = Array(b[6..<12])
    let dst = Array(b[38..<54])
    guard n >= 16, n <= b.count - 54, linkLocal(ip), ip != link.address, unicastMac(mac),
      mac != link.mac,
      (dst == link.address && b[0..<6].elementsEqual(link.mac))
        || (dst == allNodes && b[0..<6].elementsEqual(multicastMac(dst))),
      ndSum(b, n) == 65535, allowRouter(ip, mac)
    else { return nil }
    var cursor = 70
    var offers: [PrefixOffer] = []
    var hasSource = false
    let end = 54 + n
    while cursor < end {
      guard end - cursor >= 2 else { return nil }
      let len = Int(b[cursor + 1]) * 8
      guard len > 0, len <= end - cursor else { return nil }
      if b[cursor] == 1 {
        guard !hasSource, len == 8, b[(cursor + 2)..<(cursor + 8)].elementsEqual(mac) else {
          return nil
        }
        hasSource = true
      } else if b[cursor] == 3 {
        guard len == 32 else { return nil }
        let prefix = Array(b[(cursor + 16)..<(cursor + 24)])
        let valid = word(b, cursor + 4) << 16 | word(b, cursor + 6)
        let pref = word(b, cursor + 8) << 16 | word(b, cursor + 10)
        // A and L are independent. This path configures addresses only.
        if b[cursor + 2] == 64, b[cursor + 3] & 64 != 0, valid >= pref, prefix[0] != 255,
          !(prefix[0] == 0xfe && prefix[1] & 0xc0 == 0x80), prefix.contains(where: { $0 != 0 })
        {
          guard offers.count < 64 else { return nil }
          offers.append(.init(prefix: prefix, valid: valid, preferred: pref))
        }
      }
      cursor += len
    }
    self.router = ip
    lifetime = word(b, 60)
    self.offers = offers
  }
}
public enum AddressUse: Equatable { case tentative, preferred, deprecated, duplicate }
/// How an interface chooses the interface identifiers of the addresses it
/// configures from advertised prefixes.
public struct AddressGeneration {
  /// Temporary addresses (RFC 8981): beside the stable address of a
  /// prefix, a random one that is replaced before it stops being preferred
  /// and never lives longer than `validSeconds`.
  public struct Temporary {
    /// Fresh random bits on every call.
    public var random: () -> UInt64
    public var preferredSeconds: UInt32
    public var validSeconds: UInt32
    /// Each address gives up a random part of its preferred lifetime, at
    /// most this much, so hosts started together do not change together.
    public var desyncSeconds: UInt32
    public init(
      random: @escaping () -> UInt64, preferredSeconds: UInt32 = 86_400,
      validSeconds: UInt32 = 172_800, desyncSeconds: UInt32 = 600
    ) {
      self.random = random
      self.preferredSeconds = preferredSeconds
      self.validSeconds = validSeconds
      self.desyncSeconds = desyncSeconds
    }
  }
  /// The identifier of the stable address for a prefix (8 bytes each). The
  /// attempt starts at zero and grows by one each time duplicate address
  /// detection refuses the address made from the previous answer.
  public var stable: (_ prefix: [UInt8], _ attempt: UInt8) -> [UInt8]
  public var temporary: Temporary?
  public init(
    stable: @escaping (_ prefix: [UInt8], _ attempt: UInt8) -> [UInt8], temporary: Temporary? = nil
  ) {
    self.stable = stable
    self.temporary = temporary
  }
  /// RFC 7217: identifiers that are stable for a prefix, differ between
  /// prefixes, interfaces and networks, and say nothing about the hardware
  /// address. `interface` names the interface (any constant the owner
  /// keeps across boots), `network` the attachment where one is known (an
  /// SSID, else empty), and `secret` is the host's own key.
  public static func opaque(
    interface: [UInt8], network: [UInt8] = [], secret: [UInt8],
    sha256: @escaping ([UInt8]) -> [UInt8], temporary: Temporary? = nil
  ) -> AddressGeneration {
    AddressGeneration(
      stable: { prefix, attempt in
        var input = prefix
        input.append(UInt8(truncatingIfNeeded: interface.count))
        input += interface
        input.append(UInt8(truncatingIfNeeded: network.count))
        input += network
        input.append(attempt)
        input += secret
        return Array(sha256(input).prefix(8))
      }, temporary: temporary)
  }
  /// Identifiers set aside by RFC 5453 (subnet-router and reserved anycast)
  /// and the IANA Ethernet block cannot name a host.
  static func usable(_ identifier: [UInt8]) -> Bool {
    guard identifier.count == 8, identifier.contains(where: { $0 != 0 }) else { return false }
    if identifier[0..<6].elementsEqual([0x02, 0x00, 0x5e, 0xff, 0xfe, 0x00]) { return false }
    if identifier[0..<7].elementsEqual([0xfd, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff]),
      identifier[7] >= 0x80
    {
      return false
    }
    return true
  }
}
/// One configured address and what it may be used for.
public struct ConfiguredAddress: Equatable {
  public let address: [UInt8]
  public let use: AddressUse
  /// A temporary address is the one to prefer as a source (RFC 6724 rule 7).
  public let temporary: Bool
}
/// Per-link IPv6 host state. Supply an assigned link-local address and how
/// identifiers are made; no identifier is derived from the NIC MAC.
/// All calls are serialized within one interface epoch, on monotonic seconds.
public struct RouterDiscovery {
  private struct Router {
    let ip: [UInt8]
    var until: UInt64
  }
  private struct Entry {
    let ip: [UInt8]
    var valid: UInt64, preferred: UInt64, probes: Int = 0, next: UInt64 = 0, duplicate = false
    var temporary = false
    /// A temporary address never outlives these, whatever is advertised.
    var validCap = UInt64.max, preferredCap = UInt64.max
    var prefix: ArraySlice<UInt8> { ip[0..<8] }
  }
  /// What the link last advertised for a prefix.
  private struct Prefix {
    let prefix: [UInt8]
    var valid: UInt64, preferred: UInt64
  }
  /// How many replacements a refused address gets (RFC 7217 IDGEN_RETRIES,
  /// RFC 8981 TEMP_IDGEN_RETRIES).
  private static let regenerations = 3
  private let link: NeighborInterface, generation: AddressGeneration, limit: Int, retries: Int,
    interval: UInt32
  private var entries: [Entry] = [], routers: [Router] = [], prefixes: [Prefix] = []
  private var last: UInt64 = 0
  /// When addresses next need making: a temporary address nearing the end
  /// of its preferred time, or a refused address awaiting its replacement.
  private var review = UInt64.max
  public init?(
    link: NeighborInterface, identifier: [UInt8], capacity: Int = 16, dadTransmits: Int = 1,
    retransmitSeconds: UInt32 = 1
  ) {
    guard identifier.count == 8, identifier.contains(where: { $0 != 0 }) else { return nil }
    self.init(
      link: link, generation: AddressGeneration(stable: { _, _ in identifier }),
      capacity: capacity, dadTransmits: dadTransmits, retransmitSeconds: retransmitSeconds)
  }
  public init?(
    link: NeighborInterface, generation: AddressGeneration, capacity: Int = 16,
    dadTransmits: Int = 1, retransmitSeconds: UInt32 = 1
  ) {
    guard linkLocal(link.address), (1...64).contains(capacity), (1...8).contains(dadTransmits),
      (1...60).contains(retransmitSeconds)
    else { return nil }
    self.link = link
    self.generation = generation
    limit = capacity
    retries = dadTransmits
    interval = retransmitSeconds
  }
  /// A temporary address is replaced this long before it stops being
  /// preferred: the time its successor needs to pass duplicate detection.
  private var regenerationAdvance: UInt64 {
    2 + UInt64(Self.regenerations) * UInt64(retries) * UInt64(interval)
  }
  private mutating func age(_ now: UInt64) -> Bool {
    guard now >= last, now != .max else { return false }
    last = now
    entries.removeAll { $0.valid <= now }
    routers.removeAll { $0.until <= now }
    prefixes.removeAll { $0.valid <= now }
    if now >= review { configure(now) }
    return true
  }
  /// When the caller must next call in for addresses to be made, if ever.
  public var nextReview: UInt64? { review == .max ? nil : review }
  /// Make the addresses every advertised prefix should have and lacks.
  private mutating func configure(_ now: UInt64) {
    review = .max
    for known in prefixes { configure(known, now) }
  }
  /// Make the addresses one prefix should have and lacks: one pass over
  /// the address table.
  private mutating func configure(_ known: Prefix, _ now: UInt64) {
    let prefix = known.prefix
    let advance = regenerationAdvance
    let soon = now > UInt64.max - advance ? UInt64.max : now + advance
    var stable = false
    var refusedStable = 0, refusedTemporary = 0
    // How long the newest temporary address stays preferred.
    var freshest: UInt64 = 0
    for entry in entries where entry.prefix.elementsEqual(prefix) {
      switch (entry.temporary, entry.duplicate) {
      case (false, false): stable = true
      case (false, true): refusedStable += 1
      case (true, true): refusedTemporary += 1
      case (true, false): freshest = max(freshest, entry.preferred)
      }
    }
    // The stable address, or after a refusal its next attempt.
    if !stable, refusedStable <= Self.regenerations, entries.count < limit {
      let identifier = generation.stable(prefix, UInt8(refusedStable))
      let ip = prefix + identifier
      if AddressGeneration.usable(identifier), !entries.contains(where: { $0.ip == ip }) {
        entries.append(Entry(ip: ip, valid: known.valid, preferred: known.preferred))
      }
    }
    guard let policy = generation.temporary else { return }
    if freshest <= soon, refusedTemporary <= Self.regenerations, entries.count < limit {
      let desync =
        policy.desyncSeconds == 0 ? 0 : policy.random() % (UInt64(policy.desyncSeconds) + 1)
      let lifetime = UInt64(policy.preferredSeconds)
      let validCap = expiry(now, policy.validSeconds)
      if lifetime > desync, lifetime - desync > advance {
        let preferredCap = expiry64(now, lifetime - desync)
        let preferred = min(known.preferred, preferredCap)
        // A prefix about to stop being preferred is not worth an address.
        var draws = preferred > soon ? 4 : 0
        while draws > 0 {
          draws -= 1
          let word = policy.random()
          let identifier = (0..<8).map { UInt8(truncatingIfNeeded: word >> (UInt64($0) * 8)) }
          let ip = prefix + identifier
          guard AddressGeneration.usable(identifier), !entries.contains(where: { $0.ip == ip })
          else { continue }
          entries.append(
            Entry(
              ip: ip, valid: min(known.valid, validCap), preferred: preferred,
              temporary: true, validCap: validCap, preferredCap: preferredCap))
          freshest = preferred
          break
        }
      }
    }
    // Come back when the newest one nears the end of its preferred time.
    if freshest > soon { review = min(review, freshest - advance) }
  }
  /// The caller schedules router solicitations per RFC 4861 and rate-limits transmissions.
  public func routerSolicitation() -> [UInt8] {
    solicitation(
      mac: link.mac, source: link.address, destination: allRouters,
      body: [133, 0, 0, 0, 0, 0, 0, 0, 1, 1] + link.mac)
  }
  public mutating func receiveAdvertisement(
    _ bytes: [UInt8], at now: UInt64,
    allowRouter: ([UInt8], [UInt8]) -> Bool
  ) -> Bool {
    guard now >= last, let ra = Advertisement(bytes, link: link, allowRouter: allowRouter), age(now)
    else { return false }
    if let i = routers.firstIndex(where: { $0.ip == ra.router }) {
      if ra.lifetime == 0 {
        routers.remove(at: i)
      } else {
        routers[i].until = expiry(now, ra.lifetime)
      }
    } else if ra.lifetime > 0, routers.count < limit {
      routers.append(Router(ip: ra.router, until: expiry(now, ra.lifetime)))
    }
    for p in ra.offers {
      let known: Prefix
      if let i = prefixes.firstIndex(where: { $0.prefix == p.prefix }) {
        // RFC 4862 §5.5.3(e): an unauthenticated short lifetime cannot
        // shorten an existing address below its remaining time or two hours.
        let remaining = prefixes[i].valid - now
        if p.valid == UInt32.max || p.valid > 7200 || UInt64(p.valid) > remaining {
          prefixes[i].valid = expiry(now, p.valid)
        } else if remaining > 7200 {
          prefixes[i].valid = expiry(now, 7200)
        }
        prefixes[i].preferred = expiry(now, p.preferred)
        known = prefixes[i]
        for e in entries.indices where entries[e].prefix.elementsEqual(p.prefix) {
          entries[e].valid = min(known.valid, entries[e].validCap)
          entries[e].preferred = min(known.preferred, entries[e].preferredCap)
        }
      } else if p.valid > 0, prefixes.count < limit {
        known = Prefix(
          prefix: p.prefix, valid: expiry(now, p.valid), preferred: expiry(now, p.preferred))
        prefixes.append(known)
      } else {
        continue
      }
      configure(known, now)
    }
    return true
  }
  public mutating func defaultRouters(at now: UInt64) -> [[UInt8]] {
    guard age(now) else { return [] }
    return routers.map { $0.ip }
  }
  public mutating func addresses(at now: UInt64) -> [([UInt8], AddressUse)] {
    configured(at: now).map { ($0.address, $0.use) }
  }
  /// Every configured address, in the order they were made.
  public mutating func configured(at now: UInt64) -> [ConfiguredAddress] {
    guard age(now) else { return [] }
    return entries.map { e in
      let use: AddressUse =
        e.duplicate
        ? .duplicate
        : e.probes < retries || now < e.next
          ? .tentative : now < e.preferred ? .preferred : .deprecated
      return ConfiguredAddress(address: e.ip, use: use, temporary: e.temporary)
    }
  }
  /// Join the solicited-node group and enable receive BEFORE sending.
  /// Failure to send does not start the DAD timer. Link loss resets the epoch.
  public mutating func probeTentative(at now: UInt64, send: ([UInt8]) -> Bool) -> Bool {
    guard age(now), now <= UInt64.max - UInt64(interval),
      let i = entries.firstIndex(where: { !$0.duplicate && $0.probes < retries && now >= $0.next })
    else { return false }
    let target = entries[i].ip
    let frame = solicitation(
      mac: link.mac, source: unspecified, destination: solicited(target),
      body: [135, 0, 0, 0, 0, 0, 0, 0] + target)
    guard send(frame) else { return false }
    entries[i].probes += 1
    entries[i].next = now + UInt64(interval)
    return true
  }
  /// Feed only ingress from this link, excluding a locally looped copy of
  /// our own multicast send (the MAC alone cannot distinguish duplicates).
  public mutating func observeConflict(_ b: [UInt8], at now: UInt64) -> Bool {
    guard b.count >= 78, age(now), unicastMac(Array(b[6..<12])), b[54] == 135 || b[54] == 136,
      let opts = ndOptions(b, type: b[54]),
      let i = entries.firstIndex(where: {
        b[62..<78].elementsEqual($0.ip) && !$0.duplicate && ($0.probes < retries || now < $0.next)
      })
    else { return false }
    let dst = Array(b[38..<54])
    let source = Array(b[22..<38])
    if b[54] == 135 {
      guard source == unspecified, dst == solicited(entries[i].ip), opts.link == nil,
        b[..<6].elementsEqual(multicastMac(dst))
      else { return false }
    } else {
      guard validNextHop(source),
        (dst == allNodes && b[58] & 0x40 == 0 && b[..<6].elementsEqual(multicastMac(dst)))
          || (dst == entries[i].ip && b[..<6].elementsEqual(link.mac))
      else { return false }
    }
    entries[i].duplicate = true
    // The refused address is replaced by the next attempt at once.
    let refused = entries[i].prefix
    if let known = prefixes.first(where: { refused.elementsEqual($0.prefix) }) {
      configure(known, now)
    }
    return true
  }
}
