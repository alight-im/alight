/// Per-interface neighbor/SLAAC runtime (§21.1): the composition layer that
/// drives a `NeighborCache` and, for IPv6 links, a `RouterDiscoveryTable`
/// behind one value. Frames are full Ethernet frames exactly as the
/// mechanisms build and parse them; resolution emits probes, ingress feeds
/// confirmations, replies, advertisements and conflicts. Time is nanoseconds
/// throughout the runtime; the table's second-based lifetimes are converted
/// at the boundary.
///
/// RFC 4861 router solicitation is part of this runtime: activation starts a
/// bounded three-transmission exchange with four-second spacing, a valid
/// router advertisement stops it, and interface activation supplies any
/// randomized initial delay. Resolutions re-drive through `service` using
/// the cache's own deadlines.
///
/// Allocation-free (decisions NET-036, NET-053). The cache and the table
/// live in words their owner supplies; the solicitation exchange is four
/// scalars held inline, so the owner keeps this value where it keeps the
/// interface. Every frame the runtime sends is written into `scratch`, the
/// owner's buffer of at least `frameBytes` bytes, and handed to `emit`
/// before the call returns; the bytes are `emit`'s only for its duration.
public struct NeighborRuntime {
  public let cache: NeighborCache
  public let discovery: RouterDiscoveryTable?
  private var solicitationsActive = false
  private var solicitationAnswered = false
  private var solicitationsSent: UInt8 = 0
  /// `.max`: none.
  private var nextSolicitation: UInt64 = .max

  private static var solicitationIntervalNs: UInt64 { 4_000_000_000 }
  private static var solicitationMaximumDelayNs: UInt64 { 1_000_000_000 }
  private static var solicitationTransmits: UInt8 { 3 }
  private static var second: UInt64 { 1_000_000_000 }

  /// Room `scratch` needs: the longest frame either mechanism writes.
  public static var frameBytes: Int {
    NeighborLink.frameBytes > RouterDiscoveryTable.frameBytes
      ? NeighborLink.frameBytes : RouterDiscoveryTable.frameBytes
  }

  /// Nil when `discovery` is of another link than `cache`.
  public init?(cache: NeighborCache, discovery: RouterDiscoveryTable? = nil) {
    if let discovery { guard discovery.link == cache.link else { return nil } }
    self.cache = cache
    self.discovery = discovery
  }

  public var link: NeighborLink { cache.link }

  /// Egress-side resolution: the wire format needs a next-hop link address.
  /// A `.send` frame has been handed to `emit`; the step passes through so
  /// the caller can queue or drop the datagram. A probe `emit` refuses is
  /// `.unavailable` (its attempt is spent, as a probe lost on the wire).
  /// The cache tracks every probe in flight for `service`-driven
  /// retransmission and unreachability detection.
  public func resolve(
    _ ip: NetAddress, at now: UInt64, scratch: UnsafeMutableRawBufferPointer,
    emit: (PacketBytes) -> Bool
  ) -> NeighborResolution {
    var out = PacketWriter(scratch)
    let step = cache.resolve(ip, now: now, into: &out)
    if step == .send { guard emit(out.written) else { return .unavailable } }
    return step
  }

  /// Whether `frame` is an ICMPv6 message of one of two types.
  private func icmp6(_ frame: PacketBytes, _ first: UInt8, _ second: UInt8) -> Bool {
    // Invariant: bytes 12, 13, 20 and 54 are read only when the frame
    // holds more than 54.
    frame.count > 54 && frame[12] == 0x86 && frame[13] == 0xdd && frame[20] == 58
      && (frame[54] == first || frame[54] == second)
  }

