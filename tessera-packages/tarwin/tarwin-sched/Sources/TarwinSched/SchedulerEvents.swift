/// The scheduler events of sections 27.3 and 28.2: context switches, wake-ups
/// and migrations. The run queue reports each one at the instant it commits,
/// on the CPU that owns the change, with the scheduler's own Monotonic
/// timestamp. Thread zero is the idle context. `cpu` values are the stable
/// CPU identities the hearts were created with.
///
/// This is the hook site, not the consumer: the trace rings and attached
/// scheduler probes are composed behind `SchedulerMachine.schedulerEvent`,
/// so the scheduler carries no dependency on either and an unobserved event
/// costs one statically dispatched empty call.
public enum SchedulerEvent: Equatable, Sendable {
  /// The machine context on `cpu` changed from `from` to `to`. `charging`
  /// owns the scheduling context `to` runs on; it differs from `to` only
  /// while a server executes on a donated context (section 12.5), and is
  /// zero when the CPU enters idle. `fromRunnable` says whether `from` left
  /// the CPU still runnable on this queue (preempted or yielded) rather than
  /// blocked, suspended, removed or exported: the time such a thread then
  /// waits is the steal time of a virtual CPU it carries (section 23.7),
  /// which ends at the switch that names it as `to`. It is false for idle.
  case contextSwitch(
    cpu: UInt64, from: UInt64, fromRunnable: Bool, to: UInt64, charging: UInt64, at: UInt64)
  /// `thread` became runnable on `cpu`. Reported before any switch the
  /// wake-up causes, so latency is the distance between the two events.
  case wakeUp(cpu: UInt64, thread: UInt64, at: UInt64)
  /// `thread` left the run queue of `from` and became resident on `to`.
  /// Reported on the destination, once, only for a committed migration: a
  /// rolled-back transfer reports nothing.
  case migration(thread: UInt64, from: UInt64, to: UInt64, at: UInt64)
}

/// The scheduler's part of a measure of section 12.11, reported through
/// `SchedulerMachine.schedulerMeasure` on the CPU it happened on.
public enum SchedulerMeasure: Equatable, Sendable {
  /// `thread` is running on `cpu` for the first time since it woke. `qos` is
  /// the class it runs in (`SchedClass`): `interactive` is the wake-up
  /// measure and `deadline` the release measure. `wokenAt` is the Monotonic
  /// instant the wake-up was owed (the wake-up itself, or the earlier timer
  /// deadline the waker stated) and `selectedAt` the scheduler's own time
  /// when it chose the thread; the thread's frame is restored when this is
  /// reported, so a machine with a clock reads the instant it is running.
  /// A thread executing on a donated context (section 12.5) is measured
  /// from the wake-up of the context it runs on.
  case wakeToRunning(cpu: UInt64, thread: UInt64, qos: UInt8, wokenAt: UInt64, selectedAt: UInt64)
}
