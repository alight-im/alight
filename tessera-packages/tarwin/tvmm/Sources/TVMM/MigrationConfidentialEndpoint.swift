// §24.4 confidential live-migration endpoint composition. The endpoint types
// authenticate and demultiplex migration envelopes; the confidential peer
// encrypts and orders one host-to-host byte stream. This file is the narrow
// composition that keeps those rules inseparable in use: every emitted TVMA
// envelope is protected before it reaches the caller's socket, and inbound
// ciphertext is authenticated, exactly ordered and decrypted before the
// migration endpoint may interpret even one envelope byte.
//
// The composition adds no second migration ordering or ownership plane.
// TVMS sequence numbers order only the encrypted connection. Memory,
// stopped-state and control positions remain the TVMA/TVMC positions of the
// migration endpoint, so reconnection and retransmission continue to use the
// migration facts rather than transport delivery guesses.

public enum MigrationConfidentialEndpointError: Error, Equatable, Sendable {
  /// The encrypted stream was malformed, unauthentic, reflected, replayed,
  /// reordered or truncated. The peer's input side is poisoned and migration
  /// recovery requires a replacement connection.
  case transport(MigrationConfidentialTransportError)
  /// Authentic plaintext reached the migration endpoint but its envelope
  /// framing, migration authentication, stream position or ownership phase
  /// rejected it.
  case endpoint(MigrationEndpointError)
  /// An earlier endpoint failure already made this connection's input
  /// ambiguous. Recovery uses a replacement connection; later ciphertext on
  /// the failed one is never interpreted.
  case inputPoisoned
}

/// One control record, the TVMA envelope that authenticates it and the
/// confidential-transport bytes actually placed on the network. The three
/// values are constructed together so a monitor cannot accidentally emit one
/// ownership decision under the ciphertext of another. Returning the
/// ciphertext consumes one confidential-stream sequence: the caller must
/// either append it whole and in order to that stream or abandon the
/// connection. Dropping it and continuing would be a local sequence gap, not
/// migration backpressure.
public struct MigrationConfidentialControlEnvelope: Equatable, Sendable {
  public let record: MigrationControlRecord
  public let plaintext: [UInt8]
  public let ciphertext: [UInt8]

  init(record: MigrationControlRecord, plaintext: [UInt8], ciphertext: [UInt8]) {
    self.record = record
    self.plaintext = plaintext
    self.ciphertext = ciphertext
  }
}

/// The source end of one live migration carried on a confidential byte
/// stream. Its data-plane methods mirror `MigrationSourceEndpoint`, but the
/// byte arrays delivered to `emit` are encrypted TVMS frames rather than
/// plaintext TVMA envelopes. Each migration envelope remains one complete
/// confidential plaintext record; this preserves the migration layer's exact
/// envelope boundaries while making reassembly independent of network packet
/// boundaries. On a replacement connection the data-plane methods refuse
/// emission until that connection's initial positions record has been
/// accepted and reconciled; without it the source has no exact evidence for
/// which old queued frames reached the destination.
public struct MigrationConfidentialSourceEndpoint: Sendable {
  public private(set) var endpoint: MigrationSourceEndpoint
  public private(set) var transport: MigrationConfidentialPeer
  private var endpointInputFailed = false
  /// The confidential connection on which the newest positions record was
  /// accepted. Data emission on a replacement connection is meaningful only
  /// after that connection's initial frontier has arrived: before then the
  /// source does not know which queued memory or state frames the old
  /// connection actually delivered.
  private var positionsConnection: UInt64?

  /// Whether data emission may use this connection's stream frontier. On the
  /// first connection this is true immediately. On a replacement connection it
  /// becomes true only when the destination's first positions record has been
  /// authenticated and used to reconcile which old-stream frames arrived;
  /// emitting earlier would rewind or skip exact migration sequences.
  public var dataEmissionHasCurrentFrontier: Bool {
    transport.connection == 1 || positionsConnection == transport.connection
  }

  /// Compose an already constructed migration endpoint and transport peer.
  /// The peer must be the source role for the same epoch as the migration
  /// session; otherwise the composition is refused because it could only
  /// produce unusable or misleading streams.
  public init?(endpoint: MigrationSourceEndpoint, transport: MigrationConfidentialPeer) {
    guard endpoint.session.control.epoch == transport.epoch else { return nil }
    switch transport.role {
    case .source: break
    case .destination: return nil
    }
    self.endpoint = endpoint
    self.transport = transport
  }

