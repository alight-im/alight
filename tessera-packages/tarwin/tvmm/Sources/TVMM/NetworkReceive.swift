// What a link hands a virtio-net device for the guest when the driver took
// the receive offloads (virtio 1.3 §5.1.6.4, decision VM-057): a frame whose
// transport checksum the guest is to trust or finish, and a TCP or UDP
// packet larger than one segment that the guest takes whole. A device whose
// driver took neither, or whose buffers cannot hold a large packet, makes
// plain frames of such a packet here.

/// What the device can take from the link now.
public struct NetRxOffer: Equatable {
  /// The largest plain frame.
  public var frameBytes: Int
  /// A frame may leave its transport checksum to the guest.
  public var checksum: Bool
  /// The largest TCP or UDP segmented packet given whole, zero when none
  /// may be. A link need not know which family or transport the driver
  /// negotiated; the device validates that contract before publishing the
  /// packet and divides a valid packet the driver did not agree to take.
  public var largeBytes: Int

  public init(frameBytes: Int, checksum: Bool = false, largeBytes: Int = 0) {
    self.frameBytes = frameBytes
    self.checksum = checksum
    self.largeBytes = largeBytes
  }
}

/// One frame for the guest. With `checksumStart` set the transport
/// checksum field, `checksumOffset` bytes past it, holds the sum of the
/// pseudo-header only and the sum from `checksumStart` to the end of the
/// frame is still to be folded in. With `segmentSize` set the frame is a
/// TCP/IPv4, TCP/IPv6, UDP/IPv4 or UDP/IPv6 packet of `headerLength` bytes
/// of headers and more payload than one segment of that size; its checksum
/// is then always left partial. UDP uses virtio's UDP_L4 segmentation form:
/// every output datagram is a complete UDP packet of at most `segmentSize`
/// payload bytes, not an IP fragment.
public struct NetRxPacket: Equatable {
  public var frame: [UInt8]
  public var checksumStart: UInt16
  public var checksumOffset: UInt16
  public var headerLength: UInt16
  public var segmentSize: UInt16

  public init(
    frame: [UInt8], checksumStart: UInt16 = .max, checksumOffset: UInt16 = 0,
    headerLength: UInt16 = 0, segmentSize: UInt16 = 0
  ) {
    self.frame = frame
    self.checksumStart = checksumStart
    self.checksumOffset = checksumOffset
    self.headerLength = headerLength
    self.segmentSize = segmentSize
  }

  public var partial: Bool { checksumStart != .max }
  public var large: Bool { segmentSize != 0 }
}

public enum NetPacketAnswer: Equatable {
  case packet(NetRxPacket), wait
}

extension NetRxPacket {
  /// The whole Ethernet frames this receive packet means when the guest did
  /// not agree to take it as a large packet. A TCP or UDP superframe becomes
  /// independently valid segments or datagrams with corrected lengths and
  /// whole checksums; an unsegmented receive frame is already one frame. Nil
  /// is an offload description whose frame bytes do not satisfy it.
  public func plainFrames() -> [[UInt8]]? {
    guard large else { return [frame] }
    return NetSegmenter.frames(of: self)
  }
}

extension NetHost {
  /// A link that knows no offload gives whole frames with whole checksums.
  public func receivePacket(_ offer: NetRxOffer) -> NetPacketAnswer {
    switch receiveFrame(maximumBytes: offer.frameBytes) {
    case .wait: return .wait
    case .frame(let frame): return .packet(NetRxPacket(frame: frame))
    }
  }
}

extension NetTxPacket {
  /// The whole Ethernet frames a host link transmits for this packet. An
  /// unsegmented packet is already one frame; a TCP/IPv4 or TCP/IPv6
  /// large-send packet is divided with corrected IP and TCP headers and
  /// whole checksums. Nil is a description the device accepted but cannot
  /// truthfully put on an Ethernet link, which the link may drop as it may
  /// any transmitted frame after accepting it.
  public func plainFrames() -> [[UInt8]]? {
    guard gsoType != 0 else { return [frame] }
    let base = gsoType & 0x7f
    guard base == 1 || base == 4 || base == 5 else { return nil }
    // Virtio's ECN bit modifies TCP segmentation only. A UDP_L4 request
    // carrying it is not a differently flavoured UDP request; it is not a
    // valid offload description at all.
    if base == 5, gsoType & 0x80 != 0 { return nil }
    let version: UInt8? = base == 1 ? 4 : base == 4 ? 6 : nil
    return NetSegmenter.frames(
      of: NetRxPacket(
        frame: frame, checksumStart: checksumStart, checksumOffset: checksumOffset,
        headerLength: headerLength, segmentSize: segmentSize),
      version: version)
  }
}

