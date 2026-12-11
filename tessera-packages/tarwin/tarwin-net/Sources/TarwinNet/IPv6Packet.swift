/// IPv6 fixed-header and packet-path primitives (RFC 8200). The transport
/// demux itself stays in the TCP/UDP/ICMP packages: this module proves the
/// header extent, extension-chain shape and fragment boundary they consume.

/// The fixed IPv6 header as wire facts. `payloadBytes` is the payload-length
/// field, never the number of bytes the link frame happened to carry.
public struct IPv6Header: Equatable, Sendable {
  public static var byteCount: Int { 40 }

  public let trafficClass: UInt8
  /// The low 20 bits of the version/traffic-class/flow-label word.
  public let flowLabel: UInt32
  public let payloadBytes: Int
  public let nextHeader: UInt8
  public let hopLimit: UInt8
  public let source: NetAddress
  public let destination: NetAddress

  public init?(
    trafficClass: UInt8 = 0, flowLabel: UInt32 = 0, payloadBytes: Int, nextHeader: UInt8,
    hopLimit: UInt8, source: NetAddress, destination: NetAddress
  ) {
    guard flowLabel <= 0x000f_ffff, payloadBytes >= 0, payloadBytes <= 0xffff,
      source.isV6, destination.isV6
    else { return nil }
    self.trafficClass = trafficClass
    self.flowLabel = flowLabel
    self.payloadBytes = payloadBytes
    self.nextHeader = nextHeader
    self.hopLimit = hopLimit
    self.source = source
    self.destination = destination
  }

  /// Parse only the fixed header. The packet may carry link padding after
  /// the payload; parsing the chain is `classifyIPv6Input`'s job.
  public init?(parsing packet: PacketBytes) {
    guard packet.count >= Self.byteCount, packet[0] >> 4 == 6,
      let source = NetAddress(packet, at: 8, family: .v6),
      let destination = NetAddress(packet, at: 24, family: .v6)
    else { return nil }
    let payloadBytes = Int(word(packet, 4))
    guard payloadBytes <= packet.count - Self.byteCount else { return nil }
    trafficClass = (packet[0] & 0x0f) << 4 | packet[1] >> 4
    flowLabel = (UInt32(packet[1] & 0x0f) << 16) | UInt32(packet[2]) << 8 | UInt32(packet[3])
    self.payloadBytes = payloadBytes
    nextHeader = packet[6]
    hopLimit = packet[7]
    self.source = source
    self.destination = destination
  }

  /// Offset after the IPv6 payload in a packet this header was parsed from;
  /// bytes after it are link padding and never input to a transport.
  public var payloadEnd: Int { Self.byteCount + payloadBytes }

  /// Append the fixed header. False writes nothing when the writer lacks
  /// room; the initializer already proved the wire facts.
  public func write(into out: inout PacketWriter) -> Bool {
    guard out.remaining >= Self.byteCount else { return false }
    _ = out.append(0x60 | (trafficClass >> 4))
    _ = out.append(
      (trafficClass & 0x0f) << 4 | UInt8(truncatingIfNeeded: flowLabel >> 16))
    _ = out.append(UInt8(truncatingIfNeeded: flowLabel >> 8))
    _ = out.append(UInt8(truncatingIfNeeded: flowLabel))
    _ = out.append(word: UInt16(payloadBytes))
    _ = out.append(nextHeader)
    _ = out.append(hopLimit)
    _ = out.append(source)
    return out.append(destination)
  }
}

/// What the IPv6 input path proved about one packet before transport demux.
public enum IPv6Input: Equatable, Sendable {
  /// An upper-layer protocol starts at `offset`; `end` excludes padding.
  case transport(header: IPv6Header, protocol: UInt8, offset: Int, end: Int)
  /// A fragment header starts at `offset`. Reassembly owns it from here.
  case fragment(header: IPv6Header, offset: Int, end: Int, lastNextField: Int)
  /// Valid No Next Header input; there is nothing to demux.
  case noNextHeader(header: IPv6Header, end: Int)
  /// Well-formed IPv6 outside the implemented host profile; drop silently.
  case unsupported(header: IPv6Header)
  /// RFC 8200 evidence for an ICMPv6 Parameter Problem.
  case parameterProblem(header: IPv6Header, code: UInt8, pointer: Int)
  /// Malformed fixed-header, length, chain-order or option evidence.
  case invalid
}

/// Classify one IPv6 packet for the host input path. This is the public
/// composition of fixed-header parsing and extension-chain validation: a
/// caller never reinterprets bytes past `end`, whether they came from link
/// padding or a longer driver completion.
public func classifyIPv6Input(_ packet: PacketBytes) -> IPv6Input {
  guard let header = IPv6Header(parsing: packet) else { return .invalid }
  switch parseIpv6Chain(packet) {
  case .transport(let proto, let offset, let end):
    return .transport(header: header, protocol: proto, offset: offset, end: end)
  case .fragment(let offset, let end, let lastNextField):
    return .fragment(header: header, offset: offset, end: end, lastNextField: lastNextField)
  case .noNextHeader(let end):
    return .noNextHeader(header: header, end: end)
  case .unsupported:
    return .unsupported(header: header)
  case .parameterProblem(let code, let pointer):
    return .parameterProblem(header: header, code: code, pointer: pointer)
  case .invalid:
    return .invalid
  }
}

