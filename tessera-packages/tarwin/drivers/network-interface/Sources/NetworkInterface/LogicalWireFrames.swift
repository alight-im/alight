/// Logical-byte access forms of the shared Ethernet/IP flow classifier.
///
/// Network frames often reach a driver as a scatter/gather chain rather than
/// one contiguous array. This extension keeps the wire-format rules in one
/// place for those drivers: the logical byte stream is read through `byteAt`
/// and receives exactly the same structural, length and checksum validation
/// as the contiguous form in `WireFrames.swift`.
extension NetworkFrameLayout {
  /// Parse one complete Ethernet II frame whose bytes are addressable only
  /// by position. `byteAt` must answer every byte in `0..<byteCount`; a gap
  /// is malformed input and fails validation rather than relaxing it.
  ///
  /// The result is the same layout the contiguous parser produces for the
  /// same bytes, including Ethernet padding in `trailingBytes`. No frame
  /// bytes are copied except the two IP addresses carried by the validated
  /// flow tuple.
  public static func parse(
    byteCount: Int, byteAt: (Int) -> UInt8?, transportChecksumValidated: Bool = false
  ) -> Result<Self, NetworkFrameParseRefusal> {
    func byte(_ at: Int) -> UInt8? {
      guard at >= 0, at < byteCount else { return nil }
      return byteAt(at)
    }

    func word(_ at: Int) -> UInt16? {
      guard let high = byte(at), let low = byte(at + 1) else { return nil }
      return UInt16(high) << 8 | UInt16(low)
    }

    func copyBytes(_ range: Range<Int>) -> [UInt8]? {
      var copied: [UInt8] = []
      copied.reserveCapacity(range.count)
      for at in range {
        guard let value = byte(at) else { return nil }
        copied.append(value)
      }
      return copied
    }

    func addArray(_ bytes: [UInt8], to sum: inout UInt32) {
      var index = 0
      while index + 1 < bytes.count {
        sum += (UInt32(bytes[index]) << 8) | UInt32(bytes[index + 1])
        index += 2
      }
      if index < bytes.count { sum += UInt32(bytes[index]) << 8 }
    }

    func addLogical(_ range: Range<Int>, to sum: inout UInt32) -> Bool {
      var index = range.lowerBound
      while index + 1 < range.upperBound {
        guard let high = byte(index), let low = byte(index + 1) else { return false }
        sum += (UInt32(high) << 8) | UInt32(low)
        index += 2
      }
      if index < range.upperBound {
        guard let high = byte(index) else { return false }
        sum += UInt32(high) << 8
      }
      return true
    }

    func fold(_ sum: UInt32) -> UInt32 {
      var value = sum
      while value >> 16 != 0 { value = (value & 0xffff) + (value >> 16) }
      return value
    }

    func internetChecksumValid(range: Range<Int>, seed: UInt32) -> Bool {
      var sum = seed
      guard addLogical(range, to: &sum) else { return false }
      return fold(sum) == 0xffff
    }

    func transportChecksumValid(
      transportOffset: Int, transportBytes: Int, networkProtocol: NetworkIPVersion,
      transportProtocolNumber: UInt8, source: [UInt8], destination: [UInt8]
    ) -> Bool {
      var sum: UInt32 = 0
      addArray(source, to: &sum)
      addArray(destination, to: &sum)
      switch networkProtocol {
      case .ipv4:
        sum += UInt32(transportProtocolNumber) + UInt32(transportBytes)
      case .ipv6:
        let length = UInt32(transportBytes)
        sum += (length >> 16) + (length & 0xffff) + UInt32(transportProtocolNumber)
      }
      guard addLogical(transportOffset..<(transportOffset + transportBytes), to: &sum)
      else { return false }
      return fold(sum) == 0xffff
    }

    func finish(
      networkOffset: Int, networkEnd: Int, transportOffset: Int,
      ethernetHeaderBytes: Int, vlanTagCount: Int, networkProtocol: NetworkIPVersion,
      transportProtocolNumber: UInt8, source: [UInt8], destination: [UInt8]
    ) -> Result<Self, NetworkFrameParseRefusal> {
      guard let transport = NetworkTransportProtocol(rawValue: transportProtocolNumber) else {
        return .failure(.unsupportedTransportProtocol(transportProtocolNumber))
      }
      let transportBytes = networkEnd - transportOffset
      let transportHeaderBytes: Int
      switch transport {
      case .tcp:
        guard transportBytes >= 20, let dataOffset = byte(transportOffset + 12) else {
          return .failure(.invalidTransportHeader)
        }
        let headerBytes = Int(dataOffset >> 4) * 4
        guard headerBytes >= 20, headerBytes <= transportBytes else {
          return .failure(.invalidTransportHeader)
        }
        transportHeaderBytes = headerBytes
      case .udp:
        guard transportBytes >= 8, let lengthWord = word(transportOffset + 4),
          let checksum = word(transportOffset + 6)
        else { return .failure(.invalidTransportHeader) }
        let length = Int(lengthWord)
        guard length >= 8, length == transportBytes else {
          return .failure(.invalidTransportHeader)
        }
        transportHeaderBytes = 8
        if checksum == 0, networkProtocol == .ipv6 {
          return .failure(.invalidTransportChecksum)
        }
      }

      if !transportChecksumValidated {
        let zeroIPv4UDP = transport == .udp && networkProtocol == .ipv4
          && word(transportOffset + 6) == 0
        if !zeroIPv4UDP {
          let valid = transportChecksumValid(
            transportOffset: transportOffset, transportBytes: transportBytes,
            networkProtocol: networkProtocol, transportProtocolNumber: transportProtocolNumber,
            source: source, destination: destination)
          guard valid else { return .failure(.invalidTransportChecksum) }
        }
      }

      guard let sourcePort = word(transportOffset),
        let destinationPort = word(transportOffset + 2),
        let flow = NetworkReceiveFlow(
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
          ethernetFrameBytes: byteCount))
    }