enum NetSegmenter {
  /// The largest large-packet description a link may give whole. IPv4 may
  /// use the whole sixteen-bit datagram length behind an Ethernet header
  /// with as many as two VLAN tags; IPv6 has its fixed forty-byte header in
  /// addition. The segmentation parser enforces the exact per-version limit
  /// against the parsed header's own position.
  static let largeLimit4 = 14 + 8 + 65_535
  static let largeLimit = 14 + 8 + 40 + 65_535
  /// The exact limit of the untagged TCP/IPv4 packets the NAT composes.
  static let untaggedLargeLimit4 = 14 + 65_535

  /// The exact Ethernet/IP/transport header shape of a large packet.
  /// `network` is where the IP header starts after every VLAN or provider
  /// tag; `transport` is where TCP or UDP starts after any length-encoded
  /// IPv6 extension headers.
  private struct Layout {
    var network: Int
    var transport: Int
    var transportHeaderBytes: Int
    var transportProtocol: UInt8
    var version: UInt8
    var headerBytes: Int { transport + transportHeaderBytes }
  }

  private static func word(_ frame: [UInt8], _ at: Int) -> UInt16? {
    guard at >= 0, at + 1 < frame.count else { return nil }
    return UInt16(frame[at]) << 8 | UInt16(frame[at + 1])
  }

