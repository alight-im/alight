import TarwinTime

/// One UTC timer whose ownership moved between two deep queues. The source
/// key is dead once the entry is produced; the timer object owner replaces it
/// with `destination` under its own serialization. `cookie` lets a fixed-
/// capacity owner match the record it already holds without scanning queue
/// storage.
public struct DeepUTCTimerMigrationEntry: Equatable, Sendable {
  public let cookie: UInt64
  public let source, destination: TimerKey

  @_semantics("tarwin.context.any")
  public init(cookie: UInt64, source: TimerKey, destination: TimerKey) {
    self.cookie = cookie
    self.source = source
    self.destination = destination
  }
}

/// The outcome of one bounded UTC migration batch. `remaining` is the number
/// of timers still owned by the source. `refused` means migration could not
/// proceed because a lane registration was wrong or the destination queue was
/// incompatible or full, never merely that the caller supplied a smaller
/// batch buffer. A false `refused` with nonzero `remaining` is the bounded-
/// batch continuation case.
public struct DeepUTCTimerMigrationBatch: Equatable, Sendable {
  public let moved, remaining: Int
  public let refused: Bool

  @_semantics("tarwin.context.any")
  public init(moved: Int, remaining: Int, refused: Bool) {
    self.moved = moved
    self.remaining = remaining
    self.refused = refused
  }

