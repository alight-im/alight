/// IPv4 header validation shared by transport demux and reassembly.
/// RFC 1122 §3.2.1.8 makes unknown option contents the transport layer's
/// business: a host interprets the options it knows and silently ignores
/// the rest. This layer therefore validates option framing exactly, honors
/// END/NOP layout, and skips delivery-independent option payloads. Source
/// routes are different: an incomplete route is a forwarding instruction,
/// which a host network stack must not reinterpret as local delivery. A
/// completed strict/loose source route is accepted at its final destination.
public enum Ipv4Packet: Equatable, Sendable {
  case unfragmented(headerLength: Int, totalLength: Int)
  case fragment(headerLength: Int, totalLength: Int)
  case invalid
  case unsupported
}

private func ipv4OptionsValid(_ packet: PacketBytes, end: Int) -> Bool? {
  var at = 20
  var sourceRoutes = 0
  while at < end {
    let type = packet[at]
    at += 1
    if type == 0 { return true }  // End of Option List; the rest is padding.
    if type == 1 { continue }  // No-operation has no length byte.
    guard at < end else { return nil }
    let length = Int(packet[at])
    at += 1
    guard length >= 2, length - 2 <= end - at else { return nil }
    if type == 131 || type == 137 {
      // Loose/strict source route. A route whose pointer still names a hop
      // requires forwarding; this host stack never forwards, so the packet
      // is outside the implemented profile rather than transport input.
      sourceRoutes += 1
      guard sourceRoutes == 1, length >= 7, (length - 3) % 4 == 0 else { return nil }
      let pointer = Int(packet[at])
      guard pointer >= 4, (pointer - 4) % 4 == 0 else { return nil }
      if pointer <= length { return false }
    }
    at += length - 2
  }
  return true
}

/// Validate the IPv4 header of one received packet. `totalLength` excludes
/// link padding; `fragment` includes first and non-first fragments because
/// options are processed before reassembly. Unsupported means the header is
/// valid IP but requires behavior outside this host profile (an incomplete
/// source route); invalid means malformed bytes or checksum evidence.
public func parseIpv4Packet(_ packet: PacketBytes) -> Ipv4Packet {
  guard packet.count >= 20, packet[0] >> 4 == 4 else { return .invalid }
  let headerLength = Int(packet[0] & 15) * 4
  let totalLength = Int(word(packet, 2))
  guard headerLength >= 20, headerLength <= 60, totalLength >= headerLength,
    totalLength <= packet.count, sumBytes(packet, 0, headerLength, 0) == 0xffff
  else { return .invalid }
  let field = word(packet, 6)
  guard field & 0x8000 == 0 else { return .invalid }
  if headerLength > 20 {
    guard let options = ipv4OptionsValid(packet, end: headerLength) else { return .invalid }
    guard options else { return .unsupported }
  }
  let fragmented = field & 0x2000 != 0 || field & 0x1fff != 0
  return fragmented
    ? .fragment(headerLength: headerLength, totalLength: totalLength)
    : .unfragmented(headerLength: headerLength, totalLength: totalLength)
}
