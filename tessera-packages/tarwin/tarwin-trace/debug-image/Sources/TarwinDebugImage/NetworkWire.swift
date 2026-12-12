// §28.5 network-debug transport wire formats. The stub's polled network
// endpoint speaks Ethernet/IPv4/TCP directly while the rest of the kernel is
// stopped; these are the canonical fixed header readers and writers its TCP
// endpoint uses. Everything is bounds checked before a field is trusted and
// everything emitted is checksummed before publication. No allocation and no
// network-stack state is involved.

@inlinable @inline(__always)
func debugNet16(_ get: (UInt64) -> UInt8, _ at: UInt64) -> UInt16 {
  UInt16(get(at)) << 8 | UInt16(get(at + 1))
}

@inlinable @inline(__always)
func debugNet32(_ get: (UInt64) -> UInt8, _ at: UInt64) -> UInt32 {
  UInt32(get(at)) << 24 | UInt32(get(at + 1)) << 16 | UInt32(get(at + 2)) << 8
    | UInt32(get(at + 3))
}

@inlinable @inline(__always)
func debugPut16(_ value: UInt16, _ at: UInt64, _ put: (UInt64, UInt8) -> Void) {
  put(at, UInt8(value >> 8))
  put(at + 1, UInt8(value & 0xff))
}

@inlinable @inline(__always)
func debugPut32(_ value: UInt32, _ at: UInt64, _ put: (UInt64, UInt8) -> Void) {
  put(at, UInt8(value >> 24))
  put(at + 1, UInt8((value >> 16) & 0xff))
  put(at + 2, UInt8((value >> 8) & 0xff))
  put(at + 3, UInt8(value & 0xff))
}

/// A 48-bit Ethernet address. Byte zero of the wire spelling is bits 40–47,
/// so the integer's low bits are the address's last byte.
public typealias DebugMacAddress = UInt64

@inlinable @inline(__always)
public func debugMacByte(_ address: DebugMacAddress, _ index: UInt64) -> UInt8 {
  index < 6 ? UInt8((address >> ((5 - index) * 8)) & 0xff) : 0
}

@inlinable @inline(__always)
func debugMac(_ get: (UInt64) -> UInt8, _ at: UInt64) -> DebugMacAddress {
  var address: UInt64 = 0
  var index: UInt64 = 0
  while index < 6 {
    address |= UInt64(get(at + index)) << ((5 - index) * 8)
    index += 1
  }
  return address
}

@inlinable @inline(__always)
func debugPutMac(_ address: DebugMacAddress, _ at: UInt64, _ put: (UInt64, UInt8) -> Void) {
  var index: UInt64 = 0
  while index < 6 {
    put(at + index, debugMacByte(address, index))
    index += 1
  }
}

public enum DebugEtherType {
  public static let ipv4: UInt16 = 0x0800
  public static let arp: UInt16 = 0x0806
}

public enum DebugNetworkLayout {
  public static let ethernetHeaderBytes: UInt64 = 14
  public static let arpPacketBytes: UInt64 = 28
  public static let ipv4HeaderBytes: UInt64 = 20
  public static let tcpHeaderBytes: UInt64 = 20
  public static let maximumFrameBytes: UInt64 = 1514
}

public struct DebugEthernetFrame: Sendable, Equatable {
  public let destination: DebugMacAddress
  public let source: DebugMacAddress
  public let etherType: UInt16
  public let payloadOffset: UInt64
  public let payloadBytes: UInt64
}

/// Parse one Ethernet II frame. VLAN tags and length/encapsulation frames are
/// not the debug endpoint's wire and are refused rather than guessed at.
public func parseDebugEthernetFrame(
  length: UInt64, byte: (UInt64) -> UInt8
) -> DebugEthernetFrame? {
  guard length >= DebugNetworkLayout.ethernetHeaderBytes,
    length <= DebugNetworkLayout.maximumFrameBytes
  else { return nil }
  let type = debugNet16(byte, 12)
  guard type == DebugEtherType.ipv4 || type == DebugEtherType.arp else { return nil }
  return DebugEthernetFrame(
    destination: debugMac(byte, 0), source: debugMac(byte, 6), etherType: type,
    payloadOffset: DebugNetworkLayout.ethernetHeaderBytes,
    payloadBytes: length - DebugNetworkLayout.ethernetHeaderBytes)
}

