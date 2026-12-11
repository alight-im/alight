import Synchronization

// Tarwin.md section 28.2: "user trace events written by LibTessera's `Trace`
// calls into per-thread rings without system calls". A thread that has a
// ring writes each event into it as one fixed record and publishes the count
// written; the trace service reads the records and publishes the count read.
// Whether a category is recorded is one bit of a shared bitmap (LibTessera.md
// section 20.1), so a disabled category costs one load (LT-037).

/// A trace category by name, with the hash that picks its bit in the enable
/// bitmap. Make one where the category is declared and keep it: the name's
/// bytes are not copied and must outlive it.
public struct TraceCategory {
  public let name: UnsafeRawBufferPointer
  public let hash: UInt64

  /// Nil for an empty or malformed UTF-8 name, or one longer than 64 bytes.
  public init?(_ name: UnsafeRawBufferPointer) {
    guard name.count >= 1, name.count <= UserTraceRecord.maximumCategory,
      wireValidUTF8(name)
    else { return nil }
    self.name = name
    hash = TraceCategory.hash(name)
  }

  /// 64-bit FNV-1a over the name's bytes: the function both sides of the
  /// bitmap compute.
  public static func hash(_ name: UnsafeRawBufferPointer) -> UInt64 {
    var hash: UInt64 = 0xcbf2_9ce4_8422_2325
    for byte in name {
      hash ^= UInt64(byte)
      hash = hash &* 0x0000_0100_0000_01b3
    }
    return hash
  }

  /// The category's bit in a bitmap of `bitCount` bits, a power of two.
  @inline(__always)
  public func bit(of bitCount: UInt64) -> UInt64 { (hash ^ (hash >> 32)) & (bitCount - 1) }
}

/// The enable bitmap the trace service publishes: bit `category.bit(of:)`
/// is set while someone records that category. Two categories may share a
/// bit; an event of a category nobody asked for is then written and the
/// trace service, which reads the category's name in the record, drops it.
public struct TraceEnableMap {
  private let words: UnsafePointer<Atomic<UInt64>>
  /// Bits in the map: a power of two from 64 to 131,072.
  public let bitCount: UInt64

  /// `bitmap` is the map as mapped, read-only: a power of two of bytes from
  /// 8 to 16,384, aligned for 64-bit words.
  public init?(bitmap: UnsafeRawBufferPointer) {
    guard let base = bitmap.baseAddress, bitmap.count >= 8, bitmap.count <= 16_384,
      bitmap.count & (bitmap.count - 1) == 0, UInt(bitPattern: base) % 8 == 0,
      MemoryLayout<Atomic<UInt64>>.stride == 8
    else { return nil }
    words = base.assumingMemoryBound(to: Atomic<UInt64>.self)
    bitCount = UInt64(bitmap.count) * 8
  }

  @inline(__always)
  public func isEnabled(_ category: TraceCategory) -> Bool {
    let bit = category.bit(of: bitCount)
    return words[Int(bit >> 6)].load(ordering: .relaxed) & (1 << (bit & 63)) != 0
  }
}

/// The record of one user trace event: 256 bytes, little-endian, every byte
/// written (Tarwin.md section 28.2; the trace service's parser is
/// `parseUserTraceRecord`).
public enum UserTraceRecord {
  public static let byteCount = 256
  public static let version: UInt8 = 1
  /// Offsets of the fixed part; bytes 2 and 24 to 31 are zero.
  public static let kindOffset = 1
  public static let categoryCountOffset = 3
  public static let nameCountOffset = 4
  public static let phaseOffset = 5
  public static let argumentCountOffset = 6
  public static let monotonicOffset = 8
  public static let valueOffset = 16
  /// Category, then name, then arguments, then zeros to the end.
  public static let payloadOffset = 32
  public static let maximumCategory = 64
  public static let maximumName = 128

  public enum Kind: UInt8, Sendable {
    case begin = 1
    case end = 2
    case instant = 3
    case counter = 4
    case flow = 5
  }
}

