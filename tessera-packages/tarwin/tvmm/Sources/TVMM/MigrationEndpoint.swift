// §24.4 live-migration endpoint composition. The session types own the
// machine-state and ownership lockstep; the TVMA layer authenticates every
// frame; the byte-stream framers recover envelope boundaries. An endpoint is
// the first object a monitor can put behind one confidential host-to-host
// byte stream without re-combining those rules at every call site. It still
// does not open sockets or provision keys: transport establishment and peer
// identity belong to the host control plane.

/// One control record together with the authenticated envelope that carries
/// it. The pairing is constructed only inside this file, so a caller cannot
/// assert one record while sending the bytes of another.
public struct MigrationControlEnvelope: Equatable, Sendable {
  public let record: MigrationControlRecord
  public let bytes: [UInt8]

  init(record: MigrationControlRecord, bytes: [UInt8]) {
    self.record = record
    self.bytes = bytes
  }
}

public enum MigrationEndpointError: Error, Equatable, Sendable {
  /// The byte-stream envelope grammar failed or ended inside an envelope.
  case framing(MigrationAuthenticationError)
  /// A memory or stopped-state envelope failed authentication or its
  /// receiver rejected the authenticated frame before committing its effect.
  case dataTransport(MigrationAuthenticatedTransportError)
  /// A control envelope failed authentication or carried a malformed record.
  case controlAuthentication(MigrationAuthenticationError)
  /// An authenticated control record was out of epoch, sequence, direction
  /// or ownership phase. Earlier complete envelopes of the same input chunk
  /// may already have been accepted; this failure is the first unaccepted
  /// position.
  case control(MigrationControlError)
}

private func migrationEndpointSealControl(
  key: MigrationAuthenticationKey, record: MigrationControlRecord
) -> MigrationControlEnvelope? {
  guard let bytes = sealAuthenticatedMigrationControlRecord(key: key, record: record)
  else { return nil }
  return MigrationControlEnvelope(record: record, bytes: bytes)
}

/// The source end of one authenticated live-migration session. Memory and
/// stopped-state emission methods are exactly the session's operations, but
/// their output bytes are complete TVMA envelopes ready for the confidential
/// byte stream. Control output is likewise returned as record/envelope pairs;
/// the ownership-moving mutation and the existence of its authenticated
/// record remain one operation.
public struct MigrationSourceEndpoint: Sendable {
  public private(set) var session: MigrationSourceSession
  public let key: MigrationAuthenticationKey
  /// The explicit non-RAM backing transfer, present exactly when this machine
  /// shape includes local disks or persistent memory. Emission is gated on the
  /// captured checkpoint because only then are those backing bytes immutable.
  public private(set) var storage: MigrationStorageSource?
  private var controlInput: MigrationAuthenticatedEnvelopeAssembler
  /// Whether the next accepted positions record is the connect frontier of
  /// a replacement stream and therefore loss evidence for data emission.
  /// Positions on the stream already carrying data are control evidence only:
  /// they may have been generated before in-flight data arrived and cannot
  /// validly rewind stream positions on that same ordered stream.
  private var reconcilePositionsAtNextFrontier = false

  public init(session: MigrationSourceSession, key: MigrationAuthenticationKey) {
    self.session = session
    self.key = key
    storage = nil
    controlInput = MigrationAuthenticatedEnvelopeAssembler(
      stream: .control, direction: .destinationToSource)
  }

  /// Construct an endpoint for a storage-bearing machine. The plan must be
  /// the exact plan admitted with the machine shape; this constructor binds
  /// only its epoch, because shape equality is machine-admission evidence.
  public init?(
    session: MigrationSourceSession, key: MigrationAuthenticationKey,
    storagePlan: MigrationStoragePlan
  ) {
    var storageSource: MigrationStorageSource?
    if !storagePlan.objects.isEmpty {
      guard let created = MigrationStorageSource(epoch: session.control.epoch, plan: storagePlan)
      else { return nil }
      storageSource = created
    }
    self.session = session
    self.key = key
    storage = storageSource
    controlInput = MigrationAuthenticatedEnvelopeAssembler(
      stream: .control, direction: .destinationToSource)
  }

