/// The IP version inside one Ethernet II frame.
public enum NetworkIPVersion: Equatable, Sendable {
  case ipv4
  case ipv6
}

/// The transport protocol of one classifiable network flow.
public enum NetworkTransportProtocol: UInt8, Equatable, Sendable {
  case tcp = 6
  case udp = 17
}

/// Why an Ethernet frame has no exact transport-flow classification.
///
/// A refusal is not a verdict that the frame must be dropped. It means only
/// that this mechanism cannot prove the TCP/UDP tuple receive-side scaling
/// hardware uses. Composition decides whether such input remains on its
/// hardware arrival lane, is validated by the network stack or is refused
/// as malformed input.
public enum NetworkFrameParseRefusal: Error, Equatable, Sendable {
  /// Bytes ended before a header or length field that classification needs.
  case truncated
  /// The final Ethernet type is neither IPv4 nor IPv6.
  case unsupportedEtherType(UInt16)
  /// The IPv4 base header, length or header shape is contradictory.
  case invalidIPv4Header
  /// The IPv4 header checksum does not verify.
  case invalidIPv4Checksum
  /// The packet is a fragment, so this frame is not a whole transport
  /// datagram and its first four transport bytes are not flow evidence.
  case fragmentedIP
  /// The IPv6 base header or payload extent is contradictory. Zero-length
  /// jumbogram form is outside Tarwin's non-jumbogram interface contract.
  case invalidIPv6Header
  /// An IPv6 extension header is truncated, extends beyond the payload or
  /// has impossible chain ordering.
  case invalidIPv6Chain
  /// The protocol after the IP headers is neither TCP nor UDP.
  case unsupportedTransportProtocol(UInt8)
  /// The TCP/UDP header shape or UDP length is contradictory.
  case invalidTransportHeader
  /// The transport checksum does not verify, or an IPv6 UDP datagram has
  /// the prohibited zero checksum.
  case invalidTransportChecksum
}

/// Where one Ethernet II frame's network and transport evidence lies.
///
/// The layout is a proof result, not a mutable interpretation. VLAN and
/// provider tags are consumed in wire order until the encapsulated type,
/// so `networkOffset` is exact for tagged and untagged frames. `networkBytes`
/// is the IP packet's own length, not the Ethernet frame length: Ethernet
/// padding after that packet remains outside the layout and is counted by
/// `trailingBytes`. The flow tuple is in network byte order and is directly
/// consumable by `NetworkReceiveScaling`.
///
/// Validation is structural and cryptographic only as far as the wire
/// checksums classify one received frame. It is not network-stack admission:
/// option semantics, fragmentation reassembly, source-address policy and
/// endpoint demux remain TarwinNet responsibilities. This boundary exists so
/// every bus driver does not write a slightly different IPv4/IPv6/VLAN
/// parser when it verifies hardware steering or reproduces RSS in software.
public struct NetworkFrameLayout: Equatable, Sendable {
  /// Bytes of Ethernet header through the final EtherType, including every
  /// VLAN/provider tag that was consumed.
  public let ethernetHeaderBytes: Int
  /// Number of four-byte VLAN/provider tags before the final EtherType.
  public let vlanTagCount: Int
  /// Offset of the first byte of the IPv4 or IPv6 header.
  public let networkOffset: Int
  /// Bytes of the complete IP packet, excluding Ethernet padding after it.
  public let networkBytes: Int
  /// Offset of the first TCP or UDP byte.
  public let transportOffset: Int
  /// Bytes from the first TCP/UDP byte through the end of the IP packet.
  public let transportBytes: Int
  /// Bytes of the TCP or UDP header itself, after its variable-length
  /// shape has been validated. UDP is always eight; TCP is its data-offset
  /// length.
  public let transportHeaderBytes: Int
  public let networkProtocol: NetworkIPVersion
  public let transportProtocol: NetworkTransportProtocol
  /// Source address, destination address and ports in wire order.
  public let flow: NetworkReceiveFlow

  /// Frame bytes after the IP packet. Ethernet minimum-frame padding is
  /// ordinary evidence here; it was never part of the classified packet.
  public var trailingBytes: Int { ethernetFrameBytes - networkOffset - networkBytes }

  /// Bytes of the Ethernet frame this layout was parsed from.
  public let ethernetFrameBytes: Int

  /// Offset of the checksum field inside the TCP or UDP header.
  public var transportChecksumOffset: Int {
    switch transportProtocol {
    case .tcp: return 16
    case .udp: return 6
    }
  }

