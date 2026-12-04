/// Service/user-space cursor for one probe ring map. The kernel producer owns
/// the head; this consumer owns only its private cursor and the shared tail
/// release. A record is copied into fixed scratch in full before the consumer
/// callback runs, so a missing or torn shared-memory read never becomes a
/// partial probe record and output backpressure cannot skip it.
public enum ProbeRingConsumeResult: Equatable, Sendable {
  case empty, progress, backpressure, invalid
}

public struct ProbeRingConsumer: ~Copyable {
  public let capacity: UInt64
  public let recordBytes: Int
  public private(set) var consumed: UInt64 = 0
  public private(set) var valid = true

  public init?(shape: ProbeMapShape) {
    guard shape.kind == .ring, validProbeMapShape(shape) else { return nil }
    capacity = shape.capacity
    recordBytes = Int(shape.elementSize)
  }

  /// A consumer whose next record is `consumed`. The shared-memory view uses
  /// this for a replacement service: it resumes at the ring's published tail
  /// rather than replaying records its predecessor already released.
  public init?(shape: ProbeMapShape, consumed: UInt64) {
    guard shape.kind == .ring, validProbeMapShape(shape) else { return nil }
    capacity = shape.capacity
    recordBytes = Int(shape.elementSize)
    self.consumed = consumed
  }

  /// Consume one record. `head` must be acquired before `copyByte` reads the
  /// shared slot. `copyByte` is indexed by ring slot and byte offset inside the
  /// fixed record. `sink` receives the exact record byte count and a reader
  /// over fixed scratch; returning false is backpressure. The shared consumer
  /// tail is released only after a complete record is accepted.
  public mutating func step(
    head: UInt64,
    copyByte: (UInt64, UInt64) -> UInt8?,
    sink: (UInt64, (UInt64) -> UInt8) -> Bool,
    releaseTail: (UInt64) -> Void
  ) -> ProbeRingConsumeResult {
    guard valid else { return .invalid }
    guard head >= consumed, head - consumed <= capacity else {
      valid = false
      return .invalid
    }
    guard head != consumed else { return .empty }
    let slot = consumed & (capacity - 1)
    var record: InlineArray<256, UInt8> = .init(repeating: 0)
    var missing = false
    var index = 0
    while index < recordBytes {
      if let byte = copyByte(slot, UInt64(index)) {
        record[index] = byte
      } else {
        missing = true
      }
      index += 1
    }
    if missing {
      valid = false
      return .invalid
    }
    let accepted = sink(
      UInt64(recordBytes),
      { index in index < UInt64(recordBytes) ? record[Int(index)] : 0 })
    guard accepted else { return .backpressure }
    consumed += 1
    releaseTail(consumed)
    return .progress
  }
}
