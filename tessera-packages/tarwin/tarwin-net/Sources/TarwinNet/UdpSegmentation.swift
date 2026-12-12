import TarwinNetIPv6

/// How writing one UDP segmentation train through fixed scratch ended
/// (decision NET-181).
public enum UdpSegmentationWrite: Equatable {
  /// Path, payload or segment-size facts cannot describe wire traffic.
  case invalid
  /// The caller-supplied scratch cannot hold one wire segment. Nothing is
  /// published in that case.
  case noRoom
  /// Every segment was written and offered exactly once. `finalBytes` is
  /// the byte count of the last segment left in the scratch.
  case written(segments: Int, finalBytes: Int)
}

/// Fixed-memory UDP segmentation expansion (decision NET-181). The one
/// segment currently being published is the only packet copy the mechanism
/// needs — the payload is read in place and every segment is re-headed
/// directly into the scratch — so software-segmentation memory is a
/// composition fact rather than a vector growing with segment count.
/// Scratch views are synchronous: a publisher must finish consuming or
/// copying the bytes before returning and must never retain the view.
///
/// The expansion serves both directions of the offload contract (Tarwin
/// §21.1): egress fallback for an interface without segmentation offload,
/// and re-heading the slices of a coalesced receive train. Segment layout
/// is the hardware contract — interior segments exactly `segmentSize`,
/// only the final segment short.
public struct UdpSegmentation {
  /// Largest wire packet one segment can be within the non-jumbogram UDP
  /// profile: forty bytes of IPv6 fixed header, eight of UDP header and
  /// the largest payload a segment can carry. Composition may size scratch
  /// smaller; the writer honestly refuses what its scratch cannot encode.
  public static var packetByteLimit: Int { 40 + 8 + 65_527 }

  /// Cut `payload` at `segmentSize` on `path` and offer every re-headed
  /// wire packet to `publish` in wire order. Publication is deliberately
  /// synchronous and non-atomic at the UDP layer: publication refusal is
  /// ordinary datagram loss, but it never makes the encoder reuse or
  /// overwrite bytes while the publisher is still running. The final
  /// segment remains in `storage` when the result is `.written`.
  ///
  /// The worst segment extent is settled before anything is offered: a
  /// train is either encodable as a whole or no segment of it is
  /// published. Scratch exhaustion is an encoder refusal, never a partial
  /// train.
  public static func write(
    path: IpPath, sourcePort: UInt16, destinationPort: UInt16, payload: PacketBytes,
    segmentSize: Int, storage: UnsafeMutableRawBufferPointer, publish: (PacketBytes) -> Void
  ) -> UdpSegmentationWrite {
    guard let count = udpSegmentCount(path, payloadBytes: payload.count, segmentSize: segmentSize)
    else { return .invalid }
    // Interior segments carry exactly segmentSize of payload and the final
    // segment no more, so the worst wire extent is header plus the largest
    // slice this payload can produce. A train whose whole payload is shorter
    // than one interior segment has only that short final slice, and memory
    // for a never-generated full interior segment is not part of its exact bound.
    let overhead = ipHeaderLength(path.source.family) + 8
    guard storage.count >= overhead + min(segmentSize, payload.count) else { return .noRoom }
    var finalBytes = 0
    var index = 0
    while index < count {
      var writer = PacketWriter(storage)
      switch writeUdpSegment(
        path, sourcePort: sourcePort, destinationPort: destinationPort,
        payload: payload, segmentSize: segmentSize, index: index, to: &writer)
      {
      case .written:
        break
      case .noRoom:
        return .noRoom
      case .invalid, .tooLarge:
        return .invalid
      }
      finalBytes = writer.count
      publish(writer.written)
      index += 1
    }
    return .written(segments: count, finalBytes: finalBytes)
  }
}
