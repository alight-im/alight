/// Endpoint-filter hook surface for Tarwin §27.3: "a packet delivered to an
/// endpoint", verdict pass or drop. Like the packet-filter seam (NET-026)
/// the network worker owns the hook point and the verified probe machinery
/// in tarwin-probe owns authentication, attachment authority and native
/// execution; a handler here receives a fixed scalar context plus bounded
/// packet reads and returns one verdict (decision NET-034).
///
/// The hook fires after demux has chosen the endpoint (for a listener, a
/// mailbox or a raw endpoint also after its tuple, interface-generation
/// and policy checks), before the packet changes that endpoint's state. A dropped
/// packet is ordinary loss to the endpoint: nothing is queued, no transport
/// state moves, and the stack answers nothing on the endpoint's behalf (no
/// reset, no port-unreachable).
public enum EndpointFilterVerdict: Equatable, Sendable {
  case pass
  case drop
}

/// One endpoint-filter invocation. The scalar fields are the lanes of
/// tarwin-probe's endpoint hook context: endpoint identity, byte count,
/// transport protocol and flow. `read` is the bounded accessor the probe
/// dispatcher uses for its packet helper; packet memory is never exposed.
public struct EndpointFilterContext: Equatable, Sendable {
  /// Koid of the endpoint object the packet is about to reach.
  public let endpoint: UInt64
  public let transportProtocol: UInt8
  public let flow: UInt64
  /// The IP packet (no link header) demux selected for the endpoint.
  let bytes: [UInt8]

  public init(endpoint: UInt64, bytes: [UInt8], transportProtocol: UInt8, flow: UInt64) {
    self.endpoint = endpoint
    self.bytes = bytes
    self.transportProtocol = transportProtocol
    self.flow = flow
  }

  public var byteCount: UInt64 { UInt64(bytes.count) }

  /// Read a big-endian integer of one, two, four or eight bytes. A range
  /// outside the packet or another width is a defined miss.
  public func read(at index: UInt64, width: UInt64) -> UInt64? {
    guard width == 1 || width == 2 || width == 4 || width == 8,
      index <= UInt64(bytes.count), width <= UInt64(bytes.count) - index
    else { return nil }
    var value: UInt64 = 0
    var offset: UInt64 = 0
    while offset < width {
      value = (value << 8) | UInt64(bytes[Int(index + offset)])
      offset += 1
    }
    return value
  }
}

/// The transport object demux selected, as the pump names it. The worker
/// resolves it to the owning endpoint object; a transport object no
/// endpoint owns (a stream still closing after its endpoint was destroyed)
/// has no endpoint filter.
public enum EndpointDelivery: Equatable, Sendable {
  /// A segment for a connection; `session` is its multipath session.
  case connection(UInt64, session: UInt64?)
  /// A segment a listener matched (SYN, handshake ACK, embryonic stream).
  case listener(UInt64)
  /// A datagram for a UDP mailbox, keyed by endpoint koid.
  case datagram(UInt64)
  /// A copy for a raw or ICMP endpoint, keyed by endpoint koid.
  case raw(UInt64)
}

/// Per-worker endpoint-filter attachments. Chains are keyed by endpoint so
/// a delivery reads only its own endpoint's chain: the cost of a hit does
/// not grow with the number of endpoints or of filters on other endpoints,
/// and a worker with no attachment pays one integer comparison per pass.
struct EndpointFilterState {
  struct Attachment {
    let token: UInt64
    let handler: (EndpointFilterContext) -> EndpointFilterVerdict
  }
  /// Endpoint koid → chain in attachment (evaluation) order.
  var chains: [UInt64: [Attachment]] = [:]
  /// Hook token → endpoint, for constant-time duplicate refusal and detach.
  var endpointOfToken: [UInt64: UInt64] = [:]
  /// Packets endpoint filters consumed since the worker was made.
  var drops: UInt64 = 0

  var isEmpty: Bool { endpointOfToken.isEmpty }
}

extension NetWorker {
  /// Filters one endpoint may carry. A chain runs to completion on every
  /// packet for the endpoint, so the bound is what keeps per-packet work
  /// fixed.
  public static let endpointFilterLimit = 16

  /// Attach one endpoint filter. `hookToken` is the nonzero hook-point
  /// identity the probe attachment machinery resolves; it is unique across
  /// the worker's endpoint filters. Filters of one endpoint run in
  /// attachment order and the first drop ends the chain. False refuses a
  /// zero or duplicate token, an endpoint this worker does not hold, or a
  /// full chain, without changing anything.
  @discardableResult
  public func attachEndpointFilter(
    hookToken: UInt64, endpoint: UInt64,
    handler: @escaping (EndpointFilterContext) -> EndpointFilterVerdict
  ) -> Bool {
    guard hookToken != 0, endpointFilters.endpointOfToken[hookToken] == nil,
      endpointExists(endpoint),
      (endpointFilters.chains[endpoint]?.count ?? 0) < Self.endpointFilterLimit
    else { return false }
    endpointFilters.chains[endpoint, default: []].append(
      EndpointFilterState.Attachment(token: hookToken, handler: handler))
    endpointFilters.endpointOfToken[hookToken] = endpoint
    return true
  }

  /// Detach one live filter exactly once. The owning network task performs
  /// the detach, so no handler can be running here.
  @discardableResult
  public func detachEndpointFilter(hookToken: UInt64) -> Bool {
    guard let endpoint = endpointFilters.endpointOfToken.removeValue(forKey: hookToken)
    else { return false }
    if var chain = endpointFilters.chains[endpoint] {
      chain.removeAll { $0.token == hookToken }
      endpointFilters.chains[endpoint] = chain.isEmpty ? nil : chain
    }
    return true
  }

  /// Number of filters attached to one endpoint.
  public func endpointFilterCount(_ endpoint: UInt64) -> Int {
    endpointFilters.chains[endpoint]?.count ?? 0
  }

  /// Packets endpoint filters have dropped on this worker.
  public var endpointFilterDrops: UInt64 { endpointFilters.drops }

  /// An endpoint object's filters end with the object.
  func removeEndpointFilters(of endpoint: UInt64) {
    guard let chain = endpointFilters.chains.removeValue(forKey: endpoint) else { return }
    for attachment in chain { endpointFilters.endpointOfToken[attachment.token] = nil }
  }

  /// True when `packet` may reach `endpoint`. `flow` is the transport's
  /// queue identity when the caller already has it.
  func endpointFilterAdmits(_ endpoint: UInt64, _ packet: [UInt8], flow: UInt64? = nil) -> Bool {
    guard let chain = endpointFilters.chains[endpoint] else { return true }
    let facts = packetFilterFacts(packet, includeFlow: flow == nil)
    let context = EndpointFilterContext(
      endpoint: endpoint, bytes: packet, transportProtocol: facts.transportProtocol,
      flow: flow ?? facts.flow)
    for attachment in chain where attachment.handler(context) == .drop {
      endpointFilters.drops &+= 1
      return false
    }
    return true
  }

  /// The pump's delivery hook for one pass: nil while nothing is attached,
  /// so unfiltered workers keep their input path unchanged.
  func endpointDeliveryFilter() -> ((EndpointDelivery, [UInt8]) -> Bool)? {
    guard !endpointFilters.isEmpty else { return nil }
    return { delivery, packet in
      guard let endpoint = self.endpointOwning(delivery) else { return true }
      return self.endpointFilterAdmits(endpoint, packet)
    }
  }
}
