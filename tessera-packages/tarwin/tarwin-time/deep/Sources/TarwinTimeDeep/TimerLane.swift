import TarwinTime

/// Cancellation identity of one timer in a deep per-CPU lane. The domain is
/// part of the key: the Monotonic and Boot queues have independent backing
/// and generation spaces even when their slot indices happen to agree.
public struct DeepTimerKey: Equatable, Sendable {
  public let domain: DeepDeadlineDomain
  public let timer: TimerKey

  @_semantics("tarwin.context.any")
  public init(domain: DeepDeadlineDomain, timer: TimerKey) {
    self.domain = domain
    self.timer = timer
  }
}

/// One complete expiry drained by a lane, with the clock the timer was armed
/// on. Port composition needs the domain to interpret `firedAt`; the expiry
/// record itself intentionally carries no hidden queue identity.
public struct DeepTimerExpiration: Equatable, Sendable {
  public let domain: DeepDeadlineDomain
  public let expiration: TimerExpiration

  @_semantics("tarwin.context.any")
  public init(domain: DeepDeadlineDomain, expiration: TimerExpiration) {
    self.domain = domain
    self.expiration = expiration
  }
}

/// The deadline evidence sampled immediately after comparator-interrupt
/// entry, before any queue in the batch was drained. `source` identifies
/// which lane or external registration formed the center root, so the
/// interrupt owner can dispatch the batch to that owner instead of scanning
/// every subsystem. It is nil only when the clock cannot be sampled or no
/// concrete deadline remains.
public struct DeepTimerInterruptBatch: Equatable, Sendable {
  public let drained: Int
  public let deadline: DeepNextDeadline?
  public let counter: UInt64

  @_semantics("tarwin.context.any")
  public init(drained: Int, deadline: DeepNextDeadline?, counter: UInt64) {
    self.drained = drained
    self.deadline = deadline
    self.counter = counter
  }
}

/// The result of one bounded comparator-interrupt service pass. `deadline`
/// is the pre-drain center root and routing evidence; `update` is the state
/// of the architectural comparator after the batch. When it is `.fireNow`
/// the lane still has a closed window; the interrupt owner drains another
/// bounded batch rather than looping without a bound inside the IRQ.
public struct DeepTimerInterruptResult: Equatable, Sendable {
  public let drained: Int
  public let deadline: DeepNextDeadline?
  public let update: DeepTicklessUpdate

  @_semantics("tarwin.context.any")
  public init(drained: Int, deadline: DeepNextDeadline?, update: DeepTicklessUpdate) {
    self.drained = drained
    self.deadline = deadline
    self.update = update
  }
}

/// One timer whose ownership moved between two lanes. The source key is
/// dead once the entry is produced; the timer object or scheduler owner
/// replaces it with `destination` under its own serialization. `cookie` is
/// carried so fixed-capacity compositions can match their existing record
/// without exposing queue storage.
public struct DeepTimerMigrationEntry: Equatable, Sendable {
  public let domain: DeepDeadlineDomain
  public let cookie: UInt64
  public let source: DeepTimerKey
  public let destination: DeepTimerKey

  @_semantics("tarwin.context.any")
  public init(
    domain: DeepDeadlineDomain, cookie: UInt64,
    source: DeepTimerKey, destination: DeepTimerKey
  ) {
    self.domain = domain
    self.cookie = cookie
    self.source = source
    self.destination = destination
  }
}

/// The outcome of one bounded lane-migration batch. `remaining` is the
/// number of timers still owned by the source. `refused` means migration
/// itself could not proceed — the clock was unreadable or a destination
/// queue was incompatible or full — never merely that the caller supplied a
/// smaller batch buffer. A false `refused` with nonzero `remaining` is the
/// bounded-batch continuation case.
public struct DeepTimerMigrationBatch: Equatable, Sendable {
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

/// The result of a source-owner lane migration batch. The source comparator
/// update is serialized with the ownership transfer, while `destinationNeed`
/// is the kick evidence owed to the foreign destination owner. Nil
/// destination evidence means no timer moved, so the destination center did
/// not change in this operation.
public struct DeepTimerLaneMigrationSourceReplan {
  public let batch: DeepTimerMigrationBatch
  public let comparator: DeepTicklessUpdate
  public let destinationNeed: DeepRemoteComparatorNeed?

  @_semantics("tarwin.context.any")
  public init(
    batch: DeepTimerMigrationBatch, comparator: DeepTicklessUpdate,
    destinationNeed: DeepRemoteComparatorNeed?
  ) {
    self.batch = batch
    self.comparator = comparator
    self.destinationNeed = destinationNeed
  }
}

/// The outcome of one mutation plus the comparator replanning that must be
/// serialized with it on the owning CPU. `comparator` is nil exactly when the
/// mutation itself was refused before lane state changed; a non-nil mutation
/// result is always accompanied by the post-mutation one-shot program state.
/// `Mutation` is `DeepTimerKey?` for arming and `Bool` for mutation,
/// cancellation and external-source publication.
public struct DeepTimerReplanResult<Mutation> {
  public let mutation: Mutation
  public let comparator: DeepTicklessUpdate?

  @_semantics("tarwin.context.any")
  public init(mutation: Mutation, comparator: DeepTicklessUpdate?) {
    self.mutation = mutation
    self.comparator = comparator
  }
}

/// Nonzero owner identities of the three fixed-storage objects in one lane.
/// They are kernel-private cancellation/registration identities, never
/// handles. Distinctness makes a key from the wrong queue fail even if a
/// composition accidentally routes around `DeepTimerKey.domain`.
public struct DeepTimerLaneIdentities: Equatable, Sendable {
  public let monotonicQueue, bootQueue, center: UInt64

  @_semantics("tarwin.context.any")
  public init?(monotonicQueue: UInt64, bootQueue: UInt64, center: UInt64) {
    guard monotonicQueue != 0, bootQueue != 0, center != 0,
      monotonicQueue != bootQueue, monotonicQueue != center, bootQueue != center
    else { return nil }
    self.monotonicQueue = monotonicQueue
    self.bootQueue = bootQueue
    self.center = center
  }
}

/// Invert the awake-time conversion `OneShotTimers.nextWake` makes, using
/// the same clock sample that produced the plan. Boot plans are already in
/// the source domain. A Monotonic plan is the current Boot instant plus the
/// time until the Monotonic window closes; subtracting the sample's sleep
/// offset therefore recovers the source-domain window end. A closed window
/// is clamped to the current Monotonic instant, exactly as the conversion
/// was clamped to current Boot. Overflow is unavailable evidence, never a
/// withdrawn or fabricated deadline.
@_semantics("tarwin.context.any")
public func deepTimerLanePublication(
  _ plan: TimerWakePlan, domain: DeepDeadlineDomain, at now: SystemTime
) -> DeepDeadlinePublication {
  switch plan {
  case .none: return .none
  case .unavailable: return .unavailable
  case .atBoot(let boot):
    switch domain {
    case .boot: return .windowEnd(boot)
    case .monotonic:
      guard now.boot >= now.monotonic else { return .unavailable }
      if boot <= now.boot { return .windowEnd(now.monotonic) }
      let delta = boot - now.boot
      guard delta <= .max - now.monotonic else { return .unavailable }
      return .windowEnd(now.monotonic + delta)
    }
  }
}

/// One CPU's native deep-timer lane: the architectural comparator, one
/// Monotonic timer queue, one Boot timer queue, and the cross-subsystem
/// deadline center those queues publish into.
///
/// This is the composition section 17.2 needs beneath the scheduler and
/// timer-object owners. The queues own individual timer coalescing; the
/// center owns only their earliest closing windows and windows published by
/// other per-CPU subsystems; the tickless state machine owns exactly one
/// one-shot architectural compare. Every mutation refreshes the publication
/// from the same serialized lane state, so arming, cancellation, draining,
/// interrupt entry and idle entry cannot disagree about which window the
/// comparator represents.
///
/// The center may have more slots than the two the lane registers for its
/// own queues. Scheduler sleep queues, timer-object shards and accounting
/// owners register those additional sources through this lane, keeping one
/// serialization domain and one comparator per CPU.
@safe
public struct DeepTimerLane: ~Copyable {
  private var monotonicTimers: OneShotTimers
  private var bootTimers: OneShotTimers
  private var center: DeepDeadlineCenter
  private var tickless: DeepTicklessCPU
  private let monotonicSource, bootSource: DeepDeadlineKey
  /// Nonzero kernel-private identities bound to the lane's two queues and
  /// center. CPU-offline evidence carries these words so a quiesce proof
  /// cannot be paired accidentally with another lane's storage.
  public let identities: DeepTimerLaneIdentities

