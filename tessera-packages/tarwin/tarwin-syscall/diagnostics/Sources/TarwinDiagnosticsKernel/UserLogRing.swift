import Synchronization

// LibTessera section 20.1: `Log.write` entries are "ring-buffered by the
// system logger". The kernel's end is one region of whole pages that the
// logger service maps: a directory page, then one ring per CPU. All fields
// are little-endian.
//
// Directory page:
//   0     u32 magic 54 55 4C 47 ("TULG"), u16 version 1, u16 ring count
//   8     u64 bytes of records each ring holds (a power of two)
//   64    u64 waiting: the logger stores 1 before it sleeps; the kernel
//         clears it and wakes the logger when it publishes a record
//
// Each ring, `pageBytes + capacity` bytes, ring `n` at
// `pageBytes + n * (pageBytes + capacity)`:
//   64    u64 head: bytes of records published since the ring was made
//   128   u64 oldest: position of the oldest record still whole
//   4096  `capacity` bytes of records; position `p` is byte `p % capacity`
//
// A record is a multiple of 8 bytes and may wrap around the end of the ring:
//   0     u32 record bytes, padding included
//   4     u8 level (0 Trace to 6 Fault), u8 subsystem bytes, u8 category
//         bytes, u8 zero
//   8     u64 sequence: records written to this ring before this one
//   16    u64 Monotonic nanoseconds at the write
//   24    u64 koid of the writing process
//   32    u64 koid of the writing thread
//   40    u32 message bytes, u32 zero
//   48    subsystem, category, message, then zeros to a multiple of 8
//
// A full ring drops its oldest records (EX-017): the kernel moves `oldest`
// past them before it overwrites their bytes, and publishes `head` after the
// new record's bytes. A reader that copied a record checks `oldest` again:
// when it moved past the record, the copy may be torn and is thrown away.
// The gap in `sequence` tells the reader how many records it lost.
public enum UserLogLayout {
  public static let magic: UInt32 = 0x474C_5554
  public static let version: UInt16 = 1
  public static let pageBytes = 4096
  public static let waitingOffset = 64
  public static let headOffset = 64
  public static let oldestOffset = 128
  public static let recordsOffset = 4096
  public static let recordHeaderBytes = 48
  public static let maximumSubsystem = 64
  public static let maximumCategory = 64
  public static let maximumMessage = 4096
  /// The longest record: the header and three full fields.
  public static let maximumRecordBytes = 48 + 64 + 64 + 4096
  public static let maximumRings = 4096

  /// A ring holds at least four of the longest records.
  public static func validCapacity(_ capacity: Int) -> Bool {
    capacity >= 32_768 && capacity <= 1 << 30 && capacity & (capacity - 1) == 0
  }

  /// Whole pages the region of `rings` rings of `capacity` bytes occupies.
  public static func regionBytes(rings: Int, capacity: Int) -> Int? {
    guard rings >= 1, rings <= maximumRings, validCapacity(capacity) else { return nil }
    return pageBytes + rings * (pageBytes + capacity)
  }

  static func recordBytes(subsystem: Int, category: Int, message: Int) -> Int {
    (recordHeaderBytes + subsystem + category + message + 7) & ~7
  }
}

// Invariant: The shared region is zeroed memory written only through these
// atomic words, so its bytes are already bound to `Atomic<UInt64>` at every
// directory offset the layouts define.
@inline(__always)
func sharedWord(_ base: UnsafeMutableRawPointer, _ offset: Int) -> UnsafeMutablePointer<Atomic<UInt64>> {
  unsafe (base + offset).assumingMemoryBound(to: Atomic<UInt64>.self)
}

/// What the kernel keeps about one CPU's log ring outside the shared region:
/// nothing the logger can write decides where the kernel writes.
public struct UserLogCursor: ~Copyable {
  var head: UInt64 = 0
  var oldest: UInt64 = 0
  var sequence: UInt64 = 0
  public init() {}
}

/// One CPU's log ring, the kernel's end. Its only writer is code running on
/// that CPU with preemption and interrupt re-entry disabled.
@safe
struct UserLogRing {
  // Invariant: `base` is the ring's header page, followed by `capacity`
  // bytes of records, inside the region the space was made over; `cursor`
  // is this ring's record in the pinned slab.
  let base: UnsafeMutableRawPointer
  let cursor: UnsafeMutablePointer<UserLogCursor>
  let capacity: Int

