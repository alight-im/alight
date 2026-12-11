import TarwinTime

/// Exact preflight evidence for moving one CPU-time timer queue away from a
/// CPU whose lane is being taken offline. `ready` is the only state in which
/// destructive export may begin; every other case is pre-mutation refusal
/// evidence.
public enum DeepCPUTimerOfflineEvacuationPreflight: Equatable, Sendable {
  /// Both lane registrations are live Monotonic sources on distinct lanes,
  /// both registrations and queues agree on the exact nonzero queue
  /// identities they name, the output can hold every key remapping and the
  /// destination queue can accept the complete source occupancy.
  case ready
  /// Source and destination are the same lane. CPU-offline migration is
  /// ownership transfer between lanes, not copying inside one lane.
  case sameLane
  /// `sourceKey` is not a live Monotonic-domain registration of the source
  /// lane.
  case sourceRegistrationInvalid
  /// `destinationKey` is not a live Monotonic-domain registration of the
  /// destination lane.
  case destinationRegistrationInvalid
  /// The presented source queue is not the construction identity the plan
  /// binds. Migration would move another owner's consumed-CPU deadlines.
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
  /// Caller output cannot hold evidence for every CPU-time timer currently
  /// owned by the source queue.
  case outputTooSmall(required: Int, available: Int)
  /// The destination queue cannot accept the complete source occupancy
  /// because of measured-clock identity, free slots or generation space.
  case destinationCannotAccept

  @_semantics("tarwin.context.any")
  public var isReady: Bool { self == .ready }
}

/// Exact outcome of CPU-time queue CPU-offline evacuation. Migration failure
/// after a proven preflight is corruption evidence rather than capacity
/// evidence; ownership-transfer entries already written remain exact.
public enum DeepCPUTimerOfflineEvacuationOutcome: Equatable, Sendable {
  /// Every timer moved and the source lane registration was withdrawn.
  case complete(DeepCPUTimerMigrationBatch)
  /// Destructive export never began. The embedded preflight case is the
  /// exact capacity or registration evidence that refused evacuation.
  case preflightRefused(DeepCPUTimerOfflineEvacuationPreflight)
  /// The kernel clock could not supply the Monotonic instant needed to
  /// republish CPU-time projections. No timer was exported.
  case clockUnreadable
  /// Queue migration refused after exact preflight.
  case migrationRefused(DeepCPUTimerMigrationBatch)
  /// Migration stopped before the source was empty even though preflight
  /// proved output and destination capacity for the whole occupancy.
  case incompleteMigration(DeepCPUTimerMigrationBatch)
  /// Migration completed but withdrawing the source registration failed.
  case sourceWithdrawalFailed(DeepCPUTimerMigrationBatch)

  @_semantics("tarwin.context.any")
  public var complete: Bool {
    if case .complete = self { return true }
    return false
  }
}

@safe
private struct DeepCPUTimerOfflinePreflightInput {
  static func validate(
    sourceCount: Int,
    sourceLane: borrowing DeepTimerLane,
    destinationLane: borrowing DeepTimerLane,
    sourceKey: DeepDeadlineKey,
    destinationKey: DeepDeadlineKey,
    sourceQueueIdentity: UInt64,
    destinationQueueIdentity: UInt64,
    sourceQueueIdentityMatches: Bool,
    destinationQueueIdentityMatches: Bool,
    outputCount: Int,
    destinationCanAccept: Bool
  ) -> DeepCPUTimerOfflineEvacuationPreflight {
    guard sourceLane.identities != destinationLane.identities else { return .sameLane }
    guard sourceLane.deadlineSourceDomain(sourceKey) == .monotonic else {
      return .sourceRegistrationInvalid
    }
    guard destinationLane.deadlineSourceDomain(destinationKey) == .monotonic else {
      return .destinationRegistrationInvalid
    }
    guard sourceQueueIdentityMatches else { return .sourceQueueIdentityMismatch }
    guard destinationQueueIdentityMatches else { return .destinationQueueIdentityMismatch }
    guard sourceLane.deadlineSourceToken(sourceKey) == sourceQueueIdentity else {
      return .sourceRegistrationTokenMismatch
    }
    guard destinationLane.deadlineSourceToken(destinationKey) == destinationQueueIdentity else {
      return .destinationRegistrationTokenMismatch
    }
    guard outputCount >= sourceCount else {
      return .outputTooSmall(required: sourceCount, available: outputCount)
    }
    guard destinationCanAccept else { return .destinationCannotAccept }
    return .ready
  }
}