/// Write the 14-byte Ethernet II header.
public func writeDebugEthernetHeader(
  destination: DebugMacAddress, source: DebugMacAddress, etherType: UInt16,
  put: (UInt64, UInt8) -> Void
) {
  debugPutMac(destination, 0, put)
  debugPutMac(source, 6, put)
  debugPut16(etherType, 12, put)
}

public enum DebugArpOperation: UInt16, Sendable {
  case request = 1
  case reply = 2
}

public struct DebugArpPacket: Sendable, Equatable {
  public let operation: DebugArpOperation
  public let senderMAC: DebugMacAddress
  public let senderIPv4: UInt32
  public let targetMAC: DebugMacAddress
  public let targetIPv4: UInt32
}

/// Parse the one ARP packet shape an Ethernet/IPv4 endpoint answers. A wrong
/// hardware/protocol shape or a truncated packet is not an ARP message here;
/// Ethernet padding after the fixed packet is ignored.
public func parseDebugArpPacket(
  length: UInt64, byte: (UInt64) -> UInt8
) -> DebugArpPacket? {
  // Ethernet pads short frames to its minimum payload size; bytes beyond
  // the fixed ARP packet are link padding, not part of the message.
  guard length >= DebugNetworkLayout.arpPacketBytes,
    debugNet16(byte, 0) == 1,
    debugNet16(byte, 2) == DebugEtherType.ipv4,
    byte(4) == 6, byte(5) == 4,
    let operation = DebugArpOperation(rawValue: debugNet16(byte, 6))
  else { return nil }
  return DebugArpPacket(
    operation: operation, senderMAC: debugMac(byte, 8), senderIPv4: debugNet32(byte, 14),
    targetMAC: debugMac(byte, 18), targetIPv4: debugNet32(byte, 24))
}

/// Write the fixed 28-byte Ethernet/IPv4 ARP packet body.
public func writeDebugArpPacket(
  operation: DebugArpOperation, senderMAC: DebugMacAddress, senderIPv4: UInt32,
  targetMAC: DebugMacAddress, targetIPv4: UInt32,
  put: (UInt64, UInt8) -> Void
) {
  debugPut16(1, 0, put)
  debugPut16(DebugEtherType.ipv4, 2, put)
  put(4, 6)
  put(5, 4)
  debugPut16(operation.rawValue, 6, put)
  debugPutMac(senderMAC, 8, put)
  debugPut32(senderIPv4, 14, put)
  debugPutMac(targetMAC, 18, put)
  debugPut32(targetIPv4, 24, put)
}

/// Internet checksum over exactly `bytes` bytes. An odd last byte is the high
/// byte of the final 16-bit word, as RFC 1071 requires.
public func debugInternetChecksum(
  bytes: UInt64, byte: (UInt64) -> UInt8
) -> UInt16 {
  var sum: UInt64 = 0
  var index: UInt64 = 0
  while index + 1 < bytes {
    sum &+= UInt64(debugNet16(byte, index))
    sum = (sum & 0xffff) &+ (sum >> 16)
    index += 2
  }
  if index < bytes {
    sum &+= UInt64(byte(index)) << 8
    sum = (sum & 0xffff) &+ (sum >> 16)
  }
  while sum >> 16 != 0 { sum = (sum & 0xffff) &+ (sum >> 16) }
  return UInt16(~sum & 0xffff)
}

public struct DebugIPv4Packet: Sendable, Equatable {
  public let source: UInt32
  public let destination: UInt32
  public let proto: UInt8
  public let identification: UInt16
  public let timeToLive: UInt8
  public let headerBytes: UInt64
  public let payloadOffset: UInt64
  public let payloadBytes: UInt64
  /// Payload offset of this fragment in the original datagram, in bytes.
  /// A complete unfragmented packet has offset zero.
  public let fragmentOffset: UInt64
  /// Whether the sender states that later fragments follow this one.
  public let moreFragments: Bool

