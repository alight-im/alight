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

public enum KernelLogLevel: UInt8, Sendable { case trace, debug, info, notice, warning, error, fault }

public enum KernelLogListAction: UInt8, Sendable {
  case disable = 0
  case enable = 1
  case sample = 2
}

/// One ordered exact log-list rule for the kernel subsystem. The subsystem is
/// implicit and validated by the ordered-list initializer: this filter never
/// compares variable strings on a logging fast path.
public struct KernelLogListEntry: Equatable, Sendable {
  public let category: KernelCategory
  public let level: KernelLogLevel
  public let action: KernelLogListAction

  public init(category: KernelCategory, level: KernelLogLevel, action: KernelLogListAction) {
    self.category = category
    self.level = level
    self.action = action
  }
}

public enum KernelLogSampling {
  /// Deterministic one-in-sixty-four sampling. The first occurrence of a
  /// sampled triple is recorded, followed by sixty-three filtered occurrences.
  public static let interval: UInt64 = 64
}

public enum KernelLogListLimits {
  /// Control input larger than this is malformed rather than a logging
  /// availability attack. The kernel has only 119 distinct category/level
  /// triples, so this still admits extensive redundant ordering input.
  public static let maximumEntries: UInt64 = 4096
}

/// Kernel log policy compiled away from the hot path. Ordered exact rules are
/// folded into the 119 possible category/level outcomes when the list is
/// installed. A disabled steady-state check is one equality comparison after
/// the fixed matrix lookup; no formatting, allocation, IPC or lock comes first.
public struct KernelLogFilter {
  // Bit seven records that an ordered rule matched. The low bits are the
  // KernelLogListAction value; an unmatched triple is indistinguishable from
  // an explicitly disabled one on the hot path, as Ember requires.
  private var actions: InlineArray<119, UInt8>

  private static func index(_ category: KernelCategory, _ level: KernelLogLevel) -> Int {
    Int(category.rawValue) * 7 + Int(level.rawValue)
  }

  private mutating func setThreshold(
    categoryRaw: UInt8, minimum level: KernelLogLevel?
  ) {
    var raw: UInt8 = 0
    let base = Int(categoryRaw) * 7
    while raw < 7 {
      let enabled: Bool
      if let level {
        enabled = raw >= level.rawValue
      } else {
        enabled = false
      }
      actions[base + Int(raw)] =
        0x80 | (enabled ? KernelLogListAction.enable.rawValue : KernelLogListAction.disable.rawValue)
      raw += 1
    }
  }

  /// Compatibility constructor for the kernel's level-threshold boot policy.
  /// Ordered exact log-list input uses `init(subsystemByteCount:subsystemByte:entryCount:entry:)`.
  public init(defaultLevel: KernelLogLevel?) {
    actions = .init(repeating: 0)
    var category: UInt8 = 0
    while category < 17 {
      setThreshold(categoryRaw: category, minimum: defaultLevel)
      category += 1
    }
  }

  /// Compile an ordered log list for `tessera.kernel`. Rules are exact
  /// category/level triples; the first matching rule wins and no match is
  /// disabled. Compilation is bounded and happens before installation, while
  /// the steady-state lookup remains one fixed-matrix load and comparison.
  public init?(
    subsystemByteCount: UInt64, subsystemByte: (UInt64) -> UInt8,
    entryCount: UInt64, entry: (UInt64) -> KernelLogListEntry?
  ) {
    guard subsystemByteCount == KernelLogSubsystem.byteCount,
      entryCount <= KernelLogListLimits.maximumEntries
    else { return nil }
    var index: UInt64 = 0
    while index < subsystemByteCount {
      guard subsystemByte(index) == KernelLogSubsystem.byte(index) else { return nil }
      index += 1
    }
    actions = .init(repeating: 0)
    index = 0
    while index < entryCount {
      // Even after all 119 outcomes are known, the bounded control input is
      // consumed to its end. Otherwise unreadable trailing input would be
      // accepted merely because redundant earlier rules happened to cover the
      // matrix.
      guard let rule = entry(index) else { return nil }
      let at = Self.index(rule.category, rule.level)
      if actions[at] & 0x80 == 0 {
        actions[at] = 0x80 | rule.action.rawValue
      }
      index += 1
    }
  }

  public mutating func set(_ category: KernelCategory, minimum level: KernelLogLevel?) {
    setThreshold(categoryRaw: category.rawValue, minimum: level)
  }

  func decision(_ category: KernelCategory, _ level: KernelLogLevel) -> UInt8 {
    actions[Self.index(category, level)] & 0x7f
  }

  public func action(_ category: KernelCategory, _ level: KernelLogLevel) -> KernelLogListAction {
    let value = decision(category, level)
    if value == KernelLogListAction.enable.rawValue { return .enable }
    if value == KernelLogListAction.sample.rawValue { return .sample }
    return .disable
  }

  /// Whether the policy can admit this triple. A sampled triple is policy-
  /// admitted here; the producer's deterministic sample counter decides the
  /// individual occurrence without changing the disabled fast path.
  public func records(_ category: KernelCategory, _ level: KernelLogLevel) -> Bool {
    decision(category, level) != KernelLogListAction.disable.rawValue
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
  var monotonic: UInt64 = 0
  index = 0
  while index < 8 {
    monotonic |= UInt64(get(8 + index)) << (index * 8)
    index += 1
  }
  index = 16
  while index < 32 {
    if get(index) != 0 { return nil }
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

  public init?(capacity: UInt64, consumed: UInt64 = 0) {
    guard capacity >= 64, capacity <= 65_536, (capacity & (capacity - 1)) == 0
    else { return nil }
    self.capacity = capacity
    self.consumed = consumed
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
  private var sampleCounters: InlineArray<119, UInt64>
  public var dropped: UInt64 { cursor.dropped }
  /// Records published since the ring was created.
  public var produced: UInt64 { cursor.produced }
  public init?(capacity: UInt64) {
    guard capacity >= 64, capacity <= 65_536, (capacity & (capacity - 1)) == 0
    else { return nil }
    cursor = RingCursor(capacity: capacity)
    sampleCounters = .init(repeating: 0)
  }

  /// First test exactly one bit against disablement. Formatting, timestamping,
  /// message evaluation, ring reservation and sampling-state work are all behind
  /// this gate. Matrix lookup is fixed-size indexing, not a comparison.
  private mutating func admitted(
    _ category: KernelCategory, _ level: KernelLogLevel, filter: borrowing KernelLogFilter
  ) -> Bool {
    let decision = filter.decision(category, level)
    if decision == KernelLogListAction.disable.rawValue { return false }
    if decision != KernelLogListAction.sample.rawValue { return true }
    let index = Int(category.rawValue) * 7 + Int(level.rawValue)
    let slot = sampleCounters[index]
    sampleCounters[index] = slot + 1 == KernelLogSampling.interval ? 0 : slot + 1
    return slot == 0
  }

  public mutating func record(
    _ category: KernelCategory, _ level: KernelLogLevel, filter: borrowing KernelLogFilter,
    monotonic: () -> UInt64, length: UInt64, readByte: (UInt16) -> UInt8, tail: () -> UInt64,
    write: (UInt64, borrowing KernelLogEntry) -> Void, publish: (UInt64) -> Void
  ) -> LogResult {
    guard admitted(category, level, filter: filter) else { return .filtered }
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
    guard admitted(category, level, filter: filter) else { return .filtered }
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
