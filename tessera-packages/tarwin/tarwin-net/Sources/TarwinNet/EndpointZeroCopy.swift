import TarwinNetWire

/// One grouped transmit pin for a zero-copy UDP datagram. `memory` and
/// `listOffset` name the pinned scatter-vector list for TxPacket; `vectors`
/// is the logical list encoded there. The first vector is the kernel-owned
/// IP/UDP header, the rest are the grouped payload mappings.
public struct TransmitScatterPin {
  public let token: UInt64
  public let memory: UInt64
  public let listOffset: UInt64
  public let vectors: [NetDmaVector]

  public init(token: UInt64, memory: UInt64, listOffset: UInt64, vectors: [NetDmaVector]) {
    self.token = token
    self.memory = memory
    self.listOffset = listOffset
    self.vectors = vectors
  }
}

/// Internet checksum of logically concatenated spans, using the supplied
/// contiguous-memory reader. The UDP checksum covers the byte stream, not
/// each Buffer independently: an odd-length span's final byte is the high
/// byte of a word whose low byte is the next nonempty span's first byte.
func concatenatedSpanChecksum(
  spans: [(address: UInt64, length: Int)], copyIn: (UInt64, Int) -> [UInt8]?
) -> UInt32? {
  var sum: UInt32 = 0
  var carriedHigh: UInt8?
  for span in spans where span.length > 0 {
    guard let bytes = copyIn(span.address, span.length) else { return nil }
    var index = 0
    if let high = carriedHigh, !bytes.isEmpty {
      sum += UInt32(high) << 8 | UInt32(bytes[0])
      sum = (sum & 0xffff) + (sum >> 16)
      carriedHigh = nil
      index = 1
    }
    while index + 1 < bytes.count {
      sum += UInt32(bytes[index]) << 8 | UInt32(bytes[index + 1])
      sum = (sum & 0xffff) + (sum >> 16)
      index += 2
    }
    if index < bytes.count { carriedHigh = bytes[index] }
  }
  if let high = carriedHigh { sum += UInt32(high) << 8 }
  return (sum & 0xffff) + (sum >> 16)
}

extension EndpointCallContext {
  /// Default copy checksum: correct for compositions without a direct
  /// user-memory checksum routine. Zero-copy remains unavailable there
  /// unless pinTransmit (or the one-span pinContiguousTransmit delegate) is
  /// implemented.
  public func checksumIn(address: UInt64, bytes: Int) -> UInt32? {
    guard bytes >= 0, let copied = copyIn(address: address, bytes: bytes)
    else { return nil }
    return sumBytes(copied, 0, copied.count, 0)
  }

  /// Correct concatenated checksum fallback. Each Buffer is an independent
  /// contiguous virtual range, but the UDP checksum covers their logical
  /// concatenation: the final odd byte of one span pairs with the first byte
  /// of the next span. Folding after every word keeps the running sum in the
  /// same shape as sumBytes while preserving that carry boundary exactly.
  public func checksumIn(spans: [(address: UInt64, length: Int)]) -> UInt32? {
    concatenatedSpanChecksum(spans: spans) { copyIn(address: $0, bytes: $1) }
  }

  public var canPinContiguousTransmit: Bool { false }

  /// Vectored pinning capability. The default is false even when the older
  /// contiguous primitive exists: pinTransmit still delegates one-span sends
  /// to it, while multi-span gathers fall back before paying a useless
  /// checksum pass for a pin the composition cannot represent.
  public var canPinTransmit: Bool { false }

  public func pinContiguousTransmit(
    header: [UInt8], payloadAddress: UInt64, payloadBytes: Int
  ) -> TransmitScatterPin? {
    nil
  }

  public func pinTransmit(
    header: [UInt8], spans: [(address: UInt64, length: Int)]
  ) -> TransmitScatterPin? {
    let nonempty = spans.filter { $0.length > 0 }
    guard nonempty.count == 1, let span = nonempty.first else { return nil }
    return pinContiguousTransmit(
      header: header, payloadAddress: span.address, payloadBytes: span.length)
  }

  public func releaseTransmit(pin: UInt64) {}
}
