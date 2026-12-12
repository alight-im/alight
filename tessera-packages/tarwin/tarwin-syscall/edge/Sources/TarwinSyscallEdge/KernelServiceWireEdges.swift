import TarwinSyscallExact

/// Exact wire edges of handle batching, event masks, execution policy and
/// the kernel-service diagnostic, time, system-information and power calls.
/// These validators cover only operands carried by the call itself. Object
/// existence, type, rights, entitlements, quota, clock availability and
/// device power state remain production-kernel evidence.

public enum CopiedWireIssue: Equatable, Sendable {
  case tooLong
  case invalidSpan(UserSpanRefusal)
  case copyFailed
  case malformedUTF8
}

public enum CopiedWireAssessment: Equatable, Sendable {
  case valid
  case refused(CopiedWireIssue)
}

/// Validate one bounded copied byte field. `copied` is the immutable kernel
/// snapshot of exactly the bytes in the named span; nil models a failed
/// fault-recoverable copy. The byte contents themselves are opaque.
public func assessCopiedBytesWire(
  address: UInt64, byteCount: UInt64, maximum: UInt64,
  copied: UnsafeRawBufferPointer?, userRange: Range<UInt64>
) -> CopiedWireAssessment {
  guard byteCount <= maximum else { return .refused(.tooLong) }
  switch assessUserByteSpan(address: address, byteCount: byteCount, userRange: userRange) {
  case .valid:
    break
  case .zeroLengthNoAccess:
    guard byteCount == 0 else { return .refused(.invalidSpan(.emptyUserRange)) }
  case .refused(let refusal):
    return .refused(.invalidSpan(refusal))
  }
  guard let copied = unsafe copied, copied.count == Int(byteCount) else {
    return .refused(.copyFailed)
  }
  return .valid
}

/// Validate one bounded copied textual field after the same span and copy
/// edges as `assessCopiedBytesWire`. UTF-8 is judged only in the immutable
/// kernel snapshot, never in racing user memory.
public func assessCopiedTextWire(
  address: UInt64, byteCount: UInt64, maximum: UInt64,
  copied: UnsafeRawBufferPointer?, userRange: Range<UInt64>
) -> CopiedWireAssessment {
  switch unsafe assessCopiedBytesWire(
    address: address, byteCount: byteCount, maximum: maximum,
    copied: copied, userRange: userRange)
  {
  case .refused(let issue): return .refused(issue)
  case .valid:
    guard let copied = unsafe copied, unsafe utf8WireValid(copied) else {
      return .refused(.malformedUTF8)
    }
    return .valid
  }
}

public enum HandleCloseManyWireIssue: Equatable, Sendable {
  case tooMany(UInt64)
  case invalidSpan(UserSpanRefusal)
}

public enum HandleCloseManyWireAssessment: Equatable, Sendable {
  case valid(byteCount: UInt64)
  case zeroLengthNoAccess
  case refused(HandleCloseManyWireIssue)
}

/// Handle.closeMany names an eight-byte-aligned array of whole handle words.
/// Zero entries perform no user access and succeed; the nonzero count is a
/// UInt32-count bounded loop in the provider even though the array itself may
/// consequently occupy more than 32 bits of byte count.
public func assessHandleCloseManyWire(
  address: UInt64, count: UInt64, userRange: Range<UInt64>
) -> HandleCloseManyWireAssessment {
  guard count != 0 else { return .zeroLengthNoAccess }
  guard count <= UInt64(UInt32.max) else { return .refused(.tooMany(count)) }
  let bytes = count * 8
  switch assessSyscallTailBlock(address: address, byteCount: bytes, userRange: userRange) {
  case .valid: return .valid(byteCount: bytes)
  case .zeroLengthNoAccess: return .zeroLengthNoAccess
  case .refused(let refusal): return .refused(.invalidSpan(refusal))
  }
}

public enum EventWireIssue: Equatable, Sendable {
  case maskNotUInt32
  case reservedBits(UInt64)
}

public enum EventWireAssessment: Equatable, Sendable {
  case valid(mask: UInt32)
  case refused(EventWireIssue)
}

/// Event creation admits exactly the manually writable Event signal mask:
/// SIGNALED plus the eight user bits. The independent mask value is spelled
/// out here rather than imported from object production code.
public func assessEventCreateWire(initialWord: UInt64) -> EventWireAssessment {
  guard let initial = UInt32(exactly: initialWord) else { return .refused(.maskNotUInt32) }
  let reserved = UInt64(initial) & ~UInt64(0xff00_0008)
  guard reserved == 0 else { return .refused(.reservedBits(reserved)) }
  return .valid(mask: initial)
}

