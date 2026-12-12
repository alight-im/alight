import Synchronization
import TarwinTrace

// LibTessera section 20.1: "Trace events go to a per-process shared ring
// consumed by the system tracer", and a category is recorded while its bit
// of a shared bitmap is set. A thread with a ring of its own writes its
// events there without entering the kernel (Tarwin section 28.2, LT-037);
// the six trace calls are for a thread that has none, and their events go
// to the rings here, one per CPU, in one region of whole pages the trace
// service maps. All fields are little-endian.
//
// Directory page:
//   0     u32 magic 54 55 54 52 ("TUTR"), u16 version 1, u16 ring count
//   8     u32 slots each ring holds (a power of two), u32 slot bytes (272)
//   64    u64 waiting: the service stores 1 before it sleeps; the kernel
//         clears it and wakes the service when it publishes an event
//
// Each ring, `pageBytes + capacity * slotBytes` rounded up to whole pages,
// ring `n` at `pageBytes + n * ringBytes`:
//   64    u64 head: events published since the ring was made
//   128   u64 tail: events the service has taken
//   192   u64 lost: events of enabled categories not written (the ring was
//         full, or the event does not fit a record)
//   4096  `capacity` slots; event `e` is slot `e % capacity`
//
// A slot:
//   0     u64 koid of the process that made the call
//   8     u64 koid of the thread that made the call
//   16    the 256-byte user trace record of Tarwin section 28.2, exactly as
//         a thread's own ring holds it (tarwin-trace `parseUserTraceRecord`)
//
// The head is published after the slot's bytes; the kernel keeps its own
// head and treats the tail as untrusted. Unconsumed events are never
// overwritten: with the ring full the new event is counted as lost.
public enum UserTraceRingLayout {
  public static let magic: UInt32 = 0x5254_5554
  public static let version: UInt16 = 1
  public static let pageBytes = 4096
  public static let waitingOffset = 64
  public static let headOffset = 64
  public static let tailOffset = 128
  public static let lostOffset = 192
  public static let slotsOffset = 4096
  public static let attributionBytes = 16
  public static let recordBytes = 256
  public static let slotBytes = 272
  public static let payloadOffset = 32
  public static let maximumCategory = 64
  public static let maximumName = 128
  public static let maximumRings = 4096

  public static func validCapacity(_ capacity: Int) -> Bool {
    capacity >= 64 && capacity <= 65_536 && capacity & (capacity - 1) == 0
  }

  /// Whole pages one ring of `capacity` slots occupies.
  public static func ringBytes(capacity: Int) -> Int? {
    guard validCapacity(capacity) else { return nil }
    return (slotsOffset + capacity * slotBytes + pageBytes - 1) & ~(pageBytes - 1)
  }

  public static func regionBytes(rings: Int, capacity: Int) -> Int? {
    guard rings >= 1, rings <= maximumRings, let ring = ringBytes(capacity: capacity) else {
      return nil
    }
    return pageBytes + rings * ring
  }

  /// Bytes of an enable bitmap: a power of two from 8 to 16,384 (LT-037).
  public static func validBitmapBytes(_ bytes: Int) -> Bool {
    bytes >= 8 && bytes <= 16_384 && bytes & (bytes - 1) == 0
  }
}

/// The kinds of user trace record (Tarwin section 28.2).
enum UserTraceEvent: UInt8 {
  case begin = 1
  case end = 2
  case instant = 3
  case counter = 4
  case flow = 5
}

/// What the kernel keeps about one CPU's trace ring outside the shared
/// region.
public struct UserTraceCursor: ~Copyable {
  var head: UInt64 = 0
  var lost: UInt64 = 0
  public init() {}
}

/// The bit of a category in an enable bitmap of `bitCount` bits, a power of
/// two: the 64-bit FNV-1a hash of the name, its halves exclusive-ored,
/// reduced to the bitmap (LT-037). LibTessera computes the same.
// Invariant: Reads `category`'s own bytes.
@inline(__always)
func traceCategoryBit(_ category: UnsafeRawBufferPointer, bitCount: UInt64) -> UInt64 {
  var hash: UInt64 = 0xcbf2_9ce4_8422_2325
  for unsafe byte in unsafe category {
    hash ^= UInt64(byte)
    hash = hash &* 0x0000_0100_0000_01b3
  }
  return (hash ^ (hash >> 32)) & (bitCount - 1)
}

