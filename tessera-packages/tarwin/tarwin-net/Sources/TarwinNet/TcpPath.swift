import TarwinNetIPv6
/// The route of one TCP connection and the writer of its segments (decision
/// NET-064). Nothing in this file allocates: the addresses are inline
/// values and a segment is written at a `PacketWriter`'s cursor over memory
/// the caller owns.

/// An established route is supplied by the network policy/route owner. It
/// reserves the source port and prevents reuse of a live or TIME-WAIT tuple.
public struct TcpPath: Equatable {
  /// Offload-consumption state is a property of the interface generation,
  /// never of the connection's identity: two paths with the same tuple and
  /// route facts are the same path whether or not hardware completes their
  /// checksums.
  public static func == (a: TcpPath, b: TcpPath) -> Bool {
    a.localAddress == b.localAddress && a.remoteAddress == b.remoteAddress
      && a.localPort == b.localPort && a.remotePort == b.remotePort && a.mtu == b.mtu
      && a.hops == b.hops && a.dscp == b.dscp
  }
  public let localAddress: NetAddress, remoteAddress: NetAddress
  public let localPort: UInt16, remotePort: UInt16, mtu: Int
  /// Endpoint-controlled emission fields. They are mutable because Ttl and
  /// TypeOfService are live endpoint options; addresses, ports and MTU are
  /// connection identity or route facts and remain fixed.
  public var hops: UInt8
  /// DSCP in the upper six bits of the IP traffic class. The low two ECN
  /// bits belong to congestion control and are never part of this value.
  public var dscp: UInt8
  /// Transmit checksum-offload consumption for this path: when set, a
  /// segment carries only the pseudo-header partial sum and the interface
  /// hardware completes it (same contract as UDP, EX-103). Composition
  /// stamps it once per connection when the egress interface has the
  /// capability.
  public var checksumOffload = false
  /// Largest IP packet bytes the composition's transmit path can hand to a
  /// TCP-segmentation-capable interface, zero when TSO is unavailable. The
  /// connection still tracks ordinary MSS-sized flights; this cap only lets
  /// contiguous first transmissions share one hardware-segmented superframe.
  /// It is offload-consumption state, never path identity.
  public var tcpSegmentationFrameBytes = 0

  /// Nil unless both addresses are unicast addresses of one family, both
  /// ports are nonzero, the MTU is at least the family's minimum and at
  /// most what an IP length field states, and the packet may travel a hop.
  public init?(
    local: NetAddress, remote: NetAddress, localPort: UInt16, remotePort: UInt16, mtu: Int,
    hops: UInt8 = 64, dscp: UInt8 = 0
  ) {
    guard local.family == remote.family, TcpPath.unicast(local), TcpPath.unicast(remote),
      localPort > 0, remotePort > 0, mtu >= (local.isV6 ? 1280 : 68), mtu <= 65535, hops > 0,
      dscp <= 63
    else { return nil }
    localAddress = local
    remoteAddress = remote
    self.localPort = localPort
    self.remotePort = remotePort
    self.mtu = mtu
    self.hops = hops
    self.dscp = dscp
  }

  /// An address a connection can have as an end: IPv4 outside 0/8 and the
  /// multicast and reserved classes, IPv6 other than :: and multicast.
  private static func unicast(_ address: NetAddress) -> Bool {
    address.isV6 ? address[0] != 255 && !address.isUnspecified : address[0] > 0 && address[0] < 224
  }

  public var family: IpFamily { localAddress.family }
  var ip: Int { ipHeaderLength(localAddress.family) }
  var mss: Int { mtu - ip - 20 }

  /// The segment came from this path's remote end to its local end.
  func matches(_ segment: TcpWireSegment) -> Bool {
    segment.source == remoteAddress && segment.destination == localAddress
      && segment.sourcePort == remotePort && segment.destinationPort == localPort
  }

  /// Byte length of the headers of a segment with `optionBytes` of options
  /// (padded to a whole number of 32-bit words).
  func headerLength(optionBytes: Int) -> Int { ip + 20 + ((optionBytes + 3) & ~3) }

