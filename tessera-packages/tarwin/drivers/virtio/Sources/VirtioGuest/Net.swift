// Modern single-buffer virtio-net. Receive checksum validation and transmit
// checksum completion are negotiated; merge, segmentation offload,
// HASH_REPORT and GUEST_HDRLEN remain absent. The virtio 1.x base header is
// twelve bytes.
public let virtioNetChecksumFeature: UInt64 = 1
public let virtioNetGuestChecksumFeature: UInt64 = 1 << 1

public struct NetConfiguration: Equatable {
  public static let deviceBits: UInt32 = (1 << 16) | (1 << 5) | (1 << 3) | (1 << 1) | 1  // STATUS, MAC, MTU, GUEST_CSUM, CSUM
  public let mac: [UInt8], linkUp: Bool?, mtu: UInt16?

  /// Re-snapshot on configuration change. An unnegotiated field is unknown,
  /// not evidence of carrier or authorization to send jumbo frames.
  public static func snapshot(
    features: UInt64, configBytes: UInt64, generation: () -> UInt32, read: (Int) -> UInt8
  ) -> Self? {
    let status = features & (1 << 16) != 0
    let hasMTU = features & 8 != 0
    guard features & 32 != 0, configBytes >= (hasMTU ? 12 : status ? 8 : 6) else { return nil }
    for _ in 0..<8 {
      let before = generation()
      let mac = (0..<6).map(read)
      let link: Bool? = status ? read(6) & 1 != 0 : nil
      let mtu: UInt16? = hasMTU ? UInt16(read(10)) | UInt16(read(11)) << 8 : nil
      guard before == generation() else { continue }
      guard mac[0] & 1 == 0, mac.contains(where: { $0 != 0 }), mtu.map({ $0 >= 68 }) != false
      else { return nil }
      return Self(mac: mac, linkUp: link, mtu: mtu)
    }
    return nil
  }
}

public struct NetPacket: Equatable {
  public let header: UInt64
  public let frame: UInt64
  public let bytes: UInt32
  /// Transport checksum placement in the frame for VIRTIO_NET_F_CSUM. Both
  /// fields are present together on transmit and both absent otherwise.
  public let checksumStart: UInt16?
  public let checksumOffset: UInt16?
  /// Exact transmit payload spans when the network ring supplied a
  /// scatter/gather vector list. Nil is the contiguous representation in
  /// `frame`; a non-nil value is authoritative and `frame` must be zero.
  /// Receive postings never use scatter/gather: the device needs one writable
  /// contiguous maximum-frame posting in this single-buffer negotiation.
  public let payloadSegments: [Segment]?

  public init(
    header: UInt64, frame: UInt64, bytes: UInt32, checksumStart: UInt16? = nil,
    checksumOffset: UInt16? = nil, payloadSegments: [Segment]? = nil
  ) {
    self.header = header
    self.frame = frame
    self.bytes = bytes
    self.checksumStart = checksumStart
    self.checksumOffset = checksumOffset
    self.payloadSegments = payloadSegments
  }
}

/// Locate the transport checksum in a simple Ethernet/IPv4/IPv6 frame. The
/// current Tarwin egress composition emits no VLAN tags or IPv6 extension
/// headers; those shapes return nil rather than guessing a virtio csum_start.
public func netTransportChecksumOffsets(_ frame: [UInt8]) -> (start: UInt16, offset: UInt16)? {
  guard frame.count >= 14 else { return nil }
  let type = UInt16(frame[12]) << 8 | UInt16(frame[13])
  let start: Int
  let proto: UInt8
  if type == 0x0800 {
    guard frame.count >= 34, frame[14] >> 4 == 4 else { return nil }
    let ihl = Int(frame[14] & 15) * 4
    guard ihl >= 20, 14 + ihl <= frame.count else { return nil }
    let fragment = UInt16(frame[20]) << 8 | UInt16(frame[21])
    guard fragment & 0x3fff == 0 else { return nil }
    start = 14 + ihl
    proto = frame[23]
  } else if type == 0x86dd {
    guard frame.count >= 54, frame[14] >> 4 == 6 else { return nil }
    start = 54
    proto = frame[20]
  } else {
    return nil
  }
  let offset: Int
  if proto == 6 { offset = 16 } else if proto == 17 { offset = 6 } else { return nil }
  guard start + offset + 1 < frame.count, start <= 65535, offset <= 65535 else { return nil }
  return (UInt16(start), UInt16(offset))
}