/// One CPU's trace ring, the kernel's end. Its only writer is code running
/// on that CPU with preemption and interrupt re-entry disabled.
@safe
struct UserTraceRing {
  // Invariant: `base` is the ring's header page, followed by `capacity`
  // slots, inside the region the space was made over; `cursor` is this
  // ring's record in the pinned slab.
  let base: UnsafeMutableRawPointer
  let cursor: UnsafeMutablePointer<UserTraceCursor>
  let capacity: Int

  // Invariant: `cursor` and `base` as above.
  private func countLost() {
    let lost = unsafe cursor.pointee.lost &+ 1
    unsafe cursor.pointee.lost = lost
    unsafe sharedWord(base, UserTraceRingLayout.lostOffset).pointee.store(lost, ordering: .relaxed)
  }

  /// Write one event. False when it was counted as lost instead.
  // Invariant: The slot index is reduced by the capacity, so the slot is
  // inside the ring; the three fields were checked to fit the record
  // before any byte is written.
  func write(
    _ kind: UserTraceEvent, value: UInt64, phase: UInt8, monotonic: UInt64, process: UInt64,
    thread: UInt64, category: UnsafeRawBufferPointer, name: UnsafeRawBufferPointer,
    args: UnsafeRawBufferPointer
  ) -> Bool {
    let room = UserTraceRingLayout.recordBytes - UserTraceRingLayout.payloadOffset
    guard category.count >= 1, category.count <= UserTraceRingLayout.maximumCategory,
      name.count <= UserTraceRingLayout.maximumName,
      (kind == .end) == (name.count == 0), kind != .end || args.count == 0,
      kind == .begin || kind == .instant || args.count == 0, phase <= 2,
      args.count <= room - category.count - name.count
    else {
      countLost()
      return false
    }
    let head = unsafe cursor.pointee.head
    let tail = unsafe sharedWord(base, UserTraceRingLayout.tailOffset).pointee.load(ordering: .acquiring)
    // A tail ahead of the head or more than a ring behind it is not one
    // the service can have reached: the ring is treated as full.
    guard head &- tail < UInt64(capacity) else {
      countLost()
      return false
    }
    let slot = unsafe base
      + (UserTraceRingLayout.slotsOffset
        + Int(head & UInt64(capacity - 1)) * UserTraceRingLayout.slotBytes)
    unsafe slot.storeBytes(of: process.littleEndian, as: UInt64.self)
    unsafe slot.storeBytes(of: thread.littleEndian, toByteOffset: 8, as: UInt64.self)
    let record = unsafe slot + UserTraceRingLayout.attributionBytes
    let first =
      UInt64(1) | UInt64(kind.rawValue) << 8 | UInt64(category.count) << 24
      | UInt64(name.count) << 32 | UInt64(phase) << 40 | UInt64(args.count) << 48
    unsafe record.storeBytes(of: first.littleEndian, as: UInt64.self)
    unsafe record.storeBytes(of: monotonic.littleEndian, toByteOffset: 8, as: UInt64.self)
    unsafe record.storeBytes(of: value.littleEndian, toByteOffset: 16, as: UInt64.self)
    unsafe record.storeBytes(of: 0, toByteOffset: 24, as: UInt64.self)
    var at = UserTraceRingLayout.payloadOffset
    if let from = category.baseAddress {
      unsafe (record + at).copyMemory(from: from, byteCount: category.count)
    }
    at += category.count
    if name.count != 0, let from = name.baseAddress {
      unsafe (record + at).copyMemory(from: from, byteCount: name.count)
    }
    at += name.count
    if args.count != 0, let from = args.baseAddress {
      unsafe (record + at).copyMemory(from: from, byteCount: args.count)
    }
    at += args.count
    // Every byte of the slot is written: a reused slot holds an older
    // event's bytes.
    unsafe (record + at).initializeMemory(
      as: UInt8.self, repeating: 0, count: UserTraceRingLayout.recordBytes - at)
    unsafe cursor.pointee.head = head &+ 1
    unsafe sharedWord(base, UserTraceRingLayout.headOffset).pointee.store(
      head &+ 1, ordering: .sequentiallyConsistent)
    return true
  }
}

