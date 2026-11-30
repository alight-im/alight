// Modern single-buffer virtio-net. Receive checksum validation is negotiated;
// merge, transmit checksum/segmentation offload, HASH_REPORT and GUEST_HDRLEN
// remain absent. The virtio 1.x base header is twelve bytes.
public let virtioNetGuestChecksumFeature: UInt64 = 1 << 1

public struct NetConfiguration: Equatable {
  public static let deviceBits: UInt32 = (1 << 16) | (1 << 5) | (1 << 3) | (1 << 1)  // STATUS, MAC, MTU, GUEST_CSUM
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

  public init(header: UInt64, frame: UInt64, bytes: UInt32) {
    self.header = header
    self.frame = frame
    self.bytes = bytes
  }
}

public func submitFrame(
  _ queue: inout SplitQueue, _ cookie: UInt64, _ packet: NetPacket, _ receive: Bool,
  _ maximumFrame: UInt32, _ clearHeader: (UInt64, UInt32) -> Void,
  _ descriptor: (Int, UInt64, UInt32, UInt16, UInt16) -> Void,
  _ putAvailable: (Int, UInt16) -> Void, _ releaseAvailable: (UInt16) -> Void
) -> Bool {
  if packet.bytes < 14 || packet.bytes > maximumFrame || (receive && packet.bytes < maximumFrame)
    || maximumFrame > 65553 || !validArea(packet.header, 12, 1)
    || !validArea(packet.frame, UInt64(packet.bytes), 1)
    || !distinctAreas(packet.header, 12, packet.frame, UInt64(packet.bytes))
  {
    return false
  }
  let parts = [
    Segment(iova: packet.header, length: 12, deviceWrites: receive),
    Segment(iova: packet.frame, length: packet.bytes, deviceWrites: receive),
  ]
  clearHeader(packet.header, 12)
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
