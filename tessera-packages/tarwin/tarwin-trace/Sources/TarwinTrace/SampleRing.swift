import Synchronization

// §28.3 performance-sample transport. One sampling PerformanceSession owns
// one kernel-backed byte ring. The ring is deliberately byte-oriented because
// OB-021 records are tightly packed variable-length evidence: fixed slots
// would either publish padding or waste most of the ring behind short chains.
// All fields are little-endian:
//
//   0     u32 magic 54 50 53 52 ("TPSR"), u16 version 1,
//         u16 maximum record bytes (2,072)
//   8     u32 ring byte capacity (a power of two, 4,096 to 65,536), u32 zero
//   64    u64 producer head: sample bytes published since creation
//   128   u64 consumer tail: sample bytes the owner has taken
//   192   u64 samples lost (ring full, or the ring was being written)
//   256   u64 waiting: the owner or trace service stores 1 before it
//         sleeps; the kernel clears it when it publishes a sample so the
//         composition can wake that reader
//   4096  capacity bytes of tightly packed OB-021 records, wrapping circularly
//
// Head and tail count bytes without wrapping. The producer publishes head
// with release ordering only after every byte of one whole record is present;
// the consumer treats tail as untrusted, copies a stable record after acquiring
// head, and releases tail only after delivery. A record may straddle the end
// of the circular byte storage; this is representation, never evidence a
// consumer can observe as two records.
public enum PerformanceSampleRingLayout {
  public static let magic: UInt32 = 0x5253_5054
  public static let version: UInt16 = 1
  public static let pageBytes: UInt64 = 4096
  public static let headOffset: UInt64 = 64
  public static let tailOffset: UInt64 = 128
  public static let lostOffset: UInt64 = 192
  public static let waitingOffset: UInt64 = 256
  public static let recordsOffset: UInt64 = 4096

  /// Byte geometry of a sample ring. The lower bound admits one longest
  /// record with useful slack; the upper bound keeps a session ring inside
  /// the train's fixed-memory ring regime. Capacity is a power of two so the
  /// hit path is one mask, never a division.
  public static func validCapacity(_ capacity: UInt64) -> Bool {
    capacity >= 4096 && capacity <= 65_536 && capacity & (capacity - 1) == 0
  }

  /// Whole pages a ring of `capacity` bytes occupies.
  public static func regionBytes(capacity: UInt64) -> UInt64? {
    guard validCapacity(capacity) else { return nil }
    let bytes = recordsOffset + capacity
    return (bytes + pageBytes - 1) & ~(pageBytes - 1)
  }
}

/// The kernel's side of one performance-sample ring region. The composition
/// owns who may map the region; this value owns only canonical initialization
/// and byte publication. A region is zeroed before its header is written so
/// no previous kernel bytes can become uncommitted sample evidence.
public struct PerformanceSampleRingMemory: @unchecked Sendable {
  @usableFromInline let base: UnsafeMutableRawPointer
  public let capacity: UInt64