  /// Bytes of an incomplete control envelope held for the current incoming
  /// connection. They have no migration effect until a complete envelope is
  /// authenticated and accepted.
  public var bufferedInputBytes: Int { controlInput.bufferedBytes }

  /// Start input for a replacement confidential connection. Migration
  /// positions are deliberately not reset: incomplete bytes of the old
  /// connection were never a complete envelope and therefore had no effect,
  /// while the control plane's exact sequences and the last positions record
  /// remain the retransmission evidence. The caller uses this when the
  /// replacement stream becomes the attempt's authoritative stream, normally
  /// closing the old one immediately after its positions have been copied;
  /// it is not a way to forgive malformed input within a stream that remains
  /// authoritative. Data emission then refuses to start until the replacement
  /// stream's first positions record has reconciled exactly which old queued
  /// frames reached the destination.
  public mutating func reconnectInput() {
    controlInput = MigrationAuthenticatedEnvelopeAssembler(
      stream: .control, direction: .destinationToSource)
    reconcilePositionsAtNextFrontier = true
  }

  /// End the current incoming control stream. A clean end means no partial
  /// envelope was silently discarded; a truncated end is a framing failure.
  public mutating func finishInput() -> Result<Void, MigrationEndpointError> {
    switch controlInput.finish() {
    case .failure(let error): return .failure(.framing(error))
    case .success: return .success(())
    }
  }

  /// Accept destination→source control bytes at arbitrary transport chunk
  /// boundaries. The result is the number of complete control envelopes
  /// accepted before the end of the chunk or the first failure. Acceptance is
  /// streaming rather than chunk-atomic: earlier complete envelopes are exact
  /// migration facts even when a later envelope of the same chunk fails.
  public mutating func acceptDestinationBytes(
    _ chunk: [UInt8]
  ) -> Result<Int, MigrationEndpointError> {
    let envelopes: [[UInt8]]
    switch controlInput.append(chunk) {
    case .failure(let error): return .failure(.framing(error))
    case .success(let complete): envelopes = complete
    }

    var accepted = 0
    for bytes in envelopes {
      switch acceptAuthenticatedDestinationEnvelope(bytes) {
      case .failure(let error): return .failure(error)
      case .success: accepted += 1
      }
    }
    return .success(accepted)
  }

  private mutating func acceptAuthenticatedDestinationEnvelope(
    _ bytes: [UInt8]
  ) -> Result<Void, MigrationEndpointError> {
    switch openExactAuthenticatedMigrationControlRecord(
      key: key, direction: .destinationToSource, bytes: bytes)
    {
    case .failure(let error): return .failure(.controlAuthentication(error))
    case .success(let record):
      // Replacement recovery replays the old connection's uncertain control
      // prefix before the new frontier. The receiver cannot know which of
      // those ciphertexts the old connection delivered, but every sequence it
      // already consumed is exact migration history; ignoring the duplicate
      // preserves exactly-once without letting a re-spelled old position move
      // any state. Records at or after the expected sequence remain strict.
      if reconcilePositionsAtNextFrontier,
        record.sequence < session.control.expectedIncomingSequence,
        record.epoch == session.control.epoch,
        record.direction == .destinationToSource
      {
        return .success(())
      }

      // Positions are the authority for data retransmission only at the
      // connect frontier of a replacement stream. Validate the complete
      // control/session/data transition on copies first: a rejected record or
      // a contradictory frontier moves neither control nor data positions.
      // Later positions on one already ordered stream may predate in-flight
      // data and therefore remain control evidence only.
      let reconcileData = record.kind == .positions && reconcilePositionsAtNextFrontier
      var nextSession = session
      switch nextSession.acceptControl(record) {
      case .failure(let error): return .failure(.control(error))
      case .success: break
      }
      if reconcileData {
        guard nextSession.reconcilePositions() else {
          return .failure(.control(.phaseRejects))
        }
      }

      var resumedStorage: MigrationStorageSource?
      var clearStorage = false
      if reconcileData {
        if let current = storage {
          if current.cancelled {
            // Cancellation is terminal for emission. Positions may still be
            // accepted as control-plane evidence while abort is resolved, but
            // reconstruction must not silently revive the data stream.
            resumedStorage = current
          } else {
            guard let position = record.storagePosition,
              let resumed = MigrationStorageSource(
                epoch: current.epoch, plan: current.plan, resumingAt: position)
            else { return .failure(.control(.phaseRejects)) }
            resumedStorage = resumed
          }
        } else if record.storagePosition != nil || record.storageFlags != 0 {
          return .failure(.control(.phaseRejects))
        } else {
          clearStorage = true
        }
      }

      session = nextSession
      if let resumedStorage { storage = resumedStorage }
      else if clearStorage { storage = nil }
      if reconcileData { reconcilePositionsAtNextFrontier = false }
      return .success(())
    }
  }

