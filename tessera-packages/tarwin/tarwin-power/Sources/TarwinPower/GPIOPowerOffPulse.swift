/// The line level a GPIO power-off or restart pulse asks machine composition to drive.
public enum SystemPowerGPIODrive: UInt8, Equatable, Sendable {
  /// Logically active under the GPIO specifier's polarity. The composition
  /// applies active-low inversion when choosing the physical level.
  case active = 1
  /// Logically inactive under the same polarity.
  case inactive = 2
}

/// One step of a GPIO power-off or restart pulse.
///
/// `drive` is nil for the terminal timeout step. `nextDeadline` is the
/// Boot-time instant at which the following step becomes due; composition owns
/// the timer or blocking sleep used to reach it. A deadline is saturated to
/// `UInt64.max` rather than wrapping if an extraordinarily large firmware
/// delay cannot be represented from the current instant.
public struct SystemPowerGPIOPulseStep: Equatable, Sendable {
  public let drive: SystemPowerGPIODrive?
  public let nextDeadline: UInt64?
  public let timedOut: Bool

  public init(drive: SystemPowerGPIODrive?, nextDeadline: UInt64?, timedOut: Bool) {
    self.drive = drive
    self.nextDeadline = nextDeadline
    self.timedOut = timedOut
  }
}

/// The binding-defined active/inactive/active GPIO power-off or restart
/// sequence.
///
/// This is only the pulse program, not GPIO ownership. The first `drive`
/// means the line must become an output if firmware initially configured it
/// as an input or left an open-source line undriven; subsequent steps change
/// the logical level. If execution reaches the terminal timeout step, the CPU
/// is evidence that the pulse did not remove power or reset the machine.
/// Machine composition decides how that evidence is traced or reported, whether
/// a lower-priority restart handler follows, and preserves `SystemShutdown`'s
/// point-of-no-return contract.
public struct SystemPowerGPIOPulse: Equatable, Sendable {
  private let activeDelayNanoseconds: UInt64
  private let inactiveDelayNanoseconds: UInt64
  private let timeoutNanoseconds: UInt64
  private var stage: UInt8 = 0
  private var deadline: UInt64 = 0

  /// Millisecond delays are converted exactly to nanoseconds. A `UInt32`
  /// millisecond value cannot overflow that conversion.
  public init(
    activeDelayMilliseconds: UInt32, inactiveDelayMilliseconds: UInt32,
    timeoutMilliseconds: UInt32
  ) {
    activeDelayNanoseconds = UInt64(activeDelayMilliseconds) * 1_000_000
    inactiveDelayNanoseconds = UInt64(inactiveDelayMilliseconds) * 1_000_000
    timeoutNanoseconds = UInt64(timeoutMilliseconds) * 1_000_000
  }

  private static func deadline(at now: UInt64, after delay: UInt64) -> UInt64 {
    let (deadline, overflow) = now.addingReportingOverflow(delay)
    return overflow ? .max : deadline
  }

  /// Begin the pulse at `now` by driving active. The returned deadline is
  /// when `advance` moves the line inactive.
  public mutating func begin(at now: UInt64) -> SystemPowerGPIOPulseStep {
    stage = 1
    deadline = Self.deadline(at: now, after: activeDelayNanoseconds)
    return SystemPowerGPIOPulseStep(drive: .active, nextDeadline: deadline, timedOut: false)
  }

  /// Advance one due step. The sequence is drive inactive after the active
  /// delay, drive active after the inactive delay, then report timeout after
  /// the final timeout delay. Nil means the terminal timeout had already
  /// been reported; callers receive no duplicate terminal failure.
  public mutating func advance() -> SystemPowerGPIOPulseStep? {
    switch stage {
    case 1:
      stage = 2
      deadline = Self.deadline(at: deadline, after: inactiveDelayNanoseconds)
      return SystemPowerGPIOPulseStep(drive: .inactive, nextDeadline: deadline, timedOut: false)
    case 2:
      stage = 3
      deadline = Self.deadline(at: deadline, after: timeoutNanoseconds)
      return SystemPowerGPIOPulseStep(drive: .active, nextDeadline: deadline, timedOut: false)
    case 3:
      stage = 4
      return SystemPowerGPIOPulseStep(drive: nil, nextDeadline: nil, timedOut: true)
    default:
      return nil
    }
  }

  /// Whether the terminal timeout has been reported.
  public var timedOut: Bool { stage == 4 }
}
