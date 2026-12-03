/// Total bytes the wire will carry for one TSO superframe: payload plus one
/// IP/TCP header per emitted segment. The stored frame contains only the
/// first header, while pacing and fair-queue accounting must charge what
/// actually leaves the interface.
func tcpSegmentationWireBytes(
  _ packet: [UInt8], segmentSize: Int, referencedBytes: Int = 0
) -> Int? {
  guard segmentSize > 0, packet.count >= 40 else { return nil }
  let ipHeader: Int
  switch packet[0] >> 4 {
  case 4:
    ipHeader = Int(packet[0] & 0x0f) * 4
    guard ipHeader >= 20, packet.count >= ipHeader + 20 else { return nil }
  case 6:
    ipHeader = 40
  default:
    return nil
  }
  let tcpHeader = Int(packet[ipHeader + 12] >> 4) * 4
  let payloadStart = ipHeader + tcpHeader
  guard tcpHeader >= 20, packet.count + referencedBytes > payloadStart else { return nil }
  let payloadBytes = packet.count + referencedBytes - payloadStart
  guard payloadBytes > segmentSize else { return nil }
  let segments = (payloadBytes + segmentSize - 1) / segmentSize
  return payloadBytes + segments * payloadStart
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
func tcpSoftwareSegments(_ packet: [UInt8], segmentSize: Int) -> [[UInt8]]? {
  guard segmentSize > 0, packet.count >= 40 else { return nil }
  let ipHeader: Int
  let addressOffset: Int
  let addressBytes: Int
  switch packet[0] >> 4 {
  case 4:
    ipHeader = Int(packet[0] & 0x0f) * 4
    addressOffset = 12
    addressBytes = 4
    guard ipHeader >= 20, packet.count >= ipHeader + 20, packet[9] == 6 else { return nil }
  case 6:
    // TcpConnection's data path does not emit extension headers.
    ipHeader = 40
    addressOffset = 8
    addressBytes = 16
    guard packet[6] == 6 else { return nil }
  default:
    return nil
  }
  let tcpHeader = Int(packet[ipHeader + 12] >> 4) * 4
  let payloadStart = ipHeader + tcpHeader
  guard tcpHeader >= 20, packet.count > payloadStart else { return nil }
  let payloadBytes = packet.count - payloadStart
  guard payloadBytes > segmentSize else { return nil }
  let sequence = (UInt32(packet[ipHeader + 4]) << 24) | (UInt32(packet[ipHeader + 5]) << 16)
    | (UInt32(packet[ipHeader + 6]) << 8) | UInt32(packet[ipHeader + 7])
  var out: [[UInt8]] = []
  out.reserveCapacity((payloadBytes + segmentSize - 1) / segmentSize)
  var offset = 0
  while offset < payloadBytes {
    let count = min(segmentSize, payloadBytes - offset)
    var segment = Array(packet[..<payloadStart])
    segment.append(contentsOf: packet[payloadStart + offset..<payloadStart + offset + count])
    let tcpBytes = tcpHeader + count
    let current = sequence &+ UInt32(offset)
    segment[ipHeader + 4] = UInt8(current >> 24)
    segment[ipHeader + 5] = UInt8((current >> 16) & 0xff)
    segment[ipHeader + 6] = UInt8((current >> 8) & 0xff)
    segment[ipHeader + 7] = UInt8(current & 0xff)
    if ipHeader < 40 {
      putWord(&segment, 2, UInt32(ipHeader + tcpBytes))
      segment[10] = 0
      segment[11] = 0
      putWord(&segment, 10, 0xffff ^ sumBytes(segment, 0, ipHeader, 0))
    } else {
      putWord(&segment, 4, UInt32(tcpBytes))
    }
    segment[ipHeader + 16] = 0
    segment[ipHeader + 17] = 0
    let pseudo = sumBytes(segment, addressOffset, addressBytes * 2, 0) + UInt32(tcpBytes) + 6
    let sum = sumBytes(segment, ipHeader, tcpBytes, pseudo)
    putWord(&segment, ipHeader + 16, 0xffff ^ sum)
    out.append(segment)
    offset += count
  }
  return out
}