  /// Ingress demux for one Ethernet frame: neighbor confirmations and
  /// advertisements update the cache, requests for our address are answered,
  /// router advertisements configure addresses, and conflicts against
  /// tentative addresses are observed. Everything not for this runtime is
  /// ignored; true means the frame was consumed. `scratch` must not hold
  /// `frame`.
  public mutating func inputFrame<I: AddressIdentifiers>(
    _ frame: PacketBytes, at now: UInt64, identifiers: inout I,
    scratch: UnsafeMutableRawBufferPointer,
    allowRouter: (NetAddress, LinkAddress) -> Bool, emit: (PacketBytes) -> Bool
  ) -> Bool {
    guard frame.count >= 14 else { return false }
    // Confirmations first: an ARP reply or neighbor advertisement can
    // complete an outstanding resolution.
    var consumed = cache.confirm(frame, now: now)
    var out = PacketWriter(scratch)
    if cache.link.writeReply(to: frame, into: &out) {
      _ = emit(out.written)
      consumed = true
    }
    guard let discovery else { return consumed }
    if icmp6(frame, 134, 134) {
      if discovery.receiveAdvertisement(
        frame, at: now / Self.second, identifiers: &identifiers, allowRouter: allowRouter)
      {
        solicitationAnswered = true
        solicitationsActive = false
        nextSolicitation = .max
        consumed = true
      }
    }
    if icmp6(frame, 135, 136) {
      consumed =
        discovery.observeConflict(frame, at: now / Self.second, identifiers: &identifiers)
        || consumed
    }
    return consumed
  }

  /// Begin the interface's RFC 4861 router-solicitation exchange and return
  /// its first deadline. `delayNs` is the activation owner's randomized
  /// initial delay (zero is legal for a composition that has already
  /// randomized activation). The first service at or after that deadline
  /// transmits; a valid advertisement ends the exchange. Nil means this is
  /// not an IPv6 runtime, the delay is outside RFC 4861's bound, or an
  /// exchange is already running or complete.
  public mutating func startRouterSolicitations(at now: UInt64, delayNs: UInt64 = 0) -> UInt64? {
    guard discovery != nil, !solicitationAnswered, !solicitationsActive, solicitationsSent == 0,
      delayNs <= Self.solicitationMaximumDelayNs, now <= UInt64.max - delayNs,
      now + delayNs != UInt64.max
    else { return nil }
    solicitationsActive = true
    nextSolicitation = now + delayNs
    return nextSolicitation
  }

  private static func saturatedAdd(_ value: UInt64, _ addend: UInt64) -> UInt64 {
    value > UInt64.max - addend ? UInt64.max : value + addend
  }

  private static func sooner(_ a: UInt64?, _ b: UInt64) -> UInt64 {
    guard let a else { return b }
    return a < b ? a : b
  }

  /// Service the bounded solicitation exchange. A wire emission failure is
  /// backpressure rather than a transmitted solicitation: it does not spend
  /// the RFC transmission budget, but it does wait one interval so a full
  /// ring cannot spin the serialized task.
  private mutating func serviceRouterSolicitations(
    _ discovery: RouterDiscoveryTable, at now: UInt64, scratch: UnsafeMutableRawBufferPointer,
    emit: (PacketBytes) -> Bool
  ) -> UInt64? {
    guard solicitationsActive, !solicitationAnswered,
      solicitationsSent < Self.solicitationTransmits, nextSolicitation != .max
    else { return nil }
    if now < nextSolicitation { return nextSolicitation }
    var out = PacketWriter(scratch)
    if discovery.writeRouterSolicitation(into: &out), emit(out.written) {
      solicitationsSent += 1
    }
    // A deadline beyond the representable clock cannot be serviced without
    // spinning at UInt64.max. Ending the exchange there is fail-closed clock
    // exhaustion behavior.
    guard solicitationsSent < Self.solicitationTransmits,
      now <= UInt64.max - Self.solicitationIntervalNs
    else {
      solicitationsActive = false
      nextSolicitation = .max
      return nil
    }
    nextSolicitation = now + Self.solicitationIntervalNs
    return nextSolicitation
  }

