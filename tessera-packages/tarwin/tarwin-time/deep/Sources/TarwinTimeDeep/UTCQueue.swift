import TarwinTime

/// A fixed-storage queue of kernel timers whose deadlines are absolute UTC
/// nanoseconds. This wrapper is the deep composition boundary around
/// `OneShotTimers`: it fixes the clock domain to UTC and adds the projection
/// a deadline center needs. Timer owners keep deadlines in UTC here; only
/// the currently projected Boot window is published for comparator
/// coalescing, so a UTC step, slew or leap smear never rewrites timer
/// objects.
///
/// Serialize all mutation, draining, publication and clock transitions under
/// the same per-CPU lane lock as the center registration this queue feeds.
@safe
public struct DeepUTCTimerQueue: ~Copyable {
  private var timers: OneShotTimers

  /// Construct over pinned exclusive backing. `identity` is nonzero and is
  /// fresh whenever the backing is reinitialized. `wakesSystem` is the
  /// queue's wake-source capability; individual timers still carry explicit
  /// wake marks exactly as section 17.2 rule 2 requires.
  // Invariant: stores caller backing only after `OneShotTimers` validates
  // it. The caller of this `@unsafe` initializer vouches that the backing is
  // pinned and exclusively held for the queue's whole lifetime.
  @_semantics("tarwin.context.any")
  @unsafe public init?(
    storage: UnsafeMutableBufferPointer<TimerSlot>, identity: UInt64, wakesSystem: Bool
  ) {
    guard let timers = unsafe OneShotTimers(
      storage: storage, identity: identity, domain: .utc, wakesSystem: wakesSystem)
    else { return nil }
    self.timers = consume timers
  }

  @_semantics("tarwin.context.any")
  public var count: Int { timers.count }

  /// Project the earliest closing UTC window onto Boot for publication in a
  /// deadline center. The center registration for a UTC queue is always a
  /// Boot-domain source: the architectural comparator and sleep alarm both
  /// run from Boot time. Failure to sample the clock is explicit unavailable
  /// evidence; a UTC deadline is never silently withdrawn.
  @_semantics("tarwin.context.any")
  public func publication(clock: SystemClocks, counter: UInt64) -> DeepDeadlinePublication {
    guard let now = clock.read(counter: counter) else { return .unavailable }
    let plan = timers.nextWake(clock: clock, counter: counter, preparingSleep: false)
    return deepTimerLanePublication(plan, domain: .boot, at: now)
  }