  /// Take `region` as a sample ring. Nil when the region is not page-aligned
  /// or cannot hold the self-describing ring of `capacity` bytes.
  public init?(region: UnsafeMutableRawBufferPointer, capacity: UInt64) {
    guard let bytes = PerformanceSampleRingLayout.regionBytes(capacity: capacity),
      let base = region.baseAddress, UInt64(region.count) >= bytes,
      UInt(bitPattern: base) & UInt(PerformanceSampleRingLayout.pageBytes - 1) == 0
    else { return nil }
    var index = 0
    while index < Int(bytes) {
      base.storeBytes(of: 0, toByteOffset: index, as: UInt8.self)
      index += 1
    }
    let header: (UInt64, UInt64) = (
      UInt64(PerformanceSampleRingLayout.magic)
        | UInt64(PerformanceSampleRingLayout.version) << 32
        | PerformanceSampleLayout.recordBytes << 48,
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
    ringWord(base, PerformanceSampleRingLayout.headOffset).initialize(to: Atomic<UInt64>(0))
    ringWord(base, PerformanceSampleRingLayout.tailOffset).initialize(to: Atomic<UInt64>(0))
    ringWord(base, PerformanceSampleRingLayout.lostOffset).initialize(to: Atomic<UInt64>(0))
    ringWord(base, PerformanceSampleRingLayout.waitingOffset).initialize(to: Atomic<UInt64>(0))
    self.base = base
    self.capacity = capacity
  }

  /// The consumer's byte tail as last published. Untrusted shared state.
  @inlinable
  public func consumed() -> UInt64 {
    ringWord(base, PerformanceSampleRingLayout.tailOffset).pointee.load(ordering: .acquiring)
  }

  /// Store byte `index` of the record beginning at monotonic byte position
  /// `position`. Positions are reduced modulo the circular byte capacity.
  @inlinable
  public func write(position: UInt64, index: UInt64, byte: UInt8) {
    let at = (position + index) & (capacity - 1)
    base.storeBytes(
      of: byte, toByteOffset: Int(PerformanceSampleRingLayout.recordsOffset + at), as: UInt8.self)
  }

  /// Read byte `index` of the record beginning at monotonic byte position
  /// `position`, using the same circular reduction as writes.
  @inlinable
  public func read(position: UInt64, index: UInt64) -> UInt8 {
    let at = (position + index) & (capacity - 1)
    return base.load(
      fromByteOffset: Int(PerformanceSampleRingLayout.recordsOffset + at), as: UInt8.self)
  }

  /// Publish the producer head once a complete record's bytes are present.
  /// The result is true for the single publication that consumes the
  /// reader's waiting indication; the wake itself belongs to the kernel
  /// composition, never to this shared-memory writer.
  @discardableResult
  @inlinable
  public func publish(_ head: UInt64) -> Bool {
    ringWord(base, PerformanceSampleRingLayout.headOffset).pointee.store(
      head, ordering: .releasing)
    let word = ringWord(base, PerformanceSampleRingLayout.waitingOffset)
    guard word.pointee.load(ordering: .sequentiallyConsistent) != 0 else { return false }
    return word.pointee.exchange(0, ordering: .sequentiallyConsistent) != 0
  }

  /// Count one sample that did not reach the ring.
  @inlinable
  public func countLost() {
    ringWord(base, PerformanceSampleRingLayout.lostOffset).pointee.wrappingAdd(
      1, ordering: .relaxed)
  }
}

/// The complete scheduling-relevant result of one sample-ring write.
/// `wakeReader` is true only when a stored sample consumed the reader's
/// waiting indication. Session admission failure, malformed input and
/// transport loss never consume that indication.
public struct PerformanceSampleRingWrite: Equatable, Sendable {
  public let result: PerformanceSampleRingWriteResult
  public let wakeReader: Bool

  public init(_ result: PerformanceSampleRingWriteResult, wakeReader: Bool = false) {
    self.result = result
    self.wakeReader = wakeReader
  }
}

public enum PerformanceSampleRingWriteResult: Equatable, Sendable {
  /// The input was not one complete canonical OB-021 record.
  case invalid
  /// No active authorized in-scope session sample existed.
  case noSample
  /// Another CPU or interrupt is writing the ring; the sample is lost.
  case busy
  /// The owner has not consumed enough bytes; the sample is lost.
  case full
  case stored
}

/// The single producing end of one session's sample ring. Process- and
/// system-wide sessions can overflow on several CPUs, so admission is one
/// bounded atomic writer word. A writer that loses admission never waits for
/// the ring in the counter-interrupt path; the sample is counted lost rather
/// than risking a nested or unbounded interrupt-critical section.
public struct PerformanceSampleRingProducer: ~Copyable, @unchecked Sendable {
  public let memory: PerformanceSampleRingMemory
  private var produced: UInt64 = 0
  private let writer = Atomic<UInt32>(0)

  /// Attempts a writer makes to take the ring from another CPU before the
  /// sample is counted as lost.
  static let writerAttempts: UInt32 = 65_536

  public init(memory: PerformanceSampleRingMemory) {
    self.memory = memory
  }

  /// Bytes published since creation.
  public var producedBytes: UInt64 { produced }

  private func acquire(cpu: UInt64) -> Bool {
    let mine = UInt32(truncatingIfNeeded: cpu) + 1
    var attempt: UInt32 = 0
    while attempt < PerformanceSampleRingProducer.writerAttempts {
      let (exchanged, holder) = writer.compareExchange(
        expected: 0, desired: mine, ordering: .acquiringAndReleasing)
      if exchanged { return true }
      if holder == mine { return false }
      attempt += 1
    }
    return false
  }