  public var fragmented: Bool { fragmentOffset != 0 || moreFragments }
}

/// Parse one IPv4 packet or fragment in an Ethernet payload. Header options
/// are skipped after the header checksum proves them. Fragment metadata is
/// exposed rather than exposing half a datagram as transport input: the
/// endpoint's fixed reassembly cache is the only consumer allowed to turn
/// these pieces into a complete packet. A nonfinal fragment whose payload is
/// not a multiple of eight bytes cannot occupy the fragment offset grammar
/// and is malformed. DF is accepted only on unfragmented input; setting it on
/// a fragment contradicts the fragmentation evidence itself. The reserved
/// bit must always be zero.
public func parseDebugIPv4Packet(
  length: UInt64, byte: (UInt64) -> UInt8
) -> DebugIPv4Packet? {
  guard length >= DebugNetworkLayout.ipv4HeaderBytes, byte(0) >> 4 == 4 else { return nil }
  let headerBytes = UInt64(byte(0) & 0xf) * 4
  guard headerBytes >= DebugNetworkLayout.ipv4HeaderBytes, headerBytes <= 60,
    length >= headerBytes
  else { return nil }
  let total = UInt64(debugNet16(byte, 2))
  guard total >= headerBytes, total <= length else { return nil }
  let fragmentField = debugNet16(byte, 6)
  guard fragmentField & 0x8000 == 0 else { return nil }
  let moreFragments = fragmentField & 0x2000 != 0
  let fragmentOffset = UInt64(fragmentField & 0x1fff) * 8
  let payloadBytes = total - headerBytes
  if fragmentField & 0x4000 != 0, fragmentOffset != 0 || moreFragments { return nil }
  if moreFragments && (payloadBytes == 0 || payloadBytes & 7 != 0) { return nil }
  guard debugInternetChecksum(bytes: headerBytes, byte: byte) == 0 else { return nil }
  return DebugIPv4Packet(
    source: debugNet32(byte, 12), destination: debugNet32(byte, 16), proto: byte(9),
    identification: debugNet16(byte, 4), timeToLive: byte(8), headerBytes: headerBytes,
    payloadOffset: headerBytes, payloadBytes: payloadBytes,
    fragmentOffset: fragmentOffset, moreFragments: moreFragments)
}

/// Write one fixed-header IPv4 packet with DF set and a correct checksum.
/// The payload must already be present through the same `put` destination;
/// this writer owns only bytes 0..<20.
public func writeDebugIPv4Header(
  source: UInt32, destination: UInt32, proto: UInt8, identification: UInt16,
  timeToLive: UInt8, payloadBytes: UInt64,
  put: (UInt64, UInt8) -> Void
) -> Bool {
  guard payloadBytes <= 65_535 - DebugNetworkLayout.ipv4HeaderBytes else { return false }
  var header = InlineArray<20, UInt8>(repeating: 0)
  header[0] = 0x45
  header[1] = 0
  let total = DebugNetworkLayout.ipv4HeaderBytes + payloadBytes
  header[2] = UInt8(total >> 8)
  header[3] = UInt8(total & 0xff)
  header[4] = UInt8(identification >> 8)
  header[5] = UInt8(identification & 0xff)
  header[6] = 0x40
  header[7] = 0
  header[8] = timeToLive
  header[9] = proto
  header[12] = UInt8(source >> 24)
  header[13] = UInt8((source >> 16) & 0xff)
  header[14] = UInt8((source >> 8) & 0xff)
  header[15] = UInt8(source & 0xff)
  header[16] = UInt8(destination >> 24)
  header[17] = UInt8((destination >> 16) & 0xff)
  header[18] = UInt8((destination >> 8) & 0xff)
  header[19] = UInt8(destination & 0xff)
  let checksum = debugInternetChecksum(bytes: DebugNetworkLayout.ipv4HeaderBytes) {
    header[Int($0)]
  }
  header[10] = UInt8(checksum >> 8)
  header[11] = UInt8(checksum & 0xff)
  var index = 0
  while index < 20 {
    put(UInt64(index), header[index])
    index += 1
  }
  return true
}