/// The trace service's end of the mapped region. Nothing in it is trusted
/// beyond what `init` checked; the service parses each record it copies.
@safe
public struct UserTraceReader {
  // Invariant: `base` is the start of a mapping at least
  // `regionBytes(rings:capacity:)` long, checked in `init`.
  private let base: UnsafeMutableRawPointer
  public let rings: Int
  public let capacity: Int
  private let ringBytes: Int

  /// Nil unless `mapping` starts with a version-1 trace directory whose
  /// geometry fits inside the mapping.
  // Invariant: Reads the first sixteen bytes after the length check.
  public init?(mapping: UnsafeMutableRawBufferPointer) {
    guard let base = mapping.baseAddress, mapping.count >= UserTraceRingLayout.pageBytes,
      UInt(bitPattern: base) & 7 == 0
    else { return nil }
    let first = unsafe UInt64(littleEndian: base.load(as: UInt64.self))
    let second = unsafe UInt64(littleEndian: base.load(fromByteOffset: 8, as: UInt64.self))
    let rings = Int(first >> 48)
    let capacity = Int(second & 0xffff_ffff)
    guard first & 0xffff_ffff == UInt64(UserTraceRingLayout.magic),
      (first >> 32) & 0xffff == UInt64(UserTraceRingLayout.version),
      second >> 32 == UInt64(UserTraceRingLayout.slotBytes),
      let ring = UserTraceRingLayout.ringBytes(capacity: capacity),
      let bytes = UserTraceRingLayout.regionBytes(rings: rings, capacity: capacity),
      mapping.count >= bytes
    else { return nil }
    unsafe self.base = base
    self.rings = rings
    self.capacity = capacity
    ringBytes = ring
  }

  // Invariant: `ring < rings`, checked by the callers.
  private func ringBase(_ ring: Int) -> UnsafeMutableRawPointer {
    unsafe base + (UserTraceRingLayout.pageBytes + ring * ringBytes)
  }

  /// Events of enabled categories the kernel could not write on `ring`.
  public func lost(ofRing ring: Int) -> UInt64 {
    guard ring >= 0, ring < rings else { return 0 }
    // Invariant: The checked ring's directory page holds the loss counter
    // at this offset inside the region.
    return unsafe sharedWord(ringBase(ring), UserTraceRingLayout.lostOffset).pointee.load(
      ordering: .relaxed)
  }

  /// Say that the service is about to sleep; it then looks at every ring
  /// once more. An event published after this store wakes it.
  public func announceWaiting() {
    // Invariant: `base` is the directory page the layout gives the waiting
    // word.
    unsafe sharedWord(base, UserTraceRingLayout.waitingOffset).pointee.store(
      1, ordering: .sequentiallyConsistent)
  }

  /// Copy the oldest unconsumed slot of `ring` into `slot`, which must hold
  /// `UserTraceRingLayout.slotBytes`, and give the slot back to the kernel.
  /// False when the ring is empty.
  // Invariant: The slot index is reduced by the capacity; `slot` holds a
  // whole slot.
  public func take(ring: Int, into slot: UnsafeMutableRawBufferPointer) -> Bool {
    guard ring >= 0, ring < rings, slot.count >= UserTraceRingLayout.slotBytes,
      let out = slot.baseAddress
    else { return false }
    let ringBase = unsafe ringBase(ring)
    let tailWord = unsafe sharedWord(ringBase, UserTraceRingLayout.tailOffset)
    let tail = unsafe tailWord.pointee.load(ordering: .relaxed)
    let head = unsafe sharedWord(ringBase, UserTraceRingLayout.headOffset).pointee.load(
      ordering: .sequentiallyConsistent)
    guard head != tail, head &- tail <= UInt64(capacity) else { return false }
    unsafe out.copyMemory(
      from: ringBase
        + (UserTraceRingLayout.slotsOffset
          + Int(tail & UInt64(capacity - 1)) * UserTraceRingLayout.slotBytes),
      byteCount: UserTraceRingLayout.slotBytes)
    unsafe tailWord.pointee.store(tail &+ 1, ordering: .releasing)
    return true
  }