  private func releaseWriter() {
    writer.store(0, ordering: .releasing)
  }

  /// Publish one already serialized sample record. The claimed length must be
  /// inside the canonical record bound; bytes are copied circularly into the
  /// still-unpublished reservation and the exact shared bytes are then
  /// validated as one canonical record before head moves. Validation therefore
  /// cannot pass one byte sequence while publishing another. A tail no
  /// consumer could have reached makes the ring full, never a write outside
  /// the ring.
  public mutating func publishRecordDetailed(
    cpu: UInt64, length: UInt64, byte: (UInt64) -> UInt8
  ) -> PerformanceSampleRingWrite {
    guard cpu < 4096, length >= PerformanceSampleLayout.headerBytes,
      length <= PerformanceSampleLayout.recordBytes
    else { return .init(.invalid) }
    guard acquire(cpu: cpu) else {
      memory.countLost()
      return .init(.busy)
    }
    let consumed = memory.consumed()
    guard consumed <= produced, produced - consumed <= memory.capacity,
      produced <= UInt64.max - length,
      produced - consumed + length <= memory.capacity
    else {
      releaseWriter()
      memory.countLost()
      return .init(.full)
    }
    var index: UInt64 = 0
    while index < length {
      memory.write(position: produced, index: index, byte: byte(index))
      index += 1
    }
    guard parsePerformanceSample(length, { memory.read(position: produced, index: $0) }) != nil
    else {
      releaseWriter()
      return .init(.invalid)
    }
    produced += length
    let wakeReader = memory.publish(produced)
    releaseWriter()
    return .init(.stored, wakeReader: wakeReader)
  }

  /// Publish one record and report only its transport result. Compositions
  /// that service readers use `publishRecordDetailed` so the reader wake is
  /// not silently discarded.
  public mutating func publishRecord(
    cpu: UInt64, length: UInt64, byte: (UInt64) -> UInt8
  ) -> PerformanceSampleRingWriteResult {
    publishRecordDetailed(cpu: cpu, length: length, byte: byte).result
  }

  /// Serialize and publish the sample of one active session overflow.
  /// `scratch` is fixed caller-owned kernel memory of at least the maximum
  /// record size. It is never published: a malformed or unauthorized sample
  /// leaves no partial record in shared memory, while a valid record is
  /// validated once more before the ring reserves bytes for it.
  public mutating func publishSessionSampleDetailed(
    _ session: borrowing PerformanceSession, caller: UInt64,
    monotonicNanos: UInt64, target: UInt64,
    targetInScope: (CounterScope, UInt64, UInt64) -> Bool,
    backend: PerformanceSampleBackend,
    capabilities: PerformanceSamplingCapabilities,
    sampledPC: UInt64 = 0,
    firstFrame: UInt64,
    frameStep: (UInt64) -> (next: UInt64, pc: UInt64)?,
    shadowPC: (UInt64) -> UInt64?,
    scratch: UnsafeMutableRawBufferPointer,
    cpu: UInt64
  ) -> PerformanceSampleRingWrite {
    guard let base = scratch.baseAddress, UInt64(scratch.count) >= PerformanceSampleLayout.recordBytes
    else { return .init(.invalid) }
    guard let written = writePerformanceSessionSample(
      session, caller: caller, monotonicNanos: monotonicNanos, target: target,
      targetInScope: targetInScope, backend: backend, capabilities: capabilities,
      sampledPC: sampledPC, firstFrame: firstFrame, frameStep: frameStep,
      shadowPC: shadowPC, capacity: UInt64(scratch.count),
      write: { index, byte in
        guard index < UInt64(scratch.count) else { return false }
        base.storeBytes(of: byte, toByteOffset: Int(index), as: UInt8.self)
        return true
      })
    else { return .init(.noSample) }
    return publishRecordDetailed(cpu: cpu, length: written) { index in
      base.load(fromByteOffset: Int(index), as: UInt8.self)
    }
  }

