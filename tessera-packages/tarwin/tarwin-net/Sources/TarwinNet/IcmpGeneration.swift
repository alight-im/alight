import TarwinNetIPv6

/// Fixed-memory ICMP generation (decision NET-182).
public struct IcmpGeneration {
  /// Largest error packet either error-generation primitive can write: an
  /// IPv6 base header, an eight-byte ICMP header and the largest invoking-
  /// packet quote that still fits the minimum IPv6 MTU. IPv4 errors are
  /// smaller because their required quote is the header plus at most 64 bytes.
  public static var errorPacketByteLimit: Int { 1280 }

  /// Largest non-jumbogram echo packet the wire profile can encode: forty
  /// IPv6 fixed-header bytes plus the largest ICMP echo message whose length
  /// still fits the sixteen-bit IPv6 payload field. IPv4 echo packets are
  /// smaller because their total-length field covers the header too.
  public static var echoPacketByteLimit: Int { 40 + 8 + 65_527 }

  /// Largest scratch extent shared ICMP generation can need.
  public static var packetByteLimit: Int { echoPacketByteLimit }

  /// Write one complete ICMP echo request or reply packet from `source` to
  /// `destination`. The ICMP body echoes exactly what the caller supplies;
  /// multicast, broadcast and host-policy admission decisions belong to the
  /// caller. False, writing nothing, when the packet is outside the
  /// non-jumbogram wire profile or does not fit the scratch.
  public static func writeEchoPacket(
    source: NetAddress, destination: NetAddress, hops: UInt8, request: Bool,
    identifier: UInt16, sequence: UInt16, body: PacketBytes,
    to writer: inout PacketWriter
  ) -> Bool {
    guard source.family == destination.family, hops != 0 else { return false }
    let icmpBytes = 8 + body.count
    let ipBytes = ipHeaderLength(source.family)
    guard writer.remaining >= ipBytes + icmpBytes else { return false }
    guard writeIpHeader(
      source: source, destination: destination, transportProtocol: source.family == .v6 ? 58 : 1,
      hops: hops, payloadBytes: icmpBytes, to: &writer),
      writeIcmpEcho(
        request: request, identifier: identifier, sequence: sequence, body: body,
        source: source, destination: destination, to: &writer)
    else { return false }
    return true
  }
}

/// ICMP error generation (RFC 1122 §3.2.2 / RFC 4443 §2.4): the originating
/// half of the error machinery, complementing the consumption demux.

/// Best-effort recognition of an ICMPv6 error or redirect behind extension
/// headers. Error-origination prohibitions take precedence over extension
/// error reporting, and unlike option semantics this scan needs only header
/// lengths: it never interprets the malformed option that may have caused a
/// Parameter Problem. Truncated or unrecoverable chains are not treated as
/// recognizable errors.
private func icmp6RecognizableErrorOrRedirect(_ packet: PacketBytes) -> Bool {
  guard packet.count >= 41, packet[0] >> 4 == 6 else { return false }
  let end = min(packet.count, 40 + Int(word(packet, 4)))
  var next = packet[6]
  var start = 40
  while next == 0 || next == 43 || next == 44 || next == 60 {
    if next == 44 {
      guard start + 8 <= end else { return false }
      next = packet[start]
      start += 8
    } else {
      guard start + 2 <= end else { return false }
      let after = start + (Int(packet[start + 1]) + 1) * 8
      guard after <= end else { return false }
      next = packet[start]
      start = after
    }
  }
  guard next == 58, start < end else { return false }
  switch packet[start] {
  case 1, 2, 3, 4, 137: return true
  default: return false
  }
}

/// The addresses of an ICMPv6 error answering `offending`: from the
/// original destination, or composition's lawful substitute `source`, to
/// the original source. RFC 4443 §2.2/§2.4(e.6): the reply source must be a
/// unicast node address, and a source that cannot identify one node
/// (unspecified or multicast here; anycast membership is composition
/// knowledge) is never answered. Without composition inventory a
/// multicast or unspecified original destination cannot supply a lawful
/// source, so this fails closed with nil.
private func icmp6ReplyAddresses(_ offending: PacketBytes, source: NetAddress?)
  -> (source: NetAddress, destination: NetAddress)?
{
  guard let originalSource = NetAddress(offending, at: 8, family: .v6),
    let originalDestination = NetAddress(offending, at: 24, family: .v6)
  else { return nil }
  let replySource = source ?? originalDestination
  guard replySource.family == .v6, !replySource.isMulticast, !replySource.isUnspecified,
    !originalSource.isMulticast, !originalSource.isUnspecified
  else { return nil }
  return (replySource, originalSource)
}

