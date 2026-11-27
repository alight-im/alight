import TarwinTime

/// The clock decision made immediately before entering system sleep, after
/// every timer table has been folded into `SystemSleepTimers`. This is the
/// architecture-independent half of section 17.2 rule 2: wake sources set
/// the independent alarm, ordinary timers do not, and a wake that cannot be
/// carried refuses the sleep rather than being dropped.
public enum DeepSleepClockPlan: Equatable, Sendable {
  /// No wake-source timer needs an alarm.
  case noAlarm
  /// Program the independent wake alarm for this absolute architectural
  /// counter value, corresponding to `boot` on the Boot clock.
  case alarm(counter: UInt64, boot: UInt64)
  /// A Monotonic wake source exists. Monotonic does not advance in sleep,
  /// so no independent alarm can carry the obligation.
  case refuseMonotonicWakeSource
  /// A wake-source window has already closed; drain it before sleeping.
  case wakeAlreadyDue(boot: UInt64)
  /// The wake instant cannot be represented in the current counter epoch.
  case wakeUnavailable
}

/// Fold the already collected timer obligations into the clock's sleep
/// plan. `counter` and the clock snapshot must be taken under the same
/// serialization as sleep admission, so no timer publication or UTC update
/// can slip between them.
@_semantics("tarwin.context.any")
public func deepSleepClockPlan(
  clock: SystemClocks, counter: UInt64, owed: SystemSleepTimers
) -> DeepSleepClockPlan {
  guard owed.admission == .admissible else { return .refuseMonotonicWakeSource }
  switch owed.wake {
  case .none: return .noAlarm
  case .unavailable: return .wakeUnavailable
  case .atBoot(let boot):
    guard let now = clock.read(counter: counter) else { return .wakeUnavailable }
    guard boot > now.boot else { return .wakeAlreadyDue(boot: boot) }
    guard let compare = clock.compareValue(forBoot: boot, counter: counter) else {
      return .wakeUnavailable
    }
    return .alarm(counter: compare, boot: boot)
  }
}

/// Nanoseconds represented by an independently unwrapped sleep-counter tick
/// interval. The power port supplies the ticks already corrected for the
/// width and wrap behavior of its wake clock; this conversion refuses only
/// what the clock frequency cannot represent in nanoseconds.
@_semantics("tarwin.context.any")
public func deepSleepElapsedNS(ticks: UInt64, frequency: UInt64) -> UInt64? {
  let duration = counterDuration(ticks, frequency: frequency)
  return duration.valid ? duration.ns : nil
}
