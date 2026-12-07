import Synchronization

// Kernel-produced user trace fallback rings (the service side of the six
// LibTessera Trace calls for a thread that has no ring of its own). One
// page-aligned directory describes one ring per CPU. All fields are
// little-endian:
//
//   0     u32 magic 54 55 54 52 ("TUTR"), u16 version 1, u16 ring count
//   8     u32 slot capacity of every ring (a power of two), u32 slot bytes (272)
//   64    u64 waiting: the service stores 1 before it sleeps; the kernel
//         clears it and wakes the service when it publishes an event
//
// Ring `n` starts at `pageBytes + n * ringBytes`:
//   64    u64 head: events published since the ring was created
//   128   u64 tail: events the service has taken
//   192   u64 lost: enabled events the kernel could not write
//   4096  capacity slots; event `e` is slot `e % capacity`
//
// A slot carries the kernel-stamped attribution the shared ring needs because
// it is not itself a per-thread ring: process koid at byte zero, thread koid
// at byte eight, then exactly the canonical 256-byte user trace record a
// per-thread ring would carry. These bytes are kernel evidence, but the
// service still validates a complete stable snapshot before consuming it:
// shared-memory transport is evidence only in its canonical form.
public enum KernelUserTraceRingLayout {
  public static let magic: UInt32 = 0x5254_5554
  public static let version: UInt16 = 1
  public static let pageBytes: UInt64 = 4096
  public static let waitingOffset: UInt64 = 64
  public static let headOffset: UInt64 = 64
  public static let tailOffset: UInt64 = 128
  public static let lostOffset: UInt64 = 192
  public static let slotsOffset: UInt64 = 4096
  public static let attributionBytes: UInt64 = 16
  public static let recordBytes: UInt64 = UserTraceLayout.recordBytes
  public static let slotBytes: UInt64 = attributionBytes + recordBytes
  public static let maximumRings: UInt64 = 4096

  /// §32 ring geometry, shared with the per-thread user rings.
  public static func validCapacity(_ capacity: UInt64) -> Bool {
    UserTraceRingLayout.validCapacity(capacity)
  }

  /// Whole pages one attributed ring of `capacity` slots occupies.
  public static func ringBytes(capacity: UInt64) -> UInt64? {
    guard validCapacity(capacity) else { return nil }
    let bytes = slotsOffset + capacity * slotBytes
    return (bytes + pageBytes - 1) & ~(pageBytes - 1)
  }

  /// Whole bytes of a directory and `rings` attributed rings. Nil for no
  /// rings, more than the fixed machine ceiling, invalid capacity or
  /// arithmetic overflow. The §32 bounds make overflow impossible in
  /// practice; the proof stays explicit because this is shared-memory
  // geometry rather than a local allocation size.
  public static func regionBytes(rings: UInt64, capacity: UInt64) -> UInt64? {
    guard rings >= 1, rings <= maximumRings, let ring = ringBytes(capacity: capacity),
      rings <= (UInt64.max - pageBytes) / ring
    else { return nil }
    return pageBytes + rings * ring
  }
}

/// What one kernel fallback trace publication did. `disabled` and `invalid`
/// are input admission results and never transport loss. `full` means the
/// kernel could not prove free circular space (including an untrusted tail
/// outside the producer's possible range); `busy` means an interrupt or CPU
/// writer did not yield the slot serializer inside its bounded admission.
/// Both are exactly one counted lost enabled event.
public enum KernelUserTraceRingWriteResult: Equatable, Sendable {
  case disabled, invalid, full, busy, stored
}

/// The complete scheduling-relevant result of one fallback publication. The
/// kernel's wake composition uses `wakeReader` for exactly one trace-reader
/// wake; it is not evidence ordering and never changes admission.
public struct KernelUserTraceRingWrite: Equatable, Sendable {
  public let result: KernelUserTraceRingWriteResult
  public let wakeReader: Bool

  public init(_ result: KernelUserTraceRingWriteResult, wakeReader: Bool = false) {
    self.result = result
    self.wakeReader = wakeReader
  }
}

