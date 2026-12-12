private var allNodes: NetAddress { NetAddress(v6High: 0xff02_0000_0000_0000, low: 1) }
private var allRouters: NetAddress { NetAddress(v6High: 0xff02_0000_0000_0000, low: 2) }

private func expiry(_ now: UInt64, _ seconds: UInt32) -> UInt64 {
  if seconds == UInt32.max || UInt64(seconds) > UInt64.max - now { return .max }
  return now + UInt64(seconds)
}
private func expiry64(_ now: UInt64, _ seconds: UInt64) -> UInt64 {
  seconds > UInt64.max - now ? .max : now + seconds
}
private func quad(_ b: PacketBytes, _ at: Int) -> UInt64 {
  UInt64(long(b, at)) << 32 | UInt64(long(b, at + 4))
}

/// Write the Ethernet frame of an ICMPv6 message whose first eight bytes
/// are `type`, zero code and checksum, then `word` (the 32 bits after the
/// checksum), followed by what `body` writes. Hop limit 255.
private func writeSolicitation(
  mac: LinkAddress, source: NetAddress, destination: NetAddress, type: UInt8, bodyBytes: Int,
  into out: inout PacketWriter, body: (inout PacketWriter) -> Bool
) -> Bool {
  let start = out.count
  guard start == 0, out.remaining >= 62 + bodyBytes else { return false }
  _ = out.append(multicastMac(destination))
  _ = out.append(mac)
  _ = out.append(word: 0x86dd)
  _ = out.append(long: 0x6000_0000)
  _ = out.append(word: UInt16(8 + bodyBytes))
  _ = out.append(58)
  _ = out.append(255)
  _ = out.append(source)
  _ = out.append(destination)
  _ = out.append(type)
  _ = out.append(zeros: 7)
  guard body(&out), out.count == 62 + bodyBytes else { return false }
  out.set(word: 56, UInt16(truncatingIfNeeded: 0xffff ^ ndSum(out.written, 8 + bodyBytes)))
  return true
}

public enum AddressUse: Equatable, Sendable { case tentative, preferred, deprecated, duplicate }

/// Where an interface's identifiers come from: the stable identifier of a
/// prefix, and fresh random bits for temporary addresses.
public protocol AddressIdentifiers {
  /// The identifier of the stable address for `prefix` (the first 64 bits
  /// of the address; the identifier is the last 64, first byte most
  /// significant). The attempt starts at zero and grows by one each time
  /// duplicate address detection refuses the address made from the
  /// previous answer.
  mutating func stable(prefix: UInt64, attempt: UInt8) -> UInt64
  /// Fresh random bits on every call.
  mutating func random() -> UInt64
}

/// Temporary addresses (RFC 8981): beside the stable address of a prefix,
/// a random one that is replaced before it stops being preferred and never
/// lives longer than `validSeconds`.
public struct TemporaryAddressPolicy: Equatable, Sendable {
  public var preferredSeconds: UInt32
  public var validSeconds: UInt32
  /// Each address gives up a random part of its preferred lifetime, at
  /// most this much, so hosts started together do not change together.
  public var desyncSeconds: UInt32
  public init(
    preferredSeconds: UInt32 = 86_400, validSeconds: UInt32 = 172_800, desyncSeconds: UInt32 = 600
  ) {
    self.preferredSeconds = preferredSeconds
    self.validSeconds = validSeconds
    self.desyncSeconds = desyncSeconds
  }
}

/// Identifiers set aside by RFC 5453 (subnet-router and reserved anycast)
/// and the IANA Ethernet block cannot name a host.
public func usableIdentifier(_ identifier: UInt64) -> Bool {
  identifier != 0 && identifier >> 16 != 0x0200_5eff_fe00
    && !(identifier >= 0xfdff_ffff_ffff_ff80 && identifier <= 0xfdff_ffff_ffff_ffff)
}