  /// Accept one control record whose transport already preserves envelope
  /// boundaries. The whole byte array must be exactly one complete TVMA
  /// control envelope: a fragment, concatenated envelopes or trailing bytes
  /// fail before migration control interpretation. This is the input shape of
  /// a record-preserving confidential transport; `acceptDestinationBytes`
  /// remains the arbitrary byte-stream shape.
  public mutating func acceptDestinationEnvelope(
    _ bytes: [UInt8]
  ) -> Result<Void, MigrationEndpointError> {
    switch frameExactMigrationEnvelope(
      bytes, direction: .destinationToSource, expectedStream: .control)
    {
    case .failure(let error): return .failure(.framing(error))
    case .success(let envelope): return acceptAuthenticatedDestinationEnvelope(envelope.bytes)
    }
  }

  public mutating func beginPrecopy(
    read: (UInt64) -> [UInt8]?,
    cancellation: () -> Bool = { false },
    emit: (MigrationFrame, [UInt8]) -> Bool
  ) -> Bool {
    guard !reconcilePositionsAtNextFrontier else { return false }
    let key = self.key
    return session.beginPrecopy(read: read, cancellation: cancellation) { frame, _ in
      guard let envelope = sealAuthenticatedMigrationMemoryFrame(key: key, frame: frame)
      else { return false }
      return emit(frame, envelope)
    }
  }

  public mutating func precopyPass(
    words: [UInt64],
    read: (UInt64) -> [UInt8]?,
    cancellation: () -> Bool = { false },
    emit: (MigrationFrame, [UInt8]) -> Bool
  ) -> Bool {
    guard !reconcilePositionsAtNextFrontier else { return false }
    let key = self.key
    return session.precopyPass(words: words, read: read, cancellation: cancellation) { frame, _ in
      guard let envelope = sealAuthenticatedMigrationMemoryFrame(key: key, frame: frame)
      else { return false }
      return emit(frame, envelope)
    }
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
    guard !reconcilePositionsAtNextFrontier else { return false }
    let key = self.key
    return session.stopAndCapture(
      cpusExited: cpusExited, dmaDrained: dmaDrained, inputsFrozen: inputsFrozen,
      dirtyWords: dirtyWords, irqTimerSaved: irqTimerSaved,
      destinationMemoryDurable: destinationMemoryDurable,
      readMemory: readMemory, cpuState: cpuState, deviceState: deviceState,
      cancellation: cancellation,
      emitMemory: { frame, _ in
        guard let envelope = sealAuthenticatedMigrationMemoryFrame(key: key, frame: frame)
        else { return false }
        return emitMemory(frame, envelope)
      },
      emitState: { frame, _ in
        guard let envelope = sealAuthenticatedMigrationStateFrame(key: key, frame: frame)
        else { return false }
        return emitState(frame, envelope)
      })
  }

