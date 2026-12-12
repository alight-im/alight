// §24.4 live-migration session composition. The transfer types move machine
// state and the control plane moves ownership decisions; a session is the
// one place both exist, so it is the only place they can diverge. The
// composition rule is lockstep: every control record applied here moves the
// transfer it speaks for in the same operation, and every emission the
// control plane makes is grounded in the transfer's own evidence. Nothing
// else may drive either half — a caller that mutates the transfer or the
// control plane directly re-creates the divergence this type exists to
// prevent, so both halves are exposed read-only.

/// The source end of one live-migration session. Ordering of the ownership
/// move is exact: the destination's prepared record first proves the complete
/// machine is installed and verified, then the caller's fencing and durability
/// evidence commits the checkpoint, and only then does the commit record
/// exist. A commit record emitted before the checkpoint committed would assert
/// an ownership move that had not happened; a checkpoint committed without the
/// record would leave the destination unable to act on it. The record is the
/// evidence the destination acts on, so the two are one indivisible step here.
public struct MigrationSourceSession: Sendable {
  public private(set) var transfer: MigrationSourceTransfer
  public private(set) var control: MigrationSourceControl

  public init?(transfer: MigrationSourceTransfer) {
    control = MigrationSourceControl(epoch: transfer.epoch)
    self.transfer = transfer
  }

  // The data plane forwards unchanged: memory and stopped-state frames move
  // no ownership, so the transfer's own emission operations are the session's.
  // The ownership-moving operations — prepare, commit, abort, retire — are
  // not forwarded; they exist only in the lockstep forms below.

  public mutating func beginPrecopy(
    read: (UInt64) -> [UInt8]?,
    cancellation: () -> Bool = { false },
    emit: (MigrationFrame, [UInt8]) -> Bool
  ) -> Bool {
    transfer.beginPrecopy(read: read, cancellation: cancellation, emit: emit)
  }

  public mutating func precopyPass(
    words: [UInt64],
    read: (UInt64) -> [UInt8]?,
    cancellation: () -> Bool = { false },
    emit: (MigrationFrame, [UInt8]) -> Bool
  ) -> Bool {
    transfer.precopyPass(words: words, read: read, cancellation: cancellation, emit: emit)
  }

  public mutating func stopAndCapture(
    cpusExited: Bool,
    dmaDrained: Bool,
    inputsFrozen: Bool,
    dirtyWords: [UInt64],
    irqTimerSaved: Bool,
    destinationMemoryDurable: Bool,
    readMemory: (UInt64) -> [UInt8]?,
    cpuState: (Int) -> [UInt8]?,
    deviceState: (Int) -> [UInt8]?,
    cancellation: () -> Bool = { false },
    emitMemory: (MigrationFrame, [UInt8]) -> Bool,
    emitState: (MigrationStateFrame, [UInt8]) -> Bool
  ) -> Bool {
    transfer.stopAndCapture(
      cpusExited: cpusExited, dmaDrained: dmaDrained, inputsFrozen: inputsFrozen,
      dirtyWords: dirtyWords, irqTimerSaved: irqTimerSaved,
      destinationMemoryDurable: destinationMemoryDurable,
      readMemory: readMemory, cpuState: cpuState, deviceState: deviceState,
      cancellation: cancellation, emitMemory: emitMemory, emitState: emitState)
  }