  /// Locate TCP or UDP in one Ethernet/IPv4/IPv6 frame. VLAN and provider
  /// tags move the network header by their own bytes; length-encoded IPv6
  /// extension headers are walked. Fragmented, encrypted or indeterminate
  /// shapes have no one transport header the device may segment around.
  private static func parse(_ frame: [UInt8]) -> Layout? {
    guard frame.count >= 14, var type = word(frame, 12) else { return nil }
    var network = 14
    while type == 0x8100 || type == 0x88a8 || type == 0x9100 {
      guard let encapsulated = word(frame, network + 2) else { return nil }
      type = encapsulated
      network += 4
    }

    let transport: Int
    let version: UInt8
    let transportProtocol: UInt8
    if type == 0x0800 {
      guard network + 20 <= frame.count, frame[network] >> 4 == 4,
        let fragment = word(frame, network + 6)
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
    return Layout(
      network: network, transport: transport, transportHeaderBytes: transportHeaderBytes,
      transportProtocol: transportProtocol, version: version)
  }

  private static func largeLimit(_ layout: Layout) -> Int {
    layout.version == 6
      ? layout.network + 40 + 65_535
      : layout.network + 65_535
  }

  /// Validate one transmit segmentation request against the packet's own
  /// parsed layout and the negotiated host offload features. The result is
  /// the exact replicated header length; the supplied virtio `hdr_len`
  /// field is only a hint unless GUEST_HDRLEN was negotiated, so correct
  /// operation never relies on it. UDP_L4 is family-neutral on the wire:
  /// HOST_USO is the one transmit feature for both IP families, while the
  /// ECN modifier is defined only for TCP and makes a UDP request malformed.
  static func transmitHeaderLength(
    frame: [UInt8], gsoType: UInt8, checksumStart: UInt16, checksumOffset: UInt16,
    acceptedFeatures: UInt64
  ) -> UInt16? {
    let base = gsoType & 0x7f
    guard base == 1 || base == 4 || base == 5,
      acceptedFeatures & 1 != 0,
      let parsed = parse(frame), frame.count > parsed.headerBytes,
      parsed.headerBytes <= Int(UInt16.max),
      Int(checksumStart) == parsed.transport
    else { return nil }

    if base == 5 {
      guard gsoType & 0x80 == 0,
        acceptedFeatures & (1 << VirtioNet.hostUsoFeature) != 0,
        parsed.transportProtocol == 17, checksumOffset == 6
      else { return nil }
    } else {
      let needed = base == 1 ? UInt64(1 << 11) : UInt64(1 << 12)
      guard acceptedFeatures & needed != 0,
        parsed.transportProtocol == 6,
        parsed.version == (base == 1 ? 4 : 6), checksumOffset == 16
      else { return nil }
      if gsoType & 0x80 != 0,
        acceptedFeatures & (1 << VirtioNet.hostEcnFeature) == 0
      { return nil }
    }
    return UInt16(parsed.headerBytes)
  }

  /// Where the headers of a large packet lie, nil for a packet that is not
  /// TCP or UDP over IPv4 or IPv6 over Ethernet described the way
  /// `NetRxPacket` says. The prototype packet's own IP and UDP length
  /// fields are deliberately not enforced for a superframe: segmentation
  /// metadata, not those fields, decides its wire meaning. This matters to
  /// UDP in particular because a UDP_GRO superframe may carry more payload
  /// than one sixteen-bit UDP length can name.
  private static func layout(_ packet: NetRxPacket) -> Layout? {
    let frame = packet.frame
    let header = Int(packet.headerLength)
    guard packet.large, frame.count > header, let parsed = parse(frame),
      header == parsed.headerBytes, frame.count <= largeLimit(parsed),
      frame.count - header > Int(packet.segmentSize),
      Int(packet.checksumStart) == parsed.transport,
      packet.checksumOffset == (parsed.transportProtocol == 6 ? 16 : 6)
    else { return nil }
    return parsed
  }

  static func valid(_ packet: NetRxPacket, version expected: UInt8? = nil) -> Bool {
    guard let parsed = layout(packet) else { return false }
    return expected == nil || parsed.version == expected
  }

  /// The IP version of a valid large packet: 4 or 6.
  static func version(_ packet: NetRxPacket) -> UInt8? { layout(packet)?.version }

  /// The transport protocol of a valid large packet: 6 for TCP or 17 for
  /// UDP. UDP_L4 has no IP-family bits of its own, so receive admission
  /// must use this frame-byte evidence rather than the metadata byte.
  static func transportProtocol(_ packet: NetRxPacket) -> UInt8? {
    layout(packet)?.transportProtocol
  }

  /// Whether the packet's IP header carries ECT or CE marks. A guest that
  /// did not negotiate the ECN receive offload may not receive such a large
  /// packet whole; the device segments it so the marks survive in every
  /// segment's own IP header.
  static func ecnCapable(_ packet: NetRxPacket) -> Bool {
    guard let parsed = layout(packet), parsed.transportProtocol == 6 else { return false }
    let frame = packet.frame
    if parsed.version == 6 {
      let trafficClass = (frame[parsed.network] & 0x0f) << 4 | frame[parsed.network + 1] >> 4
      return trafficClass & 3 != 0
    }
    return frame[parsed.network + 1] & 3 != 0
  }

  /// Whether a partial checksum's field lies inside the frame.
  static func checksumInside(_ packet: NetRxPacket) -> Bool {
    let start = Int(packet.checksumStart)
    return start < packet.frame.count
      && start + Int(packet.checksumOffset) + 2 <= packet.frame.count
  }

  /// The frame with its transport checksum whole, nil when the packet does
  /// not say where a checksum inside the frame is.
  static func completed(_ packet: NetRxPacket) -> [UInt8]? {
    guard packet.partial else { return packet.frame }
    guard checksumInside(packet) else { return nil }
    let start = Int(packet.checksumStart)
    let at = start + Int(packet.checksumOffset)
    var frame = packet.frame
    // The pseudo-header sum already in the field is part of the sum.
    frame.natSet16(at, natFold(natSum(frame[start...])))
    return frame
  }

  /// The complete UDP datagrams a UDP_L4 superframe stands for. Each
  /// output packet copies the Ethernet, IP, extension and UDP headers,
  /// carries at most `segmentSize` payload bytes and receives its own IP
  /// length, UDP length and whole checksum. No sequence number or flag is
  /// propagated because UDP segmentation replicates independent datagrams;
  /// unlike TCP there is no stream position inside the first header.
  private static func udpFrames(of packet: NetRxPacket, parsed: Layout) -> [[UInt8]]? {
    let frame = packet.frame
    let header = Int(packet.headerLength)
    let size = Int(packet.segmentSize)
    let network = parsed.network
    let transport = parsed.transport
    let version6 = parsed.version == 6
    let pseudo = version6
      ? natSum(frame[(network + 8)..<(network + 40)], 17)
      : natSum(frame[(network + 12)..<(network + 20)], 17)
    let identification = version6 ? 0 : natWord16(frame[...], network + 4)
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
        // Extension headers count in IPv6 payload length with the UDP
        // bytes, while the UDP pseudo-header length is UDP alone.
        out.natSet16(network + 4, UInt16(header - network - 40 + take))
      } else {
        let internet = transport - network
        out.natSet16(network + 2, UInt16(internet + udpLength))
        out.natSet16(
          network + 4, identification &+ UInt16(truncatingIfNeeded: frames.count))
        out.natSet16(network + 10, 0)
        out.natSet16(network + 10, natFold(natSum(out[network..<transport])))
      }
      out.natSet16(transport + 4, UInt16(udpLength))
      out.natSet16(transport + 6, 0)
      let checksum = natFold(natSum(out[transport...], pseudo &+ UInt32(udpLength)))
      // A UDP checksum whose computed value is zero is sent as all ones;
      // zero itself remains the no-checksum spelling.
      out.natSet16(transport + 6, checksum == 0 ? 0xffff : checksum)
      frames.append(out)
      at += take
    }
    return frames
  }

  /// The frames a large packet is on a link without offload, each one
  /// segment with whole checksums; nil for a packet that is not a valid
  /// large packet of `version` when one is named. TCP segments carry the
  /// stream's moved sequence numbers and last-segment flags; UDP segments
  /// are independent datagrams. IPv4 segments carry their own total length,
  /// identification and header checksum; IPv6 segments carry their own
  /// payload length and no header checksum, as IPv6 has none.
  static func frames(of packet: NetRxPacket, version expected: UInt8? = nil) -> [[UInt8]]? {
    guard let parsed = layout(packet), expected == nil || parsed.version == expected
    else { return nil }
    if parsed.transportProtocol == 17 { return udpFrames(of: packet, parsed: parsed) }
    guard parsed.transportProtocol == 6 else { return nil }
    let frame = packet.frame
    let header = Int(packet.headerLength)
    let size = Int(packet.segmentSize)
    let network = parsed.network
    let transport = parsed.transport
    let transportHeader = header - transport
    let sequence = natWord32(frame[...], transport + 4)
    let flags = frame[transport + 13]
    // Addresses and protocol of the pseudo-header; each segment adds its
    // own transport length. IPv4 addresses are the eight bytes at network
    // offset 12, IPv6 addresses the thirty-two at offset 8.
    let version6 = parsed.version == 6
    let pseudo = version6
      ? natSum(frame[(network + 8)..<(network + 40)], 6)
      : natSum(frame[(network + 12)..<(network + 20)], 6)
    let identification = version6 ? 0 : natWord16(frame[...], network + 4)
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
        out.natSet16(network + 4, UInt16(header - network - 40 + take))
      } else {
        let internet = transport - network
        out.natSet16(network + 2, UInt16(internet + transportHeader + take))
        out.natSet16(
          network + 4, identification &+ UInt16(truncatingIfNeeded: frames.count))
        out.natSet16(network + 10, 0)
        out.natSet16(network + 10, natFold(natSum(out[network..<transport])))
      }
      let moved = sequence &+ UInt32(at - header)
      out.natSet16(transport + 4, UInt16(moved >> 16))
      out.natSet16(transport + 6, UInt16(truncatingIfNeeded: moved))
      // The end of the data and the push to the reader belong to the last segment.
      if at + take < frame.count { out[transport + 13] = flags & ~0x09 }
      out.natSet16(transport + 16, 0)
      out.natSet16(
        transport + 16,
        natFold(natSum(out[transport...], pseudo &+ UInt32(transportHeader + take))))
      frames.append(out)
      at += take
    }
    return frames
  }

  /// The header the device writes before a packet (virtio 1.3 §5.1.6.1).
  /// `extended` is the negotiated HASH_REPORT layout: hash evidence follows
  /// the ordinary twelve bytes, with zero report type/value when no enabled
  /// classification applies. The two padding bytes remain zero.
  static func header(
    _ packet: NetRxPacket, buffers: Int, extended: Bool = false, hash: NetRssHash? = nil
  ) -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: extended ? 20 : 12)
    func put(_ at: Int, _ value: UInt16) {
      bytes[at] = UInt8(truncatingIfNeeded: value)
      bytes[at + 1] = UInt8(value >> 8)
    }
    func put32(_ at: Int, _ value: UInt32) {
      for index in 0..<4 { bytes[at + index] = UInt8(truncatingIfNeeded: value >> (index * 8)) }
    }
    if packet.partial {
      bytes[0] = 1
      put(6, packet.checksumStart)
      put(8, packet.checksumOffset)
    }
    if packet.large {
      let udp = transportProtocol(packet) == 17
      let base: UInt8 = udp ? 5 : version(packet) == 6 ? 4 : 1
      bytes[1] = base | (!udp && ecnCapable(packet) ? 0x80 : 0)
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