  /// Emit the explicit storage stream after the checkpoint captured the
  /// stopped machine. Storage bytes are immutable from that point onward.
  /// Every frame is sealed as one TVMA storage envelope before the caller's
  /// transport acceptance is consulted; false transport acceptance remains
  /// definite pre-effect backpressure and leaves the storage frontier exact.
  public mutating func emitStorage(
    extents: (MigrationStorageObject) -> [MigrationStorageExtent]?,
    read: (MigrationStorageObject, UInt64, Int) -> [UInt8]?,
    cancellation: () -> Bool = { false },
    emit: (MigrationStorageFrame, [UInt8]) -> Bool
  ) -> Bool {
    guard !reconcilePositionsAtNextFrontier,
      var storage, session.transfer.checkpoint.phase == .captured
    else { return false }
    let key = self.key
    let completed = storage.emit(
      extents: extents, read: read, cancellation: cancellation
    ) { frame, _ in
      guard let envelope = sealAuthenticatedMigrationStorageFrame(key: key, frame: frame)
      else { return false }
      return emit(frame, envelope)
    }
    self.storage = storage
    return completed
  }

  /// Commit ownership and return the authenticated commit envelope, or do
  /// neither. The sequence preflight makes the final sealing step total for
  /// the canonical record the control plane has just constructed; it is not a
  /// second ownership decision.
  public mutating func commit(
    sourceFenced: Bool, decisionDurable: Bool
  ) -> MigrationControlEnvelope? {
    guard session.control.outgoingSequence != .max,
      let record = session.commit(sourceFenced: sourceFenced, decisionDurable: decisionDurable)
    else { return nil }
    return migrationEndpointSealControl(key: key, record: record)
  }

  /// Abort before commit and return the authenticated abort envelope, or do
  /// neither.
  public mutating func abort() -> MigrationControlEnvelope? {
    guard session.control.outgoingSequence != .max, let record = session.abort()
    else { return nil }
    return migrationEndpointSealControl(key: key, record: record)
  }

  /// The authenticated terminal control record to re-emit after reconnecting,
  /// grounded in the newest positions record this endpoint accepted. Nil means
  /// the destination's frontier proves the decision already arrived or no
  /// frontier is known.
  public func retransmission() -> MigrationControlEnvelope? {
    guard let positions = session.control.lastPositions,
      let record = session.retransmission(positions: positions)
    else { return nil }
    return migrationEndpointSealControl(key: key, record: record)
  }

  /// Reconcile memory and stopped-state emission with the newest accepted
  /// positions record. The same replacement-connection discipline as
  /// `MigrationSourceSession.reconcilePositions` applies: this is recovery
  /// after replacement has become the attempt's authoritative data stream,
  /// never interpretation of a positions snapshot as loss evidence while the same
  /// ordered connection continues.
  public mutating func reconcilePositions() -> Bool {
    session.reconcilePositions()
  }

  /// Retire source ownership exactly when the session's control evidence
  /// permits it.
  public mutating func retire() -> Bool { session.retire() }
}

/// The destination end of one authenticated live-migration session. One
/// source→destination byte stream may carry memory, stopped-state and control
/// envelopes interleaved; the endpoint demultiplexes them and routes each only
/// after TVMA authentication. Cross-stream transport order remains no
/// correctness relation: every stream keeps its own exact sequence.
public struct MigrationDestinationEndpoint: Sendable {
  public private(set) var session: MigrationDestinationSession
  public let key: MigrationAuthenticationKey
  private var sourceInput: MigrationAuthenticatedEnvelopeDemultiplexer

