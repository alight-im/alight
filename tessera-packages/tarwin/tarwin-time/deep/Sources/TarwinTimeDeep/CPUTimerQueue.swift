import TarwinTime

/// One CPU-time timer whose ownership moved between two queues of the same
/// measured clock identity kind. The source key is dead once the entry is
/// produced; the timer object owner replaces it with `destination` under its
/// own serialization. `cookie` lets fixed-capacity owners match the record
/// they already hold without scanning queue storage.
public struct DeepCPUTimerMigrationEntry: Equatable, Sendable {
  public let cookie: UInt64
  public let source, destination: TimerKey

  @_semantics("tarwin.context.any")
  public init(cookie: UInt64, source: TimerKey, destination: TimerKey) {
    self.cookie = cookie
    self.source = source
    self.destination = destination
  }
}

/// The outcome of one bounded CPU-time migration batch. `remaining` is the
/// number of timers still owned by the source. `refused` means migration
/// could not proceed because a lane registration was wrong or the destination
/// queue was incompatible or full, never merely that the caller supplied a
/// smaller batch buffer. A false `refused` with nonzero `remaining` is the
/// bounded-batch continuation case.
public struct DeepCPUTimerMigrationBatch: Equatable, Sendable {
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

/// A CPU-time migration batch plus the exact comparator repair owed to each
/// lane owner when migration is performed by a foreign CPU. Either need is
/// nil when no timer moved or migration was refused before ownership changed;
/// a nonempty batch always carries evidence sampled after both lane centers
/// were republished. Neither value programs architectural hardware.
public struct DeepCPUTimerMigrationRemote {
  public let batch: DeepCPUTimerMigrationBatch
  public let sourceNeed, destinationNeed: DeepRemoteComparatorNeed?

  @_semantics("tarwin.context.any")
  public init(
    batch: DeepCPUTimerMigrationBatch,
    sourceNeed: DeepRemoteComparatorNeed?, destinationNeed: DeepRemoteComparatorNeed?
  ) {
    self.batch = batch
    self.sourceNeed = sourceNeed
    self.destinationNeed = destinationNeed
  }
}

/// A CPU-time migration batch plus the source-owner comparator repair and
/// the kick evidence owed to the foreign destination owner. Nil destination
/// evidence means no timer moved, so the destination center did not change in
/// this operation. The same accounting snapshot remains part of both center
/// projections before either hardware or kick evidence is produced.
public struct DeepCPUTimerMigrationSourceReplan {
  public let batch: DeepCPUTimerMigrationBatch
  public let comparator: DeepTicklessUpdate
  public let destinationNeed: DeepRemoteComparatorNeed?

  @_semantics("tarwin.context.any")
  public init(
    batch: DeepCPUTimerMigrationBatch, comparator: DeepTicklessUpdate,
    destinationNeed: DeepRemoteComparatorNeed?
  ) {
    self.batch = batch
    self.comparator = comparator
    self.destinationNeed = destinationNeed
  }
}

/// Shared fixed-storage queue behavior beneath the two public CPU-time owner
/// types. The public wrappers are separate so a thread accounting sample can
/// never be applied to a process queue, or the reverse.
@safe
struct DeepCPUTimerQueueCore: ~Copyable {
  var timers: OneShotTimers

  // Invariant: stores caller backing only after `OneShotTimers` validates it.
  // The caller vouches that the backing is pinned and exclusively held for
  // the queue's whole lifetime.
  @_semantics("tarwin.context.any")
  @unsafe init?(
    storage: UnsafeMutableBufferPointer<TimerSlot>, identity: UInt64,
    domain: TimerDomain, binding: TimerClockBinding
  ) {
    guard let timers = unsafe OneShotTimers(
      storage: storage, identity: identity, domain: domain,
      wakesSystem: false, clockBinding: binding)
    else { return nil }
    self.timers = consume timers
  }

  @_semantics("tarwin.context.any")
  var count: Int { timers.count }

  @_semantics("tarwin.context.any")
  var queueIdentity: UInt64 { timers.queueIdentity }

  /// Whether `key` is the live Monotonic registration positively naming this
  /// exact queue. Every mutation-and-projection composition proves this
  /// before touching queue state so a same-domain registration belonging to
  /// another owner cannot carry its CPU-time checkpoint.
  @_semantics("tarwin.context.any")
  func registrationMatches(lane: borrowing DeepTimerLane, key: DeepDeadlineKey) -> Bool {
    deepCPUAccountingRegistrationMatches(lane: lane, source: key, queue: timers)
  }

  @_semantics("tarwin.context.any")
  func canAcceptAllTimersForCPUOffline(
    from source: borrowing DeepCPUTimerQueueCore
  ) -> Bool {
    timers.canAcceptAllTimersForCPUOffline(from: source.timers)
  }

  @_semantics("tarwin.context.any")
  mutating func arm(
    deadline: UInt64, at sampled: SystemTime, tolerance: TimerTolerance,
    slack: UInt64?, cookie: UInt64
  ) -> TimerKey? {
    timers.arm(
      deadline: deadline, at: sampled, tolerance: tolerance, slack: slack,
      cookie: cookie, wakeSource: false)
  }

  @_semantics("tarwin.context.any")
  mutating func armPeriodic(
    first: UInt64, period: UInt64, at sampled: SystemTime,
    tolerance: TimerTolerance, slack: UInt64?, cookie: UInt64
  ) -> TimerKey? {
    timers.armPeriodic(
      first: first, period: period, at: sampled, tolerance: tolerance,
      slack: slack, cookie: cookie, wakeSource: false)
  }

  @_semantics("tarwin.context.any")
  mutating func rearm(
    _ key: TimerKey, deadline: UInt64, at sampled: SystemTime,
    tolerance: TimerTolerance, slack: UInt64?
  ) -> Bool {
    timers.rearm(
      key, deadline: deadline, at: sampled, tolerance: tolerance,
      slack: slack, wakeSource: false)
  }

  @_semantics("tarwin.context.any")
  mutating func rearmPeriodic(
    _ key: TimerKey, first: UInt64, period: UInt64, at sampled: SystemTime,
    tolerance: TimerTolerance, slack: UInt64?
  ) -> Bool {
    timers.rearmPeriodic(
      key, first: first, period: period, at: sampled, tolerance: tolerance,
      slack: slack, wakeSource: false)
  }

  @_semantics("tarwin.context.any")
  mutating func cancel(_ key: TimerKey) -> Bool {
    timers.cancel(key)
  }

  @_semantics("tarwin.context.any")
  func peekEarliestForMigration() -> TimerMigration? {
    timers.peekEarliestForMigration()
  }

  @_semantics("tarwin.context.any")
  func canAcceptMigration(
    _ migration: TimerMigration, from source: borrowing DeepCPUTimerQueueCore
  ) -> Bool {
    timers.canAcceptMigration(migration, from: source.timers)
  }

  @_semantics("tarwin.context.any")
  mutating func takeEarliestForMigration() -> TimerMigration? {
    timers.takeEarliestForMigration()
  }

  @_semantics("tarwin.context.any")
  mutating func armMigrated(
    _ migration: TimerMigration, from source: borrowing DeepCPUTimerQueueCore
  ) -> TimerKey? {
    timers.armMigrated(migration, from: source.timers)
  }

  /// Move up to `output.count` timers from `source` in deadline order. The
  /// exact pending arming survives unchanged; acceptance is proved before
  /// every destructive export, so refusal never drops a timer.
  // Invariant: writes at most `output.count` entries. The caller vouches that
  // the output is writable and that the two queues are distinct, pinned and
  // serialized together.
  @_semantics("tarwin.context.any")
  @unsafe mutating func migrateTimers(
    from source: inout DeepCPUTimerQueueCore,
    into output: UnsafeMutableBufferPointer<DeepCPUTimerMigrationEntry>
  ) -> DeepCPUTimerMigrationBatch {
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
      unsafe output[written] = DeepCPUTimerMigrationEntry(
        cookie: record.cookie, source: record.key, destination: destination)
      written += 1
    }
    return DeepCPUTimerMigrationBatch(
      moved: written, remaining: source.count, refused: refused)
  }

  // Invariant: writes only below `output.count` through the parent queue; the
  // caller vouches that the whole output buffer is writable.
  @_semantics("tarwin.context.any")
  @unsafe mutating func takeExpirationBatch(
    at sampled: SystemTime, into output: UnsafeMutableBufferPointer<TimerExpiration>
  ) -> Int {
    unsafe timers.takeExpirationBatch(at: sampled, into: output)
  }

  @_semantics("tarwin.context.any")
  func forEachActiveCookie(_ body: (UInt64) -> Void) {
    timers.forEachActiveCookie(body)
  }
}

/// A fixed-storage queue of timers measured in one thread's consumed CPU
/// nanoseconds. The queue is permanently bound to that nonzero thread clock
/// identity. It never programs a system-sleep wake: ThreadCpu cannot advance
/// while the machine is asleep. Its center registration is Monotonic because
/// the conversion is only an architectural retest instant; delivery retests
/// the consumed CPU clock itself. A lane registration publishes this queue
/// only when the registration token is the queue's own nonzero construction
/// identity.
///
/// Serialize mutation, accounting samples, draining, publication and
/// comparator repair with the per-CPU lane the queue is published into.
@safe
public struct DeepThreadCPUTimerQueue: ~Copyable {
  private var core: DeepCPUTimerQueueCore
  public let thread: UInt64

  /// Construct over pinned exclusive backing. `identity` is nonzero and is
  /// fresh whenever the backing is reinitialized; `thread` is the measured
  /// nonzero thread clock identity.
  // Invariant: as `DeepCPUTimerQueueCore.init`.
  @_semantics("tarwin.context.any")
  @unsafe public init?(
    storage: UnsafeMutableBufferPointer<TimerSlot>, identity: UInt64, thread: UInt64
  ) {
    guard thread != 0,
      let core = unsafe DeepCPUTimerQueueCore(
        storage: storage, identity: identity, domain: .threadCpu,
        binding: .thread(thread))
    else { return nil }
    self.core = consume core
    self.thread = thread
  }