/// Object.signal has width-exact UInt32 set and clear words. Event/EventPair
/// type evidence and the manually signalable vocabulary are enforced by the
/// object endpoint beneath this wire edge.
public func assessObjectSignalWire(setWord: UInt64, clearWord: UInt64) -> EventWireAssessment {
  guard let set = UInt32(exactly: setWord), UInt32(exactly: clearWord) != nil else {
    return .refused(.maskNotUInt32)
  }
  return .valid(mask: set)
}

/// Once type evidence has established an Event/EventPair object, both halves
/// of one signal update must fit the exact manually writable vocabulary.
/// Overlap between set and clear is not malformed: endpoint update ordering
/// defines that case.
public func assessEventSignalUpdateWire(setWord: UInt64, clearWord: UInt64) -> EventWireAssessment {
  guard let set = UInt32(exactly: setWord), let clear = UInt32(exactly: clearWord) else {
    return .refused(.maskNotUInt32)
  }
  let reserved = UInt64(set | clear) & ~UInt64(0xff00_0008)
  guard reserved == 0 else { return .refused(.reservedBits(reserved)) }
  return .valid(mask: set)
}

public enum ThreadPolicyWireIssue: Equatable, Sendable {
  case qosNotUInt32
  case unknownQos(UInt32)
  case zeroPeriod
  case computationExceedsConstraint
  case constraintExceedsPeriod
}

public enum ThreadPolicyWireAssessment: Equatable, Sendable {
  case validQos(UInt32)
  case validRealtime(period: UInt64, computation: UInt64, constraint: UInt64)
  case refused(ThreadPolicyWireIssue)
}

/// Thread.setQos carries a width-exact class in the closed range 0...5.
public func assessThreadSetQosWire(_ qosWord: UInt64) -> ThreadPolicyWireAssessment {
  guard let qos = UInt32(exactly: qosWord) else { return .refused(.qosNotUInt32) }
  guard qos <= 5 else { return .refused(.unknownQos(qos)) }
  return .validQos(qos)
}

/// Thread.setRealtime carries nanosecond times ordered exactly as
/// computation <= constraint <= period with a nonzero period. A zero
/// computation is valid wire input; the scheduler meaning and admission of
/// that shape remain separate evidence.
public func assessThreadRealtimeWire(
  period: UInt64, computation: UInt64, constraint: UInt64
) -> ThreadPolicyWireAssessment {
  guard period != 0 else { return .refused(.zeroPeriod) }
  guard computation <= constraint else { return .refused(.computationExceedsConstraint) }
  guard constraint <= period else { return .refused(.constraintExceedsPeriod) }
  return .validRealtime(period: period, computation: computation, constraint: constraint)
}

// Invariant: `bytes` has at least eight bytes at `offset`; the fixed-record
// size proof is part of every caller below. This is the ABI's little-endian
// wire encoding, never Swift layout.
private func serviceWireUInt64(_ bytes: UnsafeRawBufferPointer, at offset: Int) -> UInt64 {
  var value: UInt64 = 0
  for index in 0..<8 {
    unsafe value |= UInt64(bytes[offset + index]) << UInt64(index * 8)
  }
  return value
}

// Invariant: as `serviceWireUInt64`, for a four-byte field.
private func serviceWireUInt32(_ bytes: UnsafeRawBufferPointer, at offset: Int) -> UInt32 {
  var value: UInt32 = 0
  for index in 0..<4 {
    unsafe value |= UInt32(bytes[offset + index]) << UInt32(index * 8)
  }
  return value
}

public struct ThreadSpawnOptionsWireFacts: Equatable, Sendable {
  public var stackSize: UInt64
  public var guardSize: UInt64
  public var qos: UInt32
  public var flags: UInt32
  public var nameAddress: UInt64
  public var nameByteCount: UInt64

  public init(
    stackSize: UInt64, guardSize: UInt64, qos: UInt32, flags: UInt32,
    nameAddress: UInt64, nameByteCount: UInt64
  ) {
    self.stackSize = stackSize
    self.guardSize = guardSize
    self.qos = qos
    self.flags = flags
    self.nameAddress = nameAddress
    self.nameByteCount = nameByteCount
  }
}

