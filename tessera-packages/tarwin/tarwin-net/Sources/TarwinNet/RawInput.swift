import TarwinNetIPv6
/// Payload bounds and addresses of one IP packet after reassembly, read in
/// place (decision NET-086). Only header-level structure is validated here;
/// transport validity remains the protocol demux's business. IPv4 options
/// are part of the header and the payload begins after them. IPv6 extension
/// headers are the validated chain of `parseIpv6Chain`: raw units begin at
/// the upper-layer payload, never at padding or a Hop-by-Hop header.
public struct RawPacketView: Equatable, Sendable {
  public let family: IpFamily
  /// Offset of the first transport byte in the packet this view was made
  /// from. Despite the name this is after every IP header the parser
  /// skipped, not necessarily after the base header.
  public let header: Int
  /// End of the IP payload, excluding link padding.
  public let end: Int
  public let transportProtocol: UInt8
  public let source: NetAddress
  public let destination: NetAddress

  public init(
    family: IpFamily, header: Int, end: Int, transportProtocol: UInt8,
    source: NetAddress, destination: NetAddress
  ) {
    self.family = family
    self.header = header
    self.end = end
    self.transportProtocol = transportProtocol
    self.source = source
    self.destination = destination
  }

  /// The transport bytes of the packet this view was made from. Nil when
  /// `packet` is not the packet (or a view at least as large) the offsets
  /// were proven against.
  public func payload(in packet: PacketBytes) -> PacketBytes? {
    guard header <= end else { return nil }
    return packet.slice(header, end - header)
  }
}

/// Parse one whole IPv4 or IPv6 packet without copying it. Nil covers every
/// shape the transport input chain already refuses: malformed headers,
/// fragments before reassembly, packets outside the implemented extension
/// profile, and valid packets with No Next Header.
func rawPacketView(_ packet: PacketBytes) -> RawPacketView? {
  guard !packet.isEmpty else { return nil }
  if packet[0] >> 4 == 4 {
    guard case .unfragmented(let header, let end) = parseIpv4Packet(packet),
      let source = NetAddress(packet, at: 12, family: .v4),
      let destination = NetAddress(packet, at: 16, family: .v4)
    else { return nil }
    return RawPacketView(
      family: .v4, header: header, end: end, transportProtocol: packet[9],
      source: source, destination: destination)
  }
  guard packet[0] >> 4 == 6 else { return nil }
  guard case .transport(let upper, let offset, let end) = parseIpv6Chain(packet),
    let source = NetAddress(packet, at: 8, family: .v6),
    let destination = NetAddress(packet, at: 24, family: .v6)
  else { return nil }
  return RawPacketView(
    family: .v6, header: offset, end: end, transportProtocol: upper,
    source: source, destination: destination)
}
