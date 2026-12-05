/// TCP/IPv4 receive-offload operations for the virtio-net model
/// (virtio 1.3 section 5.1.6.4). The device accepts a packet larger than
/// one segment only in this exact Ethernet/IPv4/TCP shape; every other
/// large packet is malformed input rather than a packet to interpret.
enum VirtioNetworkOffload {
  /// The largest packet a link may give whole: an IPv4 datagram of the
  /// greatest length behind its Ethernet header.
  static let largeLimit = 14 + 65_535

  /// The exact Ethernet/IP/TCP header shape a transmit segmentation request
  /// names. `headerBytes` ends at the first payload byte. Length fields are
  /// deliberately not enforced for a superframe: segmentation metadata, not
  /// the prototype packet's own IP length field, decides its wire meaning.
  struct TransmitLayout: Equatable, Sendable {
    var networkStart: Int
    var transportStart: Int
    var transportHeaderBytes: Int
    var ipVersion: UInt8
    var headerBytes: Int { transportStart + transportHeaderBytes }
  }

  private static func optionalWord16(_ frame: [UInt8], _ at: Int) -> UInt16? {
    guard at >= 0, at + 1 < frame.count else { return nil }
    return UInt16(frame[at]) << 8 | UInt16(frame[at + 1])
  }

  /// Locate TCP in one Ethernet/IPv4/IPv6 frame. VLAN and provider tags move
  /// the network header by their own bytes; length-encoded IPv6 extension
  /// headers are walked. Fragmented, encrypted or indeterminate shapes have
  /// no one transport header the device may segment around.
  static func transmitLayout(_ frame: [UInt8]) -> TransmitLayout? {
    guard frame.count >= 14, var type = optionalWord16(frame, 12) else { return nil }
    var network = 14
    while type == 0x8100 || type == 0x88a8 || type == 0x9100 {
      guard let encapsulated = optionalWord16(frame, network + 2) else { return nil }
      type = encapsulated
      network += 4
    }

    let transport: Int
    let version: UInt8
    if type == 0x0800 {
      guard network + 20 <= frame.count, frame[network] >> 4 == 4,
        let fragment = optionalWord16(frame, network + 6), frame[network + 9] == 6
      else { return nil }
      let internet = Int(frame[network] & 15) * 4
      guard internet >= 20, network + internet <= frame.count,
        fragment & 0x3fff == 0
      else { return nil }
      transport = network + internet
      version = 4
    } else if type == 0x86dd {
      guard network + 40 <= frame.count, frame[network] >> 4 == 6 else { return nil }
      var next = frame[network + 6]
      var cursor = network + 40
      // Hop-by-hop, routing, destination options, mobility, HIP and Shim6
      // encode length in eight-byte units after the first eight. AH uses
      // 32-bit words minus two. A fragment header ends the exact-transport
      // shape; ESP and unknown headers hide what follows.
      while next == 0 || next == 43 || next == 44 || next == 51 || next == 60
        || next == 135 || next == 139 || next == 140
      {
        if next == 44 { return nil }
        guard cursor + 2 <= frame.count else { return nil }
        let following = frame[cursor]
        let encodedLength = frame[cursor + 1]
        let length = next == 51
          ? (Int(encodedLength) + 2) * 4
          : (Int(encodedLength) + 1) * 8
        guard length >= 8, cursor + length <= frame.count else { return nil }
        next = following
        cursor += length
      }
      guard next == 6 else { return nil }
      transport = cursor
      version = 6
    } else {
      return nil
    }

    guard transport + 20 <= frame.count else { return nil }
    let tcpHeader = Int(frame[transport + 12] >> 4) * 4
    guard tcpHeader >= 20, transport + tcpHeader <= frame.count else { return nil }
    return TransmitLayout(
      networkStart: network, transportStart: transport,
      transportHeaderBytes: tcpHeader, ipVersion: version)
  }

  /// Validate a TCP segmentation request against the packet's own parsed
  /// layout and the negotiated host offload features. The result is the exact
  /// replicated header length; the supplied hdr_len field is only a hint
  /// unless VIRTIO_NET_F_GUEST_HDRLEN was negotiated, so correct operation
  /// never relies on it.
  static func transmitSegmentationHeaderLength(
    frame: [UInt8], gsoType: UInt8, checksumStart: UInt16, checksumOffset: UInt16,
    acceptedFeatures: UInt64
  ) -> UInt16? {
    let base = gsoType & 0x7f
    guard base == 1 || base == 4 else { return nil }  // TCPV4/TCPV6
    if gsoType & 0x80 != 0,
      acceptedFeatures & VirtioNetworkFeature.hostEcn == 0
    { return nil }
    guard acceptedFeatures & VirtioNetworkFeature.checksum != 0 else { return nil }
    let needed = base == 1
      ? VirtioNetworkFeature.hostTso4 : VirtioNetworkFeature.hostTso6
    guard acceptedFeatures & needed != 0,
      let layout = transmitLayout(frame),
      layout.ipVersion == (base == 1 ? 4 : 6),
      Int(checksumStart) == layout.transportStart, checksumOffset == 16,
      frame.count > layout.headerBytes, layout.headerBytes <= Int(UInt16.max)
    else { return nil }
    return UInt16(layout.headerBytes)
  }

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
