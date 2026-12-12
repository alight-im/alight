import TarwinNetIPv6
/// The IP header every locally originated packet starts with, and the
/// checksum arithmetic its transports share (decision NET-036).

/// Where an outgoing packet goes and how: the addresses and the per-packet
/// IP fields its route and its endpoint decided.
public struct IpPath: Equatable, Sendable {
  public let source: NetAddress
  public let destination: NetAddress
  public let hops: UInt8
  public let mtu: UInt32
  /// DSCP marking for the emitted header (§15.2 TypeOfService).
  public let dscp: UInt8

  public init(
    source: NetAddress, destination: NetAddress, hops: UInt8, mtu: UInt32, dscp: UInt8 = 0
  ) {
    self.source = source
    self.destination = destination
    self.hops = hops
    self.mtu = mtu
    self.dscp = dscp
  }

  /// Both addresses are of one family and the packet may travel at least
  /// one hop.
  var usable: Bool { source.family == destination.family && hops != 0 }
}

/// How writing an outgoing packet ended. Only `written` moved the writer.
public enum PacketWrite: Equatable, Sendable {
  /// The path or the message cannot be sent at all.
  case invalid
  /// The packet exceeds the path's MTU or what its length fields can state.
  case tooLarge
  /// The packet is sendable but the writer has too little room for it.
  case noRoom
  case written
}

/// A one's-complement sum folded until it fits sixteen bits.
func foldSum(_ sum: UInt64) -> UInt32 {
  var folded = sum
  while folded >> 16 != 0 { folded = (folded & 0xffff) + (folded >> 16) }
  return UInt32(folded)
}

/// The one's-complement sum of an address's 16-bit words, folded.
func sumAddress(_ address: NetAddress) -> UInt32 {
  // The unused bytes of an IPv4 address are zero and add nothing.
  var sum: UInt64 = 0
  var shift: UInt64 = 0
  while shift < 64 {
    sum += (address.high >> shift) & 0xffff
    sum += (address.low >> shift) & 0xffff
    shift += 16
  }
  return foldSum(sum)
}

/// The pseudo-header sum of a transport of `length` bytes, folded.
func pseudoHeaderSum(
  source: NetAddress, destination: NetAddress, transportProtocol: UInt8, length: Int
) -> UInt32 {
  foldSum(
    UInt64(sumAddress(source)) + UInt64(sumAddress(destination)) + UInt64(length)
      + UInt64(transportProtocol))
}

/// Byte length of the option-free IP header of `family`.
func ipHeaderLength(_ family: IpFamily) -> Int { family == .v4 ? 20 : 40 }

/// Write the IP header of a packet carrying `payloadBytes` of
/// `transportProtocol`: IPv4 without options, never fragmentable, with its
/// header checksum; or the fixed IPv6 header. `ecn` is the packet's IP-ECN
/// field (Not-ECT unless the transport negotiated otherwise). False, writing nothing, when
/// the addresses are of different families, the packet length does not fit
/// its length field, or the header does not fit the writer.
func writeIpHeader(
  source: NetAddress, destination: NetAddress, transportProtocol: UInt8, hops: UInt8,
  dscp: UInt8 = 0, ecn: IpEcn = .notEct, payloadBytes: Int, to writer: inout PacketWriter
) -> Bool {
  guard source.family == destination.family, payloadBytes >= 0 else { return false }
  let header = ipHeaderLength(source.family)
  guard writer.remaining >= header else { return false }
  // DSCP is the upper six bits of the traffic class; the low two are the
  // ECN field, which belongs to the transport's congestion control.
  let trafficClass = dscp << 2 | ecn.rawValue
  // Room for the header was proved above, so no append below fails.
  if source.family == .v4 {
    guard payloadBytes <= 0xffff - header else { return false }
    let first = UInt16(0x45) << 8 | UInt16(trafficClass)
    let total = UInt16(header + payloadBytes)
    let flags: UInt16 = 0x4000  // do not fragment
    let life = UInt16(hops) << 8 | UInt16(transportProtocol)
    let sum = foldSum(
      UInt64(first) + UInt64(total) + UInt64(flags) + UInt64(life) + UInt64(sumAddress(source))
        + UInt64(sumAddress(destination)))
    _ = writer.append(word: first)
    _ = writer.append(word: total)
    _ = writer.append(word: 0)
    _ = writer.append(word: flags)
    _ = writer.append(word: life)
    _ = writer.append(word: UInt16(truncatingIfNeeded: 0xffff ^ sum))
  } else {
    guard payloadBytes <= 0xffff else { return false }
    _ = writer.append(0x60 | (trafficClass >> 4))
    _ = writer.append((trafficClass & 0x0f) << 4)
    _ = writer.append(word: 0)
    _ = writer.append(word: UInt16(payloadBytes))
    _ = writer.append(transportProtocol)
    _ = writer.append(hops)
  }
  _ = writer.append(source)
  _ = writer.append(destination)
  return true
}
