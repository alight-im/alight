import Synchronization

// §28.2 "user trace events written by LibTessera's `Trace` calls into
// per-thread rings without system calls". One ring is one page-aligned
// region shared between that thread and the trace service. All fields are
// little-endian:
//
//   0     u32 magic 54 55 54 52 ("TUTR"), u16 version 1, u16 record bytes (256)
//   8     u32 record capacity (a power of two, 64 to 65,536), u32 zero
//   64    u64 producer head: records published since the ring was created
//   128   u64 consumer tail: records the service has taken
//   192   u64 enabled events the producer could not record
//   4096  capacity records of `UserTraceLayout.recordBytes` bytes
//
// Head and tail increase without wrapping and are reduced modulo the
// capacity. The thread publishes the head with release ordering after the
// record's bytes; the service reads it with acquire ordering. The service
// publishes the tail only after it has accepted a record. Which thread a
// ring belongs to is association state of the kernel and the trace service,
// never a byte of this writable region: user memory cannot authenticate
// itself.
public enum UserTraceRingLayout {
  public static let magic: UInt32 = 0x5254_5554
  public static let version: UInt16 = 1
  public static let pageBytes: UInt64 = 4096
  public static let headOffset: UInt64 = 64
  public static let tailOffset: UInt64 = 128
  public static let droppedOffset: UInt64 = 192
  public static let recordsOffset: UInt64 = 4096

  /// §32 ring geometry.
  public static func validCapacity(_ capacity: UInt64) -> Bool {
    capacity >= 64 && capacity <= 65_536 && capacity & (capacity - 1) == 0
  }

  /// Whole pages one ring of `capacity` records occupies.
  public static func regionBytes(capacity: UInt64) -> UInt64? {
    guard validCapacity(capacity) else { return nil }
    let bytes = recordsOffset + capacity * UserTraceLayout.recordBytes
    return (bytes + pageBytes - 1) & ~(pageBytes - 1)
  }
}

/// The producing side's shared-memory operations for one user trace ring.
/// LibTessera owns the thread object that writes events; this type owns only
/// the canonical region format and its publication ordering.
public struct UserTraceRingMemory: @unchecked Sendable {
  @usableFromInline let base: UnsafeMutableRawPointer
  public let capacity: UInt64

  /// Take `region` as a user trace ring. The region is zeroed first, so a
  /// slot the thread has not written yet never shows the service what the
  /// memory held before. A region that is not page-aligned or does not hold
  /// the whole ring is refused.
  public init?(region: UnsafeMutableRawBufferPointer, capacity: UInt64) {
    guard let bytes = UserTraceRingLayout.regionBytes(capacity: capacity),
      let base = region.baseAddress, UInt64(region.count) >= bytes,
      UInt(bitPattern: base) & UInt(UserTraceRingLayout.pageBytes - 1) == 0
    else { return nil }
    var index = 0
    while index < Int(bytes) {
      base.storeBytes(of: 0, toByteOffset: index, as: UInt8.self)
      index += 1
    }
    let header: (UInt64, UInt64) = (
      UInt64(UserTraceRingLayout.magic) | UInt64(UserTraceRingLayout.version) << 32
        | UserTraceLayout.recordBytes << 48,
      capacity
    )
    index = 0
    while index < 8 {
      base.storeBytes(
        of: UInt8(truncatingIfNeeded: header.0 >> UInt64(index * 8)), toByteOffset: index,
        as: UInt8.self)
      base.storeBytes(
        of: UInt8(truncatingIfNeeded: header.1 >> UInt64(index * 8)), toByteOffset: 8 + index,
        as: UInt8.self)
      index += 1
    }
    ringWord(base, UserTraceRingLayout.headOffset).initialize(to: Atomic<UInt64>(0))
    ringWord(base, UserTraceRingLayout.tailOffset).initialize(to: Atomic<UInt64>(0))
    ringWord(base, UserTraceRingLayout.droppedOffset).initialize(to: Atomic<UInt64>(0))
    self.base = base
    self.capacity = capacity
  }