  @_semantics("tarwin.context.any")
  public var complete: Bool { remaining == 0 && !refused }
}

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

  /// Read the per-timer system-wake mark without exposing queue storage.
  /// Migration and sleep composition use this as evidence; changing the mark
  /// remains a serialized mutation.
  @_semantics("tarwin.context.any")
  public func isWakeSource(_ key: TimerKey) -> Bool {
    timers.isWakeSource(key)
  }

  /// The earliest-deadline timer's complete pending UTC arming, without
  /// removing it. Migration uses this as preflight evidence under the
  /// serialization joining source and destination.
  @_semantics("tarwin.context.any")
  public func peekEarliestForMigration() -> TimerMigration? {
    timers.peekEarliestForMigration()
  }

  /// Whether this queue can accept `migration` from `source` right now. Both
  /// queues always have the UTC domain and system binding; capacity, a free
  /// generation and wake-source capability remain exact preflight conditions.
  @_semantics("tarwin.context.any")
  public func canAcceptMigration(
    _ migration: TimerMigration, from source: borrowing DeepUTCTimerQueue
  ) -> Bool {
    timers.canAcceptMigration(migration, from: source.timers)
  }

  /// Remove and return the earliest-deadline timer's complete pending UTC
  /// arming. The caller must already have proved destination acceptance and
  /// must import the record before dropping the serialization joining the
  /// queues. A due timer is moved as a due timer, never delivered by migration.
  @_semantics("tarwin.context.any")
  public mutating func takeEarliestForMigration() -> TimerMigration? {
    timers.takeEarliestForMigration()
  }

  /// Insert an exported UTC timer with its exact existing deadline, window
  /// end, periodic phase, cookie and wake mark. No slack is recomputed and no
  /// wall-clock projection rewrites the timer object during ownership transfer.
  @_semantics("tarwin.context.any")
  public mutating func armMigrated(
    _ migration: TimerMigration, from source: borrowing DeepUTCTimerQueue
  ) -> TimerKey? {
    timers.armMigrated(migration, from: source.timers)
  }

  /// Move up to `output.count` UTC timers from `source` into this queue in
  /// deadline order, producing old-key-to-new-key evidence for their owner.
  /// Exact deadlines, already-computed window ends, periodic phases, cookies
  /// and wake marks survive unchanged. Refusal is nondestructive: it is
  /// detected before the export whose acceptance cannot be proved.
  ///
  /// The caller must serialize both queues together and must republish both
  /// queues' Boot projections after the batch. Use `migrateTimersAndPublish`
  /// when the two per-CPU lane registrations are available here; that form
  /// makes the republication part of the same serialized operation.
  // Invariant: writes at most `output.count` entries, each below the buffer's
  // count. The caller of this `@unsafe` function vouches that the whole output
  // buffer is writable and that the two queues are distinct, pinned and
  // serialized together.
  @_semantics("tarwin.context.any")
  @unsafe public mutating func migrateTimers(
    from source: inout DeepUTCTimerQueue,
    into output: UnsafeMutableBufferPointer<DeepUTCTimerMigrationEntry>
  ) -> DeepUTCTimerMigrationBatch {
    var written = 0
    var refused = false
    migration: while written < output.count {
      guard let preview = source.peekEarliestForMigration() else { break migration }
      guard canAcceptMigration(preview, from: source) else {
        refused = true
        break migration
      }
      guard let record = source.takeEarliestForMigration(),
        let destination = armMigrated(record, from: source)
      else {
        refused = true
        break migration
      }
      unsafe output[written] = DeepUTCTimerMigrationEntry(
        cookie: record.cookie, source: record.key, destination: destination)
      written += 1
    }
    return DeepUTCTimerMigrationBatch(
      moved: written, remaining: source.count, refused: refused)
  }

  /// Move one bounded batch and republish both queue projections through
  /// their owning lanes before returning. Both registrations must be live
  /// Boot-domain sources. They are validated before any destructive export;
  /// after that validation the serialized republication cannot fail. This
  /// method does not write either architectural comparator: a live source CPU
  /// remains responsible for its own compare, while the destination uses the
  /// mutation-and-replan form on its owning CPU.
  // Invariant: as `migrateTimers`; the two lanes are distinct, pinned and
  // serialized with the two queues.
  @_semantics("tarwin.context.any")
  @unsafe public mutating func migrateTimersAndPublish(
    from source: inout DeepUTCTimerQueue,
    sourceLane: inout DeepTimerLane, sourceKey: DeepDeadlineKey,
    into destinationLane: inout DeepTimerLane, key destinationKey: DeepDeadlineKey,
    clock: SystemClocks, counter: UInt64,
    output: UnsafeMutableBufferPointer<DeepUTCTimerMigrationEntry>
  ) -> DeepUTCTimerMigrationBatch {
    guard sourceLane.deadlineSourceDomain(sourceKey) == .boot,
      destinationLane.deadlineSourceDomain(destinationKey) == .boot
    else {
      return DeepUTCTimerMigrationBatch(moved: 0, remaining: source.count, refused: true)
    }
    let batch = unsafe migrateTimers(from: &source, into: output)
    if batch.moved != 0 {
      _ = source.publish(into: &sourceLane, key: sourceKey, clock: clock, counter: counter)
      _ = publish(into: &destinationLane, key: destinationKey, clock: clock, counter: counter)
    }
    return batch
  }

  /// Move one bounded batch, republish both lanes and reprogram this
  /// destination CPU's comparator before the serialized operation returns.
  /// Only destination hardware is touched: an offline source is disarmed by
  /// the offline transition and a live source CPU repairs its own comparator.
  // Invariant: as `migrateTimersAndPublish`; `hardware` is the destination
  // CPU's comparator under the same serialization.
  @_semantics("tarwin.context.any")
  @unsafe public mutating func migrateTimersAndReplan<Hardware: DeepDeadlineTimerHardware>(
    from source: inout DeepUTCTimerQueue,
    sourceLane: inout DeepTimerLane, sourceKey: DeepDeadlineKey,
    into destinationLane: inout DeepTimerLane, key destinationKey: DeepDeadlineKey,
    clock: SystemClocks, counter: UInt64, hardware: inout Hardware,
    output: UnsafeMutableBufferPointer<DeepUTCTimerMigrationEntry>
  ) -> DeepTimerReplanResult<DeepUTCTimerMigrationBatch> {
    let batch = unsafe migrateTimersAndPublish(
      from: &source, sourceLane: &sourceLane, sourceKey: sourceKey,
      into: &destinationLane, key: destinationKey,
      clock: clock, counter: counter, output: output)
    let update = destinationLane.replanComparator(clock: clock, hardware: &hardware)
    return DeepTimerReplanResult(mutation: batch, comparator: update)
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