/// A CPU-offline evacuation binding for one pair of per-lane ThreadCpu
/// queues. Migration never reinterprets a deadline as architectural time:
/// consumed ThreadCpu nanoseconds remain the clock of ownership, while the
/// supplied accounting snapshot is used only to republish both Monotonic
/// retest projections coherently.
///
/// Use the preflight half as the `preflightExternal` evidence of
/// `deepEvacuateOfflineTimerLane` and the evacuation half inside its
/// `evacuateExternal` closure. Both halves revalidate queue identity and
/// key/queue registration agreement under the same serialization; a preflight
/// answer sampled outside that serialization is not permission to mutate.
public struct DeepThreadCPUOfflineEvacuationPlan: Equatable, Sendable {
  /// Live Monotonic-domain registration of the source lane's ThreadCpu
  /// accounting projection.
  public let sourceKey: DeepDeadlineKey
  /// Live Monotonic-domain registration of the destination lane's ThreadCpu
  /// accounting projection.
  public let destinationKey: DeepDeadlineKey
  /// Nonzero construction identity of the exact source queue. The source
  /// registration token must carry the same value.
  public let sourceQueueIdentity: UInt64
  /// Nonzero construction identity of the exact destination queue. The
  /// destination registration token must carry the same value.
  public let destinationQueueIdentity: UInt64

  @_semantics("tarwin.context.any")
  public init?(
    sourceKey: DeepDeadlineKey, destinationKey: DeepDeadlineKey,
    sourceQueueIdentity: UInt64, destinationQueueIdentity: UInt64
  ) {
    guard sourceQueueIdentity != 0, destinationQueueIdentity != 0 else { return nil }
    self.sourceKey = sourceKey
    self.destinationKey = destinationKey
    self.sourceQueueIdentity = sourceQueueIdentity
    self.destinationQueueIdentity = destinationQueueIdentity
  }

  /// Prove that the complete ownership transfer can succeed before any
  /// timer is exported. The output buffer is part of the proof because CPU
  /// offline is not complete when key-remap evidence itself is truncated.
  // Invariant: the lanes and queues are distinct, pinned and serialized
  // together. The output buffer is the same fully writable storage later
  // passed to `evacuate`; this method writes nothing to it.
  @_semantics("tarwin.context.any")
  @unsafe public func preflight(
    sourceQueue: borrowing DeepThreadCPUTimerQueue,
    destinationQueue: borrowing DeepThreadCPUTimerQueue,
    sourceLane: borrowing DeepTimerLane,
    destinationLane: borrowing DeepTimerLane,
    output: UnsafeMutableBufferPointer<DeepCPUTimerMigrationEntry>
  ) -> DeepCPUTimerOfflineEvacuationPreflight {
    DeepCPUTimerOfflinePreflightInput.validate(
      sourceCount: sourceQueue.count,
      sourceLane: sourceLane, destinationLane: destinationLane,
      sourceKey: sourceKey, destinationKey: destinationKey,
      sourceQueueIdentity: sourceQueueIdentity,
      destinationQueueIdentity: destinationQueueIdentity,
      sourceQueueIdentityMatches: sourceQueue.queueIdentity == sourceQueueIdentity,
      destinationQueueIdentityMatches: destinationQueue.queueIdentity == destinationQueueIdentity,
      outputCount: output.count,
      destinationCanAccept: destinationQueue.canAcceptAllTimersForCPUOffline(
        from: sourceQueue))
  }

  /// Move the complete ThreadCpu queue ownership in the serialized
  /// CPU-offline operation. `consumedCPUTime` is the scheduler's coherent
  /// sample for this thread; nil is missing accounting evidence and becomes
  /// uncertainty in both projections, never a dropped or reinterpreted
  /// deadline. No architectural comparator is programmed here: CPU offline
  /// performs one destination-lane repair after every external owner has
  /// completed.
  // Invariant: as `preflight`; additionally the whole output buffer is
  // writable and both queues remain pinned for the complete operation.
  @_semantics("tarwin.context.any")
  @unsafe public func evacuate(
    sourceQueue: inout DeepThreadCPUTimerQueue,
    destinationQueue: inout DeepThreadCPUTimerQueue,
    sourceLane: inout DeepTimerLane,
    destinationLane: inout DeepTimerLane,
    clock: SystemClocks, counter: UInt64,
    consumedCPUTime: UInt64?,
    output: UnsafeMutableBufferPointer<DeepCPUTimerMigrationEntry>
  ) -> DeepCPUTimerOfflineEvacuationOutcome {
    let preflight = unsafe preflight(
      sourceQueue: sourceQueue, destinationQueue: destinationQueue,
      sourceLane: sourceLane, destinationLane: destinationLane,
      output: output)
    guard preflight == .ready else { return .preflightRefused(preflight) }
    guard let now = clock.read(counter: counter) else { return .clockUnreadable }

    let batch = unsafe destinationQueue.migrateTimersAndPublish(
      from: &sourceQueue,
      sourceLane: &sourceLane, sourceKey: sourceKey,
      into: &destinationLane, key: destinationKey,
      consumedCPUTime: consumedCPUTime, at: now,
      output: output)
    if batch.refused { return .migrationRefused(batch) }
    guard batch.complete else { return .incompleteMigration(batch) }
    guard sourceLane.unregisterDeadlineSource(sourceKey) else {
      return .sourceWithdrawalFailed(batch)
    }
    return .complete(batch)
  }
}

