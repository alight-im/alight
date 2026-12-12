import TarwinSyscallExact

/// Exact wire edges of the wait-on-address, timer and random-seed calls.
/// These validators cover only facts carried by the trap words and the user
/// spans those words name. Handle existence and type, port rights and
/// capacity, waiter contents and width compatibility, timer ownership,
/// entropy generation state and the bytes copied to or from user memory are
/// implementation evidence.

public enum SyncWaitWireWidth: UInt32, Equatable, Sendable {
  case bits32 = 32
  case bits64 = 64

  public var byteCount: UInt64 { UInt64(rawValue / 8) }
  public var alignment: UInt64 { byteCount }
}

public enum SyncWaitWireIssue: Equatable, Sendable {
  case nullWordAddress
  case invalidWordSpan(UserSpanRefusal)
  case expectedNotUInt32(UInt64)
}

public enum SyncWaitWireAssessment: Equatable, Sendable {
  case valid(width: SyncWaitWireWidth, expected: UInt64, deadline: UInt64)
  case refused(SyncWaitWireIssue)
}

private func waitWordAlignmentRefusal(
  _ address: UInt64, alignment: UInt64
) -> UserSpanRefusal? {
  address & (alignment - 1) == 0 ? nil : .misaligned
}

private func waitWordSpanRefusal(
  address: UInt64, byteCount: UInt64, alignment: UInt64, userRange: Range<UInt64>
) -> UserSpanRefusal? {
  switch assessUserByteSpan(
    address: address, byteCount: byteCount, userRange: userRange, alignment: alignment)
  {
  case .valid:
    return nil
  case .zeroLengthNoAccess:
    // The word width is fixed and nonzero, so this outcome cannot represent
    // user input here. Treat it as the empty-user-range refusal the fixed
    // access would have produced.
    return .emptyUserRange
  case .refused(let refusal):
    return refusal
  }
}

/// Sync.wait32 and Sync.wait64 name one naturally aligned nonzero user wait
/// word. The deadline is every bit pattern of the monotonic-clock wire type:
/// zero is already expired and `UInt64.max` is the infinite deadline, with
/// all other values ordinary clock instants. A 32-bit wait's expected value
/// is width-exact before user memory is pinned; a 64-bit expected value uses
/// the whole word. Whether the current word equals that expectation and
/// whether a waiter can be queued remain synchronization evidence.
public func assessSyncWaitWire(
  width: SyncWaitWireWidth, address: UInt64, expected: UInt64, deadline: UInt64,
  userRange: Range<UInt64>
) -> SyncWaitWireAssessment {
  guard address != 0 else { return .refused(.nullWordAddress) }
  if let refusal = waitWordAlignmentRefusal(address, alignment: width.alignment) {
    return .refused(.invalidWordSpan(refusal))
  }
  if width == .bits32, expected > UInt64(UInt32.max) {
    return .refused(.expectedNotUInt32(expected))
  }
  if let refusal = waitWordSpanRefusal(
    address: address, byteCount: width.byteCount, alignment: width.alignment,
    userRange: userRange)
  {
    return .refused(.invalidWordSpan(refusal))
  }
  return .valid(width: width, expected: expected, deadline: deadline)
}

public enum SyncWakeWireIssue: Equatable, Sendable {
  case nullWordAddress
  case invalidWordSpan(UserSpanRefusal)
  case countNotUInt32(UInt64)
}

public enum SyncWakeWireAssessment: Equatable, Sendable {
  case valid(count: UInt32)
  case refused(SyncWakeWireIssue)
}

/// Sync.wake names a nonzero naturally aligned 32-bit wait word and a
/// width-exact wake count. Zero is a valid count: the selection is empty and
/// the result is zero, but the word still identifies the queue whose empty
/// selection is being made.
public func assessSyncWakeWire(
  address: UInt64, countWord: UInt64, userRange: Range<UInt64>
) -> SyncWakeWireAssessment {
  guard address != 0 else { return .refused(.nullWordAddress) }
  if let refusal = waitWordAlignmentRefusal(address, alignment: 4) {
    return .refused(.invalidWordSpan(refusal))
  }
  guard let count = UInt32(exactly: countWord) else {
    return .refused(.countNotUInt32(countWord))
  }
  if let refusal = waitWordSpanRefusal(
    address: address, byteCount: 4, alignment: 4, userRange: userRange)
  {
    return .refused(.invalidWordSpan(refusal))
  }
  return .valid(count: count)
}

public enum SyncRequeueWireIssue: Equatable, Sendable {
  case nullSourceAddress
  case nullTargetAddress
  case invalidSourceSpan(UserSpanRefusal)
  case invalidTargetSpan(UserSpanRefusal)
  case sameWaitWord(UInt64)
  case wakeCountNotUInt32(UInt64)
  case moveCountNotUInt32(UInt64)
}

public enum SyncRequeueWireAssessment: Equatable, Sendable {
  case valid(wakeCount: UInt32, moveCount: UInt32)
  case refused(SyncRequeueWireIssue)
}

