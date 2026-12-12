import TarwinNetIPv6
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
  private var key = InlineArray<40, UInt8>(repeating: 0)

  public static var byteCount: Int { 40 }

  /// Nil unless `bytes` is exactly the 40-byte key.
  public init?(_ bytes: PacketBytes) {
    guard bytes.count == 40 else { return nil }
    for i in 0..<40 { key[i] = bytes[i] }
  }

  /// Byte `index` of the key.
  public subscript(index: Int) -> UInt8 {
    precondition(index >= 0 && index < 40)
    return key[index]
  }

  public static func == (a: RssKey, b: RssKey) -> Bool {
    for i in 0..<40 where a.key[i] != b.key[i] { return false }
    return true
  }

  /// Toeplitz hash of one tuple. Nil when the addresses are of different
  /// families. One pass: the 32 key bits under the current input bit slide
  /// one bit per input bit.
  public func hash(
    source: NetAddress, destination: NetAddress, sourcePort: UInt16, destinationPort: UInt16
  ) -> UInt32? {
    guard source.isV6 == destination.isV6 else { return nil }
    var window = UInt32(key[0]) << 24 | UInt32(key[1]) << 16 | UInt32(key[2]) << 8 | UInt32(key[3])
    var next = 32  // The key bit that enters the window next.
    var result: UInt32 = 0
    var at = 0
    while at < source.count {
      absorb(source[at], window: &window, next: &next, result: &result)
      at += 1
    }
    at = 0
    while at < destination.count {
      absorb(destination[at], window: &window, next: &next, result: &result)
      at += 1
    }
    absorb(UInt8(sourcePort >> 8), window: &window, next: &next, result: &result)
    absorb(UInt8(sourcePort & 0xff), window: &window, next: &next, result: &result)
    absorb(UInt8(destinationPort >> 8), window: &window, next: &next, result: &result)
    absorb(UInt8(destinationPort & 0xff), window: &window, next: &next, result: &result)
    return result
  }

  /// One input byte under the sliding window. A method rather than a nested
  /// function: a nested function capturing the mutable window, bit position
  /// and result would box them on the heap, and the kernel profile does not
  /// allocate.
  private func absorb(_ byte: UInt8, window: inout UInt32, next: inout Int, result: inout UInt32) {
    var bit: UInt8 = 0x80
    while bit != 0 {
      if byte & bit != 0 { result ^= window }
      // The input is at most 36 bytes, so `next` stays below the key's
      // 320 bits.
      let entering: UInt32 = key[next / 8] & (0x80 >> UInt8(next % 8)) != 0 ? 1 : 0
      window = window << 1 | entering
      next += 1
      bit >>= 1
    }
  }

  /// Queue steering: the low bits select among power-of-two queue counts,
  /// exactly as hardware indirection tables consume the hash.
  public func queue(
    of count: Int, source: NetAddress, destination: NetAddress, sourcePort: UInt16,
    destinationPort: UInt16
  ) -> Int? {
    guard count > 0, count & (count - 1) == 0,
      let h = hash(
        source: source, destination: destination, sourcePort: sourcePort,
        destinationPort: destinationPort)
    else { return nil }
    return Int(h & UInt32(count - 1))
  }
}