  public init(session: MigrationDestinationSession, key: MigrationAuthenticationKey) {
    self.session = session
    self.key = key
    sourceInput = MigrationAuthenticatedEnvelopeDemultiplexer(direction: .sourceToDestination)
  }

  public var bufferedInputBytes: Int { sourceInput.bufferedBytes }

  /// Start input for a replacement confidential connection. Accepted memory,
  /// state and control positions remain in the session; only the incomplete
  /// envelope bytes of the closed connection are dropped, because they never
  /// had a migration effect.
  public mutating func reconnectInput() {
    sourceInput = MigrationAuthenticatedEnvelopeDemultiplexer(direction: .sourceToDestination)
  }

  /// End the current source→destination stream without silently discarding a
  /// partial envelope.
  public mutating func finishInput() -> Result<Void, MigrationEndpointError> {
    switch sourceInput.finish() {
    case .failure(let error): return .failure(.framing(error))
    case .success: return .success(())
    }
  }

  /// Accept source→destination bytes at arbitrary transport chunk boundaries.
  /// Memory envelopes write through `write`, stopped-state envelopes apply
  /// through `apply`, and control envelopes move the session's control plane
  /// and installation in lockstep. The result counts every complete envelope
  /// accepted before the end of the chunk or the first failure; earlier
  /// envelopes are exact migration facts even when a later one fails.
  public mutating func acceptSourceBytes(
    _ chunk: [UInt8],
    write: (UInt64, [UInt8]) -> Bool,
    apply: (MigrationStateFrameContent) -> Bool,
    writeStorage: (MigrationStorageObject, UInt64, [UInt8]) -> Bool = { _, _, _ in false },
    zeroStorage: (MigrationStorageObject, UInt64, UInt64) -> Bool = { _, _, _ in true }
  ) -> Result<Int, MigrationEndpointError> {
    let envelopes: [MigrationAuthenticatedFramedEnvelope]
    switch sourceInput.append(chunk) {
    case .failure(let error): return .failure(.framing(error))
    case .success(let complete): envelopes = complete
    }

    var accepted = 0
    for envelope in envelopes {
      switch acceptAuthenticatedSourceEnvelope(
        envelope, write: write, apply: apply,
        writeStorage: writeStorage, zeroStorage: zeroStorage)
      {
      case .failure(let error): return .failure(error)
      case .success: accepted += 1
      }
    }
    return .success(accepted)
  }

  private mutating func acceptAuthenticatedSourceEnvelope(
    _ envelope: MigrationAuthenticatedFramedEnvelope,
    write: (UInt64, [UInt8]) -> Bool,
    apply: (MigrationStateFrameContent) -> Bool,
    writeStorage: (MigrationStorageObject, UInt64, [UInt8]) -> Bool,
    zeroStorage: (MigrationStorageObject, UInt64, UInt64) -> Bool
  ) -> Result<Void, MigrationEndpointError> {
    switch envelope.stream {
    case .memory:
      switch session.acceptMemoryEnvelope(key: key, bytes: envelope.bytes, write: write) {
      case .failure(let error): return .failure(.dataTransport(error))
      case .success: return .success(())
      }
    case .stoppedState:
      switch session.acceptStateEnvelope(key: key, bytes: envelope.bytes, apply: apply) {
      case .failure(let error): return .failure(.dataTransport(error))
      case .success: return .success(())
      }
    case .storage:
      switch session.acceptStorageEnvelope(
        key: key, bytes: envelope.bytes,
        write: writeStorage, zero: zeroStorage)
      {
      case .failure(let error): return .failure(.dataTransport(error))
      case .success: return .success(())
      }
    case .control:
      switch openExactAuthenticatedMigrationControlRecord(
        key: key, direction: .sourceToDestination, bytes: envelope.bytes)
      {
      case .failure(let error): return .failure(.controlAuthentication(error))
      case .success(let record):
        switch session.acceptControl(record) {
        case .failure(let error): return .failure(.control(error))
        case .success: return .success(())
        }
      }
    }
  }

