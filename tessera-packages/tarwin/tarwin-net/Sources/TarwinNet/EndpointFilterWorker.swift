import TarwinNetIPv6
/// Hosted worker composition of the endpoint-filter seam. The kernel-profile
/// invocation types live in EndpointFilter.swift; the fixed attachment and
/// chain storage lives in EndpointFilterTable.swift.
extension NetWorker {
  /// Filters one endpoint may carry. A chain runs to completion on every
  /// packet for the endpoint, so the bound is what keeps per-packet work
  /// fixed.
  public static let endpointFilterLimit = 16

  /// Attach one endpoint filter. `hookToken` is the nonzero hook-point
  /// identity the probe attachment machinery resolves; it is unique across
  /// the worker's endpoint filters. Filters of one endpoint run in
  /// attachment order and the first drop ends the chain. False refuses a
  /// zero or duplicate token, an endpoint this worker does not hold, a full
  /// chain or full fixed attachment memory, without changing anything.
  @discardableResult
  public func attachEndpointFilter(
    hookToken: UInt64, endpoint: UInt64,
    handler: @escaping (EndpointFilterContext) -> EndpointFilterVerdict
  ) -> Bool {
    guard endpointExists(endpoint) else { return false }
    return endpointFilterAttachments.insert(
      token: hookToken, endpoint: endpoint, chainLimit: Self.endpointFilterLimit,
      handler: handler)
  }

  /// Detach one live filter exactly once. The owning network task performs
  /// the detach, so no handler can be running here.
  @discardableResult
  public func detachEndpointFilter(hookToken: UInt64) -> Bool {
    endpointFilterAttachments.remove(token: hookToken) != nil
  }

  /// Number of filters attached to one endpoint.
  public func endpointFilterCount(_ endpoint: UInt64) -> Int {
    endpointFilterAttachments.count(for: endpoint)
  }

  /// Packets endpoint filters have dropped on this worker.
  public var endpointFilterDrops: UInt64 { endpointFilterDropCount }

  /// An endpoint object's filters end with the object.
  func removeEndpointFilters(of endpoint: UInt64) {
    _ = endpointFilterAttachments.removeAll(forEndpoint: endpoint)
  }

  /// True when `packet` may reach `endpoint`. `flow` is the transport's
  /// queue identity when the caller already has it. This array form is the
  /// hosted boundary; invocation itself consumes the packet-view form.
  func endpointFilterAdmits(_ endpoint: UInt64, _ packet: [UInt8], flow: UInt64? = nil) -> Bool {
    packet.withPacketBytes { endpointFilterAdmits(endpoint, $0, flow: flow) }
  }

  /// True when the synchronous packet view may reach `endpoint`. The filter
  /// context receives the same view, so invoking a chain never materializes
  /// packet bytes (decision NET-185).
  func endpointFilterAdmits(_ endpoint: UInt64, _ packet: PacketBytes, flow: UInt64? = nil) -> Bool {
    guard endpointFilterAttachments.count(for: endpoint) != 0 else { return true }
    let facts = packetFilterFacts(packet, includeFlow: flow == nil)
    let context = EndpointFilterContext(
      endpoint: endpoint, bytes: packet, transportProtocol: facts.transportProtocol,
      flow: flow ?? facts.flow)
    var admitted = true
    endpointFilterAttachments.forEach(endpoint: endpoint) { attachment in
      guard attachment.handler(context) != .drop else {
        endpointFilterDropCount &+= 1
        admitted = false
        return false
      }
      return true
    }
    return admitted
  }

  /// The pump's fixed-memory delivery hook for one pass: nil while nothing
  /// is attached, so unfiltered workers keep their input path unchanged.
  func endpointDeliveryFilterPacket() -> ((EndpointDelivery, PacketBytes) -> Bool)? {
    guard !endpointFilterAttachments.isEmpty else { return nil }
    return { delivery, packet in
      guard let endpoint = self.endpointOwning(delivery) else { return true }
      return self.endpointFilterAdmits(endpoint, packet)
    }
  }

  /// The array-shaped delivery hook used by input paths whose composition
  /// surface is still hosted. The packet is already an array there, so the
  /// adapter only views it; it never copies the bytes.
  func endpointDeliveryFilter() -> ((EndpointDelivery, [UInt8]) -> Bool)? {
    guard let fixed = endpointDeliveryFilterPacket() else { return nil }
    return { delivery, packet in
      packet.withPacketBytes { fixed(delivery, $0) }
    }
  }
}
