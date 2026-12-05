/// TCP/IPv4 receive-offload operations for the virtio-net model
/// (virtio 1.3 section 5.1.6.4). The device accepts a packet larger than
/// one segment only in this exact Ethernet/IPv4/TCP shape; every other
/// large packet is malformed input rather than a packet to interpret.
enum VirtioNetworkOffload {
  /// The largest packet a link may give whole: an IPv4 datagram of the
  /// greatest length behind its Ethernet header.
  static let largeLimit = 14 + 65_535

  private static func sum(_ bytes: ArraySlice<UInt8>, _ initial: UInt32 = 0) -> UInt32 {
    var sum = UInt64(initial)
    var index = bytes.startIndex
    while index + 1 < bytes.endIndex {
      sum += UInt64(bytes[index]) << 8 | UInt64(bytes[index + 1])
      index += 2
    }
    if index < bytes.endIndex { sum += UInt64(bytes[index]) << 8 }
    while sum > 0xffff_ffff { sum = (sum & 0xffff_ffff) + (sum >> 32) }
    return UInt32(sum)
  }

  private static func foldComplement(_ value: UInt32) -> UInt16 {
    var sum = value
    while sum > 0xffff { sum = (sum & 0xffff) + (sum >> 16) }
    return ~UInt16(sum)
  }

  private static func word16(_ bytes: [UInt8], _ at: Int) -> UInt16 {
    UInt16(bytes[at]) << 8 | UInt16(bytes[at + 1])
  }

  private static func word32(_ bytes: [UInt8], _ at: Int) -> UInt32 {
    UInt32(word16(bytes, at)) << 16 | UInt32(word16(bytes, at + 2))
  }

  private static func set16(_ bytes: inout [UInt8], _ at: Int, _ value: UInt16) {
    bytes[at] = UInt8(value >> 8)
    bytes[at + 1] = UInt8(truncatingIfNeeded: value)
  }

  /// Where the headers of a large packet lie. The pseudo-header sum must
  /// already be in the TCP checksum field, as virtio defines for receive
  /// offload; segmentation depends on that exact starting state.
  private static func layout(_ packet: VirtioNetworkRxPacket) -> (internet: Int, transport: Int)? {
    let frame = packet.frame
    let header = Int(packet.headerLength)
    guard packet.large, frame.count > header, frame.count <= largeLimit, header >= 54,
      frame.count >= 34, frame[12] == 8, frame[13] == 0, frame[14] >> 4 == 4
    else { return nil }
    let internet = Int(frame[14] & 15) * 4
    let transport = 14 + internet
    guard internet >= 20, transport + 20 <= frame.count, frame[23] == 6,
      header >= transport + 20
    else { return nil }
    let offset = Int(frame[transport + 12] >> 4) * 4
    guard offset >= 20, header == transport + offset,
      // A fragment has no transport segments of its own.
      (UInt16(frame[20]) << 8 | UInt16(frame[21])) & 0x3fff == 0,
      Int(packet.checksumStart) == transport, packet.checksumOffset == 16,
      packet.segmentSize != 0
    else { return nil }
    return (internet, transport)
  }

  static func validLargePacket(_ packet: VirtioNetworkRxPacket) -> Bool {
    layout(packet) != nil
  }

  /// Whether a partial checksum's field lies inside the frame.
  static func checksumInside(_ packet: VirtioNetworkRxPacket) -> Bool {
    let start = Int(packet.checksumStart)
    return start < packet.frame.count
      && start + Int(packet.checksumOffset) + 2 <= packet.frame.count
  }

  /// The frame with its transport checksum whole. The pseudo-header sum
  /// already in the field is part of the sum, exactly as it is when the
  /// guest finishes the checksum itself.
  static func completedChecksum(_ packet: VirtioNetworkRxPacket) -> [UInt8]? {
    guard packet.partialChecksum else { return packet.frame }
    guard checksumInside(packet) else { return nil }
    let start = Int(packet.checksumStart)
    let at = start + Int(packet.checksumOffset)
    var frame = packet.frame
    set16(&frame, at, foldComplement(sum(frame[start...])))
    return frame
  }

  /// The frames a large packet is on a link without receive segmentation
  /// offload. Each has one segment and whole IP/TCP checksums. Nil means
  /// the input was not the exact large-packet shape the device accepts.
  static func segmentFrames(of packet: VirtioNetworkRxPacket) -> [[UInt8]]? {
    guard let (internet, transport) = layout(packet) else { return nil }
    let frame = packet.frame
    let header = Int(packet.headerLength)
    let size = Int(packet.segmentSize)
    let transportHeader = header - transport
    let sequence = word32(frame, transport + 4)
    let identification = word16(frame, 18)
    let flags = frame[transport + 13]
    // Addresses and protocol of the pseudo-header; each segment adds its
    // own transport length.
    let pseudo = sum(frame[26..<34], 6)
    var frames: [[UInt8]] = []
    frames.reserveCapacity((frame.count - header + size - 1) / size)
    var at = header
    while at < frame.count {
      let take = min(size, frame.count - at)
      var out: [UInt8] = []
      out.reserveCapacity(header + take)
      out += frame[0..<header]
      out += frame[at..<(at + take)]
      set16(&out, 16, UInt16(internet + transportHeader + take))
      set16(&out, 18, identification &+ UInt16(truncatingIfNeeded: frames.count))
      set16(&out, 24, 0)
      set16(&out, 24, foldComplement(sum(out[14..<transport])))
      let moved = sequence &+ UInt32(at - header)
      set16(&out, transport + 4, UInt16(moved >> 16))
      set16(&out, transport + 6, UInt16(truncatingIfNeeded: moved))
      // Data end and push belong to the last segment alone.
      if at + take < frame.count { out[transport + 13] = flags & ~0x09 }
      set16(&out, transport + 16, 0)
      set16(
        &out, transport + 16,
        foldComplement(sum(out[transport...], pseudo &+ UInt32(transportHeader + take))))
      frames.append(out)
      at += take
    }
    return frames
  }

  /// The modern twelve-byte virtio-net receive header for one packet.
  /// NEEDS_CSUM and the checksum fields are present only for a partial
  /// checksum; GSO_TCPV4, header length and segment size only for a large
  /// packet the driver agreed to take whole.
  static func receiveHeader(_ packet: VirtioNetworkRxPacket, buffers: Int) -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: 12)
    func put(_ at: Int, _ value: UInt16) {
      bytes[at] = UInt8(truncatingIfNeeded: value)
      bytes[at + 1] = UInt8(value >> 8)
    }
    if packet.partialChecksum {
      bytes[0] = 1  // VIRTIO_NET_HDR_F_NEEDS_CSUM
      put(6, packet.checksumStart)
      put(8, packet.checksumOffset)
    }
    if packet.large {
      bytes[1] = 1  // VIRTIO_NET_HDR_GSO_TCPV4
      put(2, packet.headerLength)
      put(4, packet.segmentSize)
    }
    put(10, UInt16(buffers))
    return bytes
  }
}
