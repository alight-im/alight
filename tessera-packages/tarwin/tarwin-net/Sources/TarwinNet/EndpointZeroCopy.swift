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

extension EndpointCallContext {
  /// Default copy checksum: correct for compositions without a direct
  /// user-memory checksum routine. Zero-copy remains unavailable there
  /// unless pinContiguousTransmit is implemented.
  public func checksumIn(address: UInt64, bytes: Int) -> UInt32? {
    guard bytes >= 0, let copied = copyIn(address: address, bytes: bytes)
    else { return nil }
    return sumBytes(copied, 0, copied.count, 0)
  }

  public var canPinContiguousTransmit: Bool { false }

  public func pinContiguousTransmit(
    header: [UInt8], payloadAddress: UInt64, payloadBytes: Int
  ) -> TransmitScatterPin? {
    nil
  }

  public func releaseTransmit(pin: UInt64) {}
}
