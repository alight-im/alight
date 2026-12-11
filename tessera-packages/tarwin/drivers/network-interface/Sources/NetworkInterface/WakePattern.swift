// Wake-on-pattern evidence of the `NetworkInterface` family
// (DeviceKit.md section 11.2).
//
// The pattern language is deliberately byte-oriented and independent of a
// controller vendor's register encoding. Hardware with fewer slots or a
// shorter pattern window may refuse a set it cannot program; it may never
// quietly implement different mask semantics.

/// Why one wake pattern is not admissible registration evidence.
public enum NetworkWakePatternRefusal: Error, Equatable, Sendable {
  /// A pattern offset before the first byte of the Ethernet frame.
  case negativeOffset(Int)
  /// A zero-length pattern cannot discriminate any frame.
  case emptyPattern
  /// Mask and pattern lengths differ, so the comparison is undefined.
  case maskLengthMismatch(mask: Int, pattern: Int)
  /// More than the fixed 128-byte inline wake window was requested.
  case patternAboveMaximum(Int)
  /// Every mask byte is zero, so the pattern cannot discriminate any frame.
  case noSignificantMaskBits
  /// Pattern bits a zero mask bit excludes still carried a value. They would
  /// be ignored by the match while pretending to be programmed evidence.
  case bitsOutsideMask
}

/// One masked byte pattern measured from the start of an Ethernet frame.
///
/// Offset zero is the first destination-address byte. In both `mask` and
/// `pattern`, bit 1 means the bit participates in the comparison and bit 0
/// is a wildcard. Construction canonicalizes evidence by refusing payload
/// bits outside the mask instead of silently discarding them. A short frame
/// is simply not a match; matching never reads padding the frame did not
/// contain.
public struct NetworkWakePattern: Equatable, Sendable {
  /// The fixed wake-match window of the power contract: enough for the
  /// Ethernet, IP and transport prefix while keeping sleep-path matching
  /// bounded independently of packet length or registration history.
  public static let maximumBytes = 128

  /// Byte offset from the start of the frame.
  public let offset: Int
  /// Per-bit comparison mask. A zero bit makes the corresponding payload
  /// bit a wildcard.
  public let mask: [UInt8]
  /// Bits to compare. Every set bit is also set in `mask` by construction.
  public let pattern: [UInt8]

  /// Validates one pattern without constructing it.
  public static func validate(
    offset: Int, mask: [UInt8], pattern: [UInt8]
  ) -> Result<Void, NetworkWakePatternRefusal> {
    guard offset >= 0 else { return .failure(.negativeOffset(offset)) }
    guard !pattern.isEmpty else { return .failure(.emptyPattern) }
    guard mask.count == pattern.count else {
      return .failure(.maskLengthMismatch(mask: mask.count, pattern: pattern.count))
    }
    guard pattern.count <= maximumBytes else { return .failure(.patternAboveMaximum(pattern.count)) }
    guard mask.contains(where: { $0 != 0 }) else { return .failure(.noSignificantMaskBits) }
    for index in pattern.indices where pattern[index] & ~mask[index] != 0 {
      return .failure(.bitsOutsideMask)
    }
    return .success(())
  }

  /// Copies immutable wake-match evidence. Nil exactly when `validate`
  /// would fail; use that operation when the reason is needed in driver
  /// diagnostics.
  public init?(offset: Int, mask: [UInt8], pattern: [UInt8]) {
    guard case .success = Self.validate(offset: offset, mask: mask, pattern: pattern)
    else { return nil }
    self.offset = offset
    self.mask = mask
    self.pattern = pattern
  }

  /// Pattern matching the EtherType field of an Ethernet frame, including a
  /// VLAN tag pattern when the service needs one. This constructor encodes
  /// the frame-layout knowledge once rather than duplicating byte offset 12
  /// in every network driver.
  public static func etherType(_ etherType: UInt16) -> NetworkWakePattern {
    // The fixed two-byte all-ones mask cannot fail validation; construct the
    // immutable evidence directly rather than encode an impossible failure.
    NetworkWakePattern(
      uncheckedOffset: 12, uncheckedMask: [0xff, 0xff],
      uncheckedPattern: [UInt8(etherType >> 8), UInt8(etherType & 0xff)])
  }

  private init(uncheckedOffset: Int, uncheckedMask: [UInt8], uncheckedPattern: [UInt8]) {
    offset = uncheckedOffset
    mask = uncheckedMask
    pattern = uncheckedPattern
  }

  /// Whether `frame`, whose first byte is Ethernet destination byte zero,
  /// matches every non-wildcard bit.
  public func matches(frame: [UInt8]) -> Bool {
    guard offset <= frame.count, pattern.count <= frame.count - offset else { return false }
    for index in pattern.indices where mask[index] != 0 {
      let frameByte = frame[offset + index]
      if frameByte & mask[index] != pattern[index] { return false }
    }
    return true
  }

  /// Whether `frame`, whose first byte is Ethernet destination byte zero,
  /// matches every non-wildcard bit. Memory is consumed contiguously; input
  /// outside the pattern window is never read.
  public func matches(frameMemory bytes: UnsafeRawBufferPointer) -> Bool {
    guard offset >= 0, offset <= bytes.count, pattern.count <= bytes.count - offset
    else { return false }
    for index in pattern.indices where mask[index] != 0 {
      let frameByte = bytes.load(fromByteOffset: offset + index, as: UInt8.self)
      if frameByte & mask[index] != pattern[index] { return false }
    }
    return true
  }

  /// Whether a frame of `frameCount` logical bytes matches. `byteAt` is
  /// asked only for bytes whose mask has at least one significant bit, so a
  /// frame split across ring records or buffer chains is matched in place
  /// without assembling wildcard bytes. The whole masked extent must still
  /// be present: a short frame is never a partial match.
  public func matches(frameCount: Int, byteAt: (Int) -> UInt8) -> Bool {
    guard frameCount >= 0, offset <= frameCount, pattern.count <= frameCount - offset
    else { return false }
    for index in pattern.indices where mask[index] != 0 {
      if byteAt(offset + index) & mask[index] != pattern[index] { return false }
    }
    return true
  }
}

/// Ordered wake evidence programmed for one sleep transition.
///
/// Ordering matters only for diagnostics: the first matching pattern is the
/// exact reason the machine woke. Equality of the set is order-sensitive so
/// a hardware register image can be compared without losing slot identity.
public struct NetworkWakePatternSet: Equatable, Sendable {
  /// Patterns in hardware-slot order. An empty set means no packet content
  /// wakes the machine.
  public let patterns: [NetworkWakePattern]

  public init(patterns: [NetworkWakePattern]) {
    self.patterns = patterns
  }

  /// The slot of the first pattern matching `frame`, or nil when no content
  /// match is a wake source. A short frame cannot match by reaching outside
  /// the received bytes.
  public func firstMatch(frame: [UInt8]) -> Int? {
    patterns.firstIndex { $0.matches(frame: frame) }
  }

  /// Contiguous-memory form of `firstMatch(frame:)`.
  public func firstMatch(frameMemory bytes: UnsafeRawBufferPointer) -> Int? {
    patterns.firstIndex { $0.matches(frameMemory: bytes) }
  }

  /// Logical-byte form of `firstMatch(frame:)`, reading only significant
  /// masked bytes through `byteAt`.
  public func firstMatch(frameCount: Int, byteAt: (Int) -> UInt8) -> Int? {
    patterns.firstIndex { $0.matches(frameCount: frameCount, byteAt: byteAt) }
  }
}