  // Invariant: Positions are reduced by the capacity, a power of two, so
  // every access is inside the ring's `capacity` bytes.
  @inline(__always)
  private func copyIn(_ source: UnsafeRawBufferPointer, at position: UInt64) {
    guard source.count != 0, let from = source.baseAddress else { return }
    let records = unsafe base + UserLogLayout.recordsOffset
    let at = Int(position & UInt64(capacity - 1))
    let leading = min(source.count, capacity - at)
    unsafe (records + at).copyMemory(from: from, byteCount: leading)
    if leading < source.count {
      unsafe records.copyMemory(from: from + leading, byteCount: source.count - leading)
    }
  }

  /// Append one record, dropping the oldest ones until it fits.
  // Invariant: As `copyIn`; the length of a record to drop is read from the
  // ring and believed only when it is a record length inside the published
  // bytes, so a region the logger could write to cannot move `oldest` out
  // of `oldest...head`.
  func append(
    level: UInt8, monotonic: UInt64, process: UInt64, thread: UInt64,
    subsystem: UnsafeRawBufferPointer, category: UnsafeRawBufferPointer,
    message: UnsafeRawBufferPointer
  ) {
    guard subsystem.count <= UserLogLayout.maximumSubsystem,
      category.count <= UserLogLayout.maximumCategory,
      message.count <= UserLogLayout.maximumMessage
    else { return }
    let need = UserLogLayout.recordBytes(
      subsystem: subsystem.count, category: category.count, message: message.count)
    let records = unsafe base + UserLogLayout.recordsOffset
    var head = unsafe cursor.pointee.head
    var oldest = unsafe cursor.pointee.oldest
    if head &- oldest &+ UInt64(need) > UInt64(capacity) {
      repeat {
        let at = Int(oldest & UInt64(capacity - 1))
        let length = unsafe UInt64(UInt32(littleEndian: records.load(fromByteOffset: at, as: UInt32.self)))
        if length & 7 != 0 || length < UInt64(UserLogLayout.recordHeaderBytes)
          || length > UInt64(UserLogLayout.maximumRecordBytes) || length > head &- oldest
        {
          oldest = head
        } else {
          oldest &+= length
        }
      } while head &- oldest &+ UInt64(need) > UInt64(capacity)
      unsafe cursor.pointee.oldest = oldest
      unsafe sharedWord(base, UserLogLayout.oldestOffset).pointee.store(oldest, ordering: .sequentiallyConsistent)
    }
    var header = InlineArray<48, UInt8>(repeating: 0)
    let sequence = unsafe cursor.pointee.sequence
    withUnsafeMutableBytes(of: &header) { raw in
      unsafe raw.storeBytes(of: UInt32(need).littleEndian, toByteOffset: 0, as: UInt32.self)
      unsafe raw.storeBytes(of: level, toByteOffset: 4, as: UInt8.self)
      unsafe raw.storeBytes(of: UInt8(subsystem.count), toByteOffset: 5, as: UInt8.self)
      unsafe raw.storeBytes(of: UInt8(category.count), toByteOffset: 6, as: UInt8.self)
      unsafe raw.storeBytes(of: sequence.littleEndian, toByteOffset: 8, as: UInt64.self)
      unsafe raw.storeBytes(of: monotonic.littleEndian, toByteOffset: 16, as: UInt64.self)
      unsafe raw.storeBytes(of: process.littleEndian, toByteOffset: 24, as: UInt64.self)
      unsafe raw.storeBytes(of: thread.littleEndian, toByteOffset: 32, as: UInt64.self)
      unsafe raw.storeBytes(of: UInt32(message.count).littleEndian, toByteOffset: 40, as: UInt32.self)
      unsafe copyIn(UnsafeRawBufferPointer(raw), at: head)
    }
    var at = head &+ UInt64(UserLogLayout.recordHeaderBytes)
    unsafe copyIn(subsystem, at: at)
    at &+= UInt64(subsystem.count)
    unsafe copyIn(category, at: at)
    at &+= UInt64(category.count)
    unsafe copyIn(message, at: at)
    at &+= UInt64(message.count)
    // The padding is written too: a reused ring holds older records' bytes.
    var zeros: UInt64 = 0
    withUnsafeBytes(of: &zeros) { raw in
      unsafe copyIn(UnsafeRawBufferPointer(rebasing: raw[0..<Int(head &+ UInt64(need) &- at)]), at: at)
    }
    head &+= UInt64(need)
    unsafe cursor.pointee.head = head
    unsafe cursor.pointee.sequence = sequence &+ 1
    unsafe sharedWord(base, UserLogLayout.headOffset).pointee.store(head, ordering: .sequentiallyConsistent)
  }
}

