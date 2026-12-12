import TarwinNetIPv6
/// Where the payload of a TCP segmentation superframe starts and how much
/// of it there is, counting `referencedBytes` of payload held outside the
/// frame. Nil when the frame is not a superframe: not IP, too short for its
/// headers, or with payload that fits one segment.
private func tcpSuperframe(_ packet: PacketBytes, segmentSize: Int, referencedBytes: Int)
  -> (ipHeader: Int, payloadStart: Int, payloadBytes: Int)?
{
  guard segmentSize > 0, referencedBytes >= 0, packet.count >= 40 else { return nil }
  let ipHeader: Int
  switch packet[0] >> 4 {
  case 4:
    ipHeader = Int(packet[0] & 0x0f) * 4
    guard ipHeader >= 20 else { return nil }
  case 6:
    // TcpConnection's data path does not emit extension headers.
    ipHeader = 40
  default:
    return nil
  }
  guard packet.count >= ipHeader + 20 else { return nil }
  let tcpHeader = Int(packet[ipHeader + 12] >> 4) * 4
  let payloadStart = ipHeader + tcpHeader
  guard tcpHeader >= 20, packet.count >= payloadStart,
    packet.count + referencedBytes > payloadStart
  else { return nil }
  let payloadBytes = packet.count + referencedBytes - payloadStart
  guard payloadBytes > segmentSize else { return nil }
  return (ipHeader, payloadStart, payloadBytes)
}

/// Total bytes the wire will carry for one TSO superframe: payload plus one
/// IP/TCP header per emitted segment. The stored frame contains only the
/// first header, while pacing and fair-queue accounting must charge what
/// actually leaves the interface.
func tcpSegmentationWireBytes(
  _ packet: PacketBytes, segmentSize: Int, referencedBytes: Int = 0
) -> Int? {
  guard
    let frame = tcpSuperframe(packet, segmentSize: segmentSize, referencedBytes: referencedBytes)
  else { return nil }
  let segments = (frame.payloadBytes + segmentSize - 1) / segmentSize
  return frame.payloadBytes + segments * frame.payloadStart
}

/// Software expansion of one kernel TCP TSO superframe. Hardware egress
/// normally never uses this: the device performs the same transformation.
/// VPN tunnel capture is the exception — a tunnel endpoint consumes real IP
/// packets, so the pre-offload representation must be expanded before user
/// space can encapsulate it.
///
/// The input is the kernel's single large IP packet. Every output is an
/// independent wire packet with corrected IP lengths, sequence number and a
/// completed TCP checksum. The transport's loss state is untouched either
/// way because it was installed MSS-granular before publication.
///
/// How many segments `packet` expands to; nil when it is not a TCP
/// superframe.
func tcpSoftwareSegmentCount(_ packet: PacketBytes, segmentSize: Int) -> Int? {
  guard let frame = tcpSuperframe(packet, segmentSize: segmentSize, referencedBytes: 0),
    packet[packet[0] >> 4 == 6 ? 6 : 9] == 6
  else { return nil }
  return (frame.payloadBytes + segmentSize - 1) / segmentSize
}

/// Largest output packet one expansion of `packet` can write: one header
/// plus a full segment's payload. Nil when `packet` is not a TCP
/// superframe. Final segments may be smaller; this bound is what fixed
/// scratch memory must admit before an atomic expansion starts.
func tcpSoftwareSegmentationScratchBytes(_ packet: PacketBytes, segmentSize: Int) -> Int? {
  guard tcpSoftwareSegmentCount(packet, segmentSize: segmentSize) != nil,
    let frame = tcpSuperframe(packet, segmentSize: segmentSize, referencedBytes: 0)
  else { return nil }
  let largest = frame.payloadStart + segmentSize
  // A superframe by definition has more than one full segment's payload, so
  // this is exactly the first emitted packet's length. If that length does
  // not fit the non-jumbogram IP wire format the expansion itself is invalid.
  guard largest <= 0xffff else { return nil }
  return largest
}

/// Write segment `index` of the expansion of `packet`: its headers over
/// the segment's share of the payload, at most `payloadStart + segmentSize`
/// bytes. False, writing nothing, when `packet` is not a TCP superframe,
/// it has no such segment, or the segment does not fit.
func writeTcpSoftwareSegment(
  _ packet: PacketBytes, segmentSize: Int, index: Int, to writer: inout PacketWriter
) -> Bool {
  guard let segments = tcpSoftwareSegmentCount(packet, segmentSize: segmentSize),
    index >= 0, index < segments,
    let frame = tcpSuperframe(packet, segmentSize: segmentSize, referencedBytes: 0)
  else { return false }
  let v4 = packet[0] >> 4 == 4
  let offset = index * segmentSize
  let count = min(segmentSize, frame.payloadBytes - offset)
  guard let headers = packet.slice(0, frame.payloadStart),
    let payload = packet.slice(frame.payloadStart + offset, count),
    let source = NetAddress(packet, at: v4 ? 12 : 8, family: v4 ? .v4 : .v6),
    let destination = NetAddress(packet, at: v4 ? 16 : 24, family: v4 ? .v4 : .v6),
    frame.payloadStart + count <= 0xffff, writer.remaining >= frame.payloadStart + count
  else { return false }
  let base = writer.count
  let tcp = base + frame.ipHeader
  let tcpBytes = frame.payloadStart - frame.ipHeader + count
  // Room was proved above, so no append below fails.
  _ = writer.append(headers)
  _ = writer.append(payload)
  let sequence = long(packet, frame.ipHeader + 4) &+ UInt32(offset)
  writer.set(word: tcp + 4, UInt16(sequence >> 16))
  writer.set(word: tcp + 6, UInt16(truncatingIfNeeded: sequence))
  if v4 {
    writer.set(word: base + 2, UInt16(frame.ipHeader + tcpBytes))
    writer.set(word: base + 10, 0)
    let sum = sumBytes(writer.written, base, frame.ipHeader, 0)
    writer.set(word: base + 10, UInt16(truncatingIfNeeded: 0xffff ^ sum))
  } else {
    writer.set(word: base + 4, UInt16(tcpBytes))
  }
  writer.set(word: tcp + 16, 0)
  let pseudo = pseudoHeaderSum(
    source: source, destination: destination, transportProtocol: 6, length: tcpBytes)
  let sum = sumBytes(writer.written, tcp, tcpBytes, pseudo)
  writer.set(word: tcp + 16, UInt16(truncatingIfNeeded: 0xffff ^ sum))
  return true
}
