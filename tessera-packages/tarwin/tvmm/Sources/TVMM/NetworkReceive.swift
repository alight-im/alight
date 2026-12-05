// What a link hands a virtio-net device for the guest when the driver took
// the receive offloads (virtio 1.3 §5.1.6.4, decision VM-057): a frame whose
// transport checksum the guest is to trust or finish, and a TCP packet
// larger than one segment that the guest takes whole. A device whose driver
// took neither, or whose buffers cannot hold a large packet, makes plain
// frames of such a packet here.

/// What the device can take from the link now.
public struct NetRxOffer: Equatable {
  /// The largest plain frame.
  public var frameBytes: Int
  /// A frame may leave its transport checksum to the guest.
  public var checksum: Bool
  /// The largest TCP packet given whole, zero when none may be.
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
/// TCP/IPv4 or TCP/IPv6 packet of `headerLength` bytes of headers and more
/// payload than one segment of that size; its checksum is then always left
/// partial.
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
    guard base == 1 || base == 4 else { return nil }
    return NetSegmenter.frames(
      of: NetRxPacket(
        frame: frame, checksumStart: checksumStart, checksumOffset: checksumOffset,
        headerLength: headerLength, segmentSize: segmentSize),
      version: base == 1 ? 4 : 6)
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

  /// The exact Ethernet/IP/TCP header shape of a large packet. `network` is
  /// where the IP header starts after every VLAN or provider tag;
  /// `transport` is where TCP starts after any length-encoded IPv6
  /// extension headers.
  private struct Layout {
    var network: Int
    var transport: Int
    var transportHeaderBytes: Int
    var version: UInt8
    var headerBytes: Int { transport + transportHeaderBytes }
  }

  private static func word(_ frame: [UInt8], _ at: Int) -> UInt16? {
    guard at >= 0, at + 1 < frame.count else { return nil }
    return UInt16(frame[at]) << 8 | UInt16(frame[at + 1])
  }

  /// Locate TCP in one Ethernet/IPv4/IPv6 frame. VLAN and provider tags
  /// move the network header by their own bytes; length-encoded IPv6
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
    if type == 0x0800 {
      guard network + 20 <= frame.count, frame[network] >> 4 == 4,
        let fragment = word(frame, network + 6), frame[network + 9] == 6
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
    return Layout(
      network: network, transport: transport, transportHeaderBytes: tcpHeader,
      version: version)
  }

  private static func largeLimit(_ layout: Layout) -> Int {
    layout.version == 6
      ? layout.network + 40 + 65_535
      : layout.network + 65_535
  }

  /// Where the headers of a large packet lie, nil for a packet that is not
  /// TCP over IPv4 or IPv6 over Ethernet described the way `NetRxPacket`
  /// says. The prototype packet's own IP length field is deliberately not
  /// enforced for a superframe: segmentation metadata, not that field,
  /// decides its wire meaning.
  private static func layout(_ packet: NetRxPacket) -> Layout? {
    let frame = packet.frame
    let header = Int(packet.headerLength)
    guard packet.large, frame.count > header, let parsed = parse(frame),
      header == parsed.headerBytes, frame.count <= largeLimit(parsed),
      Int(packet.checksumStart) == parsed.transport, packet.checksumOffset == 16
    else { return nil }
    return parsed
  }

  static func valid(_ packet: NetRxPacket, version expected: UInt8? = nil) -> Bool {
    guard let parsed = layout(packet) else { return false }
    return expected == nil || parsed.version == expected
  }

  /// The IP version of a valid large packet: 4 or 6.
  static func version(_ packet: NetRxPacket) -> UInt8? { layout(packet)?.version }

  /// Whether the packet's IP header carries ECT or CE marks. A guest that
  /// did not negotiate the ECN receive offload may not receive such a large
  /// packet whole; the device segments it so the marks survive in every
  /// segment's own IP header.
  static func ecnCapable(_ packet: NetRxPacket) -> Bool {
    guard let parsed = layout(packet) else { return false }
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

  /// The frames a large packet is on a link without offload, each one
  /// segment with whole checksums; nil for a packet that is not a valid
  /// large packet of `version` when one is named. IPv4 segments carry
  /// their own total length, identification and header checksum; IPv6
  /// segments carry their own payload length and no header checksum, as
  /// IPv6 has none.
  static func frames(of packet: NetRxPacket, version expected: UInt8? = nil) -> [[UInt8]]? {
    guard let parsed = layout(packet), expected == nil || parsed.version == expected
    else { return nil }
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
  static func header(_ packet: NetRxPacket, buffers: Int) -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: 12)
    func put(_ at: Int, _ value: UInt16) {
      bytes[at] = UInt8(truncatingIfNeeded: value)
      bytes[at + 1] = UInt8(value >> 8)
    }
    if packet.partial {
      bytes[0] = 1
      put(6, packet.checksumStart)
      put(8, packet.checksumOffset)
    }
    if packet.large {
      bytes[1] = (version(packet) == 6 ? 4 : 1) | (ecnCapable(packet) ? 0x80 : 0)
      put(2, packet.headerLength)
      put(4, packet.segmentSize)
    }
    put(10, UInt16(buffers))
    return bytes
  }
}
