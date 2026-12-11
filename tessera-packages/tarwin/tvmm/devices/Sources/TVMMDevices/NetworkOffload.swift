/// TCP/IPv4, TCP/IPv6, UDP/IPv4 and UDP/IPv6 segmentation operations for
/// the virtio-net model (virtio 1.3 section 5.1.6.4). The device accepts a
/// packet larger than one segment only in the exact Ethernet/IP/transport
/// shape it can parse; every other large packet is malformed input rather
/// than a packet to interpret. UDP uses virtio's UDP_L4 form: each output
/// packet is one complete UDP datagram, never an IP fragment.
enum VirtioNetworkOffload {
  /// The exact Ethernet/IP/transport header shape a segmentation request
  /// names. `headerBytes` ends at the first payload byte. Length fields are
  /// deliberately not enforced for a superframe: segmentation metadata, not
  /// the prototype packet's own IP or UDP length field, decides its wire
  /// meaning. This matters to UDP because a UDP_GRO superframe may carry
  /// more payload than one sixteen-bit UDP length can name.
  struct TransmitLayout: Equatable, Sendable {
    var networkStart: Int
    var transportStart: Int
    var transportHeaderBytes: Int
    var transportProtocol: UInt8
    var ipVersion: UInt8
    var headerBytes: Int { transportStart + transportHeaderBytes }
  }

  private static func optionalWord16(_ frame: [UInt8], _ at: Int) -> UInt16? {
    guard at >= 0, at + 1 < frame.count else { return nil }
    return UInt16(frame[at]) << 8 | UInt16(frame[at + 1])
  }

  /// Locate TCP or UDP in one Ethernet/IPv4/IPv6 frame. VLAN and provider
  /// tags move the network header by their own bytes; length-encoded IPv6
  /// extension headers are walked. Fragmented, encrypted or indeterminate
  /// shapes have no one transport header the device may segment around.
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
    let transportProtocol: UInt8
    if type == 0x0800 {
      guard network + 20 <= frame.count, frame[network] >> 4 == 4,
        let fragment = optionalWord16(frame, network + 6)
      else { return nil }
      let internet = Int(frame[network] & 15) * 4
      transportProtocol = frame[network + 9]
      guard internet >= 20, network + internet <= frame.count,
        fragment & 0x3fff == 0, transportProtocol == 6 || transportProtocol == 17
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
      guard next == 6 || next == 17 else { return nil }
      transportProtocol = next
      transport = cursor
      version = 6
    } else {
      return nil
    }

