import TarwinSyscallExact

/// Exact wire edges of the time-reading surface of LibTessera section 17 and
/// the train-private clock-control bank of Tarwin sections 9.4 and 17.1:
/// `Time.read`, `Time.resolution`, `Time.realtimeDetails`, `Clock.step`,
/// `Clock.slew` and `Clock.leap`. These validators are independent of the
/// clock hardware, the time service and the resource registry. They pin the
/// closed clock-selector vocabulary, the strict scalar vocabularies of the
/// control calls, the fixed realtime-details record shape, and the ordering
/// of capability against clock-state evidence. The clock implementations,
/// smear arithmetic and user-copy fault mechanics remain implementation
/// evidence.

/// The closed clock-selector vocabulary of LibTessera section 17: exactly
/// the five selectors 0...4.
public let timeClockSelectorCeiling: UInt32 = 4

// MARK: - Time.read / Time.resolution

public enum TimeReadWireOutcome: Equatable, Sendable {
  /// The clock answered its nonzero nanosecond value or resolution. An
  /// unavailable clock is never zero time.
  case value
  case refused(SyscallErrorCode)
}

public enum TimeReadWireStep: Equatable, Sendable {
  /// The selector word must fit 32 bits and name one of the five clocks.
  case validateClockSelector
  /// Clock availability is implementation evidence consumed only after the
  /// selector is in vocabulary.
  case readClockEvidence
}

public struct TimeReadWirePlan: Equatable, Sendable {
  public var outcome: TimeReadWireOutcome
  public var steps: [TimeReadWireStep]

  public init(outcome: TimeReadWireOutcome, steps: [TimeReadWireStep]) {
    self.outcome = outcome
    self.steps = steps
  }
}

/// Evaluate `Time.read` and `Time.resolution`, which share one selector
/// shape. A selector outside 0...4 is malformed wire rather than an
/// unavailable clock; only an in-vocabulary selector can reach BadState.
public func assessTimeReadWire(
  selectorWord: UInt64,
  clockAvailable: Bool
) -> TimeReadWirePlan {
  var steps: [TimeReadWireStep] = [.validateClockSelector]
  guard let selector = UInt32(exactly: selectorWord), selector <= timeClockSelectorCeiling else {
    return TimeReadWirePlan(outcome: .refused(.invalidArgument), steps: steps)
  }
  steps.append(.readClockEvidence)
  guard clockAvailable else {
    return TimeReadWirePlan(outcome: .refused(.badState), steps: steps)
  }
  return TimeReadWirePlan(outcome: .value, steps: steps)
}

// MARK: - Time.realtimeDetails

public enum RealtimeDetailsWireOutcome: Equatable, Sendable {
  case written
  case refused(SyscallErrorCode)
}

public enum RealtimeDetailsWireStep: Equatable, Sendable {
  /// The output span is the fixed 32-byte record, wholly inside the user
  /// range, validated before any clock-state evidence.
  case validateOutputSpan
  /// The realtime clock must have state to report; UTC that was never set
  /// is BadState rather than a zero record.
  case readRealtimeState
  /// The serialized copy itself. The record is little-endian: the signed
  /// monotonic offset at byte zero, the strict synchronised boolean at
  /// byte eight, zero reserved bytes nine through fifteen, the last-set
  /// stamp at byte sixteen and the error bound at byte twenty-four.
  case copyRecord
}

public struct RealtimeDetailsWirePlan: Equatable, Sendable {
  public var outcome: RealtimeDetailsWireOutcome
  public var steps: [RealtimeDetailsWireStep]

  public init(outcome: RealtimeDetailsWireOutcome, steps: [RealtimeDetailsWireStep]) {
    self.outcome = outcome
    self.steps = steps
  }
}

/// The exact serialized record layout of `Time.realtimeDetails`, byte by
/// byte. Independent of the producer: a conformance capture must agree.
public func realtimeDetailsWireBytes(
  monotonicOffset: Int64,
  synchronised: Bool,
  lastSet: UInt64,
  errorBound: UInt64
) -> [UInt8] {
  var wire = [UInt8](repeating: 0, count: 32)
  var offset = UInt64(bitPattern: monotonicOffset)
  for i in 0..<8 {
    wire[i] = UInt8(truncatingIfNeeded: offset)
    offset >>= 8
  }
  wire[8] = synchronised ? 1 : 0
  var set = lastSet
  for i in 16..<24 {
    wire[i] = UInt8(truncatingIfNeeded: set)
    set >>= 8
  }
  var bound = errorBound
  for i in 24..<32 {
    wire[i] = UInt8(truncatingIfNeeded: bound)
    bound >>= 8
  }
  return wire
}