public enum ThreadSpawnWireIssue: Equatable, Sendable {
  case zeroEntry
  case invalidOptionsSpan(UserSpanRefusal)
  case optionsCopyFailed
  case unknownQos(UInt32)
  case unknownFlags(UInt32)
  case nameTooLong
  case nonzeroLengthNullName
  case invalidNameSpan(UserSpanRefusal)
  case nameCopyFailed
  case malformedUTF8
}

public enum ThreadSpawnWireAssessment: Equatable, Sendable {
  case valid(ThreadSpawnOptionsWireFacts)
  case refused(ThreadSpawnWireIssue)
}

/// Thread.spawn carries a nonzero entry, a fixed 40-byte options record and
/// a bounded UTF-8 diagnostic name. `optionsCopied` is the immutable fixed
/// record snapshot and `nameCopied` the immutable snapshot of the decoded
/// name span; nil models the corresponding fault-recoverable copy failure.
/// The ordering is the provider's: entry, fixed record span/copy, scalar
/// class and flags, name length, name null/span, then copied-name encoding.
public func assessThreadSpawnWire(
  entry: UInt64, optionsAddress: UInt64,
  optionsCopied: UnsafeRawBufferPointer?, nameCopied: UnsafeRawBufferPointer?,
  userRange: Range<UInt64>
) -> ThreadSpawnWireAssessment {
  guard entry != 0 else { return .refused(.zeroEntry) }
  switch assessUserByteSpan(address: optionsAddress, byteCount: 40, userRange: userRange) {
  case .valid: break
  case .zeroLengthNoAccess: return .refused(.invalidOptionsSpan(.emptyUserRange))
  case .refused(let refusal): return .refused(.invalidOptionsSpan(refusal))
  }
  guard let optionsCopied = unsafe optionsCopied, optionsCopied.count == 40 else {
    return .refused(.optionsCopyFailed)
  }
  let facts = ThreadSpawnOptionsWireFacts(
    stackSize: unsafe serviceWireUInt64(optionsCopied, at: 0),
    guardSize: unsafe serviceWireUInt64(optionsCopied, at: 8),
    qos: unsafe serviceWireUInt32(optionsCopied, at: 16),
    flags: unsafe serviceWireUInt32(optionsCopied, at: 20),
    nameAddress: unsafe serviceWireUInt64(optionsCopied, at: 24),
    nameByteCount: unsafe serviceWireUInt64(optionsCopied, at: 32))
  guard facts.qos <= 5 else { return .refused(.unknownQos(facts.qos)) }
  let unknownFlags = facts.flags & ~UInt32(1)
  guard unknownFlags == 0 else { return .refused(.unknownFlags(unknownFlags)) }
  guard facts.nameByteCount <= 64 else { return .refused(.nameTooLong) }
  guard facts.nameByteCount == 0 || facts.nameAddress != 0 else {
    return .refused(.nonzeroLengthNullName)
  }
  switch assessUserByteSpan(
    address: facts.nameAddress, byteCount: facts.nameByteCount, userRange: userRange)
  {
  case .valid, .zeroLengthNoAccess: break
  case .refused(let refusal): return .refused(.invalidNameSpan(refusal))
  }
  guard let name = unsafe nameCopied, name.count == Int(facts.nameByteCount) else {
    return .refused(.nameCopyFailed)
  }
  guard unsafe utf8WireValid(name) else { return .refused(.malformedUTF8) }
  return .valid(facts)
}

public enum SystemInfoWireIssue: Equatable, Sendable {
  case topicNotUInt32
  case unknownTopic(UInt32)
  case versionNotUInt32
  case unknownVersion(UInt32)
  case invalidOutputSpan(UserSpanRefusal)
}

public enum SystemInfoWireAssessment: Equatable, Sendable {
  case valid(topic: UInt32, requiredBytes: UInt64, validatedBytes: UInt64)
  case refused(SystemInfoWireIssue)
}