  /// Write one segment at the writer's cursor: the IP header, the TCP
  /// header with `options` padded with end-of-option octets, then `data`.
  /// `referencedBytes` of further payload follow outside the writer (pinned
  /// sources published by reference, section 21.2); the lengths count
  /// them. `ae` sets the RFC 9768 AE flag; `mark` is the IP-ECN field (nil
  /// leaves Not-ECT, which is right for SYNs and for connections where ECN
  /// negotiation did not complete). Only the low sixteen bits of `window`
  /// are written: the caller has scaled it.
  ///
  /// The checksum field holds one of three things. With checksum offload,
  /// or for a segmentation superframe (`segmentedChecksumSeed`: the
  /// hardware rewrites sequence numbers and lengths for each segment it
  /// emits, so it necessarily completes the checksum), the folded
  /// pseudo-header sum. With referenced payload, the folded sum of the
  /// pseudo header and everything written here, not complemented: the
  /// publisher adds the payload's sum, which joins on a word boundary
  /// because `data` is then empty or even. Otherwise the complete checksum.
  ///
  /// False, writing nothing, when the options exceed forty bytes, the
  /// packet's length does not fit its IP length field, or the writer has
  /// too little room.
  func writeSegment(
    sequence: UInt32, acknowledgment: UInt32, flags: UInt8, window: UInt32, options: PacketBytes,
    data: PacketBytes, ae: Bool = false, mark: IpEcn? = nil, segmentedChecksumSeed: Bool = false,
    referencedBytes: Int = 0, to writer: inout PacketWriter
  ) -> Bool {
    writeSegment(
      sequence: sequence, acknowledgment: acknowledgment, flags: flags, window: window,
      options: options, payload: TcpPayload(data), ae: ae, mark: mark,
      segmentedChecksumSeed: segmentedChecksumSeed, referencedBytes: referencedBytes, to: &writer)
  }

  /// The same with the payload where it lies, in its one or two pieces.
  func writeSegment(
    sequence: UInt32, acknowledgment: UInt32, flags: UInt8, window: UInt32, options: PacketBytes,
    payload: TcpPayload, ae: Bool = false, mark: IpEcn? = nil,
    segmentedChecksumSeed: Bool = false, referencedBytes: Int = 0, to writer: inout PacketWriter
  ) -> Bool {
    let data = payload
    guard options.count <= 40, referencedBytes >= 0 else { return false }
    let padding = ((options.count + 3) & ~3) - options.count
    let header = 20 + options.count + padding
    let tcp = header + data.count + referencedBytes
    guard tcp <= 0xffff - (localAddress.isV6 ? 0 : ip), writer.remaining >= ip + header + data.count
    else { return false }
    let base = writer.count + ip
    // Room and lengths were proved above, so no append below fails.
    _ = writeIpHeader(
      source: localAddress, destination: remoteAddress, transportProtocol: 6, hops: hops,
      dscp: dscp, ecn: mark ?? .notEct, payloadBytes: tcp, to: &writer)
    _ = writer.append(word: localPort)
    _ = writer.append(word: remotePort)
    _ = writer.append(long: sequence)
    _ = writer.append(long: acknowledgment)
    _ = writer.append(UInt8(header / 4) << 4 | (ae ? TcpEcnBit.ae : 0))
    _ = writer.append(flags)
    _ = writer.append(word: UInt16(truncatingIfNeeded: window))
    // Checksum and urgent pointer.
    _ = writer.append(zeros: 4)
    _ = writer.append(options)
    _ = writer.append(zeros: padding)
    _ = writer.append(data.first)
    _ = writer.append(data.second)
    let pseudo = pseudoHeaderSum(
      source: localAddress, destination: remoteAddress, transportProtocol: 6, length: tcp)
    let field: UInt32
    if checksumOffload || segmentedChecksumSeed {
      field = pseudo
    } else {
      let sum = foldSum(UInt64(sumBytes(writer.written, base, header + data.count, pseudo)))
      field = referencedBytes > 0 ? sum : 0xffff ^ sum
    }
    writer.set(word: base + 16, UInt16(truncatingIfNeeded: field))
    return true
  }
}

/// Finish the TCP checksum of a segment whose payload is transmitted by
/// reference. The checksum field already holds the folded, uncomplemented
/// sum of the pseudo-header and the header bytes (`writeSegment` with
/// `referencedBytes`); the referenced payload's folded sum joins it exactly
/// once and the result is complemented in place. False, changing nothing,
/// when the bytes are not at least one IPv4 or IPv6 TCP header. The payload
/// sum may be in the 17-bit folded form `sumBytes` returns.
@discardableResult
func completeReferencedChecksum(
  _ header: UnsafeMutableRawBufferPointer, payloadSum: UInt32
) -> Bool {
  guard header.count >= 20 else { return false }
  let first = header.load(fromByteOffset: 0, as: UInt8.self)
  let ip: Int
  switch first >> 4 {
  case 4:
    ip = Int(first & 0x0f) * 4
    guard ip >= 20 else { return false }
  case 6:
    ip = 40
  default:
    return false
  }
  guard header.count >= ip + 20 else { return false }
  let high = header.load(fromByteOffset: ip + 16, as: UInt8.self)
  let low = header.load(fromByteOffset: ip + 17, as: UInt8.self)
  var sum = UInt32(high) << 8 | UInt32(low)
  sum += (payloadSum & 0xffff) + (payloadSum >> 16)
  sum = (sum & 0xffff) + (sum >> 16)
  sum = (sum & 0xffff) + (sum >> 16)
  let final = 0xffff ^ sum
  header.storeBytes(of: UInt8(final >> 8), toByteOffset: ip + 16, as: UInt8.self)
  header.storeBytes(of: UInt8(final & 0xff), toByteOffset: ip + 17, as: UInt8.self)
  return true
}