/// Evaluate `Time.realtimeDetails`. Span refusal precedes state evidence,
/// and state refusal precedes the copy: a caller whose buffer is malformed
/// never learns whether the clock has been set.
public func assessRealtimeDetailsWire(
  spanInUserRange: Bool,
  stateAvailable: Bool,
  copySucceeds: Bool
) -> RealtimeDetailsWirePlan {
  var steps: [RealtimeDetailsWireStep] = [.validateOutputSpan]
  guard spanInUserRange else {
    return RealtimeDetailsWirePlan(outcome: .refused(.invalidArgument), steps: steps)
  }
  steps.append(.readRealtimeState)
  guard stateAvailable else {
    return RealtimeDetailsWirePlan(outcome: .refused(.badState), steps: steps)
  }
  steps.append(.copyRecord)
  guard copySucceeds else {
    return RealtimeDetailsWirePlan(outcome: .refused(.invalidArgument), steps: steps)
  }
  return RealtimeDetailsWirePlan(outcome: .written, steps: steps)
}

// MARK: - Clock.step / Clock.slew / Clock.leap

/// The train-private clock-control operations. `step` sets UTC at once and
/// can be the first setting; `slew` corrects without a discontinuity and
/// therefore requires UTC to exist; `leap` smears one second over the 24
/// hours starting at a Boot-clock instant and additionally refuses a start
/// in the past or a smear still running.
public enum ClockChangeKind: Equatable, Sendable {
  case step
  case slew
  case leap
}

/// What the registered `Clock` resource resolution proved.
public enum ClockResourceEvidence: Equatable, Sendable {
  case missing
  case wrongType
  case lackingRights
  case registeredClock
}

/// What the clocks can take now. The cases are implementation evidence the
/// oracle consumes; their distinctions never leak into malformed-wire
/// answers.
public enum ClockStateEvidence: Equatable, Sendable {
  /// The change applies.
  case applicable
  /// UTC was never set (refuses slew and leap), a leap smear is still
  /// running, the leap start is already past, or the system is suspending.
  case badState
}

public enum ClockControlWireOutcome: Equatable, Sendable {
  case applied
  case refused(SyscallErrorCode)
}

public enum ClockControlWireStep: Equatable, Sendable {
  /// The closed scalar vocabularies: the source word of step and slew is
  /// exactly 0 (set by hand) or 1 (trusted source); the kind word of leap
  /// is exactly 0 (insertion) or 1 (deletion). This validation precedes
  /// resource evidence.
  case validateScalarVocabulary
  /// The handle must resolve to the registered Clock resource with its
  /// rights.
  case resolveClockResource
  /// Clock-state evidence: the operation applies or is BadState.
  case applyClockChange
}

public struct ClockControlWirePlan: Equatable, Sendable {
  public var outcome: ClockControlWireOutcome
  public var steps: [ClockControlWireStep]

  public init(outcome: ClockControlWireOutcome, steps: [ClockControlWireStep]) {
    self.outcome = outcome
    self.steps = steps
  }
}

/// Evaluate `Clock.step`, `Clock.slew` and `Clock.leap`. `selectorWord` is
/// the source word for step and slew and the kind word for leap; both are
/// strict 0...1 vocabularies validated before any resource evidence. The
/// trusted flag and error bound of a step or slew are what
/// `Time.realtimeDetails` reports afterwards; a leap leaves them unchanged.
public func assessClockControlWire(
  kind: ClockChangeKind,
  selectorWord: UInt64,
  resource: ClockResourceEvidence,
  state: ClockStateEvidence
) -> ClockControlWirePlan {
  var steps: [ClockControlWireStep] = [.validateScalarVocabulary]
  guard selectorWord <= 1 else {
    return ClockControlWirePlan(outcome: .refused(.invalidArgument), steps: steps)
  }

  steps.append(.resolveClockResource)
  switch resource {
  case .missing:
    return ClockControlWirePlan(outcome: .refused(.invalidHandle), steps: steps)
  case .wrongType:
    return ClockControlWirePlan(outcome: .refused(.wrongType), steps: steps)
  case .lackingRights:
    return ClockControlWirePlan(outcome: .refused(.accessDenied), steps: steps)
  case .registeredClock:
    break
  }

  steps.append(.applyClockChange)
  switch state {
  case .badState:
    return ClockControlWirePlan(outcome: .refused(.badState), steps: steps)
  case .applicable:
    return ClockControlWirePlan(outcome: .applied, steps: steps)
  }
}