/// System.info has topics 0...5, each only at version 1. The production
/// provider validates only `min(available, required)` bytes before deciding
/// whether the request is BufferTooSmall: spare capacity beyond the versioned
/// record is not part of the write.
public func assessSystemInfoWire(
  topicWord: UInt64, versionWord: UInt64, address: UInt64, available: UInt64,
  userRange: Range<UInt64>
) -> SystemInfoWireAssessment {
  guard let topic = UInt32(exactly: topicWord) else { return .refused(.topicNotUInt32) }
  let required: UInt64
  switch topic {
  case 0: required = 32
  case 1: required = 64
  case 2: required = 32
  case 3: required = 32
  case 4: required = 96
  case 5: required = 32
  default: return .refused(.unknownTopic(topic))
  }
  guard let version = UInt32(exactly: versionWord) else { return .refused(.versionNotUInt32) }
  guard version == 1 else { return .refused(.unknownVersion(version)) }
  let validated = min(available, required)
  switch assessUserByteSpan(address: address, byteCount: validated, userRange: userRange) {
  case .valid, .zeroLengthNoAccess:
    return .valid(topic: topic, requiredBytes: required, validatedBytes: validated)
  case .refused(let refusal):
    return .refused(.invalidOutputSpan(refusal))
  }
}

public enum ClockWireIssue: Equatable, Sendable {
  case selectorNotUInt32
  case unknownSelector(UInt32)
  case invalidOutputSpan(UserSpanRefusal)
  case unknownSource(UInt64)
  case unknownLeapKind(UInt64)
}

public enum ClockWireAssessment: Equatable, Sendable {
  case validSelector(UInt32)
  case validOutput
  case validControl
  case refused(ClockWireIssue)
}

/// Time.read and Time.resolution use LibTessera's five clock selectors 0...4.
public func assessTimeClockSelectorWire(_ selectorWord: UInt64) -> ClockWireAssessment {
  guard let selector = UInt32(exactly: selectorWord) else { return .refused(.selectorNotUInt32) }
  guard selector <= 4 else { return .refused(.unknownSelector(selector)) }
  return .validSelector(selector)
}

/// Time.realtimeDetails writes exactly its 32-byte versioned record; there is
/// no shorter successful output edge.
public func assessTimeRealtimeDetailsWire(
  address: UInt64, userRange: Range<UInt64>
) -> ClockWireAssessment {
  switch assessUserByteSpan(address: address, byteCount: 32, userRange: userRange) {
  case .valid: return .validOutput
  case .zeroLengthNoAccess: return .refused(.invalidOutputSpan(.emptyUserRange))
  case .refused(let refusal): return .refused(.invalidOutputSpan(refusal))
  }
}

/// Clock.step and Clock.slew encode the source as exactly 0 (manual) or 1
/// (trusted).
public func assessClockSourceWire(_ source: UInt64) -> ClockWireAssessment {
  guard source <= 1 else { return .refused(.unknownSource(source)) }
  return .validControl
}

/// Clock.leap encodes an inserted second as 0 and a deleted second as 1.
public func assessClockLeapKindWire(_ kind: UInt64) -> ClockWireAssessment {
  guard kind <= 1 else { return .refused(.unknownLeapKind(kind)) }
  return .validControl
}

public enum LogWireField: Equatable, Sendable {
  case subsystem
  case category
  case message
}

public enum LogWireIssue: Equatable, Sendable {
  case levelNotUInt32
  case unknownLevel(UInt32)
  case field(LogWireField, CopiedWireIssue)
}

public enum LogWireAssessment: Equatable, Sendable {
  case valid(level: UInt32)
  case refused(LogWireIssue)
}