/// The canonical shared-memory form of one per-thread user trace ring
/// (Tarwin.md section 28.2): one page-aligned region whose first page
/// carries the header both sides agree on, with records at offset 4096.
/// All fields are little-endian:
///
///   0     u32 magic 54 55 54 52 ("TUTR"), u16 version 1, u16 record bytes (256)
///   8     u32 record capacity (a power of two, 64 to 65,536), u32 zero
///   64    u64 producer head: records published since the ring was created
///   128   u64 consumer tail: records the service has taken
///   192   u64 enabled events the producer could not record
///   4096  capacity records of `UserTraceRecord.byteCount` bytes
///
/// Head and tail increase without wrapping and are reduced modulo the
/// capacity. The thread publishes the head with release ordering after the
/// record's bytes; the service reads it with acquire ordering. Which thread
/// a ring belongs to is association state of the kernel and the trace
/// service, never a byte of this writable region.
public enum UserTraceRingLayout {
  public static let magic: UInt32 = 0x5254_5554
  public static let version: UInt16 = 1
  public static let pageBytes: UInt64 = 4096
  public static let headOffset: UInt64 = 64
  public static let tailOffset: UInt64 = 128
  public static let droppedOffset: UInt64 = 192
  public static let recordsOffset: UInt64 = 4096

  /// The capacity rule of section 32's ring geometry.
  public static func validCapacity(_ capacity: UInt64) -> Bool {
    capacity >= 64 && capacity <= 65_536 && capacity & (capacity - 1) == 0
  }

  /// Whole pages one ring of `capacity` records occupies; nil for a
  /// capacity no ring may have.
  public static func regionBytes(capacity: UInt64) -> UInt64? {
    guard validCapacity(capacity) else { return nil }
    let bytes = recordsOffset + capacity &* UInt64(UserTraceRecord.byteCount)
    return (bytes + pageBytes - 1) & ~(pageBytes - 1)
  }

  /// Initialize fresh ring memory as the canonical shared region. This is
  /// separate from `ThreadTraceRing.init(region:…)` because the spawning
  /// composition initializes a ring before any clock or writer exists.
  /// False when the capacity or region cannot describe a canonical ring.
  public static func initialize(
    region: UnsafeMutableRawBufferPointer, capacity: UInt64
  ) -> Bool {
    guard let bytes = regionBytes(capacity: capacity), let base = region.baseAddress,
      UInt64(region.count) >= bytes, UInt(bitPattern: base) % UInt(pageBytes) == 0,
      MemoryLayout<Atomic<UInt64>>.stride == 8
    else { return false }
    region[0..<Int(bytes)].initializeMemory(as: UInt8.self, repeating: 0)
    Wire.put(magic, region, 0)
    Wire.put(version, region, 4)
    Wire.put(UInt16(UserTraceRecord.byteCount), region, 6)
    Wire.put(UInt32(capacity), region, 8)
    Wire.put(UInt32(0), region, 12)
    (base + Int(headOffset)).assumingMemoryBound(to: Atomic<UInt64>.self).initialize(
      to: Atomic<UInt64>(0))
    (base + Int(tailOffset)).assumingMemoryBound(to: Atomic<UInt64>.self).initialize(
      to: Atomic<UInt64>(0))
    (base + Int(droppedOffset)).assumingMemoryBound(to: Atomic<UInt64>.self).initialize(
      to: Atomic<UInt64>(0))
    return true
  }

  /// Read the capacity of an already initialized ring header, or nil when
  /// the header is not the canonical one. `region` need only cover the
  /// first page.
  public static func capacity(of region: UnsafeRawBufferPointer) -> UInt64? {
    guard region.count >= Int(pageBytes), Wire.u32(region, 0) == magic,
      Wire.u16(region, 4) == version,
      Wire.u16(region, 6) == UInt16(UserTraceRecord.byteCount),
      Wire.u32(region, 12) == 0
    else { return nil }
    let capacity = UInt64(Wire.u32(region, 8))
    return validCapacity(capacity) ? capacity : nil
  }
}

