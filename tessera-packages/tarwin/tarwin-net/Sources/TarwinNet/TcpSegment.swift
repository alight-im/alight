public struct SackBlock: Equatable {
  public let left: UInt32, right: UInt32
  /// A block the segment parser already validated.
  fileprivate init(parsedLeft left: UInt32, right: UInt32) {
    self.left = left
    self.right = right
  }
  public init?(left: UInt32, right: UInt32) {
    let span = right &- left
    guard span != 0, span < (1 << 31) else { return nil }
    self.left = left
    self.right = right
  }
}

/// A byte range of the packet a parsed segment came from.
public struct PacketRange: Equatable, Sendable {
  public let offset: Int
  public let count: Int
}

/// One multipath option (kind 30) of a parsed segment: its subtype and the
/// range of its body, which starts at the subtype octet itself — exactly
/// what the per-subtype decoders consume.
public struct TcpMultipathOption: Equatable, Sendable {
  public let subtype: UInt8
  public let body: PacketRange
}

/// The options of a parsed segment, held inline. Variable-length options
/// are ranges of the packet, never copies.
public struct TcpWireOptions {
  /// A 40-byte option area holds at most four SACK blocks and thirteen
  /// minimal multipath options.
  public static var sackLimit: Int { 4 }
  public static var multipathLimit: Int { 13 }

  public fileprivate(set) var mss: UInt16?, scale: UInt8?, sackPermitted = false
  public fileprivate(set) var sackCount = 0
  fileprivate var sacks = InlineArray<4, UInt64>(repeating: 0)
  public fileprivate(set) var timestamp: UInt32?, timestampEcho: UInt32?
  /// RFC 7413 Fast Open option (kind 34). A request is the empty-cookie
  /// form; a nonempty cookie is 4...16 bytes. Invalid lengths and non-SYN
  /// occurrences are ignored as the RFC requires.
  public fileprivate(set) var fastOpenCookieRequest = false
  public fileprivate(set) var fastOpenCookie: PacketRange?
  public fileprivate(set) var multipathCount = 0
  fileprivate var multipath = InlineArray<13, UInt32>(repeating: 0)
  /// Where the TCP header starts in the packet; multipath bodies are held
  /// relative to it.
  fileprivate var header = 0
  /// RFC 9768 Accurate ECN byte-counter option (kinds 172/174), first
  /// occurrence only: later repetitions carry nothing the first does not.
  public fileprivate(set) var accEcn: AccEcnOption?

  /// SACK block `index` in wire order.
  public func sack(_ index: Int) -> SackBlock {
    precondition(index >= 0 && index < sackCount, "SACK index out of range")
    return SackBlock(
      parsedLeft: UInt32(truncatingIfNeeded: sacks[index] >> 32),
      right: UInt32(truncatingIfNeeded: sacks[index]))
  }

  /// Multipath option `index` in wire order.
  public func multipathOption(_ index: Int) -> TcpMultipathOption {
    precondition(index >= 0 && index < multipathCount, "multipath index out of range")
    let packed = multipath[index]
    return TcpMultipathOption(
      subtype: UInt8(truncatingIfNeeded: packed >> 24),
      body: PacketRange(offset: header + Int(packed & 0xff), count: Int((packed >> 16) & 0xff)))
  }
}

/// A parsed TCP segment: every field by value, the payload as a range of
/// the packet it was parsed from.
public struct TcpWireSegment {
  public let family: IpFamily, source: NetAddress, destination: NetAddress
  public let sourcePort: UInt16, destinationPort: UInt16
  public let sequence: UInt32, ack: UInt32, flags: UInt8, window: UInt16
  public let options: TcpWireOptions
  public let payload: PacketRange
  /// IP-ECN field of the enclosing packet and the AE flag (TCP header byte
  /// 12, low bit — RFC 9768). flags already carries CWR/ECE in 0x80/0x40.
  public let ecn: IpEcn
  public let ae: Bool
}

