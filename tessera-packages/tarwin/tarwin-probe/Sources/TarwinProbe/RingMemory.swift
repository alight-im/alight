import Synchronization

// §27.2 rings to user space, in the shared Memory-object layout of PR-049.
// The kernel producer owns the count of records written; the service or user
// consumer owns the count read. The two counters are on separate cache lines
// and fixed-size records begin after them:
//
//   0    u64 records written (the producer head)
//   64   u64 records read (the consumer tail)
//   128  capacity records of the map's element size
//
// Counts are monotonic sequence numbers reduced modulo the power-of-two
// capacity to find a slot. The layout carries no magic or version: the Memory
// object's size, the signed map declaration and attachment already authenticate
// its shape, and user-writable bytes could never authenticate themselves.
public enum ProbeRingMemoryLayout {
  public static let headOffset: UInt64 = 0
  public static let tailOffset: UInt64 = 64
  public static let slotsOffset: UInt64 = 128

  /// Bytes one shared Memory object needs for a ring of `shape`.
  public static func memoryBytes(shape: ProbeMapShape) -> UInt64? {
    guard shape.kind == .ring, validProbeMapShape(shape) else { return nil }
    let slots = shape.capacity * shape.elementSize
    guard slots <= UInt64.max - slotsOffset else { return nil }
    return slotsOffset + slots
  }

  /// Offset of byte `byte` of the record in `slot`, or nil outside the ring.
  public static func byteOffset(shape: ProbeMapShape, slot: UInt64, byte: UInt64) -> UInt64? {
    guard memoryBytes(shape: shape) != nil, slot < shape.capacity, byte < shape.elementSize
    else { return nil }
    return slotsOffset + slot * shape.elementSize + byte
  }
}

@inlinable @inline(__always)
func probeRingMemoryWord(
  _ base: UnsafeMutableRawPointer, _ offset: UInt64
) -> UnsafeMutablePointer<Atomic<UInt64>> {
  (base + Int(offset)).assumingMemoryBound(to: Atomic<UInt64>.self)
}

/// Validate the shared ring's extent and alignment and return its record
/// storage. The returned buffer begins at byte 128 of the Memory object and is
/// exactly the backing extent `ProbeRingMap` takes.
public func probeRingMemorySlots(
  _ memory: UnsafeMutableRawBufferPointer, shape: ProbeMapShape
) -> UnsafeMutableRawBufferPointer? {
  guard let base = memory.baseAddress, let bytes = ProbeRingMemoryLayout.memoryBytes(shape: shape),
    UInt64(memory.count) >= bytes, UInt(bitPattern: base) & 7 == 0
  else { return nil }
  return UnsafeMutableRawBufferPointer(
    start: base + Int(ProbeRingMemoryLayout.slotsOffset),
    count: Int(bytes - ProbeRingMemoryLayout.slotsOffset))
}

/// Set the shared producer and consumer cursors of one ring memory to zero.
/// This is the attach-time transition: after it, every record byte older than
/// the attachment is unreachable because both sequence numbers begin at zero.
@discardableResult
public func resetProbeRingMemoryCursors(
  _ memory: UnsafeMutableRawBufferPointer, shape: ProbeMapShape
) -> Bool {
  guard let base = memory.baseAddress,
    let bytes = ProbeRingMemoryLayout.memoryBytes(shape: shape),
    UInt64(memory.count) >= bytes, UInt(bitPattern: base) & 7 == 0
  else { return false }
  probeRingMemoryWord(base, ProbeRingMemoryLayout.headOffset).pointee.store(
    0, ordering: .releasing)
  probeRingMemoryWord(base, ProbeRingMemoryLayout.tailOffset).pointee.store(
    0, ordering: .releasing)
  return true
}

/// Initialize one shared ring memory for attachment: both cursors zero and
/// every record slot zero. Returning false writes nothing.
@discardableResult
public func initializeProbeRingMemory(
  _ memory: UnsafeMutableRawBufferPointer, shape: ProbeMapShape
) -> Bool {
  guard resetProbeRingMemoryCursors(memory, shape: shape),
    let slots = probeRingMemorySlots(memory, shape: shape), let base = slots.baseAddress
  else { return false }
  base.initializeMemory(as: UInt8.self, repeating: 0, count: slots.count)
  return true
}

/// The service or user-space end of a probe ring's shared memory. One value
/// owns the private consume cursor for its mapping; a replacement service
/// starts at the shared tail, so it neither replays records the previous
/// consumer released nor skips records still published. Every step acquires
/// the shared head, copies one complete fixed-size record before invoking the
/// sink, and releases the shared tail only after the sink accepts it.
public struct ProbeRingMemoryView: ~Copyable, @unchecked Sendable {
  private let base: UnsafeMutableRawPointer
  public let capacity: UInt64
  public let recordBytes: UInt64
  private var consumer: ProbeRingConsumer

  /// Nil when `mapping` is not aligned and large enough for `shape`, or when
  /// its shared cursors cannot describe a ring state. The initial private
  /// cursor is the shared tail.
  public init?(mapping: UnsafeMutableRawBufferPointer, shape: ProbeMapShape) {
    guard let base = mapping.baseAddress,
      let bytes = ProbeRingMemoryLayout.memoryBytes(shape: shape),
      UInt64(mapping.count) >= bytes, UInt(bitPattern: base) & 7 == 0
    else { return nil }
    let head = probeRingMemoryWord(base, ProbeRingMemoryLayout.headOffset).pointee.load(
      ordering: .acquiring)
    let tail = probeRingMemoryWord(base, ProbeRingMemoryLayout.tailOffset).pointee.load(
      ordering: .acquiring)
    guard tail <= head, head - tail <= shape.capacity,
      let consumer = ProbeRingConsumer(shape: shape, consumed: tail)
    else { return nil }
    self.base = base
    capacity = shape.capacity
    recordBytes = shape.elementSize
    self.consumer = consumer
  }

  /// Records the kernel has published.
  public func head() -> UInt64 {
    probeRingMemoryWord(base, ProbeRingMemoryLayout.headOffset).pointee.load(
      ordering: .acquiring)
  }

  /// Records this consumer lineage has released.
  public func tail() -> UInt64 {
    probeRingMemoryWord(base, ProbeRingMemoryLayout.tailOffset).pointee.load(
      ordering: .acquiring)
  }

  /// The private cursor's next record sequence number.
  public var consumed: UInt64 { consumer.consumed }
  /// False after shared memory failed validation; the view stays invalid.
  public var valid: Bool { consumer.valid }

  /// Consume one record. `sink` receives a stable fixed-scratch snapshot; its
  /// false answer is backpressure and leaves both cursors where they were.
  public mutating func step(
    sink: (UInt64, (UInt64) -> UInt8) -> Bool
  ) -> ProbeRingConsumeResult {
    consumer.step(
      head: head(),
      copyByte: { slot, byte in
        guard slot < capacity, byte < recordBytes else { return nil }
        let offset = ProbeRingMemoryLayout.slotsOffset + slot * recordBytes + byte
        return base.load(fromByteOffset: Int(offset), as: UInt8.self)
      },
      sink: sink,
      releaseTail: { tail in
        probeRingMemoryWord(base, ProbeRingMemoryLayout.tailOffset).pointee.store(
          tail, ordering: .releasing)
      })
  }
}