  /// The composed service end of `ring`: a validated drain cursor resumed
  /// from the tail the last service published, not a raw copy operation.
  /// Nil when `ring` is outside the region.
  public func serviceRing(_ ring: Int) -> UserTraceCallServiceRing? {
    guard ring >= 0, ring < rings else { return nil }
    return unsafe UserTraceCallServiceRing(base: ringBase(ring), capacity: capacity)
  }
}

/// One fixed validated fallback trace event: the caller attribution from a
/// shared-ring slot and the canonical 256-byte record snapshot the service
/// accepted. The shared memory is copied once before validation, so writable
/// user or service memory cannot change evidence after it has been accepted.
public struct UserTraceCallRecord: Sendable {
  public let process: UInt64
  public let thread: UInt64
  public let header: UserTraceRecordHeader
  public let bytes: InlineArray<256, UInt8>

  init(process: UInt64, thread: UInt64, header: UserTraceRecordHeader, bytes: InlineArray<256, UInt8>) {
    self.process = process
    self.thread = thread
    self.header = header
    self.bytes = bytes
  }

  /// Byte `index` of the accepted canonical record, zero outside it.
  public func byte(_ index: UInt64) -> UInt8 {
    index < UserTraceLayout.recordBytes ? bytes[Int(index)] : 0
  }
}

public enum UserTraceCallDrainResult: Equatable {
  case empty, progress, backpressure, invalid
}

@inline(__always)
private func traceCallWord(_ bytes: InlineArray<272, UInt8>, at offset: Int) -> UInt64 {
  var value: UInt64 = 0
  var index = 0
  while index < 8 {
    value |= UInt64(bytes[offset + index]) << UInt64(index * 8)
    index += 1
  }
  return value
}

/// The validated cursor of one kernel fallback trace ring. Validation and
/// output backpressure complete before the shared tail moves: malformed or
/// undelivered evidence is never skipped silently. A replacement service
/// constructs the cursor from the ring's published tail, so it resumes after
/// records the previous service accepted without replaying them.
public struct UserTraceCallDrain: ~Copyable {
  public let capacity: UInt64
  public private(set) var consumed: UInt64

  public init?(capacity: Int, consumed: UInt64 = 0) {
    guard UserTraceRingLayout.validCapacity(capacity) else { return nil }
    self.capacity = UInt64(capacity)
    self.consumed = consumed
  }

  /// Take at most one slot. `copyByte` reads shared memory; it is called
  /// only inside the ring whose capacity this drain was constructed for.
  /// `sink` returning false is service backpressure, not evidence consumed.
  public mutating func step(
    head: UInt64,
    copyByte: (UInt64, UInt64) -> UInt8?,
    sink: (borrowing UserTraceCallRecord) -> Bool,
    releaseTail: (UInt64) -> Void
  ) -> UserTraceCallDrainResult {
    guard head >= consumed, head - consumed <= capacity else { return .invalid }
    guard head != consumed else { return .empty }
    let slot = consumed & (capacity - 1)
    var slotBytes: InlineArray<272, UInt8> = .init(repeating: 0)
    var index = 0
    while index < UserTraceRingLayout.slotBytes {
      guard let byte = copyByte(slot, UInt64(index)) else { return .invalid }
      slotBytes[index] = byte
      index += 1
    }
    var recordBytes: InlineArray<256, UInt8> = .init(repeating: 0)
    index = 0
    while index < Int(UserTraceLayout.recordBytes) {
      recordBytes[index] = slotBytes[UserTraceRingLayout.attributionBytes + index]
      index += 1
    }
    guard let header = parseUserTraceRecord({ recordBytes[Int($0)] }) else { return .invalid }
    let record = UserTraceCallRecord(
      process: traceCallWord(slotBytes, at: 0), thread: traceCallWord(slotBytes, at: 8),
      header: header, bytes: recordBytes)
    guard sink(record) else { return .backpressure }
    consumed += 1
    releaseTail(consumed)
    return .progress
  }
}

