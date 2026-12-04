import TarwinPower

/// Producer side of the System channel's `thermalChanged` event
/// (LibTessera §12 and §18.2). The kernel/power-service composition owns
/// the channel; this fixed writer owns only the exact wire bytes, so a
/// propagation path does not need a second copy of the event encoding.
///
/// Wire format v1: 24-byte little-endian message header (transaction zero,
/// FNV-1a ordinal of `tessera.system/thermalChanged`, EVENT flag, protocol
/// version 2026.10), then the UInt32 level at its natural four-byte
/// alignment and zero padding to the eight-byte message boundary.
public enum ThermalChangedEventWire {
  /// The byte length of the version-1 thermalChanged message.
  public static let byteCount = 32
  /// LibTessera protocol version in which the System channel was introduced.
  public static let protocolVersion: UInt32 = 2026_10
  /// Channel message flag EVENT from LibTessera wire format v1.
  private static let eventFlag: UInt32 = 1 << 2

  // Invariant: callers pass fixed message storage and offsets inside its
  // validated 32-byte length; the writes are byte-sized and never overlap a
  // live typed object.
  private static func put32(_ value: UInt32, into bytes: UnsafeMutableRawBufferPointer, at offset: Int) {
    let little = value.littleEndian
    unsafe bytes[offset] = UInt8(truncatingIfNeeded: little)
    unsafe bytes[offset + 1] = UInt8(truncatingIfNeeded: little >> 8)
    unsafe bytes[offset + 2] = UInt8(truncatingIfNeeded: little >> 16)
    unsafe bytes[offset + 3] = UInt8(truncatingIfNeeded: little >> 24)
  }

  // Invariant: callers pass fixed message storage and offsets inside its
  // validated 32-byte length; the writes are byte-sized and never overlap a
  // live typed object.
  private static func put64(_ value: UInt64, into bytes: UnsafeMutableRawBufferPointer, at offset: Int) {
    let little = value.littleEndian
    for index in 0..<8 {
      unsafe bytes[offset + index] = UInt8(truncatingIfNeeded: little >> UInt64(index * 8))
    }
  }

  /// FNV-1a 64, the channel wire format's method-ordinal hash. The input
  /// is the qualified contract name exactly as LibTessera specifies it.
  // Invariant: a StaticString UTF-8 start/count pair is valid for the string's
  // static lifetime; this reads exactly that immutable byte range.
  private static func ordinal(of qualified: StaticString) -> UInt64 {
    let prime: UInt64 = 0x0000_0100_0000_01b3
    var hash: UInt64 = 0xcbf2_9ce4_8422_2325
    for unsafe byte in unsafe UnsafeBufferPointer(start: qualified.utf8Start, count: qualified.utf8CodeUnitCount) {
      hash = (hash ^ UInt64(byte)) &* prime
    }
    return hash
  }

  /// The immutable ordinal of `thermalChanged` in `tessera.system`.
  public static var ordinal: UInt64 {
    ordinal(of: "tessera.system/thermalChanged")
  }

  /// Encode one thermalChanged event into caller-pinned storage. Returns
  /// `byteCount`, or nil without a partial message when the level is not one
  /// of the four LibTessera thermal states or the storage is too small.
  public static func encode(level: UInt32, into bytes: UnsafeMutableRawBufferPointer) -> Int? {
    guard level <= 3, bytes.count >= byteCount else { return nil }
    // Invariant: the caller pins mutable byte storage for this call, and the
    // count check above licenses exactly the fixed 32 bytes written here.
    // Clear the fixed small message first so every padding byte is defined,
    // including when the caller reuses a larger scratch buffer.
    guard let base = bytes.baseAddress else { return nil }
    unsafe base.initializeMemory(as: UInt8.self, repeating: 0, count: byteCount)
    unsafe put64(0, into: bytes, at: 0)  // events have no transaction
    unsafe put64(ordinal, into: bytes, at: 8)
    unsafe put32(eventFlag, into: bytes, at: 16)
    unsafe put32(protocolVersion, into: bytes, at: 20)
    unsafe put32(level, into: bytes, at: 24)
    return byteCount
  }

  /// Encode the event for a thermal band. The visible band is the physical
  /// measured band, never the stricter internal enforcement escalation that
  /// follows an unenforced frequency ceiling.
  public static func encode(band: ThermalBand, into bytes: UnsafeMutableRawBufferPointer) -> Int? {
    unsafe encode(level: thermalLevelNumber(band), into: bytes)
  }
}