  /// Construct both halves of the composition from the provisioned attempt
  /// keys. Binding the epoch through `MigrationProvisionedKeys` prevents the
  /// control plane from connecting keys derived for one attempt transcript
  /// to migration envelopes that name another epoch.
  public init?(
    transfer: MigrationSourceTransfer,
    keys: MigrationProvisionedKeys,
    connection: UInt64 = 1,
    storagePlan: MigrationStoragePlan? = nil
  ) {
    guard transfer.epoch == keys.epoch,
      let session = MigrationSourceSession(transfer: transfer),
      let transport = MigrationConfidentialPeer(
        role: .source, transport: keys.transport, epoch: keys.epoch, connection: connection)
    else { return nil }
    let endpoint: MigrationSourceEndpoint
    if let storagePlan, !storagePlan.objects.isEmpty {
      guard let storageEndpoint = MigrationSourceEndpoint(
        session: session, key: keys.authentication, storagePlan: storagePlan)
      else { return nil }
      endpoint = storageEndpoint
    } else {
      endpoint = MigrationSourceEndpoint(session: session, key: keys.authentication)
    }
    self.init(endpoint: endpoint, transport: transport)
  }

  public var bufferedInputBytes: Int { transport.bufferedInputBytes + endpoint.bufferedInputBytes }
  public var inputIsFailed: Bool { transport.inputIsFailed || endpointInputFailed }

  private mutating func protectControl(
    _ envelope: MigrationControlEnvelope?
  ) -> MigrationConfidentialControlEnvelope? {
    guard let envelope else { return nil }
    switch transport.protect(envelope.bytes) {
    case .success(let ciphertext):
      return MigrationConfidentialControlEnvelope(
        record: envelope.record, plaintext: envelope.bytes, ciphertext: ciphertext)
    case .failure:
      return nil
    }
  }

  /// Run initial precopy. Every emitted memory envelope is encrypted before
  /// the caller's `emit` sees it. If encryption or emission refuses a frame,
  /// the migration transfer observes the same definite pre-effect send
  /// backpressure as the plaintext endpoint and retains its retransmission
  /// position.
  public mutating func beginPrecopy(
    read: (UInt64) -> [UInt8]?,
    cancellation: () -> Bool = { false },
    emit: (MigrationFrame, [UInt8]) -> Bool
  ) -> Bool {
    guard dataEmissionHasCurrentFrontier else { return false }
    var transport = self.transport
    let completed = endpoint.beginPrecopy(read: read, cancellation: cancellation) { frame, plaintext in
      switch transport.protectWhenAccepted(plaintext, accept: { emit(frame, $0) }) {
      case .success(let accepted): return accepted
      case .failure: return false
      }
    }
    self.transport = transport
    return completed
  }

  /// Run one dirty-memory precopy pass with the same confidential emission
  /// boundary as initial precopy.
  public mutating func precopyPass(
    words: [UInt64],
    read: (UInt64) -> [UInt8]?,
    cancellation: () -> Bool = { false },
    emit: (MigrationFrame, [UInt8]) -> Bool
  ) -> Bool {
    guard dataEmissionHasCurrentFrontier else { return false }
    var transport = self.transport
    let completed = endpoint.precopyPass(
      words: words, read: read, cancellation: cancellation
    ) { frame, plaintext in
      switch transport.protectWhenAccepted(plaintext, accept: { emit(frame, $0) }) {
      case .success(let accepted): return accepted
      case .failure: return false
      }
    }
    self.transport = transport
    return completed
  }

