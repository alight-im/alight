public struct SackBlock: Equatable {
  public let left: UInt32, right: UInt32
  public init?(left: UInt32, right: UInt32) {
    let span = right &- left
    guard span != 0, span < (1 << 31) else { return nil }
    self.left = left
    self.right = right
  }
}
public struct TcpOptions {
  public fileprivate(set) var mss: UInt16?, scale: UInt8?, sackPermitted = false,
    sacks: [SackBlock] = []
  public fileprivate(set) var timestamp: UInt32?, timestampEcho: UInt32?
  /// RFC 7413 Fast Open option (kind 34). A request is the empty-cookie
  /// form; a nonempty cookie is 4...16 bytes. Invalid lengths and non-SYN
  /// occurrences are ignored as the RFC requires.
  public fileprivate(set) var fastOpenCookieRequest = false
  public fileprivate(set) var fastOpenCookie: [UInt8]?
  /// Multipath options (kind 30) as (subtype, body) pairs in wire order.
  /// Bodies start at the subtype octet itself — exactly what the per-subtype
  /// decoders (MpCapable.decode, MpJoin.decode, DssOption.decode) consume.
  public fileprivate(set) var multipath: [(subtype: UInt8, body: ArraySlice<UInt8>)] = []
  /// RFC 9768 Accurate ECN byte-counter option (kinds 172/174), first
  /// occurrence only: later repetitions carry nothing the first does not.
  public fileprivate(set) var accEcn: AccEcnOption?
}
public struct TcpSegment {
  public let family: IpFamily, source: [UInt8], destination: [UInt8], sourcePort: UInt16,
    destinationPort: UInt16
  public let sequence: UInt32, ack: UInt32, flags: UInt8, window: UInt16, options: TcpOptions
  public let payload: ArraySlice<UInt8>
  /// IP-ECN field of the enclosing packet and the AE flag (TCP header byte
  /// 12, low bit — RFC 9768). flags already carries CWR/ECE in 0x80/0x40.
  public let ecn: IpEcn
  public let ae: Bool
  /// How many wire segments this one stands for: more than one only for a
  /// receive-coalesced train (§21.4), which is acknowledged as the run of
  /// segments the peer sent.
  public var coalescedSegments: Int = 1
}
private func tcpLong(_ b: [UInt8], _ at: Int) -> UInt32 { word(b, at) << 16 | word(b, at + 2) }
/// Complete IP packet, without Ethernet. No checksum-offload exemption:
/// fragments require earlier reassembly, while IPv4 options and the
/// supported IPv6 extension-header chain are validated and skipped here.
/// `checksumValidated` is the driver's receive-offload report (Tarwin §21.4
/// checksum bit): when the hardware already proved the TCP checksum, the
/// software verification step is the work the offload exists to save and is
/// skipped. Everything structural — header shape, length consistency, option
/// layout — is verified exactly as before; the IPv4 header checksum is not
/// part of the offload report and is always verified.
public func tcpSegment(_ b: [UInt8], checksumValidated: Bool = false) -> TcpSegment? {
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
  var opt = TcpOptions()
  var at = ip + 20
  while at < ip + header {
    let kind = b[at]
    if kind == 0 {
      guard b[at..<ip + header].allSatisfy({ $0 == 0 }) else { return nil }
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
      guard n >= 10, n % 8 == 2, !syn, flags & 16 != 0, opt.sacks.isEmpty else { return nil }
      for i in stride(from: at + 2, to: at + n, by: 8) {
        guard let s = SackBlock(left: tcpLong(b, i), right: tcpLong(b, i + 4)) else { return nil }
        opt.sacks.append(s)
      }
    case 8:
      guard n == 10, opt.timestamp == nil else { return nil }
      opt.timestamp = tcpLong(b, at + 2)
      opt.timestampEcho = tcpLong(b, at + 6)
    case 30:
      // RFC 8684: subtype is the high nibble of the first body octet.
      guard n >= 3 else { return nil }
      opt.multipath.append((b[at + 2] >> 4, b[at + 2..<at + n]))
    case 172, 174:
      if opt.accEcn == nil,
        let parsed = decodeAccEcnOption(kind: kind, body: b[at + 2..<at + n])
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
          opt.fastOpenCookie = Array(b[at + 2..<at + n])
        }
      }
    default: break
    }
    at += n
  }
  return TcpSegment(
    family: family, source: Array(b[start..<start + width]),
    destination: Array(b[start + width..<start + 2 * width]),
    sourcePort: UInt16(word(b, ip)), destinationPort: UInt16(word(b, ip + 2)),
    sequence: tcpLong(b, ip + 4), ack: tcpLong(b, ip + 8),
    flags: flags, window: UInt16(word(b, ip + 14)), options: opt, payload: b[ip + header..<end],
    ecn: ecn, ae: ae)
}