/// A 256-bit secret, first byte most significant in `word0`.
public struct AddressSecret: Sendable {
  let word0: UInt64, word1: UInt64, word2: UInt64, word3: UInt64
  public init(_ word0: UInt64, _ word1: UInt64, _ word2: UInt64, _ word3: UInt64) {
    self.word0 = word0
    self.word1 = word1
    self.word2 = word2
    self.word3 = word3
  }
  func update(_ hash: inout Sha256) {
    hash.update(quad: word0)
    hash.update(quad: word1)
    hash.update(quad: word2)
    hash.update(quad: word3)
  }
}

/// RFC 7217 identifiers: stable for a prefix, different between prefixes,
/// interfaces and networks, and saying nothing about the hardware address.
/// `interface` names the interface (any constant the owner keeps across
/// boots), `network` the attachment where one is known (an SSID, else the
/// empty name), and `secret` is the host's own key. The identifier is the
/// first eight bytes of SHA-256 over the prefix, the two names each behind
/// its length, the attempt and the secret.
///
/// Random bits are SHA-256 over `seed` and a counter: the owner draws the
/// seed from its entropy source when the interface comes up, so the draws
/// of one activation say nothing about another's.
public struct OpaqueAddressIdentifiers: AddressIdentifiers, Sendable {
  public let interface: InterfaceName, network: InterfaceName
  private let secret: AddressSecret, seed: AddressSecret
  private var draws: UInt64 = 0
  public init(
    interface: InterfaceName, network: InterfaceName = InterfaceName(), secret: AddressSecret,
    seed: AddressSecret
  ) {
    self.interface = interface
    self.network = network
    self.secret = secret
    self.seed = seed
  }
  private func update(_ hash: inout Sha256, _ name: InterfaceName) {
    hash.update(UInt8(truncatingIfNeeded: name.count))
    var at = 0
    while at < name.count {
      hash.update(name[at])
      at += 1
    }
  }
  public func stable(prefix: UInt64, attempt: UInt8) -> UInt64 {
    var hash = Sha256()
    hash.update(quad: prefix)
    update(&hash, interface)
    update(&hash, network)
    hash.update(attempt)
    secret.update(&hash)
    return hash.finish().quad(at: 0)
  }
  public mutating func random() -> UInt64 {
    var hash = Sha256()
    seed.update(&hash)
    hash.update(quad: draws)
    draws &+= 1
    return hash.finish().quad(at: 0)
  }
}

/// One configured address and what it may be used for.
public struct ConfiguredAddressRecord: Equatable, Sendable {
  public let address: NetAddress
  public let use: AddressUse
  /// A temporary address is the one to prefer as a source (RFC 6724 rule 7).
  public let temporary: Bool
}

/// Per-link IPv6 host state: the default routers a link advertises, the
/// prefixes it advertises for address configuration (RFC 4862) and the
/// addresses made from them, each through duplicate address detection.
/// Supply an assigned link-local address and where identifiers come from;
/// no identifier is derived from the NIC MAC. All calls are serialized
/// within one interface epoch, on monotonic seconds.
///
/// Allocation-free (decisions NET-036, NET-051). All state lives in words
/// the owner supplies, sized by `storageWords(capacity:)`; frames are read
/// through `PacketBytes` and written into the caller's `PacketWriter`.
/// A link holds at most `capacityBound` routers, prefixes and addresses,
/// so every operation is bounded by that constant whatever the link
/// advertises. Copies of this value name the same storage.
///
/// Storage layout, in 64-bit words:
///   0 last time seen, 1 next review (max: none), 2 routers held,
///   3 prefixes held, 4 addresses held, 5...7 unused,
///   then `capacity` routers of three words (address high and low, valid
///   until), `capacity` prefixes of three words (prefix, valid until,
///   preferred until) and `capacity` addresses of eight words (prefix,
///   identifier, valid until, preferred until, next probe, valid cap,
///   preferred cap, and flags: bit 0 duplicate, bit 1 temporary, bits
///   8...15 probes sent). Each list is dense and in the order it was made.
public struct RouterDiscoveryTable {
  public let link: NeighborLink
  public let temporary: TemporaryAddressPolicy?
  private let words: UnsafeMutableBufferPointer<UInt64>
  private let limit: Int, retries: Int, interval: UInt32

