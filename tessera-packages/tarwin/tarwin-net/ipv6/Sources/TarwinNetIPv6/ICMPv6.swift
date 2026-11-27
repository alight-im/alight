/// ICMPv6 error decode, echo codec and error origination (RFC 4443).
/// Neighbor-discovery messages are ICMPv6 too, but their validation and
/// state machines live in `Neighbors.swift` and `RouterDiscovery.swift`;
/// this file is the error/diagnostic half the IPv6 packet path needs.
///
/// Error packets are originated only from wire evidence. Rate limiting is
/// deliberately not hidden in the codec: RFC 4443 §2.4(f) makes it a node
/// policy depending on interface and destination state, which the owning
/// network worker must apply before calling `writeICMPv6ErrorPacket`.

/// The error semantics of one ICMPv6 message type < 128. Unknown error
/// types are preserved rather than dropped: RFC 4443 §2.4(a) requires an
/// unknown error to reach the upper-layer process when the embedded
/// original packet identifies one.
public enum ICMPv6ErrorKind: Equatable, Sendable {
  case noRoute
  case administrativelyProhibited
  case beyondScope
  case addressUnreachable
  case portUnreachable
  case packetTooBig(mtu: UInt32)
  case timeExceededHopLimit
  case timeExceededFragmentReassembly
  case parameterProblem(code: UInt8, pointer: UInt32)
  /// An error type/code this implementation does not otherwise know.
  case other(type: UInt8, code: UInt8)
}

/// The upper-layer evidence recovered from the packet embedded in an
/// ICMPv6 error. Ports are nil when the embedded prefix ends before the
/// transport header or the original was a non-first fragment.
public struct ICMPv6WireError: Equatable, Sendable {
  public let kind: ICMPv6ErrorKind
  public let originalProtocol: UInt8?
  public let originalSource: NetAddress
  public let originalDestination: NetAddress
  public let sourcePort: UInt16?
  public let destinationPort: UInt16?
  /// Bytes of the invoking packet present in the error body.
  public let embeddedBytes: Int
}

private func icmp6Kind(type: UInt8, code: UInt8, word: UInt32) -> ICMPv6ErrorKind {
  switch type {
  case 1:
    switch code {
    case 0: return .noRoute
    case 1: return .administrativelyProhibited
    case 2: return .beyondScope
    case 3: return .addressUnreachable
    case 4: return .portUnreachable
    default: return .other(type: type, code: code)
    }
  case 2:
    return code == 0 ? .packetTooBig(mtu: word) : .other(type: type, code: code)
  case 3:
    switch code {
    case 0: return .timeExceededHopLimit
    case 1: return .timeExceededFragmentReassembly
    default: return .other(type: type, code: code)
    }
  case 4:
    return code <= 2 ? .parameterProblem(code: code, pointer: word) : .other(type: type, code: code)
  default:
    return .other(type: type, code: code)
  }
}

/// Structurally locate the transport header of the IPv6 packet embedded
/// in an ICMPv6 error. This is attribution of a packet this node already
/// sent, not receive acceptance: malformed option semantics cannot make
/// the evidence better, while an incomplete chain means the upper-layer
/// protocol is unrecoverable. Fragment headers contribute their embedded
/// upper-layer protocol even when a non-first fragment carries no ports.
private func icmp6EmbeddedTransport(_ bytes: PacketBytes, _ start: Int, _ limit: Int)
  -> (proto: UInt8, offset: Int?)?
{
  guard limit - start >= 40, bytes[start] >> 4 == 6 else { return nil }
  let declaredEnd = start + 40 + Int(word(bytes, start + 4))
  var proto = bytes[start + 6]
  var cursor = start + 40
  var extensions = 0
  while proto == 0 || proto == 43 || proto == 44 || proto == 60 {
    extensions += 1
    // RFC 8200 permits at most one hop-by-hop header and a bounded chain
    // by packet length. This scan is only recovery; a loop of zero-length
    // headers is impossible because every extension is at least eight
    // bytes, but the count keeps malicious declared lengths from costing
    // more than the embedded prefix itself.
    if extensions > 154 { return nil }
    if proto == 44 {
      guard limit - cursor >= 8, cursor + 8 <= declaredEnd else { return nil }
      let field = word(bytes, cursor + 2)
      let fragmentedProto = bytes[cursor]
      let first = field & 0xfff8 == 0
      return (fragmentedProto, first ? cursor + 8 : nil)
    }
    guard limit - cursor >= 2 else { return nil }
    let after = cursor + (Int(bytes[cursor + 1]) + 1) * 8
    // A quoted prefix may end before the packet, but a header claiming
    // bytes beyond the declared IPv6 payload is malformed evidence.
    guard after <= limit, after <= declaredEnd else { return nil }
    proto = bytes[cursor]
    cursor = after
  }
  if proto == 59 { return nil }
  return (proto, cursor)
}