  /// Offset of the checksum field in the Ethernet frame bytes. Hardware
  /// checksum completion interfaces commonly split this into the transport
  /// start (`transportOffset`) and this relative position.
  public var transportChecksumPosition: Int {
    transportOffset + transportChecksumOffset
  }

  /// Parse one complete Ethernet II frame.
  ///
  /// TCP and UDP checksums are validated unless
  /// `transportChecksumValidated` is true. That parameter is meaningful only
  /// when the interface's receive completion has already reported the exact
  /// checksum-validation offload for this frame; it never relaxes header,
  /// length, fragmentation or IPv6 zero-checksum structure. IPv4 header
  /// checksums are always validated because the offload bit does not carry
  /// that fact separately.
  public static func parse(
    _ bytes: [UInt8], transportChecksumValidated: Bool = false
  ) -> Result<Self, NetworkFrameParseRefusal> {
    guard bytes.count >= 14 else { return .failure(.truncated) }
    var type = word(bytes, 12)
    var networkOffset = 14
    var vlanTagCount = 0
    while type == 0x8100 || type == 0x88a8 || type == 0x9100 {
      // A tag is TCI plus the encapsulated EtherType. Because every tag
      // consumes bytes of the finite frame, this loop is bounded without a
      // policy limit that would misclassify legitimately nested provider tags.
      guard networkOffset + 4 <= bytes.count else { return .failure(.truncated) }
      type = word(bytes, networkOffset + 2)
      networkOffset += 4
      vlanTagCount += 1
    }

    switch type {
    case 0x0800:
      return parseIPv4(
        bytes, networkOffset: networkOffset, ethernetHeaderBytes: networkOffset,
        vlanTagCount: vlanTagCount, transportChecksumValidated: transportChecksumValidated)
    case 0x86dd:
      return parseIPv6(
        bytes, networkOffset: networkOffset, ethernetHeaderBytes: networkOffset,
        vlanTagCount: vlanTagCount, transportChecksumValidated: transportChecksumValidated)
    default:
      return .failure(.unsupportedEtherType(type))
    }
  }

  private static func parseIPv4(
    _ bytes: [UInt8], networkOffset: Int, ethernetHeaderBytes: Int, vlanTagCount: Int,
    transportChecksumValidated: Bool
  ) -> Result<Self, NetworkFrameParseRefusal> {
    guard networkOffset + 20 <= bytes.count else { return .failure(.truncated) }
    let first = bytes[networkOffset]
    guard first >> 4 == 4 else { return .failure(.invalidIPv4Header) }
    let headerBytes = Int(first & 0x0f) * 4
    guard headerBytes >= 20, networkOffset + headerBytes <= bytes.count else {
      return .failure(.invalidIPv4Header)
    }
    let totalBytes = Int(word(bytes, networkOffset + 2))
    let networkEnd = networkOffset + totalBytes
    guard totalBytes >= headerBytes, networkEnd <= bytes.count else {
      return .failure(.invalidIPv4Header)
    }
    guard internetChecksumValid(bytes, range: networkOffset..<(networkOffset + headerBytes), seed: 0)
    else { return .failure(.invalidIPv4Checksum) }

    let fragment = word(bytes, networkOffset + 6)
    guard fragment & 0x8000 == 0 else { return .failure(.invalidIPv4Header) }
    guard fragment & 0x3fff == 0 else { return .failure(.fragmentedIP) }
    let protocolNumber = bytes[networkOffset + 9]
    guard protocolNumber == NetworkTransportProtocol.tcp.rawValue
      || protocolNumber == NetworkTransportProtocol.udp.rawValue
    else { return .failure(.unsupportedTransportProtocol(protocolNumber)) }

    let transportOffset = networkOffset + headerBytes
    let source = Array(bytes[(networkOffset + 12)..<(networkOffset + 16)])
    let destination = Array(bytes[(networkOffset + 16)..<(networkOffset + 20)])
    return finish(
      bytes, networkOffset: networkOffset, networkEnd: networkEnd,
      transportOffset: transportOffset, ethernetHeaderBytes: ethernetHeaderBytes,
      vlanTagCount: vlanTagCount, networkProtocol: .ipv4,
      transportProtocolNumber: protocolNumber, source: source, destination: destination,
      transportChecksumValidated: transportChecksumValidated)
  }