/// The kernel-owned initialization and publication operations of one
/// fallback user-trace directory. The region is zeroed before any canonical
/// header is written, so neither directory padding nor an unpublished slot
/// can disclose bytes the memory object previously contained. The directory
/// and every ring header are then initialized in fixed memory; no allocation,
/// scan or service state is needed while composing the Memory object.
public struct KernelUserTraceRingMemory: @unchecked Sendable {
  private let base: UnsafeMutableRawPointer
  public let rings: UInt64
  public let capacity: UInt64
  private let ringBytes: UInt64

  /// Initialize `region` as a directory of `rings` attributed rings. Nil
  /// unless the whole self-describing geometry is canonical, page-aligned and
  /// inside the region.
  public init?(region: UnsafeMutableRawBufferPointer, rings: UInt64, capacity: UInt64) {
    guard let ringBytes = KernelUserTraceRingLayout.ringBytes(capacity: capacity),
      let bytes = KernelUserTraceRingLayout.regionBytes(rings: rings, capacity: capacity),
      let base = region.baseAddress, UInt64(region.count) >= bytes,
      UInt(bitPattern: base) & UInt(KernelUserTraceRingLayout.pageBytes - 1) == 0
    else { return nil }
    var index = 0
    while index < Int(bytes) {
      base.storeBytes(of: 0, toByteOffset: index, as: UInt8.self)
      index += 1
    }
    let first = UInt64(KernelUserTraceRingLayout.magic)
      | UInt64(KernelUserTraceRingLayout.version) << 32 | rings << 48
    let second = capacity | KernelUserTraceRingLayout.slotBytes << 32
    index = 0
    while index < 8 {
      base.storeBytes(
        of: UInt8(truncatingIfNeeded: first >> UInt64(index * 8)), toByteOffset: index,
        as: UInt8.self)
      base.storeBytes(
        of: UInt8(truncatingIfNeeded: second >> UInt64(index * 8)), toByteOffset: 8 + index,
        as: UInt8.self)
      index += 1
    }
    ringWord(base, KernelUserTraceRingLayout.waitingOffset).initialize(to: Atomic<UInt64>(0))
    var ring: UInt64 = 0
    while ring < rings {
      let ringBase = base + Int(KernelUserTraceRingLayout.pageBytes + ring * ringBytes)
      ringWord(ringBase, KernelUserTraceRingLayout.headOffset).initialize(to: Atomic<UInt64>(0))
      ringWord(ringBase, KernelUserTraceRingLayout.tailOffset).initialize(to: Atomic<UInt64>(0))
      ringWord(ringBase, KernelUserTraceRingLayout.lostOffset).initialize(to: Atomic<UInt64>(0))
      ring += 1
    }
    self.base = base
    self.rings = rings
    self.capacity = capacity
    self.ringBytes = ringBytes
  }

  private func ringBase(_ ring: UInt64) -> UnsafeMutableRawPointer? {
    guard ring < rings else { return nil }
    return base + Int(KernelUserTraceRingLayout.pageBytes + ring * ringBytes)
  }

  /// The consumer tail of `ring`, untrusted because the service publishes it.
  public func consumed(ring: UInt64) -> UInt64? {
    guard let ringBase = ringBase(ring) else { return nil }
    return ringWord(ringBase, KernelUserTraceRingLayout.tailOffset).pointee.load(
      ordering: .acquiring)
  }

  /// Store one byte inside one attributed slot. False rather than an
  /// out-of-region write for a bad ring, slot or index.
  @discardableResult
  public func write(ring: UInt64, slot: UInt64, index: UInt64, byte: UInt8) -> Bool {
    guard let ringBase = ringBase(ring), slot < capacity,
      index < KernelUserTraceRingLayout.slotBytes
    else { return false }
    ringBase.storeBytes(
      of: byte,
      toByteOffset: Int(
        KernelUserTraceRingLayout.slotsOffset + slot * KernelUserTraceRingLayout.slotBytes
          + index),
      as: UInt8.self)
    return true
  }

  /// Read one byte of the exact bytes this kernel is about to publish. False
  /// boundaries are represented as nil rather than as accidental evidence.
  public func read(ring: UInt64, slot: UInt64, index: UInt64) -> UInt8? {
    guard let ringBase = ringBase(ring), slot < capacity,
      index < KernelUserTraceRingLayout.slotBytes
    else { return nil }
    return ringBase.load(
      fromByteOffset: Int(
        KernelUserTraceRingLayout.slotsOffset + slot * KernelUserTraceRingLayout.slotBytes
          + index),
      as: UInt8.self)
  }

