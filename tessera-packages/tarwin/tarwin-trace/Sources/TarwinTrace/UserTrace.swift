// §28.2 user trace records. Every per-thread ring slot is one fixed 256-byte
// record. Category, name and encoded arguments are opaque bytes here;
// LibTessera owns their spelling and the shared-page category enable token.
public enum UserTraceLayout {
  public static let recordBytes: UInt64 = 256
  public static let payloadBase: UInt64 = 32
  public static let maxCategory: UInt64 = 64
  public static let maxName: UInt64 = 128
}

public enum UserTraceKind: UInt8, Sendable {
  case begin = 1
  case end = 2
  case instant = 3
  case counter = 4
  case flow = 5
}

public struct UserTraceRecordHeader: Sendable {
  public let monotonicNanos: UInt64
  public let kind: UserTraceKind
  public let phase: UInt8
  public let value: UInt64
  public let categoryOffset: UInt64
  public let categoryBytes: UInt64
  public let nameOffset: UInt64
  public let nameBytes: UInt64
  public let argsOffset: UInt64
  public let argsBytes: UInt64
}

public func userTraceShape(
  _ kind: UserTraceKind, _ value: UInt64, _ categoryBytes: UInt64, _ nameBytes: UInt64,
  _ argsBytes: UInt64, _ phase: UInt8
) -> Bool {
  if categoryBytes == 0 || categoryBytes > UserTraceLayout.maxCategory
    || nameBytes > UserTraceLayout.maxName
  {
    return false
  }
  // The shape is the exact LibTessera operation, not a generic event bag:
  // begin/instant/end carry no scalar value, counter carries a value but no
  // encoded argument list, and flow carries a flow identifier and phase but no
  // argument list. Bytes outside the operation are canonical zero rather than
  // a covert or accidentally exported payload.
  switch kind {
  case .begin, .instant:
    if value != 0 || phase != 0 || nameBytes == 0 { return false }
  case .end:
    if value != 0 || phase != 0 || nameBytes != 0 || argsBytes != 0 { return false }
  case .counter:
    if phase != 0 || nameBytes == 0 || argsBytes != 0 { return false }
  case .flow:
    if phase > 2 || nameBytes == 0 || argsBytes != 0 { return false }
  }
  return argsBytes
    <= UserTraceLayout.recordBytes - UserTraceLayout.payloadBase - categoryBytes - nameBytes
}

func userTraceByte(
  _ index: UInt64, _ monotonicNanos: UInt64, _ kind: UserTraceKind,
  _ value: UInt64, _ phase: UInt8,
  _ categoryBytes: UInt64, _ categoryByte: (UInt64) -> UInt8,
  _ nameBytes: UInt64, _ nameByte: (UInt64) -> UInt8,
  _ argsBytes: UInt64, _ argsByte: (UInt64) -> UInt8
) -> UInt8 {
  if index == 0 { return 1 }
  if index == 1 { return kind.rawValue }
  if index == 2 { return 0 }
  if index == 3 { return UInt8(categoryBytes) }
  if index == 4 { return UInt8(nameBytes) }
  if index == 5 { return phase }
  if index == 6 { return littleEndian(argsBytes, 0, 2) }
  if index == 7 { return littleEndian(argsBytes, 1, 2) }
  if index < 16 { return littleEndian(monotonicNanos, index - 8, 8) }
  if index < 24 { return littleEndian(value, index - 16, 8) }
  if index < UserTraceLayout.payloadBase { return 0 }
  let payload = index - UserTraceLayout.payloadBase
  if payload < categoryBytes { return categoryByte(payload) }
  if payload < categoryBytes + nameBytes { return nameByte(payload - categoryBytes) }
  if payload < categoryBytes + nameBytes + argsBytes {
    return argsByte(payload - categoryBytes - nameBytes)
  }
  return 0
}

public func encodeUserTraceRecord(
  _ monotonicNanos: UInt64, _ kind: UserTraceKind,
  _ value: UInt64, _ phase: UInt8,
  _ categoryBytes: UInt64, _ categoryByte: (UInt64) -> UInt8,
  _ nameBytes: UInt64, _ nameByte: (UInt64) -> UInt8,
  _ argsBytes: UInt64, _ argsByte: (UInt64) -> UInt8,
  _ put: (UInt64, UInt8) -> Void
) -> Bool {
  if !userTraceShape(kind, value, categoryBytes, nameBytes, argsBytes, phase) { return false }
  var index: UInt64 = 0
  while index < UserTraceLayout.recordBytes {
    put(
      index,
      userTraceByte(
        index, monotonicNanos, kind, value, phase, categoryBytes, categoryByte,
        nameBytes, nameByte, argsBytes, argsByte))
    index += 1
  }
  return true
}

