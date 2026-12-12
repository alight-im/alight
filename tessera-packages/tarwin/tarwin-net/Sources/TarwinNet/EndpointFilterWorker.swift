import TarwinNetIPv6
/// Hosted worker composition of the endpoint-filter seam. The kernel-profile
/// invocation types live in EndpointFilter.swift; this file still owns the
/// growing handler tables of the hosted worker.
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
    return packet.withPacketBytes { view in
      let facts = packetFilterFacts(view, includeFlow: flow == nil)
      let context = EndpointFilterContext(
        endpoint: endpoint, bytes: view, transportProtocol: facts.transportProtocol,
        flow: flow ?? facts.flow)
      for attachment in chain where attachment.handler(context) == .drop {
        endpointFilters.drops &+= 1
        return false
      }
      return true
    }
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