    func parseIPv4(
      networkOffset: Int, ethernetHeaderBytes: Int, vlanTagCount: Int
    ) -> Result<Self, NetworkFrameParseRefusal> {
      guard networkOffset + 20 <= byteCount, let first = byte(networkOffset) else {
        return .failure(.truncated)
      }
      guard first >> 4 == 4 else { return .failure(.invalidIPv4Header) }
      let headerBytes = Int(first & 0x0f) * 4
      guard headerBytes >= 20, networkOffset + headerBytes <= byteCount,
        let totalWord = word(networkOffset + 2)
      else { return .failure(.invalidIPv4Header) }
      let totalBytes = Int(totalWord)
      let networkEnd = networkOffset + totalBytes
      guard totalBytes >= headerBytes, networkEnd <= byteCount else {
        return .failure(.invalidIPv4Header)
      }
      guard internetChecksumValid(range: networkOffset..<(networkOffset + headerBytes), seed: 0)
      else { return .failure(.invalidIPv4Checksum) }

      guard let fragment = word(networkOffset + 6), let protocolNumber = byte(networkOffset + 9)
      else { return .failure(.invalidIPv4Header) }
      guard fragment & 0x8000 == 0 else { return .failure(.invalidIPv4Header) }
      guard fragment & 0x3fff == 0 else { return .failure(.fragmentedIP) }
      guard protocolNumber == NetworkTransportProtocol.tcp.rawValue
        || protocolNumber == NetworkTransportProtocol.udp.rawValue
      else { return .failure(.unsupportedTransportProtocol(protocolNumber)) }

      guard let source = copyBytes((networkOffset + 12)..<(networkOffset + 16)),
        let destination = copyBytes((networkOffset + 16)..<(networkOffset + 20))
      else { return .failure(.truncated) }
      return finish(
        networkOffset: networkOffset, networkEnd: networkEnd,
        transportOffset: networkOffset + headerBytes,
        ethernetHeaderBytes: ethernetHeaderBytes, vlanTagCount: vlanTagCount,
        networkProtocol: .ipv4, transportProtocolNumber: protocolNumber,
        source: source, destination: destination)
    }