  @_semantics("tarwin.context.any")
  public var count: Int { core.count }

  /// The nonzero construction identity of this exact queue. Projection and
  /// ownership-transfer compositions use it as positive evidence that the
  /// queue they publish or move is the queue their lane registration names.
  @_semantics("tarwin.context.any")
  public var queueIdentity: UInt64 { core.queueIdentity }

  /// Whether this queue can accept the complete live occupancy of `source`
  /// for CPU offline before any destructive export begins. The underlying
  /// queue evidence includes the same measured thread clock, free slots and
  /// generation space. CPU-time queues never accept wake sources, so wake
  /// capability is not separate evidence here.
  @_semantics("tarwin.context.any")
  public func canAcceptAllTimersForCPUOffline(
    from source: borrowing DeepThreadCPUTimerQueue
  ) -> Bool {
    core.canAcceptAllTimersForCPUOffline(from: source.core)
  }

  @_semantics("tarwin.context.any")
  private func sampled(_ consumedCPUTime: UInt64, at now: SystemTime) -> SystemTime {
    now.withCPUTime(thread: consumedCPUTime)
  }

  /// Convert the queue's earliest CPU-time checkpoint with the same consumed
  /// measurement the scheduler is publishing. Missing measurement of a
  /// nonempty queue is explicit uncertainty, never silent withdrawal.
  @_semantics("tarwin.context.any")
  public func publication(
    consumedCPUTime: UInt64?, at now: SystemTime
  ) -> DeepDeadlinePublication {
    deepThreadCPUAccountingPublication(
      queue: core.timers, consumedCPUTime: consumedCPUTime, at: now)
  }

