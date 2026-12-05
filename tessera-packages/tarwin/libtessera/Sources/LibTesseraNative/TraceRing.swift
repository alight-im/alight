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

/// A thread's trace ring, its writing end. One thread owns it and is its
/// only writer. No method enters the kernel.
public struct ThreadTraceRing<C: CounterSource>: ~Copyable {
  /// Records the ring holds: a power of two from 64 to 65,536.
  public let capacity: UInt64
  private let slots: UnsafeMutableRawBufferPointer
  private let head: UnsafeMutablePointer<Atomic<UInt64>>
  private let tail: UnsafePointer<Atomic<UInt64>>
  private let enables: TraceEnableMap
  private let clock: TimePage<C>
  /// Events written so far.
  public private(set) var produced: UInt64
  /// Events of enabled categories that were not written: the ring was full
  /// or the time page could not give the instant.
  public private(set) var dropped: UInt64 = 0

  public enum Outcome: Equatable, Sendable {
    /// Nobody records the category; nothing else was looked at.
    case disabled
    /// The record is in the ring and published.
    case stored
    /// The trace service has not made room; the event is counted as dropped.
    case full
    /// The time page could not give `Monotonic`; counted as dropped.
    case noTime
    /// The event is not one a record can hold: an empty or overlong name,
    /// or arguments longer than the record has room for.
    case invalid
  }

  /// `slots` is the ring's storage, `capacity` records of 256 bytes, mapped
  /// for writing; `head` the count this thread publishes and `tail` the
  /// count the trace service releases.
  public init?(
    capacity: UInt64, slots: UnsafeMutableRawBufferPointer,
    head: UnsafeMutablePointer<Atomic<UInt64>>, tail: UnsafePointer<Atomic<UInt64>>,
    enables: TraceEnableMap, clock: TimePage<C>
  ) {
    guard capacity >= 64, capacity <= 65_536, capacity & (capacity - 1) == 0,
      slots.baseAddress != nil, slots.count == Int(capacity) * UserTraceRecord.byteCount
    else { return nil }
    self.capacity = capacity
    self.slots = slots
    self.head = head
    self.tail = tail
    self.enables = enables
    self.clock = clock
    produced = head.pointee.load(ordering: .relaxed)
  }

  /// `Trace.enabled`: one load from the shared bitmap.
  @inline(__always)
  public func enabled(_ category: TraceCategory) -> Bool { enables.isEnabled(category) }

  /// `Trace.begin`: opens a slice on this thread.
  @inline(__always)
  public mutating func begin(
    _ category: TraceCategory, name: UnsafeRawBufferPointer,
    arguments: UnsafeRawBufferPointer = UnsafeRawBufferPointer(start: nil, count: 0)
  ) -> Outcome {
    guard enables.isEnabled(category) else { return .disabled }
    return write(.begin, category, name: name, arguments: arguments, value: 0, phase: 0)
  }

  /// `Trace.end`: closes the innermost open slice of the category.
  @inline(__always)
  public mutating func end(_ category: TraceCategory) -> Outcome {
    guard enables.isEnabled(category) else { return .disabled }
    let none = UnsafeRawBufferPointer(start: nil, count: 0)
    return write(.end, category, name: none, arguments: none, value: 0, phase: 0)
  }

  /// `Trace.instant`.
  @inline(__always)
  public mutating func instant(
    _ category: TraceCategory, name: UnsafeRawBufferPointer,
    arguments: UnsafeRawBufferPointer = UnsafeRawBufferPointer(start: nil, count: 0)
  ) -> Outcome {
    guard enables.isEnabled(category) else { return .disabled }
    return write(.instant, category, name: name, arguments: arguments, value: 0, phase: 0)
  }

  /// `Trace.counter`.
  @inline(__always)
  public mutating func counter(
    _ category: TraceCategory, name: UnsafeRawBufferPointer, value: Int64
  ) -> Outcome {
    guard enables.isEnabled(category) else { return .disabled }
    return write(
      .counter, category, name: name, arguments: UnsafeRawBufferPointer(start: nil, count: 0),
      value: UInt64(bitPattern: value), phase: 0)
  }

  /// `Trace.flow`: links slices across threads and processes by `flowId`.
  @inline(__always)
  public mutating func flow(
    _ category: TraceCategory, name: UnsafeRawBufferPointer, flowId: UInt64, phase: FlowPhase
  ) -> Outcome {
    guard enables.isEnabled(category) else { return .disabled }
    return write(
      .flow, category, name: name, arguments: UnsafeRawBufferPointer(start: nil, count: 0),
      value: flowId, phase: UInt8(phase.rawValue))
  }

  private mutating func write(
    _ kind: UserTraceRecord.Kind, _ category: TraceCategory, name: UnsafeRawBufferPointer,
    arguments: UnsafeRawBufferPointer, value: UInt64, phase: UInt8
  ) -> Outcome {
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
      if dropped != UInt64.max { dropped += 1 }
      return .full
    }
    var now: UInt64?
    for _ in 0..<64 {
      now = clock.read(.monotonic)
      if now != nil { break }
    }
    guard let now else {
      if dropped != UInt64.max { dropped += 1 }
      return .noTime
    }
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
