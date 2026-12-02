/// Per-interface neighbor/SLAAC runtime (§21.1): the composition layer that
/// owns a NeighborTable and, for IPv6 links, a RouterDiscovery, serializing
/// both behind one object. Frames are full Ethernet frames exactly as the
/// mechanisms build and parse them; resolution emits probes, ingress feeds
/// confirmations, replies, advertisements and conflicts. Time is nanoseconds
/// throughout the runtime; RouterDiscovery's second-based lifetimes are
/// converted at the boundary.
///
/// The runtime deliberately does no rate policy beyond what the mechanisms
/// enforce: router solicitations are caller-scheduled per RFC 4861, and
/// resolutions re-drive through service() using the table's own deadlines.
public final class NdRuntime {
  public let interface: NeighborInterface
  private var table: NeighborTable
  private var discovery: RouterDiscovery?

  public init?(
    interface: NeighborInterface, cacheLimit: Int = 256, retryNs: UInt64 = 1_000_000_000,
    reachableNs: UInt64 = 30_000_000_000, identifier: [UInt8]? = nil
  ) {
    guard let table = NeighborTable(
      interface: interface, limit: cacheLimit, retryNs: retryNs, reachableNs: reachableNs)
    else { return nil }
    self.interface = interface
    self.table = table
    if interface.address.count == 16, let identifier {
      discovery = RouterDiscovery(link: interface, identifier: identifier)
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
      consumed = discovery?.receiveAdvertisement(
        frame, at: now / 1_000_000_000, allowRouter: allowRouter) ?? false || consumed
    }
    if ethertype == 0x86dd, frame.count > 54, frame[20] == 58, frame[54] == 135 || frame[54] == 136 {
      consumed = discovery?.observeConflict(frame, at: now / 1_000_000_000) ?? false || consumed
    }
    return consumed
  }

  /// Timer service: re-drive resolution and NUD probes through the table's
  /// own state machine, plus DAD probes. Returns the next nanosecond
  /// deadline the caller must schedule, nil when nothing is outstanding.
  /// Emit failure drops only that wire attempt; the attempt has already
  /// consumed its budget, which is the fail-closed behavior for a link
  /// unable to accept control traffic.
  public func service(at now: UInt64, emit: ([UInt8]) -> Bool) -> UInt64? {
    for step in table.service(now: now) {
      if case .send(let frame) = step { _ = emit(frame) }
    }
    var next = table.nextDeadline()
    let dadNext = now + 1_000_000_000
    while discovery?.probeTentative(at: now / 1_000_000_000, send: emit) == true {}
    if discovery?.addresses(at: now / 1_000_000_000).contains(where: { $0.1 == .tentative }) == true {
      next = min(next ?? .max, dadNext)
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

  /// One router solicitation for the caller's RFC 4861 schedule.
  public func routerSolicitation() -> [UInt8]? { discovery?.routerSolicitation() }

  public func defaultRouters(at now: UInt64) -> [[UInt8]] {
    discovery?.defaultRouters(at: now / 1_000_000_000) ?? []
  }
  public func addresses(at now: UInt64) -> [([UInt8], AddressUse)] {
    discovery?.addresses(at: now / 1_000_000_000) ?? []
  }
}