/// One record as the reader copied it out. The three fields are ranges of
/// the buffer the record was copied into.
public struct UserLogRecord: Equatable, Sendable {
  public let level: UInt8
  public let sequence: UInt64
  public let monotonicNanos: UInt64
  public let process: UInt64
  public let thread: UInt64
  public let subsystem: Range<Int>
  public let category: Range<Int>
  public let message: Range<Int>
}

/// The logger service's end of the mapped log region: one position per ring,
/// kept by the reader. Nothing in the region is trusted beyond what `init`
/// checked; every record is validated after it is copied.
@safe
public struct UserLogReader {
  // Invariant: `base` is the start of a mapping at least
  // `regionBytes(rings:capacity:)` long, checked in `init`.
  private let base: UnsafeMutableRawPointer
  public let rings: Int
  public let capacity: Int

  /// Nil unless `mapping` starts with a version-1 log directory whose
  /// geometry fits inside the mapping.
  // Invariant: Reads the first sixteen bytes after the length check.
  public init?(mapping: UnsafeMutableRawBufferPointer) {
    guard let base = mapping.baseAddress, mapping.count >= UserLogLayout.pageBytes,
      UInt(bitPattern: base) & 7 == 0
    else { return nil }
    let first = unsafe UInt64(littleEndian: base.load(as: UInt64.self))
    let second = unsafe UInt64(littleEndian: base.load(fromByteOffset: 8, as: UInt64.self))
    guard first & 0xffff_ffff == UInt64(UserLogLayout.magic),
      (first >> 32) & 0xffff == UInt64(UserLogLayout.version),
      second <= UInt64(1 << 30),
      let bytes = UserLogLayout.regionBytes(rings: Int(first >> 48), capacity: Int(second)),
      mapping.count >= bytes
    else { return nil }
    unsafe self.base = base
    rings = Int(first >> 48)
    capacity = Int(second)
  }

  // Invariant: `ring < rings`, checked by the callers.
  private func ringBase(_ ring: Int) -> UnsafeMutableRawPointer {
    unsafe base + (UserLogLayout.pageBytes + ring * (UserLogLayout.pageBytes + capacity))
  }

  /// Bytes the kernel has published on `ring`: where a reader that wants
  /// only new records starts.
  public func head(ofRing ring: Int) -> UInt64 {
    guard ring >= 0, ring < rings else { return 0 }
    // Invariant: The checked ring's directory page holds the head word at
    // this offset inside the region.
    return unsafe sharedWord(ringBase(ring), UserLogLayout.headOffset).pointee.load(
      ordering: .sequentiallyConsistent)
  }

  /// Say that the reader is about to sleep. It then looks at every ring
  /// once more and sleeps only when all are empty: a record published after
  /// this store wakes it.
  public func announceWaiting() {
    // Invariant: `base` is the directory page the layout gives the waiting
    // word.
    unsafe sharedWord(base, UserLogLayout.waitingOffset).pointee.store(1, ordering: .sequentiallyConsistent)
  }

