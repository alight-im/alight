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
  guard byteCount <= 65_536 else { return .memoryObject }
  guard byteCount >= 16 * 1024, pageSize != 0, pageSize & (pageSize - 1) == 0,
    address != 0, address & (pageSize - 1) == 0
  else { return .channelCopy }
  return .channelCopyOnWrite
}

/// Number of memory-object pages needed to hold an oversized payload, or
/// nil when the page geometry or byte count cannot be represented. The last
/// page is partially used when the count is not page-aligned; Memory object
/// sizes are page-granular, so no byte is split across objects.
public func largeMessageMemoryObjectPages(byteCount: UInt64, pageSize: UInt64) -> Int? {
  guard byteCount != 0, pageSize != 0, pageSize & (pageSize - 1) == 0,
    pageSize <= UInt64(Int.max)
  else { return nil }
  let whole = byteCount / pageSize
  let pages = whole + (byteCount % pageSize == 0 ? 0 : 1)
  guard pages <= UInt64(Int.max) else { return nil }
  return Int(pages)
}

/// Whether one Memory-object payload handle can be carried in a channel
/// message whose byte payload is empty. The handle array itself is the
/// transport contract: one moved Memory handle is a complete oversized
/// payload representation for users of the raw channel transport.
public func largeMessageObjectHandleFits(handleCount: Int) -> Bool {
  handleCount >= 1 && handleCount <= 64
}
