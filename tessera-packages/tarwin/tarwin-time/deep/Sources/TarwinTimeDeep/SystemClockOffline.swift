import TarwinTime

/// Exact preflight evidence for moving one external Monotonic or Boot
/// `OneShotTimers` queue away from a CPU whose lane is being taken offline.
/// This is the system-clock counterpart of the UTC and CPU-time adapters:
/// scheduler sleep queues and other wall-clock owners can prove complete
/// migration capacity without exposing their object ownership to the lane.
public enum DeepSystemClockOfflineEvacuationPreflight: Equatable, Sendable {
  /// Both lane registrations are live sources in the queue's clock domain,
  /// both registrations and queues agree on the exact nonzero queue
  /// identities they name, both queues really are in that clock domain, the
  /// output can hold every key remapping and the destination queue can
  /// accept the complete source occupancy.
  case ready
  /// Source and destination are the same lane. CPU-offline migration is
  /// ownership transfer between lanes, not copying inside one lane.
  case sameLane
  /// `sourceKey` is not a live registration of the plan's domain on the
  /// source lane.
  case sourceRegistrationInvalid
  /// `destinationKey` is not a live registration of the plan's domain on
  /// the destination lane.
  case destinationRegistrationInvalid
  /// The source queue's deadlines do not belong to the plan's Monotonic or
  /// Boot clock. Registering it anyway would reinterpret deadline meaning.
  case sourceClockMismatch
  /// The destination queue's deadlines do not belong to the plan's
  /// Monotonic or Boot clock.
  case destinationClockMismatch
  /// The presented source queue is not the construction identity the plan
  /// binds. Migration would move another owner's timers.
  case sourceQueueIdentityMismatch
  /// The presented destination queue is not the construction identity the
  /// plan binds.
  case destinationQueueIdentityMismatch
  /// The source lane registration is live but its token does not name the
  /// bound source queue, so it is not positive key/queue agreement evidence.
  case sourceRegistrationTokenMismatch
  /// The destination lane registration is live but its token does not name
  /// the bound destination queue.
  case destinationRegistrationTokenMismatch
  /// Caller output cannot hold evidence for every timer currently owned by
  /// the source queue.
  case outputTooSmall(required: Int, available: Int)
  /// The destination queue cannot accept the complete source occupancy
  /// because of clock binding, free slots, generation space or wake
  /// capability.
  case destinationCannotAccept

  @_semantics("tarwin.context.any")
  public var isReady: Bool { self == .ready }
}

/// Exact outcome of system-clock queue CPU-offline evacuation. Cases after
/// `migrationRefused` mean serialization or owner state broke the proven
/// preflight; already written key evidence remains exact.
public enum DeepSystemClockOfflineEvacuationOutcome: Equatable, Sendable {
  /// Every timer moved and the source lane registration was withdrawn.
  case complete(DeepTimerMigrationBatch)
  /// Destructive export never began. The embedded preflight case is the
  /// exact capacity, registration or clock-meaning evidence.
  case preflightRefused(DeepSystemClockOfflineEvacuationPreflight)
  /// Queue migration refused after exact preflight.
  case migrationRefused(DeepTimerMigrationBatch)
  /// Migration stopped before the source was empty even though preflight
  /// proved output and destination capacity for the whole occupancy.
  case incompleteMigration(DeepTimerMigrationBatch)
  /// Migration completed but withdrawing the source registration failed.
  case sourceWithdrawalFailed(DeepTimerMigrationBatch)

  @_semantics("tarwin.context.any")
  public var complete: Bool {
    if case .complete = self { return true }
    return false
  }
}

/// Project an external Monotonic or Boot queue's earliest closing window
/// into the matching lane domain. A queue clock mismatch or conversion
/// failure remains explicit unavailable evidence; a deadline is never
/// silently withdrawn or projected through the wrong clock meaning.
@_semantics("tarwin.context.any")
public func deepSystemClockQueuePublication(
  queue: borrowing OneShotTimers, domain: DeepDeadlineDomain,
  clock: SystemClocks, counter: UInt64
) -> DeepDeadlinePublication {
  let requiredDomain: TimerDomain = domain == .boot ? .boot : .monotonic
  guard queue.timerDomain == requiredDomain,
    let now = clock.read(counter: counter)
  else { return .unavailable }
  let plan = queue.nextWake(clock: clock, counter: counter, preparingSleep: false)
  return deepTimerLanePublication(plan, domain: domain, at: now)
}