/// A thread's trace ring, its writing end. One thread owns it and is its
/// only writer. No method enters the kernel.
public struct ThreadTraceRing<C: CounterSource>: ~Copyable {
  /// Records the ring holds: a power of two from 64 to 65,536.
  public let capacity: UInt64
  private let slots: UnsafeMutableRawBufferPointer
  private let head: UnsafeMutablePointer<Atomic<UInt64>>
  private let tail: UnsafePointer<Atomic<UInt64>>
  private let droppedWord: UnsafeMutablePointer<Atomic<UInt64>>
  private let enables: TraceEnableMap
  private let clock: TimePage<C>
  /// The composition's opaque identity of the one thread allowed to write.
  private let thread: UInt64
  /// Events written so far.
  public private(set) var produced: UInt64

  public enum Outcome: Equatable, Sendable {
    /// Nobody records the category; nothing else was looked at.
    case disabled
    /// The record is in the ring and published.
    case stored
    /// The trace service has not made room; the event is counted as dropped.
    case full
    /// The time page could not give `Monotonic`. The event did not reach
    /// the ring, but only fullness counts in the ring's shared dropped
    /// count; the synchronous result is the caller's evidence for a retry.
    case noTime
    /// An enabled write was attempted on a thread other than the ring's
    /// owner. It is rejected before timestamp, content or ring work and is
    /// not an event lost to the ring.
    case wrongThread
    /// The event is not one a record can hold: an empty or overlong name,
    /// or arguments longer than the record has room for.
    case invalid
  }

  /// Initialize `region` as this thread's canonical trace ring of
  /// `capacity` records: the kernel has created and mapped the ring's
  /// Memory object, and this composition is what initializes it. `thread`
  /// is the composition's opaque identity of the only thread whose
  /// writes the writer may accept. The whole region is zeroed before the
  /// header is written, so a slot no event has reached never shows the
  /// trace service what the memory held before. Nil when the capacity is
  /// not one a ring may have, the region is not page-aligned or does not
  /// hold the whole ring.
  public init?(
    region: UnsafeMutableRawBufferPointer, capacity: UInt64,
    thread: UInt64, enables: TraceEnableMap, clock: TimePage<C>
  ) {
    guard UserTraceRingLayout.initialize(region: region, capacity: capacity),
      let base = region.baseAddress
    else { return nil }
    let head = (base + Int(UserTraceRingLayout.headOffset)).assumingMemoryBound(
      to: Atomic<UInt64>.self)
    let tail = (base + Int(UserTraceRingLayout.tailOffset)).assumingMemoryBound(
      to: Atomic<UInt64>.self)
    let dropped = (base + Int(UserTraceRingLayout.droppedOffset)).assumingMemoryBound(
      to: Atomic<UInt64>.self)
    self.capacity = capacity
    let recordsStart = Int(UserTraceRingLayout.recordsOffset)
    slots = UnsafeMutableRawBufferPointer(
      rebasing: region[recordsStart..<recordsStart + Int(capacity) * UserTraceRecord.byteCount])
    self.head = head
    self.tail = UnsafePointer(tail)
    droppedWord = dropped
    self.enables = enables
    self.clock = clock
    self.thread = thread
    produced = 0
  }