public enum DebugTCPFlag {
  public static let fin: UInt8 = 1
  public static let syn: UInt8 = 2
  public static let rst: UInt8 = 4
  public static let psh: UInt8 = 8
  public static let ack: UInt8 = 16
  public static let urg: UInt8 = 32
  /// Explicit Congestion Notification echo. The debug endpoint never
  /// negotiates ECN, so this bit is not connection evidence after a SYN.
  public static let ece: UInt8 = 64
  /// Congestion-window-reduced. It is meaningful only inside an ECN
  /// negotiation this endpoint never makes.
  public static let cwr: UInt8 = 128
}

public struct DebugTCPSegment: Sendable, Equatable {
  public let sourcePort: UInt16
  public let destinationPort: UInt16
  public let sequence: UInt32
  public let acknowledgement: UInt32
  public let flags: UInt8
  public let window: UInt16
  public let urgent: UInt16
  public let headerBytes: UInt64
  public let payloadOffset: UInt64
  public let payloadBytes: UInt64
}

/// TCP's pseudo-header sum, folded but not complemented. `tcpBytes` is the
/// TCP header plus payload length and `byte` reads the TCP header itself.
func debugTCPChecksumSum(
  source: UInt32, destination: UInt32, tcpBytes: UInt64, byte: (UInt64) -> UInt8
) -> UInt64 {
  var sum: UInt64 = 0
  sum &+= UInt64(source >> 16) + UInt64(source & 0xffff)
  sum &+= UInt64(destination >> 16) + UInt64(destination & 0xffff)
  sum &+= UInt64(6) &+ tcpBytes
  var index: UInt64 = 0
  while index + 1 < tcpBytes {
    sum &+= UInt64(debugNet16(byte, index))
    index += 2
  }
  if index < tcpBytes { sum &+= UInt64(byte(index)) << 8 }
  while sum >> 16 != 0 { sum = (sum & 0xffff) &+ (sum >> 16) }
  return sum
}

/// Parse a TCP segment already bounded to its IPv4 payload. The checksum is
/// validated before any field is exposed. Options are skipped, not interpreted:
/// the minimal debug endpoint negotiates no option it depends on. The data
/// offset's low nibble is TCP's reserved bits plus the experimental nonce bit;
/// this endpoint uses neither, so nonzero control evidence there is wire
/// damage rather than another extension to half-read.
public func parseDebugTCPSegment(
  length: UInt64, source: UInt32, destination: UInt32, byte: (UInt64) -> UInt8
) -> DebugTCPSegment? {
  guard length >= DebugNetworkLayout.tcpHeaderBytes else { return nil }
  let headerBytes = UInt64(byte(12) >> 4) * 4
  guard headerBytes >= DebugNetworkLayout.tcpHeaderBytes, headerBytes <= 60,
    length >= headerBytes, byte(12) & 0x0f == 0
  else { return nil }
  let sum = debugTCPChecksumSum(
    source: source, destination: destination, tcpBytes: length, byte: byte)
  guard sum == 0xffff else { return nil }
  return DebugTCPSegment(
    sourcePort: debugNet16(byte, 0), destinationPort: debugNet16(byte, 2),
    sequence: debugNet32(byte, 4), acknowledgement: debugNet32(byte, 8),
    flags: byte(13), window: debugNet16(byte, 14), urgent: debugNet16(byte, 18),
    headerBytes: headerBytes, payloadOffset: headerBytes,
    payloadBytes: length - headerBytes)
}