/// The trace service's composed end of one CPU's kernel fallback ring. This
/// is the drain contract for events written by the six `Trace` system calls
/// when a thread has no ring of its own; it is not the per-thread ring of
/// Tarwin §28.2, whose service end is tarwin-trace's `UserTraceServiceRing`.
@safe
public struct UserTraceCallServiceRing: ~Copyable {
  // Invariant: `base` is the validated ring base in the pinned mapped region
  // whose geometry `UserTraceReader.init` checked; the service owns the
  // mapping for as long as this value exists.
  private let base: UnsafeMutableRawPointer
  public let capacity: Int
  public private(set) var drain: UserTraceCallDrain

  init?(base: UnsafeMutableRawPointer, capacity: Int) {
    // Invariant: `base` is a checked ring base, so the tail word lies in
    // its header page.
    let tail = unsafe sharedWord(base, UserTraceRingLayout.tailOffset).pointee.load(
      ordering: .acquiring)
    guard let drain = UserTraceCallDrain(capacity: capacity, consumed: tail) else { return nil }
    unsafe self.base = base
    self.capacity = capacity
    self.drain = drain
  }

  /// Slots the kernel has published on this ring.
  public func head() -> UInt64 {
    // Invariant: `base` is a checked ring base, so the head word lies in
    // its header page.
    unsafe sharedWord(base, UserTraceRingLayout.headOffset).pointee.load(
      ordering: .sequentiallyConsistent)
  }

  /// Slots the service has already given back.
  public func tail() -> UInt64 {
    // Invariant: `base` is a checked ring base, so the tail word lies in
    // its header page.
    unsafe sharedWord(base, UserTraceRingLayout.tailOffset).pointee.load(ordering: .acquiring)
  }

  /// Enabled events the kernel counted as lost on this ring.
  public var lost: UInt64 {
    // Invariant: `base` is a checked ring base, so the loss word lies in
    // its header page.
    unsafe sharedWord(base, UserTraceRingLayout.lostOffset).pointee.load(ordering: .relaxed)
  }

  // Invariant: `slot` and `index` are bounds-checked before the byte is
  // read, so the load is inside the checked ring's slot region.
  private static func copyByte(
    base: UnsafeMutableRawPointer, capacity: Int, slot: UInt64, index: UInt64
  ) -> UInt8? {
    guard slot < UInt64(capacity), index < UInt64(UserTraceRingLayout.slotBytes) else { return nil }
    let at = UserTraceRingLayout.slotsOffset
      + Int(slot) * UserTraceRingLayout.slotBytes + Int(index)
    return unsafe base.load(fromByteOffset: at, as: UInt8.self)
  }

  /// Drain whole fallback trace events until the ring is empty or a terminal
  /// service condition stops the pass. Backpressure and malformed shared
  /// evidence retain exactly the same ownership semantics as one `step`.
  public mutating func drain(
    sink: (borrowing UserTraceCallRecord) -> Bool
  ) -> UserTraceCallDrainResult {
    while true {
      let result = step(sink: sink)
      guard result == .progress else { return result }
    }
  }

  /// The sleeping-service publication race sequence: drain first, publish the
  /// waiting announcement through the region owner, then drain once more. The
  /// region owner supplies `announce` because this per-ring cursor does not
  /// know the directory page; the second drain closes the race without moving
  /// a tail ahead of accepted evidence.
  public mutating func prepareForSleep(
    announce: () -> Void,
    sink: (borrowing UserTraceCallRecord) -> Bool
  ) -> UserTraceCallDrainResult {
    let first = drain(sink: sink)
    guard first == .empty else { return first }
    announce()
    return drain(sink: sink)
  }

  /// Copy, validate and deliver at most one fallback trace event. The shared
  /// tail advances only after `sink` has accepted the stable snapshot.
  public mutating func step(
    sink: (borrowing UserTraceCallRecord) -> Bool
  ) -> UserTraceCallDrainResult {
    let base = unsafe self.base
    let capacity = self.capacity
    return drain.step(
      head: head(),
      copyByte: { unsafe Self.copyByte(base: base, capacity: capacity, slot: $0, index: $1) },
      sink: sink,
      releaseTail: { value in
        // Invariant: `base` is a checked ring base, so the tail word lies in
        // its header page.
        unsafe sharedWord(base, UserTraceRingLayout.tailOffset).pointee.store(
          value, ordering: .releasing)
      })
  }
}