  /// Publish the current accounting conversion into a lane. `key` must be a
  /// live Monotonic registration whose token is this queue's nonzero
  /// construction identity.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func publishAccounting(
    into lane: inout DeepTimerLane, key: DeepDeadlineKey,
    consumedCPUTime: UInt64?, at now: SystemTime
  ) -> Bool {
    guard core.registrationMatches(lane: lane, key: key) else { return false }
    return lane.publishDeadlineSource(
      key, publication: publication(consumedCPUTime: consumedCPUTime, at: now))
  }

  /// Publish an accounting transition and repair the owning CPU's comparator
  /// as one operation. Empty and stopped/evidence-free publications are real
  /// mutations: stale concrete evidence must not survive them.
  @_semantics("tarwin.context.any")
  public func publishAccountingAndReplan<Hardware: DeepDeadlineTimerHardware>(
    into lane: inout DeepTimerLane, key: DeepDeadlineKey,
    consumedCPUTime: UInt64?, at now: SystemTime,
    clock: SystemClocks, hardware: inout Hardware
  ) -> DeepTimerReplanResult<Bool> {
    guard core.registrationMatches(lane: lane, key: key) else {
      return DeepTimerReplanResult(mutation: false, comparator: nil)
    }
    let replanned = lane.publishDeadlineSourceAndReplan(
      key, publication: publication(consumedCPUTime: consumedCPUTime, at: now),
      clock: clock, hardware: &hardware)
    return DeepTimerReplanResult(
      mutation: replanned.mutation, comparator: replanned.comparator)
  }

  /// Arm a one-shot timer whose deadline is consumed CPU nanoseconds of this
  /// queue's bound thread. `consumedCPUTime` must be the same accounting
  /// snapshot whose Monotonic/Boot state is carried by `now`.
  @_semantics("tarwin.context.any")
  public mutating func arm(
    deadline: UInt64, consumedCPUTime: UInt64, at now: SystemTime,
    tolerance: TimerTolerance, slack: UInt64? = nil, cookie: UInt64
  ) -> TimerKey? {
    core.arm(
      deadline: deadline, at: sampled(consumedCPUTime, at: now),
      tolerance: tolerance, slack: slack, cookie: cookie)
  }

  /// Arm a periodic CPU-time timer with exact phase
  /// `first + n * period` in consumed CPU nanoseconds.
  @_semantics("tarwin.context.any")
  public mutating func armPeriodic(
    first: UInt64, period: UInt64, consumedCPUTime: UInt64, at now: SystemTime,
    tolerance: TimerTolerance, slack: UInt64? = nil, cookie: UInt64
  ) -> TimerKey? {
    core.armPeriodic(
      first: first, period: period, at: sampled(consumedCPUTime, at: now),
      tolerance: tolerance, slack: slack, cookie: cookie)
  }

  /// Change a live one-shot CPU-time deadline without consuming another slot
  /// or invalidating its cancellation key.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func rearm(
    _ key: TimerKey, deadline: UInt64, consumedCPUTime: UInt64, at now: SystemTime,
    tolerance: TimerTolerance, slack: UInt64? = nil
  ) -> Bool {
    core.rearm(
      key, deadline: deadline, at: sampled(consumedCPUTime, at: now),
      tolerance: tolerance, slack: slack)
  }

  /// Replace a live arming with a periodic CPU-time phase while preserving
  /// the timer object identity and cancellation key.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func rearmPeriodic(
    _ key: TimerKey, first: UInt64, period: UInt64,
    consumedCPUTime: UInt64, at now: SystemTime,
    tolerance: TimerTolerance, slack: UInt64? = nil
  ) -> Bool {
    core.rearmPeriodic(
      key, first: first, period: period, at: sampled(consumedCPUTime, at: now),
      tolerance: tolerance, slack: slack)
  }

  /// Cancel a live timer. Cancellation itself does not estimate CPU time;
  /// the accounting publication after it uses the scheduler's current sample.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func cancel(_ key: TimerKey) -> Bool {
    core.cancel(key)
  }

  /// Arm, publish and reprogram in one serialized operation. The lane key is
  /// validated before the queue is touched; a wrong, stale or identity-
  /// mismatched key fails closed with neither queue nor hardware state mutated.
  @_semantics("tarwin.context.any")
  public mutating func armAndReplan<Hardware: DeepDeadlineTimerHardware>(
    into lane: inout DeepTimerLane, key: DeepDeadlineKey,
    deadline: UInt64, consumedCPUTime: UInt64, at now: SystemTime,
    clock: SystemClocks, hardware: inout Hardware,
    tolerance: TimerTolerance, slack: UInt64? = nil, cookie: UInt64
  ) -> DeepTimerReplanResult<TimerKey?> {
    guard core.registrationMatches(lane: lane, key: key),
      let armed = arm(
        deadline: deadline, consumedCPUTime: consumedCPUTime, at: now,
        tolerance: tolerance, slack: slack, cookie: cookie)
    else { return DeepTimerReplanResult(mutation: nil, comparator: nil) }
    let replanned = lane.publishDeadlineSourceAndReplan(
      key, publication: publication(consumedCPUTime: consumedCPUTime, at: now),
      clock: clock, hardware: &hardware)
    return DeepTimerReplanResult(mutation: armed, comparator: replanned.comparator)
  }

  /// Periodic form of `armAndReplan`, preserving exact CPU-time phase.
  @_semantics("tarwin.context.any")
  public mutating func armPeriodicAndReplan<Hardware: DeepDeadlineTimerHardware>(
    into lane: inout DeepTimerLane, key: DeepDeadlineKey,
    first: UInt64, period: UInt64, consumedCPUTime: UInt64, at now: SystemTime,
    clock: SystemClocks, hardware: inout Hardware,
    tolerance: TimerTolerance, slack: UInt64? = nil, cookie: UInt64
  ) -> DeepTimerReplanResult<TimerKey?> {
    guard core.registrationMatches(lane: lane, key: key),
      let armed = armPeriodic(
        first: first, period: period, consumedCPUTime: consumedCPUTime, at: now,
        tolerance: tolerance, slack: slack, cookie: cookie)
    else { return DeepTimerReplanResult(mutation: nil, comparator: nil) }
    let replanned = lane.publishDeadlineSourceAndReplan(
      key, publication: publication(consumedCPUTime: consumedCPUTime, at: now),
      clock: clock, hardware: &hardware)
    return DeepTimerReplanResult(mutation: armed, comparator: replanned.comparator)
  }

  /// Rearm, publish and reprogram in one serialized operation. Mutation
  /// failure leaves both the old queue state and the old comparator belief.
  @_semantics("tarwin.context.any")
  public mutating func rearmAndReplan<Hardware: DeepDeadlineTimerHardware>(
    into lane: inout DeepTimerLane, key: DeepDeadlineKey,
    _ timer: TimerKey, deadline: UInt64, consumedCPUTime: UInt64, at now: SystemTime,
    clock: SystemClocks, hardware: inout Hardware,
    tolerance: TimerTolerance, slack: UInt64? = nil
  ) -> DeepTimerReplanResult<Bool> {
    guard core.registrationMatches(lane: lane, key: key),
      rearm(
        timer, deadline: deadline, consumedCPUTime: consumedCPUTime, at: now,
        tolerance: tolerance, slack: slack)
    else { return DeepTimerReplanResult(mutation: false, comparator: nil) }
    let replanned = lane.publishDeadlineSourceAndReplan(
      key, publication: publication(consumedCPUTime: consumedCPUTime, at: now),
      clock: clock, hardware: &hardware)
    return DeepTimerReplanResult(mutation: true, comparator: replanned.comparator)
  }

  /// Periodic replacement form of `rearmAndReplan`.
  @_semantics("tarwin.context.any")
  public mutating func rearmPeriodicAndReplan<Hardware: DeepDeadlineTimerHardware>(
    into lane: inout DeepTimerLane, key: DeepDeadlineKey,
    _ timer: TimerKey, first: UInt64, period: UInt64,
    consumedCPUTime: UInt64, at now: SystemTime,
    clock: SystemClocks, hardware: inout Hardware,
    tolerance: TimerTolerance, slack: UInt64? = nil
  ) -> DeepTimerReplanResult<Bool> {
    guard core.registrationMatches(lane: lane, key: key),
      rearmPeriodic(
        timer, first: first, period: period, consumedCPUTime: consumedCPUTime,
        at: now, tolerance: tolerance, slack: slack)
    else { return DeepTimerReplanResult(mutation: false, comparator: nil) }
    let replanned = lane.publishDeadlineSourceAndReplan(
      key, publication: publication(consumedCPUTime: consumedCPUTime, at: now),
      clock: clock, hardware: &hardware)
    return DeepTimerReplanResult(mutation: true, comparator: replanned.comparator)
  }

  /// Cancel, publish and reprogram in one serialized operation. Missing
  /// accounting evidence does not prevent cancellation: any remaining queue
  /// becomes explicit uncertainty rather than retaining a stale concrete
  /// checkpoint.
  @_semantics("tarwin.context.any")
  public mutating func cancelAndReplan<Hardware: DeepDeadlineTimerHardware>(
    into lane: inout DeepTimerLane, key: DeepDeadlineKey,
    _ timer: TimerKey, consumedCPUTime: UInt64?, at now: SystemTime,
    clock: SystemClocks, hardware: inout Hardware
  ) -> DeepTimerReplanResult<Bool> {
    guard core.registrationMatches(lane: lane, key: key), cancel(timer)
    else { return DeepTimerReplanResult(mutation: false, comparator: nil) }
    let replanned = lane.publishDeadlineSourceAndReplan(
      key, publication: publication(consumedCPUTime: consumedCPUTime, at: now),
      clock: clock, hardware: &hardware)
    return DeepTimerReplanResult(mutation: true, comparator: replanned.comparator)
  }

  /// Drain due CPU-time expirations in deadline order, bounded exactly by
  /// caller storage. `firedAt` is the measured ThreadCpu instant, not the
  /// architectural comparator's wall-clock instant.
  // Invariant: as `DeepCPUTimerQueueCore.takeExpirationBatch`.
  @_semantics("tarwin.context.any")
  @unsafe public mutating func takeExpirationBatch(
    consumedCPUTime: UInt64, at now: SystemTime,
    into output: UnsafeMutableBufferPointer<TimerExpiration>
  ) -> Int {
    unsafe core.takeExpirationBatch(
      at: sampled(consumedCPUTime, at: now), into: output)
  }

  /// Drain one bounded batch and republish through the lane. Publication is
  /// rewritten even when no timer was due: consumed CPU time has advanced or
  /// been resampled, so the continuous-execution projection may have changed.
  /// Nil means `key` is not the live Monotonic registration positively naming
  /// this queue; nothing is drained in that fail-closed case.
  // Invariant: as `takeExpirationBatch`.
  @_semantics("tarwin.context.any")
  @unsafe public mutating func takeExpirationBatchAndPublish(
    into lane: inout DeepTimerLane, key: DeepDeadlineKey,
    consumedCPUTime: UInt64?, at now: SystemTime,
    output: UnsafeMutableBufferPointer<TimerExpiration>
  ) -> Int? {
    guard core.registrationMatches(lane: lane, key: key) else { return nil }
    let drained = consumedCPUTime.map {
      unsafe takeExpirationBatch(consumedCPUTime: $0, at: now, into: output)
    } ?? 0
    _ = publishAccounting(
      into: &lane, key: key, consumedCPUTime: consumedCPUTime, at: now)
    return drained
  }

  /// Drain, republish and reprogram in one serialized operation. This is the
  /// thread-context form used when scheduler accounting itself crosses a CPU
  /// timer; split comparator service instead uses `takeExpirationBatchAndPublish`
  /// before the lane's single finish pass programs the comparator.
  // Invariant: as `takeExpirationBatch`.
  @_semantics("tarwin.context.any")
  @unsafe public mutating func takeExpirationBatchAndReplan<Hardware: DeepDeadlineTimerHardware>(
    into lane: inout DeepTimerLane, key: DeepDeadlineKey,
    consumedCPUTime: UInt64?, at now: SystemTime,
    clock: SystemClocks, hardware: inout Hardware,
    output: UnsafeMutableBufferPointer<TimerExpiration>
  ) -> DeepTimerReplanResult<Int?> {
    guard core.registrationMatches(lane: lane, key: key) else {
      return DeepTimerReplanResult(mutation: nil, comparator: nil)
    }
    let drained = consumedCPUTime.map {
      unsafe takeExpirationBatch(consumedCPUTime: $0, at: now, into: output)
    } ?? 0
    let replanned = lane.publishDeadlineSourceAndReplan(
      key, publication: publication(consumedCPUTime: consumedCPUTime, at: now),
      clock: clock, hardware: &hardware)
    return DeepTimerReplanResult(mutation: drained, comparator: replanned.comparator)
  }

  /// Move up to `output.count` timers from `source` into this queue in CPU-
  /// time deadline order. Migration transfers exact ownership: deadline,
  /// already-computed window end, periodic phase, cookie and key evidence are
  /// never recomputed or reinterpreted as wall-clock time.
  // Invariant: as `DeepCPUTimerQueueCore.migrateTimers`.
  @_semantics("tarwin.context.any")
  @unsafe public mutating func migrateTimers(
    from source: inout DeepThreadCPUTimerQueue,
    into output: UnsafeMutableBufferPointer<DeepCPUTimerMigrationEntry>
  ) -> DeepCPUTimerMigrationBatch {
    unsafe core.migrateTimers(from: &source.core, into: output)
  }

  /// Move one bounded batch and republish source and destination projections
  /// using the same accounting snapshot. Both lane keys are validated before
  /// the first destructive export, and each live registration token must be
  /// the nonzero construction identity of the exact queue it names.
  // Invariant: the lanes are distinct, pinned and serialized with the queues.
  @_semantics("tarwin.context.any")
  @unsafe public mutating func migrateTimersAndPublish(
    from source: inout DeepThreadCPUTimerQueue,
    sourceLane: inout DeepTimerLane, sourceKey: DeepDeadlineKey,
    into destinationLane: inout DeepTimerLane, key destinationKey: DeepDeadlineKey,
    consumedCPUTime: UInt64?, at now: SystemTime,
    output: UnsafeMutableBufferPointer<DeepCPUTimerMigrationEntry>
  ) -> DeepCPUTimerMigrationBatch {
    guard sourceLane.deadlineSourceDomain(sourceKey) == .monotonic,
      destinationLane.deadlineSourceDomain(destinationKey) == .monotonic,
      sourceLane.deadlineSourceToken(sourceKey) == source.queueIdentity,
      destinationLane.deadlineSourceToken(destinationKey) == queueIdentity
    else {
      return DeepCPUTimerMigrationBatch(moved: 0, remaining: source.count, refused: true)
    }
    let batch = unsafe migrateTimers(from: &source, into: output)
    if batch.moved != 0 {
      _ = source.publishAccounting(
        into: &sourceLane, key: sourceKey, consumedCPUTime: consumedCPUTime, at: now)
      _ = publishAccounting(
        into: &destinationLane, key: destinationKey,
        consumedCPUTime: consumedCPUTime, at: now)
    }
    return batch
  }

  /// Move one bounded ThreadCpu migration batch from a CPU other than either
  /// lane owner and return the exact post-migration comparator evidence for
  /// both owners. Both center publications use the same accounting snapshot,
  /// and both needs are sampled only after those publications complete. The
  /// source owner may need to disarm or retain its comparator and the
  /// destination owner may need an earlier program; neither owner’s hardware
  /// is written here.
  // Invariant: as `migrateTimersAndPublish`; both lanes are serialized
  // together for the whole operation.
  @_semantics("tarwin.context.any")
  @unsafe public mutating func migrateTimersAndRemoteNeed(
    from source: inout DeepThreadCPUTimerQueue,
    sourceLane: inout DeepTimerLane, sourceKey: DeepDeadlineKey,
    into destinationLane: inout DeepTimerLane, key destinationKey: DeepDeadlineKey,
    consumedCPUTime: UInt64?, at now: SystemTime,
    clock: SystemClocks, counter: UInt64,
    output: UnsafeMutableBufferPointer<DeepCPUTimerMigrationEntry>
  ) -> DeepCPUTimerMigrationRemote {
    let batch = unsafe migrateTimersAndPublish(
      from: &source, sourceLane: &sourceLane, sourceKey: sourceKey,
      into: &destinationLane, key: destinationKey,
      consumedCPUTime: consumedCPUTime, at: now, output: output)
    guard batch.moved != 0 else {
      return DeepCPUTimerMigrationRemote(
        batch: batch, sourceNeed: nil, destinationNeed: nil)
    }
    return DeepCPUTimerMigrationRemote(
      batch: batch,
      sourceNeed: deepRemoteComparatorNeed(clock: clock, lane: sourceLane, counter: counter),
      destinationNeed: deepRemoteComparatorNeed(
        clock: clock, lane: destinationLane, counter: counter))
  }

  /// Move one bounded batch, republish both lanes and reprogram the
  /// destination CPU's comparator before returning. The live or offline
  /// source CPU remains responsible for its own comparator transition.
  // Invariant: as `migrateTimersAndPublish`; hardware is destination hardware.
  @_semantics("tarwin.context.any")
  @unsafe public mutating func migrateTimersAndReplan<Hardware: DeepDeadlineTimerHardware>(
    from source: inout DeepThreadCPUTimerQueue,
    sourceLane: inout DeepTimerLane, sourceKey: DeepDeadlineKey,
    into destinationLane: inout DeepTimerLane, key destinationKey: DeepDeadlineKey,
    consumedCPUTime: UInt64?, at now: SystemTime,
    clock: SystemClocks, hardware: inout Hardware,
    output: UnsafeMutableBufferPointer<DeepCPUTimerMigrationEntry>
  ) -> DeepTimerReplanResult<DeepCPUTimerMigrationBatch> {
    let batch = unsafe migrateTimersAndPublish(
      from: &source, sourceLane: &sourceLane, sourceKey: sourceKey,
      into: &destinationLane, key: destinationKey,
      consumedCPUTime: consumedCPUTime, at: now, output: output)
    let update = destinationLane.replanComparator(clock: clock, hardware: &hardware)
    return DeepTimerReplanResult(mutation: batch, comparator: update)
  }


  /// Move one bounded batch while running on the source CPU, republish both
  /// accounting projections with the same consumption snapshot and repair
  /// the source comparator before returning. The source cannot keep a stale
  /// program for an exported CPU-time window while ownership, projection
  /// and hardware state are still serialized. Only source hardware is
  /// touched. The foreign destination owner receives exact kick evidence
  /// when movement occurred; validation failure remains nondestructive and
  /// carries no destination evidence, while the serialized source lane still
  /// repairs comparator state already proven by its unchanged center.
  // Invariant: as `migrateTimersAndPublish`; hardware is source hardware.
  @_semantics("tarwin.context.any")
  @unsafe public mutating func migrateTimersAndReplanSource<Hardware: DeepDeadlineTimerHardware>(
    from source: inout DeepThreadCPUTimerQueue,
    sourceLane: inout DeepTimerLane, sourceKey: DeepDeadlineKey,
    into destinationLane: inout DeepTimerLane, key destinationKey: DeepDeadlineKey,
    consumedCPUTime: UInt64?, at now: SystemTime,
    clock: SystemClocks, counter: UInt64, hardware: inout Hardware,
    output: UnsafeMutableBufferPointer<DeepCPUTimerMigrationEntry>
  ) -> DeepCPUTimerMigrationSourceReplan {
    let batch = unsafe migrateTimersAndPublish(
      from: &source, sourceLane: &sourceLane, sourceKey: sourceKey,
      into: &destinationLane, key: destinationKey,
      consumedCPUTime: consumedCPUTime, at: now, output: output)
    let update = sourceLane.replanComparator(clock: clock, hardware: &hardware)
    return DeepCPUTimerMigrationSourceReplan(
      batch: batch, comparator: update,
      destinationNeed: batch.moved == 0
        ? nil
        : deepRemoteComparatorNeed(clock: clock, lane: destinationLane, counter: counter))
  }

  /// Visit each live timer cookie exactly once in heap order. The ordering is
  /// audit evidence only, never a firing-order guarantee beyond heap order.
  @_semantics("tarwin.context.any")
  public func forEachActiveCookie(_ body: (UInt64) -> Void) {
    core.forEachActiveCookie(body)
  }

  // MARK: Foreign-CPU mutation forms

  /// Arm a one-shot ThreadCpu timer from a CPU other than the lane owner and
  /// produce the owner's kick evidence in the same serialized operation. The
  /// lane key is validated against this queue's identity before the queue is
  /// touched. After a successful
  /// arm the exact CPU-time checkpoint projection is published and the center
  /// root/comparator-belief evidence is sampled without an intervening lane
  /// mutation, so the publisher cannot forget or misorder the owner kick.
  /// This form never writes architectural comparator hardware.
  @_semantics("tarwin.context.any")
  public mutating func armAndRemoteNeed(
    into lane: inout DeepTimerLane, key: DeepDeadlineKey,
    deadline: UInt64, consumedCPUTime: UInt64, at now: SystemTime,
    clock: SystemClocks, counter: UInt64,
    tolerance: TimerTolerance, slack: UInt64? = nil, cookie: UInt64
  ) -> DeepTimerRemoteResult<TimerKey?> {
    guard core.registrationMatches(lane: lane, key: key),
      let armed = arm(
        deadline: deadline, consumedCPUTime: consumedCPUTime, at: now,
        tolerance: tolerance, slack: slack, cookie: cookie)
    else { return DeepTimerRemoteResult(mutation: nil, need: nil) }
    let published = lane.publishDeadlineSourceAndRemoteNeed(
      key, publication: publication(consumedCPUTime: consumedCPUTime, at: now),
      clock: clock, counter: counter)
    return DeepTimerRemoteResult(mutation: armed, need: published.need)
  }

  /// Arm a periodic ThreadCpu timer from a foreign CPU with exact phase and
  /// serialized post-projection kick evidence. The architectural comparator
  /// remains exclusively the lane owner's hardware.
  @_semantics("tarwin.context.any")
  public mutating func armPeriodicAndRemoteNeed(
    into lane: inout DeepTimerLane, key: DeepDeadlineKey,
    first: UInt64, period: UInt64, consumedCPUTime: UInt64, at now: SystemTime,
    clock: SystemClocks, counter: UInt64,
    tolerance: TimerTolerance, slack: UInt64? = nil, cookie: UInt64
  ) -> DeepTimerRemoteResult<TimerKey?> {
    guard core.registrationMatches(lane: lane, key: key),
      let armed = armPeriodic(
        first: first, period: period, consumedCPUTime: consumedCPUTime, at: now,
        tolerance: tolerance, slack: slack, cookie: cookie)
    else { return DeepTimerRemoteResult(mutation: nil, need: nil) }
    let published = lane.publishDeadlineSourceAndRemoteNeed(
      key, publication: publication(consumedCPUTime: consumedCPUTime, at: now),
      clock: clock, counter: counter)
    return DeepTimerRemoteResult(mutation: armed, need: published.need)
  }

  /// Rearm a live ThreadCpu timer from a foreign CPU and carry exact
  /// post-mutation kick evidence. Failure leaves the queue, projection and
  /// comparator-belief evidence unchanged.
  @_semantics("tarwin.context.any")
  public mutating func rearmAndRemoteNeed(
    into lane: inout DeepTimerLane, key: DeepDeadlineKey,
    _ timer: TimerKey, deadline: UInt64, consumedCPUTime: UInt64, at now: SystemTime,
    clock: SystemClocks, counter: UInt64,
    tolerance: TimerTolerance, slack: UInt64? = nil
  ) -> DeepTimerRemoteResult<Bool> {
    guard core.registrationMatches(lane: lane, key: key),
      rearm(
        timer, deadline: deadline, consumedCPUTime: consumedCPUTime, at: now,
        tolerance: tolerance, slack: slack)
    else { return DeepTimerRemoteResult(mutation: false, need: nil) }
    let published = lane.publishDeadlineSourceAndRemoteNeed(
      key, publication: publication(consumedCPUTime: consumedCPUTime, at: now),
      clock: clock, counter: counter)
    return DeepTimerRemoteResult(mutation: true, need: published.need)
  }

  /// Replace a live ThreadCpu arming with a periodic phase from a foreign CPU
  /// while keeping queue mutation, projection publication and owner-kick
  /// evidence in one serialized operation.
  @_semantics("tarwin.context.any")
  public mutating func rearmPeriodicAndRemoteNeed(
    into lane: inout DeepTimerLane, key: DeepDeadlineKey,
    _ timer: TimerKey, first: UInt64, period: UInt64,
    consumedCPUTime: UInt64, at now: SystemTime,
    clock: SystemClocks, counter: UInt64,
    tolerance: TimerTolerance, slack: UInt64? = nil
  ) -> DeepTimerRemoteResult<Bool> {
    guard core.registrationMatches(lane: lane, key: key),
      rearmPeriodic(
        timer, first: first, period: period, consumedCPUTime: consumedCPUTime,
        at: now, tolerance: tolerance, slack: slack)
    else { return DeepTimerRemoteResult(mutation: false, need: nil) }
    let published = lane.publishDeadlineSourceAndRemoteNeed(
      key, publication: publication(consumedCPUTime: consumedCPUTime, at: now),
      clock: clock, counter: counter)
    return DeepTimerRemoteResult(mutation: true, need: published.need)
  }

  /// Cancel a live ThreadCpu timer from a foreign CPU and publish the exact
  /// post-cancellation accounting projection before sampling kick evidence.
  /// Missing accounting evidence does not prevent cancellation: a remaining
  /// queue becomes explicit uncertainty and therefore correctly requires a
  /// kick even when no concrete compare exists.
  @_semantics("tarwin.context.any")
  public mutating func cancelAndRemoteNeed(
    into lane: inout DeepTimerLane, key: DeepDeadlineKey,
    _ timer: TimerKey, consumedCPUTime: UInt64?, at now: SystemTime,
    clock: SystemClocks, counter: UInt64
  ) -> DeepTimerRemoteResult<Bool> {
    guard core.registrationMatches(lane: lane, key: key), cancel(timer)
    else { return DeepTimerRemoteResult(mutation: false, need: nil) }
    let published = lane.publishDeadlineSourceAndRemoteNeed(
      key, publication: publication(consumedCPUTime: consumedCPUTime, at: now),
      clock: clock, counter: counter)
    return DeepTimerRemoteResult(mutation: true, need: published.need)
  }

  // MARK: Interrupt-safe forms
  //
  // The queue, its lane registration and the lane comparator are shared with
  // comparator interrupt service. Each form masks before mutation, accounting
  // conversion or draining begins and restores the exact caller token only
  // after publication and hardware programming complete. This is complete
  // same-CPU exclusion for the per-CPU lane; cross-CPU migration still
  // requires the source CPU to be offline or separately quiescent.

  @_semantics("tarwin.context.any")
  public mutating func armAndReplanInterrupts<Hardware: DeepDeadlineTimerHardware>(
    into lane: inout DeepTimerLane, key: DeepDeadlineKey,
    deadline: UInt64, consumedCPUTime: UInt64, at now: SystemTime,
    clock: SystemClocks, hardware: inout Hardware,
    tolerance: TimerTolerance, slack: UInt64? = nil, cookie: UInt64,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> DeepTimerReplanResult<TimerKey?> {
    let ticket = mask()
    defer { restore(ticket) }
    return armAndReplan(
      into: &lane, key: key, deadline: deadline,
      consumedCPUTime: consumedCPUTime, at: now, clock: clock,
      hardware: &hardware, tolerance: tolerance, slack: slack, cookie: cookie)
  }

  @_semantics("tarwin.context.any")
  public mutating func armPeriodicAndReplanInterrupts<Hardware: DeepDeadlineTimerHardware>(
    into lane: inout DeepTimerLane, key: DeepDeadlineKey,
    first: UInt64, period: UInt64, consumedCPUTime: UInt64, at now: SystemTime,
    clock: SystemClocks, hardware: inout Hardware,
    tolerance: TimerTolerance, slack: UInt64? = nil, cookie: UInt64,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> DeepTimerReplanResult<TimerKey?> {
    let ticket = mask()
    defer { restore(ticket) }
    return armPeriodicAndReplan(
      into: &lane, key: key, first: first, period: period,
      consumedCPUTime: consumedCPUTime, at: now, clock: clock,
      hardware: &hardware, tolerance: tolerance, slack: slack, cookie: cookie)
  }

  @_semantics("tarwin.context.any")
  public mutating func rearmAndReplanInterrupts<Hardware: DeepDeadlineTimerHardware>(
    into lane: inout DeepTimerLane, key: DeepDeadlineKey,
    _ timer: TimerKey, deadline: UInt64, consumedCPUTime: UInt64, at now: SystemTime,
    clock: SystemClocks, hardware: inout Hardware,
    tolerance: TimerTolerance, slack: UInt64? = nil,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> DeepTimerReplanResult<Bool> {
    let ticket = mask()
    defer { restore(ticket) }
    return rearmAndReplan(
      into: &lane, key: key, timer, deadline: deadline,
      consumedCPUTime: consumedCPUTime, at: now, clock: clock,
      hardware: &hardware, tolerance: tolerance, slack: slack)
  }

  @_semantics("tarwin.context.any")
  public mutating func rearmPeriodicAndReplanInterrupts<Hardware: DeepDeadlineTimerHardware>(
    into lane: inout DeepTimerLane, key: DeepDeadlineKey,
    _ timer: TimerKey, first: UInt64, period: UInt64,
    consumedCPUTime: UInt64, at now: SystemTime,
    clock: SystemClocks, hardware: inout Hardware,
    tolerance: TimerTolerance, slack: UInt64? = nil,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> DeepTimerReplanResult<Bool> {
    let ticket = mask()
    defer { restore(ticket) }
    return rearmPeriodicAndReplan(
      into: &lane, key: key, timer, first: first, period: period,
      consumedCPUTime: consumedCPUTime, at: now, clock: clock,
      hardware: &hardware, tolerance: tolerance, slack: slack)
  }

  @_semantics("tarwin.context.any")
  public mutating func cancelAndReplanInterrupts<Hardware: DeepDeadlineTimerHardware>(
    into lane: inout DeepTimerLane, key: DeepDeadlineKey,
    _ timer: TimerKey, consumedCPUTime: UInt64?, at now: SystemTime,
    clock: SystemClocks, hardware: inout Hardware,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> DeepTimerReplanResult<Bool> {
    let ticket = mask()
    defer { restore(ticket) }
    return cancelAndReplan(
      into: &lane, key: key, timer, consumedCPUTime: consumedCPUTime,
      at: now, clock: clock, hardware: &hardware)
  }

  @_semantics("tarwin.context.any")
  public func publishAccountingAndReplanInterrupts<Hardware: DeepDeadlineTimerHardware>(
    into lane: inout DeepTimerLane, key: DeepDeadlineKey,
    consumedCPUTime: UInt64?, at now: SystemTime,
    clock: SystemClocks, hardware: inout Hardware,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> DeepTimerReplanResult<Bool> {
    let ticket = mask()
    defer { restore(ticket) }
    return publishAccountingAndReplan(
      into: &lane, key: key, consumedCPUTime: consumedCPUTime,
      at: now, clock: clock, hardware: &hardware)
  }

  // Invariant: as `takeExpirationBatchAndReplan`.
  @_semantics("tarwin.context.any")
  @unsafe public mutating func takeExpirationBatchAndReplanInterrupts<Hardware: DeepDeadlineTimerHardware>(
    into lane: inout DeepTimerLane, key: DeepDeadlineKey,
    consumedCPUTime: UInt64?, at now: SystemTime,
    clock: SystemClocks, hardware: inout Hardware,
    output: UnsafeMutableBufferPointer<TimerExpiration>,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> DeepTimerReplanResult<Int?> {
    let ticket = mask()
    defer { restore(ticket) }
    return unsafe takeExpirationBatchAndReplan(
      into: &lane, key: key, consumedCPUTime: consumedCPUTime,
      at: now, clock: clock, hardware: &hardware, output: output)
  }

  // Invariant: as `migrateTimersAndReplan`.
  @_semantics("tarwin.context.any")
  @unsafe public mutating func migrateTimersAndReplanInterrupts<Hardware: DeepDeadlineTimerHardware>(
    from source: inout DeepThreadCPUTimerQueue,
    sourceLane: inout DeepTimerLane, sourceKey: DeepDeadlineKey,
    into destinationLane: inout DeepTimerLane, key destinationKey: DeepDeadlineKey,
    consumedCPUTime: UInt64?, at now: SystemTime,
    clock: SystemClocks, hardware: inout Hardware,
    output: UnsafeMutableBufferPointer<DeepCPUTimerMigrationEntry>,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> DeepTimerReplanResult<DeepCPUTimerMigrationBatch> {
    let ticket = mask()
    defer { restore(ticket) }
    return unsafe migrateTimersAndReplan(
      from: &source, sourceLane: &sourceLane, sourceKey: sourceKey,
      into: &destinationLane, key: destinationKey,
      consumedCPUTime: consumedCPUTime, at: now, clock: clock,
      hardware: &hardware, output: output)
  }


  /// Interrupt-safe form of `migrateTimersAndReplanSource`. The mask covers
  /// registration validation, ownership transfer, both accounting
  /// republications, the source comparator program and destination kick
  /// evidence. Masking is the same-CPU half of migration serialization only:
  /// the destination lane's owner is foreign and receives the returned kick.
  // Invariant: as `migrateTimersAndReplanSource`.
  @_semantics("tarwin.context.any")
  @unsafe public mutating func migrateTimersAndReplanSourceInterrupts<
    Hardware: DeepDeadlineTimerHardware
  >(
    from source: inout DeepThreadCPUTimerQueue,
    sourceLane: inout DeepTimerLane, sourceKey: DeepDeadlineKey,
    into destinationLane: inout DeepTimerLane, key destinationKey: DeepDeadlineKey,
    consumedCPUTime: UInt64?, at now: SystemTime,
    clock: SystemClocks, counter: UInt64, hardware: inout Hardware,
    output: UnsafeMutableBufferPointer<DeepCPUTimerMigrationEntry>,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> DeepCPUTimerMigrationSourceReplan {
    let ticket = mask()
    defer { restore(ticket) }
    return unsafe migrateTimersAndReplanSource(
      from: &source, sourceLane: &sourceLane, sourceKey: sourceKey,
      into: &destinationLane, key: destinationKey,
      consumedCPUTime: consumedCPUTime, at: now, clock: clock, counter: counter,
      hardware: &hardware, output: output)
  }
}

/// A fixed-storage queue of timers measured in one process's aggregate
/// consumed CPU nanoseconds. The queue is permanently bound to that nonzero
/// process clock identity. ProcessCpu timers never program a system-sleep
/// wake. Their Monotonic architectural retest is computed from one serialized
/// accounting sample containing both aggregate consumption and active
/// consumer concurrency; delivery still retests consumed CPU time itself. A
/// lane registration publishes this queue only when the registration token is
/// the queue's own nonzero construction identity.
@safe
public struct DeepProcessCPUTimerQueue: ~Copyable {
  private var core: DeepCPUTimerQueueCore
  public let process: UInt64

  /// Construct over pinned exclusive backing. `identity` is nonzero and is
  /// fresh whenever the backing is reinitialized; `process` is the measured
  /// nonzero process clock identity.
  // Invariant: as `DeepCPUTimerQueueCore.init`.
  @_semantics("tarwin.context.any")
  @unsafe public init?(
    storage: UnsafeMutableBufferPointer<TimerSlot>, identity: UInt64, process: UInt64
  ) {
    guard process != 0,
      let core = unsafe DeepCPUTimerQueueCore(
        storage: storage, identity: identity, domain: .processCpu,
        binding: .process(process))
    else { return nil }
    self.core = consume core
    self.process = process
  }

  @_semantics("tarwin.context.any")
  public var count: Int { core.count }

  /// The nonzero construction identity of this exact queue. Projection and
  /// ownership-transfer compositions use it as positive evidence that the
  /// queue they publish or move is the queue their lane registration names.
  @_semantics("tarwin.context.any")
  public var queueIdentity: UInt64 { core.queueIdentity }

  /// Whether this queue can accept the complete live occupancy of `source`
  /// for CPU offline before any destructive export begins. The underlying
  /// queue evidence includes the same measured process clock, free slots and
  /// generation space. CPU-time queues never accept wake sources, so wake
  /// capability is not separate evidence here.
  @_semantics("tarwin.context.any")
  public func canAcceptAllTimersForCPUOffline(
    from source: borrowing DeepProcessCPUTimerQueue
  ) -> Bool {
    core.canAcceptAllTimersForCPUOffline(from: source.core)
  }

  @_semantics("tarwin.context.any")
  private func sampled(_ nanoseconds: UInt64, at now: SystemTime) -> SystemTime {
    now.withCPUTime(process: nanoseconds)
  }

  /// Convert the queue checkpoint through one consistent process accounting
  /// sample. Missing evidence is uncertainty; a zero-consumer sample is a
  /// stopped clock and publishes no future architectural wake, while an
  /// already-crossed checkpoint remains immediate evidence through the
  /// shared conversion.
  @_semantics("tarwin.context.any")
  public func publication(
    sample: ProcessCPUAccountingSample?, at now: SystemTime
  ) -> DeepDeadlinePublication {
    deepProcessCPUAccountingPublication(queue: core.timers, sample: sample, at: now)
  }

  @_semantics("tarwin.context.any")
  @discardableResult
  public func publishAccounting(
    into lane: inout DeepTimerLane, key: DeepDeadlineKey,
    sample: ProcessCPUAccountingSample?, at now: SystemTime
  ) -> Bool {
    guard core.registrationMatches(lane: lane, key: key) else { return false }
    return lane.publishDeadlineSource(
      key, publication: publication(sample: sample, at: now))
  }

  @_semantics("tarwin.context.any")
  public func publishAccountingAndReplan<Hardware: DeepDeadlineTimerHardware>(
    into lane: inout DeepTimerLane, key: DeepDeadlineKey,
    sample: ProcessCPUAccountingSample?, at now: SystemTime,
    clock: SystemClocks, hardware: inout Hardware
  ) -> DeepTimerReplanResult<Bool> {
    guard core.registrationMatches(lane: lane, key: key) else {
      return DeepTimerReplanResult(mutation: false, comparator: nil)
    }
    let replanned = lane.publishDeadlineSourceAndReplan(
      key, publication: publication(sample: sample, at: now),
      clock: clock, hardware: &hardware)
    return DeepTimerReplanResult(
      mutation: replanned.mutation, comparator: replanned.comparator)
  }

  @_semantics("tarwin.context.any")
  public mutating func arm(
    deadline: UInt64, sample: ProcessCPUAccountingSample, at now: SystemTime,
    tolerance: TimerTolerance, slack: UInt64? = nil, cookie: UInt64
  ) -> TimerKey? {
    core.arm(
      deadline: deadline, at: sampled(sample.nanoseconds, at: now),
      tolerance: tolerance, slack: slack, cookie: cookie)
  }

  @_semantics("tarwin.context.any")
  public mutating func armPeriodic(
    first: UInt64, period: UInt64, sample: ProcessCPUAccountingSample,
    at now: SystemTime, tolerance: TimerTolerance, slack: UInt64? = nil,
    cookie: UInt64
  ) -> TimerKey? {
    core.armPeriodic(
      first: first, period: period, at: sampled(sample.nanoseconds, at: now),
      tolerance: tolerance, slack: slack, cookie: cookie)
  }

  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func rearm(
    _ key: TimerKey, deadline: UInt64, sample: ProcessCPUAccountingSample,
    at now: SystemTime, tolerance: TimerTolerance, slack: UInt64? = nil
  ) -> Bool {
    core.rearm(
      key, deadline: deadline, at: sampled(sample.nanoseconds, at: now),
      tolerance: tolerance, slack: slack)
  }

  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func rearmPeriodic(
    _ key: TimerKey, first: UInt64, period: UInt64,
    sample: ProcessCPUAccountingSample, at now: SystemTime,
    tolerance: TimerTolerance, slack: UInt64? = nil
  ) -> Bool {
    core.rearmPeriodic(
      key, first: first, period: period, at: sampled(sample.nanoseconds, at: now),
      tolerance: tolerance, slack: slack)
  }

  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func cancel(_ key: TimerKey) -> Bool {
    core.cancel(key)
  }

  @_semantics("tarwin.context.any")
  public mutating func armAndReplan<Hardware: DeepDeadlineTimerHardware>(
    into lane: inout DeepTimerLane, key: DeepDeadlineKey,
    deadline: UInt64, sample: ProcessCPUAccountingSample, at now: SystemTime,
    clock: SystemClocks, hardware: inout Hardware,
    tolerance: TimerTolerance, slack: UInt64? = nil, cookie: UInt64
  ) -> DeepTimerReplanResult<TimerKey?> {
    guard core.registrationMatches(lane: lane, key: key),
      let armed = arm(
        deadline: deadline, sample: sample, at: now,
        tolerance: tolerance, slack: slack, cookie: cookie)
    else { return DeepTimerReplanResult(mutation: nil, comparator: nil) }
    let replanned = lane.publishDeadlineSourceAndReplan(
      key, publication: publication(sample: sample, at: now),
      clock: clock, hardware: &hardware)
    return DeepTimerReplanResult(mutation: armed, comparator: replanned.comparator)
  }

  @_semantics("tarwin.context.any")
  public mutating func armPeriodicAndReplan<Hardware: DeepDeadlineTimerHardware>(
    into lane: inout DeepTimerLane, key: DeepDeadlineKey,
    first: UInt64, period: UInt64, sample: ProcessCPUAccountingSample,
    at now: SystemTime, clock: SystemClocks, hardware: inout Hardware,
    tolerance: TimerTolerance, slack: UInt64? = nil, cookie: UInt64
  ) -> DeepTimerReplanResult<TimerKey?> {
    guard core.registrationMatches(lane: lane, key: key),
      let armed = armPeriodic(
        first: first, period: period, sample: sample, at: now,
        tolerance: tolerance, slack: slack, cookie: cookie)
    else { return DeepTimerReplanResult(mutation: nil, comparator: nil) }
    let replanned = lane.publishDeadlineSourceAndReplan(
      key, publication: publication(sample: sample, at: now),
      clock: clock, hardware: &hardware)
    return DeepTimerReplanResult(mutation: armed, comparator: replanned.comparator)
  }

  @_semantics("tarwin.context.any")
  public mutating func rearmAndReplan<Hardware: DeepDeadlineTimerHardware>(
    into lane: inout DeepTimerLane, key: DeepDeadlineKey,
    _ timer: TimerKey, deadline: UInt64, sample: ProcessCPUAccountingSample,
    at now: SystemTime, clock: SystemClocks, hardware: inout Hardware,
    tolerance: TimerTolerance, slack: UInt64? = nil
  ) -> DeepTimerReplanResult<Bool> {
    guard core.registrationMatches(lane: lane, key: key),
      rearm(
        timer, deadline: deadline, sample: sample, at: now,
        tolerance: tolerance, slack: slack)
    else { return DeepTimerReplanResult(mutation: false, comparator: nil) }
    let replanned = lane.publishDeadlineSourceAndReplan(
      key, publication: publication(sample: sample, at: now),
      clock: clock, hardware: &hardware)
    return DeepTimerReplanResult(mutation: true, comparator: replanned.comparator)
  }

  @_semantics("tarwin.context.any")
  public mutating func rearmPeriodicAndReplan<Hardware: DeepDeadlineTimerHardware>(
    into lane: inout DeepTimerLane, key: DeepDeadlineKey,
    _ timer: TimerKey, first: UInt64, period: UInt64,
    sample: ProcessCPUAccountingSample, at now: SystemTime,
    clock: SystemClocks, hardware: inout Hardware,
    tolerance: TimerTolerance, slack: UInt64? = nil
  ) -> DeepTimerReplanResult<Bool> {
    guard core.registrationMatches(lane: lane, key: key),
      rearmPeriodic(
        timer, first: first, period: period, sample: sample, at: now,
        tolerance: tolerance, slack: slack)
    else { return DeepTimerReplanResult(mutation: false, comparator: nil) }
    let replanned = lane.publishDeadlineSourceAndReplan(
      key, publication: publication(sample: sample, at: now),
      clock: clock, hardware: &hardware)
    return DeepTimerReplanResult(mutation: true, comparator: replanned.comparator)
  }

  @_semantics("tarwin.context.any")
  public mutating func cancelAndReplan<Hardware: DeepDeadlineTimerHardware>(
    into lane: inout DeepTimerLane, key: DeepDeadlineKey,
    _ timer: TimerKey, sample: ProcessCPUAccountingSample?, at now: SystemTime,
    clock: SystemClocks, hardware: inout Hardware
  ) -> DeepTimerReplanResult<Bool> {
    guard core.registrationMatches(lane: lane, key: key), cancel(timer)
    else { return DeepTimerReplanResult(mutation: false, comparator: nil) }
    let replanned = lane.publishDeadlineSourceAndReplan(
      key, publication: publication(sample: sample, at: now),
      clock: clock, hardware: &hardware)
    return DeepTimerReplanResult(mutation: true, comparator: replanned.comparator)
  }

  // Invariant: as `DeepCPUTimerQueueCore.takeExpirationBatch`.
  @_semantics("tarwin.context.any")
  @unsafe public mutating func takeExpirationBatch(
    sample: ProcessCPUAccountingSample, at now: SystemTime,
    into output: UnsafeMutableBufferPointer<TimerExpiration>
  ) -> Int {
    unsafe core.takeExpirationBatch(
      at: sampled(sample.nanoseconds, at: now), into: output)
  }

  /// Drain one bounded batch and republish through the lane. A zero-consumer
  /// sample still drains deadlines already crossed in the process CPU clock;
  /// the zero-consumer rule only prevents a future architectural wake.
  /// Publication is rewritten even when nothing drains because the aggregate
  /// consumption/concurrency conversion may have changed.
  // Invariant: as `takeExpirationBatch`.
  @_semantics("tarwin.context.any")
  @unsafe public mutating func takeExpirationBatchAndPublish(
    into lane: inout DeepTimerLane, key: DeepDeadlineKey,
    sample: ProcessCPUAccountingSample?, at now: SystemTime,
    output: UnsafeMutableBufferPointer<TimerExpiration>
  ) -> Int? {
    guard core.registrationMatches(lane: lane, key: key) else { return nil }
    let drained = sample.map {
      unsafe takeExpirationBatch(sample: $0, at: now, into: output)
    } ?? 0
    _ = publishAccounting(into: &lane, key: key, sample: sample, at: now)
    return drained
  }

  // Invariant: as `takeExpirationBatch`.
  @_semantics("tarwin.context.any")
  @unsafe public mutating func takeExpirationBatchAndReplan<Hardware: DeepDeadlineTimerHardware>(
    into lane: inout DeepTimerLane, key: DeepDeadlineKey,
    sample: ProcessCPUAccountingSample?, at now: SystemTime,
    clock: SystemClocks, hardware: inout Hardware,
    output: UnsafeMutableBufferPointer<TimerExpiration>
  ) -> DeepTimerReplanResult<Int?> {
    guard core.registrationMatches(lane: lane, key: key) else {
      return DeepTimerReplanResult(mutation: nil, comparator: nil)
    }
    let drained = sample.map {
      unsafe takeExpirationBatch(sample: $0, at: now, into: output)
    } ?? 0
    let replanned = lane.publishDeadlineSourceAndReplan(
      key, publication: publication(sample: sample, at: now),
      clock: clock, hardware: &hardware)
    return DeepTimerReplanResult(mutation: drained, comparator: replanned.comparator)
  }

  // Invariant: as `DeepCPUTimerQueueCore.migrateTimers`.
  @_semantics("tarwin.context.any")
  @unsafe public mutating func migrateTimers(
    from source: inout DeepProcessCPUTimerQueue,
    into output: UnsafeMutableBufferPointer<DeepCPUTimerMigrationEntry>
  ) -> DeepCPUTimerMigrationBatch {
    unsafe core.migrateTimers(from: &source.core, into: output)
  }

  // Invariant: as the ThreadCpu migration composition.
  @_semantics("tarwin.context.any")
  @unsafe public mutating func migrateTimersAndPublish(
    from source: inout DeepProcessCPUTimerQueue,
    sourceLane: inout DeepTimerLane, sourceKey: DeepDeadlineKey,
    into destinationLane: inout DeepTimerLane, key destinationKey: DeepDeadlineKey,
    sample: ProcessCPUAccountingSample?, at now: SystemTime,
    output: UnsafeMutableBufferPointer<DeepCPUTimerMigrationEntry>
  ) -> DeepCPUTimerMigrationBatch {
    guard sourceLane.deadlineSourceDomain(sourceKey) == .monotonic,
      destinationLane.deadlineSourceDomain(destinationKey) == .monotonic,
      sourceLane.deadlineSourceToken(sourceKey) == source.queueIdentity,
      destinationLane.deadlineSourceToken(destinationKey) == queueIdentity
    else {
      return DeepCPUTimerMigrationBatch(moved: 0, remaining: source.count, refused: true)
    }
    let batch = unsafe migrateTimers(from: &source, into: output)
    if batch.moved != 0 {
      _ = source.publishAccounting(
        into: &sourceLane, key: sourceKey, sample: sample, at: now)
      _ = publishAccounting(
        into: &destinationLane, key: destinationKey, sample: sample, at: now)
    }
    return batch
  }

  /// Move one bounded ProcessCpu migration batch from a foreign CPU and carry
  /// exact post-migration comparator evidence for both lane owners. The one
  /// supplied accounting sample is used for both source and destination
  /// projections, preserving consumed nanoseconds and active-consumer
  /// concurrency as one coherent instant before either kick decision is made.
  /// Architectural comparator hardware remains owner-local.
  // Invariant: as `migrateTimersAndPublish`; both lanes are serialized
  // together for the whole operation.
  @_semantics("tarwin.context.any")
  @unsafe public mutating func migrateTimersAndRemoteNeed(
    from source: inout DeepProcessCPUTimerQueue,
    sourceLane: inout DeepTimerLane, sourceKey: DeepDeadlineKey,
    into destinationLane: inout DeepTimerLane, key destinationKey: DeepDeadlineKey,
    sample: ProcessCPUAccountingSample?, at now: SystemTime,
    clock: SystemClocks, counter: UInt64,
    output: UnsafeMutableBufferPointer<DeepCPUTimerMigrationEntry>
  ) -> DeepCPUTimerMigrationRemote {
    let batch = unsafe migrateTimersAndPublish(
      from: &source, sourceLane: &sourceLane, sourceKey: sourceKey,
      into: &destinationLane, key: destinationKey,
      sample: sample, at: now, output: output)
    guard batch.moved != 0 else {
      return DeepCPUTimerMigrationRemote(
        batch: batch, sourceNeed: nil, destinationNeed: nil)
    }
    return DeepCPUTimerMigrationRemote(
      batch: batch,
      sourceNeed: deepRemoteComparatorNeed(clock: clock, lane: sourceLane, counter: counter),
      destinationNeed: deepRemoteComparatorNeed(
        clock: clock, lane: destinationLane, counter: counter))
  }

  // Invariant: as `migrateTimersAndPublish`; hardware is destination hardware.
  @_semantics("tarwin.context.any")
  @unsafe public mutating func migrateTimersAndReplan<Hardware: DeepDeadlineTimerHardware>(
    from source: inout DeepProcessCPUTimerQueue,
    sourceLane: inout DeepTimerLane, sourceKey: DeepDeadlineKey,
    into destinationLane: inout DeepTimerLane, key destinationKey: DeepDeadlineKey,
    sample: ProcessCPUAccountingSample?, at now: SystemTime,
    clock: SystemClocks, hardware: inout Hardware,
    output: UnsafeMutableBufferPointer<DeepCPUTimerMigrationEntry>
  ) -> DeepTimerReplanResult<DeepCPUTimerMigrationBatch> {
    let batch = unsafe migrateTimersAndPublish(
      from: &source, sourceLane: &sourceLane, sourceKey: sourceKey,
      into: &destinationLane, key: destinationKey,
      sample: sample, at: now, output: output)
    let update = destinationLane.replanComparator(clock: clock, hardware: &hardware)
    return DeepTimerReplanResult(mutation: batch, comparator: update)
  }


  /// Move one bounded batch while running on the source CPU, republish both
  /// accounting projections with the same process sample and repair the
  /// source comparator before returning. Aggregate consumption and
  /// active-consumer concurrency remain one coherent instant across queue
  /// migration, source hardware repair and destination kick evidence. Only
  /// source hardware is touched. Validation failure is nondestructive and
  /// carries no destination evidence, while the serialized source lane still
  /// repairs comparator state already proven by its unchanged center.
  // Invariant: as `migrateTimersAndPublish`; hardware is source hardware.
  @_semantics("tarwin.context.any")
  @unsafe public mutating func migrateTimersAndReplanSource<Hardware: DeepDeadlineTimerHardware>(
    from source: inout DeepProcessCPUTimerQueue,
    sourceLane: inout DeepTimerLane, sourceKey: DeepDeadlineKey,
    into destinationLane: inout DeepTimerLane, key destinationKey: DeepDeadlineKey,
    sample: ProcessCPUAccountingSample?, at now: SystemTime,
    clock: SystemClocks, counter: UInt64, hardware: inout Hardware,
    output: UnsafeMutableBufferPointer<DeepCPUTimerMigrationEntry>
  ) -> DeepCPUTimerMigrationSourceReplan {
    let batch = unsafe migrateTimersAndPublish(
      from: &source, sourceLane: &sourceLane, sourceKey: sourceKey,
      into: &destinationLane, key: destinationKey,
      sample: sample, at: now, output: output)
    let update = sourceLane.replanComparator(clock: clock, hardware: &hardware)
    return DeepCPUTimerMigrationSourceReplan(
      batch: batch, comparator: update,
      destinationNeed: batch.moved == 0
        ? nil
        : deepRemoteComparatorNeed(clock: clock, lane: destinationLane, counter: counter))
  }

  @_semantics("tarwin.context.any")
  public func forEachActiveCookie(_ body: (UInt64) -> Void) {
    core.forEachActiveCookie(body)
  }

  // MARK: Foreign-CPU mutation forms

  /// Arm a one-shot ProcessCpu timer from a CPU other than the lane owner and
  /// produce exact owner-kick evidence in the same serialized operation. The
  /// accounting sample supplies both aggregate consumption and active-consumer
  /// concurrency for the arming and projection, so the foreign publisher cannot
  /// divide one instant's consumed time by another instant's consumer count.
  /// Architectural comparator hardware remains exclusive to the lane owner.
  @_semantics("tarwin.context.any")
  public mutating func armAndRemoteNeed(
    into lane: inout DeepTimerLane, key: DeepDeadlineKey,
    deadline: UInt64, sample: ProcessCPUAccountingSample, at now: SystemTime,
    clock: SystemClocks, counter: UInt64,
    tolerance: TimerTolerance, slack: UInt64? = nil, cookie: UInt64
  ) -> DeepTimerRemoteResult<TimerKey?> {
    guard core.registrationMatches(lane: lane, key: key),
      let armed = arm(
        deadline: deadline, sample: sample, at: now,
        tolerance: tolerance, slack: slack, cookie: cookie)
    else { return DeepTimerRemoteResult(mutation: nil, need: nil) }
    let published = lane.publishDeadlineSourceAndRemoteNeed(
      key, publication: publication(sample: sample, at: now),
      clock: clock, counter: counter)
    return DeepTimerRemoteResult(mutation: armed, need: published.need)
  }

  /// Arm a periodic ProcessCpu timer from a foreign CPU with exact CPU-time
  /// phase, projection publication and owner-kick evidence serialized together.
  @_semantics("tarwin.context.any")
  public mutating func armPeriodicAndRemoteNeed(
    into lane: inout DeepTimerLane, key: DeepDeadlineKey,
    first: UInt64, period: UInt64, sample: ProcessCPUAccountingSample,
    at now: SystemTime, clock: SystemClocks, counter: UInt64,
    tolerance: TimerTolerance, slack: UInt64? = nil, cookie: UInt64
  ) -> DeepTimerRemoteResult<TimerKey?> {
    guard core.registrationMatches(lane: lane, key: key),
      let armed = armPeriodic(
        first: first, period: period, sample: sample, at: now,
        tolerance: tolerance, slack: slack, cookie: cookie)
    else { return DeepTimerRemoteResult(mutation: nil, need: nil) }
    let published = lane.publishDeadlineSourceAndRemoteNeed(
      key, publication: publication(sample: sample, at: now),
      clock: clock, counter: counter)
    return DeepTimerRemoteResult(mutation: armed, need: published.need)
  }

  /// Rearm a live ProcessCpu timer from a foreign CPU and carry exact
  /// post-mutation kick evidence. Mutation failure leaves the existing queue
  /// and published projection unchanged.
  @_semantics("tarwin.context.any")
  public mutating func rearmAndRemoteNeed(
    into lane: inout DeepTimerLane, key: DeepDeadlineKey,
    _ timer: TimerKey, deadline: UInt64, sample: ProcessCPUAccountingSample,
    at now: SystemTime, clock: SystemClocks, counter: UInt64,
    tolerance: TimerTolerance, slack: UInt64? = nil
  ) -> DeepTimerRemoteResult<Bool> {
    guard core.registrationMatches(lane: lane, key: key),
      rearm(
        timer, deadline: deadline, sample: sample, at: now,
        tolerance: tolerance, slack: slack)
    else { return DeepTimerRemoteResult(mutation: false, need: nil) }
    let published = lane.publishDeadlineSourceAndRemoteNeed(
      key, publication: publication(sample: sample, at: now),
      clock: clock, counter: counter)
    return DeepTimerRemoteResult(mutation: true, need: published.need)
  }

  /// Replace a live ProcessCpu arming with a periodic phase from a foreign CPU
  /// without splitting queue mutation, accounting projection and owner-kick
  /// evidence into separately ordered operations.
  @_semantics("tarwin.context.any")
  public mutating func rearmPeriodicAndRemoteNeed(
    into lane: inout DeepTimerLane, key: DeepDeadlineKey,
    _ timer: TimerKey, first: UInt64, period: UInt64,
    sample: ProcessCPUAccountingSample, at now: SystemTime,
    clock: SystemClocks, counter: UInt64,
    tolerance: TimerTolerance, slack: UInt64? = nil
  ) -> DeepTimerRemoteResult<Bool> {
    guard core.registrationMatches(lane: lane, key: key),
      rearmPeriodic(
        timer, first: first, period: period, sample: sample, at: now,
        tolerance: tolerance, slack: slack)
    else { return DeepTimerRemoteResult(mutation: false, need: nil) }
    let published = lane.publishDeadlineSourceAndRemoteNeed(
      key, publication: publication(sample: sample, at: now),
      clock: clock, counter: counter)
    return DeepTimerRemoteResult(mutation: true, need: published.need)
  }

  /// Cancel a live ProcessCpu timer from a foreign CPU and publish the exact
  /// post-cancellation accounting projection before sampling owner-kick
  /// evidence. A zero-consumer or missing sample is deliberate uncertainty or
  /// stopped-clock evidence for any remaining queue, never a reason to retain
  /// a stale concrete compare.
  @_semantics("tarwin.context.any")
  public mutating func cancelAndRemoteNeed(
    into lane: inout DeepTimerLane, key: DeepDeadlineKey,
    _ timer: TimerKey, sample: ProcessCPUAccountingSample?, at now: SystemTime,
    clock: SystemClocks, counter: UInt64
  ) -> DeepTimerRemoteResult<Bool> {
    guard core.registrationMatches(lane: lane, key: key), cancel(timer)
    else { return DeepTimerRemoteResult(mutation: false, need: nil) }
    let published = lane.publishDeadlineSourceAndRemoteNeed(
      key, publication: publication(sample: sample, at: now),
      clock: clock, counter: counter)
    return DeepTimerRemoteResult(mutation: true, need: published.need)
  }

  // MARK: Interrupt-safe forms

  @_semantics("tarwin.context.any")
  public mutating func armAndReplanInterrupts<Hardware: DeepDeadlineTimerHardware>(
    into lane: inout DeepTimerLane, key: DeepDeadlineKey,
    deadline: UInt64, sample: ProcessCPUAccountingSample, at now: SystemTime,
    clock: SystemClocks, hardware: inout Hardware,
    tolerance: TimerTolerance, slack: UInt64? = nil, cookie: UInt64,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> DeepTimerReplanResult<TimerKey?> {
    let ticket = mask()
    defer { restore(ticket) }
    return armAndReplan(
      into: &lane, key: key, deadline: deadline, sample: sample,
      at: now, clock: clock, hardware: &hardware,
      tolerance: tolerance, slack: slack, cookie: cookie)
  }

  @_semantics("tarwin.context.any")
  public mutating func armPeriodicAndReplanInterrupts<Hardware: DeepDeadlineTimerHardware>(
    into lane: inout DeepTimerLane, key: DeepDeadlineKey,
    first: UInt64, period: UInt64, sample: ProcessCPUAccountingSample,
    at now: SystemTime, clock: SystemClocks, hardware: inout Hardware,
    tolerance: TimerTolerance, slack: UInt64? = nil, cookie: UInt64,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> DeepTimerReplanResult<TimerKey?> {
    let ticket = mask()
    defer { restore(ticket) }
    return armPeriodicAndReplan(
      into: &lane, key: key, first: first, period: period, sample: sample,
      at: now, clock: clock, hardware: &hardware,
      tolerance: tolerance, slack: slack, cookie: cookie)
  }

  @_semantics("tarwin.context.any")
  public mutating func rearmAndReplanInterrupts<Hardware: DeepDeadlineTimerHardware>(
    into lane: inout DeepTimerLane, key: DeepDeadlineKey,
    _ timer: TimerKey, deadline: UInt64, sample: ProcessCPUAccountingSample,
    at now: SystemTime, clock: SystemClocks, hardware: inout Hardware,
    tolerance: TimerTolerance, slack: UInt64? = nil,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> DeepTimerReplanResult<Bool> {
    let ticket = mask()
    defer { restore(ticket) }
    return rearmAndReplan(
      into: &lane, key: key, timer, deadline: deadline, sample: sample,
      at: now, clock: clock, hardware: &hardware,
      tolerance: tolerance, slack: slack)
  }

  @_semantics("tarwin.context.any")
  public mutating func rearmPeriodicAndReplanInterrupts<Hardware: DeepDeadlineTimerHardware>(
    into lane: inout DeepTimerLane, key: DeepDeadlineKey,
    _ timer: TimerKey, first: UInt64, period: UInt64,
    sample: ProcessCPUAccountingSample, at now: SystemTime,
    clock: SystemClocks, hardware: inout Hardware,
    tolerance: TimerTolerance, slack: UInt64? = nil,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> DeepTimerReplanResult<Bool> {
    let ticket = mask()
    defer { restore(ticket) }
    return rearmPeriodicAndReplan(
      into: &lane, key: key, timer, first: first, period: period,
      sample: sample, at: now, clock: clock, hardware: &hardware,
      tolerance: tolerance, slack: slack)
  }

  @_semantics("tarwin.context.any")
  public mutating func cancelAndReplanInterrupts<Hardware: DeepDeadlineTimerHardware>(
    into lane: inout DeepTimerLane, key: DeepDeadlineKey,
    _ timer: TimerKey, sample: ProcessCPUAccountingSample?, at now: SystemTime,
    clock: SystemClocks, hardware: inout Hardware,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> DeepTimerReplanResult<Bool> {
    let ticket = mask()
    defer { restore(ticket) }
    return cancelAndReplan(
      into: &lane, key: key, timer, sample: sample,
      at: now, clock: clock, hardware: &hardware)
  }

  @_semantics("tarwin.context.any")
  public func publishAccountingAndReplanInterrupts<Hardware: DeepDeadlineTimerHardware>(
    into lane: inout DeepTimerLane, key: DeepDeadlineKey,
    sample: ProcessCPUAccountingSample?, at now: SystemTime,
    clock: SystemClocks, hardware: inout Hardware,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> DeepTimerReplanResult<Bool> {
    let ticket = mask()
    defer { restore(ticket) }
    return publishAccountingAndReplan(
      into: &lane, key: key, sample: sample,
      at: now, clock: clock, hardware: &hardware)
  }

  // Invariant: as `takeExpirationBatchAndReplan`.
  @_semantics("tarwin.context.any")
  @unsafe public mutating func takeExpirationBatchAndReplanInterrupts<Hardware: DeepDeadlineTimerHardware>(
    into lane: inout DeepTimerLane, key: DeepDeadlineKey,
    sample: ProcessCPUAccountingSample?, at now: SystemTime,
    clock: SystemClocks, hardware: inout Hardware,
    output: UnsafeMutableBufferPointer<TimerExpiration>,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> DeepTimerReplanResult<Int?> {
    let ticket = mask()
    defer { restore(ticket) }
    return unsafe takeExpirationBatchAndReplan(
      into: &lane, key: key, sample: sample,
      at: now, clock: clock, hardware: &hardware, output: output)
  }

  // Invariant: as `migrateTimersAndReplan`.
  @_semantics("tarwin.context.any")
  @unsafe public mutating func migrateTimersAndReplanInterrupts<Hardware: DeepDeadlineTimerHardware>(
    from source: inout DeepProcessCPUTimerQueue,
    sourceLane: inout DeepTimerLane, sourceKey: DeepDeadlineKey,
    into destinationLane: inout DeepTimerLane, key destinationKey: DeepDeadlineKey,
    sample: ProcessCPUAccountingSample?, at now: SystemTime,
    clock: SystemClocks, hardware: inout Hardware,
    output: UnsafeMutableBufferPointer<DeepCPUTimerMigrationEntry>,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> DeepTimerReplanResult<DeepCPUTimerMigrationBatch> {
    let ticket = mask()
    defer { restore(ticket) }
    return unsafe migrateTimersAndReplan(
      from: &source, sourceLane: &sourceLane, sourceKey: sourceKey,
      into: &destinationLane, key: destinationKey,
      sample: sample, at: now, clock: clock,
      hardware: &hardware, output: output)
  }


  /// Interrupt-safe form of `migrateTimersAndReplanSource`. The mask covers
  /// registration validation, ownership transfer, both accounting
  /// republications, the source comparator program and destination kick
  /// evidence. Masking is the same-CPU half of migration serialization only:
  /// the destination lane's owner is foreign and receives the returned kick.
  // Invariant: as `migrateTimersAndReplanSource`.
  @_semantics("tarwin.context.any")
  @unsafe public mutating func migrateTimersAndReplanSourceInterrupts<
    Hardware: DeepDeadlineTimerHardware
  >(
    from source: inout DeepProcessCPUTimerQueue,
    sourceLane: inout DeepTimerLane, sourceKey: DeepDeadlineKey,
    into destinationLane: inout DeepTimerLane, key destinationKey: DeepDeadlineKey,
    sample: ProcessCPUAccountingSample?, at now: SystemTime,
    clock: SystemClocks, counter: UInt64, hardware: inout Hardware,
    output: UnsafeMutableBufferPointer<DeepCPUTimerMigrationEntry>,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> DeepCPUTimerMigrationSourceReplan {
    let ticket = mask()
    defer { restore(ticket) }
    return unsafe migrateTimersAndReplanSource(
      from: &source, sourceLane: &sourceLane, sourceKey: sourceKey,
      into: &destinationLane, key: destinationKey,
      sample: sample, at: now, clock: clock, counter: counter,
      hardware: &hardware, output: output)
  }
}
