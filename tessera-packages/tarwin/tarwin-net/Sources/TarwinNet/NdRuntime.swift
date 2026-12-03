/// Per-interface neighbor/SLAAC runtime (§21.1): the composition layer that
/// owns a NeighborTable and, for IPv6 links, a RouterDiscovery, serializing
/// both behind one object. Frames are full Ethernet frames exactly as the
/// mechanisms build and parse them; resolution emits probes, ingress feeds
/// confirmations, replies, advertisements and conflicts. Time is nanoseconds
/// throughout the runtime; RouterDiscovery's second-based lifetimes are
/// converted at the boundary.
///
/// RFC 4861 router solicitation is part of this runtime: activation starts a
/// bounded three-transmission exchange with four-second spacing, a valid
/// router advertisement stops it, and interface activation supplies any
/// randomized initial delay. Resolutions re-drive through service() using
/// the table's own deadlines.
public final class NdRuntime {
  public let interface: NeighborInterface
  private var table: NeighborTable
  private var discovery: RouterDiscovery?
  private static let routerSolicitationIntervalNs: UInt64 = 4_000_000_000
  private static let routerSolicitationMaximumDelayNs: UInt64 = 1_000_000_000
  private static let routerSolicitationTransmits = 3
  private var routerSolicitationsActive = false
  private var routerSolicitationAnswered = false
  private var routerSolicitationsSent = 0
  private var nextRouterSolicitationNs: UInt64?

  /// `cacheKey` keys the neighbor cache's index; the composition draws it
  /// from its entropy source, so on-link senders cannot choose addresses
  /// that share one probe run.
  public init?(
    interface: NeighborInterface, cacheLimit: Int = 256, retryNs: UInt64 = 1_000_000_000,
    reachableNs: UInt64 = 30_000_000_000, identifier: [UInt8]? = nil,
    generation: AddressGeneration? = nil, cacheKey: (UInt64, UInt64) = (0, 0)
  ) {
    guard let table = NeighborTable(
      interface: interface, limit: cacheLimit, retryNs: retryNs, reachableNs: reachableNs,
      key: cacheKey)
    else { return nil }
    self.interface = interface
    self.table = table
    if interface.address.count == 16 {
      if let generation {
        discovery = RouterDiscovery(link: interface, generation: generation)
      } else if let identifier {
        discovery = RouterDiscovery(link: interface, identifier: identifier)
      }
    }
  }

  /// Egress-side resolution: the wire format needs a next-hop MAC. `.send`
  /// frames must be emitted; the step passes through so the caller can
  /// queue or drop the datagram. The table itself tracks every probe in
  /// flight for service()-driven retransmission and NUD.
  public func resolve(_ ip: [UInt8], at now: UInt64, emit: ([UInt8]) -> Bool) -> NeighborStep {
    let step = table.resolve(ip, now: now)
    if case .send(let frame) = step {
      guard emit(frame) else { return .unavailable }
      return .send(frame)
    }
    return step
  }