  /// Stop the machine and capture its remaining memory, vCPU and device
  /// state. Memory and stopped-state envelopes are protected in the exact
  /// order the migration transfer emits them, so the single confidential
  /// sequence honestly represents the send order of this connection without
  /// becoming migration ordering evidence.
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
    guard dataEmissionHasCurrentFrontier else { return false }
    var transport = self.transport
    let completed = endpoint.stopAndCapture(
      cpusExited: cpusExited, dmaDrained: dmaDrained, inputsFrozen: inputsFrozen,
      dirtyWords: dirtyWords, irqTimerSaved: irqTimerSaved,
      destinationMemoryDurable: destinationMemoryDurable,
      readMemory: readMemory, cpuState: cpuState, deviceState: deviceState,
      cancellation: cancellation,
      emitMemory: { frame, plaintext in
        switch transport.protectWhenAccepted(plaintext, accept: { emitMemory(frame, $0) }) {
        case .success(let accepted): return accepted
        case .failure: return false
        }
      },
      emitState: { frame, plaintext in
        switch transport.protectWhenAccepted(plaintext, accept: { emitState(frame, $0) }) {
        case .success(let accepted): return accepted
        case .failure: return false
        }
      })
    self.transport = transport
    return completed
  }

  /// Emit the explicit non-RAM storage stream. The plaintext endpoint gates
  /// emission on captured stopped-machine evidence; this composition only
  /// protects each complete storage envelope before network acceptance.
  public mutating func emitStorage(
    extents: (MigrationStorageObject) -> [MigrationStorageExtent]?,
    read: (MigrationStorageObject, UInt64, Int) -> [UInt8]?,
    cancellation: () -> Bool = { false },
    emit: (MigrationStorageFrame, [UInt8]) -> Bool
  ) -> Bool {
    guard dataEmissionHasCurrentFrontier else { return false }
    var transport = self.transport
    let completed = endpoint.emitStorage(
      extents: extents, read: read, cancellation: cancellation
    ) { frame, plaintext in
      switch transport.protectWhenAccepted(plaintext, accept: { emit(frame, $0) }) {
      case .success(let accepted): return accepted
      case .failure: return false
      }
    }
    self.transport = transport
    return completed
  }

  /// Accept encrypted destination→source bytes at arbitrary network chunk
  /// boundaries. Transport authentication and exact connection ordering run
  /// first; only the recovered plaintext records are offered to the migration
  /// endpoint. Earlier complete migration envelopes remain exact migration
  /// facts when a later envelope fails, matching the plaintext endpoint's
  /// streaming contract.
  public mutating func acceptDestinationBytes(
    _ ciphertext: [UInt8]
  ) -> Result<Int, MigrationConfidentialEndpointError> {
    guard !endpointInputFailed else { return .failure(.inputPoisoned) }
    let messages: [MigrationConfidentialMessage]
    switch transport.acceptInput(ciphertext) {
    case .failure(let error): return .failure(.transport(error))
    case .success(let complete): messages = complete
    }

    var accepted = 0
    for message in messages {
      // A TVMS plaintext record is exactly one migration envelope. The
      // endpoint's record-boundary input validates that shape before any of
      // it can become migration evidence.
      let positionsBefore = endpoint.session.control.lastPositions?.sequence
      switch endpoint.acceptDestinationEnvelope(message.plaintext) {
      case .failure(let error):
        endpointInputFailed = true
        return .failure(.endpoint(error))
      case .success:
        accepted += 1
        // Only a replacement connection may interpret positions as loss
        // evidence. On the first connection the record can legitimately have
        // been generated before concurrent source data emission; rewinding
        // then would duplicate sequences on one still ordered stream. Here
        // replacement construction retired the old stream's authority, the
        // frontier is exact, and recovery must reconcile before any new data
        // emission on this replacement stream. Later positions on the same
        // ordered connection are evidence for control retransmission only,
        // not proof that data emitted after the connect frontier was lost.
        if let positions = endpoint.session.control.lastPositions,
          positions.sequence != positionsBefore
        {
          if transport.connection != 1,
            positionsConnection != transport.connection
          {
            guard endpoint.reconcilePositions() else {
              endpointInputFailed = true
              return .failure(.endpoint(.control(.phaseRejects)))
            }
          }
          positionsConnection = transport.connection
        }
      }
    }
    return .success(accepted)
  }

  /// Finish the incoming confidential stream. A partial encrypted frame is a
  /// transport truncation before the migration endpoint is asked whether its
  /// plaintext assembly is clean.
  public mutating func finishInput() -> Result<Void, MigrationConfidentialEndpointError> {
    guard !endpointInputFailed else { return .failure(.inputPoisoned) }
    switch transport.finishInput() {
    case .failure(let error): return .failure(.transport(error))
    case .success: break
    }
    switch endpoint.finishInput() {
    case .failure(let error):
      endpointInputFailed = true
      return .failure(.endpoint(error))
    case .success: return .success(())
    }
  }

  /// Commit ownership and return the encrypted commit record, or do neither.
  /// The migration session's checkpoint transition and control-record
  /// construction remain one lockstep operation; this type adds only the
  /// atomic construction of the plaintext and ciphertext carriers.
  public mutating func commit(
    sourceFenced: Bool, decisionDurable: Bool
  ) -> MigrationConfidentialControlEnvelope? {
    guard !transport.outboundSequenceIsExhausted else { return nil }
    return protectControl(endpoint.commit(sourceFenced: sourceFenced, decisionDurable: decisionDurable))
  }

  /// Abort before commit and return the encrypted abort record, or do
  /// neither.
  public mutating func abort() -> MigrationConfidentialControlEnvelope? {
    guard !transport.outboundSequenceIsExhausted else { return nil }
    return protectControl(endpoint.abort())
  }

  /// The encrypted retransmission of the one terminal control record when
  /// the destination's migration positions prove it has not arrived.
  public mutating func retransmission() -> MigrationConfidentialControlEnvelope? {
    guard !transport.outboundSequenceIsExhausted else { return nil }
    return protectControl(endpoint.retransmission())
  }

  public mutating func retire() -> Bool { endpoint.retire() }

  /// Construct the next encrypted connection for the same migration attempt
  /// and discard only incomplete plaintext-envelope reassembly from the old
  /// connection. Migration positions inside the session are preserved.
  public func replacementConnection(
    transport secret: MigrationTransportSecret
  ) -> MigrationConfidentialSourceEndpoint? {
    var replacement = self
    guard let peer = transport.replacementConnection(transport: secret) else { return nil }
    replacement.transport = peer
    replacement.endpoint.reconnectInput()
    replacement.endpointInputFailed = false
    return replacement
  }
}