/// The most an ICMPv6 error quotes of its invoking packet: what fits the
/// minimum IPv6 MTU after the IP and ICMP headers.
private var icmp6QuoteLimit: Int { 1280 - 40 - 8 }

/// Write the ICMP error packet answering `offending`, the original IP
/// packet exactly as received (wire format, v4 or v6). The reply quotes
/// the original header plus payload — v4 the header and up to 64 bytes, v6
/// as much as fits the 1280-byte minimum MTU, which is therefore the most
/// room a caller needs — swaps source and destination, and checksums
/// freshly. `source` replaces the original destination as the IPv6 reply
/// source. False, writing nothing, when no error is owed: the offending
/// packet is itself an ICMP error, as both RFCs require (the echo family
/// is answerable by policy, not here), it is too short to quote, the reply
/// would have no lawful source, the kind has no encoding in the family, or
/// the packet does not fit.
public func writeIcmpErrorPacket(
  offending: PacketBytes, kind: IcmpErrorKind, hops: UInt8, source: NetAddress? = nil,
  to writer: inout PacketWriter
) -> Bool {
  guard hops != 0, offending.count >= 20 else { return false }
  let v4 = offending[0] == 0x45
  guard v4 || offending[0] >> 4 == 6 else { return false }
  let ip: Int = v4 ? 20 : 40
  guard offending.count >= ip + 8 else { return false }
  let replySource: NetAddress
  let replyDestination: NetAddress
  let quote: Int
  if v4 {
    // Never an error in response to an error.
    if offending[9] == 1 {
      switch offending[ip] {
      case 3, 4, 5, 11, 12: return false
      default: break
      }
    }
    guard let from = NetAddress(offending, at: 16, family: .v4),
      let to = NetAddress(offending, at: 12, family: .v4)
    else { return false }
    replySource = from
    replyDestination = to
    quote = min(ip + 64, offending.count)
  } else {
    if icmp6RecognizableErrorOrRedirect(offending) { return false }
    guard let addresses = icmp6ReplyAddresses(offending, source: source) else { return false }
    replySource = addresses.source
    replyDestination = addresses.destination
    quote = min(offending.count, icmp6QuoteLimit)
  }
  // An unencodable kind is refused before anything is written.
  switch kind {
  case .other: return false
  case .protocolUnreachable: if !v4 { return false }
  default: break
  }
  guard let original = offending.slice(0, quote), writer.remaining >= ip + 8 + quote else {
    return false
  }
  // Room and encodability were proved above, so nothing below fails.
  _ = writeIpHeader(
    source: replySource, destination: replyDestination, transportProtocol: v4 ? 1 : 58,
    hops: hops, payloadBytes: 8 + quote, to: &writer)
  _ = writeIcmpError(
    kind: kind, original: original, source: replySource, destination: replyDestination,
    to: &writer)
  return true
}

/// Write an ICMPv6 Parameter Problem packet (RFC 4443 §2.4 and RFC 8200).
/// The pointer is the invoking-packet byte offset discovered while
/// validating extension headers. Like other ICMP errors, the reply quotes
/// as much of the invoking packet as fits inside the minimum IPv6 MTU and
/// is never a response to a directly recognizable ICMP error. False,
/// writing nothing, when no error is owed or the packet does not fit.
public func writeIcmp6ParameterProblem(
  offending: PacketBytes, code: UInt8, pointer: UInt32, hops: UInt8, source: NetAddress? = nil,
  to writer: inout PacketWriter
) -> Bool {
  guard hops != 0, code <= 2, offending.count >= 40, offending[0] >> 4 == 6 else { return false }
  // Never an error in response to an error. When the offending packet has
  // extension bytes before ICMPv6, the malformed chain is precisely why this
  // error exists; the directly recognizable error case is the unsafe one to
  // answer and is rejected here.
  if icmp6RecognizableErrorOrRedirect(offending) { return false }
  guard let addresses = icmp6ReplyAddresses(offending, source: source) else { return false }
  let quote = min(offending.count, icmp6QuoteLimit)
  guard let original = offending.slice(0, quote), writer.remaining >= 48 + quote else {
    return false
  }
  // Room was proved above, so nothing below fails.
  _ = writeIpHeader(
    source: addresses.source, destination: addresses.destination, transportProtocol: 58,
    hops: hops, payloadBytes: 8 + quote, to: &writer)
  let at = writer.count
  _ = writer.append(4)
  _ = writer.append(code)
  _ = writer.append(word: 0)
  _ = writer.append(long: pointer)
  _ = writer.append(original)
  finishIcmpChecksum(
    &writer, at: at, source: addresses.source, destination: addresses.destination)
  return true
}