  /// Ingress demux for one Ethernet frame: neighbor confirmations and
  /// advertisements update the cache, requests for our address are answered,
  /// router advertisements configure SLAAC, and conflicts against tentative
  /// addresses are observed. Everything not for this runtime is ignored;
  /// true means the frame was consumed.
  public func inputFrame(
    _ frame: [UInt8], at now: UInt64,
    allowRouter: ([UInt8], [UInt8]) -> Bool = { _, _ in true },
    emit: ([UInt8]) -> Bool
  ) -> Bool {
    guard frame.count >= 14 else { return false }
    let ethertype = Int(frame[12]) << 8 | Int(frame[13])
    var consumed = false
    // confirmations first: an ARP reply or neighbor advertisement can
    // complete an outstanding resolution
    if table.confirm(frame, now: now) {
      consumed = true
    }
    if let reply = interface.reply(frame) {
      _ = emit(reply)
      consumed = true
    }
    if ethertype == 0x86dd, frame.count > 54, frame[20] == 58, frame[54] == 134 {
      let valid = discovery?.receiveAdvertisement(
        frame, at: now / 1_000_000_000, allowRouter: allowRouter) ?? false
      if valid {
        routerSolicitationAnswered = true
        routerSolicitationsActive = false
        nextRouterSolicitationNs = nil
      }
      consumed = valid || consumed
    }
    if ethertype == 0x86dd, frame.count > 54, frame[20] == 58, frame[54] == 135 || frame[54] == 136 {
      consumed = discovery?.observeConflict(frame, at: now / 1_000_000_000) ?? false || consumed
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
  @discardableResult
  public func startRouterSolicitations(at now: UInt64, delayNs: UInt64 = 0) -> UInt64? {
    guard discovery != nil, !routerSolicitationAnswered, !routerSolicitationsActive,
      routerSolicitationsSent == 0, delayNs <= Self.routerSolicitationMaximumDelayNs,
      now <= UInt64.max - delayNs, now + delayNs != UInt64.max
    else { return nil }
    routerSolicitationsActive = true
    nextRouterSolicitationNs = now + delayNs
    return now + delayNs
  }

  private static func saturatedAdd(_ value: UInt64, _ addend: UInt64) -> UInt64 {
    value > UInt64.max - addend ? UInt64.max : value + addend
  }

  /// Service the bounded solicitation exchange. A wire emission failure is
  /// backpressure rather than a transmitted solicitation: it does not spend
  /// the RFC transmission budget, but it does wait one interval so a full
  /// ring cannot spin the serialized task.
  private func serviceRouterSolicitations(at now: UInt64, emit: ([UInt8]) -> Bool) -> UInt64? {
    guard routerSolicitationsActive, !routerSolicitationAnswered,
      routerSolicitationsSent < Self.routerSolicitationTransmits,
      var next = nextRouterSolicitationNs
    else { return nil }
    if now < next { return next }
    if let frame = discovery?.routerSolicitation(), emit(frame) {
      routerSolicitationsSent += 1
    }
    guard routerSolicitationsSent < Self.routerSolicitationTransmits else {
      routerSolicitationsActive = false
      nextRouterSolicitationNs = nil
      return nil
    }
    // A deadline beyond the representable clock cannot be serviced without
    // spinning at UInt64.max. Ending the exchange there is fail-closed clock
    // exhaustion behavior.
    guard now <= UInt64.max - Self.routerSolicitationIntervalNs else {
      routerSolicitationsActive = false
      nextRouterSolicitationNs = nil
      return nil
    }
    next = now + Self.routerSolicitationIntervalNs
    nextRouterSolicitationNs = next
    return next
  }

  /// Timer service: re-drive resolution and NUD probes through the table's
  /// own state machine, plus DAD and router solicitation probes. Returns
  /// the next nanosecond deadline the caller must schedule, nil when
  /// nothing is outstanding. Emit failure drops only that wire attempt;
  /// resolution attempts have already consumed their budget, while a
  /// router solicitation is not counted until the interface accepts it.
  public func service(at now: UInt64, emit: ([UInt8]) -> Bool) -> UInt64? {
    for step in table.service(now: now) {
      if case .send(let frame) = step { _ = emit(frame) }
    }
    var next = table.nextDeadline()
    let dadNext = Self.saturatedAdd(now, 1_000_000_000)
    while discovery?.probeTentative(at: now / 1_000_000_000, send: emit) == true {}
    if discovery?.addresses(at: now / 1_000_000_000).contains(where: { $0.1 == .tentative }) == true {
      next = min(next ?? .max, dadNext)
    }
    // A temporary address is replaced before it stops being preferred.
    if let review = discovery?.nextReview {
      let (ns, overflow) = review.multipliedReportingOverflow(by: 1_000_000_000)
      if !overflow, ns != .max { next = min(next ?? .max, max(ns, Self.saturatedAdd(now, 1))) }
    }
    if let solicitationNext = serviceRouterSolicitations(at: now, emit: emit) {
      next = min(next ?? .max, solicitationNext)
    }
    return next == .max ? nil : next
  }

  /// Upper-layer forward progress for one resolved next hop. TCP (or any
  /// protocol with end-to-end acknowledgement advancement) calls this when
  /// its peer proves bidirectional progress; wire solicitations remain the
  /// only way to complete first resolution.
  public func confirmReachability(_ ip: [UInt8], at now: UInt64) -> Bool {
    table.confirmReachability(ip, now: now)
  }

  /// The neighbor cache's next deadline, independent of SLAAC/DAD timers.
  public func neighborDeadline() -> UInt64? { table.nextDeadline() }

  /// One router solicitation frame for diagnostics or an externally driven
  /// exchange. Ordinary interface activation uses startRouterSolicitations
  /// so the runtime owns the RFC retry schedule.
  public func routerSolicitation() -> [UInt8]? { discovery?.routerSolicitation() }

  public func defaultRouters(at now: UInt64) -> [[UInt8]] {
    discovery?.defaultRouters(at: now / 1_000_000_000) ?? []
  }
  public func addresses(at now: UInt64) -> [([UInt8], AddressUse)] {
    discovery?.addresses(at: now / 1_000_000_000) ?? []
  }
  /// The configured addresses with whether each is temporary.
  public func configured(at now: UInt64) -> [ConfiguredAddress] {
    discovery?.configured(at: now / 1_000_000_000) ?? []
  }
}
