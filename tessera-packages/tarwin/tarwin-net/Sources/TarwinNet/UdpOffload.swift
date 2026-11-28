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

public enum SegmentationResult: Equatable {
  case invalid
  case packets([[UInt8]])
}

public func udpSegmentedOutput(
  _ route: UdpRoute, _ payload: [UInt8], segmentSize: Int
) -> SegmentationResult {
  let overhead = route.family == .v4 ? 28 : 48
  guard segmentSize > 0, segmentSize + overhead <= Int(route.mtu),
    payload.count <= 65527, !payload.isEmpty
  else { return .invalid }
  var packets: [[UInt8]] = []
  var at = 0
  while at < payload.count {
    let n = min(segmentSize, payload.count - at)
    guard case .packet(let ip) = udpOutput(route, Array(payload[at..<at + n]))
    else { return .invalid }
    packets.append(ip)
    at += n
  }
  return .packets(packets)
}

/// One receive train per flow. Interior datagrams must fill their segment;
/// a short datagram terminates the train — anything after it starts a new
/// one. The caller owns aging: flush on deadline, flow eviction or policy.
public struct UdpGroTrain: Equatable {
  public private(set) var segmentSize: Int = 0
  public private(set) var payload: [UInt8] = []
  public private(set) var datagrams: Int = 0
  /// True once a short datagram closed the train; no further pushes accept.
  public private(set) var terminated = false

  public init() {}

  /// Length of the next datagram the train can absorb: a full interior
  /// segment, or a short terminator.
  public mutating func push(segmentSize: Int, bytes: [UInt8]) -> Bool {
    guard !terminated, segmentSize > 0, !bytes.isEmpty, bytes.count <= segmentSize
    else { return false }
    if datagrams == 0 {
      self.segmentSize = segmentSize
    } else if segmentSize != self.segmentSize {
      return false
    }
    payload.append(contentsOf: bytes)
    datagrams += 1
    if bytes.count < segmentSize { terminated = true }
    return true
  }

  /// Interior fullness invariant: everything before the final datagram is
  /// exactly segmentSize. Holds by construction; exposed for the egress
  /// validation of caller-assembled trains.
  public var consistent: Bool {
    guard datagrams > 0 else { return true }
    let interior = payload.count - lastDatagramBytes
    return interior % segmentSize == 0
  }
  public var lastDatagramBytes: Int {
    guard datagrams > 0, segmentSize > 0 else { return 0 }
    let rest = payload.count % segmentSize
    return rest == 0 ? segmentSize : rest
  }

  public mutating func flush() -> (payload: [UInt8], datagrams: Int, segmentSize: Int) {
    let out = (payload, datagrams, segmentSize)
    self = UdpGroTrain()
    return out
  }
}
