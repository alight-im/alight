import TarwinNetIPv6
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

/// Restate, in place, the IP length fields of a coalesced TCP train over
/// the whole frame, making it the single IP packet the train stands for.
/// False, leaving the frame as it was, when the frame is not a train the
/// contract allows: not TCP, fragmented, carrying SYN, FIN or RST (a driver
/// never merges those), without payload, or longer than an IP packet can
/// state.
func restateTcpTrain(_ frame: UnsafeMutableRawBufferPointer, segmentSize: Int) -> Bool {
  let bytes = PacketBytes(UnsafeRawBufferPointer(frame))
  guard segmentSize > 0, bytes.count > 0, bytes.count <= 0xffff else { return false }
  // Invariant for every store below: the offsets are below the header
  // length just proved to lie inside the frame (20 or 40 bytes at least).
  func store(_ offset: Int, word value: Int) {
    frame.storeBytes(of: UInt8(truncatingIfNeeded: value >> 8), toByteOffset: offset, as: UInt8.self)
    frame.storeBytes(of: UInt8(truncatingIfNeeded: value), toByteOffset: offset + 1, as: UInt8.self)
  }
  func trainHeader(at transport: Int) -> Bool {
    guard bytes.count >= transport + 20 else { return false }
    let tcpHeader = Int(bytes[transport + 12] >> 4) * 4
    return tcpHeader >= 20 && bytes.count > transport + tcpHeader
      && bytes[transport + 13] & 0x07 == 0
  }
  switch bytes[0] >> 4 {
  case 4:
    let header = Int(bytes[0] & 15) * 4
    guard header >= 20, bytes.count >= header + 20, bytes[9] == 6,
      // The header the driver kept is one real segment's header: verify it
      // as received before restating its length.
      sumBytes(bytes, 0, header, 0) == 0xffff,
      word(bytes, 6) & 0x3fff == 0, trainHeader(at: header)
    else { return false }
    store(2, word: bytes.count)
    store(10, word: 0)
    store(10, word: Int(~sumBytes(bytes, 0, header, 0) & 0xffff))
    return true
  case 6:
    guard bytes.count >= 60 else { return false }
    let stated = Int(word(bytes, 4))
    store(4, word: bytes.count - 40)
    if case .transport(let proto, let offset, _) = parseIpv6Chain(bytes), proto == 6,
      trainHeader(at: offset)
    {
      return true
    }
    store(4, word: stated)
    return false
  default:
    return false
  }
}

/// How many wire segments a coalesced payload stands for.
func tcpTrainSegments(payloadBytes: Int, segmentSize: Int) -> Int {
  guard segmentSize > 0, payloadBytes > 0 else { return 1 }
  return (payloadBytes + segmentSize - 1) / segmentSize
}