  /// Publish a head only after the whole attributed slot it covers was
  /// written and reread as canonical evidence.
  @discardableResult
  public func publish(ring: UInt64, head: UInt64) -> Bool {
    guard let ringBase = ringBase(ring) else { return false }
    ringWord(ringBase, KernelUserTraceRingLayout.headOffset).pointee.store(
      head, ordering: .releasing)
    return true
  }

  /// Count exactly one enabled event that could not be transported.
  @discardableResult
  public func countLost(ring: UInt64) -> Bool {
    guard let ringBase = ringBase(ring) else { return false }
    ringWord(ringBase, KernelUserTraceRingLayout.lostOffset).pointee.wrappingAdd(
      1, ordering: .relaxed)
    return true
  }

  /// Atomically consume the directory's service-sleeping indication. Exactly
  /// one competing CPU receives true and therefore exactly one wake is due.
  public func takeWaiting() -> Bool {
    ringWord(base, KernelUserTraceRingLayout.waitingOffset).pointee.exchange(
      0, ordering: .sequentiallyConsistent) != 0
  }
}

/// The kernel producing end of one CPU's attributed fallback ring. LibTessera
/// trace operations whose thread has no per-thread ring enter this producer
/// with the kernel-authenticated process and thread object identities. The
/// bounded writer serializes interrupt re-entry and any same-CPU nested use;
/// because a ring belongs to one CPU there is no queue, sleep or unbounded
/// remote-CPU wait on the trace path. The fixed slot is written completely,
/// reread from the bytes that will be shared, validated as one canonical
/// attributed record, and only then published by head release.
public struct KernelUserTraceRingProducer: ~Copyable, @unchecked Sendable {
  public let memory: KernelUserTraceRingMemory
  public let ring: UInt64
  public var capacity: UInt64 { memory.capacity }
  private var produced: UInt64 = 0
  private let writer = Atomic<UInt32>(0)
  private static let writerAttempts: UInt32 = 65_536

  /// Bind the producer to `ring` of an initialized canonical directory.
  public init?(memory: KernelUserTraceRingMemory, ring: UInt64) {
    guard ring < memory.rings else { return nil }
    self.memory = memory
    self.ring = ring
  }

  private func acquire(cpu: UInt64) -> Bool {
    let claim = UInt32(cpu + 1)
    var attempt: UInt32 = 0
    while attempt < Self.writerAttempts {
      let exchange = writer.compareExchange(
        expected: 0, desired: claim, ordering: .acquiringAndReleasing)
      if exchange.exchanged { return true }
      attempt += 1
    }
    return false
  }

  private func releaseWriter() {
    writer.store(0, ordering: .releasing)
  }