/// Write a TCP header with no options and its correct checksum. `payload`
/// reads the payload bytes that follow the header; those bytes are included
/// in the checksum without being copied here.
public func writeDebugTCPHeader(
  sourcePort: UInt16, destinationPort: UInt16, sequence: UInt32,
  acknowledgement: UInt32, flags: UInt8, window: UInt16,
  source: UInt32, destination: UInt32,
  payloadBytes: UInt64, payload: (UInt64) -> UInt8,
  put: (UInt64, UInt8) -> Void
) -> Bool {
  guard payloadBytes <= 65_535 - DebugNetworkLayout.ipv4HeaderBytes
    - DebugNetworkLayout.tcpHeaderBytes
  else { return false }
  var header = InlineArray<20, UInt8>(repeating: 0)
  header[0] = UInt8(sourcePort >> 8)
  header[1] = UInt8(sourcePort & 0xff)
  header[2] = UInt8(destinationPort >> 8)
  header[3] = UInt8(destinationPort & 0xff)
  header[4] = UInt8(sequence >> 24)
  header[5] = UInt8((sequence >> 16) & 0xff)
  header[6] = UInt8((sequence >> 8) & 0xff)
  header[7] = UInt8(sequence & 0xff)
  header[8] = UInt8(acknowledgement >> 24)
  header[9] = UInt8((acknowledgement >> 16) & 0xff)
  header[10] = UInt8((acknowledgement >> 8) & 0xff)
  header[11] = UInt8(acknowledgement & 0xff)
  header[12] = UInt8((DebugNetworkLayout.tcpHeaderBytes / 4) << 4)
  header[13] = flags
  header[14] = UInt8(window >> 8)
  header[15] = UInt8(window & 0xff)
  let tcpBytes = DebugNetworkLayout.tcpHeaderBytes + payloadBytes
  let sum = debugTCPChecksumSum(
    source: source, destination: destination, tcpBytes: tcpBytes
  ) { at in
    at < DebugNetworkLayout.tcpHeaderBytes
      ? header[Int(at)] : payload(at - DebugNetworkLayout.tcpHeaderBytes)
  }
  // `debugTCPChecksumSum` folded the packet with a zero checksum. The
  // checksum field is the one's complement of that folded sum.
  // TCP has no "checksum omitted" spelling: when the complement is the
  // negative zero of one's-complement arithmetic, the wire value is all ones.
  let checksum = UInt16(~sum & 0xffff)
  header[16] = UInt8((checksum == 0 ? 0xffff : checksum) >> 8)
  header[17] = UInt8((checksum == 0 ? 0xffff : checksum) & 0xff)
  var index = 0
  while index < 20 {
    put(UInt64(index), header[index])
    index += 1
  }
  return true
}

/// Write the one options-bearing TCP control header this endpoint emits: a
/// SYN+ACK carrying exactly the Maximum Segment Size option. The four-byte
/// option is already word aligned, so the header is 24 bytes with no padding.
/// TCP MSS names data bytes rather than the fixed header or options. No
/// payload is part of this control header, and no other negotiated extension
/// is implied by it.
public func writeDebugTCPSynAckHeader(
  sourcePort: UInt16, destinationPort: UInt16, sequence: UInt32,
  acknowledgement: UInt32, window: UInt16,
  source: UInt32, destination: UInt32, maximumSegmentBytes: UInt16,
  put: (UInt64, UInt8) -> Void
) -> Bool {
  guard maximumSegmentBytes != 0 else { return false }
  var header = InlineArray<24, UInt8>(repeating: 0)
  header[0] = UInt8(sourcePort >> 8)
  header[1] = UInt8(sourcePort & 0xff)
  header[2] = UInt8(destinationPort >> 8)
  header[3] = UInt8(destinationPort & 0xff)
  header[4] = UInt8(sequence >> 24)
  header[5] = UInt8((sequence >> 16) & 0xff)
  header[6] = UInt8((sequence >> 8) & 0xff)
  header[7] = UInt8(sequence & 0xff)
  header[8] = UInt8(acknowledgement >> 24)
  header[9] = UInt8((acknowledgement >> 16) & 0xff)
  header[10] = UInt8((acknowledgement >> 8) & 0xff)
  header[11] = UInt8(acknowledgement & 0xff)
  header[12] = UInt8((24 / 4) << 4)
  header[13] = DebugTCPFlag.syn | DebugTCPFlag.ack
  header[14] = UInt8(window >> 8)
  header[15] = UInt8(window & 0xff)
  header[20] = 2  // Maximum Segment Size
  header[21] = 4
  header[22] = UInt8(maximumSegmentBytes >> 8)
  header[23] = UInt8(maximumSegmentBytes & 0xff)
  let sum = debugTCPChecksumSum(
    source: source, destination: destination, tcpBytes: 24
  ) { header[Int($0)] }
  let checksum = UInt16(~sum & 0xffff)
  header[16] = UInt8((checksum == 0 ? 0xffff : checksum) >> 8)
  header[17] = UInt8((checksum == 0 ? 0xffff : checksum) & 0xff)
  var index = 0
  while index < 24 {
    put(UInt64(index), header[index])
    index += 1
  }
  return true
}