  /// Serialize and publish one session sample, discarding only the
  /// scheduling bit. New kernel compositions use
  /// `publishSessionSampleDetailed` so a waiting reader is woken exactly once.
  public mutating func publishSessionSample(
    _ session: borrowing PerformanceSession, caller: UInt64,
    monotonicNanos: UInt64, target: UInt64,
    targetInScope: (CounterScope, UInt64, UInt64) -> Bool,
    backend: PerformanceSampleBackend,
    capabilities: PerformanceSamplingCapabilities,
    sampledPC: UInt64 = 0,
    firstFrame: UInt64,
    frameStep: (UInt64) -> (next: UInt64, pc: UInt64)?,
    shadowPC: (UInt64) -> UInt64?,
    scratch: UnsafeMutableRawBufferPointer,
    cpu: UInt64
  ) -> PerformanceSampleRingWriteResult {
    publishSessionSampleDetailed(
      session, caller: caller, monotonicNanos: monotonicNanos, target: target,
      targetInScope: targetInScope, backend: backend, capabilities: capabilities,
      sampledPC: sampledPC, firstFrame: firstFrame, frameStep: frameStep,
      shadowPC: shadowPC, scratch: scratch, cpu: cpu).result
  }
}

/// The owner or trace service's side of a mapped sample ring. Initialization
/// proves only the self-describing geometry. Every record is copied and
/// semantically validated again by `PerformanceSampleDrain` before use.
public struct PerformanceSampleRingView: @unchecked Sendable {
  let base: UnsafeMutableRawPointer
  public let capacity: UInt64

  /// Nil unless `mapping` starts with a version-1 sample-ring header whose
  /// geometry fits inside the mapping.
  public init?(mapping: UnsafeMutableRawBufferPointer) {
    guard let base = mapping.baseAddress,
      UInt64(mapping.count) >= PerformanceSampleRingLayout.recordsOffset,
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
    let capacity = second & 0xffff_ffff
    guard first & 0xffff_ffff == UInt64(PerformanceSampleRingLayout.magic),
      (first >> 32) & 0xffff == UInt64(PerformanceSampleRingLayout.version),
      first >> 48 == PerformanceSampleLayout.recordBytes,
      second >> 32 == 0,
      let bytes = PerformanceSampleRingLayout.regionBytes(capacity: capacity),
      UInt64(mapping.count) >= bytes
    else { return nil }
    self.base = base
    self.capacity = capacity
  }

  /// Bytes the producer has published.
  public func head() -> UInt64 {
    ringWord(base, PerformanceSampleRingLayout.headOffset).pointee.load(ordering: .acquiring)
  }

  /// Bytes already taken from the ring. A replacement owner begins here.
  public func tail() -> UInt64 {
    ringWord(base, PerformanceSampleRingLayout.tailOffset).pointee.load(ordering: .acquiring)
  }

  /// Byte zero at monotonic ring position `position`. Positions are reduced
  /// modulo capacity by design; the drain's cursor proof decides whether that
  /// position is inside published unconsumed evidence.
  public func copyByte(position: UInt64) -> UInt8 {
    let at = position & (capacity - 1)
    return base.load(
      fromByteOffset: Int(PerformanceSampleRingLayout.recordsOffset + at), as: UInt8.self)
  }

  /// Give the producer back every byte before `consumed`.
  public func releaseTail(_ consumed: UInt64) {
    ringWord(base, PerformanceSampleRingLayout.tailOffset).pointee.store(
      consumed, ordering: .releasing)
  }

  /// Samples the producer could not record.
  public var lost: UInt64 {
    ringWord(base, PerformanceSampleRingLayout.lostOffset).pointee.load(ordering: .relaxed)
  }

  /// Say that this ring's reader is about to sleep. The reader performs this
  /// store before one final empty scan; a publication after it clears the
  /// word and makes exactly one kernel-side wake indication.
  public func announceWaiting() {
    ringWord(base, PerformanceSampleRingLayout.waitingOffset).pointee.store(
      1, ordering: .sequentiallyConsistent)
  }