  private static var header: Int { 8 }
  private static var routerWords: Int { 3 }
  private static var prefixWords: Int { 3 }
  private static var entryWords: Int { 8 }
  private static var duplicateBit: UInt64 { 1 }
  private static var temporaryBit: UInt64 { 2 }
  /// How many replacements a refused address gets (RFC 7217 IDGEN_RETRIES,
  /// RFC 8981 TEMP_IDGEN_RETRIES).
  private static var regenerations: Int { 3 }

  /// The most routers, prefixes and addresses one link can be formatted for.
  public static var capacityBound: Int { 64 }
  /// Room the longest frame written here needs.
  public static var frameBytes: Int { 78 }

  /// Words of storage for `capacity` routers, prefixes and addresses; nil
  /// outside 1...capacityBound.
  public static func storageWords(capacity: Int) -> Int? {
    guard capacity >= 1, capacity <= capacityBound else { return nil }
    return header + capacity * (routerWords + prefixWords + entryWords)
  }

  /// Format `storage` as a link that has heard nothing. Nil when the link
  /// address is not link-local IPv6, a parameter is out of range or the
  /// storage is shorter than `storageWords(capacity:)`.
  public init?(
    formatting storage: UnsafeMutableBufferPointer<UInt64>, link: NeighborLink, capacity: Int = 16,
    dadTransmits: Int = 1, retransmitSeconds: UInt32 = 1, temporary: TemporaryAddressPolicy? = nil
  ) {
    self.init(
      attaching: storage, link: link, capacity: capacity, dadTransmits: dadTransmits,
      retransmitSeconds: retransmitSeconds, temporary: temporary)
    for i in 0..<Self.header { words[i] = 0 }
    words[1] = .max
  }

  /// Use `storage` a link was formatted in with the same parameters. Nil
  /// under the conditions of `init(formatting:)`.
  public init?(
    attaching storage: UnsafeMutableBufferPointer<UInt64>, link: NeighborLink, capacity: Int = 16,
    dadTransmits: Int = 1, retransmitSeconds: UInt32 = 1, temporary: TemporaryAddressPolicy? = nil
  ) {
    guard link.address.isLinkLocalV6, let needed = Self.storageWords(capacity: capacity),
      storage.count >= needed, dadTransmits >= 1, dadTransmits <= 8, retransmitSeconds >= 1,
      retransmitSeconds <= 60
    else { return nil }
    words = storage
    self.link = link
    self.temporary = temporary
    limit = capacity
    retries = dadTransmits
    interval = retransmitSeconds
  }

  // Invariant for every accessor below: an index is below its list's
  // count, which is at most `limit`, and `storageWords(capacity: limit)`
  // words were checked at formatting.
  private var last: UInt64 {
    get { words[0] }
    nonmutating set { words[0] = newValue }
  }
  private var review: UInt64 {
    get { words[1] }
    nonmutating set { words[1] = newValue }
  }
  /// Default routers held.
  public var routerCount: Int { Int(words[2]) }
  private var prefixCount: Int { Int(words[3]) }
  /// Addresses held, in any state.
  public var addressCount: Int { Int(words[4]) }
  private func router(_ i: Int) -> Int { Self.header + i * Self.routerWords }
  private func prefix(_ i: Int) -> Int { Self.header + limit * Self.routerWords + i * Self.prefixWords }
  private func entry(_ i: Int) -> Int {
    Self.header + limit * (Self.routerWords + Self.prefixWords) + i * Self.entryWords
  }