/// A CPU-offline evacuation binding for one pair of per-lane ProcessCpu
/// queues. The process accounting sample carries aggregate consumption and
/// active-consumer concurrency together, so both lane projections use one
/// coherent instant rather than a pair of independently sampled scheduler
/// facts.
public struct DeepProcessCPUOfflineEvacuationPlan: Equatable, Sendable {
  /// Live Monotonic-domain registration of the source lane's ProcessCpu
  /// accounting projection.
  public let sourceKey: DeepDeadlineKey
  /// Live Monotonic-domain registration of the destination lane's ProcessCpu
  /// accounting projection.
  public let destinationKey: DeepDeadlineKey
  /// Nonzero construction identity of the exact source queue. The source
  /// registration token must carry the same value.
  public let sourceQueueIdentity: UInt64
  /// Nonzero construction identity of the exact destination queue. The
  /// destination registration token must carry the same value.
  public let destinationQueueIdentity: UInt64

  @_semantics("tarwin.context.any")
  public init?(
    sourceKey: DeepDeadlineKey, destinationKey: DeepDeadlineKey,
    sourceQueueIdentity: UInt64, destinationQueueIdentity: UInt64
  ) {
    guard sourceQueueIdentity != 0, destinationQueueIdentity != 0 else { return nil }
    self.sourceKey = sourceKey
    self.destinationKey = destinationKey
    self.sourceQueueIdentity = sourceQueueIdentity
    self.destinationQueueIdentity = destinationQueueIdentity
  }

  /// Prove that the complete ownership transfer can succeed before any
  /// timer is exported, including exact key-remap output capacity.
  // Invariant: as `DeepThreadCPUOfflineEvacuationPlan.preflight`.
  @_semantics("tarwin.context.any")
  @unsafe public func preflight(
    sourceQueue: borrowing DeepProcessCPUTimerQueue,
    destinationQueue: borrowing DeepProcessCPUTimerQueue,
    sourceLane: borrowing DeepTimerLane,
    destinationLane: borrowing DeepTimerLane,
    output: UnsafeMutableBufferPointer<DeepCPUTimerMigrationEntry>
  ) -> DeepCPUTimerOfflineEvacuationPreflight {
    DeepCPUTimerOfflinePreflightInput.validate(
      sourceCount: sourceQueue.count,
      sourceLane: sourceLane, destinationLane: destinationLane,
      sourceKey: sourceKey, destinationKey: destinationKey,
      sourceQueueIdentity: sourceQueueIdentity,
      destinationQueueIdentity: destinationQueueIdentity,
      sourceQueueIdentityMatches: sourceQueue.queueIdentity == sourceQueueIdentity,
      destinationQueueIdentityMatches: destinationQueue.queueIdentity == destinationQueueIdentity,
      outputCount: output.count,
      destinationCanAccept: destinationQueue.canAcceptAllTimersForCPUOffline(
        from: sourceQueue))
  }

  /// Move the complete ProcessCpu queue ownership in the serialized
  /// CPU-offline operation. `sample` is the scheduler's coherent process
  /// accounting sample; nil is explicit uncertainty in both projections. No
  /// comparator hardware is written here.
  // Invariant: as `preflight`; additionally the whole output buffer is
  // writable and both queues remain pinned for the complete operation.
  @_semantics("tarwin.context.any")
  @unsafe public func evacuate(
    sourceQueue: inout DeepProcessCPUTimerQueue,
    destinationQueue: inout DeepProcessCPUTimerQueue,
    sourceLane: inout DeepTimerLane,
    destinationLane: inout DeepTimerLane,
    clock: SystemClocks, counter: UInt64,
    sample: ProcessCPUAccountingSample?,
    output: UnsafeMutableBufferPointer<DeepCPUTimerMigrationEntry>
  ) -> DeepCPUTimerOfflineEvacuationOutcome {
    let preflight = unsafe preflight(
      sourceQueue: sourceQueue, destinationQueue: destinationQueue,
      sourceLane: sourceLane, destinationLane: destinationLane,
      output: output)
    guard preflight == .ready else { return .preflightRefused(preflight) }
    guard let now = clock.read(counter: counter) else { return .clockUnreadable }

    let batch = unsafe destinationQueue.migrateTimersAndPublish(
      from: &sourceQueue,
      sourceLane: &sourceLane, sourceKey: sourceKey,
      into: &destinationLane, key: destinationKey,
      sample: sample, at: now,
      output: output)
    if batch.refused { return .migrationRefused(batch) }
    guard batch.complete else { return .incompleteMigration(batch) }
    guard sourceLane.unregisterDeadlineSource(sourceKey) else {
      return .sourceWithdrawalFailed(batch)
    }
    return .complete(batch)
  }
}
