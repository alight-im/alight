/// ICMPv4 (RFC 792/1191) and ICMPv6 (RFC 4443) error decode, original-packet
/// extraction, echo codec and error generation. Mechanism only: the owner
/// decides which errors propagate to which endpoint, rate-limits generation
/// and authorizes echo replies. Redirects, source quench and router
/// solicitation are not implemented here.

public enum IcmpErrorKind: Equatable {
  case networkUnreachable, hostUnreachable, protocolUnreachable, portUnreachable
  case administrativelyProhibited, fragmentationNeeded(mtu: UInt32), timeExceeded
  case other(UInt8)
}

/// The tuple recovered from the embedded original packet. Ports are nil when
/// the embedded bytes end before the transport header or the original was a
/// non-first fragment.
public struct IcmpError: Equatable {
  public let family: IpFamily
  public let kind: IcmpErrorKind
  public let originalFamily: IpFamily
  public let originalProtocol: UInt8
  public let originalSource: [UInt8], originalDestination: [UInt8]
  public let sourcePort: UInt16?, destinationPort: UInt16?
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

/// Ports of an embedded original packet: v4 header at `b[at...]`. Returns
/// (protocol, source, destination, sourcePort, destinationPort) or nil when
/// the header itself is incomplete. Extension headers and re-parsing of
/// fragmented originals are unsupported, matching the rest of the stack.
private func icmpOriginalV4(_ b: [UInt8], _ at: Int, _ limit: Int)
  -> (UInt8, [UInt8], [UInt8], UInt16?, UInt16?)?
{
  guard limit - at >= 20, b[at] >> 4 == 4 else { return nil }
  let ihl = Int(b[at] & 0xf) * 4
  guard ihl >= 20, limit - at >= ihl else { return nil }
  let proto = b[at + 9]
  let src = Array(b[(at + 12)..<(at + 16)])
  let dst = Array(b[(at + 16)..<(at + 20)])
  // Non-first fragments carry no transport header.
  guard word(b, at + 6) & 0x1fff == 0 else { return (proto, src, dst, nil, nil) }
  guard proto == 6 || proto == 17, limit - at >= ihl + 4 else {
    return (proto, src, dst, nil, nil)
  }
  return (proto, src, dst, UInt16(word(b, at + ihl)), UInt16(word(b, at + ihl + 2)))
}

/// Structurally locate the transport header of the IPv6 packet embedded in
/// an ICMP error. Unlike receive-path validation this is not an acceptance
/// decision: the embedded bytes are evidence about a packet we previously
/// sent, and ICMP errors intentionally carry only a prefix of it. Option
/// semantics and unknown-option action bits therefore do not matter here;
/// only lengths that make the transport offset unrecoverable do.
private func icmpEmbeddedTransportV6(_ b: [UInt8], _ at: Int, _ limit: Int)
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

private func icmpOriginalV6(_ b: [UInt8], _ at: Int, _ limit: Int)
  -> (UInt8, [UInt8], [UInt8], UInt16?, UInt16?)?
{
  guard limit - at >= 40, b[at] >> 4 == 6 else { return nil }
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
  let src = Array(b[(at + 8)..<(at + 24)])
  let dst = Array(b[(at + 24)..<(at + 40)])
  guard proto == 6 || proto == 17, limit - transport >= 4 else {
    return (proto, src, dst, nil, nil)
  }
  return (proto, src, dst, UInt16(word(b, transport)), UInt16(word(b, transport + 2)))
}

/// Decode an ICMP error message handed in as the bare ICMP body (type at
/// index 0). The family is the caller's, read from the enclosing IP packet:
/// type numbers are not self-describing across families (v4 type 3 is
/// destination-unreachable, v6 type 3 is time-exceeded). v6 validation needs
/// the enclosing packet's addresses for the pseudo-header checksum. Nil for
/// non-errors, bad checksums and truncated bodies. `embedded` is the byte
/// count of the original packet present in the message.
public func icmpError(
  _ b: [UInt8], v6: Bool, v6Source: [UInt8] = [], v6Destination: [UInt8] = []
) -> (error: IcmpError, embedded: Int)? {
  guard b.count >= 8 else { return nil }
  let type = b[0], code = b[1]
  if v6 {
    guard v6Source.count == 16, v6Destination.count == 16 else { return nil }
    var sum = sumBytes(v6Source, 0, 16, 0) + sumBytes(v6Destination, 0, 16, 0)
    sum += UInt32(b.count) + 58
    sum = (sum & 0xffff) + (sum >> 16)
    guard sumBytes(b, 0, b.count, sum) == 0xffff else { return nil }
    let mtu = UInt32(word(b, 4)) << 16 | UInt32(word(b, 6))
    guard let kind = icmpKindV6(type, code, mtu) else { return nil }
    guard let (proto, src, dst, sp, dp) = icmpOriginalV6(b, 8, b.count) else { return nil }
    return (
      IcmpError(
        family: .v6, kind: kind, originalFamily: .v6, originalProtocol: proto,
        originalSource: src, originalDestination: dst, sourcePort: sp, destinationPort: dp),
      b.count - 8
    )
  }
  guard sumBytes(b, 0, b.count, 0) == 0xffff else { return nil }
  guard let kind = icmpKindV4(type, code, UInt32(word(b, 6))) else { return nil }
  guard let (proto, src, dst, sp, dp) = icmpOriginalV4(b, 8, b.count) else { return nil }
  return (
    IcmpError(
      family: .v4, kind: kind, originalFamily: .v4, originalProtocol: proto,
      originalSource: src, originalDestination: dst, sourcePort: sp, destinationPort: dp),
    b.count - 8
  )
}

/// Echo request/reply view after checksum validation. v4 types 8/0, v6
/// types 128/129 distinguished by `v6`.
public func icmpEcho(
  _ b: [UInt8], v6: Bool, v6Source: [UInt8] = [], v6Destination: [UInt8] = []
) -> (request: Bool, identifier: UInt16, sequence: UInt16, body: ArraySlice<UInt8>)? {
  guard b.count >= 8 else { return nil }
  let request: Bool
  if v6 {
    guard b[0] == 128 || b[0] == 129, b[1] == 0 else { return nil }
    guard v6Source.count == 16, v6Destination.count == 16 else { return nil }
    var sum = sumBytes(v6Source, 0, 16, 0) + sumBytes(v6Destination, 0, 16, 0)
    sum += UInt32(b.count) + 58
    sum = (sum & 0xffff) + (sum >> 16)
    guard sumBytes(b, 0, b.count, sum) == 0xffff else { return nil }
    request = b[0] == 128
  } else {
    guard b[0] == 8 || b[0] == 0, b[1] == 0 else { return nil }
    guard sumBytes(b, 0, b.count, 0) == 0xffff else { return nil }
    request = b[0] == 8
  }
  return (request, UInt16(word(b, 4)), UInt16(word(b, 6)), b[8...])
}

/// Encode an echo message (request or reply) into `out` at `at`, returning
/// the length written. v6 checksum needs the pseudo header; the caller wraps
/// the message in the IP packet. Reply bodies must echo the request's.
public func icmpEchoEncode(
  _ out: inout [UInt8], at: Int, v6: Bool, request: Bool, identifier: UInt16,
  sequence: UInt16, body: ArraySlice<UInt8>, v6Source: [UInt8] = [], v6Destination: [UInt8] = []
) -> Int {
  let n = 8 + body.count
  out[at] = v6 ? (request ? 128 : 129) : (request ? 8 : 0)
  out[at + 1] = 0
  putWord(&out, at + 2, 0)
  putWord(&out, at + 4, UInt32(identifier))
  putWord(&out, at + 6, UInt32(sequence))
  for (i, byte) in body.enumerated() { out[at + 8 + i] = byte }
  var sum = sumBytes(out, at, n, 0)
  if v6 {
    sum += sumBytes(v6Source, 0, 16, 0) + sumBytes(v6Destination, 0, 16, 0)
    sum += UInt32(n) + 58
  }
  sum = (sum & 0xffff) + (sum >> 16)
  sum = (sum & 0xffff) + (sum >> 16)
  putWord(&out, at + 2, 0xffff ^ sum)
  return n
}

/// Generate a destination-unreachable or time-exceeded error embedding
/// `original` (the invoking IP packet, truncated by the caller to the RFC
/// limit: 1280 minus headers for v6). `mtu` applies to frag-needed/too-big.
/// Returns the ICMP body length written; the caller wraps it in IP.
public func icmpErrorEncode(
  _ out: inout [UInt8], at: Int, v6: Bool, kind: IcmpErrorKind, original: ArraySlice<UInt8>,
  v6Source: [UInt8] = [], v6Destination: [UInt8] = []
) -> Int? {
  let type: UInt8, code: UInt8
  var mtu: UInt32 = 0
  switch kind {
  case .networkUnreachable: type = v6 ? 1 : 3; code = 0
  case .hostUnreachable: type = v6 ? 1 : 3; code = v6 ? 3 : 1
  case .protocolUnreachable: type = 3; code = 2; if v6 { return nil }
  case .portUnreachable: type = v6 ? 1 : 3; code = v6 ? 4 : 3
  case .administrativelyProhibited: type = v6 ? 1 : 3; code = v6 ? 1 : 13
  case .fragmentationNeeded(let m): type = v6 ? 2 : 3; code = v6 ? 0 : 4; mtu = m
  case .timeExceeded: type = v6 ? 3 : 11; code = 0
  case .other: return nil
  }
  let n = 8 + original.count
  out[at] = type
  out[at + 1] = code
  putWord(&out, at + 2, 0)
  if v6 {
    putWord(&out, at + 4, mtu >> 16)
    putWord(&out, at + 6, mtu & 0xffff)
  } else {
    putWord(&out, at + 4, 0)
    putWord(&out, at + 6, kind == .fragmentationNeeded(mtu: mtu) ? mtu : 0)
  }
  for (i, byte) in original.enumerated() { out[at + 8 + i] = byte }
  var sum = sumBytes(out, at, n, 0)
  if v6 {
    sum += sumBytes(v6Source, 0, 16, 0) + sumBytes(v6Destination, 0, 16, 0)
    sum += UInt32(n) + 58
  }
  sum = (sum & 0xffff) + (sum >> 16)
  sum = (sum & 0xffff) + (sum >> 16)
  putWord(&out, at + 2, 0xffff ^ sum)
  return n
}