// Invariant: writes at most `output.count` entries. The caller vouches that
// the output is writable and that the queues are distinct, pinned and
// serialized together.
@_semantics("tarwin.context.any")
@unsafe private func deepMigrateSystemClockQueueTimers(
  from source: inout OneShotTimers,
  into destination: inout OneShotTimers,
  domain: DeepDeadlineDomain,
  output: UnsafeMutableBufferPointer<DeepTimerMigrationEntry>
) -> DeepTimerMigrationBatch {
  var written = 0
  var refused = false
  migration: while written < output.count {
    guard let preview = source.peekEarliestForMigration() else { break migration }
    guard destination.canAcceptMigration(preview, from: source) else {
      refused = true
      break migration
    }
    guard let record = source.takeEarliestForMigration(),
      let migrated = destination.armMigrated(record, from: source)
    else {
      refused = true
      break migration
    }
    unsafe output[written] = DeepTimerMigrationEntry(
      domain: domain, cookie: record.cookie,
      source: DeepTimerKey(domain: domain, timer: record.key),
      destination: DeepTimerKey(domain: domain, timer: migrated))
    written += 1
  }
  return DeepTimerMigrationBatch(moved: written, remaining: source.count, refused: refused)
}

/// A CPU-offline evacuation binding for one pair of external Monotonic or
/// Boot queues. Scheduler sleep queues and other system-clock owners use
/// this adapter when their per-CPU projection registration must move with a
/// lane. UTC uses `DeepUTCOfflineEvacuationPlan` instead because only its
/// Boot projection moves, and CPU-time queues use their accounting-specific
/// plans because Monotonic is only their retest clock.
public struct DeepSystemClockOfflineEvacuationPlan: Equatable, Sendable {
  /// Clock domain of both queues and both deadline-center registrations.
  public let domain: DeepDeadlineDomain
  /// Live registration of the source lane's external queue projection.
  public let sourceKey: DeepDeadlineKey
  /// Live registration of the destination lane's external queue projection.
  public let destinationKey: DeepDeadlineKey
  /// Nonzero construction identity of the exact source queue. The source
  /// registration token must carry the same value.
  public let sourceQueueIdentity: UInt64
  /// Nonzero construction identity of the exact destination queue. The
  /// destination registration token must carry the same value.
  public let destinationQueueIdentity: UInt64

  @_semantics("tarwin.context.any")
  public init?(
    domain: DeepDeadlineDomain, sourceKey: DeepDeadlineKey, destinationKey: DeepDeadlineKey,
    sourceQueueIdentity: UInt64, destinationQueueIdentity: UInt64
  ) {
    guard sourceQueueIdentity != 0, destinationQueueIdentity != 0 else { return nil }
    self.domain = domain
    self.sourceKey = sourceKey
    self.destinationKey = destinationKey
    self.sourceQueueIdentity = sourceQueueIdentity
    self.destinationQueueIdentity = destinationQueueIdentity
  }

  private var timerDomain: TimerDomain {
    domain == .boot ? .boot : .monotonic
  }

  /// Prove that the complete ownership transfer can succeed before any
  /// timer is exported. The output buffer is part of the proof because CPU
  /// offline is not complete when key-remap evidence itself is truncated.
  // Invariant: the lanes and queues are distinct, pinned and serialized
  // together. The output buffer is the same fully writable storage later
  // passed to `evacuate`; this method writes nothing to it.
  @_semantics("tarwin.context.any")
  @unsafe public func preflight(
    sourceQueue: borrowing OneShotTimers,
    destinationQueue: borrowing OneShotTimers,
    sourceLane: borrowing DeepTimerLane,
    destinationLane: borrowing DeepTimerLane,
    output: UnsafeMutableBufferPointer<DeepTimerMigrationEntry>
  ) -> DeepSystemClockOfflineEvacuationPreflight {
    guard sourceLane.identities != destinationLane.identities else { return .sameLane }
    guard sourceLane.deadlineSourceDomain(sourceKey) == domain else {
      return .sourceRegistrationInvalid
    }
    guard destinationLane.deadlineSourceDomain(destinationKey) == domain else {
      return .destinationRegistrationInvalid
    }
    guard sourceQueue.timerDomain == timerDomain else { return .sourceClockMismatch }
    guard destinationQueue.timerDomain == timerDomain else { return .destinationClockMismatch }
    guard sourceQueue.queueIdentity == sourceQueueIdentity else {
      return .sourceQueueIdentityMismatch
    }
    guard destinationQueue.queueIdentity == destinationQueueIdentity else {
      return .destinationQueueIdentityMismatch
    }
    guard sourceLane.deadlineSourceToken(sourceKey) == sourceQueueIdentity else {
      return .sourceRegistrationTokenMismatch
    }
    guard destinationLane.deadlineSourceToken(destinationKey) == destinationQueueIdentity else {
      return .destinationRegistrationTokenMismatch
    }
    guard output.count >= sourceQueue.count else {
      return .outputTooSmall(required: sourceQueue.count, available: output.count)
    }
    guard destinationQueue.canAcceptAllTimersForCPUOffline(from: sourceQueue) else {
      return .destinationCannotAccept
    }
    return .ready
  }