/// How writing an outgoing IPv6 packet ended. Only `.written` moved the
/// writer.
public enum IPv6PacketWrite: Equatable, Sendable {
  /// Addresses, hop limit or length evidence cannot describe a packet.
  case invalid
  /// The packet exceeds the path MTU or the 16-bit payload-length profile.
  case tooLarge
  /// The packet is sendable but the caller's writer is too small.
  case noRoom
  case written
}

/// Route-independent facts a transport chooses for one outgoing IPv6
/// packet. `trafficClass` includes both DSCP and ECN because ECN belongs to
/// the transport's congestion-control state, not to static route policy.
public struct IPv6PacketPath: Equatable, Sendable {
  public let source: NetAddress
  public let destination: NetAddress
  public let hopLimit: UInt8
  public let mtu: Int
  public let trafficClass: UInt8
  public let flowLabel: UInt32

  public init?(
    source: NetAddress, destination: NetAddress, hopLimit: UInt8, mtu: Int,
    trafficClass: UInt8 = 0, flowLabel: UInt32 = 0
  ) {
    guard source.isV6, destination.isV6, !source.isUnspecified, !source.isMulticast,
      !destination.isUnspecified,
      hopLimit != 0, mtu >= IPv6Header.byteCount, flowLabel <= 0x000f_ffff
    else { return nil }
    self.source = source
    self.destination = destination
    self.hopLimit = hopLimit
    self.mtu = mtu
    self.trafficClass = trafficClass
    self.flowLabel = flowLabel
  }

  /// Write the fixed header and payload as one contiguous packet. The
  /// payload view must not overlap the writer. Fragmentation is not implicit:
  /// a payload that does not fit the path is `.tooLarge`, and transport or
  /// composition decides whether RFC 8200 fragmentation is appropriate.
  public func write(
    nextHeader: UInt8, payload: PacketBytes, into out: inout PacketWriter
  ) -> IPv6PacketWrite {
    guard payload.count <= 0xffff else { return .tooLarge }
    guard IPv6Header.byteCount + payload.count <= mtu else { return .tooLarge }
    guard out.remaining >= IPv6Header.byteCount + payload.count else { return .noRoom }
    guard
      let header = IPv6Header(
        trafficClass: trafficClass, flowLabel: flowLabel, payloadBytes: payload.count,
        nextHeader: nextHeader, hopLimit: hopLimit, source: source, destination: destination)
    else { return .invalid }
    guard header.write(into: &out), out.append(payload) else { return .noRoom }
    return .written
  }
}

private func foldIPv6Sum(_ sum: UInt64) -> UInt32 {
  var folded = sum
  while folded >> 16 != 0 { folded = (folded & 0xffff) + (folded >> 16) }
  return UInt32(folded)
}

private func sumIPv6Address(_ address: NetAddress) -> UInt32 {
  var sum: UInt64 = 0
  var shift: UInt64 = 0
  while shift < 64 {
    sum += (address.high >> shift) & 0xffff
    sum += (address.low >> shift) & 0xffff
    shift += 16
  }
  return foldIPv6Sum(sum)
}

/// The folded ICMPv6/transport pseudo-header sum, nil when the addresses or
/// length are outside the implemented IPv6 packet profile. Jumbograms are
/// deliberately absent: the fixed payload-length field is authoritative.
public func ipv6PseudoHeaderSum(
  source: NetAddress, destination: NetAddress, transportProtocol: UInt8, length: Int
) -> UInt32? {
  guard source.isV6, destination.isV6, length >= 0, length <= 0xffff else { return nil }
  return foldIPv6Sum(
    UInt64(sumIPv6Address(source)) + UInt64(sumIPv6Address(destination)) + UInt64(length)
      + UInt64(transportProtocol))
}

/// The checksum value to insert in an ICMPv6/UDP/TCP header whose checksum
/// field is zero. `message` is exactly the transport bytes covered by the
/// pseudo-header. Nil means the pseudo-header facts are not IPv6 facts.
public func ipv6TransportChecksum(
  message: PacketBytes, source: NetAddress, destination: NetAddress, transportProtocol: UInt8
) -> UInt16? {
  guard let pseudo = ipv6PseudoHeaderSum(
    source: source, destination: destination, transportProtocol: transportProtocol,
    length: message.count)
  else { return nil }
  let sum = sumBytes(message, 0, message.count, pseudo)
  return UInt16(truncatingIfNeeded: 0xffff ^ sum)
}

/// Whether a received transport message's checksum verifies under the
/// packet's pseudo-header.
public func ipv6TransportChecksumValid(
  message: PacketBytes, source: NetAddress, destination: NetAddress, transportProtocol: UInt8
) -> Bool {
  guard let pseudo = ipv6PseudoHeaderSum(
    source: source, destination: destination, transportProtocol: transportProtocol,
    length: message.count)
  else { return false }
  return sumBytes(message, 0, message.count, pseudo) == 0xffff
}