  /// Bind a region the kernel already initialized as a canonical ring without
  /// zeroing or republishing any of its bytes. This is the producer-side form
  /// LibTessera uses after a Memory object is mapped into the process: the
  /// object lifecycle owns initialization, while the thread runtime must only
  /// validate geometry and use the ring. Nil when the header, capacity or
  /// alignment is not the exact canonical ring being bound.
  public init?(bindingInitialized region: UnsafeMutableRawBufferPointer, capacity: UInt64) {
    guard let bytes = UserTraceRingLayout.regionBytes(capacity: capacity),
      let base = region.baseAddress,
      UInt64(region.count) >= bytes,
      UInt(bitPattern: base) & UInt(UserTraceRingLayout.pageBytes - 1) == 0,
      let view = UserTraceRingView(mapping: region),
      view.capacity == capacity
    else { return nil }
    self.base = base
    self.capacity = capacity
  }

  /// The consumer's tail as the trace service last published it. Untrusted.
  @inlinable
  public func consumed() -> UInt64 {
    ringWord(base, UserTraceRingLayout.tailOffset).pointee.load(ordering: .acquiring)
  }

  /// Store byte `index` of record slot `slot`. Out-of-ring positions are
  /// ignored rather than written.
  @inlinable
  public func write(_ slot: UInt64, _ index: UInt64, _ byte: UInt8) {
    guard slot < capacity, index < UserTraceLayout.recordBytes else { return }
    base.storeBytes(
      of: byte,
      toByteOffset: Int(
        UserTraceRingLayout.recordsOffset + slot * UserTraceLayout.recordBytes + index),
      as: UInt8.self)
  }

  /// Publish the producer head once a record's bytes are all present.
  @inlinable
  public func publish(_ head: UInt64) {
    ringWord(base, UserTraceRingLayout.headOffset).pointee.store(head, ordering: .releasing)
  }

  /// Count one enabled event that did not reach the ring.
  @inlinable
  public func countDropped() {
    ringWord(base, UserTraceRingLayout.droppedOffset).pointee.wrappingAdd(1, ordering: .relaxed)
  }
}

/// One thread's producing end of a canonical user trace ring: the validated
/// producer and the shared-memory publication operations composed together.
/// This is the boundary a thread runtime or LibTessera composition uses after
/// the kernel has created and mapped the ring's Memory object. It owns no
/// allocation and performs no system call; it only guarantees that every
/// write uses the same ring tail, slot bytes, release publication and shared
/// dropped-event count.
public struct UserTraceThreadRing: ~Copyable {
  public private(set) var producer: UserTraceProducer
  public let memory: UserTraceRingMemory

  /// Initialize `region` as the canonical ring of `thread`. Nil when the
  /// geometry or alignment is not one §28.2 ring. The caller keeps the Memory
  /// object storage alive and publishes the region to the thread only after
  /// this initialization succeeds.
  public init?(region: UnsafeMutableRawBufferPointer, capacity: UInt64, thread: UInt64) {
    guard let memory = UserTraceRingMemory(region: region, capacity: capacity),
      let producer = UserTraceProducer(thread: thread, capacity: capacity)
    else { return nil }
    self.memory = memory
    self.producer = producer
  }

  /// Bind a ring already initialized by the kernel object lifecycle without
  /// zeroing it. This is the canonical LibTessera/thread-runtime entry point
  /// for a process mapping of a ring Memory object: initialization happened
  /// before the mapping existed, while this value only admits the exact wire
  /// geometry and performs later writes without a system call.
  public init?(
    bindingInitialized region: UnsafeMutableRawBufferPointer,
    capacity: UInt64, thread: UInt64
  ) {
    guard let memory = UserTraceRingMemory(
      bindingInitialized: region, capacity: capacity),
      let producer = UserTraceProducer(thread: thread, capacity: capacity)
    else { return nil }
    self.memory = memory
    self.producer = producer
  }