  /// Publish one bound external queue's current projection through its
  /// already validated live lane registration. A key outside the plan is
  /// rejected without mutation. For a bound key, queue or registration-token
  /// identity or clock-meaning mismatch publishes explicit unavailable
  /// evidence when the key is live and reports false publication evidence:
  /// the projection of one queue is never accepted as another queue's clock
  /// evidence.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func publish(
    queue: borrowing OneShotTimers,
    into lane: inout DeepTimerLane, key: DeepDeadlineKey,
    clock: SystemClocks, counter: UInt64
  ) -> Bool {
    guard lane.deadlineSourceDomain(key) == domain else { return false }
    let boundIdentity: UInt64
    if key == sourceKey {
      boundIdentity = sourceQueueIdentity
    } else if key == destinationKey {
      boundIdentity = destinationQueueIdentity
    } else {
      return false
    }
    let identityMatches = queue.timerDomain == timerDomain
      && queue.queueIdentity == boundIdentity
      && lane.deadlineSourceToken(key) == boundIdentity
    let publication = identityMatches
      ? deepSystemClockQueuePublication(
        queue: queue, domain: domain, clock: clock, counter: counter)
      : .unavailable
    let published = lane.publishDeadlineSource(key, publication: publication)
    return identityMatches && published
  }

  /// Move the complete queue ownership in the serialized CPU-offline
  /// operation, republish both projections, and withdraw the source lane
  /// registration. No architectural comparator is programmed here: CPU
  /// offline performs one destination-lane repair after every external
  /// owner has completed, while the quiesced source comparator was already
  /// disarmed on its own CPU.
  // Invariant: as `preflight`; additionally the whole output buffer is
  // writable and both queues remain pinned for the complete operation.
  @_semantics("tarwin.context.any")
  @unsafe public func evacuate(
    sourceQueue: inout OneShotTimers,
    destinationQueue: inout OneShotTimers,
    sourceLane: inout DeepTimerLane,
    destinationLane: inout DeepTimerLane,
    clock: SystemClocks, counter: UInt64,
    output: UnsafeMutableBufferPointer<DeepTimerMigrationEntry>
  ) -> DeepSystemClockOfflineEvacuationOutcome {
    let preflight = unsafe preflight(
      sourceQueue: sourceQueue, destinationQueue: destinationQueue,
      sourceLane: sourceLane, destinationLane: destinationLane,
      output: output)
    guard preflight == .ready else { return .preflightRefused(preflight) }

    let batch = unsafe deepMigrateSystemClockQueueTimers(
      from: &sourceQueue, into: &destinationQueue, domain: domain, output: output)
    if batch.moved != 0 {
      _ = publish(
        queue: sourceQueue, into: &sourceLane, key: sourceKey,
        clock: clock, counter: counter)
      _ = publish(
        queue: destinationQueue, into: &destinationLane, key: destinationKey,
        clock: clock, counter: counter)
    }
    if batch.refused { return .migrationRefused(batch) }
    guard batch.complete else { return .incompleteMigration(batch) }
    guard sourceLane.unregisterDeadlineSource(sourceKey) else {
      return .sourceWithdrawalFailed(batch)
    }
    return .complete(batch)
  }
}

/// The result of a foreign-CPU system-clock migration batch. Both comparator
/// needs are sampled only after exact queue migration and both center
/// publications complete. Nil means no timer moved, so neither lane's
/// comparator evidence changed in this operation.
public struct DeepSystemClockMigrationRemote: Equatable, Sendable {
  public let batch: DeepTimerMigrationBatch
  public let sourceNeed, destinationNeed: DeepRemoteComparatorNeed?

