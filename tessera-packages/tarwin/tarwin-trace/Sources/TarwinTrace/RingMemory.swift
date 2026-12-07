import Synchronization

// §28.2 "Per-CPU trace rings shared with the trace service". One ring is one
// page-aligned region the kernel maps into the trace service as a Memory
// object. All fields are little-endian:
//
//   0     u32 magic 54 4B 54 52 ("TKTR"), u16 version 1, u16 record bytes (32)
//   8     u32 record capacity (a power of two, 64 to 65,536), u32 CPU
//   64    u64 producer head: records published since the ring was created
//   128   u64 consumer tail: records the service has taken
//   192   u64 events lost on this ring (full, or the ring was being written)
//   256   u64 waiting: the trace service stores 1 before it sleeps; the
//         kernel clears it when it publishes an event so the composition
//         can wake the service
//   4096  capacity records of `KernelTraceWireLayout.recordBytes` bytes
//
// Head and tail increase without wrapping and are reduced modulo the
// capacity. The kernel publishes the head with release ordering after the
// record's bytes; the service reads it with acquire ordering. The kernel
// keeps its own head and never reads this one back, and it treats the tail as
// untrusted: a tail no consumer could have reached makes the ring full, it
// never makes the kernel write outside the region.
public enum KernelTraceRingLayout {
  public static let magic: UInt32 = 0x5254_4B54
  public static let version: UInt16 = 1
  public static let pageBytes: UInt64 = 4096
  public static let headOffset: UInt64 = 64
  public static let tailOffset: UInt64 = 128
  public static let lostOffset: UInt64 = 192
  public static let waitingOffset: UInt64 = 256
  public static let recordsOffset: UInt64 = 4096

  /// §32 ring geometry.
  public static func validCapacity(_ capacity: UInt64) -> Bool {
    capacity >= 64 && capacity <= 65_536 && capacity & (capacity - 1) == 0
  }

  /// Whole pages one ring of `capacity` records occupies.
  public static func regionBytes(capacity: UInt64) -> UInt64? {
    guard validCapacity(capacity) else { return nil }
    let bytes = recordsOffset + capacity * KernelTraceWireLayout.recordBytes
    return (bytes + pageBytes - 1) & ~(pageBytes - 1)
  }
}

@inlinable @inline(__always)
func ringWord(
  _ base: UnsafeMutableRawPointer, _ offset: UInt64
) -> UnsafeMutablePointer<Atomic<UInt64>> {
  (base + Int(offset)).assumingMemoryBound(to: Atomic<UInt64>.self)
}

/// The kernel's side of one ring region: the only writer of its header and
/// records.
public struct KernelTraceRingMemory: @unchecked Sendable {
  @usableFromInline let base: UnsafeMutableRawPointer
  public let capacity: UInt64
  public let cpu: UInt64