/// Decode one ICMPv6 error message handed in as the bare ICMPv6 body
/// (type at index 0) of the packet from `source` to `destination`. Nil
/// for informational messages, checksum failure or a body too short to
/// contain both the error header and the fixed IPv6 header it must quote.
public func parseICMPv6Error(
  _ message: PacketBytes, source: NetAddress, destination: NetAddress
) -> ICMPv6WireError? {
  guard source.isV6, destination.isV6, message.count >= 48, message[0] < 128,
    ipv6TransportChecksumValid(
      message: message, source: source, destination: destination, transportProtocol: 58)
  else { return nil }
  let kind = icmp6Kind(type: message[0], code: message[1], word: long(message, 4))
  guard let sourceAddress = NetAddress(message, at: 8 + 8, family: .v6),
    let destinationAddress = NetAddress(message, at: 8 + 24, family: .v6)
  else { return nil }
  let scanned = icmp6EmbeddedTransport(message, 8, message.count)
  var sourcePort: UInt16?
  var destinationPort: UInt16?
  if let scanned, let transport = scanned.offset,
    (scanned.proto == 6 || scanned.proto == 17), transport <= message.count,
    message.count - transport >= 4
  {
    sourcePort = UInt16(word(message, transport))
    destinationPort = UInt16(word(message, transport + 2))
  }
  return ICMPv6WireError(
    kind: kind, originalProtocol: scanned?.proto,
    originalSource: sourceAddress, originalDestination: destinationAddress,
    sourcePort: sourcePort, destinationPort: destinationPort,
    embeddedBytes: message.count - 8)
}

/// Byte bounds of an echo body inside the message it was decoded from.
public struct ICMPv6Echo: Equatable, Sendable {
  public let request: Bool
  public let identifier: UInt16
  public let sequence: UInt16
  public let bodyOffset: Int
  public let bodyBytes: Int
}

/// Decode an ICMPv6 echo request (128) or reply (129) after checksum
/// validation. Nil for every other message or malformed echo header.
public func parseICMPv6Echo(
  _ message: PacketBytes, source: NetAddress, destination: NetAddress
) -> ICMPv6Echo? {
  guard source.isV6, destination.isV6, message.count >= 8, message[1] == 0,
    message[0] == 128 || message[0] == 129,
    ipv6TransportChecksumValid(
      message: message, source: source, destination: destination, transportProtocol: 58)
  else { return nil }
  return ICMPv6Echo(
    request: message[0] == 128, identifier: UInt16(word(message, 4)),
    sequence: UInt16(word(message, 6)), bodyOffset: 8, bodyBytes: message.count - 8)
}

private func finishICMPv6Checksum(
  _ writer: inout PacketWriter, at start: Int, source: NetAddress, destination: NetAddress
) {
  // Invariant: `start <= writer.count`; the suffix is the complete ICMPv6
  // message whose checksum bytes the caller wrote as zero.
  guard let message = writer.written.suffix(from: start),
    let checksum = ipv6TransportChecksum(
      message: message, source: source, destination: destination, transportProtocol: 58)
  else { preconditionFailure("ICMPv6 checksum over a message just written") }
  writer.set(word: start + 2, checksum)
}