  /// Attach a writer to a ring the spawning composition has already
  /// initialized and mapped. The shared head is the durable producer count:
  /// constructing this writer does not reset, reorder or repeat a record,
  /// so a runtime may make the writer when its thread starts even though the
  /// kernel-facing association was made when the thread was spawned. Nil when
  /// the bytes are not a canonical initialized ring or the region is short.
  public init?(
    attaching region: UnsafeMutableRawBufferPointer,
    thread: UInt64, enables: TraceEnableMap, clock: TimePage<C>
  ) {
    guard let base = region.baseAddress,
      UInt(bitPattern: base) % UInt(UserTraceRingLayout.pageBytes) == 0,
      MemoryLayout<Atomic<UInt64>>.stride == 8, region.count >= Int(UserTraceRingLayout.pageBytes),
      let capacity = UserTraceRingLayout.capacity(of: UnsafeRawBufferPointer(region)),
      let bytes = UserTraceRingLayout.regionBytes(capacity: capacity),
      UInt64(region.count) >= bytes
    else { return nil }
    let head = (base + Int(UserTraceRingLayout.headOffset)).assumingMemoryBound(
      to: Atomic<UInt64>.self)
    let tail = (base + Int(UserTraceRingLayout.tailOffset)).assumingMemoryBound(
      to: Atomic<UInt64>.self)
    let dropped = (base + Int(UserTraceRingLayout.droppedOffset)).assumingMemoryBound(
      to: Atomic<UInt64>.self)
    self.capacity = capacity
    let recordsStart = Int(UserTraceRingLayout.recordsOffset)
    slots = UnsafeMutableRawBufferPointer(
      rebasing: region[recordsStart..<recordsStart + Int(capacity) * UserTraceRecord.byteCount])
    self.head = head
    self.tail = UnsafePointer(tail)
    droppedWord = dropped
    self.enables = enables
    self.clock = clock
    self.thread = thread
    produced = head.pointee.load(ordering: .acquiring)
  }

  /// Attach a writer to the initialized canonical ring at `baseAddress`,
  /// whose exact extent is read from the ring's own header. This is the
  /// companion of `threadTraceAddresses()`: the runtime record supplies the
  /// base once at thread start, and the already initialized header supplies
  /// the capacity. Nil when the base is not page-aligned, its header is not
  /// canonical.
  public init?(
    attachingBase baseAddress: UInt64, thread: UInt64, enables: TraceEnableMap, clock: TimePage<C>
  ) {
    guard baseAddress != 0, baseAddress % UserTraceRingLayout.pageBytes == 0,
      let base = UnsafeMutableRawPointer(bitPattern: UInt(baseAddress))
    else { return nil }
    let header = UnsafeMutableRawBufferPointer(start: base, count: Int(UserTraceRingLayout.pageBytes))
    guard let capacity = UserTraceRingLayout.capacity(of: UnsafeRawBufferPointer(header)),
      let bytes = UserTraceRingLayout.regionBytes(capacity: capacity)
    else { return nil }
    self.init(
      attaching: UnsafeMutableRawBufferPointer(start: base, count: Int(bytes)),
      thread: thread, enables: enables, clock: clock)
  }

  /// Enabled valid events of the owning thread that were not written
  /// because the ring was full. Read from the shared header, where the
  /// trace service reads it.
  public var dropped: UInt64 { droppedWord.pointee.load(ordering: .relaxed) }

  /// Count one enabled event that did not reach the ring, in the shared
  /// header the trace service reads.
  @inline(__always)
  private func countDropped() {
    droppedWord.pointee.wrappingAdd(1, ordering: .relaxed)
  }

  /// `Trace.enabled`: one load from the shared bitmap.
  @inline(__always)
  public func enabled(_ category: TraceCategory) -> Bool { enables.isEnabled(category) }

  /// `Trace.begin`: opens a slice on this thread.
  @inline(__always)
  public mutating func begin(
    _ category: TraceCategory, name: UnsafeRawBufferPointer,
    arguments: UnsafeRawBufferPointer = UnsafeRawBufferPointer(start: nil, count: 0),
    currentThread: UInt64
  ) -> Outcome {
    guard enables.isEnabled(category) else { return .disabled }
    return write(
      .begin, category, name: name, arguments: arguments, value: 0, phase: 0,
      currentThread: currentThread)
  }

  /// `Trace.end`: closes the innermost open slice of the category.
  @inline(__always)
  public mutating func end(_ category: TraceCategory, currentThread: UInt64) -> Outcome {
    guard enables.isEnabled(category) else { return .disabled }
    let none = UnsafeRawBufferPointer(start: nil, count: 0)
    return write(
      .end, category, name: none, arguments: none, value: 0, phase: 0,
      currentThread: currentThread)
  }