/// One segment as a connection hands it to its transmit path: the bytes it
/// wrote and what the transmit path must know to send them. A view like
/// `PacketBytes`, valid for the length of the call it is given to.
public struct TcpEmission {
  /// The headers and any payload the connection owns.
  public let wire: PacketBytes
  /// Not zero when the segment is a train for the interface to cut into
  /// segments of this many payload bytes; its checksum field is then the
  /// seed the interface completes.
  public let segmentBytes: Int
  /// The range of a pinned source that follows `wire` as the payload.
  public let reference: TcpReference?
  /// The checksum field holds the folded sum of the pseudo header and the
  /// TCP header, not complemented: the publisher adds the sum of the
  /// referenced payload and complements. False when the checksum is
  /// complete or is the interface's to complete.
  public let referenceChecksumPartial: Bool

  public init(
    _ wire: PacketBytes, segmentBytes: Int = 0, reference: TcpReference? = nil,
    referenceChecksumPartial: Bool = false
  ) {
    self.wire = wire
    self.segmentBytes = segmentBytes
    self.reference = reference
    self.referenceChecksumPartial = referenceChecksumPartial
  }
}

/// The payload of one segment where it already lies: the bytes of a write,
/// or a run of a ring, which is in two pieces when the ring's end falls
/// inside it. A view like `PacketBytes`: whoever made it keeps the bytes
/// alive and unchanged while it is in use.
struct TcpPayload {
  let first: PacketBytes
  let second: PacketBytes

  init(_ first: PacketBytes, _ second: PacketBytes) {
    self.first = first
    self.second = second
  }
  init(_ bytes: PacketBytes) {
    self.init(bytes, PacketBytes(UnsafeRawBufferPointer(start: nil, count: 0)))
  }
  /// No payload.
  init() { self.init(PacketBytes(UnsafeRawBufferPointer(start: nil, count: 0))) }

  var count: Int { first.count + second.count }
  var isEmpty: Bool { first.isEmpty && second.isEmpty }

  /// The `length` bytes starting at `start`; nil when they do not lie
  /// inside the payload.
  func slice(_ start: Int, _ length: Int) -> TcpPayload? {
    guard start >= 0, length >= 0, start <= count, length <= count - start else { return nil }
    let inFirst = max(0, min(length, first.count - start))
    let from = max(0, start - first.count)
    guard let a = first.slice(min(start, first.count), inFirst),
      let b = second.slice(from, length - inFirst)
    else { return nil }
    return TcpPayload(a, b)
  }
}

/// The window scale (RFC 7323 section 2) a receive buffer of `bytes` needs
/// for its whole size to be offered.
func tcpWindowShift(_ bytes: Int) -> UInt8 {
  var shift: UInt8 = 0
  while (65535 << shift) < bytes { shift += 1 }
  return shift
}

/// Byte length of the padded timestamps option (RFC 7323 appendix A).
let tcpTimestampOptionLength = 12

/// Write the timestamps option, preceded by two no-operation octets so the
/// values lie on word boundaries. False, writing nothing, when it does not
/// fit.
func writeTcpTimestamp(_ stamp: UInt32, echo: UInt32, to writer: inout PacketWriter) -> Bool {
  guard writer.remaining >= tcpTimestampOptionLength else { return false }
  _ = writer.append(long: 0x0101_080a)
  _ = writer.append(long: stamp)
  return writer.append(long: echo)
}

/// Write the options every SYN and SYN/ACK of `path` starts with: the
/// maximum segment size, SACK-permitted when `sack`, the window scale when
/// `shift` is given and timestamps when `timestamp` is. False, writing
/// nothing, when they do not fit (at most 21 bytes).
func writeTcpSynOptions(
  _ path: TcpPath, sack: Bool, shift: UInt8?, timestamp: UInt32?, echo: UInt32,
  to writer: inout PacketWriter
) -> Bool {
  let length =
    4 + (sack ? 2 : 0) + (shift == nil ? 0 : 3) + (timestamp == nil ? 0 : tcpTimestampOptionLength)
  guard writer.remaining >= length else { return false }
  _ = writer.append(word: 0x0204)
  _ = writer.append(word: UInt16(truncatingIfNeeded: path.mss))
  if sack { _ = writer.append(word: 0x0402) }
  if let shift {
    _ = writer.append(word: 0x0303)
    _ = writer.append(shift)
  }
  if let timestamp { _ = writeTcpTimestamp(timestamp, echo: echo, to: &writer) }
  return true
}