/// Sync.requeue has two nonzero naturally aligned 32-bit wait-word operands
/// and two width-exact FIFO selection counts. Both zero counts are a valid
/// empty selection. Identical register addresses are malformed before queue
/// evidence because one wait word cannot be both the source and target of a
/// move; distinct user addresses that alias one physical frame are queue
/// evidence rather than a wire fact. Whether selected waiters are wide and
/// therefore incompatible with a merely 32-bit-aligned target is likewise
/// waiter evidence, decided only inside the exact move selection.
public func assessSyncRequeueWire(
  sourceAddress: UInt64, wakeCountWord: UInt64, targetAddress: UInt64,
  moveCountWord: UInt64, userRange: Range<UInt64>
) -> SyncRequeueWireAssessment {
  guard sourceAddress != 0 else { return .refused(.nullSourceAddress) }
  if let refusal = waitWordAlignmentRefusal(sourceAddress, alignment: 4) {
    return .refused(.invalidSourceSpan(refusal))
  }
  guard targetAddress != 0 else { return .refused(.nullTargetAddress) }
  if let refusal = waitWordAlignmentRefusal(targetAddress, alignment: 4) {
    return .refused(.invalidTargetSpan(refusal))
  }
  guard let wakeCount = UInt32(exactly: wakeCountWord) else {
    return .refused(.wakeCountNotUInt32(wakeCountWord))
  }
  guard let moveCount = UInt32(exactly: moveCountWord) else {
    return .refused(.moveCountNotUInt32(moveCountWord))
  }
  guard sourceAddress != targetAddress else {
    return .refused(.sameWaitWord(sourceAddress))
  }
  if let refusal = waitWordSpanRefusal(
    address: sourceAddress, byteCount: 4, alignment: 4, userRange: userRange)
  {
    return .refused(.invalidSourceSpan(refusal))
  }
  if let refusal = waitWordSpanRefusal(
    address: targetAddress, byteCount: 4, alignment: 4, userRange: userRange)
  {
    return .refused(.invalidTargetSpan(refusal))
  }
  return .valid(wakeCount: wakeCount, moveCount: moveCount)
}

public enum TimerClockWire: UInt64, Equatable, Sendable {
  case monotonic = 0
  case boottime = 1
}

public enum TimerCreateWireIssue: Equatable, Sendable {
  case unknownClock(UInt64)
}

public enum TimerCreateWireAssessment: Equatable, Sendable {
  case valid(TimerClockWire)
  case refused(TimerCreateWireIssue)
}

/// Timer.create's clock word is the closed Monotonic/Boottime vocabulary.
/// Realtime is deliberately not a timer clock: its unchecked discontinuities
/// are not meaningful deadline evidence.
public func assessTimerCreateWire(clockWord: UInt64) -> TimerCreateWireAssessment {
  guard let clock = TimerClockWire(rawValue: clockWord) else {
    return .refused(.unknownClock(clockWord))
  }
  return .valid(clock)
}

public enum TimerArmWireIssue: Equatable, Sendable {
  case unknownOptions(UInt64)
  case zeroPeriod
}

public enum TimerArmWireAssessment: Equatable, Sendable {
  case valid(wake: Bool)
  case validPeriodic(wake: Bool, period: UInt64)
  case refused(TimerArmWireIssue)
}

/// Timer.set has one option bit, Wake. Deadline, slack, destination handle
/// and completion key carry no further malformed-wire scalar shape; object
/// authority, entitlement and port reservation are implementation evidence.
public func assessTimerSetWire(optionsWord: UInt64) -> TimerArmWireAssessment {
  guard optionsWord & ~1 == 0 else { return .refused(.unknownOptions(optionsWord)) }
  return .valid(wake: optionsWord & 1 != 0)
}

/// Timer.setPeriodic uses Timer.set's option vocabulary and additionally
/// requires a nonzero period. A zero period has no meaningful repeating edge
/// and would otherwise manufacture an unbounded completion stream. The first
/// deadline may be any clock value, including an already expired one.
public func assessTimerSetPeriodicWire(
  period: UInt64, optionsWord: UInt64
) -> TimerArmWireAssessment {
  guard optionsWord & ~1 == 0 else { return .refused(.unknownOptions(optionsWord)) }
  guard period != 0 else { return .refused(.zeroPeriod) }
  return .validPeriodic(wake: optionsWord & 1 != 0, period: period)
}

public enum RandomFillWireAssessment: Equatable, Sendable {
  case valid
  case invalidOutputSpan(UserSpanRefusal)
}

/// The private Random.fill trap writes exactly one fixed 32-byte thread-seed
/// record. It is byte-granular: the seed record is copied bytes, not an
/// aligned array of machine words. Generation freshness and the copy's
/// contents are random-service evidence.
public func assessRandomFillWire(
  outputAddress: UInt64, userRange: Range<UInt64>
) -> RandomFillWireAssessment {
  switch assessUserByteSpan(
    address: outputAddress, byteCount: 32, userRange: userRange)
  {
  case .valid:
    return .valid
  case .zeroLengthNoAccess:
    return .invalidOutputSpan(.emptyUserRange)
  case .refused(let refusal):
    return .invalidOutputSpan(refusal)
  }
}
