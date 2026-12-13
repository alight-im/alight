import TarwinNetIPv6
/// ICMPv4 (RFC 792/1191) and ICMPv6 (RFC 4443) error decode, original-packet
/// extraction, echo codec and error generation. Mechanism only: the owner
/// decides which errors propagate to which endpoint, rate-limits generation
/// and authorizes echo replies. Redirects, source quench and router
/// solicitation are not implemented here.

public enum IcmpErrorKind: Equatable, Sendable {
  case networkUnreachable, hostUnreachable, protocolUnreachable, portUnreachable
  case administrativelyProhibited, fragmentationNeeded(mtu: UInt32), timeExceeded
  case other(UInt8)
}

/// The tuple recovered from the embedded original packet. Ports are nil when
/// the embedded bytes end before the transport header or the original was a
/// non-first fragment. `tcpSequence` is nil unless those bytes also cover the
/// sequence field; it is the evidence TCP uses to authenticate the error
/// against sequence space still outstanding. `embedded` is the byte count of
/// the original packet present in the message.
public struct IcmpWireError: Equatable, Sendable {
  public let family: IpFamily
  public let kind: IcmpErrorKind
  public let originalProtocol: UInt8
  public let originalSource: NetAddress, originalDestination: NetAddress
  public let sourcePort: UInt16?, destinationPort: UInt16?
  public let tcpSequence: UInt32?
  public let embedded: Int
}

private func icmpKindV4(_ type: UInt8, _ code: UInt8, _ mtu: UInt32) -> IcmpErrorKind? {
  switch type {
  case 3:
    switch code {
    case 0: return .networkUnreachable
    case 1: return .hostUnreachable
    case 2: return .protocolUnreachable
    case 3: return .portUnreachable
    case 4: return .fragmentationNeeded(mtu: mtu)
    case 9, 10, 13: return .administrativelyProhibited
    default: return .other(code)
    }
  case 11: return .timeExceeded
  default: return nil
  }
}

private func icmpKindV6(_ type: UInt8, _ code: UInt8, _ mtu: UInt32) -> IcmpErrorKind? {
  switch type {
  case 1:
    switch code {
    case 0: return .networkUnreachable
    case 1: return .administrativelyProhibited
    case 3: return .hostUnreachable
    case 4: return .portUnreachable
    default: return .other(code)
    }
  case 2: return .fragmentationNeeded(mtu: mtu)
  case 3: return .timeExceeded
  default: return nil
  }
}

/// What the embedded original packet says about itself.
private struct IcmpOriginal {
  let proto: UInt8
  let source: NetAddress, destination: NetAddress
  var sourcePort: UInt16?, destinationPort: UInt16?
  var tcpSequence: UInt32?
}

/// The embedded original IPv4 packet at `b[at..<limit]`; nil when the
/// header itself is incomplete. Extension headers and re-parsing of
/// fragmented originals are unsupported, matching the rest of the stack.
private func icmpOriginalV4(_ b: PacketBytes, _ at: Int, _ limit: Int) -> IcmpOriginal? {
  guard limit - at >= 20, b[at] >> 4 == 4 else { return nil }
  let ihl = Int(b[at] & 0xf) * 4
  guard ihl >= 20, limit - at >= ihl,
    let source = NetAddress(b, at: at + 12, family: .v4),
    let destination = NetAddress(b, at: at + 16, family: .v4)
  else { return nil }
  var original = IcmpOriginal(proto: b[at + 9], source: source, destination: destination)
  // Non-first fragments carry no transport header.
  guard word(b, at + 6) & 0x1fff == 0 else { return original }
  guard original.proto == 6 || original.proto == 17, limit - at >= ihl + 4 else { return original }
  original.sourcePort = UInt16(word(b, at + ihl))
  original.destinationPort = UInt16(word(b, at + ihl + 2))
  if original.proto == 6, limit - at >= ihl + 8 {
    original.tcpSequence = long(b, at + ihl + 4)
  }
  return original
}

