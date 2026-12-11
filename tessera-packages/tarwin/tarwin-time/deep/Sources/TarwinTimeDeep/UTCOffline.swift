import TarwinTime

/// Exact preflight evidence for moving one CPU's UTC timer queue to another
/// CPU during CPU offline. `ready` is the only state in which destructive
/// export may begin; every other case is pre-mutation refusal evidence.
public enum DeepUTCOfflineEvacuationPreflight: Equatable, Sendable {
  /// Both lane registrations are live Boot sources on distinct lanes, both
  /// registrations and queues agree on the exact nonzero queue identities
  /// they name, the output can hold every key remapping and the destination
  /// queue can accept the complete source occupancy.
  case ready
  /// Source and destination are the same lane. CPU-offline migration is
  /// ownership transfer between lanes, not copying inside one lane.
  case sameLane
  /// `sourceKey` is not a live Boot-domain registration of the source lane.
  case sourceRegistrationInvalid
  /// `destinationKey` is not a live Boot-domain registration of the
  /// destination lane.
  case destinationRegistrationInvalid
  /// The presented source queue is not the construction identity the plan
  /// binds. Migration would move another owner's UTC deadlines.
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
  /// Caller output cannot hold evidence for every UTC timer currently owned
  /// by the source queue.
  case outputTooSmall(required: Int, available: Int)
  /// The destination queue cannot accept the complete source occupancy
  /// because of clock meaning, free slots, generation space or wake capability.
  case destinationCannotAccept

  @_semantics("tarwin.context.any")
  public var isReady: Bool { self == .ready }
}

/// Exact outcome of UTC-queue CPU-offline evacuation. Cases after
/// `migrationRefused` mean the preflight contract was violated by broken
/// serialization or corrupted owner state; they are explicit evidence, never
/// silent loss of timer ownership.
public enum DeepUTCOfflineEvacuationOutcome: Equatable, Sendable {
  /// Every UTC timer moved and the source lane registration was withdrawn.
  /// The batch carries exact ownership-transfer evidence for owners rekeying
  /// their timer objects.
  case complete(DeepUTCTimerMigrationBatch)
  /// Destructive export never began. The embedded preflight case is the exact
  /// capacity or registration evidence that refused evacuation.
  case preflightRefused(DeepUTCOfflineEvacuationPreflight)
  /// Queue migration refused after exact preflight. Key evidence for the
  /// timers already moved remains exact in the batch.
  case migrationRefused(DeepUTCTimerMigrationBatch)
  /// Migration stopped before the source was empty even though preflight
  /// proved output and destination capacity for the whole occupancy.
  case incompleteMigration(DeepUTCTimerMigrationBatch)
  /// Migration completed but withdrawing the source registration failed.
  /// This is serialization or center-ownership corruption evidence: timer
  /// ownership is exact in the batch, but the offline lane still carries a
  /// registration and CPU offline cannot complete.
  case sourceWithdrawalFailed(DeepUTCTimerMigrationBatch)

  @_semantics("tarwin.context.any")
  public var complete: Bool {
    if case .complete = self { return true }
    return false
  }
}

/// A CPU-offline evacuation binding for one pair of per-CPU UTC queues.
/// The keys are the queues' already live deadline-center registrations: this
/// plan does not invent a destination registration, because the owner of a
/// per-CPU UTC queue is responsible for registering it when that CPU's lane
/// is constructed or readmitted. The source registration is withdrawn only
/// after every timer has moved or the source was already empty.
///
/// Use the preflight half as the `preflightExternal` evidence of
/// `deepEvacuateOfflineTimerLane` and the evacuation half inside its
/// `evacuateExternal` closure. Both halves revalidate registration identity,
/// exact queue identity and positive registration-token agreement under the
/// same serialization; a caller must not treat a preflight answer from
/// outside that serialization as permission to mutate.
public struct DeepUTCOfflineEvacuationPlan: Equatable, Sendable {
  /// Live Boot-domain registration of the source CPU's UTC queue.
  public let sourceKey: DeepDeadlineKey
  /// Live Boot-domain registration of the destination CPU's UTC queue.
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

  /// Prove that the complete UTC ownership transfer can succeed before any
  /// timer is exported. The output buffer is part of the proof because CPU
  /// offline is not complete when key-remap evidence itself has to be
  /// truncated. This method only reads queue and lane state; the buffer is
  /// present so its exact capacity cannot diverge from the storage later
  /// passed to `evacuate`.
  // Invariant: the two lanes and queues are distinct, pinned and serialized
  // together. The output buffer is the same fully writable storage the caller
  // will pass to `evacuate`; this method writes nothing to it.
  @_semantics("tarwin.context.any")
  @unsafe public func preflight(
    sourceQueue: borrowing DeepUTCTimerQueue,
    destinationQueue: borrowing DeepUTCTimerQueue,
    sourceLane: borrowing DeepTimerLane,
    destinationLane: borrowing DeepTimerLane,
    output: UnsafeMutableBufferPointer<DeepUTCTimerMigrationEntry>
  ) -> DeepUTCOfflineEvacuationPreflight {
    guard sourceLane.identities != destinationLane.identities else { return .sameLane }
    guard sourceLane.deadlineSourceDomain(sourceKey) == .boot else {
      return .sourceRegistrationInvalid
    }
    guard destinationLane.deadlineSourceDomain(destinationKey) == .boot else {
      return .destinationRegistrationInvalid
    }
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
    let required = sourceQueue.count
    guard output.count >= required else {
      return .outputTooSmall(required: required, available: output.count)
    }
    guard destinationQueue.canAcceptAllTimersForCPUOffline(from: sourceQueue) else {
      return .destinationCannotAccept
    }
    return .ready
  }

  /// Move the complete UTC queue ownership in the serialized CPU-offline
  /// operation. Source and destination projections are republished through
  /// their already live registrations, then the source registration is
  /// withdrawn. No architectural comparator is programmed here: CPU offline
  /// performs one destination-lane repair after every external owner has
  /// completed, while the quiesced source comparator was already disarmed on
  /// its own CPU.
  ///
  /// The preflight is repeated inside this operation because an answer sampled
  /// before the serialization was held is not evidence for this mutation.
  // Invariant: as `preflight`; additionally the whole output buffer is
  // writable and both queues remain pinned for the complete operation.
  @_semantics("tarwin.context.any")
  @unsafe public func evacuate(
    sourceQueue: inout DeepUTCTimerQueue,
    destinationQueue: inout DeepUTCTimerQueue,
    sourceLane: inout DeepTimerLane,
    destinationLane: inout DeepTimerLane,
    clock: SystemClocks, counter: UInt64,
    output: UnsafeMutableBufferPointer<DeepUTCTimerMigrationEntry>
  ) -> DeepUTCOfflineEvacuationOutcome {
    let preflight = unsafe preflight(
      sourceQueue: sourceQueue, destinationQueue: destinationQueue,
      sourceLane: sourceLane, destinationLane: destinationLane,
      output: output)
    guard preflight == .ready else { return .preflightRefused(preflight) }

    let batch = unsafe destinationQueue.migrateTimersAndPublish(
      from: &sourceQueue,
      sourceLane: &sourceLane, sourceKey: sourceKey,
      into: &destinationLane, key: destinationKey,
      clock: clock, counter: counter,
      output: output)
    if batch.refused { return .migrationRefused(batch) }
    guard batch.complete else { return .incompleteMigration(batch) }
    guard sourceLane.unregisterDeadlineSource(sourceKey) else {
      return .sourceWithdrawalFailed(batch)
    }
    return .complete(batch)
  }
}