  /// Whether the reader's waiting indication remains published. This is
  /// scheduling state only, never part of sample ordering or evidence validity.
  public var waiting: Bool {
    ringWord(base, PerformanceSampleRingLayout.waitingOffset).pointee.load(
      ordering: .sequentiallyConsistent) != 0
  }
}

public enum PerformanceSampleDrainResult: Equatable {
  case empty, progress, backpressure, invalid
}

/// The consuming cursor of one session's byte ring. One step copies the whole
/// next record into fixed private scratch after acquiring head, validates the
/// exact canonical record, delivers that stable snapshot, and only then moves
/// the shared tail. Backpressure therefore retries identical evidence and a
/// malformed ring can never be skipped silently.
public struct PerformanceSampleDrain: ~Copyable {
  public let capacity: UInt64
  public private(set) var consumed: UInt64 = 0

  public init?(capacity: UInt64, consumed: UInt64 = 0) {
    guard PerformanceSampleRingLayout.validCapacity(capacity) else { return nil }
    self.capacity = capacity
    self.consumed = consumed
  }

  /// Take at most one sample record. `copyByte` names monotonic ring byte
  /// positions and implements the circular reduction; `sink` receives the
  /// exact record length and a byte accessor over stable private memory.
  public mutating func step(
    head: UInt64,
    copyByte: (UInt64) -> UInt8?,
    sink: (UInt64, (UInt64) -> UInt8) -> Bool,
    releaseTail: (UInt64) -> Void
  ) -> PerformanceSampleDrainResult {
    guard head >= consumed, head - consumed <= capacity else { return .invalid }
    guard head != consumed else { return .empty }
    let available = head - consumed
    guard available >= PerformanceSampleLayout.headerBytes else { return .invalid }

    var scratch: InlineArray<2072, UInt8> = .init(repeating: 0)
    var missing = false
    var index: UInt64 = 0
    while index < PerformanceSampleLayout.headerBytes {
      guard let byte = copyByte(consumed + index) else {
        missing = true
        break
      }
      scratch[Int(index)] = byte
      index += 1
    }
    guard !missing else { return .invalid }
    let frameCount = sampleLittleEndian({ scratch[Int($0)] }, 4, 2)
    let shadowCount = sampleLittleEndian({ scratch[Int($0)] }, 6, 2)
    guard let length = performanceSampleRecordBytes(
      frameCount: frameCount, shadowCount: shadowCount), length <= available
    else { return .invalid }

    while index < length {
      guard let byte = copyByte(consumed + index) else { return .invalid }
      scratch[Int(index)] = byte
      index += 1
    }
    guard parsePerformanceSample(length, { scratch[Int($0)] }) != nil else { return .invalid }
    guard sink(length, { scratch[Int($0)] }) else { return .backpressure }
    consumed += length
    releaseTail(consumed)
    return .progress
  }
}

/// The owner or trace service's composed end of one canonical performance-
/// sample ring. It binds the untrusted shared-memory view to a drain cursor
/// initialized from the ring's published tail, so a replacement consumer does
/// not replay bytes its predecessor released. Mapping lifetime and the
/// session-to-owner association remain composition responsibilities.
public struct PerformanceSampleServiceRing: ~Copyable {
  public let view: PerformanceSampleRingView
  public private(set) var drain: PerformanceSampleDrain

  /// Take `mapping` as one canonical sample ring. Nil when its header or
  /// geometry is not version-1 sample-ring evidence.
  public init?(mapping: UnsafeMutableRawBufferPointer) {
    guard let view = PerformanceSampleRingView(mapping: mapping),
      let drain = PerformanceSampleDrain(capacity: view.capacity, consumed: view.tail())
    else { return nil }
    self.view = view
    self.drain = drain
  }

  /// Publish the reader sleeping indication before the caller's final empty
  /// scan. Wake ownership and the sleep itself remain in the owner or service
  /// composition; this ring only preserves the canonical shared-word access.
  public func announceWaiting() {
    view.announceWaiting()
  }

  /// Whether the reader's waiting indication is published in the ring.
  public var waiting: Bool { view.waiting }

  /// Take at most one complete sample. Validation and sink backpressure are
  /// completed before the shared byte tail moves.
  public mutating func step(
    sink: (UInt64, (UInt64) -> UInt8) -> Bool
  ) -> PerformanceSampleDrainResult {
    drain.step(
      head: view.head(), copyByte: { view.copyByte(position: $0) }, sink: sink,
      releaseTail: { view.releaseTail($0) })
  }
}