/// An ICMPv4 echo request carried as an IPv4 payload, validated far enough
/// for the stopped-machine endpoint to answer it. `dataBytes` is the count
/// of octets after the eight-byte echo header; the data itself is never
/// interpreted, only returned.
public struct DebugICMPv4EchoRequest: Sendable, Equatable {
  public let identifier: UInt16
  public let sequence: UInt16
  public let dataBytes: UInt64
}

/// Parse an ICMPv4 echo request already bounded to its IPv4 payload. The
/// checksum covers the whole ICMP message and must prove it; only type 8
/// code 0 is echo evidence here. RFC 1122's echo-server rule answers every
/// valid request with its exact data returned, so no payload length beyond
/// the fixed eight header bytes is refused.
public func parseDebugICMPv4EchoRequest(
  length: UInt64, byte: (UInt64) -> UInt8
) -> DebugICMPv4EchoRequest? {
  guard length >= 8, byte(0) == 8, byte(1) == 0 else { return nil }
  guard debugInternetChecksum(bytes: length, byte: byte) == 0 else { return nil }
  return DebugICMPv4EchoRequest(
    identifier: debugNet16(byte, 4), sequence: debugNet16(byte, 6),
    dataBytes: length - 8)
}

/// Write one ICMPv4 echo reply with its correct checksum. `data` reads the
/// exact data octets the request carried; they are returned unchanged as
/// RFC 792 requires. This writer owns bytes 0..<8+dataBytes through the same
/// `put` destination the IPv4 writer shares.
public func writeDebugICMPv4EchoReply(
  identifier: UInt16, sequence: UInt16, dataBytes: UInt64,
  data: (UInt64) -> UInt8, put: (UInt64, UInt8) -> Void
) {
  put(0, 0)  // echo reply
  put(1, 0)  // code
  put(2, 0)
  put(3, 0)
  debugPut16(identifier, 4, put)
  debugPut16(sequence, 6, put)
  var index: UInt64 = 0
  while index < dataBytes {
    put(8 + index, data(index))
    index += 1
  }
  let checksum = debugInternetChecksum(bytes: 8 + dataBytes) { at in
    if at == 0 { return 0 }
    if at == 1 { return 0 }
    if at == 2 || at == 3 { return 0 }
    if at == 4 { return UInt8(identifier >> 8) }
    if at == 5 { return UInt8(identifier & 0xff) }
    if at == 6 { return UInt8(sequence >> 8) }
    if at == 7 { return UInt8(sequence & 0xff) }
    return data(at - 8)
  }
  put(2, UInt8(checksum >> 8))
  put(3, UInt8(checksum & 0xff))
}

/// An ICMPv4 error validated far enough to demultiplex the TCP segment its
/// quote blames. RFC 792 and RFC 1122 put the original IPv4 header and the
/// first sixty-four bits of its payload in the error; for TCP those eight
/// bytes are exactly the port pair and first sequence number. The parser
/// validates the complete outer checksum, the type-specific unused field,
/// the quoted IPv4 header checksum and the quote's minimum extent before any
/// of those fields become connection evidence. It does not validate or use
/// payload beyond the first eight quoted transport bytes because the ICMP
/// grammar does not require more.
public struct DebugICMPv4TCPError: Sendable, Equatable {
  public let type: UInt8
  public let code: UInt8
  /// RFC 1191's next-hop MTU field for destination-unreachable code 4;
  /// every other message carries zero here.
  public let nextHopMTU: UInt16
  public let source: UInt32
  public let destination: UInt32
  public let identification: UInt16
  public let headerBytes: UInt64
  public let typeOfService: UInt8
  public let timeToLive: UInt8
  /// The quoted datagram's raw flags-plus-fragment-offset field.
  public let fragmentField: UInt16
  /// The quoted datagram's whole IPv4 total length, including bytes the
  /// fixed quote does not carry.
  public let totalBytes: UInt64
  public let sourcePort: UInt16
  public let destinationPort: UInt16
  public let sequence: UInt32
}