  /// Publish the current projection into a lane's center. `key` must be the
  /// owner's Boot-domain registration for this queue. The boolean is the
  /// center key validation result; publication conversion itself is carried
  /// in the value sent to the center.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func publish(
    into lane: inout DeepTimerLane, key: DeepDeadlineKey,
    clock: SystemClocks, counter: UInt64
  ) -> Bool {
    guard lane.deadlineSourceDomain(key) == .boot else { return false }
    return lane.publishDeadlineSource(key, publication: publication(clock: clock, counter: counter))
  }

  /// Arm a one-shot wall-clock timer. Arming fails while UTC is unavailable;
  /// wall-clock time before the first UTC publication is not estimated.
  @_semantics("tarwin.context.any")
  public mutating func arm(
    deadlineUTC: UInt64, clock: SystemClocks, counter: UInt64,
    tolerance: TimerTolerance, slack: UInt64? = nil, cookie: UInt64,
    wakeSource: Bool? = nil
  ) -> TimerKey? {
    guard let now = clock.read(counter: counter) else { return nil }
    return timers.arm(
      deadline: deadlineUTC, at: now, tolerance: tolerance, slack: slack, cookie: cookie,
      wakeSource: wakeSource)
  }

  /// Arm a periodic wall-clock timer with exact phase
  /// `firstUTC + n * period`. Missed periods collapse in `OneShotTimers`;
  /// they never become an interrupt-time loop here.
  @_semantics("tarwin.context.any")
  public mutating func armPeriodic(
    firstUTC: UInt64, period: UInt64, clock: SystemClocks, counter: UInt64,
    tolerance: TimerTolerance, slack: UInt64? = nil, cookie: UInt64,
    wakeSource: Bool? = nil
  ) -> TimerKey? {
    guard let now = clock.read(counter: counter) else { return nil }
    return timers.armPeriodic(
      first: firstUTC, period: period, at: now, tolerance: tolerance, slack: slack,
      cookie: cookie, wakeSource: wakeSource)
  }

  /// Change a live one-shot UTC deadline without consuming another slot or
  /// invalidating its cancellation key.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func rearm(
    _ key: TimerKey, deadlineUTC: UInt64, clock: SystemClocks, counter: UInt64,
    tolerance: TimerTolerance, slack: UInt64? = nil, wakeSource: Bool? = nil
  ) -> Bool {
    guard let now = clock.read(counter: counter) else { return false }
    return timers.rearm(
      key, deadline: deadlineUTC, at: now, tolerance: tolerance, slack: slack,
      wakeSource: wakeSource)
  }

  /// Replace a live arming with a periodic UTC phase while preserving the
  /// timer object identity and, unless explicitly changed, its wake mark.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func rearmPeriodic(
    _ key: TimerKey, firstUTC: UInt64, period: UInt64, clock: SystemClocks,
    counter: UInt64, tolerance: TimerTolerance, slack: UInt64? = nil,
    wakeSource: Bool? = nil
  ) -> Bool {
    guard let now = clock.read(counter: counter) else { return false }
    return timers.rearmPeriodic(
      key, first: firstUTC, period: period, at: now, tolerance: tolerance,
      slack: slack, wakeSource: wakeSource)
  }

  /// Cancel a live UTC timer. A reused or foreign key fails inside
  /// `OneShotTimers`; the projection owner republishes after this mutation.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func cancel(_ key: TimerKey) -> Bool {
    timers.cancel(key)
  }

  /// Change only the timer's system-wake mark. The queue-wide capability and
  /// the per-timer mark both remain required.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func setWakeSource(_ key: TimerKey, _ marked: Bool) -> Bool {
    timers.setWakeSource(key, marked)
  }

  /// Fold this queue into system-sleep admission. UTC wake sources are one
  /// of the clocks whose deadlines can require the independent wake alarm.
  @_semantics("tarwin.context.any")
  public func includeSleepTimers(
    in folded: inout SystemSleepTimers, clock: SystemClocks, counter: UInt64
  ) {
    folded.include(timers, clock: clock, counter: counter)
  }

  /// Drain due UTC expirations in deadline order, bounded exactly by caller
  /// storage. `TimerExpiration.firedAt` remains UTC, the clock the timer was
  /// armed on. The owner republishes the post-drain projection under the same
  /// lane serialization before reprogramming the comparator.
  // Invariant: writes only below `output.count` through the parent queue;
  // the caller vouches the whole output buffer is writable.
  @_semantics("tarwin.context.any")
  @unsafe public mutating func takeExpirationBatch(
    clock: SystemClocks, counter: UInt64,
    into output: UnsafeMutableBufferPointer<TimerExpiration>
  ) -> Int {
    guard let now = clock.read(counter: counter) else { return 0 }
    return unsafe timers.takeExpirationBatch(at: now, into: output)
  }

  /// Drain one bounded UTC batch and immediately republish its post-drain
  /// Boot projection through the lane. This is the external-owner half of a
  /// split comparator interrupt: the lane's begin pass identifies this
  /// queue's registration as the root source, this method drains and
  /// republishes, and the lane's finish pass then programs exactly one
  /// comparator from all post-drain evidence. Nil means `key` is not a live
  /// Boot registration of the lane; in that case nothing is drained because
  /// the composition cannot represent the batch's effect on the comparator.
  /// After validation the publish itself cannot fail under the lane
  /// serialization required by this package.
  // Invariant: writes only below `output.count` through the parent queue;
  // the caller vouches the whole output buffer is writable.
  @_semantics("tarwin.context.any")
  @unsafe public mutating func takeExpirationBatchAndPublish(
    into lane: inout DeepTimerLane, key: DeepDeadlineKey,
    clock: SystemClocks, counter: UInt64,
    output: UnsafeMutableBufferPointer<TimerExpiration>
  ) -> Int? {
    guard lane.deadlineSourceDomain(key) == .boot else { return nil }
    let drained = unsafe takeExpirationBatch(clock: clock, counter: counter, into: output)
    if drained != 0 {
      _ = publish(into: &lane, key: key, clock: clock, counter: counter)
    }
    return drained
  }
}