/// Write a bare ICMPv6 echo message. The caller wraps it in IPv6. False,
/// writing nothing, when the addresses are not IPv6 or the writer lacks
/// exactly the room the message needs; partial writes never escape.
public func writeICMPv6Echo(
  request: Bool, identifier: UInt16, sequence: UInt16, body: PacketBytes,
  source: NetAddress, destination: NetAddress, into writer: inout PacketWriter
) -> Bool {
  guard source.isV6, destination.isV6, writer.remaining >= 8 + body.count else { return false }
  let start = writer.count
  _ = writer.append(request ? 128 : 129)
  _ = writer.append(0)
  _ = writer.append(word: 0)
  _ = writer.append(word: identifier)
  _ = writer.append(word: sequence)
  _ = writer.append(body)
  finishICMPv6Checksum(&writer, at: start, source: source, destination: destination)
  return true
}

private func icmp6ErrorTypeCode(_ kind: ICMPv6ErrorKind) -> (type: UInt8, code: UInt8, word: UInt32)? {
  switch kind {
  case .noRoute: return (1, 0, 0)
  case .administrativelyProhibited: return (1, 1, 0)
  case .beyondScope: return (1, 2, 0)
  case .addressUnreachable: return (1, 3, 0)
  case .portUnreachable: return (1, 4, 0)
  case .packetTooBig(let mtu): return (2, 0, mtu)
  case .timeExceededHopLimit: return (3, 0, 0)
  case .timeExceededFragmentReassembly: return (3, 1, 0)
  case .parameterProblem(let code, let pointer):
    guard code <= 2 else { return nil }
    return (4, code, pointer)
  case .other: return nil
  }
}

/// Write a bare ICMPv6 error message quoting `invoking` exactly as far
/// as the caller supplies it. The invoking bytes normally end at
/// `icmp6ErrorQuoteLimit` or the invoking packet, whichever is shorter.
/// False, writing nothing, when the kind is not a defined wire error.
public func writeICMPv6Error(
  kind: ICMPv6ErrorKind, invoking: PacketBytes,
  source: NetAddress, destination: NetAddress, into writer: inout PacketWriter
) -> Bool {
  guard source.isV6, destination.isV6, let encoded = icmp6ErrorTypeCode(kind),
    writer.remaining >= 8 + invoking.count
  else { return false }
  let start = writer.count
  _ = writer.append(encoded.type)
  _ = writer.append(encoded.code)
  _ = writer.append(word: 0)
  _ = writer.append(long: encoded.word)
  _ = writer.append(invoking)
  finishICMPv6Checksum(&writer, at: start, source: source, destination: destination)
  return true
}

/// The most of an invoking IPv6 packet an ICMPv6 error quotes: what fits
/// the minimum IPv6 MTU after the IPv6 and ICMPv6 error headers.
public var icmp6ErrorQuoteLimit: Int { 1280 - 40 - 8 }

/// Whether the invoking packet arrived as a link-layer group transmission.
/// RFC 4443 §2.4(e.4/e.5) makes this separate from the IPv6 destination;
/// an IPv6 packet cannot carry that evidence, so the interface input path
/// supplies it.
public enum ICMPv6LinkEvidence: Equatable, Sendable {
  case unicast
  case multicastOrBroadcast
}

