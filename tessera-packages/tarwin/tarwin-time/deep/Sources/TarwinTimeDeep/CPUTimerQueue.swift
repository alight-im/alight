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
/// the consumed CPU clock itself.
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
  /// live Monotonic registration owned by the CPU-time accounting subsystem.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func publishAccounting(
    into lane: inout DeepTimerLane, key: DeepDeadlineKey,
    consumedCPUTime: UInt64?, at now: SystemTime
  ) -> Bool {
    guard lane.deadlineSourceDomain(key) == .monotonic else { return false }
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
    guard lane.deadlineSourceDomain(key) == .monotonic else {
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
  /// validated before the queue is touched; a wrong or stale key fails closed
  /// with neither queue nor hardware state mutated.
  @_semantics("tarwin.context.any")
  public mutating func armAndReplan<Hardware: DeepDeadlineTimerHardware>(
    into lane: inout DeepTimerLane, key: DeepDeadlineKey,
    deadline: UInt64, consumedCPUTime: UInt64, at now: SystemTime,
    clock: SystemClocks, hardware: inout Hardware,
    tolerance: TimerTolerance, slack: UInt64? = nil, cookie: UInt64
  ) -> DeepTimerReplanResult<TimerKey?> {
    guard lane.deadlineSourceDomain(key) == .monotonic,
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
    guard lane.deadlineSourceDomain(key) == .monotonic,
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
    guard lane.deadlineSourceDomain(key) == .monotonic,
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
    guard lane.deadlineSourceDomain(key) == .monotonic,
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
    guard lane.deadlineSourceDomain(key) == .monotonic, cancel(timer)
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
  /// Nil means `key` is not a live Monotonic registration; nothing is drained
  /// in that fail-closed case.
  // Invariant: as `takeExpirationBatch`.
  @_semantics("tarwin.context.any")
  @unsafe public mutating func takeExpirationBatchAndPublish(
    into lane: inout DeepTimerLane, key: DeepDeadlineKey,
    consumedCPUTime: UInt64?, at now: SystemTime,
    output: UnsafeMutableBufferPointer<TimerExpiration>
  ) -> Int? {
    guard lane.deadlineSourceDomain(key) == .monotonic else { return nil }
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
    guard lane.deadlineSourceDomain(key) == .monotonic else {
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
  /// the first destructive export.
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
      destinationLane.deadlineSourceDomain(destinationKey) == .monotonic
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

  /// Visit each live timer cookie exactly once in heap order. The ordering is
  /// audit evidence only, never a firing-order guarantee beyond heap order.
  @_semantics("tarwin.context.any")
  public func forEachActiveCookie(_ body: (UInt64) -> Void) {
    core.forEachActiveCookie(body)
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
}

/// A fixed-storage queue of timers measured in one process's aggregate
/// consumed CPU nanoseconds. The queue is permanently bound to that nonzero
/// process clock identity. ProcessCpu timers never program a system-sleep
/// wake. Their Monotonic architectural retest is computed from one serialized
/// accounting sample containing both aggregate consumption and active
/// consumer concurrency; delivery still retests consumed CPU time itself.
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
    guard lane.deadlineSourceDomain(key) == .monotonic else { return false }
    return lane.publishDeadlineSource(
      key, publication: publication(sample: sample, at: now))
  }

  @_semantics("tarwin.context.any")
  public func publishAccountingAndReplan<Hardware: DeepDeadlineTimerHardware>(
    into lane: inout DeepTimerLane, key: DeepDeadlineKey,
    sample: ProcessCPUAccountingSample?, at now: SystemTime,
    clock: SystemClocks, hardware: inout Hardware
  ) -> DeepTimerReplanResult<Bool> {
    guard lane.deadlineSourceDomain(key) == .monotonic else {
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
    guard lane.deadlineSourceDomain(key) == .monotonic,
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
    guard lane.deadlineSourceDomain(key) == .monotonic,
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
    guard lane.deadlineSourceDomain(key) == .monotonic,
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
    guard lane.deadlineSourceDomain(key) == .monotonic,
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
    guard lane.deadlineSourceDomain(key) == .monotonic, cancel(timer)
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
    guard lane.deadlineSourceDomain(key) == .monotonic else { return nil }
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
    guard lane.deadlineSourceDomain(key) == .monotonic else {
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
      destinationLane.deadlineSourceDomain(destinationKey) == .monotonic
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

  @_semantics("tarwin.context.any")
  public func forEachActiveCookie(_ body: (UInt64) -> Void) {
    core.forEachActiveCookie(body)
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
}