/// The destination end of one live migration carried on a confidential byte
/// stream. Source→destination input may contain encrypted memory,
/// stopped-state and control records in any network chunking; after
/// confidential transport validation they are demultiplexed by the migration
/// endpoint exactly as if the plaintext envelopes had been supplied directly.
public struct MigrationConfidentialDestinationEndpoint: Sendable {
  public private(set) var endpoint: MigrationDestinationEndpoint
  public private(set) var transport: MigrationConfidentialPeer
  private var endpointInputFailed = false

  public init?(endpoint: MigrationDestinationEndpoint, transport: MigrationConfidentialPeer) {
    guard endpoint.session.control.epoch == transport.epoch else { return nil }
    switch transport.role {
    case .destination: break
    case .source: return nil
    }
    self.endpoint = endpoint
    self.transport = transport
  }

  public init?(
    transfer: MigrationDestinationTransfer,
    keys: MigrationProvisionedKeys,
    connection: UInt64 = 1
  ) {
    guard transfer.epoch == keys.epoch,
      let session = MigrationDestinationSession(transfer: transfer),
      let transport = MigrationConfidentialPeer(
        role: .destination, transport: keys.transport, epoch: keys.epoch, connection: connection)
    else { return nil }
    self.init(
      endpoint: MigrationDestinationEndpoint(session: session, key: keys.authentication),
      transport: transport)
  }

  public var bufferedInputBytes: Int { transport.bufferedInputBytes + endpoint.bufferedInputBytes }
  public var inputIsFailed: Bool { transport.inputIsFailed || endpointInputFailed }

  private mutating func protectControl(
    _ envelope: MigrationControlEnvelope?
  ) -> MigrationConfidentialControlEnvelope? {
    guard let envelope else { return nil }
    switch transport.protect(envelope.bytes) {
    case .success(let ciphertext):
      return MigrationConfidentialControlEnvelope(
        record: envelope.record, plaintext: envelope.bytes, ciphertext: ciphertext)
    case .failure:
      return nil
    }
  }

  /// Accept encrypted source→destination bytes. The migration endpoint sees
  /// only authenticated, exactly ordered plaintext records. `write` and
  /// `apply` therefore retain their plaintext endpoint meanings: guest memory
  /// is written only after both confidential transport authentication and
  /// migration-frame authentication, and stopped state is applied only after
  /// its exact stream position validates.
  public mutating func acceptSourceBytes(
    _ ciphertext: [UInt8],
    write: (UInt64, [UInt8]) -> Bool,
    apply: (MigrationStateFrameContent) -> Bool,
    writeStorage: (MigrationStorageObject, UInt64, [UInt8]) -> Bool = { _, _, _ in false },
    zeroStorage: (MigrationStorageObject, UInt64, UInt64) -> Bool = { _, _, _ in true }
  ) -> Result<Int, MigrationConfidentialEndpointError> {
    guard !endpointInputFailed else { return .failure(.inputPoisoned) }
    let messages: [MigrationConfidentialMessage]
    switch transport.acceptInput(ciphertext) {
    case .failure(let error): return .failure(.transport(error))
    case .success(let complete): messages = complete
    }

    var accepted = 0
    for message in messages {
      // Memory, stopped-state and control envelopes may share one
      // confidential connection, but each protected plaintext remains exactly
      // one complete envelope.
      switch endpoint.acceptSourceEnvelope(
        message.plaintext, write: write, apply: apply,
        writeStorage: writeStorage, zeroStorage: zeroStorage)
      {
      case .failure(let error):
        endpointInputFailed = true
        return .failure(.endpoint(error))
      case .success: accepted += 1
      }
    }
    return .success(accepted)
  }