    let transportHeaderBytes: Int
    if transportProtocol == 6 {
      guard transport + 20 <= frame.count else { return nil }
      let tcpHeader = Int(frame[transport + 12] >> 4) * 4
      guard tcpHeader >= 20, transport + tcpHeader <= frame.count else { return nil }
      transportHeaderBytes = tcpHeader
    } else {
      guard transport + 8 <= frame.count else { return nil }
      transportHeaderBytes = 8
    }
    return TransmitLayout(
      networkStart: network, transportStart: transport,
      transportHeaderBytes: transportHeaderBytes, transportProtocol: transportProtocol,
      ipVersion: version)
  }

  /// Validate a segmentation request against the packet's own parsed layout
  /// and the negotiated host offload features. The result is the exact
  /// replicated header length; the supplied hdr_len field is only a hint
  /// unless VIRTIO_NET_F_GUEST_HDRLEN was negotiated, so correct operation
  /// never relies on it. UDP_L4 is family-neutral on the wire: HOST_USO is
  /// the one transmit feature for both IP families, while the ECN modifier
  /// is defined only for TCP and makes a UDP request malformed.
  static func transmitSegmentationHeaderLength(
    frame: [UInt8], gsoType: UInt8, checksumStart: UInt16, checksumOffset: UInt16,
    acceptedFeatures: UInt64
  ) -> UInt16? {
    let base = gsoType & 0x7f
    guard base == 1 || base == 4 || base == 5 else { return nil }
    guard acceptedFeatures & VirtioNetworkFeature.checksum != 0,
      let layout = transmitLayout(frame),
      frame.count > layout.headerBytes, layout.headerBytes <= Int(UInt16.max),
      Int(checksumStart) == layout.transportStart
    else { return nil }

    if base == 5 {
      guard gsoType & 0x80 == 0,
        acceptedFeatures & VirtioNetworkFeature.hostUso != 0,
        layout.transportProtocol == 17, checksumOffset == 6
      else { return nil }
    } else {
      let needed = base == 1
        ? VirtioNetworkFeature.hostTso4 : VirtioNetworkFeature.hostTso6
      guard acceptedFeatures & needed != 0,
        layout.transportProtocol == 6,
        layout.ipVersion == (base == 1 ? 4 : 6), checksumOffset == 16
      else { return nil }
      if gsoType & 0x80 != 0,
        acceptedFeatures & VirtioNetworkFeature.hostEcn == 0
      { return nil }
    }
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
  /// pseudo-header sum must already be in the transport checksum field, as
  /// virtio defines for receive offload; segmentation depends on that exact
  /// starting state. UDP_L4 has no IP-family bits, so transport and family
  /// admission uses these frame bytes rather than the metadata byte.
  private static func layout(_ packet: VirtioNetworkRxPacket) -> TransmitLayout? {
    let frame = packet.frame
    let header = Int(packet.headerLength)
    guard packet.large, frame.count > header,
      let parsed = transmitLayout(frame),
      frame.count <= parsed.networkStart + (parsed.ipVersion == 6 ? 40 + 65_535 : 65_535),
      header == parsed.headerBytes,
      frame.count - header > Int(packet.segmentSize),
      Int(packet.checksumStart) == parsed.transportStart,
      packet.checksumOffset == (parsed.transportProtocol == 6 ? 16 : 6),
      packet.segmentSize != 0
    else { return nil }
    // A UDP length is sixteen bits including its eight-byte header. A larger
    // segment size cannot be represented in even one output datagram, so it
    // is malformed offload evidence rather than a packet to truncate.
    if parsed.transportProtocol == 17, packet.segmentSize > 65_527 { return nil }
    return parsed
  }

  static func validLargePacket(_ packet: VirtioNetworkRxPacket) -> Bool {
    layout(packet) != nil
  }

  /// The IP version of a valid large packet: 4 or 6.
  static func largePacketVersion(_ packet: VirtioNetworkRxPacket) -> UInt8? {
    layout(packet)?.ipVersion
  }

  /// The transport protocol of a valid large packet: 6 for TCP, 17 for UDP.
  static func largePacketTransportProtocol(_ packet: VirtioNetworkRxPacket) -> UInt8? {
    layout(packet)?.transportProtocol
  }

  /// Whether the packet's IP header carries ECT or CE marks, which the
  /// guest may only receive inside a large TCP packet when it negotiated
  /// the ECN offload. IPv4 carries the marks in the type-of-service byte;
  /// IPv6 in the traffic class nibble pair. UDP_L4 has no ECN modifier.
  static func largePacketECNCapable(_ packet: VirtioNetworkRxPacket) -> Bool {
    guard let parsed = layout(packet), parsed.transportProtocol == 6 else { return false }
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

  /// The complete UDP datagrams a UDP_L4 superframe stands for. Each output
  /// packet copies the Ethernet, IP, extension and UDP headers, carries at
  /// most the segment size in payload bytes and receives its own IP length,
  /// UDP length and whole checksum. No sequence number or flag is propagated:
  /// UDP segmentation replicates independent datagrams.
  private static func udpSegmentFrames(
    of packet: VirtioNetworkRxPacket, parsed: TransmitLayout
  ) -> [[UInt8]]? {
    let frame = packet.frame
    let header = Int(packet.headerLength)
    let size = Int(packet.segmentSize)
    let network = parsed.networkStart
    let transport = parsed.transportStart
    let version6 = parsed.ipVersion == 6
    let pseudo = version6
      ? sum(frame[(network + 8)..<(network + 40)], 17)
      : sum(frame[(network + 12)..<(network + 20)], 17)
    let identification = version6 ? 0 : word16(frame, network + 4)
    var frames: [[UInt8]] = []
    frames.reserveCapacity((frame.count - header + size - 1) / size)
    var at = header
    while at < frame.count {
      let take = min(size, frame.count - at)
      let udpLength = 8 + take
      var out: [UInt8] = []
      out.reserveCapacity(header + take)
      out += frame[0..<header]
      out += frame[at..<(at + take)]
      if version6 {
        // Extension headers count in IPv6 payload length with the UDP bytes,
        // while the UDP pseudo-header length is UDP alone.
        set16(&out, network + 4, UInt16(header - network - 40 + take))
      } else {
        let internet = transport - network
        set16(&out, network + 2, UInt16(internet + udpLength))
        set16(&out, network + 4, identification &+ UInt16(truncatingIfNeeded: frames.count))
        set16(&out, network + 10, 0)
        set16(&out, network + 10, foldComplement(sum(out[network..<transport])))
      }
      set16(&out, transport + 4, UInt16(udpLength))
      set16(&out, transport + 6, 0)
      let checksum = foldComplement(sum(out[transport...], pseudo &+ UInt32(udpLength)))
      // A UDP checksum whose computed value is zero is sent as all ones;
      // zero itself remains the no-checksum spelling.
      set16(&out, transport + 6, checksum == 0 ? 0xffff : checksum)
      frames.append(out)
      at += take
    }
    return frames
  }

  /// The frames a large packet is on a link without receive segmentation
  /// offload. Each has at most one segment of payload and whole IP and
  /// transport checksums. TCP segments carry the stream's moved sequence
  /// numbers and last-segment flags; UDP outputs are independent datagrams.
  /// IPv4 outputs carry their own total length, identification and header
  /// checksum; IPv6 outputs carry their own payload length and no header
  /// checksum, as IPv6 has none. Nil means the input was not the exact
  /// large-packet shape the device accepts, or not of `version` when one is
  /// named.
  static func segmentFrames(
    of packet: VirtioNetworkRxPacket, version expected: UInt8? = nil
  ) -> [[UInt8]]? {
    guard let parsed = layout(packet), expected == nil || parsed.ipVersion == expected
    else { return nil }
    if parsed.transportProtocol == 17 {
      return udpSegmentFrames(of: packet, parsed: parsed)
    }
    guard parsed.transportProtocol == 6 else { return nil }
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
  /// TCP alone: UDP_L4 has no ECN modifier. UDP_L4 is the one GSO type for
  /// both IP families. With `extended` the header is the negotiated
  /// HASH_REPORT layout of twenty bytes: the calculated hash value and
  /// virtio hash-report type follow the ordinary twelve, with a zero value
  /// and the NONE report type when no enabled classification applies. The
  /// two padding bytes remain zero.
  static func receiveHeader(
    _ packet: VirtioNetworkRxPacket, buffers: Int,
    extended: Bool = false, hash: VirtioNetworkRssHash? = nil
  ) -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: extended ? 20 : 12)
    func put(_ at: Int, _ value: UInt16) {
      bytes[at] = UInt8(truncatingIfNeeded: value)
      bytes[at + 1] = UInt8(value >> 8)
    }
    func put32(_ at: Int, _ value: UInt32) {
      for index in 0..<4 { bytes[at + index] = UInt8(truncatingIfNeeded: value >> (index * 8)) }
    }
    if packet.partialChecksum {
      bytes[0] = 1  // VIRTIO_NET_HDR_F_NEEDS_CSUM
      put(6, packet.checksumStart)
      put(8, packet.checksumOffset)
    }
    if packet.large {
      // VIRTIO_NET_HDR_GSO_TCPV4/TCPV6/UDP_L4, with the TCP-only ECN bit.
      let udp = largePacketTransportProtocol(packet) == 17
      let base: UInt8 = udp ? 5 : largePacketVersion(packet) == 6 ? 4 : 1
      bytes[1] = base | (!udp && largePacketECNCapable(packet) ? 0x80 : 0)
      put(2, packet.headerLength)
      put(4, packet.segmentSize)
    }
    put(10, UInt16(buffers))
    if extended, let hash {
      put32(12, hash.value)
      put(16, hash.report)
    }
    return bytes
  }
}