/// Log.write carries level 0...6, two fixed 64-byte text fields and a
/// 4096-byte message. The provider judges the two fixed field lengths before
/// copying; this validator preserves the first refusal in that same field
/// order for the snapshots it is given.
public func assessLogWriteWire(
  levelWord: UInt64,
  subsystemAddress: UInt64, subsystemCount: UInt64, subsystemCopied: UnsafeRawBufferPointer?,
  categoryAddress: UInt64, categoryCount: UInt64, categoryCopied: UnsafeRawBufferPointer?,
  messageAddress: UInt64, messageCount: UInt64, messageCopied: UnsafeRawBufferPointer?,
  userRange: Range<UInt64>
) -> LogWireAssessment {
  guard let level = UInt32(exactly: levelWord) else { return .refused(.levelNotUInt32) }
  guard level <= 6 else { return .refused(.unknownLevel(level)) }
  if subsystemCount > 64 { return .refused(.field(.subsystem, .tooLong)) }
  if categoryCount > 64 { return .refused(.field(.category, .tooLong)) }
  // The copies happen in subsystem, category and message order before any
  // copied text is decoded. Preserve that ordering: an early span/copy
  // refusal hides every later field, including malformed UTF-8.
  switch unsafe assessCopiedBytesWire(
    address: subsystemAddress, byteCount: subsystemCount, maximum: 64,
    copied: subsystemCopied, userRange: userRange)
  {
  case .valid: break
  case .refused(let issue): return .refused(.field(.subsystem, issue))
  }
  switch unsafe assessCopiedBytesWire(
    address: categoryAddress, byteCount: categoryCount, maximum: 64,
    copied: categoryCopied, userRange: userRange)
  {
  case .valid: break
  case .refused(let issue): return .refused(.field(.category, issue))
  }
  switch unsafe assessCopiedBytesWire(
    address: messageAddress, byteCount: messageCount, maximum: 4096,
    copied: messageCopied, userRange: userRange)
  {
  case .valid: break
  case .refused(let issue): return .refused(.field(.message, issue))
  }
  guard let subsystem = unsafe subsystemCopied, unsafe utf8WireValid(subsystem) else {
    return .refused(.field(.subsystem, .malformedUTF8))
  }
  guard let category = unsafe categoryCopied, unsafe utf8WireValid(category) else {
    return .refused(.field(.category, .malformedUTF8))
  }
  guard let message = unsafe messageCopied, unsafe utf8WireValid(message) else {
    return .refused(.field(.message, .malformedUTF8))
  }
  return .valid(level: level)
}

public enum PowerWireIssue: Equatable, Sendable {
  case invalidOutputSpan(UserSpanRefusal)
  case kindNotUInt32
  case unknownKind(UInt32)
  case reasonTooLong
  case invalidReasonSpan(UserSpanRefusal)
}

public enum PowerWireAssessment: Equatable, Sendable {
  case valid
  case validKind(UInt32)
  case refused(PowerWireIssue)
}

/// Power.read writes one fixed 64-byte snapshot. Availability of individual
/// fields is encoded in the snapshot, not in the wire shape.
public func assessPowerReadWire(
  address: UInt64, userRange: Range<UInt64>
) -> PowerWireAssessment {
  switch assessUserByteSpan(address: address, byteCount: 64, userRange: userRange) {
  case .valid: return .valid
  case .zeroLengthNoAccess: return .refused(.invalidOutputSpan(.emptyUserRange))
  case .refused(let refusal): return .refused(.invalidOutputSpan(refusal))
  }
}

/// WakeLock.acquire carries kind 0...3 and a reason span whose length is at
/// most 64 bytes. The reason is copied for the power service but is not an
/// object name; this edge deliberately judges no encoding for it.
public func assessWakeLockAcquireWire(
  kindWord: UInt64, reasonAddress: UInt64, reasonCount: UInt64,
  userRange: Range<UInt64>
) -> PowerWireAssessment {
  guard let kind = UInt32(exactly: kindWord) else { return .refused(.kindNotUInt32) }
  guard kind <= 3 else { return .refused(.unknownKind(kind)) }
  guard reasonCount <= 64 else { return .refused(.reasonTooLong) }
  switch assessUserByteSpan(
    address: reasonAddress, byteCount: reasonCount, userRange: userRange)
  {
  case .valid, .zeroLengthNoAccess:
    return .validKind(kind)
  case .refused(let refusal):
    return .refused(.invalidReasonSpan(refusal))
  }
}

public enum TraceWireField: Equatable, Sendable {
  case category
  case name
  case arguments
}

public enum TraceWireIssue: Equatable, Sendable {
  case field(TraceWireField, CopiedWireIssue)
  case flowPhaseNotUInt32
  case unknownFlowPhase(UInt32)
}

public enum TraceWireAssessment: Equatable, Sendable {
  case valid
  case validFlowPhase(UInt32)
  case refused(TraceWireIssue)
}

private func assessTraceText(
  _ field: TraceWireField,
  address: UInt64, byteCount: UInt64, maximum: UInt64,
  copied: UnsafeRawBufferPointer?, userRange: Range<UInt64>
) -> TraceWireAssessment {
  switch unsafe assessCopiedTextWire(
    address: address, byteCount: byteCount, maximum: maximum,
    copied: copied, userRange: userRange)
  {
  case .valid: return .valid
  case .refused(let issue): return .refused(.field(field, issue))
  }
}

