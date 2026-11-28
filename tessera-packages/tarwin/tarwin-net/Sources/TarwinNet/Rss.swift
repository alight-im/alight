/// Receive-side scaling hash (Tarwin §21.4): the Microsoft Toeplitz hash
/// hardware queues use to steer flows to rings. Software needs the same
/// answer hardware gives — flow-to-queue prediction for ring pairing,
/// verification of hardware steering, and consistent redistribution when
/// queue counts change.
///
/// The key is 320 bits (40 bytes); the input is the concatenated tuple in
/// network byte order: source address, destination address, source port,
/// destination port. For each set input bit i, the 32 key bits starting at
/// bit i are XORed into the result. The hash is directional by design —
/// the two directions of one flow hash differently, and queue pairing is
/// composition policy on top.
public struct RssKey: Equatable, Sendable {
  public let bytes: [UInt8]
  public init?(_ bytes: [UInt8]) {
    guard bytes.count == 40 else { return nil }
    self.bytes = bytes
  }

  /// Toeplitz hash of one tuple. Nil when the addresses are malformed.
  public func hash(
    source: [UInt8], destination: [UInt8], sourcePort: UInt16, destinationPort: UInt16
  ) -> UInt32? {
    guard source.count == destination.count, source.count == 4 || source.count == 16
    else { return nil }
    var input = source + destination
    input.append(UInt8(sourcePort >> 8))
    input.append(UInt8(sourcePort & 0xff))
    input.append(UInt8(destinationPort >> 8))
    input.append(UInt8(destinationPort & 0xff))
    var result: UInt32 = 0
    for (i, byte) in input.enumerated() {
      for bit in 0..<8 {
        guard byte & (0x80 >> bit) != 0 else { continue }
        let start = i * 8 + bit
        var window: UInt32 = 0
        for j in 0..<32 {
          let keyBit = bytes[(start + j) / 8] & (0x80 >> ((start + j) % 8))
          if keyBit != 0 { window |= 1 << (31 - j) }
        }
        result ^= window
      }
    }
    return result
  }

  /// Queue steering: the low bits select among power-of-two queue counts,
  /// exactly as hardware indirection tables consume the hash.
  public func queue(
    of count: Int, source: [UInt8], destination: [UInt8], sourcePort: UInt16,
    destinationPort: UInt16
  ) -> Int? {
    guard count > 0, count & (count - 1) == 0,
      let h = hash(source: source, destination: destination, sourcePort: sourcePort, destinationPort: destinationPort)
    else { return nil }
    return Int(h & UInt32(count - 1))
  }
}