  /// Serialize one classified LibTessera trace operation on the CPU owning
  /// this ring (`cpu == ring`). The category, name and argument byte closures
  /// are evaluated only after admission, so a disabled operation costs its
  /// boolean test and malformed input never becomes transport loss. A stored
  /// result's `wakeReader` is true for the single CPU that consumed a
  /// published service-sleeping indication.
  public mutating func write(
    enabled: Bool, process: UInt64, thread: UInt64, cpu: UInt64,
    _ monotonic: () -> UInt64, _ kind: UserTraceKind,
    _ value: UInt64, _ phase: UInt8,
    _ categoryBytes: UInt64, _ categoryByte: (UInt64) -> UInt8,
    _ nameBytes: UInt64, _ nameByte: (UInt64) -> UInt8,
    _ argsBytes: UInt64, _ argsByte: (UInt64) -> UInt8
  ) -> KernelUserTraceRingWrite {
    guard enabled else { return .init(.disabled) }
    guard process != 0, thread != 0, cpu == ring,
      userTraceShape(kind, value, categoryBytes, nameBytes, argsBytes, phase)
    else { return .init(.invalid) }
    guard acquire(cpu: cpu) else {
      memory.countLost(ring: ring)
      return .init(.busy)
    }
    guard let consumed = memory.consumed(ring: ring), consumed <= produced,
      produced - consumed < capacity
    else {
      releaseWriter()
      memory.countLost(ring: ring)
      return .init(.full)
    }

    let slot = produced & (capacity - 1)
    var wroteAll = true
    var index: UInt64 = 0
    while index < 8 {
      wroteAll = wroteAll
        && memory.write(
          ring: ring, slot: slot, index: index,
          byte: littleEndian(process, index, 8))
      wroteAll = wroteAll
        && memory.write(
          ring: ring, slot: slot, index: 8 + index,
          byte: littleEndian(thread, index, 8))
      index += 1
    }
    let time = monotonic()
    let encoded = encodeUserTraceRecord(
      time, kind, value, phase, categoryBytes, categoryByte,
      nameBytes, nameByte, argsBytes, argsByte,
      { recordIndex, byte in
        wroteAll = wroteAll
          && memory.write(
            ring: ring, slot: slot,
            index: KernelUserTraceRingLayout.attributionBytes + recordIndex,
            byte: byte)
      })
    guard encoded, wroteAll else {
      releaseWriter()
      return .init(.invalid)
    }

    // Validate the exact shared bytes once before publication. Attribution
    // and every record field must be the event admitted above, not merely a
    // record-shaped byte sequence that happened to be in the slot.
    var rereadProcess: UInt64 = 0
    var rereadThread: UInt64 = 0
    var rereadAll = true
    index = 0
    while index < 8 {
      guard let processByte = memory.read(ring: ring, slot: slot, index: index),
        let threadByte = memory.read(ring: ring, slot: slot, index: 8 + index)
      else {
        rereadAll = false
        break
      }
      rereadProcess |= UInt64(processByte) << UInt64(index * 8)
      rereadThread |= UInt64(threadByte) << UInt64(index * 8)
      index += 1
    }
    let rereadHeader = rereadAll
      ? parseUserTraceRecord({
        memory.read(
          ring: ring, slot: slot,
          index: KernelUserTraceRingLayout.attributionBytes + $0) ?? 0
      })
      : nil
    guard rereadProcess == process, rereadThread == thread,
      let header = rereadHeader, header.monotonicNanos == time, header.kind == kind,
      header.phase == phase, header.value == value,
      header.categoryBytes == categoryBytes, header.nameBytes == nameBytes,
      header.argsBytes == argsBytes
    else {
      releaseWriter()
      return .init(.invalid)
    }

    produced += 1
    guard memory.publish(ring: ring, head: produced) else {
      releaseWriter()
      return .init(.invalid)
    }
    releaseWriter()
    return .init(.stored, wakeReader: memory.takeWaiting())
  }
}

/// One validated stable snapshot of an attributed fallback slot. `process`
/// and `thread` are kernel object identities stamped by the kernel call
/// path; a user record's own bytes never authenticate either one.
public struct KernelUserTraceSlot: Sendable {
  public let process: UInt64
  public let thread: UInt64
  public let record: UserTraceRecord

  init(process: UInt64, thread: UInt64, record: UserTraceRecord) {
    self.process = process
    self.thread = thread
    self.record = record
  }
}

/// The trace service's view of one mapped fallback directory and its rings.
/// The directory is self-describing so the service proves ring count and
// geometry from the kernel-published Memory object rather than trusting the
/// order or size a caller asserted. Cursor words remain untrusted transport
/// state; the drain validates them against its own position before any byte
/// is copied or consumed.
public struct KernelUserTraceRingView: @unchecked Sendable {
  private let base: UnsafeMutableRawPointer
  public let rings: UInt64
  public let capacity: UInt64
  private let ringBytes: UInt64

