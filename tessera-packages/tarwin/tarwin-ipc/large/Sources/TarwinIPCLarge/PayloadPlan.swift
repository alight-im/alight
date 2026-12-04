/// How one payload crosses a channel under Tarwin §16.1 and LibTessera
/// §10.1. This is transport planning only: the object-passing path means the
/// payload lives in a Memory object whose handle is one of the message's
/// moved handles; it is not a hidden secondary wire format.
public enum LargeMessagePayloadPath: Equatable, Sendable {
  /// The byte string is the channel message. Up to the copy-on-write
  /// threshold, or at an unaligned address, the kernel copies it once into
  /// the bounded channel queue.
  case channelCopy
  /// The byte string is the channel message and its page-aligned pages are
  /// snapshotted copy-on-write instead of copied.
  case channelCopyOnWrite
  /// The byte string is too large for a channel message. It travels as the
  /// contents of a Memory object passed as a handle inside a message.
  case memoryObject
  /// The byte string is too large for a channel message and also exceeds the
  /// one Memory-object representation Tarwin admits.
  case unrepresentable
}

/// Choose the transport path of `byteCount` bytes at user `address`.
///
/// A payload over the wire limit never enters the channel byte path, even
/// partially. At exactly the limit it still fits. Copy-on-write eligibility
/// is the same rule the channel engine uses: at least 16 KiB, page-aligned
/// start, a power-of-two nonzero page size; the final page may be partial.
public func largeMessagePayloadPath(
  address: UInt64, byteCount: UInt64, pageSize: UInt64
) -> LargeMessagePayloadPath {
  guard byteCount <= 65_536 else {
    return largeMessageMemoryObjectPlan(byteCount: byteCount, pageSize: pageSize) == nil
      ? .unrepresentable : .memoryObject
  }
  guard byteCount >= 16 * 1024, pageSize != 0, pageSize & (pageSize - 1) == 0,
    address != 0, address & (pageSize - 1) == 0
  else { return .channelCopy }
  return .channelCopyOnWrite
}

/// The largest Memory object Tarwin admits (section 32). An oversized
/// payload is carried by one Memory handle; a payload whose bytes cannot fit
/// in one object therefore has no raw large-message representation.
public var largeMessageMemoryObjectByteLimit: UInt64 { 1 << 46 }

/// Number of memory-object pages needed to hold a payload, or nil when the
/// page geometry or byte count cannot be represented in one Memory object.
/// The last page is partially used when the count is not page-aligned;
/// Memory object sizes are page-granular, so no byte is split across objects.
public func largeMessageMemoryObjectPages(byteCount: UInt64, pageSize: UInt64) -> Int? {
  guard byteCount != 0, pageSize != 0, pageSize & (pageSize - 1) == 0,
    pageSize <= UInt64(Int.max)
  else { return nil }
  let whole = byteCount / pageSize
  let pages = whole + (byteCount % pageSize == 0 ? 0 : 1)
  guard pages <= UInt64(Int.max), pages <= UInt64.max / pageSize else { return nil }
  let objectBytes = pages * pageSize
  guard objectBytes <= largeMessageMemoryObjectByteLimit else { return nil }
  return Int(pages)
}

/// The exact geometry of the one Memory object that carries an oversized
/// payload. The payload occupies bytes `[0, byteCount)` of the object; the
/// rest of the final page is object slack, never part of the payload.
public struct LargeMessageMemoryObjectPlan: Equatable, Sendable {
  public let byteCount: UInt64
  public let pageSize: UInt64
  public let pageCount: Int
  public let objectBytes: UInt64
  /// Payload bytes used in the final page. This is `pageSize` when the
  /// payload ends exactly on a page boundary.
  public let finalPageBytes: UInt64
  /// Bytes of the object after the payload. They exist because object sizes
  /// are page-granular; they are not evidence of more payload bytes.
  public var slackBytes: UInt64 { objectBytes - byteCount }
}

/// Plan the Memory-object representation of a payload larger than one
/// channel message. Nil means this is not an oversized payload, the geometry
/// is invalid, or no single Memory object of Tarwin's size limit can carry it.
/// The function performs fixed arithmetic only: its cost does not grow with
/// the payload.
public func largeMessageMemoryObjectPlan(
  byteCount: UInt64, pageSize: UInt64
) -> LargeMessageMemoryObjectPlan? {
  guard byteCount > 65_536,
    let pages = largeMessageMemoryObjectPages(byteCount: byteCount, pageSize: pageSize)
  else { return nil }
  let objectBytes = UInt64(pages) * pageSize
  let remainder = byteCount % pageSize
  return LargeMessageMemoryObjectPlan(
    byteCount: byteCount, pageSize: pageSize, pageCount: pages,
    objectBytes: objectBytes, finalPageBytes: remainder == 0 ? pageSize : remainder)
}

/// The complete transport decision for one byte string. Unlike
/// `LargeMessagePayloadPath`, this carries the exact capture or object
/// geometry and distinguishes an oversized payload that no single Memory
/// object can represent.
public enum LargeMessageWritePlan: Equatable, Sendable {
  /// Copy the bytes once into the bounded channel queue.
  case channelCopy(byteCount: Int)
  /// Transfer the bytes copy-on-write. `capturePages` is the page-granular
  /// snapshot extent; the final page may be partial in the message.
  case channelCopyOnWrite(byteCount: Int, capturePages: Int)
  /// Carry the bytes in one Memory object passed as a message handle.
  case memoryObject(LargeMessageMemoryObjectPlan)
  /// The payload is oversized but exceeds what the one Memory-object
  /// representation admitted by Tarwin can hold.
  case unrepresentable
}

/// Choose and size the transport of `byteCount` bytes at user `address`.
/// At exactly the channel limit the channel byte path is still legal. Above
/// it, no byte prefix enters the channel as the payload: the representation
/// is the Memory-object handle, or the payload is unrepresentable.
public func largeMessageWritePlan(
  address: UInt64, byteCount: UInt64, pageSize: UInt64
) -> LargeMessageWritePlan {
  guard byteCount <= 65_536 else {
    guard let plan = largeMessageMemoryObjectPlan(byteCount: byteCount, pageSize: pageSize)
    else { return .unrepresentable }
    return .memoryObject(plan)
  }
  let bytes = Int(byteCount)
  guard byteCount >= 16 * 1024, pageSize != 0, pageSize & (pageSize - 1) == 0,
    address != 0, address & (pageSize - 1) == 0,
    let pages = largeMessageMemoryObjectPages(byteCount: byteCount, pageSize: pageSize)
  else { return .channelCopy(byteCount: bytes) }
  return .channelCopyOnWrite(byteCount: bytes, capturePages: pages)
}

/// Whether one Memory-object payload handle can be carried in a channel
/// message whose byte payload is empty. The handle array itself is the
/// transport contract: one moved Memory handle is a complete oversized
/// payload representation for users of the raw channel transport.
public func largeMessageObjectHandleFits(handleCount: Int) -> Bool {
  handleCount >= 1 && handleCount <= 64
}
