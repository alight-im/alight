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

/// Locate the transport checksum in an Ethernet/IPv4/IPv6 frame, including
/// 802.1Q provider tags and the length-determined IPv6 extension-header
/// chain. Fragmented, encrypted or otherwise indeterminate shapes return nil
/// rather than guessing a virtio csum_start. `byteAt` is the frame's logical
/// byte stream, so a caller with scatter/gather storage does not first copy
/// the packet into one contiguous array.
public func netTransportChecksumOffsets(
  byteCount: Int, byteAt: (Int) -> UInt8?
) -> (start: UInt16, offset: UInt16)? {
  func byte(_ at: Int) -> UInt8? {
    guard at >= 0, at < byteCount else { return nil }
    return byteAt(at)
  }
  func word(_ at: Int) -> UInt16? {
    guard let high = byte(at), let low = byte(at + 1) else { return nil }
    return UInt16(high) << 8 | UInt16(low)
  }

  guard byteCount >= 14, let initialType = word(12) else { return nil }

  // Ethernet II. One or more VLAN/provider tags move the network header by
  // four bytes each; the encapsulated EtherType is inside the final tag.
  var type = initialType
  var network = 14
  while type == 0x8100 || type == 0x88a8 || type == 0x9100 {
    guard let encapsulated = word(network + 2) else { return nil }
    type = encapsulated
    network += 4
  }

  let start: Int
  let proto: UInt8
  if type == 0x0800 {
    guard network + 20 <= byteCount, let first = byte(network), first >> 4 == 4,
      let fragment = word(network + 6), let ipv4Proto = byte(network + 9)
    else { return nil }
    let ihl = Int(first & 15) * 4
    guard ihl >= 20, network + ihl <= byteCount, fragment & 0x3fff == 0 else { return nil }
    start = network + ihl
    proto = ipv4Proto
  } else if type == 0x86dd {
    guard network + 40 <= byteCount, let first = byte(network), first >> 4 == 6,
      let firstNext = byte(network + 6)
    else { return nil }
    var next = firstNext
    var cursor = network + 40

    // Hop-by-hop, routing, destination options, mobility, HIP and Shim6 all
    // carry their length in 8-byte units after the first 8 bytes. AH uses
    // 32-bit words minus two instead. Fragmentation means there is no one
    // datagram transport checksum placement the device may complete, while
    // ESP and unknown headers hide what follows; refuse rather than infer.
    while next == 0 || next == 43 || next == 44 || next == 51 || next == 60
      || next == 135 || next == 139 || next == 140
    {
      if next == 44 { return nil }
      guard let following = byte(cursor), let encodedLength = byte(cursor + 1) else { return nil }
      let length: Int
      if next == 51 {
        length = (Int(encodedLength) + 2) * 4
      } else {
        length = (Int(encodedLength) + 1) * 8
      }
      guard length >= 8, cursor + length <= byteCount else { return nil }
      next = following
      cursor += length
    }
    start = cursor
    proto = next
  } else {
    return nil
  }

  let offset: Int
  if proto == 6 { offset = 16 } else if proto == 17 { offset = 6 } else { return nil }
  guard start + offset + 1 < byteCount, start <= 65535, offset <= 65535 else { return nil }
  return (UInt16(start), UInt16(offset))
}

/// The contiguous-array form of `netTransportChecksumOffsets(byteCount:byteAt:)`.
public func netTransportChecksumOffsets(_ frame: [UInt8]) -> (start: UInt16, offset: UInt16)? {
  netTransportChecksumOffsets(byteCount: frame.count) { frame[$0] }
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