  /// Take `region` as the ring of `cpu`. The region is zeroed first, so a
  /// record slot the kernel has not written yet never shows the service what
  /// the memory held before. A region that is not page-aligned or does not
  /// hold the whole ring is refused.
  public init?(region: UnsafeMutableRawBufferPointer, cpu: UInt64, capacity: UInt64) {
    guard cpu < 4096, let bytes = KernelTraceRingLayout.regionBytes(capacity: capacity),
      let base = region.baseAddress, UInt64(region.count) >= bytes,
      UInt(bitPattern: base) & UInt(KernelTraceRingLayout.pageBytes - 1) == 0
    else { return nil }
    var index = 0
    while index < Int(bytes) {
      base.storeBytes(of: 0, toByteOffset: index, as: UInt8.self)
      index += 1
    }
    let header: (UInt64, UInt64) = (
      UInt64(KernelTraceRingLayout.magic) | UInt64(KernelTraceRingLayout.version) << 32
        | KernelTraceWireLayout.recordBytes << 48,
      capacity | cpu << 32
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
    ringWord(base, KernelTraceRingLayout.headOffset).initialize(to: Atomic<UInt64>(0))
    ringWord(base, KernelTraceRingLayout.tailOffset).initialize(to: Atomic<UInt64>(0))
    ringWord(base, KernelTraceRingLayout.lostOffset).initialize(to: Atomic<UInt64>(0))
    ringWord(base, KernelTraceRingLayout.waitingOffset).initialize(to: Atomic<UInt64>(0))
    self.base = base
    self.capacity = capacity
    self.cpu = cpu
  }

  /// The consumer's tail as the service last published it. Untrusted.
  @inlinable
  public func consumed() -> UInt64 {
    ringWord(base, KernelTraceRingLayout.tailOffset).pointee.load(ordering: .acquiring)
  }

  /// Store byte `index` of record slot `slot`. Out-of-ring positions are
  /// ignored rather than written.
  @inlinable
  public func write(_ slot: UInt64, _ index: UInt64, _ byte: UInt8) {
    guard slot < capacity, index < KernelTraceWireLayout.recordBytes else { return }
    base.storeBytes(
      of: byte,
      toByteOffset: Int(
        KernelTraceRingLayout.recordsOffset + slot * KernelTraceWireLayout.recordBytes + index),
      as: UInt8.self)
  }

  /// Publish the producer head once a record's bytes are all present.
  /// The result is true for the single publication that consumes the
  /// service's waiting indication; the wake itself belongs to the kernel
  /// composition, never to this shared-memory writer.
  @discardableResult
  @inlinable
  public func publish(_ head: UInt64) -> Bool {
    ringWord(base, KernelTraceRingLayout.headOffset).pointee.store(head, ordering: .releasing)
    let word = ringWord(base, KernelTraceRingLayout.waitingOffset)
    guard word.pointee.load(ordering: .sequentiallyConsistent) != 0 else { return false }
    return word.pointee.exchange(0, ordering: .sequentiallyConsistent) != 0
  }

  /// Take every record before `consumed` on the kernel's side, for a ring
  /// no service reads.
  @inlinable
  func release(before consumed: UInt64) {
    ringWord(base, KernelTraceRingLayout.tailOffset).pointee.store(consumed, ordering: .releasing)
  }

  /// Count one event that did not reach the ring.
  @inlinable
  public func countLost() {
    ringWord(base, KernelTraceRingLayout.lostOffset).pointee.wrappingAdd(1, ordering: .relaxed)
  }
}

/// The trace service's side of one mapped ring region. Nothing in the region
/// is trusted beyond what `init` checked: the head is validated by the drain
/// cursor against its own position, and records by the record parser.
public struct KernelTraceRingView: @unchecked Sendable {
  let base: UnsafeMutableRawPointer
  public let capacity: UInt64
  public let cpu: UInt64

  /// Nil unless `mapping` starts with a version-1 ring header whose geometry
  /// fits inside the mapping.
  public init?(mapping: UnsafeMutableRawBufferPointer) {
    guard let base = mapping.baseAddress,
      UInt64(mapping.count) >= KernelTraceRingLayout.recordsOffset,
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
    let cpu = second >> 32
    guard first & 0xffff_ffff == UInt64(KernelTraceRingLayout.magic),
      (first >> 32) & 0xffff == UInt64(KernelTraceRingLayout.version),
      first >> 48 == KernelTraceWireLayout.recordBytes, cpu < 4096,
      let bytes = KernelTraceRingLayout.regionBytes(capacity: capacity),
      UInt64(mapping.count) >= bytes
    else { return nil }
    self.base = base
    self.capacity = capacity
    self.cpu = cpu
  }

  /// Records the kernel has published.
  public func head() -> UInt64 {
    ringWord(base, KernelTraceRingLayout.headOffset).pointee.load(ordering: .acquiring)
  }

  /// Byte `index` of record slot `slot`; nil outside the ring.
  public func copyByte(_ slot: UInt64, _ index: UInt64) -> UInt8? {
    guard slot < capacity, index < KernelTraceWireLayout.recordBytes else { return nil }
    return base.load(
      fromByteOffset: Int(
        KernelTraceRingLayout.recordsOffset + slot * KernelTraceWireLayout.recordBytes + index),
      as: UInt8.self)
  }

  /// Records already taken from the ring. A service that starts reading a
  /// ring the kernel kept unattended begins here: the records before it are
  /// overwritten.
  public func tail() -> UInt64 {
    ringWord(base, KernelTraceRingLayout.tailOffset).pointee.load(ordering: .acquiring)
  }

  /// Give the kernel back every slot before `consumed`.
  public func releaseTail(_ consumed: UInt64) {
    ringWord(base, KernelTraceRingLayout.tailOffset).pointee.store(consumed, ordering: .releasing)
  }

