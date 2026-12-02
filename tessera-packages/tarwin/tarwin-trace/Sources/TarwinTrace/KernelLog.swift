// §28.1. The logger names this ring's subsystem "tessera.kernel".
// Filter before timestamp sampling, evaluating message content, or taking a slot.
public enum KernelLogSubsystem {
  public static let byteCount: UInt64 = 14

  /// Byte `index` of the canonical subsystem spelling, with no allocation or
  /// dependence on host string encoding. Out-of-range indexes produce zero so
  /// fixed-size panic and boot writers can serialize unconditionally.
  public static func byte(_ index: UInt64) -> UInt8 {
    switch index {
    case 0: return 116  // t
    case 1, 4, 9, 12: return 101  // e
    case 2, 3: return 115  // s
    case 5, 10: return 114  // r
    case 6: return 97  // a
    case 7: return 46  // .
    case 8: return 107  // k
    case 11: return 110  // n
    case 13: return 108  // l
    default: return 0
    }
  }

  public static func write(_ emit: (UInt8) -> Void) {
    var index: UInt64 = 0
    while index < byteCount {
      emit(byte(index))
      index += 1
    }
  }
}

public enum KernelLogLevel: UInt8 { case trace, debug, info, notice, warning, error, fault }

public struct KernelLogFilter {
  private var minimum: InlineArray<17, UInt8>
  public init(defaultLevel: KernelLogLevel?) {
    minimum = .init(repeating: defaultLevel?.rawValue ?? .max)
  }
  public mutating func set(_ category: KernelCategory, minimum level: KernelLogLevel?) {
    minimum[Int(category.rawValue)] = level?.rawValue ?? .max
  }
  public func records(_ category: KernelCategory, _ level: KernelLogLevel) -> Bool {
    level.rawValue >= minimum[Int(category.rawValue)]
  }
}

public struct KernelLogEntry {
  public let monotonicNanos: UInt64
  public let category: KernelCategory
  public let level: KernelLogLevel
  public let length: UInt16
  public let truncated: Bool
  public fileprivate(set) var bytes: InlineArray<256, UInt8> = .init(repeating: 0)

  public init(
    monotonicNanos: UInt64, category: KernelCategory, level: KernelLogLevel,
    length: UInt16, truncated: Bool
  ) {
    self.monotonicNanos = monotonicNanos
    self.category = category
    self.level = level
    self.length = length
    self.truncated = truncated
  }
}

// Canonical bytes of one logger-ring slot: version:u8, category:u8,
// level:u8, truncation flags:u8, length:u16, two zero bytes, Monotonic
// nanoseconds:u64, sixteen zero bytes, then exactly 256 payload bytes. Bytes
// after `length` in the payload are zero, so an unread message tail cannot
// leak reused kernel memory into the logger service.
public enum KernelLogWireLayout {
  public static let payloadBytes: UInt64 = 256
  public static let recordBytes: UInt64 = 288
}

func kernelLogWireByte(_ entry: KernelLogEntry, _ index: UInt64) -> UInt8 {
  if index == 0 { return 1 }
  if index == 1 { return entry.category.rawValue }
  if index == 2 { return entry.level.rawValue }
  if index == 3 { return entry.truncated ? 1 : 0 }
  if index == 4 { return littleEndian(UInt64(entry.length), 0, 2) }
  if index == 5 { return littleEndian(UInt64(entry.length), 1, 2) }
  if index < 8 { return 0 }
  if index < 16 { return littleEndian(entry.monotonicNanos, index - 8, 8) }
  if index < 32 { return 0 }
  return entry.bytes[Int(index - 32)]
}

public func encodeKernelLogRecord(
  _ entry: KernelLogEntry, _ put: (UInt64, UInt8) -> Void
) {
  var index: UInt64 = 0
  while index < KernelLogWireLayout.recordBytes {
    put(index, kernelLogWireByte(entry, index))
    index += 1
  }
}

