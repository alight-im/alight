extension TimerWakePlan {
  /// The plan for a deadline on the Monotonic clock while the system stays
  /// awake: the Boot instant at which Monotonic reads `deadline`, now when
  /// it already has. A table driven with Monotonic instants (a shard of
  /// timer objects, a run queue's next event) gives its CPU's timer this.
  @_semantics("tarwin.context.any")
  public static func atMonotonic(_ deadline: UInt64?, at now: SystemTime) -> Self {
    guard let deadline else { return .none }
    let delta = deadline <= now.monotonic ? 0 : deadline - now.monotonic
    return delta <= .max - now.boot ? .atBoot(now.boot + delta) : .unavailable
  }
}

/// What every timer table of the kernel owes one system sleep (Tarwin.md
/// section 17.2 rule 2: "Timers marked as wake sources wake the system from
/// sleep; others are deferred while the system sleeps"): the wake alarm the
/// sleep is entered with and whether it may be entered at all.
///
/// The power composer makes one, includes each timer queue and each table of
/// timer objects under the lock that serializes sleep admission with arming,
/// and gives `wake` and `admission` to the admission. After the sleep it
/// tells each table of timer objects the time slept, the same nanoseconds
/// the clocks were resumed with, so the tables' Boot clock stays the
/// kernel's.
///
/// Work per table included; nothing here reads a timer.
public struct SystemSleepTimers: Equatable {
  /// The earliest Boot instant a wake source needs the system awake at.
  public private(set) var wake = TimerWakePlan.none
  /// Refused while any table holds a wake source no alarm can carry.
  public private(set) var admission = TimerSleepAdmission.admissible

  @_semantics("tarwin.context.any")
  public init() {}

  /// Evidence already coalesced by a per-CPU owner. This is the form deep
  /// timer lanes and other fixed-capacity owners use when their individual
  /// queues are intentionally private: the owner still supplies the exact
  /// wake plan and admission verdict, while this object remains the single
  /// place where independent sources are folded. `unavailable` wake evidence
  /// dominates every concrete alarm through `TimerWakePlan.including`.
  @_semantics("tarwin.context.any")
  public mutating func include(
    wakePlan: TimerWakePlan, admission sleepAdmission: TimerSleepAdmission
  ) {
    wake = wake.including(wakePlan)
    if sleepAdmission != .admissible { admission = .refuseMonotonicWakeSource }
  }

  /// A queue of kernel timers (thread sleeps, wait deadlines, alarms) on
  /// its own clock.
  @_semantics("tarwin.context.any")
  public mutating func include(
    _ queue: borrowing OneShotTimers, clock: SystemClocks, counter: UInt64
  ) {
    include(
      wakePlan: queue.nextWake(clock: clock, counter: counter, preparingSleep: true),
      admission: queue.systemSleepAdmission)
  }

  /// A table of timer objects, which are on the Monotonic or the Boot
  /// clock. `nextWakeBoot` is the end of the earliest window among its
  /// armed Boot wake sources, as a Boot instant; `monotonicWakeSources`
  /// counts its armed wake sources on Monotonic, which refuse the sleep
  /// as a queue's do. A window that has already ended is a wake owed now:
  /// the plan is the present, which the admission blocks on until the
  /// table has fired.
  @_semantics("tarwin.context.any")
  public mutating func includeTimerObjects(
    nextWakeBoot: UInt64?, monotonicWakeSources: Int, at now: SystemTime
  ) {
    if let nextWakeBoot { wake = wake.including(.atBoot(max(now.boot, nextWakeBoot))) }
    if monotonicWakeSources != 0 { admission = .refuseMonotonicWakeSource }
  }
}
