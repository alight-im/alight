/// TCP/IPv4 and TCP/IPv6 receive-offload operations for the virtio-net
/// model (virtio 1.3 section 5.1.6.4). The device accepts a packet larger
/// than one segment only in the exact Ethernet/IP/TCP shape it can parse;
/// every other large packet is malformed input rather than a packet to
/// interpret.
enum VirtioNetworkOffload {
  /// The largest packet a link may give whole per version: an IPv4
  /// datagram of the greatest length behind its Ethernet header, or the
  /// greatest IPv6 payload behind that header and its fixed header.
  static func largeLimit(version: UInt8) -> Int {
    version == 6 ? 14 + 40 + 65_535 : 14 + 65_535
  }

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

  /// Where the headers of a large packet lie, in the same exact shape the
  /// transmit direction parses: VLAN and provider tags move the network
  /// header, length-encoded IPv6 extension headers are walked, and a
  /// fragmented or indeterminate packet is not a large packet at all. The
  /// pseudo-header sum must already be in the TCP checksum field, as virtio
  /// defines for receive offload; segmentation depends on that exact
  /// starting state.
  private static func layout(_ packet: VirtioNetworkRxPacket) -> TransmitLayout? {
    let frame = packet.frame
    let header = Int(packet.headerLength)
    guard packet.large, frame.count > header,
      let parsed = transmitLayout(frame),
      frame.count <= largeLimit(version: parsed.ipVersion),
      header == parsed.headerBytes,
      Int(packet.checksumStart) == parsed.transportStart, packet.checksumOffset == 16,
      packet.segmentSize != 0
    else { return nil }
    return parsed
  }

  static func validLargePacket(_ packet: VirtioNetworkRxPacket) -> Bool {
    layout(packet) != nil
  }

  /// The IP version of a valid large packet: 4 or 6.
  static func largePacketVersion(_ packet: VirtioNetworkRxPacket) -> UInt8? {
    layout(packet)?.ipVersion
  }

  /// Whether the packet's IP header carries ECT or CE marks, which the
  /// guest may only receive inside a large packet when it negotiated the
  /// ECN offload. IPv4 carries the marks in the type-of-service byte; IPv6
  /// in the traffic class nibble pair.
  static func largePacketECNCapable(_ packet: VirtioNetworkRxPacket) -> Bool {
    guard let parsed = layout(packet) else { return false }
    let frame = packet.frame
    if parsed.ipVersion == 6 {
      let trafficClass = (frame[parsed.networkStart] & 0x0f) << 4 | frame[parsed.networkStart + 1] >> 4
      return trafficClass & 3 != 0
    }
    return frame[parsed.networkStart + 1] & 3 != 0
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
  /// offload. Each has one segment and whole IP/TCP checksums. IPv4
  /// segments carry their own total length, identification and header
  /// checksum; IPv6 segments carry their own payload length and no header
  /// checksum, as IPv6 has none. Nil means the input was not the exact
  /// large-packet shape the device accepts.
  static func segmentFrames(of packet: VirtioNetworkRxPacket) -> [[UInt8]]? {
    guard let parsed = layout(packet) else { return nil }
    let frame = packet.frame
    let header = Int(packet.headerLength)
    let size = Int(packet.segmentSize)
    let network = parsed.networkStart
    let transport = parsed.transportStart
    let transportHeader = header - transport
    let sequence = word32(frame, transport + 4)
    let flags = frame[transport + 13]
    // Addresses and protocol of the pseudo-header; each segment adds its
    // own transport length. IPv4 addresses are the eight bytes at network
    // offset 12, IPv6 addresses the thirty-two at offset 8.
    let version6 = parsed.ipVersion == 6
    let pseudo = version6
      ? sum(frame[(network + 8)..<(network + 40)], 6)
      : sum(frame[(network + 12)..<(network + 20)], 6)
    let identification = version6 ? 0 : word16(frame, network + 4)
    var frames: [[UInt8]] = []
    frames.reserveCapacity((frame.count - header + size - 1) / size)
    var at = header
    while at < frame.count {
      let take = min(size, frame.count - at)
      var out: [UInt8] = []
      out.reserveCapacity(header + take)
      out += frame[0..<header]
      out += frame[at..<(at + take)]
      if version6 {
        // The payload length counts extension headers with the transport
        // bytes: everything after the fixed forty-byte header.
        set16(&out, network + 4, UInt16(header - network - 40 + take))
      } else {
        let internet = transport - network
        set16(&out, network + 2, UInt16(internet + transportHeader + take))
        set16(&out, network + 4, identification &+ UInt16(truncatingIfNeeded: frames.count))
        set16(&out, network + 10, 0)
        set16(&out, network + 10, foldComplement(sum(out[network..<transport])))
      }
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
  /// checksum; the GSO type, header length and segment size only for a
  /// large packet the driver agreed to take whole. The ECN bit rides with
  /// the marks in the packet's own IP header: a driver that did not
  /// negotiate the ECN offload is never given the packet whole, so the bit
  /// is published exactly when the packet carries the marks.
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
      // VIRTIO_NET_HDR_GSO_TCPV4/TCPV6 with the ECN bit of 0x80.
      bytes[1] = (largePacketVersion(packet) == 6 ? 4 : 1)
        | (largePacketECNCapable(packet) ? 0x80 : 0)
      put(2, packet.headerLength)
      put(4, packet.segmentSize)
    }
    put(10, UInt16(buffers))
    return bytes
  }
}