  /// Drop the records of one list that `expired` names, keeping the order
  /// of the rest. Returns how many stay.
  private func compact(count: Int, base: Int, width: Int, expired: (Int) -> Bool) -> Int {
    var kept = 0
    var i = 0
    while i < count {
      let from = base + i * width
      if !expired(from) {
        let to = base + kept * width
        if to != from {
          var w = 0
          while w < width {
            words[to + w] = words[from + w]
            w += 1
          }
        }
        kept += 1
      }
      i += 1
    }
    return kept
  }

  /// A temporary address is replaced this long before it stops being
  /// preferred: the time its successor needs to pass duplicate detection.
  private var regenerationAdvance: UInt64 {
    2 + UInt64(Self.regenerations) * UInt64(retries) * UInt64(interval)
  }

  /// Move to `now`: forget what expired and make the addresses that are
  /// due. False, changing nothing, when `now` is before the last call.
  public func advance<I: AddressIdentifiers>(to now: UInt64, identifiers: inout I) -> Bool {
    guard now >= last, now != .max else { return false }
    last = now
    words[4] = UInt64(
      compact(count: addressCount, base: entry(0), width: Self.entryWords) { words[$0 + 2] <= now })
    words[2] = UInt64(
      compact(count: routerCount, base: router(0), width: Self.routerWords) { words[$0 + 2] <= now })
    words[3] = UInt64(
      compact(count: prefixCount, base: prefix(0), width: Self.prefixWords) { words[$0 + 1] <= now })
    if now >= review {
      review = .max
      var i = 0
      while i < prefixCount {
        configure(prefix: i, now, &identifiers)
        i += 1
      }
    }
    return true
  }

  /// When the caller must next call in for addresses to be made, if ever.
  public var nextReview: UInt64? { review == .max ? nil : review }

  private func holds(prefix: UInt64, identifier: UInt64) -> Bool {
    var i = 0
    while i < addressCount {
      let at = entry(i)
      if words[at] == prefix, words[at + 1] == identifier { return true }
      i += 1
    }
    return false
  }

  private func append(
    prefix: UInt64, identifier: UInt64, valid: UInt64, preferred: UInt64, validCap: UInt64,
    preferredCap: UInt64, flags: UInt64
  ) {
    let at = entry(addressCount)
    words[at] = prefix
    words[at + 1] = identifier
    words[at + 2] = valid
    words[at + 3] = preferred
    words[at + 4] = 0
    words[at + 5] = validCap
    words[at + 6] = preferredCap
    words[at + 7] = flags
    words[4] += 1
  }

  /// Make the addresses one prefix should have and lacks: one pass over
  /// the address table.
  private func configure<I: AddressIdentifiers>(prefix index: Int, _ now: UInt64, _ identifiers: inout I) {
    let known = prefix(index)
    let prefix = words[known], valid = words[known + 1], preferred = words[known + 2]
    let advance = regenerationAdvance
    let soon = now > UInt64.max - advance ? UInt64.max : now + advance
    var stable = false
    var refusedStable = 0, refusedTemporary = 0
    // How long the newest temporary address stays preferred.
    var freshest: UInt64 = 0
    var i = 0
    while i < addressCount {
      let at = entry(i)
      i += 1
      guard words[at] == prefix else { continue }
      let flags = words[at + 7]
      switch (flags & Self.temporaryBit != 0, flags & Self.duplicateBit != 0) {
      case (false, false): stable = true
      case (false, true): refusedStable += 1
      case (true, true): refusedTemporary += 1
      case (true, false): if words[at + 3] > freshest { freshest = words[at + 3] }
      }
    }
    // The stable address, or after a refusal its next attempt.
    if !stable, refusedStable <= Self.regenerations, addressCount < limit {
      let identifier = identifiers.stable(prefix: prefix, attempt: UInt8(refusedStable))
      if usableIdentifier(identifier), !holds(prefix: prefix, identifier: identifier) {
        append(
          prefix: prefix, identifier: identifier, valid: valid, preferred: preferred,
          validCap: .max, preferredCap: .max, flags: 0)
      }
    }
    guard let policy = temporary else { return }
    if freshest <= soon, refusedTemporary <= Self.regenerations, addressCount < limit {
      let desync =
        policy.desyncSeconds == 0 ? 0 : identifiers.random() % (UInt64(policy.desyncSeconds) + 1)
      let lifetime = UInt64(policy.preferredSeconds)
      let validCap = expiry(now, policy.validSeconds)
      if lifetime > desync, lifetime - desync > advance {
        let preferredCap = expiry64(now, lifetime - desync)
        let preferredUntil = preferred < preferredCap ? preferred : preferredCap
        // A prefix about to stop being preferred is not worth an address.
        var draws = preferredUntil > soon ? 4 : 0
        while draws > 0 {
          draws -= 1
          // The low byte of a draw is the identifier's first byte.
          let identifier = identifiers.random().byteSwapped
          guard usableIdentifier(identifier), !holds(prefix: prefix, identifier: identifier)
          else { continue }
          append(
            prefix: prefix, identifier: identifier, valid: valid < validCap ? valid : validCap,
            preferred: preferredUntil, validCap: validCap, preferredCap: preferredCap,
            flags: Self.temporaryBit)
          freshest = preferredUntil
          break
        }
      }
    }
    // Come back when the newest one nears the end of its preferred time.
    if freshest > soon, freshest - advance < review { review = freshest - advance }
  }