  @_semantics("tarwin.context.any")
  public init(
    batch: DeepTimerMigrationBatch,
    sourceNeed: DeepRemoteComparatorNeed?, destinationNeed: DeepRemoteComparatorNeed?
  ) {
    self.batch = batch
    self.sourceNeed = sourceNeed
    self.destinationNeed = destinationNeed
  }
}

/// The result of a source-owner system-clock migration batch. The source
/// comparator update is serialized with the ownership transfer exactly as in
/// the destination-owner form, while `destinationNeed` is the kick evidence
/// owed to the foreign destination owner. Nil destination evidence means no
/// timer moved, so the destination center did not change in this operation.
public struct DeepSystemClockMigrationSourceReplan {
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

/// A bounded scheduler-migration binding for one pair of external Monotonic
/// or Boot queues. Unlike CPU offline this is a batch operation: output size
/// bounds how much work one serialized migration performs, while exact timer
/// ownership, projection publication and remote-owner evidence remain part
/// of the same operation.
public struct DeepSystemClockMigrationPlan: Equatable, Sendable {
  /// Clock domain of both queues and both deadline-center registrations.
  public let domain: DeepDeadlineDomain
  /// Live registration of the source lane's external queue projection.
  public let sourceKey: DeepDeadlineKey
  /// Live registration of the destination lane's external queue projection.
  public let destinationKey: DeepDeadlineKey
  /// Nonzero construction identity of the exact source queue. The source
  /// registration token must carry the same value.
  public let sourceQueueIdentity: UInt64
  /// Nonzero construction identity of the exact destination queue. The
  /// destination registration token must carry the same value.
  public let destinationQueueIdentity: UInt64

  @_semantics("tarwin.context.any")
  public init?(
    domain: DeepDeadlineDomain, sourceKey: DeepDeadlineKey, destinationKey: DeepDeadlineKey,
    sourceQueueIdentity: UInt64, destinationQueueIdentity: UInt64
  ) {
    guard sourceQueueIdentity != 0, destinationQueueIdentity != 0 else { return nil }
    self.domain = domain
    self.sourceKey = sourceKey
    self.destinationKey = destinationKey
    self.sourceQueueIdentity = sourceQueueIdentity
    self.destinationQueueIdentity = destinationQueueIdentity
  }

  private var timerDomain: TimerDomain {
    domain == .boot ? .boot : .monotonic
  }

  /// Validate clock meaning, exact queue identity, positive registration
  /// token agreement and both live lane registrations without moving any
  /// timer. Batch capacity is deliberately not part of this validation:
  /// ordinary scheduler migration is bounded rather than all-or-nothing.
  @_semantics("tarwin.context.any")
  public func validate(
    sourceQueue: borrowing OneShotTimers,
    destinationQueue: borrowing OneShotTimers,
    sourceLane: borrowing DeepTimerLane,
    destinationLane: borrowing DeepTimerLane
  ) -> Bool {
    sourceLane.identities != destinationLane.identities
      && sourceLane.deadlineSourceDomain(sourceKey) == domain
      && destinationLane.deadlineSourceDomain(destinationKey) == domain
      && sourceQueue.timerDomain == timerDomain
      && destinationQueue.timerDomain == timerDomain
      && sourceQueue.queueIdentity == sourceQueueIdentity
      && destinationQueue.queueIdentity == destinationQueueIdentity
      && sourceLane.deadlineSourceToken(sourceKey) == sourceQueueIdentity
      && destinationLane.deadlineSourceToken(destinationKey) == destinationQueueIdentity
  }