  /// Construct a lane over storage its caller pinned for the lane's whole
  /// lifetime. `wakesSystem` is the lane's wake-source capability; individual
  /// timers still carry explicit wake marks exactly as section 17.2 rule 2
  /// requires. Failure initializes nothing and leaves all storage with its
  /// caller.
  // Invariant: all three backing buffers are stored only after their own
  // initializers validate them. The caller of this `@unsafe` initializer
  // vouches that they are pinned, disjoint and exclusively owned by the lane
  // for its lifetime.
  @_semantics("tarwin.context.any")
  @unsafe public init?(
    monotonicStorage: UnsafeMutableBufferPointer<TimerSlot>,
    bootStorage: UnsafeMutableBufferPointer<TimerSlot>,
    centerStorage: UnsafeMutableBufferPointer<DeepDeadlineSlot>,
    identities: DeepTimerLaneIdentities,
    wakesSystem: Bool
  ) {
    guard centerStorage.count >= 2,
      let monotonicTimers = unsafe OneShotTimers(
        storage: monotonicStorage, identity: identities.monotonicQueue,
        domain: .monotonic, wakesSystem: wakesSystem),
      let bootTimers = unsafe OneShotTimers(
        storage: bootStorage, identity: identities.bootQueue,
        domain: .boot, wakesSystem: wakesSystem),
      var center = unsafe DeepDeadlineCenter(
        storage: centerStorage, identity: identities.center),
      let monotonicSource = center.register(token: 1, domain: .monotonic),
      let bootSource = center.register(token: 2, domain: .boot)
    else { return nil }
    self.monotonicTimers = consume monotonicTimers
    self.bootTimers = consume bootTimers
    self.center = consume center
    tickless = DeepTicklessCPU()
    self.monotonicSource = monotonicSource
    self.bootSource = bootSource
    self.identities = identities
  }

  /// The number of live timers in both lane-owned queues. Additional center
  /// registrations are sources, not individual timers, and are not included.
  @_semantics("tarwin.context.any")
  public var timerCount: Int { monotonicTimers.count + bootTimers.count }

  /// Live timers in one lane-owned clock domain. Bulk CPU-offline preflight
  /// uses the per-domain count because Monotonic and Boot backing are
  /// independent fixed stores even when their capacities happen to be equal.
  @_semantics("tarwin.context.any")
  public func timerCount(on domain: DeepDeadlineDomain) -> Int {
    switch domain {
    case .monotonic: return monotonicTimers.count
    case .boot: return bootTimers.count
    }
  }

  /// Visit each live timer cookie in one lane-owned clock domain exactly
  /// once. The underlying deadline heap's live prefix means cost is
  /// proportional to active timers rather than pinned backing capacity. Heap
  /// order is audit evidence only, never a firing-order guarantee.
  @_semantics("tarwin.context.any")
  public func forEachActiveCookie(on domain: DeepDeadlineDomain, _ body: (UInt64) -> Void) {
    switch domain {
    case .monotonic: monotonicTimers.forEachActiveCookie(body)
    case .boot: bootTimers.forEachActiveCookie(body)
    }
  }

  /// Visit every live lane-owned timer cookie exactly once, tagged with the
  /// clock domain that owns it. The Monotonic partition is enumerated before
  /// the Boot partition as fixed audit evidence; because the clocks are
  /// distinct, that ordering carries no cross-clock firing-order meaning.
  @_semantics("tarwin.context.any")
  public func forEachActiveCookie(_ body: (DeepDeadlineDomain, UInt64) -> Void) {
    monotonicTimers.forEachActiveCookie { body(.monotonic, $0) }
    bootTimers.forEachActiveCookie { body(.boot, $0) }
  }

  private static func canAcceptAllForOffline(
    source: borrowing OneShotTimers, destination: borrowing OneShotTimers
  ) -> Bool {
    destination.canAcceptAllTimersForCPUOffline(from: source)
  }

  /// Whether this lane can accept every lane-owned timer of `source` without
  /// one destructive export failing for queue-state reasons. The check is
  /// exact preflight, not a sample: per domain it requires equal clock
  /// bindings, enough free slots, enough unused generations, and wake
  /// capability for every wake-marked timer. It does not prove anything
  /// about external center registrations, whose owners must join CPU-offline
  /// evacuation separately.
  @_semantics("tarwin.context.any")
  public func canAcceptAllTimersForCPUOffline(from source: borrowing DeepTimerLane) -> Bool {
    guard identities != source.identities else { return false }
    return Self.canAcceptAllForOffline(
      source: source.monotonicTimers, destination: monotonicTimers)
      && Self.canAcceptAllForOffline(source: source.bootTimers, destination: bootTimers)
  }

  /// Whether any source registered in the lane's center currently cannot
  /// prove its next instant. Idle policy treats this as a zero-length idle
  /// prediction even when a concrete comparator program exists.
  @_semantics("tarwin.context.any")
  public var hasUnavailableDeadlineEvidence: Bool { center.hasUnavailable }

  /// The center's earliest closing window, carried to Boot time. Exposed for
  /// idle-duration prediction and diagnostics; comparator programming still
  /// goes through `replanComparator` so local one-shot state is maintained.
  @_semantics("tarwin.context.any")
  public func nextDeadline(at now: SystemTime) -> DeepNextDeadline? {
    center.next(at: now)
  }

  /// The registration through which one lane-owned queue publishes. The
  /// interrupt owner compares the pre-drain root against this key to tell a
  /// lane queue batch from a batch belonging to an external subsystem. The
  /// key remains valid for the lane's whole life and must not be unregistered.
  @_semantics("tarwin.context.any")
  public func laneQueueSource(_ domain: DeepDeadlineDomain) -> DeepDeadlineKey {
    sourceKey(domain)
  }