/// Complete IP packet, without Ethernet. No checksum-offload exemption:
/// fragments require earlier reassembly, while IPv4 options and the
/// supported IPv6 extension-header chain are validated and skipped here.
/// `checksumValidated` is the driver's receive-offload report (Tarwin §21.4
/// checksum bit): when the hardware already proved the TCP checksum, the
/// software verification step is the work the offload exists to save and is
/// skipped. Everything structural — header shape, length consistency, option
/// layout — is verified exactly as before; the IPv4 header checksum is not
/// part of the offload report and is always verified.
public func parseTcpSegment(_ b: PacketBytes, checksumValidated: Bool = false) -> TcpWireSegment? {
  guard !b.isEmpty else { return nil }
  let start: Int
  let ip: Int
  let end: Int
  let width: Int
  let family: IpFamily
  if b[0] >> 4 == 4 {
    guard case .unfragmented(let headerLength, let totalLength) = parseIpv4Packet(b), b[9] == 6
    else { return nil }
    ip = headerLength
    end = totalLength
    start = 12
    width = 4
    family = .v4
  } else if b[0] >> 4 == 6 {
    guard case .transport(let proto, let offset, let payloadEnd) = parseIpv6Chain(b),
      proto == 6
    else { return nil }
    ip = offset
    end = payloadEnd
    start = 8
    width = 16
    family = .v6
  } else {
    return nil
  }
  guard end <= b.count, end >= ip + 20 else { return nil }
  let header = Int(b[ip + 12] >> 4) * 4
  let flags = b[ip + 13]
  guard header >= 20, header <= end - ip else { return nil }
  var sum = sumBytes(b, start, width * 2, 0) + UInt32(end - ip) + 6
  sum = (sum & 0xffff) + (sum >> 16)
  guard checksumValidated || sumBytes(b, ip, end - ip, sum) == 0xffff else { return nil }
  let ae = b[ip + 12] & 1 != 0
  let ecn = ipEcn(b) ?? .notEct
  let syn = flags & 2 != 0
  var opt = TcpWireOptions()
  opt.header = ip
  var at = ip + 20
  while at < ip + header {
    let kind = b[at]
    if kind == 0 {
      guard b.isZero(at, ip + header - at) else { return nil }
      break
    }
    if kind == 1 {
      at += 1
      continue
    }
    guard at + 2 <= ip + header else { return nil }
    let n = Int(b[at + 1])
    guard n >= 2, at + n <= ip + header else { return nil }
    switch kind {
    case 2:
      guard n == 4 else { return nil }
      if syn {
        guard opt.mss == nil, word(b, at + 2) > 0 else { return nil }
        opt.mss = UInt16(word(b, at + 2))
      }
    case 3:
      guard n == 3 else { return nil }
      if syn {
        guard opt.scale == nil else { return nil }
        opt.scale = min(14, b[at + 2])
      }
    case 4:
      guard n == 2 else { return nil }
      if syn {
        guard !opt.sackPermitted else { return nil }
        opt.sackPermitted = true
      }
    case 5:
      // The length rule admits one to four blocks: n is at most 34.
      guard n >= 10, n % 8 == 2, !syn, flags & 16 != 0, opt.sackCount == 0 else { return nil }
      var i = at + 2
      while i < at + n {
        guard let s = SackBlock(left: long(b, i), right: long(b, i + 4)),
          opt.sackCount < TcpWireOptions.sackLimit
        else { return nil }
        opt.sacks[opt.sackCount] = UInt64(s.left) << 32 | UInt64(s.right)
        opt.sackCount += 1
        i += 8
      }
    case 8:
      guard n == 10, opt.timestamp == nil else { return nil }
      opt.timestamp = long(b, at + 2)
      opt.timestampEcho = long(b, at + 6)
    case 30:
      // RFC 8684: subtype is the high nibble of the first body octet.
      guard n >= 3, opt.multipathCount < TcpWireOptions.multipathLimit else { return nil }
      // A body starts within the 60-byte TCP header and is shorter than
      // one option, so each field packs into eight bits without loss.
      opt.multipath[opt.multipathCount] =
        UInt32(b[at + 2] >> 4) << 24 | UInt32(n - 2) << 16 | UInt32(at + 2 - ip)
      opt.multipathCount += 1
    case 172, 174:
      if opt.accEcn == nil,
        let body = b.slice(at + 2, n - 2), let parsed = decodeAccEcnOption(kind: kind, body: body)
      {
        opt.accEcn = parsed
      }
    case 34:
      if syn {
        if n == 2 {
          if !opt.fastOpenCookieRequest, opt.fastOpenCookie == nil {
            opt.fastOpenCookieRequest = true
          }
        } else if n >= 6, n <= 18, n % 2 == 0, opt.fastOpenCookie == nil,
          !opt.fastOpenCookieRequest
        {
          opt.fastOpenCookie = PacketRange(offset: at + 2, count: n - 2)
        }
      }
    default: break
    }
    at += n
  }
  guard let source = NetAddress(b, at: start, family: family),
    let destination = NetAddress(b, at: start + width, family: family)
  else { return nil }
  return TcpWireSegment(
    family: family, source: source, destination: destination,
    sourcePort: UInt16(word(b, ip)), destinationPort: UInt16(word(b, ip + 2)),
    sequence: long(b, ip + 4), ack: long(b, ip + 8),
    flags: flags, window: UInt16(word(b, ip + 14)), options: opt,
    payload: PacketRange(offset: ip + header, count: end - ip - header), ecn: ecn, ae: ae)
}

