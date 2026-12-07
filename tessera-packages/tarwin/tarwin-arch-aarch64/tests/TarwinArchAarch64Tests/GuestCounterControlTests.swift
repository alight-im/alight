import TarwinArchAarch64
import Testing

/// CNTKCTL state keeps the four EL0 access grants and the architectural
/// event-stream program distinct while preserving their exact bit encoding.
@Test func guestCounterControlStateSeparatesAccessAndEventStreamEvidence() throws {
  let access: ArmUserCounterAccess = [.virtualCounter, .physicalTimer]
  let state = try #require(
    ArmGuestCounterControlState(
      userAccess: access,
      eventStreamEnabled: true,
      eventStreamTriggersOnOneToZero: true,
      eventStreamBit: 3))

  #expect(state.virtualCounterIsVisible)
  #expect(!state.physicalCounterIsVisible)
  #expect(state.frequencyIsVisible)
  #expect(!state.virtualTimerIsVisible)
  #expect(state.physicalTimerIsVisible)
  #expect(state.userAccess == access)
  #expect(state.eventStreamIsEnabled)
  #expect(state.eventStreamTriggersOnOneToZero)
  #expect(state.eventStreamCounterBit == 3)

  let decoded = try #require(ArmGuestCounterControlState(rawValue: state.rawValue))
  #expect(decoded == state)
  #expect(ArmGuestCounterControlState(rawValue: state.rawValue | (1 << 10)) == nil)
  #expect(
    ArmGuestCounterControlState(
      userAccess: access,
      eventStreamEnabled: false,
      eventStreamTriggersOnOneToZero: false,
      eventStreamBit: 16) == nil)
}

/// Replacing the defined CNTKCTL low field does not erase unowned high bits
/// already composed by the platform, while the replacement itself is exact.
@Test func guestCounterControlCompositionReplacesOnlyTheArchitecturalField() throws {
  let state = try #require(
    ArmGuestCounterControlState(
      userAccess: [.physicalCounter, .virtualTimer],
      eventStreamEnabled: true,
      eventStreamTriggersOnOneToZero: false,
      eventStreamBit: 9))
  let current = UInt64(0xfeed) << 32 | 0x2aa
  let written = armGuestCounterControlWriteValue(current: current, state: state)
  #expect((written >> 32) == 0xfeed)
  #expect((written & ArmGuestCounterControlState.architecturalMask) == state.rawValue)
  #expect((written & ~ArmGuestCounterControlState.architecturalMask) == UInt64(0xfeed) << 32)
}

/// Event-stream evidence is generated only by the selected virtual-counter
/// bit changing in the programmed direction. Reverse transitions, unrelated
/// counter motion and a disabled stream are not events.
@Test func guestCounterEventStreamUsesSelectedBitAndDirection() throws {
  func control(enabled: Bool, oneToZero: Bool) throws -> ArmGuestCounterControlState {
    try #require(
      ArmGuestCounterControlState(
        userAccess: .virtualCounter,
        eventStreamEnabled: enabled,
        eventStreamTriggersOnOneToZero: oneToZero,
        eventStreamBit: 3))
  }

  let rising = try control(enabled: true, oneToZero: false)
  #expect(
    armGuestCounterEventStreamObservedOutput(
      control: rising, previousVirtualCounter: 7, currentVirtualCounter: 8))
  #expect(
    !armGuestCounterEventStreamObservedOutput(
      control: rising, previousVirtualCounter: 8, currentVirtualCounter: 7))
  #expect(
    !armGuestCounterEventStreamObservedOutput(
      control: rising, previousVirtualCounter: 8, currentVirtualCounter: 9))

  let falling = try control(enabled: true, oneToZero: true)
  #expect(
    !armGuestCounterEventStreamObservedOutput(
      control: falling, previousVirtualCounter: 7, currentVirtualCounter: 8))
  #expect(
    armGuestCounterEventStreamObservedOutput(
      control: falling, previousVirtualCounter: 8, currentVirtualCounter: 7))

  let disabled = try control(enabled: false, oneToZero: false)
  #expect(
    !armGuestCounterEventStreamObservedOutput(
      control: disabled, previousVirtualCounter: 7, currentVirtualCounter: 8))
}

/// Event evaluation remains fixed work over dense counter sequences: every
/// increment is examined once and the number of rising zero-bit transitions
/// is exactly half the transitions in the sequence.
@Test func guestCounterEventStreamEvaluationScaleIsConstant() throws {
  let control = try #require(
    ArmGuestCounterControlState(
      userAccess: .virtualCounter,
      eventStreamEnabled: true,
      eventStreamTriggersOnOneToZero: false,
      eventStreamBit: 0))
  var events = 0
  for index in 0..<8192 {
    if armGuestCounterEventStreamObservedOutput(
      control: control,
      previousVirtualCounter: UInt64(index),
      currentVirtualCounter: UInt64(index + 1))
    {
      events += 1
    }
  }
  #expect(events == 4096)
}