  /// `Trace.instant`.
  @inline(__always)
  public mutating func instant(
    _ category: TraceCategory, name: UnsafeRawBufferPointer,
    arguments: UnsafeRawBufferPointer = UnsafeRawBufferPointer(start: nil, count: 0),
    currentThread: UInt64
  ) -> Outcome {
    guard enables.isEnabled(category) else { return .disabled }
    return write(
      .instant, category, name: name, arguments: arguments, value: 0, phase: 0,
      currentThread: currentThread)
  }

  /// `Trace.counter`.
  @inline(__always)
  public mutating func counter(
    _ category: TraceCategory, name: UnsafeRawBufferPointer, value: Int64,
    currentThread: UInt64
  ) -> Outcome {
    guard enables.isEnabled(category) else { return .disabled }
    return write(
      .counter, category, name: name, arguments: UnsafeRawBufferPointer(start: nil, count: 0),
      value: UInt64(bitPattern: value), phase: 0, currentThread: currentThread)
  }

  /// `Trace.flow`: links slices across threads and processes by `flowId`.
  @inline(__always)
  public mutating func flow(
    _ category: TraceCategory, name: UnsafeRawBufferPointer, flowId: UInt64, phase: FlowPhase,
    currentThread: UInt64
  ) -> Outcome {
    guard enables.isEnabled(category) else { return .disabled }
    return write(
      .flow, category, name: name, arguments: UnsafeRawBufferPointer(start: nil, count: 0),
      value: flowId, phase: UInt8(phase.rawValue), currentThread: currentThread)
  }

  private mutating func write(
    _ kind: UserTraceRecord.Kind, _ category: TraceCategory, name: UnsafeRawBufferPointer,
    arguments: UnsafeRawBufferPointer, value: UInt64, phase: UInt8, currentThread: UInt64
  ) -> Outcome {
    // Ownership follows the enabled-bit test exactly: a disabled write is
    // still one bitmap load, while an enabled foreign-thread write does no
    // timestamp, content or ring work and is never a dropped event.
    guard currentThread == thread else { return .wrongThread }
    let nameCount = name.count
    guard nameCount <= UserTraceRecord.maximumName, (nameCount == 0) == (kind == .end),
      wireValidUTF8(name),
      arguments.count
        <= UserTraceRecord.byteCount - UserTraceRecord.payloadOffset - category.name.count
        - nameCount
    else { return .invalid }
    // The count read is the trace service's word and is not trusted: one
    // that makes no sense leaves no slot to write.
    let consumed = tail.pointee.load(ordering: .acquiring)
    guard consumed <= produced, produced - consumed < capacity, produced != UInt64.max else {
      countDropped()
      return .full
    }
    var now: UInt64?
    for _ in 0..<64 {
      now = clock.read(.monotonic)
      if now != nil { break }
    }
    guard let now else { return .noTime }
    let start = Int(produced & (capacity - 1)) * UserTraceRecord.byteCount
    let record = UnsafeMutableRawBufferPointer(
      rebasing: slots[start..<start + UserTraceRecord.byteCount])
    record[0] = UserTraceRecord.version
    record[UserTraceRecord.kindOffset] = kind.rawValue
    record[2] = 0
    record[UserTraceRecord.categoryCountOffset] = UInt8(category.name.count)
    record[UserTraceRecord.nameCountOffset] = UInt8(nameCount)
    record[UserTraceRecord.phaseOffset] = phase
    Wire.put(UInt16(arguments.count), record, UserTraceRecord.argumentCountOffset)
    Wire.put(now, record, UserTraceRecord.monotonicOffset)
    Wire.put(value, record, UserTraceRecord.valueOffset)
    Wire.put(UInt64(0), record, 24)
    var at = UserTraceRecord.payloadOffset
    (record.baseAddress! + at).copyMemory(
      from: category.name.baseAddress!, byteCount: category.name.count)
    at += category.name.count
    if nameCount > 0 {
      (record.baseAddress! + at).copyMemory(from: name.baseAddress!, byteCount: nameCount)
      at += nameCount
    }
    if arguments.count > 0 {
      (record.baseAddress! + at).copyMemory(
        from: arguments.baseAddress!, byteCount: arguments.count)
      at += arguments.count
    }
    // A slot is reused: what an older record left after this one's end must
    // not reach the trace service.
    Wire.zero(record, at..<UserTraceRecord.byteCount)
    produced += 1
    head.pointee.store(produced, ordering: .releasing)
    return .stored
  }
}