/// Parse an ICMPv4 error already bounded to its IPv4 payload as evidence
/// about a TCP datagram. Messages with malformed checksums, reserved or
/// inconsistent type/code forms, a damaged quoted IPv4 header or fewer than
/// the required eight quoted transport bytes are not error evidence at all.
/// The TCP endpoint additionally matches the returned tuple, fixed header
/// shape, identification, total length and sequence number with state only it
/// owns.
public func parseDebugICMPv4TCPError(
  length: UInt64, byte: (UInt64) -> UInt8
) -> DebugICMPv4TCPError? {
  guard length >= 8 + DebugNetworkLayout.ipv4HeaderBytes + 8,
    debugInternetChecksum(bytes: length, byte: byte) == 0
  else { return nil }
  let type = byte(0)
  let code = byte(1)
  var nextHopMTU: UInt16 = 0
  switch type {
  case 3:  // destination unreachable
    // RFC 1122 defines codes 0 through 12 and later IANA assignments fill
    // through 15. Codes outside that assigned space are not canonical input.
    guard code <= 15 else { return nil }
    if code == 4 {
      // RFC 1191 puts the next-hop MTU in the low half of the formerly
      // unused field; the high half remains zero.
      guard byte(4) == 0, byte(5) == 0 else { return nil }
      nextHopMTU = debugNet16(byte, 6)
    } else {
      guard byte(4) == 0, byte(5) == 0, byte(6) == 0, byte(7) == 0
      else { return nil }
    }
  case 4:  // source quench, deprecated but still a parseable historical form
    guard code == 0,
      byte(4) == 0, byte(5) == 0, byte(6) == 0, byte(7) == 0
    else { return nil }
  case 11:  // time exceeded
    guard code <= 1,
      byte(4) == 0, byte(5) == 0, byte(6) == 0, byte(7) == 0
    else { return nil }
  case 12:  // parameter problem
    // Byte four is the pointer/meaning byte. It is not interpreted here, but
    // the remaining three bytes are reserved zero in every assigned form.
    guard code <= 2,
      byte(5) == 0, byte(6) == 0, byte(7) == 0
    else { return nil }
  default:
    return nil
  }

  let quoteBase: UInt64 = 8
  guard byte(quoteBase) >> 4 == 4 else { return nil }
  let headerBytes = UInt64(byte(quoteBase) & 0x0f) * 4
  guard headerBytes >= DebugNetworkLayout.ipv4HeaderBytes, headerBytes <= 60,
    length >= quoteBase + headerBytes + 8
  else { return nil }
  let totalBytes = UInt64(debugNet16(byte, quoteBase + 2))
  guard totalBytes >= headerBytes + DebugNetworkLayout.tcpHeaderBytes,
    byte(quoteBase + 9) == 6,
    debugInternetChecksum(bytes: headerBytes, byte: { byte(quoteBase + $0) }) == 0
  else { return nil }
  let tcpQuote = quoteBase + headerBytes
  return DebugICMPv4TCPError(
    type: type, code: code, nextHopMTU: nextHopMTU,
    source: debugNet32(byte, quoteBase + 12),
    destination: debugNet32(byte, quoteBase + 16),
    identification: debugNet16(byte, quoteBase + 4),
    headerBytes: headerBytes, typeOfService: byte(quoteBase + 1),
    timeToLive: byte(quoteBase + 8), fragmentField: debugNet16(byte, quoteBase + 6),
    totalBytes: totalBytes,
    sourcePort: debugNet16(byte, tcpQuote),
    destinationPort: debugNet16(byte, tcpQuote + 2),
    sequence: debugNet32(byte, tcpQuote + 4))
}