extension VirtioNetworkRxPacket {
  /// The whole Ethernet frames this receive packet means when the guest did
  /// not agree to take it as a large packet. TCP and UDP superframes become
  /// independently valid segments or datagrams with corrected lengths and
  /// whole checksums; an unsegmented frame is already one frame. Nil is an
  /// offload description whose frame bytes do not satisfy it.
  public func plainFrames() -> [[UInt8]]? {
    guard large else { return [frame] }
    return VirtioNetworkOffload.segmentFrames(of: self)
  }
}

extension VirtioNetworkTxPacket {
  /// The whole Ethernet frames a host link transmits for this packet. An
  /// unsegmented packet is already one frame; a TCP/IPv4, TCP/IPv6 or UDP
  /// large-send packet is divided with corrected headers and whole
  /// checksums. Nil is a description the device accepted but cannot
  /// truthfully put on an Ethernet link, which the link may drop as it may
  /// any transmitted frame after accepting it.
  public func plainFrames() -> [[UInt8]]? {
    guard gsoType != 0 else { return [frame] }
    let base = gsoType & 0x7f
    guard base == 1 || base == 4 || base == 5 else { return nil }
    // The ECN bit modifies TCP segmentation only. A UDP_L4 request carrying
    // it is not a differently flavoured UDP request; it is not valid at all.
    if base == 5, gsoType & 0x80 != 0 { return nil }
    let version: UInt8? = base == 1 ? 4 : base == 4 ? 6 : nil
    return VirtioNetworkOffload.segmentFrames(
      of: VirtioNetworkRxPacket(
        frame: frame, checksumStart: checksumStart, checksumOffset: checksumOffset,
        headerLength: headerLength, segmentSize: segmentSize),
      version: version)
  }
}