/// The trace surface of one running thread after it has discovered its
/// runtime-record addresses. This is the no-kernel-entry implementation of
/// LibTessera.md section 20.1 for a thread that has a ring; the kernel-entering
/// `LibTessera.trace*` methods remain the implementation for a thread that
/// does not. The value must stay with that one thread because it is the ring's
/// only writer.
public struct ThreadTrace<C: CounterSource>: ~Copyable {
  private var ring: ThreadTraceRing<C>

  /// Nil when either address is zero or misaligned, the bitmap cannot be a
  /// canonical enable map, or the ring bytes are not an initialized canonical
  /// ring, or the calling thread has no Tarwin control block whose address
  /// can be its ownership token. `ringBase` and `enableMapBase` normally
  /// come once from `LibTessera.threadTraceAddresses()`.
  public init?(clock: TimePage<C>, ringBase: UInt64, enableMapBase: UInt64) {
    let thread = currentArchitecturalThreadToken()
    guard thread != 0, ringBase != 0, enableMapBase != 0,
      enableMapBase % UserTraceRingLayout.pageBytes == 0,
      let bitmapBase = UnsafeRawPointer(bitPattern: UInt(enableMapBase))
    else { return nil }
    let bitmap = UnsafeRawBufferPointer(
      start: bitmapBase, count: Int(ThreadTraceConfiguration.enableMapBytes))
    guard let enables = TraceEnableMap(bitmap: bitmap),
      let ring = ThreadTraceRing(
        attachingBase: ringBase, thread: thread, enables: enables, clock: clock)
    else { return nil }
    self.ring = ring
  }

  public func traceEnabled(category: TraceCategory) -> Bool { ring.enabled(category) }

  public mutating func traceBegin(
    category: TraceCategory, name: UnsafeRawBufferPointer,
    arguments: UnsafeRawBufferPointer = UnsafeRawBufferPointer(start: nil, count: 0)
  ) -> ThreadTraceRing<C>.Outcome {
    ring.begin(
      category, name: name, arguments: arguments,
      currentThread: currentArchitecturalThreadToken())
  }

  public mutating func traceEnd(category: TraceCategory) -> ThreadTraceRing<C>.Outcome {
    ring.end(category, currentThread: currentArchitecturalThreadToken())
  }

  public mutating func traceInstant(
    category: TraceCategory, name: UnsafeRawBufferPointer,
    arguments: UnsafeRawBufferPointer = UnsafeRawBufferPointer(start: nil, count: 0)
  ) -> ThreadTraceRing<C>.Outcome {
    ring.instant(
      category, name: name, arguments: arguments,
      currentThread: currentArchitecturalThreadToken())
  }

  public mutating func traceCounter(
    category: TraceCategory, name: UnsafeRawBufferPointer, value: Int64
  ) -> ThreadTraceRing<C>.Outcome {
    ring.counter(
      category, name: name, value: value,
      currentThread: currentArchitecturalThreadToken())
  }

  public mutating func traceFlow(
    category: TraceCategory, name: UnsafeRawBufferPointer, flowId: UInt64, phase: FlowPhase
  ) -> ThreadTraceRing<C>.Outcome {
    ring.flow(
      category, name: name, flowId: flowId, phase: phase,
      currentThread: currentArchitecturalThreadToken())
  }
}