/// Best-effort recognition of an ICMPv6 error or redirect behind
/// extension headers. Error-origination prohibitions take precedence over
/// extension error reporting, and this scan needs only header lengths: it
/// never interprets the malformed option that may have caused a Parameter
/// Problem. In a fragmented datagram the type byte exists only in the
/// first fragment; a non-first fragment is not recognizable evidence and
/// is neither misread as an error nor as another ICMPv6 message.
private func icmp6RecognizableErrorOrRedirect(_ packet: PacketBytes) -> Bool {
  guard packet.count >= 41, packet[0] >> 4 == 6 else { return false }
  let end = min(packet.count, 40 + Int(word(packet, 4)))
  var next = packet[6]
  var cursor = 40
  var extensions = 0
  while next == 0 || next == 43 || next == 44 || next == 60 {
    extensions += 1
    if extensions > 154 { return false }
    if next == 44 {
      guard cursor + 8 <= end else { return false }
      let fragmentedProto = packet[cursor]
      let field = word(packet, cursor + 2)
      guard fragmentedProto == 58, field & 0xfff8 == 0 else { return false }
      next = fragmentedProto
      cursor += 8
    } else {
      guard cursor + 2 <= end else { return false }
      let after = cursor + (Int(packet[cursor + 1]) + 1) * 8
      guard after <= end else { return false }
      next = packet[cursor]
      cursor = after
    }
  }
  guard next == 58, cursor < end else { return false }
  switch packet[cursor] {
  case 1, 2, 3, 4, 137: return true
  default: return false
  }
}

/// Whether the multicast exceptions of RFC 4443 §2.4(e.3–e.5) permit this
/// error. A Packet Too Big is always permitted; a Parameter Problem code 2
/// is permitted only when its pointer names an unrecognized option whose
/// action bits are exactly 10 (discard and report even to multicast).
private func icmp6MulticastException(_ packet: PacketBytes, kind: ICMPv6ErrorKind) -> Bool {
  switch kind {
  case .packetTooBig:
    return true
  case .parameterProblem(let code, let pointer):
    guard code == 2, UInt64(pointer) <= UInt64(Int.max), packet.count > Int(pointer) else {
      return false
    }
    return packet[Int(pointer)] >> 6 == 2
  default:
    return false
  }
}

/// Write the whole IPv6 ICMPv6 error packet answering `invoking`, whose
/// bytes start at the invoking IPv6 header and may include link padding.
/// The quote ends at the invoking packet's payload end, never in padding,
/// and at `icmp6ErrorQuoteLimit`. The reply source is `source` when given,
/// otherwise the invoking destination; it must be an IPv6 unicast address
/// of this node. Composition passes `source` when the invoking destination
/// was multicast, anycast or a unicast address the node does not own, as
/// RFC 4443 §2.2 requires. False, writing nothing, when RFC 4443 §2.4
/// forbids the error or the writer lacks room.
public func writeICMPv6ErrorPacket(
  invoking: PacketBytes, kind: ICMPv6ErrorKind, hopLimit: UInt8,
  source: NetAddress? = nil, linkLayer: ICMPv6LinkEvidence = .unicast,
  into writer: inout PacketWriter
) -> Bool {
  guard hopLimit != 0, let header = IPv6Header(parsing: invoking),
    icmp6ErrorTypeCode(kind) != nil, !icmp6RecognizableErrorOrRedirect(invoking)
  else { return false }
  let groupDestined = header.destination.isMulticast || linkLayer == .multicastOrBroadcast
  guard !groupDestined || icmp6MulticastException(invoking, kind: kind) else { return false }
  let replySource = source ?? header.destination
  guard replySource.isV6, !replySource.isUnspecified, !replySource.isMulticast,
    !header.source.isUnspecified, !header.source.isMulticast
  else { return false }
  let quoteBytes = min(header.payloadEnd, invoking.count, icmp6ErrorQuoteLimit)
  guard let quote = invoking.slice(0, quoteBytes),
    writer.remaining >= IPv6Header.byteCount + 8 + quoteBytes,
    let replyHeader = IPv6Header(
      payloadBytes: 8 + quoteBytes, nextHeader: 58, hopLimit: hopLimit,
      source: replySource, destination: header.source)
  else { return false }
  guard replyHeader.write(into: &writer) else { return false }
  return writeICMPv6Error(
    kind: kind, invoking: quote, source: replySource, destination: header.source,
    into: &writer)
}