public func submitFrame(
  _ queue: inout SplitQueue, _ cookie: UInt64, _ packet: NetPacket, _ receive: Bool,
  _ maximumFrame: UInt32, _ writeHeader: (UInt64, [UInt8]) -> Void,
  _ descriptor: (Int, UInt64, UInt32, UInt16, UInt16) -> Void,
  _ putAvailable: (Int, UInt16) -> Void, _ releaseAvailable: (UInt16) -> Void
) -> Bool {
  if packet.bytes < 14 || packet.bytes > maximumFrame || (receive && packet.bytes < maximumFrame)
    || maximumFrame > 65553 || !validArea(packet.header, 12, 1)
  {
    return false
  }

  let payload: [Segment]
  if let scatter = packet.payloadSegments {
    // Scatter/gather is a transmit encoding. Receive postings in this
    // single-buffer negotiation must remain one contiguous device-writable
    // span; accepting a scatter shape there would let the device write a
    // layout the network ring never authorized.
    guard !receive, packet.frame == 0, !scatter.isEmpty else { return false }
    var total: UInt64 = 0
    for segment in scatter {
      let length = UInt64(segment.length)
      guard !segment.deviceWrites, validArea(segment.iova, length, 1),
        distinctAreas(packet.header, 12, segment.iova, length)
      else { return false }
      total += length
      guard total <= UInt64(packet.bytes) else { return false }
    }
    guard total == UInt64(packet.bytes) else { return false }
    payload = scatter
  } else {
    guard validArea(packet.frame, UInt64(packet.bytes), 1),
      distinctAreas(packet.header, 12, packet.frame, UInt64(packet.bytes))
    else { return false }
    payload = [Segment(iova: packet.frame, length: packet.bytes, deviceWrites: receive)]
  }

  guard (packet.checksumStart == nil) == (packet.checksumOffset == nil),
    receive || packet.checksumStart == nil
      || UInt32(packet.checksumStart!) + UInt32(packet.checksumOffset!) + 1 < packet.bytes
  else { return false }
  var parts = [Segment(iova: packet.header, length: 12, deviceWrites: receive)]
  parts.append(contentsOf: payload)
  var bytes = [UInt8](repeating: 0, count: 12)
  if !receive, let start = packet.checksumStart, let offset = packet.checksumOffset {
    bytes[0] = 1  // VIRTIO_NET_HDR_F_NEEDS_CSUM
    bytes[8] = UInt8(truncatingIfNeeded: start)
    bytes[9] = UInt8(start >> 8)
    bytes[10] = UInt8(truncatingIfNeeded: offset)
    bytes[11] = UInt8(offset >> 8)
  }
  writeHeader(packet.header, bytes)
  return queue.submit(cookie, parts, descriptor, putAvailable, releaseAvailable)
}

public enum FrameResult: Equatable {
  case invalid
  case sent
  case received(UInt32, offloads: UInt32, segmentSize: UInt32)
}
/// Validate a virtio-net used completion and translate its receive report
/// into Tarwin ring offload bits. `checksumOffload` is true only when
/// VIRTIO_NET_F_GUEST_CSUM was negotiated. Virtio requires drivers to ignore
/// unrecognized or unnegotiated flag bits; NEEDS_CSUM and DATA_VALID both mean
/// that the device validated a checksum. Segmentation remains invalid here
/// because no receive-segmentation feature is negotiated.
public func frameResult(
  _ receive: Bool, _ capacity: UInt32, _ written: UInt32, _ flags: UInt8, _ gso: UInt8,
  checksumOffload: Bool = false
) -> FrameResult {
  if !receive { return written == 0 ? FrameResult.sent : FrameResult.invalid }
  if written < 26 || written - 12 > capacity || gso != 0 { return .invalid }
  var offloads: UInt32 = 0
  if checksumOffload {
    if flags & 3 != 0 { offloads = 1 }
  } else if flags & 3 != 0 {
    return .invalid
  }
  return .received(written - 12, offloads: offloads, segmentSize: 0)
}