  /// Write a router solicitation. The caller schedules solicitations per
  /// RFC 4861 and rate-limits transmissions. False, writing nothing, when
  /// the writer is not empty or lacks room for the 70-byte frame.
  public func writeRouterSolicitation(into out: inout PacketWriter) -> Bool {
    guard out.count == 0, out.remaining >= 70 else { return false }
    return writeSolicitation(
      mac: link.mac, source: link.address, destination: allRouters, type: 133, bodyBytes: 8,
      into: &out
    ) { out in
      _ = out.append(1)
      _ = out.append(1)
      return out.append(link.mac)
    }
  }

  /// One prefix information option that configures addresses.
  private struct Offer { let prefix: UInt64, valid: UInt32, preferred: UInt32 }

  /// Walk the options of a router advertisement whose ICMPv6 message is
  /// `n` bytes. Nil when an option is malformed, a second source link
  /// address appears or is not `mac`, or more than `capacityBound` prefixes
  /// offer addresses; else how many do. `offer` sees each in order.
  private static func options(
    _ b: PacketBytes, _ n: Int, mac: LinkAddress, offer: (Offer) -> Void
  ) -> Int? {
    var cursor = 70
    var offers = 0
    var hasSource = false
    let end = 54 + n
    while cursor < end {
      guard end - cursor >= 2 else { return nil }
      let len = Int(b[cursor + 1]) * 8
      guard len > 0, len <= end - cursor else { return nil }
      if b[cursor] == 1 {
        guard !hasSource, len == 8, LinkAddress(b, at: cursor + 2) == mac else { return nil }
        hasSource = true
      } else if b[cursor] == 3 {
        guard len == 32 else { return nil }
        let prefix = quad(b, cursor + 16)
        let valid = long(b, cursor + 4)
        let preferred = long(b, cursor + 8)
        // A and L are independent. This path configures addresses only.
        if b[cursor + 2] == 64, b[cursor + 3] & 64 != 0, valid >= preferred, prefix >> 56 != 255,
          prefix >> 54 != 0x3fa, prefix != 0
        {
          guard offers < capacityBound else { return nil }
          offers += 1
          offer(Offer(prefix: prefix, valid: valid, preferred: preferred))
        }
      }
      cursor += len
    }
    return offers
  }