  /// Events the kernel could not record on this ring.
  public var lost: UInt64 {
    ringWord(base, KernelTraceRingLayout.lostOffset).pointee.load(ordering: .relaxed)
  }

  /// Say that the trace service is about to sleep. The service performs this
  /// store before one final empty scan; a publication after it clears the
  /// word and makes exactly one kernel-side wake indication.
  public func announceWaiting() {
    ringWord(base, KernelTraceRingLayout.waitingOffset).pointee.store(
      1, ordering: .sequentiallyConsistent)
  }

  /// Whether the service's waiting indication remains published. This is
  /// scheduling state only, never part of trace-record ordering.
  public var waiting: Bool {
    ringWord(base, KernelTraceRingLayout.waitingOffset).pointee.load(
      ordering: .sequentiallyConsistent) != 0
  }
}

public enum KernelTraceDrainResult: Equatable {
  case empty, progress, backpressure, invalid
}

/// The trace service's composed end of one mapped canonical per-CPU kernel
/// trace ring. The value binds the untrusted shared view to the service
/// cursor and always resumes that cursor from the ring's published tail, so a
/// replacement service does not replay records its predecessor released. It
/// owns no mapping; the service keeps the Memory object mapping alive for
/// exactly the time it uses this value.
public struct KernelTraceServiceRing: ~Copyable {
  public let view: KernelTraceRingView
  public private(set) var drain: KernelTraceDrain

  /// Take `mapping` as one canonical kernel trace ring. Nil when its
  /// self-describing header or geometry is not a version-1 kernel ring.
  public init?(mapping: UnsafeMutableRawBufferPointer) {
    guard let view = KernelTraceRingView(mapping: mapping),
      let drain = KernelTraceDrain(capacity: view.capacity, consumed: view.tail())
    else { return nil }
    self.view = view
    self.drain = drain
  }

  /// Take at most one record. Validation and sink backpressure are completed
  /// before the shared tail moves, so malformed or undelivered evidence is
  /// never skipped silently.
  public mutating func step(sink: (TraceRecord) -> Bool) -> KernelTraceDrainResult {
    drain.step(
      head: view.head(), copyByte: { view.copyByte($0, $1) }, sink: sink,
      releaseTail: { view.releaseTail($0) })
  }
}

/// The trace-service cursor for one per-CPU kernel trace ring. Validation
/// and output backpressure happen before the shared consumer tail moves:
/// malformed or undelivered evidence can never be skipped silently. The fixed
/// record is copied once after the head is acquired and the validated scalar
/// record is what the sink receives.
public struct KernelTraceDrain: ~Copyable {
  public let capacity: UInt64
  public private(set) var consumed: UInt64 = 0

  public init?(capacity: UInt64, consumed: UInt64 = 0) {
    guard KernelTraceRingLayout.validCapacity(capacity) else { return nil }
    self.capacity = capacity
    self.consumed = consumed
  }

  /// Take at most one record. A false sink result is service backpressure,
  /// not evidence consumed.
  public mutating func step(
    head: UInt64,
    copyByte: (UInt64, UInt64) -> UInt8?,
    sink: (TraceRecord) -> Bool,
    releaseTail: (UInt64) -> Void
  ) -> KernelTraceDrainResult {
    guard head >= consumed, head - consumed <= capacity else { return .invalid }
    guard head != consumed else { return .empty }
    let slot = consumed & (capacity - 1)
    var bytes: InlineArray<32, UInt8> = .init(repeating: 0)
    var missing = false
    var index = 0
    while index < Int(KernelTraceWireLayout.recordBytes) {
      guard let byte = copyByte(slot, UInt64(index)) else {
        missing = true
        break
      }
      bytes[index] = byte
      index += 1
    }
    guard !missing, let record = parseKernelTraceRecord({ bytes[Int($0)] }) else {
      return .invalid
    }
    guard sink(record) else { return .backpressure }
    consumed += 1
    releaseTail(consumed)
    return .progress
  }
}

/// One CPU's ring and its producer, with the flag that keeps the ring
/// single-writer.
@usableFromInline
struct KernelTraceCPU: ~Copyable {
  var producer: KernelTraceProducer
  let ring: KernelTraceRingMemory
  let busy = Atomic<Bool>(false)
  // No service reads the ring; changed only while `busy` is held.
  var unattended = false