  /// Write one already classified LibTessera trace operation. A disabled
  /// category returns before timestamp or content evaluation; a full ring
  /// drops the new event and counts it in the shared header exactly once.
  public mutating func write(
    enabled: Bool, currentThread: UInt64, _ monotonic: () -> UInt64, _ kind: UserTraceKind,
    _ value: UInt64, _ phase: UInt8,
    _ categoryBytes: UInt64, _ categoryByte: (UInt64) -> UInt8,
    _ nameBytes: UInt64, _ nameByte: (UInt64) -> UInt8,
    _ argsBytes: UInt64, _ argsByte: (UInt64) -> UInt8
  ) -> UserTraceWriteResult {
    let result = producer.write(
      enabled: enabled, currentThread: currentThread, monotonic, kind, value, phase,
      categoryBytes, categoryByte, nameBytes, nameByte, argsBytes, argsByte,
      tail: { memory.consumed() },
      writeByte: { memory.write($0, $1, $2) },
      publish: { memory.publish($0) })
    if result == .full { memory.countDropped() }
    return result
  }
}

/// The trace service's side of one mapped user trace ring. Nothing in the
/// region is trusted beyond what `init` checked: the head is validated by
/// the drain cursor against its own position, and records by the record
/// parser.
public struct UserTraceRingView: @unchecked Sendable {
  let base: UnsafeMutableRawPointer
  public let capacity: UInt64

  /// Nil unless `mapping` starts with a version-1 user trace ring header
  /// whose geometry fits inside the mapping.
  public init?(mapping: UnsafeMutableRawBufferPointer) {
    guard let base = mapping.baseAddress,
      UInt64(mapping.count) >= UserTraceRingLayout.recordsOffset,
      UInt(bitPattern: base) & 7 == 0
    else { return nil }
    var first: UInt64 = 0
    var second: UInt64 = 0
    var index = 0
    while index < 8 {
      first |= UInt64(base.load(fromByteOffset: index, as: UInt8.self)) << UInt64(index * 8)
      second |= UInt64(base.load(fromByteOffset: 8 + index, as: UInt8.self)) << UInt64(index * 8)
      index += 1
    }
    guard first & 0xffff_ffff == UInt64(UserTraceRingLayout.magic),
      (first >> 32) & 0xffff == UInt64(UserTraceRingLayout.version),
      first >> 48 == UserTraceLayout.recordBytes, second >> 32 == 0,
      let bytes = UserTraceRingLayout.regionBytes(capacity: second),
      UInt64(mapping.count) >= bytes
    else { return nil }
    self.base = base
    capacity = second
  }

  /// Records the thread has published.
  public func head() -> UInt64 {
    ringWord(base, UserTraceRingLayout.headOffset).pointee.load(ordering: .acquiring)
  }

  /// Byte `index` of record slot `slot`; nil outside the ring.
  public func copyByte(_ slot: UInt64, _ index: UInt64) -> UInt8? {
    guard slot < capacity, index < UserTraceLayout.recordBytes else { return nil }
    return base.load(
      fromByteOffset: Int(
        UserTraceRingLayout.recordsOffset + slot * UserTraceLayout.recordBytes + index),
      as: UInt8.self)
  }

  /// Records already taken from the ring.
  public func tail() -> UInt64 {
    ringWord(base, UserTraceRingLayout.tailOffset).pointee.load(ordering: .acquiring)
  }

  /// Give the thread back every slot before `consumed`.
  public func releaseTail(_ consumed: UInt64) {
    ringWord(base, UserTraceRingLayout.tailOffset).pointee.store(consumed, ordering: .releasing)
  }

  /// Enabled events the thread counted as dropped.
  public var dropped: UInt64 {
    ringWord(base, UserTraceRingLayout.droppedOffset).pointee.load(ordering: .relaxed)
  }
}


