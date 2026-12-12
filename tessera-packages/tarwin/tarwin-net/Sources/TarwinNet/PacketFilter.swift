import TarwinNetIPv6
/// Packet-filter hook surface for Tarwin §21.3/§27.3. The network worker
/// owns the hook points because they are interface fast paths; the verified
/// probe machinery in tarwin-probe owns authentication, attachment authority
/// and native execution. This file is the composition boundary between them:
/// a filter handler receives a fixed scalar context plus bounded packet
/// access and returns exactly one verdict.
///
/// Packets are the network-stack interface units at the hook point. On
/// ingress that is the driver-reported frame before reassembly, GRO splitting
/// or transport demux; on egress it is the transport-generated interface
/// publication before ring insertion (including a hardware segmentation
/// superframe when the interface contract uses one). Link aggregation is
/// therefore visible as the interface unit the driver contract actually
/// carries, never reinterpreted as another packet shape.
public enum PacketFilterDirection: UInt8, Equatable, Sendable {
  case ingress = 1
  case egress = 2
}

/// The §27.3 packet-filter verdicts. `pass` admits the packet to the next
/// filter or, after the chain, the ordinary network path. `drop` consumes it
/// as intentional filter loss. `redirect` consumes it into the named endpoint
/// when that endpoint is a live tunnel endpoint; otherwise the worker fails
/// closed by dropping it. `mark` admits the packet with the supplied opaque
/// kernel packet mark and ends the chain — the verdict carries both the pass
/// outcome and metadata, so there is no separate pass+mark case.
public enum PacketFilterVerdict: Equatable, Sendable {
  case pass
  case drop
  case redirect(UInt64)
  case mark(UInt64)
}

/// One filter invocation. Scalar fields mirror the packet-hook context lanes:
/// interface, direction, byte count, transport protocol and flow. Packet
/// bytes themselves are never exposed as a mutable or raw-memory object to
/// the consumer; `read` is the bounded network-byte-order accessor the probe
/// dispatcher can use for its packet helper.
public struct PacketFilterContext {
  public let interface: UInt32
  public let direction: PacketFilterDirection
  public let transportProtocol: UInt8
  public let flow: UInt64
  /// Hook input bytes: a view of the frame where it already lies, so the
  /// synchronous hit copies nothing. It is good for the handler call only;
  /// a handler keeps scalars it read, never the context.
  let bytes: PacketBytes

  public init(
    interface: UInt32, direction: PacketFilterDirection, bytes: PacketBytes,
    transportProtocol: UInt8, flow: UInt64
  ) {
    self.interface = interface
    self.direction = direction
    self.bytes = bytes
    self.transportProtocol = transportProtocol
    self.flow = flow
  }

  public var byteCount: UInt64 { UInt64(bytes.count) }

  /// Read a big-endian integer of one, two, four or eight bytes. A range
  /// outside the packet, a mis-sized width or arithmetic overflow is a
  /// defined miss rather than partial evidence.
  public func read(at index: UInt64, width: UInt64) -> UInt64? {
    packetFilterRead(bytes, at: index, width: width)
  }
}

/// The bounded big-endian read both filter contexts offer.
func packetFilterRead(_ bytes: PacketBytes, at index: UInt64, width: UInt64) -> UInt64? {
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

/// Best-effort scalar transport facts for a not-yet-validated interface
/// packet. Full wire validation remains the input pipeline's business: a
/// malformed packet is still a packet-filter hook hit, but facts that cannot
/// be proven are zero rather than guesses. For non-TCP/UDP protocols and
/// non-initial fragments the flow uses zero ports; collisions there share
/// only a scalar identity, never delivery correctness.
func packetFilterFacts(
  _ packet: PacketBytes, includeFlow: Bool = true
) -> (transportProtocol: UInt8, flow: UInt64) {
  guard packet.count >= 20 else { return (0, 0) }
  if packet[0] >> 4 == 4 {
    let header = Int(packet[0] & 0x0f) * 4
    guard header >= 20, packet.count >= header else { return (0, 0) }
    let proto = packet[9]
    guard includeFlow else { return (proto, 0) }
    guard let source = NetAddress(packet, at: 12, family: .v4),
      let destination = NetAddress(packet, at: 16, family: .v4)
    else { return (0, 0) }
    let total = Int(word(packet, 2))
    let end = total >= header ? min(total, packet.count) : packet.count
    var sourcePort: UInt16 = 0
    var destinationPort: UInt16 = 0
    let fragmentOffset = word(packet, 6) & 0x1fff
    if fragmentOffset == 0, (proto == 6 || proto == 17), end - header >= 4 {
      sourcePort = UInt16(word(packet, header))
      destinationPort = UInt16(word(packet, header + 2))
    }
    return (
      proto,
      flowKey(
        source: source, destination: destination,
        sourcePort: sourcePort, destinationPort: destinationPort,
        transportProtocol: proto)
    )
  }
  guard packet.count >= 40, packet[0] >> 4 == 6 else { return (0, 0) }
  var proto: UInt8 = 0
  var transportOffset: Int?
  var end = packet.count
  switch parseIpv6Chain(packet) {
  case .transport(let upper, let offset, let payloadEnd):
    proto = upper
    transportOffset = offset
    end = payloadEnd
  case .fragment(let offset, let payloadEnd, _):
    // The fragment header's next-header field is the fragmented datagram's
    // upper-layer protocol. Ports exist only in the first fragment.
    proto = packet[offset]
    end = payloadEnd
    let fragmentOffset = Int((word(packet, offset + 2) >> 3) & 0x1fff)
    if fragmentOffset == 0 { transportOffset = offset + 8 }
  case .noNextHeader:
    proto = 59
  case .unsupported, .parameterProblem, .invalid:
    return (0, 0)
  }
  guard includeFlow else { return (proto, 0) }
  guard let source = NetAddress(packet, at: 8, family: .v6),
    let destination = NetAddress(packet, at: 24, family: .v6)
  else { return (0, 0) }
  var sourcePort: UInt16 = 0
  var destinationPort: UInt16 = 0
  if let offset = transportOffset, (proto == 6 || proto == 17), end - offset >= 4 {
    sourcePort = UInt16(word(packet, offset))
    destinationPort = UInt16(word(packet, offset + 2))
  }
  return (
    proto,
    flowKey(
      source: source, destination: destination,
      sourcePort: sourcePort, destinationPort: destinationPort,
      transportProtocol: proto)
  )
}
