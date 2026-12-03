/// TCP receive coalescing (Tarwin §21.4, decision NET-035).
///
/// A driver with receive coalescing hands the stack one frame for a run of
/// in-order segments of one stream: the first segment's IP and TCP headers
/// over the merged payload, reported with the TCP-segmentation and
/// receive-coalescing bits and the payload size of every merged segment but
/// the last. It is the receive mirror of a segmentation transmit frame, and
/// it reaches the connection as one segment — one demux, one option parse,
/// one receive-queue insertion and one acknowledgment decision for the whole
/// run, which is the work the offload exists to save.
///
/// A driver merges only segments whose headers differ in nothing but their
/// sequence position (same flags, same options apart from the timestamp
/// value, same IP ECN field), so the first header speaks for the run: a
/// segment carrying its own multipath mapping, a congestion mark the others
/// lack or any connection control is delivered on its own, uncoalesced.
///
/// The merged per-segment checksums no longer exist, so a train is only
/// meaningful with the driver's checksum report; the worker refuses one
/// without it.

/// The single IP packet a coalesced TCP train stands for, with the IP length
/// fields restated over the whole frame, or nil when the frame is not a
/// train the contract allows: not TCP, fragmented, carrying SYN, FIN or RST
/// (a driver never merges those), without payload, or longer than an IP
/// packet can state.
func tcpTrainPacket(_ frame: [UInt8], segmentSize: Int) -> [UInt8]? {
  guard segmentSize > 0, let first = frame.first, frame.count <= 0xffff else { return nil }
  var packet = frame
  let transport: Int
  switch first >> 4 {
  case 4:
    let header = Int(first & 15) * 4
    guard header >= 20, frame.count >= header + 20, frame[9] == 6,
      // The header the driver kept is one real segment's header: verify it
      // as received before restating its length.
      sumBytes(frame, 0, header, 0) == 0xffff,
      word(frame, 6) & 0x3fff == 0
    else { return nil }
    packet[2] = UInt8(frame.count >> 8)
    packet[3] = UInt8(frame.count & 0xff)
    packet[10] = 0
    packet[11] = 0
    let sum = ~sumBytes(packet, 0, header, 0) & 0xffff
    packet[10] = UInt8(sum >> 8)
    packet[11] = UInt8(sum & 0xff)
    transport = header
  case 6:
    guard frame.count >= 60 else { return nil }
    let payload = frame.count - 40
    packet[4] = UInt8(payload >> 8)
    packet[5] = UInt8(payload & 0xff)
    guard case .transport(let proto, let offset, _) = parseIpv6Chain(packet), proto == 6
    else { return nil }
    transport = offset
  default:
    return nil
  }
  guard packet.count >= transport + 20 else { return nil }
  let tcpHeader = Int(packet[transport + 12] >> 4) * 4
  guard tcpHeader >= 20, packet.count > transport + tcpHeader,
    packet[transport + 13] & 0x07 == 0
  else { return nil }
  return packet
}

/// How many wire segments a coalesced payload stands for.
func tcpTrainSegments(payloadBytes: Int, segmentSize: Int) -> Int {
  guard segmentSize > 0, payloadBytes > 0 else { return 1 }
  return (payloadBytes + segmentSize - 1) / segmentSize
}
