import TarwinNetIPv6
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
/// The bytes are a view of the packet where it already lies, good for the
/// synchronous handler call only, so a hit copies nothing (decision NET-083).
public struct EndpointFilterContext {
  /// Koid of the endpoint object the packet is about to reach.
  public let endpoint: UInt64
  public let transportProtocol: UInt8
  public let flow: UInt64
  /// The IP packet (no link header) demux selected for the endpoint.
  let bytes: PacketBytes

  public init(endpoint: UInt64, bytes: PacketBytes, transportProtocol: UInt8, flow: UInt64) {
    self.endpoint = endpoint
    self.bytes = bytes
    self.transportProtocol = transportProtocol
    self.flow = flow
  }

  public var byteCount: UInt64 { UInt64(bytes.count) }

  /// Read a big-endian integer of one, two, four or eight bytes. A range
  /// outside the packet or another width is a defined miss.
  public func read(at index: UInt64, width: UInt64) -> UInt64? {
    packetFilterRead(bytes, at: index, width: width)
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

