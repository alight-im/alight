/// One transport flow as receive-side scaling hardware hashes it.
///
/// The input is the concatenated tuple in network byte order: source
/// address, destination address, source port, destination port. Address
/// bytes may be either IPv4's four octets or IPv6's sixteen, but both ends
/// must use the same family. The type carries validated copies so a hash
/// can never be produced from a truncated or mixed-family tuple.
public struct NetworkReceiveFlow: Equatable, Sendable {
  public let source: [UInt8]
  public let destination: [UInt8]
  public let sourcePort: UInt16
  public let destinationPort: UInt16

  /// Whether both addresses are IPv6 rather than IPv4.
  public var isIPv6: Bool { source.count == 16 }

  /// Copies and validates one transport tuple. Nil unless both addresses
  /// are exactly four octets or both are exactly sixteen.
  public init?(
    source: [UInt8], destination: [UInt8], sourcePort: UInt16, destinationPort: UInt16
  ) {
    guard source.count == destination.count, source.count == 4 || source.count == 16
    else { return nil }
    self.source = source
    self.destination = destination
    self.sourcePort = sourcePort
    self.destinationPort = destinationPort
  }
}

/// The 320-bit Toeplitz key hardware uses for receive-side scaling.
///
/// The key is immutable registration evidence. The network stack needs the
/// same answer hardware gives when it reclassifies frames onto input lanes;
/// a variable-length byte array would let that fact be malformed after the
/// interface existed, so length is enforced by this type.
public struct NetworkReceiveScalingKey: Equatable, Sendable {
  public static let byteCount = 40
  private var key = InlineArray<40, UInt8>(repeating: 0)

  /// Copies exactly forty key bytes. Nil for every other count.
  public init?(bytes: [UInt8]) {
    guard bytes.count == Self.byteCount else { return nil }
    for index in 0..<Self.byteCount { key[index] = bytes[index] }
  }

  /// Copies exactly forty key bytes from caller memory. Nil for every other
  /// count.
  public init?(bytes: UnsafeBufferPointer<UInt8>) {
    guard bytes.count == Self.byteCount else { return nil }
    for index in 0..<Self.byteCount { key[index] = bytes[index] }
  }

  /// Byte `index` of the key.
  public subscript(index: Int) -> UInt8 {
    precondition(index >= 0 && index < Self.byteCount)
    return key[index]
  }

  /// A copy of the key in network byte order. Matching and diagnostics use
  /// the subscript; this is for family transport and tests.
  public var bytes: [UInt8] {
    var bytes: [UInt8] = []
    bytes.reserveCapacity(Self.byteCount)
    for index in 0..<Self.byteCount { bytes.append(key[index]) }
    return bytes
  }

  /// The Microsoft Toeplitz hash of one validated transport flow.
  ///
  /// For every set input bit, the 32 key bits beginning at that input bit's
  /// position are XORed into the result. The implementation performs that
  /// definition as one sliding-window pass over the concatenated network
  /// byte order tuple. It is deliberately directional: the reverse direction
  /// of one flow is a different input, and any symmetry policy belongs to
  /// composition rather than to the hardware algorithm.
  public func hash(flow: NetworkReceiveFlow) -> UInt32 {
    var window = UInt32(key[0]) << 24 | UInt32(key[1]) << 16 | UInt32(key[2]) << 8
      | UInt32(key[3])
    var nextKeyBit = 32
    var result: UInt32 = 0
    for byte in flow.source { absorb(byte, window: &window, nextKeyBit: &nextKeyBit, result: &result) }
    for byte in flow.destination {
      absorb(byte, window: &window, nextKeyBit: &nextKeyBit, result: &result)
    }
    absorb(UInt8(flow.sourcePort >> 8), window: &window, nextKeyBit: &nextKeyBit, result: &result)
    absorb(UInt8(flow.sourcePort & 0xff), window: &window, nextKeyBit: &nextKeyBit, result: &result)
    absorb(
      UInt8(flow.destinationPort >> 8), window: &window, nextKeyBit: &nextKeyBit, result: &result)
    absorb(
      UInt8(flow.destinationPort & 0xff), window: &window, nextKeyBit: &nextKeyBit, result: &result)
    return result
  }

  /// Absorb one input byte under the sliding key window. At most thirty-six
  /// input bytes exist, so the final input bit consumes key bit 319 and
  /// `nextKeyBit` can never leave the 320-bit key.
  private func absorb(
    _ byte: UInt8, window: inout UInt32, nextKeyBit: inout Int, result: inout UInt32
  ) {
    var mask: UInt8 = 0x80
    while mask != 0 {
      if byte & mask != 0 { result ^= window }
      let entering: UInt32 = key[nextKeyBit / 8] & (0x80 >> UInt8(nextKeyBit % 8)) != 0 ? 1 : 0
      window = window << 1 | entering
      nextKeyBit += 1
      mask >>= 1
    }
  }

  public static func == (left: Self, right: Self) -> Bool {
    for index in 0..<Self.byteCount where left.key[index] != right.key[index] { return false }
    return true
  }
}

/// The receive-side scaling shape programmed into one interface.
///
/// Power-of-two queue counts use the hash's low bits directly. Any other
/// count needs the hardware indirection table those same low bits index;
/// the table is a power of two in size and every entry names a real queue.
/// This is the registration-time fact whose software reproduction Tarwin's
/// input staging uses; it is not a policy invented by the network stack.
public struct NetworkReceiveScaling: Equatable, Sendable {
  public let key: NetworkReceiveScalingKey
  public let queueCount: Int
  /// The programmed indirection table, or nil when the masked hash names a
  /// power-of-two queue count directly.
  public let indirection: [Int]?

  /// Validates and copies registration evidence. Nil when the key is not
  /// exact, the queue count is impossible, a non-power-of-two count has no
  /// table, the table shape is not a nonempty power of two or an entry is
  /// outside the interface's queues.
  public init?(key: NetworkReceiveScalingKey, queueCount: Int, indirection: [Int]? = nil) {
    guard queueCount > 0 else { return nil }
    if let indirection {
      guard !indirection.isEmpty, indirection.count & (indirection.count - 1) == 0,
        indirection.allSatisfy({ $0 >= 0 && $0 < queueCount })
      else { return nil }
    } else {
      guard queueCount & (queueCount - 1) == 0 else { return nil }
    }
    self.key = key
    self.queueCount = queueCount
    self.indirection = indirection
  }

  /// Validates and copies key bytes and table entries in one operation.
  public init?(keyBytes: [UInt8], queueCount: Int, indirection: [Int]? = nil) {
    guard let key = NetworkReceiveScalingKey(bytes: keyBytes) else { return nil }
    self.init(key: key, queueCount: queueCount, indirection: indirection)
  }

  /// The hardware queue selected by the low bits of one Toeplitz hash.
  /// The result is always inside `0..<queueCount` by construction.
  public func queue(forHash hash: UInt32) -> Int {
    if let indirection {
      return indirection[Int(UInt64(hash) & UInt64(indirection.count - 1))]
    }
    return Int(UInt64(hash) & UInt64(queueCount - 1))
  }

  /// Hash one transport flow exactly as the programmed hardware does and
  /// apply the registered queue selection. This is the composition answer
  /// software uses when verifying hardware steering or reproducing flow
  /// affinity on input lanes.
  public func queue(for flow: NetworkReceiveFlow) -> Int {
    queue(forHash: key.hash(flow: flow))
  }
}