  /// Accept one authenticated, decoded destination→source control record and
  /// apply the transfer effect it carries. Positions is evidence only — the
  /// retransmission decision is `retransmission(positions:)`. Prepared is the
  /// destination's verification proof, so the checkpoint's prepared transition
  /// happens with it; a checkpoint that refuses what the control plane already
  /// accepted cannot occur through this type because both preconditions are
  /// the same undecided ownership phase. Abandoned ends the attempt with the
  /// source keeping the machine; the checkpoint aborts in the same step.
  public mutating func acceptControl(
    _ record: MigrationControlRecord
  ) -> Result<Void, MigrationControlError> {
    // Preflight against the control plane before anything moves: a record
    // either half would reject must move neither.
    guard record.epoch == control.epoch else { return .failure(.wrongEpoch) }
    guard record.direction == .destinationToSource else { return .failure(.kindNotPermitted) }
    guard record.sequence == control.expectedIncomingSequence
    else { return .failure(.sequenceMismatch) }
    switch record.kind {
    case .prepared:
      guard control.phase == .transferring, !transfer.cancelled
      else { return .failure(.phaseRejects) }
      // Idempotent exactly as the control plane is: after a reconnection the
      // destination re-emits prepared because it cannot know whether the
      // first one arrived, and the fact is as true the second time. The
      // checkpoint transition happens once; a repetition is the same fact,
      // not a violation.
      if transfer.checkpoint.phase != .prepared {
        guard transfer.prepare(destinationVerified: true) else { return .failure(.phaseRejects) }
      }
    case .abandoned:
      guard control.phase == .transferring else { return .failure(.phaseRejects) }
      guard transfer.abort() else { return .failure(.phaseRejects) }
    case .positions, .commitAcknowledged:
      break
    case .commit, .aborted:
      return .failure(.kindNotPermitted)
    }
    return control.accept(record)
  }

  /// Reconcile data emission with the newest accepted positions record.
  /// This is deliberately explicit rather than part of control acceptance:
  /// positions generated by the destination before concurrent source data
  /// emission are not, by themselves, proof that those later frames were
  /// lost. A host transport invokes this only for the connect frontier of a
  /// replacement connection, after that replacement has become the attempt's
  /// authoritative data stream and before any new data emission on it. False
  /// is a protocol contradiction: the frontier is ahead of this source,
  /// internally malformed, or incompatible with the ownership phase, and
  /// the migration attempt cannot continue on this epoch's data streams.
  public mutating func reconcilePositions() -> Bool {
    guard let positions = control.lastPositions else { return false }
    return transfer.reconcilePositions(
      memoryNextSequence: positions.memoryNextSequence,
      stateNextSequence: positions.stateNextSequence,
      stateObjectCount: positions.stateObjectCount)
  }

  /// Commit the migration and emit the commit record, or do neither. The
  /// checkpoint commit and the record are one step: both require the same
  /// prepared ownership phase, the same fencing and the same durable decision,
  /// so one cannot exist without the other through this type.
  public mutating func commit(
    sourceFenced: Bool, decisionDurable: Bool
  ) -> MigrationControlRecord? {
    guard control.phase == .transferring, control.preparedReceived,
      sourceFenced, decisionDurable, !transfer.cancelled
    else { return nil }
    guard transfer.commit(sourceFenced: sourceFenced, decisionDurable: decisionDurable)
    else { return nil }
    return control.makeCommit(sourceFenced: sourceFenced, decisionDurable: decisionDurable)
  }

  /// Abort before commit and emit the abort record, or do neither. Abort
  /// exists exactly until commit in both halves, so the record and the
  /// checkpoint abortion are again one step.
  public mutating func abort() -> MigrationControlRecord? {
    guard control.phase == .transferring else { return nil }
    guard transfer.abort() else { return nil }
    return control.makeAborted()
  }

  /// Retire the source's ownership. Retirement evidence is exactly the
  /// control plane's: the commit was accepted and its durability acknowledged.
  public mutating func retire() -> Bool {
    guard control.canRetire else { return false }
    return transfer.retire()
  }

  /// The record to re-emit after a reconnection, exactly the control plane's
  /// exactly-once answer: the identical terminal record when the destination's
  /// frontier proves it never arrived, nothing once it did.
  public func retransmission(positions: MigrationControlRecord) -> MigrationControlRecord? {
    control.retransmission(positions: positions)
  }
}

/// The destination end of one live-migration session. The control plane's
/// outgoing records are grounded in the installation's own evidence: positions
/// carries the exact stream frontiers of this transfer, prepared exists only
/// once the transfer itself is prepared, and the commit acknowledgement only
/// once the decision is durable. Incoming records move the installation in
/// the same step they move the control plane: an accepted commit is the
/// atomic ownership move of the machine itself, and an accepted abort
/// discards the installation without ever running it.
public struct MigrationDestinationSession: Sendable {
  public private(set) var transfer: MigrationDestinationTransfer
  public private(set) var control: MigrationDestinationControl