  /// Accept one source→destination migration envelope whose transport already
  /// preserves record boundaries. The byte array must be exactly one complete
  /// memory, stopped-state or control envelope. Boundary violations are
  /// refused before authentication or migration interpretation, which makes
  /// this the correct input method underneath TVMS plaintext records rather
  /// than splitting them through the arbitrary byte-stream assembler.
  public mutating func acceptSourceEnvelope(
    _ bytes: [UInt8],
    write: (UInt64, [UInt8]) -> Bool,
    apply: (MigrationStateFrameContent) -> Bool,
    writeStorage: (MigrationStorageObject, UInt64, [UInt8]) -> Bool = { _, _, _ in false },
    zeroStorage: (MigrationStorageObject, UInt64, UInt64) -> Bool = { _, _, _ in true }
  ) -> Result<Void, MigrationEndpointError> {
    switch frameExactMigrationEnvelope(
      bytes, direction: .sourceToDestination, expectedStream: nil)
    {
    case .failure(let error): return .failure(.framing(error))
    case .success(let envelope):
      return acceptAuthenticatedSourceEnvelope(
        envelope, write: write, apply: apply,
        writeStorage: writeStorage, zeroStorage: zeroStorage)
    }
  }

  private func emission(_ record: MigrationControlRecord?) -> MigrationControlEnvelope? {
    guard let record else { return nil }
    return migrationEndpointSealControl(key: key, record: record)
  }

  /// Authenticate the destination→source recovery prefix for a replacement
  /// connection. Sealing is deterministic TVMA work and does not consume the
  /// migration-control sequence: every record already carries the exact
  /// sequence recovery must preserve. Confidential transport sequence use is
  /// still the caller's per-connection atomic emission decision.
  public func reconnectionTransmissions() -> [MigrationControlEnvelope]? {
    guard let records = session.reconnectionTransmissions() else { return nil }
    var envelopes: [MigrationControlEnvelope] = []
    for record in records {
      guard let envelope = migrationEndpointSealControl(key: key, record: record)
      else { return nil }
      envelopes.append(envelope)
    }
    return envelopes
  }

  /// Emit positions as an authenticated control envelope. The record's
  /// stream frontiers are read from the installation itself by the session.
  public mutating func makePositions() -> MigrationControlEnvelope? {
    guard session.control.outgoingSequence != .max else { return nil }
    let record = session.makePositions()
    return emission(record)
  }

  /// Emit prepared once the transferred machine itself is prepared.
  public mutating func makePrepared() -> MigrationControlEnvelope? {
    guard session.control.outgoingSequence != .max else { return nil }
    let record = session.makePrepared()
    return emission(record)
  }

  /// Emit the commit acknowledgement when the caller's durability evidence
  /// exists.
  public mutating func makeCommitAcknowledged(
    decisionDurable: Bool
  ) -> MigrationControlEnvelope? {
    guard session.control.outgoingSequence != .max else { return nil }
    let record = session.makeCommitAcknowledged(decisionDurable: decisionDurable)
    return emission(record)
  }

  /// Re-emit the commit acknowledgement on a replacement transport
  /// connection. The acknowledgement fact and committed installation are the
  /// same; the new ciphertext carries it because the old connection's
  /// delivery is unknowable.
  public mutating func makeCommitAcknowledgedAfterReconnection(
    decisionDurable: Bool
  ) -> MigrationControlEnvelope? {
    guard session.control.outgoingSequence != .max else { return nil }
    let record = session.makeCommitAcknowledgedAfterReconnection(
      decisionDurable: decisionDurable)
    return emission(record)
  }

  /// Abandon before the prepared promise and return the authenticated
  /// abandonment record, or do neither.
  public mutating func abandon() -> MigrationControlEnvelope? {
    guard session.control.outgoingSequence != .max else { return nil }
    let record = session.abandon()
    return emission(record)
  }
}