/// Structurally locate the transport header of the IPv6 packet embedded in
/// an ICMP error. Unlike receive-path validation this is not an acceptance
/// decision: the embedded bytes are evidence about a packet we previously
/// sent, and ICMP errors intentionally carry only a prefix of it. Option
/// semantics and unknown-option action bits therefore do not matter here;
/// only lengths that make the transport offset unrecoverable do.
private func icmpEmbeddedTransportV6(_ b: PacketBytes, _ at: Int, _ limit: Int)
  -> (proto: UInt8, offset: Int)?
{
  guard limit - at >= 40, b[at] >> 4 == 6 else { return nil }
  let declaredEnd = at + 40 + Int(word(b, at + 4))
  var proto = b[at + 6]
  var start = at + 40
  while proto == 0 || proto == 43 || proto == 60 {
    guard limit - start >= 2 else { return nil }
    let after = start + (Int(b[start + 1]) + 1) * 8
    // A prefix may be shorter than the whole packet, but a header claiming
    // bytes beyond the payload's declared end is malformed rather than
    // merely truncated.
    guard after <= limit, after <= declaredEnd else { return nil }
    proto = b[start]
    start = after
  }
  if proto == 44 {
    guard limit - start >= 8, start + 8 <= declaredEnd else { return nil }
    let field = word(b, start + 2)
    // A non-first fragment does not carry the transport header, but its
    // fragment header still names the fragmented datagram's upper-layer
    // protocol. Use `limit` as an impossible transport offset for that case:
    // protocol evidence survives without misreading fragment bytes as ports.
    return (b[start], field & 0xfff8 == 0 ? start + 8 : limit)
  }
  if proto == 59 { return nil }
  return (proto, start)
}

private func icmpOriginalV6(_ b: PacketBytes, _ at: Int, _ limit: Int) -> IcmpOriginal? {
  guard limit - at >= 40, b[at] >> 4 == 6,
    let source = NetAddress(b, at: at + 8, family: .v6),
    let destination = NetAddress(b, at: at + 24, family: .v6)
  else { return nil }
  var proto = b[at + 6]
  var transport = at + 40
  if let scanned = icmpEmbeddedTransportV6(b, at, limit) {
    proto = scanned.proto
    transport = scanned.offset
  } else if proto == 0 || proto == 43 || proto == 44 || proto == 60 {
    // Extension bytes are present but incomplete or unrecoverable. Addresses
    // remain useful error evidence even though ports cannot be attributed.
    transport = limit
  }
  var original = IcmpOriginal(proto: proto, source: source, destination: destination)
  guard proto == 6 || proto == 17, limit - transport >= 4 else { return original }
  original.sourcePort = UInt16(word(b, transport))
  original.destinationPort = UInt16(word(b, transport + 2))
  if proto == 6, limit - transport >= 8 {
    original.tcpSequence = long(b, transport + 4)
  }
  return original
}

/// Decode an ICMP error message handed in as the bare ICMP body (type at
/// index 0) of the packet from `source` to `destination`. The family is
/// the enclosing packet's: type numbers are not self-describing across
/// families (v4 type 3 is destination-unreachable, v6 type 3 is
/// time-exceeded), and ICMPv6 validation needs the addresses for the
/// pseudo-header checksum. Nil for non-errors, bad checksums and truncated
/// bodies.
public func parseIcmpError(_ b: PacketBytes, source: NetAddress, destination: NetAddress)
  -> IcmpWireError?
{
  guard b.count >= 8, icmpChecksumValid(b, source: source, destination: destination) else {
    return nil
  }
  let v6 = source.family == .v6
  let kind: IcmpErrorKind?
  let original: IcmpOriginal?
  if v6 {
    kind = icmpKindV6(b[0], b[1], long(b, 4))
    original = icmpOriginalV6(b, 8, b.count)
  } else {
    kind = icmpKindV4(b[0], b[1], word(b, 6))
    original = icmpOriginalV4(b, 8, b.count)
  }
  guard let kind, let original else { return nil }
  return IcmpWireError(
    family: source.family, kind: kind, originalProtocol: original.proto,
    originalSource: original.source, originalDestination: original.destination,
    sourcePort: original.sourcePort, destinationPort: original.destinationPort,
    tcpSequence: original.tcpSequence, embedded: b.count - 8)
}