  /// Validate the binding, move one bounded batch and republish both lane
  /// projections when ownership changed. This private half is shared by the
  /// foreign-CPU evidence form and both owner-local comparator forms so all
  /// three describe exactly the same post-migration center state.
  // Invariant: writes at most `output.count` entries. The caller vouches the
  // output is writable and both queues/lanes are distinct, pinned and
  // serialized together.
  @_semantics("tarwin.context.any")
  @unsafe private func migrateAndPublishBatch(
    sourceQueue: inout OneShotTimers,
    destinationQueue: inout OneShotTimers,
    sourceLane: inout DeepTimerLane,
    destinationLane: inout DeepTimerLane,
    clock: SystemClocks, counter: UInt64,
    output: UnsafeMutableBufferPointer<DeepTimerMigrationEntry>
  ) -> DeepTimerMigrationBatch {
    guard validate(
      sourceQueue: sourceQueue, destinationQueue: destinationQueue,
      sourceLane: sourceLane, destinationLane: destinationLane)
    else {
      return DeepTimerMigrationBatch(moved: 0, remaining: sourceQueue.count, refused: true)
    }
    let batch = unsafe deepMigrateSystemClockQueueTimers(
      from: &sourceQueue, into: &destinationQueue, domain: domain, output: output)
    guard batch.moved != 0 else { return batch }
    _ = sourceLane.publishDeadlineSource(
      sourceKey,
      publication: deepSystemClockQueuePublication(
        queue: sourceQueue, domain: domain, clock: clock, counter: counter))
    _ = destinationLane.publishDeadlineSource(
      destinationKey,
      publication: deepSystemClockQueuePublication(
        queue: destinationQueue, domain: domain, clock: clock, counter: counter))
    return batch
  }

  /// Move up to `output.count` exact timers from a CPU other than either
  /// lane owner, republish both projections and return independent comparator
  /// evidence for both owners. Validation happens before destructive export;
  /// `refused` with zero movement is wrong registration, queue-identity or
  /// clock-meaning evidence. No owner comparator is written here.
  // Invariant: as `migrateAndPublishBatch`.
  @_semantics("tarwin.context.any")
  @unsafe public func migrateAndRemoteNeed(
    sourceQueue: inout OneShotTimers,
    destinationQueue: inout OneShotTimers,
    sourceLane: inout DeepTimerLane,
    destinationLane: inout DeepTimerLane,
    clock: SystemClocks, counter: UInt64,
    output: UnsafeMutableBufferPointer<DeepTimerMigrationEntry>
  ) -> DeepSystemClockMigrationRemote {
    let batch = unsafe migrateAndPublishBatch(
      sourceQueue: &sourceQueue, destinationQueue: &destinationQueue,
      sourceLane: &sourceLane, destinationLane: &destinationLane,
      clock: clock, counter: counter, output: output)
    guard batch.moved != 0 else {
      return DeepSystemClockMigrationRemote(
        batch: batch, sourceNeed: nil, destinationNeed: nil)
    }
    return DeepSystemClockMigrationRemote(
      batch: batch,
      sourceNeed: deepRemoteComparatorNeed(clock: clock, lane: sourceLane, counter: counter),
      destinationNeed: deepRemoteComparatorNeed(
        clock: clock, lane: destinationLane, counter: counter))
  }

  /// Move one bounded batch, republish both lanes and reprogram the
  /// destination CPU's comparator before returning. This is the
  /// destination-owner form of scheduler migration: migration, projection
  /// publication and hardware repair are one serialized operation, so a
  /// migrated earlier window cannot wait for a separate comparator call and
  /// a comparator interrupt cannot observe the queue move without its center
  /// projection. Only destination hardware is touched. A live source CPU
  /// remains responsible for its own comparator transition; an offline
  /// source is disarmed by the offline transition.
  ///
  /// Validation failure is nondestructive batch evidence. The destination
  /// lane's comparator is still repaired from its unchanged center because
  /// the invocation is serialized with that lane and may itself be the first
  /// evidence that earlier comparator state was lost; no queue or center
  /// mutation is invented to do so.
  // Invariant: as `migrateAndPublishBatch`; hardware is destination hardware.
  @_semantics("tarwin.context.any")
  @unsafe public func migrateAndReplan<Hardware: DeepDeadlineTimerHardware>(
    sourceQueue: inout OneShotTimers,
    destinationQueue: inout OneShotTimers,
    sourceLane: inout DeepTimerLane,
    destinationLane: inout DeepTimerLane,
    clock: SystemClocks, counter: UInt64, hardware: inout Hardware,
    output: UnsafeMutableBufferPointer<DeepTimerMigrationEntry>
  ) -> DeepTimerReplanResult<DeepTimerMigrationBatch> {
    let batch = unsafe migrateAndPublishBatch(
      sourceQueue: &sourceQueue, destinationQueue: &destinationQueue,
      sourceLane: &sourceLane, destinationLane: &destinationLane,
      clock: clock, counter: counter, output: output)
    let update = destinationLane.replanComparator(clock: clock, hardware: &hardware)
    return DeepTimerReplanResult(mutation: batch, comparator: update)
  }