/// One stable copy of a fixed user trace record. Validation and the service's
/// output read these bytes, never the shared slot a second time: user memory
/// may change while it is being read, but it cannot change the evidence the
/// service accepted after validation.
public struct UserTraceRecord: Sendable {
  public let header: UserTraceRecordHeader
  public let bytes: InlineArray<256, UInt8>

  init(header: UserTraceRecordHeader, bytes: InlineArray<256, UInt8>) {
    self.header = header
    self.bytes = bytes
  }

  /// Byte `index` of the accepted record, zero outside the fixed record.
  public func byte(_ index: UInt64) -> UInt8 {
    index < UserTraceLayout.recordBytes ? bytes[Int(index)] : 0
  }
}

public enum UserTraceDrainResult: Equatable {
  case empty, progress, backpressure, invalid
}

/// The trace service's composed end of one mapped canonical user trace ring.
/// The value binds the untrusted shared view to the service cursor and always
/// resumes that cursor from the ring's published tail, as OB-091 requires of
/// a replacement service. It owns no mapping and performs no system call; the
/// service keeps the Memory object mapping alive for exactly the time it uses
/// this value.
public struct UserTraceServiceRing: ~Copyable {
  public let view: UserTraceRingView
  public private(set) var drain: UserTraceDrain

  /// Take `mapping` as one canonical ring. Nil when its self-describing
  /// header or geometry is not a version-1 user trace ring.
  public init?(mapping: UnsafeMutableRawBufferPointer) {
    guard let view = UserTraceRingView(mapping: mapping),
      let drain = UserTraceDrain(capacity: view.capacity, consumed: view.tail())
    else { return nil }
    self.view = view
    self.drain = drain
  }

  /// Take at most one record. Validation and sink backpressure are completed
  /// before the shared tail moves, so malformed or undelivered evidence is
  /// never skipped silently.
  public mutating func step(
    sink: (UInt64, borrowing UserTraceRecord) -> Bool
  ) -> UserTraceDrainResult {
    drain.step(
      head: view.head(), copyByte: { view.copyByte($0, $1) }, sink: sink,
      releaseTail: { view.releaseTail($0) })
  }
}

/// The trace-service cursor for one per-thread user trace ring. Validation
/// and output backpressure happen before the shared consumer tail moves:
/// malformed or undelivered evidence can never be skipped silently. The drain
/// copies the fixed record once after acquiring the head; validation and the
/// sink read that snapshot, so writable user memory cannot change evidence
/// between validation and output. A correct producer cannot reuse the slot
/// until this tail moves.
public struct UserTraceDrain: ~Copyable {
  public let capacity: UInt64
  public private(set) var consumed: UInt64 = 0

  public init?(capacity: UInt64, consumed: UInt64 = 0) {
    guard UserTraceRingLayout.validCapacity(capacity) else { return nil }
    self.capacity = capacity
    self.consumed = consumed
  }

  /// Take at most one record. `sink` receives the record's slot and its
  /// already validated fixed record snapshot; returning false is service backpressure,
  /// not evidence consumed.
  public mutating func step(
    head: UInt64,
    copyByte: (UInt64, UInt64) -> UInt8?,
    sink: (UInt64, borrowing UserTraceRecord) -> Bool,
    releaseTail: (UInt64) -> Void
  ) -> UserTraceDrainResult {
    guard head >= consumed, head - consumed <= capacity else { return .invalid }
    guard head != consumed else { return .empty }
    let slot = consumed & (capacity - 1)
    var bytes: InlineArray<256, UInt8> = .init(repeating: 0)
    var missing = false
    var index = 0
    while index < Int(UserTraceLayout.recordBytes) {
      guard let byte = copyByte(slot, UInt64(index)) else {
        missing = true
        break
      }
      bytes[index] = byte
      index += 1
    }
    guard !missing, let header = parseUserTraceRecord({ bytes[Int($0)] }) else { return .invalid }
    let record = UserTraceRecord(header: header, bytes: bytes)
    guard sink(slot, record) else { return .backpressure }
    consumed += 1
    releaseTail(consumed)
    return .progress
  }
}