  /// Timer service: re-drive resolution and unreachability probes through
  /// the cache's own state machine, plus duplicate detection and router
  /// solicitation probes. Returns the next nanosecond deadline the caller
  /// must schedule, nil when nothing is outstanding. Emit failure drops
  /// only that wire attempt; resolution attempts have already consumed
  /// their budget, while a router solicitation is not counted until the
  /// interface accepts it. With a `scratch` of less than `frameBytes`
  /// nothing is sent and what is due stays due.
  public mutating func service<I: AddressIdentifiers>(
    at now: UInt64, identifiers: inout I, scratch: UnsafeMutableRawBufferPointer,
    emit: (PacketBytes) -> Bool
  ) -> UInt64? {
    if scratch.count >= Self.frameBytes, cache.startService(now: now) {
      while true {
        var out = PacketWriter(scratch)
        guard cache.serviceNext(into: &out) else { break }
        _ = emit(out.written)
      }
    }
    var next = cache.nextDeadline()
    guard let discovery else { return next }
    let seconds = now / Self.second
    while true {
      var out = PacketWriter(scratch)
      guard discovery.probeTentative(at: seconds, identifiers: &identifiers, into: &out, send: emit)
      else { break }
    }
    if discovery.advance(to: seconds, identifiers: &identifiers) {
      var index = 0
      while let record = discovery.address(at: index, now: seconds) {
        if record.use == .tentative {
          next = Self.sooner(next, Self.saturatedAdd(now, Self.second))
          break
        }
        index += 1
      }
    }
    // A temporary address is replaced before it stops being preferred.
    if let review = discovery.nextReview {
      let (ns, overflow) = review.multipliedReportingOverflow(by: Self.second)
      if !overflow, ns != .max {
        let soonest = Self.saturatedAdd(now, 1)
        next = Self.sooner(next, ns > soonest ? ns : soonest)
      }
    }
    if let solicitation = serviceRouterSolicitations(
      discovery, at: now, scratch: scratch, emit: emit)
    {
      next = Self.sooner(next, solicitation)
    }
    return next == .max ? nil : next
  }

  /// Install non-confirming link-address evidence, such as an ICMPv6
  /// Redirect target link-layer option. The mapping enters NUD as STALE;
  /// only wire confirmation or upper-layer forward progress proves
  /// reachability.
  @discardableResult
  public func learn(_ ip: NetAddress, mac: LinkAddress, at now: UInt64) -> Bool {
    cache.learn(ip, mac: mac, now: now)
  }

  /// Upper-layer forward progress for one resolved next hop. TCP (or any
  /// protocol with end-to-end acknowledgement advancement) calls this when
  /// its peer proves bidirectional progress; wire solicitations remain the
  /// only way to complete first resolution.
  public func confirmReachability(_ ip: NetAddress, at now: UInt64) -> Bool {
    cache.confirmReachability(ip, now: now)
  }

  /// The neighbor cache's next deadline, independent of the address timers.
  public func neighborDeadline() -> UInt64? { cache.nextDeadline() }

  /// One router solicitation frame for diagnostics or an externally driven
  /// exchange. Ordinary interface activation uses `startRouterSolicitations`
  /// so the runtime owns the RFC retry schedule. False, writing nothing, on
  /// a link without router discovery or a writer without room.
  public func writeRouterSolicitation(into out: inout PacketWriter) -> Bool {
    discovery?.writeRouterSolicitation(into: &out) ?? false
  }

  /// Bring the address table to `now` and visit each default router, in
  /// the order they were first heard.
  public func forEachRouter<I: AddressIdentifiers>(
    at now: UInt64, identifiers: inout I, _ body: (NetAddress) -> Void
  ) {
    guard let discovery, discovery.advance(to: now / Self.second, identifiers: &identifiers)
    else { return }
    var index = 0
    while let router = discovery.router(at: index) {
      body(router)
      index += 1
    }
  }

  /// Bring the address table to `now` and visit each configured address
  /// with its use, in the order they were made.
  public func forEachAddress<I: AddressIdentifiers>(
    at now: UInt64, identifiers: inout I, _ body: (ConfiguredAddressRecord) -> Void
  ) {
    let seconds = now / Self.second
    guard let discovery, discovery.advance(to: seconds, identifiers: &identifiers) else { return }
    var index = 0
    while let record = discovery.address(at: index, now: seconds) {
      body(record)
      index += 1
    }
  }
}