  public init?(transfer: MigrationDestinationTransfer) {
    control = MigrationDestinationControl(epoch: transfer.epoch)
    self.transfer = transfer
  }

  // The data plane forwards unchanged for the same reason as the source's:
  // frame intake moves no ownership. The ownership-moving operations — commit
  // and abandon — exist only in the lockstep forms below.

  public mutating func acceptMemoryFrame(
    _ frame: MigrationFrame, write: (UInt64, [UInt8]) -> Bool
  ) -> Bool {
    transfer.acceptMemoryFrame(frame, write: write)
  }

  public mutating func acceptStateFrame(
    _ frame: MigrationStateFrame, apply: (MigrationStateFrameContent) -> Bool
  ) -> Bool {
    transfer.acceptStateFrame(frame, apply: apply)
  }

  /// Accept one canonical storage frame. Like memory and stopped state this
  /// is data-plane intake only: it cannot move ownership by itself, but its
  /// finish is part of the transfer's own prepared evidence when a storage
  /// plan exists.
  public mutating func acceptStorageFrame(
    _ frame: MigrationStorageFrame,
    write: (MigrationStorageObject, UInt64, [UInt8]) -> Bool,
    zero: (MigrationStorageObject, UInt64, UInt64) -> Bool = { _, _, _ in true }
  ) -> Bool {
    transfer.acceptStorageFrame(frame, write: write, zero: zero)
  }

  public mutating func acceptMemoryEnvelope(
    key: MigrationAuthenticationKey,
    bytes: [UInt8],
    write: (UInt64, [UInt8]) -> Bool
  ) -> Result<Int, MigrationAuthenticatedTransportError> {
    transfer.acceptMemoryEnvelope(key: key, bytes: bytes, write: write)
  }

  public mutating func acceptStateEnvelope(
    key: MigrationAuthenticationKey,
    bytes: [UInt8],
    apply: (MigrationStateFrameContent) -> Bool
  ) -> Result<Int, MigrationAuthenticatedTransportError> {
    transfer.acceptStateEnvelope(key: key, bytes: bytes, apply: apply)
  }

  /// Accept one authenticated storage envelope through the transfer's own
  /// receiver. The backing closures remain machine-installation operations;
  /// authentication and stream ordering have already completed before either
  /// can run.
  public mutating func acceptStorageEnvelope(
    key: MigrationAuthenticationKey,
    bytes: [UInt8],
    write: (MigrationStorageObject, UInt64, [UInt8]) -> Bool,
    zero: (MigrationStorageObject, UInt64, UInt64) -> Bool = { _, _, _ in true }
  ) -> Result<Int, MigrationAuthenticatedTransportError> {
    transfer.acceptStorageEnvelope(key: key, bytes: bytes, write: write, zero: zero)
  }

  /// Emit the positions record advertising this installation's exact
  /// retransmission frontier on every stream. The frontier is read where it
  /// is true — the transfer's own receivers — so a reconnected source resumes
  /// rather than repeats, on the control stream exactly as on the data
  /// streams.
  public mutating func makePositions() -> MigrationControlRecord? {
    control.makePositions(
      memoryNextSequence: transfer.memoryNextSequence,
      stateNextSequence: transfer.stateNextSequence,
      stateObjectCount: UInt64(transfer.stateObjectCount),
      storagePosition: transfer.storagePosition)
  }