  init(producer: consuming KernelTraceProducer, ring: KernelTraceRingMemory) {
    self.producer = producer
    self.ring = ring
  }
}

/// The complete scheduling-relevant result of one kernel trace emission.
/// `wakeReader` is true only when a stored record consumed the service's
/// waiting indication. The kernel composition turns that bit into its one
/// trace-reader wake; transport admission and record order are unaffected.
public struct KernelTraceEmit: Equatable, Sendable {
  public let result: KernelTraceEmitResult
  public let wakeReader: Bool

  public init(_ result: KernelTraceEmitResult, wakeReader: Bool = false) {
    self.result = result
    self.wakeReader = wakeReader
  }
}

/// Every per-CPU kernel trace ring of the machine, in storage reserved at
/// boot, behind the one gate the trace service controls. This is what a
/// kernel emit site writes through: it names its CPU and its event and
/// nothing else. A class nobody is tracing costs the site one load and one
/// test.
public struct KernelTraceRings: ~Copyable, @unchecked Sendable {
  public let gate = KernelTraceGate()
  public let cpuCount: UInt64
  public let capacity: UInt64
  @usableFromInline let cpus: UnsafeMutablePointer<KernelTraceCPU>
  let rings: UnsafeMutableRawPointer
  let ringBytes: UInt64

  static func stateBytes(cpus: UInt64) -> UInt64 {
    let bytes = cpus * UInt64(MemoryLayout<KernelTraceCPU>.stride)
    return (bytes + KernelTraceRingLayout.pageBytes - 1) & ~(KernelTraceRingLayout.pageBytes - 1)
  }

  /// Bytes of page-aligned storage the rings of `cpus` CPUs need.
  public static func storageBytes(cpus: UInt64, capacity: UInt64) -> UInt64? {
    guard cpus != 0, cpus <= 4096,
      let ring = KernelTraceRingLayout.regionBytes(capacity: capacity)
    else { return nil }
    return stateBytes(cpus: cpus) + cpus * ring
  }

  /// `storage` is pinned, page-aligned kernel memory that outlives every
  /// emit site. Each CPU's ring is a run of whole pages inside it, so it can
  /// be mapped into the trace service without exposing anything else.
  public init?(storage: UnsafeMutableRawBufferPointer, cpus: UInt64, capacity: UInt64) {
    guard let bytes = KernelTraceRings.storageBytes(cpus: cpus, capacity: capacity),
      let ringBytes = KernelTraceRingLayout.regionBytes(capacity: capacity),
      let base = storage.baseAddress, UInt64(storage.count) >= bytes,
      UInt(bitPattern: base) & UInt(KernelTraceRingLayout.pageBytes - 1) == 0
    else { return nil }
    let states = base.bindMemory(to: KernelTraceCPU.self, capacity: Int(cpus))
    let rings = base + Int(KernelTraceRings.stateBytes(cpus: cpus))
    var cpu: UInt64 = 0
    while cpu < cpus {
      let region = UnsafeMutableRawBufferPointer(
        start: rings + Int(cpu * ringBytes), count: Int(ringBytes))
      guard let ring = KernelTraceRingMemory(region: region, cpu: cpu, capacity: capacity),
        let producer = KernelTraceProducer(cpu: cpu, capacity: capacity)
      else { return nil }
      (states + Int(cpu)).initialize(to: KernelTraceCPU(producer: producer, ring: ring))
      cpu += 1
    }
    self.cpus = states
    self.rings = rings
    self.ringBytes = ringBytes
    cpuCount = cpus
    self.capacity = capacity
  }

  /// The pages of one CPU's ring, for the Memory object the trace service
  /// maps.
  public func ringRegion(cpu: UInt64) -> UnsafeMutableRawBufferPointer? {
    guard cpu < cpuCount else { return nil }
    return UnsafeMutableRawBufferPointer(start: rings + Int(cpu * ringBytes), count: Int(ringBytes))
  }

  /// Attempts to take one CPU's ring from an emit in progress before
  /// `setUnattended` gives up.
  static let attendAttempts: UInt32 = 65_536