public func parseKernelLogRecord(_ get: (UInt64) -> UInt8) -> KernelLogEntry? {
  if get(0) != 1 || get(3) > 1 { return nil }
  guard let category = KernelCategory(rawValue: get(1)),
    let level = KernelLogLevel(rawValue: get(2))
  else { return nil }
  let length = UInt16(get(4)) | (UInt16(get(5)) << 8)
  if length > UInt16(KernelLogWireLayout.payloadBytes) { return nil }
  var index: UInt64 = 6
  while index < 8 {
    if get(index) != 0 { return nil }
    index += 1
  }
  index = 16
  while index < 32 {
    if get(index) != 0 { return nil }
    index += 1
  }
  var monotonic: UInt64 = 0
  index = 0
  while index < 8 {
    monotonic |= UInt64(get(8 + index)) << (index * 8)
    index += 1
  }
  var entry = KernelLogEntry(
    monotonicNanos: monotonic, category: category, level: level,
    length: length, truncated: get(3) == 1)
  index = 0
  while index < KernelLogWireLayout.payloadBytes {
    let byte = get(32 + index)
    if index >= length && byte != 0 { return nil }
    entry.bytes[Int(index)] = byte
    index += 1
  }
  return entry
}

public enum LogResult { case filtered, full, stored }

public enum KernelLogDrainResult: Equatable {
  case empty, progress, backpressure, invalid
}

/// The logger-service cursor for the single kernel log ring. Validation and
/// output backpressure happen before the shared consumer tail moves: malformed
/// or undelivered evidence can never be skipped silently. `copyByte` reads a
/// stable slot after the service acquired the head; the kernel publishes each
/// fixed record only after writing all of its bytes.
public struct KernelLogDrain: ~Copyable {
  public let capacity: UInt64
  public private(set) var consumed: UInt64 = 0

  public init?(capacity: UInt64) {
    guard capacity >= 64, capacity <= 65_536, (capacity & (capacity - 1)) == 0
    else { return nil }
    self.capacity = capacity
  }

  public mutating func step(
    head: UInt64,
    copyByte: (UInt64, UInt64) -> UInt8?,
    sink: (borrowing KernelLogEntry) -> Bool,
    releaseTail: (UInt64) -> Void
  ) -> KernelLogDrainResult {
    guard head >= consumed, head - consumed <= capacity else { return .invalid }
    guard head != consumed else { return .empty }
    let slot = consumed & (capacity - 1)
    var missing = false
    let parsed = parseKernelLogRecord { index in
      guard let byte = copyByte(slot, index) else {
        missing = true
        return 0
      }
      return byte
    }
    guard !missing, let entry = parsed else { return .invalid }
    guard sink(entry) else { return .backpressure }
    consumed += 1
    releaseTail(consumed)
    return .progress
  }
}

public struct KernelLogProducer: ~Copyable {
  private var cursor: RingCursor
  public var dropped: UInt64 { cursor.dropped }
  public init(capacity: UInt64) { cursor = RingCursor(capacity: capacity) }

  public mutating func record(
    _ category: KernelCategory, _ level: KernelLogLevel, filter: borrowing KernelLogFilter,
    monotonic: () -> UInt64, length: UInt64, readByte: (UInt16) -> UInt8, tail: () -> UInt64,
    write: (UInt64, borrowing KernelLogEntry) -> Void, publish: (UInt64) -> Void
  ) -> LogResult {
    guard filter.records(category, level) else { return .filtered }
    guard let slot = cursor.reserve(tail()) else { return .full }
    let count = UInt16(min(256, length))
    var entry = KernelLogEntry(
      monotonicNanos: monotonic(), category: category, level: level,
      length: count, truncated: length > 256)
    for i in 0..<count { entry.bytes[Int(i)] = readByte(i) }
    write(slot, entry)
    cursor.commit(publish)
    return .stored
  }

  /// Write the canonical shared-ring bytes. As with the logical writer, the
  /// category filter runs before timestamp or message evaluation and the head
  /// is released only after the whole fixed slot has been copied.
  public mutating func recordBytes(
    _ category: KernelCategory, _ level: KernelLogLevel, filter: borrowing KernelLogFilter,
    monotonic: () -> UInt64, length: UInt64, readByte: (UInt16) -> UInt8, tail: () -> UInt64,
    writeByte: (UInt64, UInt64, UInt8) -> Void, publish: (UInt64) -> Void
  ) -> LogResult {
    guard filter.records(category, level) else { return .filtered }
    guard let slot = cursor.reserve(tail()) else { return .full }
    let count = UInt16(min(256, length))
    var entry = KernelLogEntry(
      monotonicNanos: monotonic(), category: category, level: level,
      length: count, truncated: length > 256)
    for i in 0..<count { entry.bytes[Int(i)] = readByte(i) }
    var index: UInt64 = 0
    while index < KernelLogWireLayout.recordBytes {
      writeByte(slot, index, kernelLogWireByte(entry, index))
      index += 1
    }
    cursor.commit(publish)
    return .stored
  }
}