  /// The destination→source recovery records a replacement connection must
  /// carry before its new positions record. Delivery of every old ciphertext
  /// is unknowable, and migration-control sequences are global to the epoch,
  /// so the recovery prefix covers every sequence the epoch has emitted.
  /// Positions-only entries are re-spelled with the destination's current
  /// frontier; prepared, acknowledgement and abandonment entries keep their
  /// original sequence and meaning. A receiver ignores entries it already
  /// consumed, while a missing entry lands at exactly the sequence the source
  /// still expects. This is bounded by the number of control facts the epoch
  /// itself emitted, never by guest memory or storage size.
  public func reconnectionTransmissions() -> [MigrationControlRecord]? {
    var end = control.outgoingSequence
    if let abandoned = control.abandonedRecord {
      end = min(end, abandoned.sequence &+ 1)
    }
    var records: [MigrationControlRecord] = []
    var sequence: UInt64 = 0
    while sequence < end {
      let record: MigrationControlRecord?
      if control.preparedRecord?.sequence == sequence {
        record = control.preparedRecord
      } else if control.commitAcknowledgementRecord?.sequence == sequence {
        record = control.commitAcknowledgementRecord
      } else if control.abandonedRecord?.sequence == sequence {
        record = control.abandonedRecord
      } else {
        record = control.positionsProof(
          sequence: sequence,
          memoryNextSequence: transfer.memoryNextSequence,
          stateNextSequence: transfer.stateNextSequence,
          stateObjectCount: UInt64(transfer.stateObjectCount),
          storagePosition: transfer.storagePosition)
      }
      guard let record else { return nil }
      records.append(record)
      sequence += 1
    }
    return records
  }

  /// Emit prepared. The streams-finished and machine-installed evidence is
  /// the transfer's own phase: nothing the caller asserts can make prepared
  /// exist for a partial machine, because the phase becomes prepared only
  /// when both streams finished.
  public mutating func makePrepared() -> MigrationControlRecord? {
    let prepared = transfer.phase == .prepared
    return control.makePrepared(streamsFinished: prepared, machineInstalled: prepared)
  }

  /// Emit the commit acknowledgement once the decision is durable. The
  /// durability evidence is the caller's because durability is storage the
  /// session cannot observe; everything else — the committed phase, the
  /// exactly-once emission — is the control plane's.
  public mutating func makeCommitAcknowledged(decisionDurable: Bool) -> MigrationControlRecord? {
    control.makeCommitAcknowledged(decisionDurable: decisionDurable)
  }

  /// Re-emit the commit acknowledgement on a replacement connection. The
  /// installation's committed phase is unchanged; only the control record's
  /// uncertain transport delivery is repaired.
  public mutating func makeCommitAcknowledgedAfterReconnection(
    decisionDurable: Bool
  ) -> MigrationControlRecord? {
    control.makeCommitAcknowledgedAfterReconnection(decisionDurable: decisionDurable)
  }

  /// Abandon the migration and emit the abandonment record in one step.
  /// This exists only before the prepared promise. After prepared the source
  /// may commit at any time, so unilateral destination abandonment could cross
  /// that commit; only the source's abort or commit resolves the epoch there.
  public mutating func abandon() -> MigrationControlRecord? {
    guard control.phase == .receiving else { return nil }
    guard transfer.abandon() else { return nil }
    return control.makeAbandoned()
  }

  /// Accept one authenticated, decoded source→destination control record and
  /// apply the installation effect it carries. Commit is the atomic ownership
  /// move: the authenticated record is itself the fencing and decision
  /// evidence — it could not exist on this epoch's authenticated stream had
  /// the source not fenced and committed — so the installation commits with
  /// it in the same step. Aborted discards the partial or prepared machine
  /// through the installation's own abandonment, in the same step.
  public mutating func acceptControl(
    _ record: MigrationControlRecord
  ) -> Result<Void, MigrationControlError> {
    guard record.epoch == control.epoch else { return .failure(.wrongEpoch) }
    guard record.direction == .sourceToDestination else { return .failure(.kindNotPermitted) }
    guard record.sequence == control.expectedIncomingSequence
    else { return .failure(.sequenceMismatch) }
    switch record.kind {
    case .commit:
      guard control.phase == .prepared, transfer.phase == .prepared
      else { return .failure(.phaseRejects) }
      guard transfer.commit(sourceFenced: true, decisionDurable: true)
      else { return .failure(.phaseRejects) }
    case .aborted:
      guard control.phase == .receiving || control.phase == .prepared
      else { return .failure(.phaseRejects) }
      guard transfer.abandon() else { return .failure(.phaseRejects) }
    case .positions, .prepared, .commitAcknowledged, .abandoned:
      return .failure(.kindNotPermitted)
    }
    return control.accept(record)
  }
}