/// An echo request or reply; `body` is a range of the message it was
/// parsed from.
public struct IcmpEcho: Equatable, Sendable {
  public let request: Bool
  public let identifier: UInt16, sequence: UInt16
  public let body: PacketRange
}

/// Echo request/reply view after checksum validation, of the message in
/// the packet from `source` to `destination`: v4 types 8/0, v6 types
/// 128/129.
public func parseIcmpEcho(_ b: PacketBytes, source: NetAddress, destination: NetAddress)
  -> IcmpEcho?
{
  guard b.count >= 8, b[1] == 0 else { return nil }
  let request: UInt8 = source.family == .v6 ? 128 : 8
  let reply: UInt8 = source.family == .v6 ? 129 : 0
  guard b[0] == request || b[0] == reply,
    icmpChecksumValid(b, source: source, destination: destination)
  else { return nil }
  return IcmpEcho(
    request: b[0] == request, identifier: UInt16(word(b, 4)), sequence: UInt16(word(b, 6)),
    body: PacketRange(offset: 8, count: b.count - 8))
}

/// Write an echo message (request or reply) of the packet from `source`
/// to `destination`; the caller wraps the message in the IP packet. Reply
/// bodies must echo the request's. False, writing nothing, when the
/// addresses are of different families or the message does not fit.
public func writeIcmpEcho(
  request: Bool, identifier: UInt16, sequence: UInt16, body: PacketBytes,
  source: NetAddress, destination: NetAddress, to writer: inout PacketWriter
) -> Bool {
  guard source.family == destination.family, writer.remaining >= 8 + body.count else {
    return false
  }
  let v6 = source.family == .v6
  let at = writer.count
  // Room was proved above, so no append below fails.
  _ = writer.append(v6 ? (request ? 128 : 129) : (request ? 8 : 0))
  _ = writer.append(0)
  _ = writer.append(word: 0)
  _ = writer.append(word: identifier)
  _ = writer.append(word: sequence)
  _ = writer.append(body)
  finishIcmpChecksum(&writer, at: at, source: source, destination: destination)
  return true
}

/// Write a destination-unreachable or time-exceeded error of the packet
/// from `source` to `destination`, embedding `original` (the invoking IP
/// packet, truncated by the caller to the RFC limit: 1280 minus headers
/// for v6). The MTU of the kind applies to frag-needed/too-big. The caller
/// wraps the message in IP. False, writing nothing, when the family has no
/// such error, the addresses are of different families or the message does
/// not fit.
public func writeIcmpError(
  kind: IcmpErrorKind, original: PacketBytes, source: NetAddress, destination: NetAddress,
  to writer: inout PacketWriter
) -> Bool {
  guard source.family == destination.family else { return false }
  let v6 = source.family == .v6
  let type: UInt8, code: UInt8
  var mtu: UInt32 = 0
  switch kind {
  case .networkUnreachable: type = v6 ? 1 : 3; code = 0
  case .hostUnreachable: type = v6 ? 1 : 3; code = v6 ? 3 : 1
  case .protocolUnreachable: type = 3; code = 2; if v6 { return false }
  case .portUnreachable: type = v6 ? 1 : 3; code = v6 ? 4 : 3
  case .administrativelyProhibited: type = v6 ? 1 : 3; code = v6 ? 1 : 13
  case .fragmentationNeeded(let m): type = v6 ? 2 : 3; code = v6 ? 0 : 4; mtu = m
  case .timeExceeded: type = v6 ? 3 : 11; code = 0
  case .other: return false
  }
  guard writer.remaining >= 8 + original.count else { return false }
  let at = writer.count
  // Room was proved above, so no append below fails.
  _ = writer.append(type)
  _ = writer.append(code)
  _ = writer.append(word: 0)
  // ICMPv6 states a 32-bit MTU; ICMPv4 an unused word and a 16-bit one.
  _ = writer.append(long: v6 ? mtu : mtu & 0xffff)
  _ = writer.append(original)
  finishIcmpChecksum(&writer, at: at, source: source, destination: destination)
  return true
}