  /// Take a router advertisement heard on this link at `now`. False,
  /// changing nothing, when it is not a valid advertisement from a
  /// link-local router, `allowRouter` refuses its address and link
  /// address, or `now` is before the last call.
  public func receiveAdvertisement<I: AddressIdentifiers>(
    _ b: PacketBytes, at now: UInt64, identifiers: inout I,
    allowRouter: (NetAddress, LinkAddress) -> Bool
  ) -> Bool {
    guard now >= last, b.count >= 70, word(b, 12) == 0x86dd, b[14] >> 4 == 6, b[20] == 58,
      b[21] == 255, b[54] == 134, b[55] == 0
    else { return false }
    let n = Int(word(b, 18))
    guard let ip = NetAddress(b, at: 22, family: .v6), let mac = LinkAddress(b, at: 6),
      let dst = NetAddress(b, at: 38, family: .v6), let to = LinkAddress(b, at: 0)
    else { return false }
    guard n >= 16, n <= b.count - 54, ip.isLinkLocalV6, ip != link.address, mac.isUnicast,
      mac != link.mac,
      (dst == link.address && to == link.mac) || (dst == allNodes && to == multicastMac(dst)),
      ndSum(b, n) == 65535, allowRouter(ip, mac),
      Self.options(b, n, mac: mac, offer: { _ in }) != nil,
      advance(to: now, identifiers: &identifiers)
    else { return false }
    let lifetime = word(b, 60)
    var held: Int?
    var i = 0
    while i < routerCount {
      let at = router(i)
      if words[at] == ip.high, words[at + 1] == ip.low {
        held = i
        break
      }
      i += 1
    }
    if let held {
      if lifetime == 0 {
        words[router(held) + 2] = 0
        words[2] = UInt64(
          compact(count: routerCount, base: router(0), width: Self.routerWords) {
            words[$0 + 2] == 0
          })
      } else {
        words[router(held) + 2] = expiry(now, lifetime)
      }
    } else if lifetime > 0, routerCount < limit {
      let at = router(routerCount)
      words[at] = ip.high
      words[at + 1] = ip.low
      words[at + 2] = expiry(now, lifetime)
      words[2] += 1
    }
    // Invariant: the same walk succeeded above, on the same bytes.
    _ = Self.options(b, n, mac: mac) { p in
      var known: Int?
      var i = 0
      while i < prefixCount {
        if words[prefix(i)] == p.prefix {
          known = i
          break
        }
        i += 1
      }
      if let known {
        let at = prefix(known)
        // RFC 4862 §5.5.3(e): an unauthenticated short lifetime cannot
        // shorten an existing address below its remaining time or two hours.
        let remaining = words[at + 1] - now
        if p.valid == UInt32.max || p.valid > 7200 || UInt64(p.valid) > remaining {
          words[at + 1] = expiry(now, p.valid)
        } else if remaining > 7200 {
          words[at + 1] = expiry(now, 7200)
        }
        words[at + 2] = expiry(now, p.preferred)
        let valid = words[at + 1], preferred = words[at + 2]
        var e = 0
        while e < addressCount {
          let entry = entry(e)
          if words[entry] == p.prefix {
            words[entry + 2] = valid < words[entry + 5] ? valid : words[entry + 5]
            words[entry + 3] = preferred < words[entry + 6] ? preferred : words[entry + 6]
          }
          e += 1
        }
        configure(prefix: known, now, &identifiers)
      } else if p.valid > 0, prefixCount < limit {
        let at = prefix(prefixCount)
        words[at] = p.prefix
        words[at + 1] = expiry(now, p.valid)
        words[at + 2] = expiry(now, p.preferred)
        words[3] += 1
        configure(prefix: prefixCount - 1, now, &identifiers)
      }
    }
    return true
  }

  /// The `index`th default router, in the order they were first heard.
  /// Call `advance(to:identifiers:)` first.
  public func router(at index: Int) -> NetAddress? {
    guard index >= 0, index < routerCount else { return nil }
    let at = router(index)
    return NetAddress(v6High: words[at], low: words[at + 1])
  }