    func parseIPv6(
      networkOffset: Int, ethernetHeaderBytes: Int, vlanTagCount: Int
    ) -> Result<Self, NetworkFrameParseRefusal> {
      guard networkOffset + 40 <= byteCount, let first = byte(networkOffset),
        let firstNext = byte(networkOffset + 6), let payloadWord = word(networkOffset + 4)
      else { return .failure(.truncated) }
      guard first >> 4 == 6 else { return .failure(.invalidIPv6Header) }
      let payloadBytes = Int(payloadWord)
      guard payloadBytes != 0 else { return .failure(.invalidIPv6Header) }
      let networkEnd = networkOffset + 40 + payloadBytes
      guard networkEnd <= byteCount else { return .failure(.invalidIPv6Header) }

      var next = firstNext
      var transportOffset = networkOffset + 40
      var hopByHopSeen = false
      while next == 0 || next == 43 || next == 44 || next == 51 || next == 60
        || next == 135 || next == 139 || next == 140
      {
        if next == 44 { return .failure(.fragmentedIP) }
        guard transportOffset + 2 <= networkEnd,
          let following = byte(transportOffset), let encodedLengthByte = byte(transportOffset + 1)
        else { return .failure(.invalidIPv6Chain) }
        if next == 0 {
          guard transportOffset == networkOffset + 40, !hopByHopSeen else {
            return .failure(.invalidIPv6Chain)
          }
          hopByHopSeen = true
        }
        let encodedLength = Int(encodedLengthByte)
        let length = next == 51 ? (encodedLength + 2) * 4 : (encodedLength + 1) * 8
        guard length > 0, transportOffset + length <= networkEnd else {
          return .failure(.invalidIPv6Chain)
        }
        transportOffset += length
        next = following
      }

      guard next == NetworkTransportProtocol.tcp.rawValue
        || next == NetworkTransportProtocol.udp.rawValue
      else { return .failure(.unsupportedTransportProtocol(next)) }
      guard let source = copyBytes((networkOffset + 8)..<(networkOffset + 24)),
        let destination = copyBytes((networkOffset + 24)..<(networkOffset + 40))
      else { return .failure(.truncated) }
      return finish(
        networkOffset: networkOffset, networkEnd: networkEnd,
        transportOffset: transportOffset, ethernetHeaderBytes: ethernetHeaderBytes,
        vlanTagCount: vlanTagCount, networkProtocol: .ipv6,
        transportProtocolNumber: next, source: source, destination: destination)
    }

    guard byteCount >= 14, let initialType = word(12) else { return .failure(.truncated) }
    var type = initialType
    var networkOffset = 14
    var vlanTagCount = 0
    while type == 0x8100 || type == 0x88a8 || type == 0x9100 {
      guard networkOffset + 4 <= byteCount, let encapsulated = word(networkOffset + 2)
      else { return .failure(.truncated) }
      type = encapsulated
      networkOffset += 4
      vlanTagCount += 1
    }

    switch type {
    case 0x0800:
      return parseIPv4(
        networkOffset: networkOffset, ethernetHeaderBytes: networkOffset,
        vlanTagCount: vlanTagCount)
    case 0x86dd:
      return parseIPv6(
        networkOffset: networkOffset, ethernetHeaderBytes: networkOffset,
        vlanTagCount: vlanTagCount)
    default:
      return .failure(.unsupportedEtherType(type))
    }
  }
}

extension NetworkReceiveScaling {
  /// Classify logical frame bytes and select the receive queue their
  /// transport flow takes under this interface's programmed RSS evidence.
  /// As with the contiguous form, nil means there is no provable whole
  /// TCP/UDP tuple rather than an implicit queue-zero classification.
  public func queue(
    forFrame byteCount: Int, byteAt: (Int) -> UInt8?, transportChecksumValidated: Bool = false
  ) -> Int? {
    guard case .success(let layout) = NetworkFrameLayout.parse(
      byteCount: byteCount, byteAt: byteAt,
      transportChecksumValidated: transportChecksumValidated)
    else { return nil }
    return queue(for: layout.flow)
  }
}