  /// Interrupt-safe form of `migrateAndReplan`. The mask covers validation,
  /// destructive ownership transfer, both center publications and the
  /// destination comparator program; the exact caller token is restored once
  /// after every outcome. This is same-CPU exclusion for the destination
  /// lane only: foreign-owner migration still uses `migrateAndRemoteNeed`
  /// because one CPU's mask never owns another CPU's comparator.
  // Invariant: as `migrateAndReplan`.
  @_semantics("tarwin.context.any")
  @unsafe public func migrateAndReplanInterrupts<Hardware: DeepDeadlineTimerHardware>(
    sourceQueue: inout OneShotTimers,
    destinationQueue: inout OneShotTimers,
    sourceLane: inout DeepTimerLane,
    destinationLane: inout DeepTimerLane,
    clock: SystemClocks, counter: UInt64, hardware: inout Hardware,
    output: UnsafeMutableBufferPointer<DeepTimerMigrationEntry>,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> DeepTimerReplanResult<DeepTimerMigrationBatch> {
    let ticket = mask()
    defer { restore(ticket) }
    return unsafe migrateAndReplan(
      sourceQueue: &sourceQueue, destinationQueue: &destinationQueue,
      sourceLane: &sourceLane, destinationLane: &destinationLane,
      clock: clock, counter: counter, hardware: &hardware, output: output)
  }

  /// Move one bounded batch while running on the source CPU, republish both
  /// lanes and repair the source comparator before returning. This is the
  /// source-owner form of scheduler migration: the source cannot keep a
  /// stale program for the exported earliest window while ownership,
  /// projection and hardware state are still serialized. Only source
  /// hardware is touched. The destination owner receives exact kick evidence
  /// when movement occurred; validation failure remains nondestructive and
  /// carries no destination evidence, while the serialized source lane still
  /// repairs comparator state already proven by its unchanged center.
  // Invariant: as `migrateAndPublishBatch`; hardware is source hardware.
  @_semantics("tarwin.context.any")
  @unsafe public func migrateAndReplanSource<Hardware: DeepDeadlineTimerHardware>(
    sourceQueue: inout OneShotTimers,
    destinationQueue: inout OneShotTimers,
    sourceLane: inout DeepTimerLane,
    destinationLane: inout DeepTimerLane,
    clock: SystemClocks, counter: UInt64, hardware: inout Hardware,
    output: UnsafeMutableBufferPointer<DeepTimerMigrationEntry>
  ) -> DeepSystemClockMigrationSourceReplan {
    let batch = unsafe migrateAndPublishBatch(
      sourceQueue: &sourceQueue, destinationQueue: &destinationQueue,
      sourceLane: &sourceLane, destinationLane: &destinationLane,
      clock: clock, counter: counter, output: output)
    let update = sourceLane.replanComparator(clock: clock, hardware: &hardware)
    return DeepSystemClockMigrationSourceReplan(
      batch: batch, comparator: update,
      destinationNeed: batch.moved == 0
        ? nil
        : deepRemoteComparatorNeed(clock: clock, lane: destinationLane, counter: counter))
  }

  /// Interrupt-safe form of `migrateAndReplanSource`. The mask covers
  /// validation, destructive ownership transfer, both center publications,
  /// the source comparator program and destination kick evidence; the exact
  /// caller token is restored once after every outcome. This is same-CPU
  /// exclusion for the source lane only.
  // Invariant: as `migrateAndReplanSource`.
  @_semantics("tarwin.context.any")
  @unsafe public func migrateAndReplanSourceInterrupts<Hardware: DeepDeadlineTimerHardware>(
    sourceQueue: inout OneShotTimers,
    destinationQueue: inout OneShotTimers,
    sourceLane: inout DeepTimerLane,
    destinationLane: inout DeepTimerLane,
    clock: SystemClocks, counter: UInt64, hardware: inout Hardware,
    output: UnsafeMutableBufferPointer<DeepTimerMigrationEntry>,
    mask: () -> UInt64, restore: (UInt64) -> Void
  ) -> DeepSystemClockMigrationSourceReplan {
    let ticket = mask()
    defer { restore(ticket) }
    return unsafe migrateAndReplanSource(
      sourceQueue: &sourceQueue, destinationQueue: &destinationQueue,
      sourceLane: &sourceLane, destinationLane: &destinationLane,
      clock: clock, counter: counter, hardware: &hardware, output: output)
  }
}
