/// RSS-aware input staging (Tarwin §21.4): hardware rings report the queue
/// a frame arrived on, while composition reclassifies TCP/UDP frames by the
/// interface's Toeplitz key before feeding the serialized input chain. The
/// logical lane — not the arrival metadata alone — preserves flow affinity:
/// a missteered packet still joins the same lane as the rest of its flow.
///
/// Lanes drain round-robin. Frames whose transport tuple cannot be proven
/// (non-TCP/UDP traffic, fragments, malformed or checksum-invalid packets)
/// stay on their arrival lane; the input chain remains responsible for
/// reassembly and validation. Power-of-two queue counts use the hash's low
/// bits directly. Other counts require the driver-programmed indirection
/// table those low bits index, exactly as receive-side scaling hardware
/// maps hash slots onto physical queues.
public struct RssIngress: Equatable, Sendable {
  public struct Frame: Equatable, Sendable {
    public let bytes: [UInt8]
    /// Hardware queue that delivered the frame.
    public let arrivalQueue: Int
    /// Logical input lane selected for processing.
    public let steeringQueue: Int
    /// Driver receive-offload report, carried verbatim from the ring
    /// completion. Zero is an ordinary frame.
    public let offloads: UInt32
    public let segmentSize: UInt32
    /// Tunnel endpoint whose decapsulated write supplied the frame, nil for
    /// driver/loopback input. The worker uses this only to release the
    /// endpoint's bounded input-memory reservation when the frame leaves
    /// staging; steering and wire validation remain identical.
    public let tunnel: UInt64?
  }

  public let key: RssKey?
  public let queueCount: Int
  /// Hash-slot indirection entries. Nil means the queue count itself is a
  /// power of two and the masked hash is already the queue number.
  public let indirection: [Int]?
  private var lanes: [[Frame]]
  private var nextLane = 0

  public init?(key: RssKey? = nil, queueCount: Int, indirection: [Int]? = nil) {
    guard queueCount > 0 else { return nil }
    if let indirection {
      guard !indirection.isEmpty,
        indirection.count & (indirection.count - 1) == 0,
        indirection.allSatisfy({ $0 >= 0 && $0 < queueCount })
      else { return nil }
    } else {
      guard queueCount & (queueCount - 1) == 0 else { return nil }
    }
    if queueCount > 1, key == nil { return nil }
    self.key = key
    self.queueCount = queueCount
    self.indirection = indirection
    lanes = Array(repeating: [], count: queueCount)
  }

  /// The lane a packet must join. TCP/UDP tuples consume the RSS hash;
  /// everything else remains on the hardware arrival lane because there is
  /// no transport tuple the Toeplitz input defined for this mechanism can
  /// classify. Nil when the reported hardware queue is outside the interface.
  public func steeringQueue(for packet: [UInt8], arrivalQueue: Int) -> Int? {
    guard arrivalQueue >= 0, arrivalQueue < queueCount else { return nil }
    guard let key, let tuple = transportTuple(packet),
      let hash = key.hash(
        source: tuple.source, destination: tuple.destination,
        sourcePort: tuple.sourcePort, destinationPort: tuple.destinationPort)
    else { return arrivalQueue }
    if let indirection {
      return indirection[Int(hash & UInt32(indirection.count - 1))]
    }
    guard let queue = key.queue(
      of: queueCount, source: tuple.source, destination: tuple.destination,
      sourcePort: tuple.sourcePort, destinationPort: tuple.destinationPort)
    else { return arrivalQueue }
    return queue
  }

  /// Stage one frame. False means the driver reported a queue outside the
  /// registered interface shape; ownership of the frame remains with the
  /// caller rather than silently entering the wrong lane.
  @discardableResult
  public mutating func enqueue(
    _ bytes: [UInt8], arrivalQueue: Int, offloads: UInt32 = 0, segmentSize: UInt32 = 0,
    tunnel: UInt64? = nil
  ) -> Bool {
    guard let lane = steeringQueue(for: bytes, arrivalQueue: arrivalQueue) else { return false }
    lanes[lane].append(
      Frame(
        bytes: bytes, arrivalQueue: arrivalQueue, steeringQueue: lane,
        offloads: offloads, segmentSize: segmentSize, tunnel: tunnel))
    return true
  }

  public var pending: Int { lanes.reduce(0) { $0 + $1.count } }

  /// Take one frame in persistent round-robin lane order. Per-lane order
  /// is FIFO, so one flow keeps input order even when its frames arrive on
  /// different hardware queues; independent lanes make progress without a
  /// single-stream head-of-line block.
  public mutating func dequeue() -> Frame? {
    for offset in 0..<queueCount {
      let lane = (nextLane + offset) % queueCount
      guard !lanes[lane].isEmpty else { continue }
      nextLane = (lane + 1) % queueCount
      return lanes[lane].removeFirst()
    }
    return nil
  }

  private func transportTuple(
    _ packet: [UInt8]
  ) -> (source: [UInt8], destination: [UInt8], sourcePort: UInt16, destinationPort: UInt16)? {
    guard !packet.isEmpty else { return nil }
    let version = packet[0] >> 4
    if version == 4 {
      guard packet.count >= 20 else { return nil }
      switch packet[9] {
      case 6:
        guard let segment = tcpSegment(packet) else { return nil }
        return (segment.source, segment.destination, segment.sourcePort, segment.destinationPort)
      case 17:
        guard case .accepted = decodeUdp(packet) else { return nil }
        return udpAddresses(packet)
      default:
        return nil
      }
    }
    guard version == 6, packet.count >= 40 else { return nil }
    if packet[6] == 6, let segment = tcpSegment(packet) {
      return (segment.source, segment.destination, segment.sourcePort, segment.destinationPort)
    }
    guard case .accepted = decodeUdp(packet) else { return nil }
    return udpAddresses(packet)
  }

  private func udpAddresses(
    _ packet: [UInt8]
  ) -> (source: [UInt8], destination: [UInt8], sourcePort: UInt16, destinationPort: UInt16)? {
    guard !packet.isEmpty else { return nil }
    let width = packet[0] >> 4 == 4 ? 4 : 16
    let start = width == 4 ? 12 : 8
    guard packet.count >= start + width * 2 + 4 else { return nil }
    let transport = width == 4 ? Int(packet[0] & 15) * 4 : udpTransportStart(packet)
    guard let transport, packet.count >= transport + 4 else { return nil }
    return (
      Array(packet[start..<start + width]),
      Array(packet[start + width..<start + width * 2]),
      UInt16(word(packet, transport)), UInt16(word(packet, transport + 2))
    )
  }

  /// Locate UDP after the IPv6 extension-header forms decodeUdp accepts.
  /// v4 UDP with options is unsupported by the decoder and never reaches here.
  private func udpTransportStart(_ packet: [UInt8]) -> Int? {
    guard packet[0] >> 4 == 6 else { return Int(packet[0] & 15) * 4 }
    var start = 40
    var next = packet[6]
    while next == 0 || next == 60 {
      guard packet.count >= start + 2 else { return nil }
      let after = start + (Int(packet[start + 1]) + 1) * 8
      next = packet[start]
      start = after
    }
    return next == 17 ? start : nil
  }
}