  /// Finish the incoming confidential stream without silently discarding a
  /// partial encrypted frame or plaintext migration envelope.
  public mutating func finishInput() -> Result<Void, MigrationConfidentialEndpointError> {
    guard !endpointInputFailed else { return .failure(.inputPoisoned) }
    switch transport.finishInput() {
    case .failure(let error): return .failure(.transport(error))
    case .success: break
    }
    switch endpoint.finishInput() {
    case .failure(let error):
      endpointInputFailed = true
      return .failure(.endpoint(error))
    case .success: return .success(())
    }
  }

  /// The authenticated plaintext recovery prefix this destination owes a
  /// replacement connection before its new positions record. Protection is
  /// deliberately separate: confidential transport sequence consumption must
  /// remain atomic with acceptance by the network output queue.
  public func reconnectionTransmissions() -> [MigrationControlEnvelope]? {
    endpoint.reconnectionTransmissions()
  }

  /// Protect one already authenticated recovery record for emission on this
  /// confidential connection. The migration record and plaintext envelope are
  /// fixed; this consumes the next TVMS sequence of the current connection.
  public mutating func protectTransmittedControl(
    _ envelope: MigrationControlEnvelope
  ) -> MigrationConfidentialControlEnvelope? {
    guard !transport.outboundSequenceIsExhausted else { return nil }
    return protectControl(envelope)
  }

  /// Emit the exact migration positions frontier as an encrypted control
  /// record for this connection.
  public mutating func makePositions() -> MigrationConfidentialControlEnvelope? {
    guard !transport.outboundSequenceIsExhausted else { return nil }
    return protectControl(endpoint.makePositions())
  }

  /// Emit prepared once the transferred machine itself is prepared.
  public mutating func makePrepared() -> MigrationConfidentialControlEnvelope? {
    guard !transport.outboundSequenceIsExhausted else { return nil }
    return protectControl(endpoint.makePrepared())
  }

  /// Emit the commit acknowledgement when destination durability evidence
  /// exists.
  public mutating func makeCommitAcknowledged(
    decisionDurable: Bool
  ) -> MigrationConfidentialControlEnvelope? {
    guard !transport.outboundSequenceIsExhausted else { return nil }
    // The first connection may emit the acknowledgement once. A replacement
    // connection cannot know whether that old ciphertext arrived, so it
    // carries the same idempotent acknowledgement fact again at its own exact
    // control sequence rather than treating the migration as permanently
    // unretirable.
    let plaintext = transport.connection == 1
      ? endpoint.makeCommitAcknowledged(decisionDurable: decisionDurable)
      : endpoint.makeCommitAcknowledgedAfterReconnection(decisionDurable: decisionDurable)
    return protectControl(plaintext)
  }

  /// Re-emit the commit acknowledgement on a replacement connection even if
  /// an older connection already carried the same fact once.
  public mutating func makeCommitAcknowledgedAfterReconnection(
    decisionDurable: Bool
  ) -> MigrationConfidentialControlEnvelope? {
    guard !transport.outboundSequenceIsExhausted else { return nil }
    return protectControl(
      endpoint.makeCommitAcknowledgedAfterReconnection(decisionDurable: decisionDurable))
  }

  /// Abandon before the prepared promise and return the encrypted abandonment
  /// record, or do neither.
  public mutating func abandon() -> MigrationConfidentialControlEnvelope? {
    guard !transport.outboundSequenceIsExhausted else { return nil }
    return protectControl(endpoint.abandon())
  }

  /// Construct the next encrypted connection for the same migration attempt
  /// while preserving every accepted migration position. Incomplete bytes of
  /// the closed connection had no migration effect and are the only state
  /// discarded.
  public func replacementConnection(
    transport secret: MigrationTransportSecret
  ) -> MigrationConfidentialDestinationEndpoint? {
    var replacement = self
    guard let peer = transport.replacementConnection(transport: secret) else { return nil }
    replacement.transport = peer
    replacement.endpoint.reconnectInput()
    replacement.endpointInputFailed = false
    return replacement
  }
}