  private static func parseIPv6(
    _ bytes: [UInt8], networkOffset: Int, ethernetHeaderBytes: Int, vlanTagCount: Int,
    transportChecksumValidated: Bool
  ) -> Result<Self, NetworkFrameParseRefusal> {
    guard networkOffset + 40 <= bytes.count else { return .failure(.truncated) }
    guard bytes[networkOffset] >> 4 == 6 else { return .failure(.invalidIPv6Header) }
    let payloadBytes = Int(word(bytes, networkOffset + 4))
    // Zero is the jumbogram marker, not an ordinary empty payload. Tarwin's
    // driver interface is the non-jumbogram 68...65,535 byte MTU contract,
    // so this form is invalid evidence here rather than a packet whose UDP
    // or TCP bytes happen to follow the base header.
    guard payloadBytes != 0 else { return .failure(.invalidIPv6Header) }
    let networkEnd = networkOffset + 40 + payloadBytes
    guard networkEnd <= bytes.count else { return .failure(.invalidIPv6Header) }

    var next = bytes[networkOffset + 6]
    var transportOffset = networkOffset + 40
    var hopByHopSeen = false
    while next == 0 || next == 43 || next == 44 || next == 51 || next == 60
      || next == 135 || next == 139 || next == 140
    {
      if next == 44 { return .failure(.fragmentedIP) }
      guard transportOffset + 2 <= networkEnd else { return .failure(.invalidIPv6Chain) }
      if next == 0 {
        // RFC 8200 permits Hop-by-Hop only as the first extension header.
        guard transportOffset == networkOffset + 40, !hopByHopSeen else {
          return .failure(.invalidIPv6Chain)
        }
        hopByHopSeen = true
      }
      let encodedLength = Int(bytes[transportOffset + 1])
      let length = next == 51 ? (encodedLength + 2) * 4 : (encodedLength + 1) * 8
      // Every form has a positive nonzero length by construction, so the
      // chain always advances. ESP and unknown upper protocols end the walk
      // below as unsupported rather than being guessed through.
      guard length > 0, transportOffset + length <= networkEnd else {
        return .failure(.invalidIPv6Chain)
      }
      let following = bytes[transportOffset]
      transportOffset += length
      next = following
    }

    guard next == NetworkTransportProtocol.tcp.rawValue
      || next == NetworkTransportProtocol.udp.rawValue
    else { return .failure(.unsupportedTransportProtocol(next)) }
    let source = Array(bytes[(networkOffset + 8)..<(networkOffset + 24)])
    let destination = Array(bytes[(networkOffset + 24)..<(networkOffset + 40)])
    return finish(
      bytes, networkOffset: networkOffset, networkEnd: networkEnd,
      transportOffset: transportOffset, ethernetHeaderBytes: ethernetHeaderBytes,
      vlanTagCount: vlanTagCount, networkProtocol: .ipv6,
      transportProtocolNumber: next, source: source, destination: destination,
      transportChecksumValidated: transportChecksumValidated)
  }

  /// Validate the transport half and construct the flow once both address
  /// families are already known exact. This common tail keeps IPv4 and IPv6
  /// checksum discipline identical except for their pseudo-headers.
  private static func finish(
    _ bytes: [UInt8], networkOffset: Int, networkEnd: Int, transportOffset: Int,
    ethernetHeaderBytes: Int, vlanTagCount: Int, networkProtocol: NetworkIPVersion,
    transportProtocolNumber: UInt8, source: [UInt8], destination: [UInt8],
    transportChecksumValidated: Bool
  ) -> Result<Self, NetworkFrameParseRefusal> {
    guard let transport = NetworkTransportProtocol(rawValue: transportProtocolNumber) else {
      return .failure(.unsupportedTransportProtocol(transportProtocolNumber))
    }
    let transportBytes = networkEnd - transportOffset
    let transportHeaderBytes: Int
    switch transport {
    case .tcp:
      guard transportBytes >= 20 else { return .failure(.invalidTransportHeader) }
      let headerBytes = Int(bytes[transportOffset + 12] >> 4) * 4
      guard headerBytes >= 20, headerBytes <= transportBytes else {
        return .failure(.invalidTransportHeader)
      }
      transportHeaderBytes = headerBytes
    case .udp:
      guard transportBytes >= 8 else { return .failure(.invalidTransportHeader) }
      let length = Int(word(bytes, transportOffset + 4))
      guard length >= 8, length == transportBytes else {
        return .failure(.invalidTransportHeader)
      }
      transportHeaderBytes = 8
      if word(bytes, transportOffset + 6) == 0, networkProtocol == .ipv6 {
        return .failure(.invalidTransportChecksum)
      }
    }

    if !transportChecksumValidated {
      // IPv4 permits a zero UDP checksum as the historical no-checksum
      // form. Every other TCP/UDP checksum is part of the frame's exact
      // tuple evidence and must verify before software trusts the parse.
      let zeroIPv4UDP = transport == .udp && networkProtocol == .ipv4
        && word(bytes, transportOffset + 6) == 0
      if !zeroIPv4UDP {
        let valid = transportChecksumValid(
          bytes, transportOffset: transportOffset, transportBytes: transportBytes,
          networkProtocol: networkProtocol, transportProtocolNumber: transportProtocolNumber,
          source: source, destination: destination)
        guard valid else { return .failure(.invalidTransportChecksum) }
      }
    }

    let sourcePort = word(bytes, transportOffset)
    let destinationPort = word(bytes, transportOffset + 2)
    guard let flow = NetworkReceiveFlow(
      source: source, destination: destination, sourcePort: sourcePort,
      destinationPort: destinationPort)
    else { return .failure(.invalidTransportHeader) }
    return .success(
      NetworkFrameLayout(
        ethernetHeaderBytes: ethernetHeaderBytes, vlanTagCount: vlanTagCount,
        networkOffset: networkOffset, networkBytes: networkEnd - networkOffset,
        transportOffset: transportOffset, transportBytes: transportBytes,
        transportHeaderBytes: transportHeaderBytes,
        networkProtocol: networkProtocol, transportProtocol: transport, flow: flow,
        ethernetFrameBytes: bytes.count))
  }