public func parseUserTraceRecord(
  _ get: (UInt64) -> UInt8
) -> UserTraceRecordHeader? {
  if get(0) != 1 || get(1) == 0 || get(1) > 5 || get(2) != 0 { return nil }
  guard let kind = UserTraceKind(rawValue: get(1)) else { return nil }
  let categoryBytes = UInt64(get(3))
  let nameBytes = UInt64(get(4))
  let phase = get(5)
  let argsBytes = UInt64(get(6)) | (UInt64(get(7)) << 8)
  var monotonic: UInt64 = 0
  var value: UInt64 = 0
  var index: UInt64 = 0
  while index < 8 {
    monotonic |= UInt64(get(8 + index)) << (index * 8)
    value |= UInt64(get(16 + index)) << (index * 8)
    index += 1
  }
  if !userTraceShape(kind, value, categoryBytes, nameBytes, argsBytes, phase) { return nil }
  index = 24
  while index < UserTraceLayout.payloadBase {
    if get(index) != 0 { return nil }
    index += 1
  }
  let paddingStart = UserTraceLayout.payloadBase + categoryBytes + nameBytes + argsBytes
  index = paddingStart
  while index < UserTraceLayout.recordBytes {
    if get(index) != 0 { return nil }
    index += 1
  }
  let categoryOffset = UserTraceLayout.payloadBase
  let nameOffset = categoryOffset + categoryBytes
  let argsOffset = nameOffset + nameBytes
  return UserTraceRecordHeader(
    monotonicNanos: monotonic, kind: kind, phase: phase, value: value,
    categoryOffset: categoryOffset, categoryBytes: categoryBytes,
    nameOffset: nameOffset, nameBytes: nameBytes,
    argsOffset: argsOffset, argsBytes: argsBytes)
}

public enum UserTraceWriteResult {
  case disabled, wrongThread, invalid, full, stored
}

// A disabled category costs exactly this boolean test: no timestamp, content
// evaluation, ring validation, thread comparison or slot reservation. The
// producer is bound to exactly one thread; an enabled wrong-thread write is
// rejected before timestamp or content evaluation. Tail is shared and
// untrusted. Every fixed slot is written in full so reused padding cannot
// carry bytes from an older record.
public struct UserTraceProducer: ~Copyable {
  public let thread: UInt64
  private var cursor: RingCursor
  public var dropped: UInt64 { cursor.dropped }
  public var produced: UInt64 { cursor.produced }

  public init?(thread: UInt64, capacity: UInt64) {
    guard capacity >= 64, capacity <= 65_536,
      (capacity & (capacity - 1)) == 0
    else { return nil }
    self.thread = thread
    cursor = RingCursor(capacity: capacity)
  }

  public mutating func write(
    enabled: Bool, currentThread: UInt64, _ monotonic: () -> UInt64, _ kind: UserTraceKind,
    _ value: UInt64, _ phase: UInt8,
    _ categoryBytes: UInt64, _ categoryByte: (UInt64) -> UInt8,
    _ nameBytes: UInt64, _ nameByte: (UInt64) -> UInt8,
    _ argsBytes: UInt64, _ argsByte: (UInt64) -> UInt8,
    tail: () -> UInt64,
    writeByte: (UInt64, UInt64, UInt8) -> Void,
    publish: (UInt64) -> Void
  ) -> UserTraceWriteResult {
    if !enabled { return .disabled }
    if currentThread != thread { return .wrongThread }
    if !userTraceShape(kind, value, categoryBytes, nameBytes, argsBytes, phase) { return .invalid }
    guard let slot = cursor.reserve(tail()) else { return .full }
    let time = monotonic()
    var index: UInt64 = 0
    while index < UserTraceLayout.recordBytes {
      writeByte(
        slot, index,
        userTraceByte(
          index, time, kind, value, phase, categoryBytes, categoryByte,
          nameBytes, nameByte, argsBytes, argsByte))
      index += 1
    }
    cursor.commit(publish)
    return .stored
  }
}