/// A segment as a connection takes it: the parsed segment with the packet it
/// was parsed from, so the payload and the bodies of its options are read
/// where they arrived. A view like `PacketBytes`: whoever made it keeps the
/// packet alive and unchanged while it is in use.
public struct TcpArrival {
  public let segment: TcpWireSegment
  /// The payload, where it lies in the packet.
  public let payload: PacketBytes
  /// How many wire segments this one stands for: more than one only for a
  /// receive-coalesced train (§21.4), which is acknowledged as the run of
  /// segments the peer sent.
  public var coalescedSegments: Int
  private let packet: PacketBytes

  /// Nil when `segment` names bytes outside `packet`, which a segment parsed
  /// from another packet does.
  public init?(_ segment: TcpWireSegment, of packet: PacketBytes, coalescedSegments: Int = 1) {
    guard let payload = packet.slice(segment.payload.offset, segment.payload.count) else {
      return nil
    }
    var index = 0
    while index < segment.options.multipathCount {
      let body = segment.options.multipathOption(index).body
      guard packet.slice(body.offset, body.count) != nil else { return nil }
      index += 1
    }
    if let cookie = segment.options.fastOpenCookie {
      guard packet.slice(cookie.offset, cookie.count) != nil else { return nil }
    }
    self.segment = segment
    self.packet = packet
    self.payload = payload
    self.coalescedSegments = coalescedSegments
  }

  public var sequence: UInt32 { segment.sequence }
  public var ack: UInt32 { segment.ack }
  public var flags: UInt8 { segment.flags }
  public var window: UInt16 { segment.window }
  public var options: TcpWireOptions { segment.options }
  public var ecn: IpEcn { segment.ecn }
  public var ae: Bool { segment.ae }

  /// The body of multipath option `index`, from its subtype octet on.
  public func multipathBody(_ index: Int) -> PacketBytes {
    let body = segment.options.multipathOption(index).body
    // Invariant: `init` proved every body lies inside the packet.
    return packet.slice(body.offset, body.count)!
  }

  /// The body of the first multipath option of `subtype`; nil when the
  /// segment carries none.
  public func multipath(_ subtype: UInt8) -> PacketBytes? {
    var index = 0
    while index < segment.options.multipathCount {
      if segment.options.multipathOption(index).subtype == subtype { return multipathBody(index) }
      index += 1
    }
    return nil
  }

  /// The Fast Open cookie the segment carries, if any.
  public var fastOpenCookie: PacketBytes? {
    guard let cookie = segment.options.fastOpenCookie else { return nil }
    // Invariant: `init` proved the cookie lies inside the packet.
    return packet.slice(cookie.offset, cookie.count)!
  }
}