/// The common category edge of every trace call: at most 64 copied bytes of
/// exact UTF-8. Whether that category is enabled is bitmap evidence outside
/// the malformed-wire decision.
public func assessTraceCategoryWire(
  address: UInt64, byteCount: UInt64, copied: UnsafeRawBufferPointer?,
  userRange: Range<UInt64>
) -> TraceWireAssessment {
  unsafe assessTraceText(
    .category, address: address, byteCount: byteCount, maximum: 64,
    copied: copied, userRange: userRange)
}

/// Trace.begin and Trace.instant add a 128-byte UTF-8 event name and a
/// 4096-byte opaque argument payload. The payload is copied and bounded but
/// is not text.
public func assessTraceEventWire(
  categoryAddress: UInt64, categoryCount: UInt64, categoryCopied: UnsafeRawBufferPointer?,
  nameAddress: UInt64, nameCount: UInt64, nameCopied: UnsafeRawBufferPointer?,
  argumentsAddress: UInt64, argumentsCount: UInt64, argumentsCopied: UnsafeRawBufferPointer?,
  userRange: Range<UInt64>
) -> TraceWireAssessment {
  switch unsafe assessTraceCategoryWire(
    address: categoryAddress, byteCount: categoryCount,
    copied: categoryCopied, userRange: userRange)
  {
  case .valid, .validFlowPhase(_): break
  case .refused(let issue): return .refused(issue)
  }
  // Name and arguments are both copied before the name snapshot is decoded.
  switch unsafe assessCopiedBytesWire(
    address: nameAddress, byteCount: nameCount, maximum: 128,
    copied: nameCopied, userRange: userRange)
  {
  case .valid: break
  case .refused(let issue): return .refused(.field(.name, issue))
  }
  switch unsafe assessCopiedBytesWire(
    address: argumentsAddress, byteCount: argumentsCount, maximum: 4096,
    copied: argumentsCopied, userRange: userRange)
  {
  case .valid: break
  case .refused(let issue): return .refused(.field(.arguments, issue))
  }
  guard let name = unsafe nameCopied, unsafe utf8WireValid(name) else {
    return .refused(.field(.name, .malformedUTF8))
  }
  return .valid
}

/// Trace.counter has the category and name text edges but no argument
/// payload; its scalar value is a bit-exact Int64 and needs no range check.
public func assessTraceCounterWire(
  categoryAddress: UInt64, categoryCount: UInt64, categoryCopied: UnsafeRawBufferPointer?,
  nameAddress: UInt64, nameCount: UInt64, nameCopied: UnsafeRawBufferPointer?,
  userRange: Range<UInt64>
) -> TraceWireAssessment {
  switch unsafe assessTraceCategoryWire(
    address: categoryAddress, byteCount: categoryCount,
    copied: categoryCopied, userRange: userRange)
  {
  case .valid, .validFlowPhase(_): break
  case .refused(let issue): return .refused(issue)
  }
  return unsafe assessTraceText(
    .name, address: nameAddress, byteCount: nameCount, maximum: 128,
    copied: nameCopied, userRange: userRange)
}

/// Trace.flow has the event text edges, no copied argument payload, and a
/// width-exact phase ordinal 0...2 (begin, update and end).
public func assessTraceFlowWire(
  categoryAddress: UInt64, categoryCount: UInt64, categoryCopied: UnsafeRawBufferPointer?,
  nameAddress: UInt64, nameCount: UInt64, nameCopied: UnsafeRawBufferPointer?,
  phaseWord: UInt64,
  userRange: Range<UInt64>
) -> TraceWireAssessment {
  switch unsafe assessTraceCategoryWire(
    address: categoryAddress, byteCount: categoryCount,
    copied: categoryCopied, userRange: userRange)
  {
  case .valid, .validFlowPhase(_): break
  case .refused(let issue): return .refused(issue)
  }
  // The flow phase is register metadata checked with the name copy before
  // the copied name is decoded.
  switch unsafe assessCopiedBytesWire(
    address: nameAddress, byteCount: nameCount, maximum: 128,
    copied: nameCopied, userRange: userRange)
  {
  case .valid: break
  case .refused(let issue): return .refused(.field(.name, issue))
  }
  guard let phase = UInt32(exactly: phaseWord) else { return .refused(.flowPhaseNotUInt32) }
  guard phase <= 2 else { return .refused(.unknownFlowPhase(phase)) }
  guard let name = unsafe nameCopied, unsafe utf8WireValid(name) else {
    return .refused(.field(.name, .malformedUTF8))
  }
  return .validFlowPhase(phase)
}