  /// Nil unless `mapping` starts with a version-1 fallback directory whose
  /// geometry fits inside it. The base must be page-aligned because the
  /// region itself is a whole-page Memory object mapping shared with the
  /// trace service.
  public init?(mapping: UnsafeMutableRawBufferPointer) {
    guard let base = mapping.baseAddress,
      UInt64(mapping.count) >= KernelUserTraceRingLayout.pageBytes,
      UInt(bitPattern: base) & UInt(KernelUserTraceRingLayout.pageBytes - 1) == 0
    else { return nil }
    var first: UInt64 = 0
    var second: UInt64 = 0
    var index = 0
    while index < 8 {
      first |= UInt64(base.load(fromByteOffset: index, as: UInt8.self)) << UInt64(index * 8)
      second |= UInt64(base.load(fromByteOffset: 8 + index, as: UInt8.self)) << UInt64(index * 8)
      index += 1
    }
    let rings = first >> 48
    let capacity = second & 0xffff_ffff
    guard first & 0xffff_ffff == UInt64(KernelUserTraceRingLayout.magic),
      (first >> 32) & 0xffff == UInt64(KernelUserTraceRingLayout.version),
      second >> 32 == KernelUserTraceRingLayout.slotBytes,
      let ring = KernelUserTraceRingLayout.ringBytes(capacity: capacity),
      let bytes = KernelUserTraceRingLayout.regionBytes(rings: rings, capacity: capacity),
      UInt64(mapping.count) >= bytes
    else { return nil }
    self.base = base
    self.rings = rings
    self.capacity = capacity
    ringBytes = ring
  }

  private func ringBase(_ ring: UInt64) -> UnsafeMutableRawPointer? {
    guard ring < rings else { return nil }
    return base + Int(KernelUserTraceRingLayout.pageBytes + ring * ringBytes)
  }

  /// The first byte address of `ring`, for composition identity checks. Nil
  /// outside the directory. This is mapping identity only; it is never
  /// evidence of which thread a record belongs to.
  public func ringMappingBase(_ ring: UInt64) -> UInt? {
    guard let ringBase = ringBase(ring) else { return nil }
    return UInt(bitPattern: ringBase)
  }

  /// Events the kernel has published on `ring`.
  public func head(ring: UInt64) -> UInt64? {
    guard let ringBase = ringBase(ring) else { return nil }
    return ringWord(ringBase, KernelUserTraceRingLayout.headOffset).pointee.load(
      ordering: .acquiring)
  }

  /// Events the service has published as consumed on `ring`.
  public func tail(ring: UInt64) -> UInt64? {
    guard let ringBase = ringBase(ring) else { return nil }
    return ringWord(ringBase, KernelUserTraceRingLayout.tailOffset).pointee.load(
      ordering: .acquiring)
  }

  /// Enabled events the kernel counted as unwritten on `ring`.
  public func lost(ring: UInt64) -> UInt64? {
    guard let ringBase = ringBase(ring) else { return nil }
    return ringWord(ringBase, KernelUserTraceRingLayout.lostOffset).pointee.load(
      ordering: .relaxed)
  }

  /// Byte `index` of attributed slot `slot` on `ring`; nil outside the
  /// fixed slot, ring or directory. The copy boundary is explicit so a
  /// corrupt cursor can never produce an out-of-region pointer.
  public func copyByte(ring: UInt64, slot: UInt64, index: UInt64) -> UInt8? {
    guard let ringBase = ringBase(ring), slot < capacity,
      index < KernelUserTraceRingLayout.slotBytes
    else { return nil }
    return ringBase.load(
      fromByteOffset: Int(
        KernelUserTraceRingLayout.slotsOffset + slot * KernelUserTraceRingLayout.slotBytes
          + index),
      as: UInt8.self)
  }

  /// Give the kernel back every slot before `consumed` on `ring`. False
  /// outside the directory; cursor validation is the drain's responsibility
  /// and is deliberately not hidden here.
  @discardableResult
  public func releaseTail(ring: UInt64, consumed: UInt64) -> Bool {
    guard let ringBase = ringBase(ring) else { return false }
    ringWord(ringBase, KernelUserTraceRingLayout.tailOffset).pointee.store(
      consumed, ordering: .releasing)
    return true
  }

  /// Say that the service is about to sleep. The service performs this store
  /// before one final empty scan; a kernel publication after it clears the
  /// word and wakes the trace reader.
  public func announceWaiting() {
    ringWord(base, KernelUserTraceRingLayout.waitingOffset).pointee.store(
      1, ordering: .sequentiallyConsistent)
  }

  /// Whether the service's waiting indication is still published. This is
  /// diagnostic/service scheduling state only, never part of record order.
  public var waiting: Bool {
    ringWord(base, KernelUserTraceRingLayout.waitingOffset).pointee.load(
      ordering: .sequentiallyConsistent) != 0
  }
}