  /// Whether the Internet checksum over `range`, seeded by `seed`, folds to
  /// the all-ones verification result. The range includes the checksum field
  /// itself, as RFC 1071 verification requires.
  private static func internetChecksumValid(
    _ bytes: [UInt8], range: Range<Int>, seed: UInt32
  ) -> Bool {
    var sum = seed
    add(bytes, range: range, to: &sum)
    return fold(sum) == 0xffff
  }

  /// Whether the transport checksum verifies over the exact transport
  /// extent and the pseudo-header of its IP family.
  private static func transportChecksumValid(
    _ bytes: [UInt8], transportOffset: Int, transportBytes: Int,
    networkProtocol: NetworkIPVersion, transportProtocolNumber: UInt8,
    source: [UInt8], destination: [UInt8]
  ) -> Bool {
    var sum: UInt32 = 0
    add(source, range: 0..<source.count, to: &sum)
    add(destination, range: 0..<destination.count, to: &sum)
    switch networkProtocol {
    case .ipv4:
      // Zero byte plus protocol is numerically the protocol byte, followed
      // by the sixteen-bit transport length.
      sum += UInt32(transportProtocolNumber) + UInt32(transportBytes)
    case .ipv6:
      // Thirty-two bits of upper-layer length followed by three zero bytes
      // and the final Next Header value.
      let length = UInt32(transportBytes)
      sum += (length >> 16) + (length & 0xffff) + UInt32(transportProtocolNumber)
    }
    add(bytes, range: transportOffset..<(transportOffset + transportBytes), to: &sum)
    return fold(sum) == 0xffff
  }

  /// Add big-endian sixteen-bit words to an Internet checksum sum. A final
  /// odd byte is the high byte of the final word, as RFC 1071 specifies.
  private static func add(_ bytes: [UInt8], range: Range<Int>, to sum: inout UInt32) {
    var index = range.lowerBound
    while index + 1 < range.upperBound {
      sum += (UInt32(bytes[index]) << 8) | UInt32(bytes[index + 1])
      index += 2
    }
    if index < range.upperBound { sum += UInt32(bytes[index]) << 8 }
  }

  private static func fold(_ sum: UInt32) -> UInt32 {
    var value = sum
    while value >> 16 != 0 { value = (value & 0xffff) + (value >> 16) }
    return value
  }

  private static func word(_ bytes: [UInt8], _ offset: Int) -> UInt16 {
    UInt16(bytes[offset]) << 8 | UInt16(bytes[offset + 1])
  }
}

extension NetworkReceiveScaling {
  /// Classify one Ethernet frame and select the receive queue its transport
  /// flow takes under this interface's programmed RSS evidence.
  ///
  /// Nil means the frame has no provable whole TCP/UDP flow tuple. That is
  /// deliberately not queue zero: fragments, malformed input and other
  /// protocols have no Toeplitz input under this mechanism and must stay on
  /// the composition's hardware-arrival or validation lane instead.
  public func queue(
    forFrame bytes: [UInt8], transportChecksumValidated: Bool = false
  ) -> Int? {
    guard case .success(let layout) = NetworkFrameLayout.parse(
      bytes, transportChecksumValidated: transportChecksumValidated)
    else { return nil }
    return queue(for: layout.flow)
  }
}
