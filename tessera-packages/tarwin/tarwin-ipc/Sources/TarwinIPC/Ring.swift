// A.4: capture these fields from untrusted shared memory once at attach.
/// The wire constants of the shared-memory ring layout (Appendix A.4):
/// magic and version, the byte offsets of the producer and consumer
/// cursors and their idle flags, and the base offset of the records. The
/// fields are captured once at attach from untrusted shared memory; a ring
/// is never reinterpreted after the peer has run.
public enum RingFormat {
  public static let magic: UInt32 = 0x474e_5254
  public static let version: UInt16 = 1
  public static let requestProducer: UInt64 = 64
  public static let requestConsumer: UInt64 = 128
  public static let requestProducerIdle: UInt64 = 192
  public static let requestConsumerIdle: UInt64 = 256
  public static let completionProducer: UInt64 = 320
  public static let completionConsumer: UInt64 = 384
  public static let completionProducerIdle: UInt64 = 448
  public static let completionConsumerIdle: UInt64 = 512
  public static let records: UInt64 = 4096
}

/// The validated shape of one ring: its power-of-two entry count between
/// 64 and 65,536 and its record stride. Indices are free-running and wrap
/// by mask, so the geometry is what makes a position in the ring an exact
/// byte offset rather than a division.
public struct RingGeometry {
  public let count: UInt32
  public let stride: UInt32

  /// Whether the count and stride are a ring the wire contract admits: a
  /// power-of-two entry count from 64 to 65,536 (Tarwin §10.5 rule 4) and a
  /// record stride of 64 or 128 bytes.
  public func valid() -> Bool {
    if count < 64 || count > 65_536 { return false }
    if (count & (count - 1)) != 0 { return false }
    return stride == 64 || stride == 128
  }

  /// Whether a shared mapping of `mappingBytes` holds the ring header and
  /// both rings of this geometry. Checked once at attach; a mapping that
  /// fails it is never interpreted as a ring at all.
  public func fits(_ mappingBytes: UInt64) -> Bool {
    if !valid() { return false }
    return RingFormat.records + 2 * UInt64(count) * UInt64(stride) <= mappingBytes
  }

  // Call after fits(). Neither queue uses the header again after attach.
  /// The byte offset of one record in the mapping. The free-running index
  /// is masked to its slot by the power-of-two count, and the completion
  /// ring follows the submission ring contiguously. Valid only after
  /// `fits` has admitted the geometry.
  public func offset(_ index: UInt32, _ completion: Bool) -> UInt64 {
    let slot = index & (count - 1)
    var base = RingFormat.records
    if completion { base += UInt64(count) * UInt64(stride) }
    return base + UInt64(slot) * UInt64(stride)
  }

  public init(count: UInt32, stride: UInt32) {
    self.count = count
    self.stride = stride
  }
}

public func ringHeaderAllowed(_ magic: UInt32, _ version: UInt16, _ flags: UInt16) -> Bool {
  return magic == RingFormat.magic && version == RingFormat.version && flags == 0
}

// A.4: indices are free-running u32 counters that wrap modulo 2^32, never
// masked offsets, so every comparison here is a 32-bit difference. A ring
// has at most 65,536 entries, which keeps those differences exact across
// the wrap. Compare a peer's acquire-loaded index with its last accepted
// value.

/// Whether a producer index read from the peer is acceptable to a consumer
/// that has consumed through `consumed` and last accepted `last`: no more
/// than `count` entries are in use, and the index did not move backwards.
public func ringProducerValid(
  _ last: UInt32, _ producer: UInt32, _ consumed: UInt32, _ count: UInt32
) -> Bool {
  let used = producer &- consumed
  return used <= count && last &- consumed <= used
}

/// Whether a consumer index read from the peer is acceptable to a producer
/// that has produced through `produced` and last accepted `last`: it lies
/// between the two, so it neither moved backwards nor passed the producer.
public func ringConsumerValid(_ last: UInt32, _ consumer: UInt32, _ produced: UInt32) -> Bool {
  return consumer &- last <= produced &- last
}