  /// The `index`th configured address, in the order they were made, and
  /// its use at `now`. Call `advance(to:identifiers:)` first.
  public func address(at index: Int, now: UInt64) -> ConfiguredAddressRecord? {
    guard index >= 0, index < addressCount else { return nil }
    let at = entry(index)
    let flags = words[at + 7]
    let use: AddressUse =
      flags & Self.duplicateBit != 0
      ? .duplicate
      : Int(flags >> 8 & 0xff) < retries || now < words[at + 4]
        ? .tentative : now < words[at + 3] ? .preferred : .deprecated
    return ConfiguredAddressRecord(
      address: NetAddress(v6High: words[at], low: words[at + 1]), use: use,
      temporary: flags & Self.temporaryBit != 0)
  }

  /// Send the next duplicate address detection probe that is due: the
  /// frame is written into `out`, which must be empty with `frameBytes` of
  /// room, and handed to `send`. Join the solicited-node group and enable
  /// receive BEFORE sending. A failure to send does not start the DAD
  /// timer. Link loss resets the epoch.
  public func probeTentative<I: AddressIdentifiers>(
    at now: UInt64, identifiers: inout I, into out: inout PacketWriter,
    send: (PacketBytes) -> Bool
  ) -> Bool {
    guard advance(to: now, identifiers: &identifiers), now <= UInt64.max - UInt64(interval),
      out.count == 0, out.remaining >= Self.frameBytes
    else { return false }
    var i = 0
    while i < addressCount {
      let at = entry(i)
      let flags = words[at + 7]
      if flags & Self.duplicateBit == 0, Int(flags >> 8 & 0xff) < retries, now >= words[at + 4] {
        let target = NetAddress(v6High: words[at], low: words[at + 1])
        guard
          writeSolicitation(
            mac: link.mac, source: .unspecified(.v6), destination: solicited(target), type: 135,
            bodyBytes: 16, into: &out, body: { $0.append(target) }),
          send(out.written)
        else { return false }
        words[at + 7] = flags + (1 << 8)
        words[at + 4] = now + UInt64(interval)
        return true
      }
      i += 1
    }
    return false
  }

  /// Take a neighbor solicitation or advertisement that shows another
  /// node holding an address still under duplicate detection: the address
  /// becomes a duplicate and its replacement is made. Feed only ingress
  /// from this link, excluding a locally looped copy of our own multicast
  /// send (the MAC alone cannot distinguish duplicates).
  public func observeConflict<I: AddressIdentifiers>(
    _ b: PacketBytes, at now: UInt64, identifiers: inout I
  ) -> Bool {
    guard b.count >= 78, advance(to: now, identifiers: &identifiers),
      let from = LinkAddress(b, at: 6), from.isUnicast, b[54] == 135 || b[54] == 136,
      let opts = ndOptions(b, type: b[54]), let target = NetAddress(b, at: 62, family: .v6),
      let dst = NetAddress(b, at: 38, family: .v6), let source = NetAddress(b, at: 22, family: .v6),
      let to = LinkAddress(b, at: 0)
    else { return false }
    var found: Int?
    var i = 0
    while i < addressCount {
      let at = entry(i)
      let flags = words[at + 7]
      if words[at] == target.high, words[at + 1] == target.low, flags & Self.duplicateBit == 0,
        Int(flags >> 8 & 0xff) < retries || now < words[at + 4]
      {
        found = at
        break
      }
      i += 1
    }
    guard let found else { return false }
    if b[54] == 135 {
      guard source.isUnspecified, dst == solicited(target), opts.link == nil,
        to == multicastMac(dst)
      else { return false }
    } else {
      guard validNextHop(source),
        (dst == allNodes && b[58] & 0x40 == 0 && to == multicastMac(dst))
          || (dst == target && to == link.mac)
      else { return false }
    }
    words[found + 7] |= Self.duplicateBit
    // The refused address is replaced by the next attempt at once.
    i = 0
    while i < prefixCount {
      if words[prefix(i)] == target.high {
        configure(prefix: i, now, &identifiers)
        break
      }
      i += 1
    }
    return true
  }
}