  /// Register another subsystem's per-CPU deadline source. Tokens 1 and 2
  /// name the lane's own Monotonic and Boot queue publications in heap
  /// tie-breaking and diagnostics; other owners choose distinct stable
  /// nonzero tokens for auditability.
  @_semantics("tarwin.context.any")
  public mutating func registerDeadlineSource(
    token: UInt64, domain: DeepDeadlineDomain
  ) -> DeepDeadlineKey? {
    center.register(token: token, domain: domain)
  }

  /// Publish another subsystem's already coalesced earliest window. The
  /// caller republishes under the lane serialization immediately after the
  /// subsystem operation that changed that window.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func publishDeadlineSource(
    _ key: DeepDeadlineKey, publication: DeepDeadlinePublication
  ) -> Bool {
    center.publish(key, publication: publication)
  }

  /// The registered clock base of a live external source. Projection owners
  /// check this before publishing so a key routed to the wrong domain fails
  /// closed instead of reinterpreting a Boot instant as Monotonic.
  @_semantics("tarwin.context.any")
  public func deadlineSourceDomain(_ key: DeepDeadlineKey) -> DeepDeadlineDomain? {
    center.domain(of: key)
  }

  /// The stable nonzero token of a live external registration. Projection
  /// owners that use queue identity as that token can prove key/queue agreement
  /// before accepting a queue as the source behind the registration.
  @_semantics("tarwin.context.any")
  public func deadlineSourceToken(_ key: DeepDeadlineKey) -> UInt64? {
    center.token(of: key)
  }