  /// Say whether a service reads the rings. Rings start attended: a full
  /// ring loses the new event, so nothing the trace service has yet to take
  /// is overwritten. While they are unattended the kernel consumes each
  /// ring's oldest record itself, so every ring always holds its CPU's
  /// newest events: what a panic record's trace tail needs. False when some
  /// CPU's ring stayed busy; the rings before it have changed and the call
  /// is repeated.
  public borrowing func setUnattended(_ unattended: Bool) -> Bool {
    var cpu: UInt64 = 0
    while cpu < cpuCount {
      let state = cpus + Int(cpu)
      var attempt: UInt32 = 0
      while !state.pointee.busy.compareExchange(
        expected: false, desired: true, ordering: .acquiringAndReleasing
      ).exchanged {
        attempt += 1
        guard attempt < KernelTraceRings.attendAttempts else { return false }
      }
      state.pointee.unattended = unattended
      state.pointee.busy.store(false, ordering: .releasing)
      cpu += 1
    }
    return true
  }

  /// The emit site of one kernel event on `cpu`'s ring. `event` and `at` run
  /// only when the class is being traced. `at` is the event's Monotonic
  /// instant: a site that already read the clock passes its reading, any
  /// other reads the clock here.
  @inlinable @inline(__always)
  public borrowing func emit(
    _ kind: TraceKind, cpu: UInt64, at: () -> UInt64, event: () -> KernelEvent
  ) -> KernelTraceEmitResult {
    emitDetailed(kind, cpu: cpu, at: at, event: event).result
  }

  /// The emit site with the reader-wake fact a service composition needs.
  /// A disabled or unrecorded event never consumes waiting state; a stored
  /// event consumes it atomically, so a burst of events makes one wake.
  @inlinable @inline(__always)
  public borrowing func emitDetailed(
    _ kind: TraceKind, cpu: UInt64, at: () -> UInt64, event: () -> KernelEvent
  ) -> KernelTraceEmit {
    if !gate.enabled(kind) { return KernelTraceEmit(.disabled) }
    return recordDetailed(kind, cpu: cpu, at: at, event: event)
  }

  @usableFromInline
  borrowing func record(
    _ kind: TraceKind, cpu: UInt64, at: () -> UInt64, event: () -> KernelEvent
  ) -> KernelTraceEmitResult {
    recordDetailed(kind, cpu: cpu, at: at, event: event).result
  }

  @usableFromInline
  borrowing func recordDetailed(
    _ kind: TraceKind, cpu: UInt64, at: () -> UInt64, event: () -> KernelEvent
  ) -> KernelTraceEmit {
    guard cpu < cpuCount else { return KernelTraceEmit(.wrongCPU) }
    let state = cpus + Int(cpu)
    let ring = state.pointee.ring
    guard
      state.pointee.busy.compareExchange(
        expected: false, desired: true, ordering: .acquiringAndReleasing
      ).exchanged
    else {
      ring.countLost()
      return KernelTraceEmit(.reentered)
    }
    // A site's own clock reading can be slightly older than a record an
    // interrupt put on this ring after the reading was taken. The ring's
    // order is the order of publication and its times never go backwards,
    // so such an event is recorded at the ring's newest instant.
    let floor = state.pointee.producer.newestMonotonicNanos
    let unattended = state.pointee.unattended
    let produced = state.pointee.producer.produced
    let capacity = capacity
    var wakeReader = false
    let result = state.pointee.producer.emit(
      kind, gate: gate, currentCpu: cpu, event: event,
      monotonic: {
        let instant = at()
        return instant < floor ? floor : instant
      },
      consumed: {
        let consumed = ring.consumed()
        guard unattended, consumed > produced || produced - consumed >= capacity else {
          return consumed
        }
        // Nobody else reads the ring: the kernel takes the oldest record
        // itself, so the ring keeps its newest. A tail beyond the head is
        // what a service that died left behind, and is replaced too.
        let oldest = produced >= capacity ? produced - capacity + 1 : 0
        ring.release(before: oldest)
        return oldest
      },
      writeByte: { ring.write($0, $1, $2) },
      releaseHead: { wakeReader = ring.publish($0) })
    if result == .full { ring.countLost() }
    state.pointee.busy.store(false, ordering: .releasing)
    return KernelTraceEmit(result, wakeReader: result == .stored && wakeReader)
  }
}