  /// Copy the record at `position` of `ring` into `buffer`, which must hold
  /// `UserLogLayout.maximumRecordBytes`, and move `position` past it. Nil
  /// when the ring holds nothing newer. A position the kernel has already
  /// overwritten moves to the oldest record still whole.
  // Invariant: Ring positions are reduced by the capacity; `buffer` is
  // written only below the validated record length, which it can hold.
  public func next(
    ring: Int, position: inout UInt64, into buffer: UnsafeMutableRawBufferPointer
  ) -> UserLogRecord? {
    guard ring >= 0, ring < rings, buffer.count >= UserLogLayout.maximumRecordBytes,
      let out = buffer.baseAddress
    else { return nil }
    let ringBase = unsafe ringBase(ring)
    let records = unsafe ringBase + UserLogLayout.recordsOffset
    let oldestWord = unsafe sharedWord(ringBase, UserLogLayout.oldestOffset)
    while true {
      let head = unsafe sharedWord(ringBase, UserLogLayout.headOffset).pointee.load(
        ordering: .sequentiallyConsistent)
      let oldest = unsafe oldestWord.pointee.load(ordering: .sequentiallyConsistent)
      guard oldest <= head, head &- oldest <= UInt64(capacity) else { return nil }
      if position < oldest || position > head || position & 7 != 0 { position = oldest }
      if position == head { return nil }
      let at = Int(position & UInt64(capacity - 1))
      let length = unsafe Int(UInt32(littleEndian: records.load(fromByteOffset: at, as: UInt32.self)))
      if length & 7 == 0, length >= UserLogLayout.recordHeaderBytes,
        length <= UserLogLayout.maximumRecordBytes, UInt64(length) <= head &- position
      {
        let leading = min(length, capacity - at)
        unsafe out.copyMemory(from: records + at, byteCount: leading)
        if leading < length {
          unsafe (out + leading).copyMemory(from: records, byteCount: length - leading)
        }
      }
      // The kernel moves `oldest` before it overwrites: a copy made while
      // `oldest` stayed at or before the record is whole.
      let after = unsafe oldestWord.pointee.load(ordering: .sequentiallyConsistent)
      if after > position {
        position = after
        continue
      }
      let subsystem = unsafe Int(out.loadUnaligned(fromByteOffset: 5, as: UInt8.self))
      let category = unsafe Int(out.loadUnaligned(fromByteOffset: 6, as: UInt8.self))
      let message = unsafe Int(UInt32(littleEndian: out.loadUnaligned(fromByteOffset: 40, as: UInt32.self)))
      let level = unsafe out.loadUnaligned(fromByteOffset: 4, as: UInt8.self)
      guard length & 7 == 0, length >= UserLogLayout.recordHeaderBytes,
        length <= UserLogLayout.maximumRecordBytes, UInt64(length) <= head &- position,
        level <= 6, subsystem <= UserLogLayout.maximumSubsystem,
        category <= UserLogLayout.maximumCategory, message <= UserLogLayout.maximumMessage,
        UserLogLayout.recordBytes(subsystem: subsystem, category: category, message: message)
          == length
      else {
        // Not a record: the ring is not one the kernel wrote. Skip what is
        // published rather than read it as records.
        position = head
        return nil
      }
      position &+= UInt64(length)
      let start = UserLogLayout.recordHeaderBytes
      return unsafe UserLogRecord(
        level: level,
        sequence: UInt64(littleEndian: out.loadUnaligned(fromByteOffset: 8, as: UInt64.self)),
        monotonicNanos: UInt64(littleEndian: out.loadUnaligned(fromByteOffset: 16, as: UInt64.self)),
        process: UInt64(littleEndian: out.loadUnaligned(fromByteOffset: 24, as: UInt64.self)),
        thread: UInt64(littleEndian: out.loadUnaligned(fromByteOffset: 32, as: UInt64.self)),
        subsystem: start..<start + subsystem,
        category: start + subsystem..<start + subsystem + category,
        message: start + subsystem + category..<start + subsystem + category + message)
    }
  }

  /// The composed service end of `ring`: a validated drain cursor whose
  /// copies are stable before the logger acts on them. Nil when `ring` is
  /// outside the checked region.
  public func serviceRing(_ ring: Int) -> UserLogServiceRing? {
    guard ring >= 0, ring < rings else { return nil }
    return unsafe UserLogServiceRing(base: ringBase(ring), capacity: capacity)
  }
}

/// One log record copied out of shared memory before validation. `record`'s
/// ranges index the fixed copied bytes reached through `byte(_:)`; neither
/// refers back to the shared ring, so the logger service cannot observe a
/// record change after accepting it.
public struct UserLogServiceRecord: Sendable {
  public let record: UserLogRecord
  public let length: Int
  private let bytes: InlineArray<4224, UInt8>

  init(record: UserLogRecord, length: Int, bytes: InlineArray<4224, UInt8>) {
    self.record = record
    self.length = length
    self.bytes = bytes
  }

  /// Byte `index` of the copied record, zero outside the validated record.
  public func byte(_ index: Int) -> UInt8 {
    index >= 0 && index < length ? bytes[index] : 0
  }
}

public enum UserLogServiceDrainResult: Equatable {
  case empty, progress, backpressure, invalid
}

/// The logger service's composed end of one CPU's user-log ring. Validation
/// and output backpressure complete before the cursor moves: malformed shared
/// evidence is reported in place and a record the sink refuses is offered
/// again, never skipped silently. The ring itself remains lossy by design
/// (EX-017); this cursor makes the service side exact while the bytes remain.
@safe
public struct UserLogServiceRing: ~Copyable {
  // Invariant: `base` is the checked ring base in the mapped region whose
  // geometry `UserLogReader.init` validated; the service owns the mapping
  // for as long as this value exists.
  private let base: UnsafeMutableRawPointer
  public let capacity: Int
  public private(set) var position: UInt64

  init(base: UnsafeMutableRawPointer, capacity: Int) {
    unsafe self.base = base
    self.capacity = capacity
    position = 0
  }

  /// Bytes the kernel has published on this ring.
  public func head() -> UInt64 {
    // Invariant: `base` is a checked ring base, so the head word lies in
    // its header page.
    unsafe sharedWord(base, UserLogLayout.headOffset).pointee.load(ordering: .sequentiallyConsistent)
  }