  /// Withdraw another subsystem's registration after its owner has drained
  /// or transferred every timer behind it.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func unregisterDeadlineSource(_ key: DeepDeadlineKey) -> Bool {
    center.unregister(key)
  }

  @_semantics("tarwin.context.any")
  private func sourceKey(_ domain: DeepDeadlineDomain) -> DeepDeadlineKey {
    domain == .boot ? bootSource : monotonicSource
  }

  /// Recompute one lane-owned queue's center publication after a mutation.
  /// The queue and the conversion use the same counter sample. Since this
  /// lane owns both objects, failure to republish is impossible while their
  /// storage lifetime invariant holds; the result is still fail-closed in
  /// the publication value (`unavailable`) rather than a dropped timer.
  @_semantics("tarwin.context.any")
  private mutating func republish(
    _ domain: DeepDeadlineDomain, clock: SystemClocks, counter: UInt64, now: SystemTime
  ) {
    let plan = domain == .boot
      ? bootTimers.nextWake(clock: clock, counter: counter, preparingSleep: false)
      : monotonicTimers.nextWake(clock: clock, counter: counter, preparingSleep: false)
    _ = center.publish(
      sourceKey(domain), publication: deepTimerLanePublication(plan, domain: domain, at: now))
  }

  /// Recompute both lane-owned queue publications after resume, hardware
  /// loss or any serialized clock transition. A clock that cannot be sampled
  /// marks both sources unavailable rather than leaving stale concrete
  /// windows in idle evidence.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func refreshPublications(clock: SystemClocks, counter: UInt64) -> Bool {
    guard let now = clock.read(counter: counter) else {
      _ = center.publish(monotonicSource, publication: .unavailable)
      _ = center.publish(bootSource, publication: .unavailable)
      return false
    }
    republish(.monotonic, clock: clock, counter: counter, now: now)
    republish(.boot, clock: clock, counter: counter, now: now)
    return true
  }

  /// Arm a one-shot timer on one of the lane's clocks. `deadline` is in that
  /// clock's nanoseconds. The queue applies the explicit-or-class slack cap
  /// and the lane immediately publishes the resulting earliest window end.
  // Invariant: queue storage lifetime and key ownership are those of the
  // initializer; `TimerKey` validation remains inside `OneShotTimers`.
  @_semantics("tarwin.context.any")
  public mutating func arm(
    on domain: DeepDeadlineDomain, deadline: UInt64, clock: SystemClocks, counter: UInt64,
    tolerance: TimerTolerance, slack: UInt64? = nil, cookie: UInt64, wakeSource: Bool? = nil
  ) -> DeepTimerKey? {
    guard let now = clock.read(counter: counter) else { return nil }
    let key: TimerKey?
    switch domain {
    case .monotonic:
      key = monotonicTimers.arm(
        deadline: deadline, at: now, tolerance: tolerance, slack: slack, cookie: cookie,
        wakeSource: wakeSource)
    case .boot:
      key = bootTimers.arm(
        deadline: deadline, at: now, tolerance: tolerance, slack: slack, cookie: cookie,
        wakeSource: wakeSource)
    }
    guard let key else { return nil }
    republish(domain, clock: clock, counter: counter, now: now)
    return DeepTimerKey(domain: domain, timer: key)
  }

  /// Arm a periodic timer with exact phase `first + n * period`. Missed
  /// periods collapse into one expiration count; they never become interrupt
  /// loops in this lane.
  @_semantics("tarwin.context.any")
  public mutating func armPeriodic(
    on domain: DeepDeadlineDomain, first: UInt64, period: UInt64,
    clock: SystemClocks, counter: UInt64, tolerance: TimerTolerance,
    slack: UInt64? = nil, cookie: UInt64, wakeSource: Bool? = nil
  ) -> DeepTimerKey? {
    guard let now = clock.read(counter: counter) else { return nil }
    let key: TimerKey?
    switch domain {
    case .monotonic:
      key = monotonicTimers.armPeriodic(
        first: first, period: period, at: now, tolerance: tolerance, slack: slack,
        cookie: cookie, wakeSource: wakeSource)
    case .boot:
      key = bootTimers.armPeriodic(
        first: first, period: period, at: now, tolerance: tolerance, slack: slack,
        cookie: cookie, wakeSource: wakeSource)
    }
    guard let key else { return nil }
    republish(domain, clock: clock, counter: counter, now: now)
    return DeepTimerKey(domain: domain, timer: key)
  }

  /// Change a live one-shot deadline without consuming another timer slot
  /// or invalidating its key.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func rearm(
    _ key: DeepTimerKey, deadline: UInt64, clock: SystemClocks, counter: UInt64,
    tolerance: TimerTolerance, slack: UInt64? = nil, wakeSource: Bool? = nil
  ) -> Bool {
    guard let now = clock.read(counter: counter) else { return false }
    let changed = switch key.domain {
    case .monotonic:
      monotonicTimers.rearm(
        key.timer, deadline: deadline, at: now, tolerance: tolerance, slack: slack,
        wakeSource: wakeSource)
    case .boot:
      bootTimers.rearm(
        key.timer, deadline: deadline, at: now, tolerance: tolerance, slack: slack,
        wakeSource: wakeSource)
    }
    guard changed else { return false }
    republish(key.domain, clock: clock, counter: counter, now: now)
    return true
  }

  /// Replace a live arming with a periodic phase while preserving the timer
  /// object's key and wake mark.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func rearmPeriodic(
    _ key: DeepTimerKey, first: UInt64, period: UInt64,
    clock: SystemClocks, counter: UInt64, tolerance: TimerTolerance,
    slack: UInt64? = nil, wakeSource: Bool? = nil
  ) -> Bool {
    guard let now = clock.read(counter: counter) else { return false }
    let changed = switch key.domain {
    case .monotonic:
      monotonicTimers.rearmPeriodic(
        key.timer, first: first, period: period, at: now, tolerance: tolerance,
        slack: slack, wakeSource: wakeSource)
    case .boot:
      bootTimers.rearmPeriodic(
        key.timer, first: first, period: period, at: now, tolerance: tolerance,
        slack: slack, wakeSource: wakeSource)
    }
    guard changed else { return false }
    republish(key.domain, clock: clock, counter: counter, now: now)
    return true
  }

  /// Cancel a live timer and immediately remove or repair its queue's
  /// publication. A wrong-domain or reused key fails inside the owning queue;
  /// the domain wrapper prevents one queue's index generation from being
  /// interpreted as the other's.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func cancel(
    _ key: DeepTimerKey, clock: SystemClocks, counter: UInt64
  ) -> Bool {
    guard let now = clock.read(counter: counter) else { return false }
    let changed = switch key.domain {
    case .monotonic: monotonicTimers.cancel(key.timer)
    case .boot: bootTimers.cancel(key.timer)
    }
    guard changed else { return false }
    republish(key.domain, clock: clock, counter: counter, now: now)
    return true
  }

  private enum MigrationStep {
    case empty, refused, moved(DeepTimerMigrationEntry)
  }

  // Invariant: the caller holds serialization over both queues. Preflight,
  // destructive export and insertion are one serialized migration step.
  @_semantics("tarwin.context.any")
  private static func migrateOne(
    domain: DeepDeadlineDomain, sourceQueue: inout OneShotTimers,
    destinationQueue: inout OneShotTimers
  ) -> MigrationStep {
    guard let preview = sourceQueue.peekEarliestForMigration() else { return .empty }
    guard destinationQueue.canAcceptMigration(preview, from: sourceQueue) else { return .refused }
    guard let record = sourceQueue.takeEarliestForMigration(),
      let destination = destinationQueue.armMigrated(record, from: sourceQueue)
    else { return .refused }
    return .moved(DeepTimerMigrationEntry(
      domain: domain, cookie: record.cookie,
      source: DeepTimerKey(domain: domain, timer: record.key),
      destination: DeepTimerKey(domain: domain, timer: destination)))
  }

  /// Move up to `output.count` lane-owned timers from `source` into this
  /// lane, producing the old-to-new key evidence their scheduler or timer
  /// object owner needs. Monotonic timers move before Boot timers in one
  /// bounded batch; migration is ownership movement, not delivery, so this
  /// order has no firing semantics. Exact deadlines, window widths,
  /// periodic phases, cookies and wake marks survive unchanged.
  ///
  /// The caller must serialize both lanes together. For CPU-offline
  /// migration this is the offline transition's global serialization; for
  /// live-CPU migration it is the two lane locks in their established order.
  /// The lanes must be distinct. The destination center and source center
  /// are both republished before return. This method does not write either
  /// architectural comparator: use `migrateTimersAndReplan` on the
  /// destination CPU, and disarm or replan the source on its owner/offline
  /// transition as appropriate.
  // Invariant: writes at most `output.count` entries, each below the
  // buffer's count. The caller of this `@unsafe` function vouches that the
  // whole output buffer is writable and that the two lanes are distinct,
  // pinned and serialized together.
  @_semantics("tarwin.context.any")
  @unsafe public mutating func migrateTimers(
    from source: inout DeepTimerLane, clock: SystemClocks, counter: UInt64,
    into output: UnsafeMutableBufferPointer<DeepTimerMigrationEntry>
  ) -> DeepTimerMigrationBatch {
    guard monotonicSource != source.monotonicSource, bootSource != source.bootSource,
      let now = clock.read(counter: counter)
    else {
      return DeepTimerMigrationBatch(moved: 0, remaining: source.timerCount, refused: true)
    }

    var written = 0
    var refused = false
    migration: while written < output.count {
      var step = Self.migrateOne(
        domain: .monotonic, sourceQueue: &source.monotonicTimers,
        destinationQueue: &monotonicTimers)
      if case .empty = step {
        step = Self.migrateOne(
          domain: .boot, sourceQueue: &source.bootTimers,
          destinationQueue: &bootTimers)
      }
      switch step {
      case .moved(let entry):
        unsafe output[written] = entry
        written += 1
      case .empty:
        break migration
      case .refused:
        refused = true
        break migration
      }
    }

    if written != 0 {
      source.republish(.monotonic, clock: clock, counter: counter, now: now)
      source.republish(.boot, clock: clock, counter: counter, now: now)
      republish(.monotonic, clock: clock, counter: counter, now: now)
      republish(.boot, clock: clock, counter: counter, now: now)
    }
    return DeepTimerMigrationBatch(
      moved: written, remaining: source.timerCount, refused: refused)
  }

  /// Move one bounded batch and reprogram this destination CPU's comparator
  /// before the serialized operation returns. Only the destination lane's
  /// hardware is touched: a live source CPU remains responsible for its own
  /// compare, while an offline source is disarmed by the offline transition.
  // Invariant: as `migrateTimers`; the hardware is the destination CPU's
  // comparator under the same serialization.
  @_semantics("tarwin.context.any")
  @unsafe public mutating func migrateTimersAndReplan<Hardware: DeepDeadlineTimerHardware>(
    from source: inout DeepTimerLane, clock: SystemClocks, counter: UInt64,
    hardware: inout Hardware,
    into output: UnsafeMutableBufferPointer<DeepTimerMigrationEntry>
  ) -> DeepTimerReplanResult<DeepTimerMigrationBatch> {
    let batch = unsafe migrateTimers(
      from: &source, clock: clock, counter: counter, into: output)
    let update = replanComparator(clock: clock, hardware: &hardware)
    return DeepTimerReplanResult(mutation: batch, comparator: update)
  }

  /// Move one bounded batch while running on the source CPU, repair the
  /// source comparator before returning and carry the foreign destination
  /// owner's kick evidence in the same serialized operation. The source
  /// cannot keep a stale program for an exported earliest window while
  /// ownership, projection and hardware state are still serialized. Only
  /// source hardware is touched. Nil destination evidence means no timer
  /// moved; even a batch refused before movement still receives the source
  /// lane's current-center repair because this serialized pass may be the
  /// first evidence that earlier comparator state was lost.
  // Invariant: as `migrateTimers`; the hardware is the source CPU's
  // comparator under the same serialization.
  @_semantics("tarwin.context.any")
  @unsafe public mutating func migrateTimersAndReplanSource<Hardware: DeepDeadlineTimerHardware>(
    from source: inout DeepTimerLane, clock: SystemClocks, counter: UInt64,
    hardware: inout Hardware,
    into output: UnsafeMutableBufferPointer<DeepTimerMigrationEntry>
  ) -> DeepTimerLaneMigrationSourceReplan {
    let batch = unsafe migrateTimers(
      from: &source, clock: clock, counter: counter, into: output)
    let update = source.replanComparator(clock: clock, hardware: &hardware)
    return DeepTimerLaneMigrationSourceReplan(
      batch: batch, comparator: update,
      destinationNeed: batch.moved == 0
        ? nil
        : deepRemoteComparatorNeed(clock: clock, lane: self, counter: counter))
  }

  /// Sleep admission of the two lane-owned queues. A Monotonic wake source
  /// refuses system sleep because that clock stops for exactly the sleep
  /// interval and no independent alarm can make it advance. Ordinary
  /// Monotonic timers and every Boot timer are admissible; Boot wake-source
  /// timing is carried separately by `nextWakeForSystemSleep`.
  @_semantics("tarwin.context.any")
  public var systemSleepAdmission: TimerSleepAdmission {
    monotonicTimers.systemSleepAdmission == .admissible
      && bootTimers.systemSleepAdmission == .admissible
      ? .admissible : .refuseMonotonicWakeSource
  }

  /// The independent-alarm obligation of the lane-owned queues for system
  /// sleep. This deliberately is not the lane's idle wake plan: the center's
  /// earliest deadline includes timers that are not wake sources and external
  /// registrations whose owners have not supplied sleep evidence. Here only
  /// lane-owned timers individually marked as wake sources participate.
  /// Monotonic wake sources produce no alarm even though they refuse sleep
  /// through `systemSleepAdmission`; Boot wake sources contribute the end of
  /// their coalesced windows. An unreadable clock remains `.unavailable`
  /// rather than being treated as no alarm.
  @_semantics("tarwin.context.any")
  public func nextWakeForSystemSleep(clock: SystemClocks, counter: UInt64) -> TimerWakePlan {
    monotonicTimers.nextWake(clock: clock, counter: counter, preparingSleep: true)
      .including(bootTimers.nextWake(clock: clock, counter: counter, preparingSleep: true))
  }

  /// Read the per-timer system-wake mark without interpreting one queue's
  /// key generation as the other's. The result is evidence for sleep and
  /// migration composition; changing the mark remains a serialized mutation.
  @_semantics("tarwin.context.any")
  public func isWakeSource(_ key: DeepTimerKey) -> Bool {
    switch key.domain {
    case .monotonic: monotonicTimers.isWakeSource(key.timer)
    case .boot: bootTimers.isWakeSource(key.timer)
    }
  }

  /// Change only the timer's system-wake mark. The lane's capability is
  /// queue-wide; the mark remains per timer as the specification requires.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func setWakeSource(
    _ key: DeepTimerKey, _ marked: Bool, clock: SystemClocks, counter: UInt64
  ) -> Bool {
    guard let now = clock.read(counter: counter) else { return false }
    let changed = switch key.domain {
    case .monotonic: monotonicTimers.setWakeSource(key.timer, marked)
    case .boot: bootTimers.setWakeSource(key.timer, marked)
    }
    guard changed else { return false }
    republish(key.domain, clock: clock, counter: counter, now: now)
    return true
  }

  /// Change a lane-owned timer's wake-source mark, republish and reprogram
  /// in one serialized operation. The mark is sleep policy rather than awake
  /// ordering, so an already correct program is not rewritten; lost hardware
  /// evidence is still repaired before the mutation returns.
  @_semantics("tarwin.context.any")
  public mutating func setWakeSourceAndReplan<Hardware: DeepDeadlineTimerHardware>(
    _ key: DeepTimerKey, _ marked: Bool, clock: SystemClocks, counter: UInt64,
    hardware: inout Hardware
  ) -> DeepTimerReplanResult<Bool> {
    guard setWakeSource(key, marked, clock: clock, counter: counter)
    else { return DeepTimerReplanResult(mutation: false, comparator: nil) }
    let update = replanComparator(clock: clock, hardware: &hardware)
    return DeepTimerReplanResult(mutation: true, comparator: update)
  }

  /// Arm a one-shot timer and reprogram this CPU's comparator in the one
  /// serialized operation. Use this form on the CPU that owns the lane; use
  /// the matching `AndRemoteNeed` form when the mutation is made from
  /// another CPU. A `.fireNow` comparator result means the new
  /// or existing window is already closed and the owner drains bounded
  /// batches rather than programming a compare in the past.
  @_semantics("tarwin.context.any")
  public mutating func armAndReplan<Hardware: DeepDeadlineTimerHardware>(
    on domain: DeepDeadlineDomain, deadline: UInt64, clock: SystemClocks, counter: UInt64,
    hardware: inout Hardware, tolerance: TimerTolerance, slack: UInt64? = nil,
    cookie: UInt64, wakeSource: Bool? = nil
  ) -> DeepTimerReplanResult<DeepTimerKey?> {
    guard let key = arm(
      on: domain, deadline: deadline, clock: clock, counter: counter,
      tolerance: tolerance, slack: slack, cookie: cookie, wakeSource: wakeSource)
    else { return DeepTimerReplanResult(mutation: nil, comparator: nil) }
    let update = replanComparator(clock: clock, hardware: &hardware)
    return DeepTimerReplanResult<DeepTimerKey?>(mutation: key, comparator: update)
  }

  /// Arm a periodic timer and reprogram this CPU's comparator in the one
  /// serialized operation.
  @_semantics("tarwin.context.any")
  public mutating func armPeriodicAndReplan<Hardware: DeepDeadlineTimerHardware>(
    on domain: DeepDeadlineDomain, first: UInt64, period: UInt64,
    clock: SystemClocks, counter: UInt64, hardware: inout Hardware,
    tolerance: TimerTolerance, slack: UInt64? = nil, cookie: UInt64,
    wakeSource: Bool? = nil
  ) -> DeepTimerReplanResult<DeepTimerKey?> {
    guard let key = armPeriodic(
      on: domain, first: first, period: period, clock: clock, counter: counter,
      tolerance: tolerance, slack: slack, cookie: cookie, wakeSource: wakeSource)
    else { return DeepTimerReplanResult(mutation: nil, comparator: nil) }
    let update = replanComparator(clock: clock, hardware: &hardware)
    return DeepTimerReplanResult<DeepTimerKey?>(mutation: key, comparator: update)
  }

  /// Rearm a live timer and reprogram the comparator before the serialized
  /// operation ends. Failure leaves both the old lane publication and the old
  /// comparator belief untouched.
  @_semantics("tarwin.context.any")
  public mutating func rearmAndReplan<Hardware: DeepDeadlineTimerHardware>(
    _ key: DeepTimerKey, deadline: UInt64, clock: SystemClocks, counter: UInt64,
    hardware: inout Hardware, tolerance: TimerTolerance, slack: UInt64? = nil,
    wakeSource: Bool? = nil
  ) -> DeepTimerReplanResult<Bool> {
    guard rearm(
      key, deadline: deadline, clock: clock, counter: counter,
      tolerance: tolerance, slack: slack, wakeSource: wakeSource)
    else { return DeepTimerReplanResult(mutation: false, comparator: nil) }
    let update = replanComparator(clock: clock, hardware: &hardware)
    return DeepTimerReplanResult<Bool>(mutation: true, comparator: update)
  }

  /// Replace a live arming with a periodic phase and reprogram the
  /// comparator in the same serialized operation.
  @_semantics("tarwin.context.any")
  public mutating func rearmPeriodicAndReplan<Hardware: DeepDeadlineTimerHardware>(
    _ key: DeepTimerKey, first: UInt64, period: UInt64,
    clock: SystemClocks, counter: UInt64, hardware: inout Hardware,
    tolerance: TimerTolerance, slack: UInt64? = nil, wakeSource: Bool? = nil
  ) -> DeepTimerReplanResult<Bool> {
    guard rearmPeriodic(
      key, first: first, period: period, clock: clock, counter: counter,
      tolerance: tolerance, slack: slack, wakeSource: wakeSource)
    else { return DeepTimerReplanResult(mutation: false, comparator: nil) }
    let update = replanComparator(clock: clock, hardware: &hardware)
    return DeepTimerReplanResult<Bool>(mutation: true, comparator: update)
  }

  /// Cancel a live timer and repair the comparator before the serialized
  /// operation ends. Cancellation of the earliest timer must never leave the
  /// CPU programmed for a deadline that no longer exists when a later one is
  /// known; the comparator may still fire early when the center becomes
  /// empty or hardware refusal is reported explicitly.
  @_semantics("tarwin.context.any")
  public mutating func cancelAndReplan<Hardware: DeepDeadlineTimerHardware>(
    _ key: DeepTimerKey, clock: SystemClocks, counter: UInt64,
    hardware: inout Hardware
  ) -> DeepTimerReplanResult<Bool> {
    guard cancel(key, clock: clock, counter: counter)
    else { return DeepTimerReplanResult(mutation: false, comparator: nil) }
    let update = replanComparator(clock: clock, hardware: &hardware)
    return DeepTimerReplanResult<Bool>(mutation: true, comparator: update)
  }

  /// Publish another subsystem's already coalesced window and reprogram the
  /// owning CPU's comparator in the same serialized operation. The source
  /// owner must use this form whenever it is executing on the lane's CPU;
  /// a foreign CPU instead uses `publishDeadlineSourceAndRemoteNeed`.
  @_semantics("tarwin.context.any")
  public mutating func publishDeadlineSourceAndReplan<Hardware: DeepDeadlineTimerHardware>(
    _ key: DeepDeadlineKey, publication: DeepDeadlinePublication,
    clock: SystemClocks, hardware: inout Hardware
  ) -> DeepTimerReplanResult<Bool> {
    guard publishDeadlineSource(key, publication: publication)
    else { return DeepTimerReplanResult(mutation: false, comparator: nil) }
    let update = replanComparator(clock: clock, hardware: &hardware)
    return DeepTimerReplanResult<Bool>(mutation: true, comparator: update)
  }

  /// Withdraw another subsystem's registration and repair the comparator in
  /// the same serialized operation. The source owner must already have
  /// drained or transferred its timers; once the registration is gone this
  /// lane can no longer wake for them, so the comparator must not retain a
  /// compare that was justified only by that source when later evidence
  /// exists.
  @_semantics("tarwin.context.any")
  public mutating func unregisterDeadlineSourceAndReplan<Hardware: DeepDeadlineTimerHardware>(
    _ key: DeepDeadlineKey, clock: SystemClocks, hardware: inout Hardware
  ) -> DeepTimerReplanResult<Bool> {
    guard unregisterDeadlineSource(key)
    else { return DeepTimerReplanResult(mutation: false, comparator: nil) }
    let update = replanComparator(clock: clock, hardware: &hardware)
    return DeepTimerReplanResult<Bool>(mutation: true, comparator: update)
  }

  /// Fold both lane-owned queues into system-sleep admission without
  /// exposing their storage. The composer calls this while holding the same
  /// serialization as arming and draining, after draining all due timers.
  /// External deadline-center registrations are deliberately excluded: UTC
  /// queues, timer-object tables and scheduler-owned sources fold their own
  /// wake evidence into the same `SystemSleepTimers` value because the
  /// center records only a projected window, not the underlying wake mark.
  @_semantics("tarwin.context.any")
  public func includeSleepTimers(
    in folded: inout SystemSleepTimers, clock: SystemClocks, counter: UInt64
  ) {
    folded.include(
      wakePlan: nextWakeForSystemSleep(clock: clock, counter: counter),
      admission: systemSleepAdmission)
  }

  /// Drain due lane-owned timers into caller storage, bounded exactly by
  /// that storage. The two clock domains alternate one expiry at a time.
  /// Cross-clock deadline ordering is not meaningful to a consumer (the
  /// instants are on different clocks), while alternation is what prevents
  /// a large backlog on one clock from starving the other inside repeated
  /// bounded interrupt batches. Each queue still drains its own exact
  /// deadlines in order and retests its clock, so early delivery remains
  /// impossible across sleep or clock correction.
  ///
  /// Draining deliberately reads the queues rather than interpreting the
  /// center root as a dispatcher key. The center also aggregates sources
  /// owned by the scheduler, timer-object and accounting subsystems; those
  /// owners drain themselves. Using its root here would let an undrained
  /// external source block this lane's independent queues.
  ///
  /// The sample is read once for the batch. A timer that becomes due only
  /// because time advanced during the batch is left for the comparator or a
  /// following batch, preserving a bounded interrupt window.
  // Invariant: writes only below `output.count`. The caller of this
  // `@unsafe` function vouches that the whole output buffer is writable.
  @_semantics("tarwin.context.any")
  @unsafe public mutating func takeExpirationBatch(
    clock: SystemClocks, counter: UInt64,
    into output: UnsafeMutableBufferPointer<DeepTimerExpiration>
  ) -> Int {
    guard let now = clock.read(counter: counter) else { return 0 }
    var written = 0
    var monotonicEmpty = false
    var bootEmpty = false
    while written < output.count, !monotonicEmpty || !bootEmpty {
      var progressed = false
      if !monotonicEmpty {
        if let expiration = monotonicTimers.takeExpiration(at: now) {
          unsafe output[written] = DeepTimerExpiration(domain: .monotonic, expiration: expiration)
          written += 1
          progressed = true
        } else {
          monotonicEmpty = true
        }
      }
      if written < output.count, !bootEmpty {
        if let expiration = bootTimers.takeExpiration(at: now) {
          unsafe output[written] = DeepTimerExpiration(domain: .boot, expiration: expiration)
          written += 1
          progressed = true
        } else {
          bootEmpty = true
        }
      }
      guard progressed else { break }
    }
    if written != 0 {
      republish(.monotonic, clock: clock, counter: counter, now: now)
      republish(.boot, clock: clock, counter: counter, now: now)
    }
    return written
  }

  /// Reprogram this lane's architectural comparator from the center. The
  /// hardware implementation is the CPU-local generic timer, TSC-deadline
  /// or Sstc port. There is no periodic tick state in the lane.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func replanComparator<Hardware: DeepDeadlineTimerHardware>(
    clock: SystemClocks, hardware: inout Hardware
  ) -> DeepTicklessUpdate {
    tickless.replan(clock: clock, center: center, hardware: &hardware)
  }

  /// Consume the architectural one-shot interrupt and drain a bounded batch
  /// of the lane-owned queues, deliberately without reprogramming yet. The
  /// result carries the pre-drain center root: its `source` is the routing
  /// key of the subsystem whose owner must drain next. Owners of external
  /// UTC, scheduler, timer-object or accounting queues use that key, drain
  /// their own bounded batch, republish through this lane under the same
  /// serialization, and only then call `finishComparatorInterrupt`. Splitting
  /// the pass this way keeps one comparator and one bounded interrupt window
  /// without scanning every subsystem or requiring the lane to know their
  /// concrete queue types.
  // Invariant: writes only below `output.count`, through
  // `takeExpirationBatch`; the caller vouches the output storage is writable.
  @_semantics("tarwin.context.any")
  @unsafe public mutating func beginComparatorInterrupt<Hardware: DeepDeadlineTimerHardware>(
    clock: SystemClocks, hardware: inout Hardware,
    into output: UnsafeMutableBufferPointer<DeepTimerExpiration>
  ) -> DeepTimerInterruptBatch {
    tickless.noteComparatorFired()
    let counter = hardware.readCounter()
    let deadline: DeepNextDeadline?
    if let now = clock.read(counter: counter) {
      deadline = center.next(at: now)
    } else {
      deadline = nil
    }
    let drained = unsafe takeExpirationBatch(clock: clock, counter: counter, into: output)
    return DeepTimerInterruptBatch(drained: drained, deadline: deadline, counter: counter)
  }

  /// Finish a split comparator-interrupt pass after every external owner
  /// implicated by `DeepTimerInterruptBatch.deadline` has drained and
  /// republished. This is also the correct finish when no external source
  /// was implicated: the lane-owned batch has already republished its queues.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func finishComparatorInterrupt<Hardware: DeepDeadlineTimerHardware>(
    clock: SystemClocks, hardware: inout Hardware
  ) -> DeepTicklessUpdate {
    replanComparator(clock: clock, hardware: &hardware)
  }

  /// Consume the architectural one-shot interrupt, drain a bounded expiry
  /// batch, and reprogram the comparator from the post-drain center. This is
  /// the complete service form for a lane with no external batch to drain in
  /// between. A composition with external sources uses `beginComparatorInterrupt`
  /// and `finishComparatorInterrupt` around their bounded drains instead.
  /// If the result is `.fireNow`, more closed windows remain; the owner
  /// invokes the next bounded batch before re-enabling a long idle state.
  // Invariant: writes only below `output.count`, through
  // `beginComparatorInterrupt`; the caller vouches the output storage is writable.
  @_semantics("tarwin.context.any")
  @unsafe public mutating func serviceComparatorInterrupt<Hardware: DeepDeadlineTimerHardware>(
    clock: SystemClocks, hardware: inout Hardware,
    into output: UnsafeMutableBufferPointer<DeepTimerExpiration>
  ) -> DeepTimerInterruptResult {
    let batch = unsafe beginComparatorInterrupt(clock: clock, hardware: &hardware, into: output)
    let update = finishComparatorInterrupt(clock: clock, hardware: &hardware)
    return DeepTimerInterruptResult(
      drained: batch.drained, deadline: batch.deadline, update: update)
  }

  /// The firing interrupt consumed the comparator even when the owner is
  /// not draining through `serviceComparatorInterrupt` (for example because
  /// a higher-priority machine transition is aborting the batch).
  @_semantics("tarwin.context.any")
  public mutating func noteComparatorFired() {
    tickless.noteComparatorFired()
  }

  /// Suspend, CPU offline or hardware reset destroyed the comparator's
  /// program. Timer publications survive; the next replan programs them in
  /// the new counter epoch.
  @_semantics("tarwin.context.any")
  public mutating func noteComparatorHardwareLost() {
    tickless.noteHardwareLost()
  }

  /// Disarm the comparator when the owning CPU is going away. The center
  /// and queues remain intact for resume or migration composition.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func disarmComparator<Hardware: DeepDeadlineTimerHardware>(
    hardware: inout Hardware
  ) -> Bool {
    tickless.disarm(hardware: &hardware)
  }

  /// The compare word this lane believes is currently programmed.
  @_semantics("tarwin.context.any")
  public var programmedComparator: UInt64? { tickless.programmed }

  // MARK: Interrupt-safe forms
  //
  // A lane is a per-CPU object whose only cross-context contention is
  // same-CPU: thread-context mutation against comparator-interrupt service.
  // Masking interrupts is therefore the complete mutual exclusion for one
  // serialized lane operation on its owning CPU. Each form below masks
  // before the mutation or hardware access begins and restores the exact
  // caller token only after the whole mutation-and-replan critical section
  // ends, including when the mutation itself is refused. An interrupt that
  // fired instead would otherwise drain, republish and reprogram the same
  // lane underneath the interrupted mutation, after which the mutation
  // resumed with stale queue, center and comparator state. Remote-CPU
  // publishers still use the matching `AndRemoteNeed` form; masking never
  // serializes two CPUs. The
  // unmasked forms remain for callers that already hold outer interrupt
  // exclusion, and the interrupt-service passes themselves need no mask
  // because interrupt entry is already the masked context.

  /// Interrupt-safe form of `armAndReplan`: `mask` runs before the queue
  /// mutation and `restore` runs with the exact ticket only after the
  /// comparator program completes. The restore happens even when arming is
  /// refused, because the mask has already run by then.
  @_semantics("tarwin.context.any")
  public mutating func armAndReplanInterrupts<Hardware: DeepDeadlineTimerHardware>(
    on domain: DeepDeadlineDomain, deadline: UInt64, clock: SystemClocks, counter: UInt64,
    hardware: inout Hardware, tolerance: TimerTolerance, slack: UInt64? = nil,
    cookie: UInt64, wakeSource: Bool? = nil,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> DeepTimerReplanResult<DeepTimerKey?> {
    let ticket = mask()
    defer { restore(ticket) }
    return armAndReplan(
      on: domain, deadline: deadline, clock: clock, counter: counter,
      hardware: &hardware, tolerance: tolerance, slack: slack, cookie: cookie,
      wakeSource: wakeSource)
  }

  /// Interrupt-safe form of `armPeriodicAndReplan` with the same masking
  /// contract as `armAndReplanInterrupts`.
  @_semantics("tarwin.context.any")
  public mutating func armPeriodicAndReplanInterrupts<Hardware: DeepDeadlineTimerHardware>(
    on domain: DeepDeadlineDomain, first: UInt64, period: UInt64,
    clock: SystemClocks, counter: UInt64, hardware: inout Hardware,
    tolerance: TimerTolerance, slack: UInt64? = nil, cookie: UInt64,
    wakeSource: Bool? = nil,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> DeepTimerReplanResult<DeepTimerKey?> {
    let ticket = mask()
    defer { restore(ticket) }
    return armPeriodicAndReplan(
      on: domain, first: first, period: period, clock: clock, counter: counter,
      hardware: &hardware, tolerance: tolerance, slack: slack, cookie: cookie,
      wakeSource: wakeSource)
  }

  /// Interrupt-safe form of `rearmAndReplan` with the same masking contract
  /// as `armAndReplanInterrupts`.
  @_semantics("tarwin.context.any")
  public mutating func rearmAndReplanInterrupts<Hardware: DeepDeadlineTimerHardware>(
    _ key: DeepTimerKey, deadline: UInt64, clock: SystemClocks, counter: UInt64,
    hardware: inout Hardware, tolerance: TimerTolerance, slack: UInt64? = nil,
    wakeSource: Bool? = nil,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> DeepTimerReplanResult<Bool> {
    let ticket = mask()
    defer { restore(ticket) }
    return rearmAndReplan(
      key, deadline: deadline, clock: clock, counter: counter,
      hardware: &hardware, tolerance: tolerance, slack: slack, wakeSource: wakeSource)
  }

  /// Interrupt-safe form of `rearmPeriodicAndReplan` with the same masking
  /// contract as `armAndReplanInterrupts`.
  @_semantics("tarwin.context.any")
  public mutating func rearmPeriodicAndReplanInterrupts<Hardware: DeepDeadlineTimerHardware>(
    _ key: DeepTimerKey, first: UInt64, period: UInt64,
    clock: SystemClocks, counter: UInt64, hardware: inout Hardware,
    tolerance: TimerTolerance, slack: UInt64? = nil, wakeSource: Bool? = nil,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> DeepTimerReplanResult<Bool> {
    let ticket = mask()
    defer { restore(ticket) }
    return rearmPeriodicAndReplan(
      key, first: first, period: period, clock: clock, counter: counter,
      hardware: &hardware, tolerance: tolerance, slack: slack, wakeSource: wakeSource)
  }

  /// Interrupt-safe form of `cancelAndReplan` with the same masking contract
  /// as `armAndReplanInterrupts`.
  @_semantics("tarwin.context.any")
  public mutating func cancelAndReplanInterrupts<Hardware: DeepDeadlineTimerHardware>(
    _ key: DeepTimerKey, clock: SystemClocks, counter: UInt64,
    hardware: inout Hardware,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> DeepTimerReplanResult<Bool> {
    let ticket = mask()
    defer { restore(ticket) }
    return cancelAndReplan(key, clock: clock, counter: counter, hardware: &hardware)
  }

  /// Interrupt-safe form of `setWakeSourceAndReplan` with the same masking
  /// contract as `armAndReplanInterrupts`. The wake mark, republication and
  /// comparator repair remain one critical section even when the mutation is
  /// refused.
  @_semantics("tarwin.context.any")
  public mutating func setWakeSourceAndReplanInterrupts<Hardware: DeepDeadlineTimerHardware>(
    _ key: DeepTimerKey, _ marked: Bool, clock: SystemClocks, counter: UInt64,
    hardware: inout Hardware,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> DeepTimerReplanResult<Bool> {
    let ticket = mask()
    defer { restore(ticket) }
    return setWakeSourceAndReplan(
      key, marked, clock: clock, counter: counter, hardware: &hardware)
  }

  /// Interrupt-safe form of `publishDeadlineSourceAndReplan` with the same
  /// masking contract as `armAndReplanInterrupts`. This is the form an
  /// external source owner executing on the lane's CPU uses when its
  /// publication can race the comparator interrupt.
  @_semantics("tarwin.context.any")
  public mutating func publishDeadlineSourceAndReplanInterrupts<Hardware: DeepDeadlineTimerHardware>(
    _ key: DeepDeadlineKey, publication: DeepDeadlinePublication,
    clock: SystemClocks, hardware: inout Hardware,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> DeepTimerReplanResult<Bool> {
    let ticket = mask()
    defer { restore(ticket) }
    return publishDeadlineSourceAndReplan(
      key, publication: publication, clock: clock, hardware: &hardware)
  }

  /// Interrupt-safe form of `unregisterDeadlineSourceAndReplan` with the
  /// same masking contract as `armAndReplanInterrupts`.
  @_semantics("tarwin.context.any")
  public mutating func unregisterDeadlineSourceAndReplanInterrupts<Hardware: DeepDeadlineTimerHardware>(
    _ key: DeepDeadlineKey, clock: SystemClocks, hardware: inout Hardware,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> DeepTimerReplanResult<Bool> {
    let ticket = mask()
    defer { restore(ticket) }
    return unregisterDeadlineSourceAndReplan(key, clock: clock, hardware: &hardware)
  }

  /// Interrupt-safe comparator replanning for idle entry and clock
  /// transitions: the center sample, the fire-now decision and the one-shot
  /// program are one masked critical section, so a comparator interrupt
  /// cannot consume or reprogram the compare word between the sample and
  /// the program.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func replanComparatorInterrupts<Hardware: DeepDeadlineTimerHardware>(
    clock: SystemClocks, hardware: inout Hardware,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> DeepTicklessUpdate {
    let ticket = mask()
    defer { restore(ticket) }
    return replanComparator(clock: clock, hardware: &hardware)
  }

  /// Interrupt-safe publication refresh after resume, hardware loss or a
  /// serialized clock transition. Both queue publications are recomputed
  /// inside one masked section so interrupt service never observes one
  /// queue's new publication beside the other's stale one.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func refreshPublicationsInterrupts(
    clock: SystemClocks, counter: UInt64,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> Bool {
    let ticket = mask()
    defer { restore(ticket) }
    return refreshPublications(clock: clock, counter: counter)
  }

  /// Interrupt-safe bounded drain for thread-context consumers such as
  /// sleep admission. The batch read and both republications are inside the
  /// masked section, so the comparator interrupt cannot interleave its own
  /// drain into the same queue positions.
  // Invariant: as `takeExpirationBatch`; the caller vouches the whole
  // output buffer is writable.
  @_semantics("tarwin.context.any")
  @unsafe public mutating func takeExpirationBatchInterrupts(
    clock: SystemClocks, counter: UInt64,
    into output: UnsafeMutableBufferPointer<DeepTimerExpiration>,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> Int {
    let ticket = mask()
    defer { restore(ticket) }
    return unsafe takeExpirationBatch(clock: clock, counter: counter, into: output)
  }

  /// Interrupt-safe form of `migrateTimersAndReplan`. The mask covers the
  /// preflight, every destructive export and import, both republications
  /// and the destination comparator program on the calling CPU. Masking is
  /// the same-CPU half of the migration serialization only: the source
  /// lane's own CPU is offline or separately quiescent exactly as the
  /// unmasked form already requires, because one CPU's mask never excludes
  /// another CPU.
  // Invariant: as `migrateTimersAndReplan`.
  @_semantics("tarwin.context.any")
  @unsafe public mutating func migrateTimersAndReplanInterrupts<Hardware: DeepDeadlineTimerHardware>(
    from source: inout DeepTimerLane, clock: SystemClocks, counter: UInt64,
    hardware: inout Hardware,
    into output: UnsafeMutableBufferPointer<DeepTimerMigrationEntry>,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> DeepTimerReplanResult<DeepTimerMigrationBatch> {
    let ticket = mask()
    defer { restore(ticket) }
    return unsafe migrateTimersAndReplan(
      from: &source, clock: clock, counter: counter, hardware: &hardware, into: output)
  }

  /// Interrupt-safe form of `migrateTimersAndReplanSource`. The mask covers
  /// the preflight, every destructive export and import, both
  /// republications, the source comparator program and destination kick
  /// evidence. Masking is the same-CPU half of the migration serialization
  /// only: the destination lane's owner is foreign and receives the returned
  /// kick rather than being controlled by this mask.
  // Invariant: as `migrateTimersAndReplanSource`.
  @_semantics("tarwin.context.any")
  @unsafe public mutating func migrateTimersAndReplanSourceInterrupts<
    Hardware: DeepDeadlineTimerHardware
  >(
    from source: inout DeepTimerLane, clock: SystemClocks, counter: UInt64,
    hardware: inout Hardware,
    into output: UnsafeMutableBufferPointer<DeepTimerMigrationEntry>,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> DeepTimerLaneMigrationSourceReplan {
    let ticket = mask()
    defer { restore(ticket) }
    return unsafe migrateTimersAndReplanSource(
      from: &source, clock: clock, counter: counter, hardware: &hardware, into: output)
  }

  /// Interrupt-safe comparator disarm. The program-cancel pair is masked
  /// so a firing interrupt cannot consume the one-shot state between the
  /// lane's belief update and the hardware write.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func disarmComparatorInterrupts<Hardware: DeepDeadlineTimerHardware>(
    hardware: inout Hardware,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> Bool {
    let ticket = mask()
    defer { restore(ticket) }
    return disarmComparator(hardware: &hardware)
  }
}
