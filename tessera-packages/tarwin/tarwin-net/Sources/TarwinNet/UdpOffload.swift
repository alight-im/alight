import TarwinNetIPv6
/// UDP segmentation and receive offload mechanics (Tarwin §21.1, §21.4).
///
/// One expansion serves both directions. Egress: a driver without
/// segmentation offload receives per-segment wire packets instead of one
/// large frame. Ingress: a coalesced frame from a driver with receive
/// offload carries a single header over merged payload, and splitting it
/// back into endpoint-visible datagrams is the same expansion — each slice
/// is re-headed with its own correct length and checksum.
///
/// Segment layout follows the hardware contract: interior segments are
/// exactly segmentSize bytes of payload; only the final segment may be
/// short. A short interior segment is never valid in a train.

/// How many wire packets a payload of `payloadBytes` becomes at
/// `segmentSize` on `path`; nil when it cannot be segmented: an empty or
/// oversize payload, or a segment that does not fit the path's MTU.
public func udpSegmentCount(_ path: IpPath, payloadBytes: Int, segmentSize: Int) -> Int? {
  let overhead = ipHeaderLength(path.source.family) + 8
  guard path.usable, segmentSize > 0, segmentSize <= Int(path.mtu),
    segmentSize + overhead <= Int(path.mtu), payloadBytes > 0, payloadBytes <= 65527
  else { return nil }
  return (payloadBytes + segmentSize - 1) / segmentSize
}

/// Write segment `index` of `payload` cut at `segmentSize` as one whole
/// UDP packet with its own length and checksum. `.invalid` when `index`
/// is not one of `udpSegmentCount`'s segments.
public func writeUdpSegment(
  _ path: IpPath, sourcePort: UInt16, destinationPort: UInt16, payload: PacketBytes,
  segmentSize: Int, index: Int, to writer: inout PacketWriter
) -> PacketWrite {
  guard let count = udpSegmentCount(path, payloadBytes: payload.count, segmentSize: segmentSize),
    index >= 0, index < count
  else { return .invalid }
  let start = index * segmentSize
  guard let slice = payload.slice(start, min(segmentSize, payload.count - start)) else {
    return .invalid
  }
  return writeUdpPacket(
    path, sourcePort: sourcePort, destinationPort: destinationPort, payload: slice, to: &writer)
}

/// One receive train per flow. Interior datagrams must fill their segment;
/// a short datagram terminates the train — anything after it starts a new
/// one. The caller owns aging: flush on deadline, flow eviction or policy.
/// The merged payload accumulates in the writer the caller passes to every
/// push, which holds nothing else; the train keeps only the counts.
public struct UdpGroTrain: Equatable {
  public private(set) var segmentSize: Int = 0
  public private(set) var payloadBytes: Int = 0
  public private(set) var datagrams: Int = 0
  /// True once a short datagram closed the train; no further pushes accept.
  public private(set) var terminated = false

  public init() {}

  /// Absorb the next datagram: a full interior segment, or a short
  /// terminator. False, changing nothing, when the train cannot take it or
  /// the writer has no room for it.
  public mutating func push(segmentSize: Int, bytes: PacketBytes, to payload: inout PacketWriter)
    -> Bool
  {
    guard !terminated, segmentSize > 0, !bytes.isEmpty, bytes.count <= segmentSize,
      payload.count == payloadBytes, datagrams == 0 || segmentSize == self.segmentSize,
      payload.append(bytes)
    else { return false }
    self.segmentSize = segmentSize
    payloadBytes += bytes.count
    datagrams += 1
    if bytes.count < segmentSize { terminated = true }
    return true
  }

  /// Interior fullness invariant: everything before the final datagram is
  /// exactly segmentSize. Holds by construction; exposed for the egress
  /// validation of caller-assembled trains.
  public var consistent: Bool {
    guard datagrams > 0 else { return true }
    let interior = payloadBytes - lastDatagramBytes
    return interior % segmentSize == 0
  }
  public var lastDatagramBytes: Int {
    guard datagrams > 0, segmentSize > 0 else { return 0 }
    let rest = payloadBytes % segmentSize
    return rest == 0 ? segmentSize : rest
  }

  /// End the train: what it merged, as counts over the caller's writer.
  /// The train is empty afterwards and wants a fresh writer.
  public mutating func flush() -> (payloadBytes: Int, datagrams: Int, segmentSize: Int) {
    let out = (payloadBytes, datagrams, segmentSize)
    self = UdpGroTrain()
    return out
  }
}