  /// The oldest position still whole, as published by the kernel.
  public func oldest() -> UInt64 {
    // Invariant: `base` is a checked ring base, so the oldest word lies in
    // its header page.
    unsafe sharedWord(base, UserLogLayout.oldestOffset).pointee.load(ordering: .sequentiallyConsistent)
  }

  // Invariant: Positions are reduced by the capacity, a power of two, so
  // the byte read is inside the ring's record bytes.
  private func byte(at position: UInt64) -> UInt8 {
    let at = UserLogLayout.recordsOffset + Int(position & UInt64(capacity - 1))
    return unsafe base.load(fromByteOffset: at, as: UInt8.self)
  }

  /// Drain whole records until the ring is empty or a terminal service
  /// condition stops the pass. Progress is the only looped outcome: malformed
  /// shared evidence and sink backpressure remain exactly where `step` leaves
  /// them, so a service never skips either merely because it is catching up.
  public mutating func drain(
    sink: (borrowing UserLogServiceRecord) -> Bool
  ) -> UserLogServiceDrainResult {
    while true {
      let result = step(sink: sink)
      guard result == .progress else { return result }
    }
  }

  /// The sleeping-service publication race sequence: drain first, publish the
  /// waiting announcement through the region owner, then drain once more. A
  /// record published between the first drain and the announcement clears the
  /// announcement and wakes the service; one published after it is reached by
  /// the second drain. `announce` is supplied by the region owner because this
  /// per-ring cursor deliberately does not know the directory page.
  public mutating func prepareForSleep(
    announce: () -> Void,
    sink: (borrowing UserLogServiceRecord) -> Bool
  ) -> UserLogServiceDrainResult {
    let first = drain(sink: sink)
    guard first == .empty else { return first }
    announce()
    return drain(sink: sink)
  }

  /// Copy, validate and deliver at most one record. `sink` returning false
  /// is service backpressure, not consumption: the cursor does not move.
  // Invariant: The fixed copy can hold every record admitted by the layout;
  // every write to it is below the validated length.
  public mutating func step(
    sink: (borrowing UserLogServiceRecord) -> Bool
  ) -> UserLogServiceDrainResult {
    while true {
      let head = head()
      let oldestPosition = oldest()
      guard oldestPosition <= head, head &- oldestPosition <= UInt64(capacity) else {
        return .invalid
      }
      if position < oldestPosition || position > head || position & 7 != 0 {
        position = oldestPosition
      }
      guard position != head else { return .empty }

      var length: UInt32 = 0
      var index = 0
      while index < 4 {
        length |= UInt32(byte(at: position &+ UInt64(index))) << UInt32(index * 8)
        index += 1
      }
      guard length & 7 == 0, length >= UInt32(UserLogLayout.recordHeaderBytes),
        length <= UInt32(UserLogLayout.maximumRecordBytes),
        UInt64(length) <= head &- position
      else { return .invalid }

      var copied: InlineArray<4224, UInt8> = .init(repeating: 0)
      index = 0
      while index < Int(length) {
        copied[index] = byte(at: position &+ UInt64(index))
        index += 1
      }
      // The kernel moves `oldest` before overwriting. If it moved past this
      // record while it was copied, discard the possibly torn copy and start
      // at the first record still whole.
      let after = oldest()
      if after > position {
        position = after
        continue
      }

      let subsystem = Int(copied[5])
      let category = Int(copied[6])
      let message = Int(copied[40]) | Int(copied[41]) << 8 | Int(copied[42]) << 16
        | Int(copied[43]) << 24
      let level = copied[4]
      guard level <= 6, subsystem <= UserLogLayout.maximumSubsystem,
        category <= UserLogLayout.maximumCategory, message <= UserLogLayout.maximumMessage,
        UserLogLayout.recordBytes(subsystem: subsystem, category: category, message: message)
          == Int(length)
      else { return .invalid }

      func word(_ offset: Int) -> UInt64 {
        var value: UInt64 = 0
        var byteIndex = 0
        while byteIndex < 8 {
          value |= UInt64(copied[offset + byteIndex]) << UInt64(byteIndex * 8)
          byteIndex += 1
        }
        return value
      }
      let start = UserLogLayout.recordHeaderBytes
      let parsed = UserLogRecord(
        level: level, sequence: word(8), monotonicNanos: word(16), process: word(24),
        thread: word(32), subsystem: start..<start + subsystem,
        category: start + subsystem..<start + subsystem + category,
        message: start + subsystem + category..<start + subsystem + category + message)
      let stable = UserLogServiceRecord(record: parsed, length: Int(length), bytes: copied)
      guard sink(stable) else { return .backpressure }
      position &+= UInt64(length)
      return .progress
    }
  }
}
