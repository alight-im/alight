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
  /// The largest TCP/IPv4 packet given whole, zero when none may be.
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
/// TCP/IPv4 packet of `headerLength` bytes of headers and more payload than
/// one segment of that size; its checksum is then always left partial.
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
  /// unsegmented packet is already one frame; a TCP/IPv4 large-send packet
  /// is divided with corrected IPv4 and TCP headers and whole checksums.
  /// Nil is a description the device accepted but cannot truthfully put on
  /// an Ethernet link, which the link may drop as it may any transmitted
  /// frame after accepting it.
  public func plainFrames() -> [[UInt8]]? {
    guard gsoType != 0 else { return [frame] }
    guard gsoType == 1 else { return nil }
    return NetSegmenter.frames(
      of: NetRxPacket(
        frame: frame, checksumStart: checksumStart, checksumOffset: checksumOffset,
        headerLength: headerLength, segmentSize: segmentSize))
  }
}

enum NetSegmenter {
  /// The largest packet a link may give whole: an IPv4 datagram of the
  /// greatest length behind an Ethernet header with as many as two VLAN tags.
  static let largeLimit = 14 + 8 + 65_535

  /// Where the headers of a large packet lie, nil for a packet that is not
  /// TCP over IPv4 over Ethernet described the way `NetRxPacket` says.
  /// `internetHeader` is where the IPv4 header begins; `internetBytes` is
  /// that header's length.
  private static func layout(
    _ packet: NetRxPacket
  ) -> (internetHeader: Int, internetBytes: Int, transport: Int)? {
    let frame = packet.frame
    let header = Int(packet.headerLength)
    guard packet.large, frame.count > header, frame.count <= largeLimit, header >= 54,
      frame.count >= 14
    else { return nil }
    var internetHeader = 14
    var type = UInt16(frame[12]) << 8 | UInt16(frame[13])
    var tags = 0
    while (type == 0x8100 || type == 0x88a8) && tags < 2 {
      // A tag is its TCI and the encapsulated type before the next header.
      guard frame.count >= internetHeader + 4 else { return nil }
      type = UInt16(frame[internetHeader + 2]) << 8 | UInt16(frame[internetHeader + 3])
      internetHeader += 4
      tags += 1
    }
    guard type == 0x0800, frame.count > internetHeader, frame[internetHeader] >> 4 == 4
    else { return nil }
    let internetBytes = Int(frame[internetHeader] & 15) * 4
    let transport = internetHeader + internetBytes
    guard internetBytes >= 20, frame.count > internetHeader + 9,
      frame[internetHeader + 9] == 6, header >= transport + 20
    else { return nil }
    let offset = Int(frame[transport + 12] >> 4) * 4
    guard offset >= 20, header == transport + offset,
      // Not a fragment: a fragment has no segments of its own.
      (UInt16(frame[internetHeader + 6]) << 8 | UInt16(frame[internetHeader + 7])) & 0x3fff == 0,
      Int(packet.checksumStart) == transport, packet.checksumOffset == 16
    else { return nil }
    return (internetHeader, internetBytes, transport)
  }

  static func valid(_ packet: NetRxPacket) -> Bool { layout(packet) != nil }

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
  /// large packet.
  static func frames(of packet: NetRxPacket) -> [[UInt8]]? {
    guard let (internetHeader, internetBytes, transport) = layout(packet) else { return nil }
    let frame = packet.frame
    let header = Int(packet.headerLength)
    let size = Int(packet.segmentSize)
    let options = header - transport
    let sequence = natWord32(frame[...], transport + 4)
    let identification = natWord16(frame[...], internetHeader + 4)
    let flags = frame[transport + 13]
    // Addresses and protocol of the pseudo-header; each segment adds its length.
    let pseudo = natSum(frame[(internetHeader + 12)..<(internetHeader + 20)], 6)
    var frames: [[UInt8]] = []
    frames.reserveCapacity((frame.count - header + size - 1) / size)
    var at = header
    while at < frame.count {
      let take = min(size, frame.count - at)
      var out: [UInt8] = []
      out.reserveCapacity(header + take)
      out += frame[0..<header]
      out += frame[at..<(at + take)]
      out.natSet16(internetHeader + 2, UInt16(internetBytes + options + take))
      out.natSet16(
        internetHeader + 4, identification &+ UInt16(truncatingIfNeeded: frames.count))
      out.natSet16(internetHeader + 10, 0)
      out.natSet16(
        internetHeader + 10, natFold(natSum(out[internetHeader..<transport])))
      let moved = sequence &+ UInt32(at - header)
      out.natSet16(transport + 4, UInt16(moved >> 16))
      out.natSet16(transport + 6, UInt16(truncatingIfNeeded: moved))
      // The end of the data and the push to the reader belong to the last segment.
      if at + take < frame.count { out[transport + 13] = flags & ~0x09 }
      out.natSet16(transport + 16, 0)
      out.natSet16(
        transport + 16, natFold(natSum(out[transport...], pseudo &+ UInt32(options + take))))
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
      bytes[1] = 1
      put(2, packet.headerLength)
      put(4, packet.segmentSize)
    }
    put(10, UInt16(buffers))
    return bytes
  }
}