/// A UDP/IPv4 datagram validated far enough for the endpoint to know whether
/// it is input to a closed user-datagram port. The stopped-machine debugger
/// itself has no UDP listener; this evidence exists so the endpoint can emit
/// the ICMP refusal the Internet protocol requires rather than leaving every
/// UDP peer to retransmit until its own timeout.
public struct DebugUDPv4Datagram: Sendable, Equatable {
  public let sourcePort: UInt16
  public let destinationPort: UInt16
  public let payloadBytes: UInt64
}

/// UDP's pseudo-header sum, folded but not complemented. `udpBytes` is the
/// UDP header plus payload length and `byte` reads the UDP header itself.
func debugUDPChecksumSum(
  source: UInt32, destination: UInt32, udpBytes: UInt64, byte: (UInt64) -> UInt8
) -> UInt64 {
  var sum: UInt64 = 0
  sum &+= UInt64(source >> 16) + UInt64(source & 0xffff)
  sum &+= UInt64(destination >> 16) + UInt64(destination & 0xffff)
  sum &+= UInt64(17) &+ udpBytes
  var index: UInt64 = 0
  while index + 1 < udpBytes {
    sum &+= UInt64(debugNet16(byte, index))
    index += 2
  }
  if index < udpBytes { sum &+= UInt64(byte(index)) << 8 }
  while sum >> 16 != 0 { sum = (sum & 0xffff) &+ (sum >> 16) }
  return sum
}

/// Parse one UDP datagram already bounded to its IPv4 payload. UDP's length
/// is the whole datagram, not a minimum or a separate padding hint inside the
/// IPv4 payload, so it must equal the IPv4 payload length exactly. IPv4's
/// zero checksum means checksum omission; a nonzero checksum is validated
/// over the pseudo-header, header and data before either port is trusted.
/// Destination port zero is reserved rather than a listener name and is not
/// valid input to this endpoint. A zero source port remains UDP's documented
/// no-source-port form.
public func parseDebugUDPv4Datagram(
  length: UInt64, source: UInt32, destination: UInt32, byte: (UInt64) -> UInt8
) -> DebugUDPv4Datagram? {
  guard length >= 8 else { return nil }
  let udpBytes = UInt64(debugNet16(byte, 4))
  guard udpBytes == length else { return nil }
  let destinationPort = debugNet16(byte, 2)
  guard destinationPort != 0 else { return nil }
  let checksum = debugNet16(byte, 6)
  if checksum != 0 {
    let sum = debugUDPChecksumSum(
      source: source, destination: destination, udpBytes: udpBytes, byte: byte)
    guard sum == 0xffff else { return nil }
  }
  return DebugUDPv4Datagram(
    sourcePort: debugNet16(byte, 0), destinationPort: destinationPort,
    payloadBytes: udpBytes - 8)
}

/// Write one ICMPv4 destination-unreachable message with its correct
/// checksum. RFC 792's quote is the offending IPv4 header and at least the
/// first sixty-four bits of its payload; callers pass the exact bounded quote
/// they proved exists. The four unused bytes are zero. This writer owns bytes
/// 0..<8+quotedBytes through the same `put` destination the IPv4 writer
/// shares.
public func writeDebugICMPv4DestinationUnreachable(
  code: UInt8, quotedBytes: UInt64, quote: (UInt64) -> UInt8,
  put: (UInt64, UInt8) -> Void
) {
  put(0, 3)  // destination unreachable
  put(1, code)
  put(2, 0)
  put(3, 0)
  put(4, 0)
  put(5, 0)
  put(6, 0)
  put(7, 0)
  var index: UInt64 = 0
  while index < quotedBytes {
    put(8 + index, quote(index))
    index += 1
  }
  let checksum = debugInternetChecksum(bytes: 8 + quotedBytes) { at in
    if at == 0 { return 3 }
    if at == 1 { return code }
    if at < 8 { return 0 }
    return quote(at - 8)
  }
  put(2, UInt8(checksum >> 8))
  put(3, UInt8(checksum & 0xff))
}