/// The service cursor of one attributed fallback ring. As in the per-thread
/// drain, validation and output backpressure are complete before the shared
/// tail moves. A fallback slot carries kernel attribution, but malformed or
// truncated evidence is still never skipped: the kernel transport is part of
/// the evidence chain and corruption of it fails the ring closed.
public struct KernelUserTraceRingDrain: ~Copyable {
  public let ring: UInt64
  public let capacity: UInt64
  public private(set) var consumed: UInt64

  public init?(ring: UInt64, capacity: UInt64, consumed: UInt64 = 0) {
    guard ring < KernelUserTraceRingLayout.maximumRings,
      KernelUserTraceRingLayout.validCapacity(capacity)
    else { return nil }
    self.ring = ring
    self.capacity = capacity
    self.consumed = consumed
  }

  /// Take at most one slot. `sink` receives its slot number and a validated
  /// stable snapshot; false is service backpressure and consumes nothing.
  /// A zero process or thread identity is invalid evidence because the
  /// kernel call path stamps real object identities on every fallback event.
  public mutating func step(
    head: UInt64,
    copyByte: (UInt64, UInt64) -> UInt8?,
    sink: (UInt64, borrowing KernelUserTraceSlot) -> Bool,
    releaseTail: (UInt64) -> Void
  ) -> UserTraceDrainResult {
    guard head >= consumed, head - consumed <= capacity else { return .invalid }
    guard head != consumed else { return .empty }
    let slot = consumed & (capacity - 1)
    var bytes: InlineArray<272, UInt8> = .init(repeating: 0)
    var missing = false
    var index = 0
    while index < Int(KernelUserTraceRingLayout.slotBytes) {
      guard let byte = copyByte(slot, UInt64(index)) else {
        missing = true
        break
      }
      bytes[index] = byte
      index += 1
    }
    guard !missing else { return .invalid }
    var process: UInt64 = 0
    var thread: UInt64 = 0
    index = 0
    while index < 8 {
      process |= UInt64(bytes[index]) << UInt64(index * 8)
      thread |= UInt64(bytes[8 + index]) << UInt64(index * 8)
      index += 1
    }
    guard process != 0, thread != 0,
      let header = parseUserTraceRecord({
        let recordIndex = Int(KernelUserTraceRingLayout.attributionBytes) + Int($0)
        return bytes[recordIndex]
      })
    else { return .invalid }
    var recordBytes: InlineArray<256, UInt8> = .init(repeating: 0)
    index = 0
    while index < Int(UserTraceLayout.recordBytes) {
      recordBytes[index] = bytes[Int(KernelUserTraceRingLayout.attributionBytes) + index]
      index += 1
    }
    let event = KernelUserTraceSlot(
      process: process, thread: thread,
      record: UserTraceRecord(header: header, bytes: recordBytes))
    guard sink(slot, event) else { return .backpressure }
    consumed += 1
    releaseTail(consumed)
    return .progress
  }
}

/// The composed service end of one ring in a fallback directory. The cursor
/// resumes at the ring's published tail, as replacement service composition
/// requires, and the directory view remains self-describing evidence rather
/// than caller-supplied geometry.
public struct KernelUserTraceServiceRing: ~Copyable {
  public let view: KernelUserTraceRingView
  public private(set) var drain: KernelUserTraceRingDrain

  /// Take `ring` of the fallback directory in `mapping`. Nil when the
  /// directory is not canonical or has no such ring.
  public init?(mapping: UnsafeMutableRawBufferPointer, ring: UInt64) {
    guard let view = KernelUserTraceRingView(mapping: mapping), ring < view.rings,
      let tail = view.tail(ring: ring),
      let drain = KernelUserTraceRingDrain(
        ring: ring, capacity: view.capacity, consumed: tail)
    else { return nil }
    self.view = view
    self.drain = drain
  }

  /// Take at most one attributed event under the drain's validation-before-
  /// tail rule.
  public mutating func step(
    sink: (UInt64, borrowing KernelUserTraceSlot) -> Bool
  ) -> UserTraceDrainResult {
    let ring = drain.ring
    guard let head = view.head(ring: ring) else { return .invalid }
    return drain.step(
      head: head,
      copyByte: { view.copyByte(ring: ring, slot: $0, index: $1) },
      sink: sink,
      releaseTail: { _ = view.releaseTail(ring: ring, consumed: $0) })
  }
}
