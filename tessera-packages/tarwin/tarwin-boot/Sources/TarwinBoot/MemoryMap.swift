import KCore

/// The decoded fields of one revision-1 physical memory-map descriptor.
///
/// The descriptor is a byte protocol rather than this value's memory layout.
/// `base` and `length` name a half-open physical extent, while `kind` and
/// `attributes` carry the boot protocol's numeric ownership class and firmware
/// attribute bits. Decoding the descriptor does not map, reserve or otherwise
/// take ownership of the memory it names.
public struct PhysicalRegion: Equatable, Sendable {
  /// Physical base address of the half-open region.
  public internal(set) var base: UInt64
  /// Byte length of the region.
  public internal(set) var length: UInt64
  /// Numeric memory-ownership kind assigned by the boot protocol.
  public internal(set) var kind: UInt32
  /// Firmware memory-attribute bits applying to the region.
  public internal(set) var attributes: UInt32

  /// Construct a decoded descriptor value.
  ///
  /// This initializer performs no structural validation; streaming validation
  /// through `beginMemoryMap`, `acceptRegion` and `completeMemoryMap` decides
  /// whether a sequence of descriptors is admissible.
  ///
  /// - Parameters:
  ///   - base: Physical base address of the half-open region.
  ///   - length: Byte length of the region.
  ///   - kind: Numeric memory-ownership kind assigned by the boot protocol.
  ///   - attributes: Firmware memory-attribute bits applying to the region.
  public init(base: UInt64, length: UInt64, kind: UInt32, attributes: UInt32) {
    self.base = base
    self.length = length
    self.kind = kind
    self.attributes = attributes
  }
}

/// Return one little-endian byte of the 32-byte wire form of `region`.
///
/// Bytes 0...7 encode `base`, bytes 8...15 encode `length`, bytes 16...23
/// encode `kind` and `attributes` as adjacent 32-bit fields, and bytes 24...31
/// are the zero reserved word. Offsets outside the descriptor read as zero;
/// callers that emit complete descriptors pass exactly the offsets 0...31.
///
/// - Parameters:
///   - region: Decoded descriptor to serialize.
///   - offset: Byte offset within the 32-byte descriptor.
public func regionByte(_ region: PhysicalRegion, offset: UInt64) -> UInt8 {
  var word: UInt64 = 0
  if offset < 8 {
    word = region.base
  } else if offset < 16 {
    word = region.length
  } else if offset < 24 {
    word = UInt64(region.kind) | (UInt64(region.attributes) << 32)
  }
  return UInt8((word >> ((offset & 7) * 8)) & 255)
}

/// Streaming validation state for one immutable physical memory map.
///
/// The cursor stores no copies of descriptor bytes and no ownership of the
/// memory they describe. It is advanced only by `acceptRegion`; a failure is
/// sticky so partially accepted input can never later complete as a valid map.
public struct MapCursor {
  /// Number of descriptors still expected before the map can complete.
  public internal(set) var remaining: UInt64
  /// One-past-the-end physical address of the previously accepted region.
  ///
  /// The next base must be at least this value, which requires the map to be
  /// sorted and non-overlapping while still permitting adjacent regions.
  public internal(set) var end: UInt64
  /// Whether malformed input or exhaustion has permanently failed this cursor.
  public internal(set) var failed: Bool
}

/// Begin validating a memory map of `count` 32-byte descriptors.
///
/// `available` is the number of immutable descriptor bytes the caller actually
/// pinned. A valid beginning requires a nonzero count that fits completely in
/// those bytes; either failure produces a cursor whose `failed` bit is already
/// set. This checks extent shape only and does not read or own the map memory.
///
/// - Parameters:
///   - count: Number of descriptors the boot information block declares.
///   - available: Bytes of pinned memory-map storage available to read.
public func beginMemoryMap(_ count: UInt64, available: UInt64) -> MapCursor {
  return MapCursor(remaining: count, end: 0, failed: count == 0 || count > available / 32)
}

/// Validate and consume one descriptor's four little-endian words.
///
/// Feed descriptors strictly in physical order. The extent arithmetic must be
/// representable, the base must not overlap or precede the previous region,
/// the low 32 bits of `typeAndAttributes` must name a revision-1 kind (0...10),
/// and the fourth reserved word must be zero. No RAM is released until the
/// entire immutable map has passed this check; on any false return the cursor
/// is poisoned and callers must discard all ownership conclusions from it.
///
/// - Parameters:
///   - cursor: Streaming map-validation cursor to advance.
///   - base: Physical base address decoded from bytes 0...7.
///   - length: Byte length decoded from bytes 8...15.
///   - typeAndAttributes: Combined kind/attribute word decoded from bytes 16...23.
///   - reserved: Reserved word decoded from bytes 24...31.
/// - Returns: True when the descriptor was accepted; false after sticky failure.
public func acceptRegion(
  _ cursor: inout MapCursor, base: UInt64, length: UInt64, typeAndAttributes: UInt64,
  reserved: UInt64
) -> Bool {
  if cursor.failed || cursor.remaining == 0 || base < cursor.end
    || !validExtent(base, length: length) || (typeAndAttributes & 0xffff_ffff) > 10 || reserved != 0
  {
    cursor.failed = true
    return false
  }
  cursor.end = base + length
  cursor.remaining -= 1
  return true
}

/// Return whether every declared descriptor was accepted without failure.
///
/// Completion is the point at which the immutable byte sequence becomes one
/// sorted, non-overlapping physical-memory inventory. It still does not grant
/// ownership of individual extents: later boot phases combine the inventory
/// with firmware, image, handoff and allocation evidence before releasing or
/// reserving memory.
///
/// - Parameter cursor: Cursor after all declared descriptors were fed.
public func completeMemoryMap(_ cursor: MapCursor) -> Bool {
  return !cursor.failed && cursor.remaining == 0
}
