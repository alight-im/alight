// §24.4 migration control plane: the source-fencing control protocol. The
// memory and stopped-state streams move machine state; this small, separate
// authenticated record stream moves the ownership decisions. Its records are
// canonical revision-1 TVMC payloads inside TVMA envelopes on the control
// stream, so a control record can no more be transplanted into a data stream
// than a data frame into this one. Exactly-once is exact the same way the
// data streams make it exact: the destination's positions record carries its
// incoming control frontier, so a reconnected source re-emits an uncertain
// record at precisely the sequence the destination still expects and never
// re-sends one already accepted. The reverse direction has no such frontier
// record, so replacement connections conservatively replay their uncertain
// destination→source control prefix at the original sequences; records the
// source already consumed are exact duplicates and are ignored, while a lost
// prepared, acknowledgement or abandonment lands exactly where the sequence
// space still expects it. A lost acknowledgement after commit is not an
// abort: once the commit record is accepted the machine has one owner and no
// later byte of this epoch can move ownership back.

public enum MigrationControlRecordKind: UInt16, Sendable {
  /// Destination→source: the exact retransmission frontier of every stream,
  /// including this one. Emitted on connect and reconnect so the source
  /// resumes rather than repeats.
  case positions = 1
  /// Destination→source: both data streams finished and the complete stopped
  /// machine is installed, never yet executed.
  case prepared = 2
  /// Source→destination: the atomic ownership move. The record exists only
  /// because the source is fenced and the decision durable; the authenticated
  /// control plane is the evidence, so the payload carries no booleans that
  /// could disagree with it.
  case commit = 3
  /// Destination→source: the commit decision is durable at the destination.
  /// Losing it is not an abort; the source retransmits nothing for it and
  /// retirement waits for it.
  case commitAcknowledged = 4
  /// Destination→source: the destination abandoned before its prepared
  /// promise. The source remains sole owner; a retried migration takes a
  /// fresh epoch.
  case abandoned = 5
  /// Source→destination: the source aborted before commit. The destination
  /// must discard the partial or prepared installation without running it.
  case aborted = 6
}

/// One canonical revision-1 control record. The fixed header is 28 little-
/// endian bytes: magic `TVMC`, version 1, kind, epoch, exact control sequence
/// and payload byte count, followed by the payload. The epoch and sequence
/// duplicate the envelope's so a valid record cannot be transplanted into
/// another authenticated position. A storage-free positions payload is four
/// u64 words — the memory stream's next sequence, the state stream's next
/// sequence, the accepted state-object count and this stream's own expected
/// incoming sequence. A storage-bearing migration extends the same record by
/// four more u64 words: storage next sequence, object ordinal, object offset
/// and flags. Flag bit zero is storage-present and bit one is stream-finished;
/// the extension exists only in that storage-bearing spelling, so the
/// storage-free positions record keeps its original canonical 32-byte payload.
/// Every other kind carries no payload.
public struct MigrationControlRecord: Equatable, Sendable {
  public let epoch: UInt64
  public let sequence: UInt64
  public let kind: MigrationControlRecordKind
  public let memoryNextSequence: UInt64
  public let stateNextSequence: UInt64
  public let stateObjectCount: UInt64
  public let controlNextSequence: UInt64
  public let storageNextSequence: UInt64
  public let storageObjectOrdinal: UInt64
  public let storageObjectOffset: UInt64
  /// Storage-position flags: bit zero means the storage extension is present
  /// and bit one means its stream finish has been accepted. No other bit is
  /// defined in revision 1.
  public let storageFlags: UInt64

  public init(
    epoch: UInt64, sequence: UInt64, kind: MigrationControlRecordKind,
    memoryNextSequence: UInt64 = 0, stateNextSequence: UInt64 = 0,
    stateObjectCount: UInt64 = 0, controlNextSequence: UInt64 = 0,
    storageNextSequence: UInt64 = 0, storageObjectOrdinal: UInt64 = 0,
    storageObjectOffset: UInt64 = 0, storageFlags: UInt64 = 0
  ) {
    self.epoch = epoch
    self.sequence = sequence
    self.kind = kind
    self.memoryNextSequence = memoryNextSequence
    self.stateNextSequence = stateNextSequence
    self.stateObjectCount = stateObjectCount
    self.controlNextSequence = controlNextSequence
    self.storageNextSequence = storageNextSequence
    self.storageObjectOrdinal = storageObjectOrdinal
    self.storageObjectOffset = storageObjectOffset
    self.storageFlags = storageFlags
  }

  /// The storage frontier carried by a positions record, nil when this is the
  /// storage-free spelling or when the ordinal cannot inhabit this host's
  /// integer type. Validity against the actual plan remains the migration
  /// storage layer's decision; this conversion only removes representation
  /// ambiguity.
  public var storagePosition: MigrationStoragePosition? {
    guard storageFlags & 1 != 0, storageFlags & ~UInt64(3) == 0,
      storageObjectOrdinal <= UInt64(Int.max)
    else { return nil }
    return MigrationStoragePosition(
      sequence: storageNextSequence,
      objectOrdinal: Int(storageObjectOrdinal),
      objectOffset: storageObjectOffset,
      streamFinished: storageFlags & 2 != 0)
  }

  /// The direction a kind travels. A record of the wrong direction for its
  /// kind is malformed: direction is meaning here, not envelope metadata,
  /// because `prepared` from a source or `commit` from a destination is a
  /// protocol violation whatever authenticates it.
  public var direction: MigrationAuthenticationDirection {
    switch kind {
    case .positions, .prepared, .commitAcknowledged, .abandoned:
      return .destinationToSource
    case .commit, .aborted:
      return .sourceToDestination
    }
  }
}

public enum MigrationControlError: Error, Equatable, Sendable {
  case truncated
  case malformed
  case unsupportedVersion
  case trailingBytes
  /// The record's epoch is not this migration's.
  case wrongEpoch
  /// The sequence is not exactly the one expected: a gap, a replay or a
  /// record of an epoch this stream never carried.
  case sequenceMismatch
  /// The kind does not travel in this direction, or this peer never emits or
  /// never accepts it.
  case kindNotPermitted
  /// The record is well formed but the ownership phase forbids it: a commit
  /// before prepared, an abort after commit, an acknowledgement with nothing
  /// to acknowledge.
  case phaseRejects
}

public enum MigrationControlLimit {
  /// The largest positions payload is the storage-bearing 64-byte form. The
  /// storage-free form remains 32 bytes; bounding every payload at the
  /// largest canonical positions record keeps cost independent of anything a
  /// peer concatenates onto the stream.
  public static let payloadBytes = 64
  public static let positionsPayloadBytes = 32
  public static let storagePositionsPayloadBytes = 64
  public static let headerBytes = 28
}

private func migrationControlAppend(_ bytes: inout [UInt8], _ value: UInt64, _ width: Int) {
  for index in 0..<width {
    bytes.append(UInt8(truncatingIfNeeded: value >> UInt64(index * 8)))
  }
}

private func migrationControlWord(_ bytes: [UInt8], _ at: Int, _ width: Int) -> UInt64 {
  var value: UInt64 = 0
  for index in 0..<width { value |= UInt64(bytes[at + index]) << UInt64(index * 8) }
  return value
}

/// Encode one control record in canonical revision-1 form. Records of kinds
/// without a payload must not carry positions fields: canonical form is one
/// exact spelling, so a non-payload record with a nonzero positions word has
/// no encoding rather than an ambiguous one.
public func encodeMigrationControlRecord(_ record: MigrationControlRecord) -> [UInt8]? {
  let isPositions = record.kind == .positions
  let carriesStorage = record.storageNextSequence != 0 || record.storageObjectOrdinal != 0
    || record.storageObjectOffset != 0 || record.storageFlags != 0
  if !isPositions {
    guard record.memoryNextSequence == 0, record.stateNextSequence == 0,
      record.stateObjectCount == 0, record.controlNextSequence == 0, !carriesStorage
    else { return nil }
  }
  guard record.sequence != .max else { return nil }
  let storagePayload: Bool
  if isPositions, carriesStorage {
    // A storage extension is present only when its present bit is set, and
    // revision 1 defines no other flag bits. The ordinal must be host
    // representable because the receiver turns it into an exact plan index.
    guard record.storageFlags & 1 != 0, record.storageFlags & ~UInt64(3) == 0,
      record.storageObjectOrdinal <= UInt64(Int.max),
      record.storageNextSequence != .max
    else { return nil }
    storagePayload = true
  } else {
    storagePayload = false
  }
  let payloadBytes = isPositions
    ? (storagePayload ? MigrationControlLimit.storagePositionsPayloadBytes : MigrationControlLimit.positionsPayloadBytes)
    : 0

  var bytes: [UInt8] = [0x54, 0x56, 0x4d, 0x43]  // "TVMC"
  migrationControlAppend(&bytes, 1, 2)
  migrationControlAppend(&bytes, UInt64(record.kind.rawValue), 2)
  migrationControlAppend(&bytes, record.epoch, 8)
  migrationControlAppend(&bytes, record.sequence, 8)
  migrationControlAppend(&bytes, UInt64(payloadBytes), 4)
  if isPositions {
    migrationControlAppend(&bytes, record.memoryNextSequence, 8)
    migrationControlAppend(&bytes, record.stateNextSequence, 8)
    migrationControlAppend(&bytes, record.stateObjectCount, 8)
    migrationControlAppend(&bytes, record.controlNextSequence, 8)
    if storagePayload {
      migrationControlAppend(&bytes, record.storageNextSequence, 8)
      migrationControlAppend(&bytes, record.storageObjectOrdinal, 8)
      migrationControlAppend(&bytes, record.storageObjectOffset, 8)
      migrationControlAppend(&bytes, record.storageFlags, 8)
    }
  }
  return bytes
}

/// Decode one canonical control record from the front of a byte stream.
/// Exact-shape rules match the data streams: unknown kinds, nonzero payload
/// on a payload-free kind, a wrong payload length and a `.max` sequence are
/// malformed, never skipped.
public func decodeMigrationControlRecord(
  _ bytes: [UInt8]
) -> Result<(record: MigrationControlRecord, consumed: Int), MigrationControlError> {
  guard bytes.count >= MigrationControlLimit.headerBytes else { return .failure(.truncated) }
  guard bytes[0] == 0x54 && bytes[1] == 0x56 && bytes[2] == 0x4d && bytes[3] == 0x43
  else { return .failure(.malformed) }
  guard migrationControlWord(bytes, 4, 2) == 1 else { return .failure(.unsupportedVersion) }
  guard let kind = MigrationControlRecordKind(rawValue: UInt16(migrationControlWord(bytes, 6, 2)))
  else { return .failure(.malformed) }
  let epoch = migrationControlWord(bytes, 8, 8)
  let sequence = migrationControlWord(bytes, 16, 8)
  let payloadLength = migrationControlWord(bytes, 24, 4)
  guard sequence != .max, payloadLength <= UInt64(MigrationControlLimit.payloadBytes)
  else { return .failure(.malformed) }
  if kind == .positions {
    guard payloadLength == UInt64(MigrationControlLimit.positionsPayloadBytes)
      || payloadLength == UInt64(MigrationControlLimit.storagePositionsPayloadBytes)
    else { return .failure(.malformed) }
  } else {
    guard payloadLength == 0 else { return .failure(.malformed) }
  }
  guard UInt64(bytes.count - MigrationControlLimit.headerBytes) >= payloadLength
  else { return .failure(.truncated) }
  let at = MigrationControlLimit.headerBytes
  let positions = kind == .positions
  let extendedStorage = positions && payloadLength == UInt64(MigrationControlLimit.storagePositionsPayloadBytes)
  let storageFlags = extendedStorage ? migrationControlWord(bytes, at + 56, 8) : 0
  if extendedStorage {
    // The longer spelling is canonical only when it is really storage
    // evidence. Otherwise the same frontier already has the original shorter
    // spelling and accepting both would make positions ambiguous.
    guard storageFlags & 1 != 0, storageFlags & ~UInt64(3) == 0
    else { return .failure(.malformed) }
  }
  let record = MigrationControlRecord(
    epoch: epoch, sequence: sequence, kind: kind,
    memoryNextSequence: positions ? migrationControlWord(bytes, at, 8) : 0,
    stateNextSequence: positions ? migrationControlWord(bytes, at + 8, 8) : 0,
    stateObjectCount: positions ? migrationControlWord(bytes, at + 16, 8) : 0,
    controlNextSequence: positions ? migrationControlWord(bytes, at + 24, 8) : 0,
    storageNextSequence: extendedStorage ? migrationControlWord(bytes, at + 32, 8) : 0,
    storageObjectOrdinal: extendedStorage ? migrationControlWord(bytes, at + 40, 8) : 0,
    storageObjectOffset: extendedStorage ? migrationControlWord(bytes, at + 48, 8) : 0,
    storageFlags: storageFlags)
  return .success((record, at + Int(payloadLength)))
}

/// Seal one control record for the direction its kind dictates. The epoch and
/// sequence inside the record are the envelope's, so no second spelling of
/// the same control fact exists.
public func sealAuthenticatedMigrationControlRecord(
  key: MigrationAuthenticationKey, record: MigrationControlRecord
) -> [UInt8]? {
  guard let payload = encodeMigrationControlRecord(record) else { return nil }
  return MigrationAuthentication.seal(
    key: key, stream: .control, direction: record.direction,
    epoch: record.epoch, sequence: record.sequence, payload: payload)
}

/// Open one control envelope. The expected direction is the caller's stream
/// ownership — a source only ever opens destination→source and a destination
/// source→destination — and after authentication the record's own kind must
/// agree with it, so direction is checked twice independent ways.
public func openExactAuthenticatedMigrationControlRecord(
  key: MigrationAuthenticationKey,
  direction: MigrationAuthenticationDirection,
  bytes: [UInt8]
) -> Result<MigrationControlRecord, MigrationAuthenticationError> {
  switch MigrationAuthentication.openExact(
    key: key, stream: .control, direction: direction, bytes: bytes)
  {
  case .failure(let error): return .failure(error)
  case .success(let envelope):
    switch decodeMigrationControlRecord(envelope.payload) {
    case .failure:
      return .failure(.malformed)
    case .success(let decoded):
      guard decoded.consumed == envelope.payload.count else { return .failure(.malformed) }
      let record = decoded.record
      guard record.epoch == envelope.epoch, record.sequence == envelope.sequence
      else { return .failure(.frameMismatch) }
      guard record.direction == direction else { return .failure(.wrongDirection) }
      return .success(record)
    }
  }
}

/// The source end of the control plane. It owns the source→destination
/// sequence and accepts only destination→source kinds. Its phase is the
/// ownership decision as this host knows it: `transferring` while ownership
/// is undecided, `committed` once this source has emitted the commit record
/// (the commit is durable the moment it is emitted into the authenticated
/// stream; a lost acknowledgement afterwards is not an abort) and `aborted`
/// when the attempt ended before commit. Retirement is local and becomes
/// possible only once the destination has acknowledged durability.
public struct MigrationSourceControl: Sendable {
  public enum Phase: Sendable {
    case transferring, committed, aborted
  }

  public let epoch: UInt64
  public private(set) var phase: Phase = .transferring
  /// The next sequence this peer emits. Sequences never rewind: a
  /// retransmission after reconnection is the identical record at its
  /// original sequence, so this counter only ever moves forward.
  public private(set) var outgoingSequence: UInt64 = 0
  public private(set) var expectedIncomingSequence: UInt64 = 0
  public private(set) var preparedReceived = false
  public private(set) var commitSent = false
  public private(set) var commitAcknowledged = false
  /// The one terminal record this direction can ever carry, exactly as first
  /// emitted. The source→destination stream has at most one record — commit
  /// or aborted, never both and never anything else — so retransmission is
  /// the identical record at the identical sequence, never a new spelling.
  public private(set) var terminalRecord: MigrationControlRecord?
  /// The most recent positions record accepted, in order. A reconnected
  /// source's resume evidence, nothing more.
  public private(set) var lastPositions: MigrationControlRecord?

  public init(epoch: UInt64) {
    self.epoch = epoch
  }

  /// Whether this source may retire its ownership of the machine: commit was
  /// accepted at the destination and its durability acknowledged. Nothing
  /// before that is retirement evidence, however the transport behaved.
  public var canRetire: Bool { phase == .committed && commitAcknowledged }

  /// Emit the commit record. The caller's fencing and durability evidence is
  /// required here because the record asserts it: a commit emitted without a
  /// fenced source or a durable decision would be a lie the destination acts
  /// on. Prepared must have been received — committing against a destination
  /// that never finished installing would move ownership onto a partial
  /// machine.
  public mutating func makeCommit(sourceFenced: Bool, decisionDurable: Bool) -> MigrationControlRecord? {
    guard phase == .transferring, preparedReceived, sourceFenced, decisionDurable
    else { return nil }
    let record = MigrationControlRecord(epoch: epoch, sequence: outgoingSequence, kind: .commit)
    outgoingSequence += 1
    commitSent = true
    terminalRecord = record
    phase = .committed
    return record
  }

  /// Emit the abort record. Abort exists exactly until commit: afterwards the
  /// machine has one owner and no byte of this epoch moves it back.
  public mutating func makeAborted() -> MigrationControlRecord? {
    guard phase == .transferring else { return nil }
    let record = MigrationControlRecord(epoch: epoch, sequence: outgoingSequence, kind: .aborted)
    outgoingSequence += 1
    terminalRecord = record
    phase = .aborted
    return record
  }

  /// Accept one authenticated, canonical record of the destination→source
  /// direction. Exactly-once is strict: the sequence must be the expected
  /// one, and a positions record is the mechanism that keeps it exact across
  /// reconnection rather than an exception to it.
  public mutating func accept(_ record: MigrationControlRecord) -> Result<Void, MigrationControlError> {
    guard record.epoch == epoch else { return .failure(.wrongEpoch) }
    guard record.direction == .destinationToSource else { return .failure(.kindNotPermitted) }
    guard record.sequence == expectedIncomingSequence else { return .failure(.sequenceMismatch) }
    switch record.kind {
    case .positions:
      // Positions may arrive in any ownership phase before commit resolves
      // it; after abort the stream is dead and nothing is accepted.
      guard phase != .aborted else { return .failure(.phaseRejects) }
      lastPositions = record
    case .prepared:
      // Idempotent for the same reason as the commit acknowledgement: after
      // a reconnection the destination re-emits prepared because it cannot
      // know whether the first one arrived. The effect is a flag already set.
      guard phase == .transferring else { return .failure(.phaseRejects) }
      preparedReceived = true
    case .commitAcknowledged:
      // Idempotent by design: after a reconnection the destination cannot
      // know whether the first acknowledgement arrived, so it emits another
      // at the next sequence of its own stream. Ordering stays exact — one
      // sequence per record — while the effect is a flag already set.
      guard phase == .committed, commitSent else { return .failure(.phaseRejects) }
      commitAcknowledged = true
    case .abandoned:
      // The destination gave up before commit. Ownership never moved, so the
      // attempt is simply over for this epoch; the machine keeps running here.
      guard phase == .transferring else { return .failure(.phaseRejects) }
      phase = .aborted
    case .commit, .aborted:
      return .failure(.kindNotPermitted)
    }
    expectedIncomingSequence += 1
    return .success(())
  }

  /// The record to re-emit after a reconnection, or nil when the destination's
  /// advertised control frontier proves nothing is uncertain. The frontier is
  /// the exact retransmission authority, as in the data streams: if it has not
  /// passed the terminal record's sequence the destination never accepted the
  /// ownership decision, and the re-emitted bytes are the identical record at
  /// the identical sequence — exactly-once comes from the frontier, not from
  /// suppressing retransmission. Once the frontier is past it, the decision
  /// was accepted and a lost acknowledgement afterwards is not an abort, so
  /// nothing is ever retransmitted again.
  public func retransmission(positions: MigrationControlRecord) -> MigrationControlRecord? {
    guard positions.kind == .positions, positions.epoch == epoch,
      let terminal = terminalRecord,
      positions.controlNextSequence <= terminal.sequence
    else { return nil }
    return terminal
  }
}

/// The destination end of the control plane. It owns the destination→source
/// sequence and accepts only source→destination kinds. Its phase mirrors the
/// machine installation's ownership phase: control records are accepted only
/// where the installation could act on them, so a commit that arrives before
/// prepared, or an abort after commit, is a protocol violation rather than a
/// state the machine must reconcile.
public struct MigrationDestinationControl: Sendable {
  public enum Phase: Sendable {
    case receiving, prepared, committed, abandoned
  }

  public let epoch: UInt64
  public private(set) var phase: Phase = .receiving
  public private(set) var outgoingSequence: UInt64 = 0
  public private(set) var expectedIncomingSequence: UInt64 = 0
  /// Whether the commit record's durability has been acknowledged. The
  /// acknowledgement is emitted once per authoritative connection unless
  /// replacement recovery must carry the same idempotent fact again.
  public private(set) var commitAcknowledgementSent = false
  /// The newest prepared record emitted, with its original migration-control
  /// sequence. Replacement recovery replays this exact fact before the new
  /// connection's positions record because ciphertext delivery of the old
  /// connection is unknowable.
  public private(set) var preparedRecord: MigrationControlRecord?
  /// The newest commit acknowledgement emitted. Like prepared it is
  /// idempotent recovery evidence, not a second ownership decision.
  public private(set) var commitAcknowledgementRecord: MigrationControlRecord?
  /// The abandonment record if this destination ended the epoch before its
  /// prepared promise. Replaying it is sufficient recovery; nothing after it
  /// matters.
  public private(set) var abandonedRecord: MigrationControlRecord?

  public init(epoch: UInt64) {
    self.epoch = epoch
  }

  /// Emit the positions record advertising every stream frontier. Callable in
  /// every phase but abandoned: the frontier is true whenever it is read, a
  /// reconnected source needs it most after failure, and after commit it is
  /// still the exact evidence that the ownership decision was accepted.
  /// `controlNextSequence` is this peer's own exact expectation, so the
  /// source re-emits an uncertain commit at precisely the right sequence.
  /// Construct the current positions fact at one explicit sequence without
  /// consuming that sequence. Replacement recovery uses this for positions-
  /// only gaps: when the original ciphertext did arrive the retransmission is
  /// ignored as an already consumed sequence, and when it did not the current
  /// frontier is the truthful positions fact to accept there.
  func positionsProof(
    sequence: UInt64,
    memoryNextSequence: UInt64, stateNextSequence: UInt64, stateObjectCount: UInt64,
    storagePosition: MigrationStoragePosition? = nil
  ) -> MigrationControlRecord? {
    if let storagePosition {
      guard storagePosition.sequence != .max, storagePosition.objectOrdinal >= 0
      else { return nil }
      return MigrationControlRecord(
        epoch: epoch, sequence: sequence, kind: .positions,
        memoryNextSequence: memoryNextSequence, stateNextSequence: stateNextSequence,
        stateObjectCount: stateObjectCount, controlNextSequence: expectedIncomingSequence,
        storageNextSequence: storagePosition.sequence,
        storageObjectOrdinal: UInt64(storagePosition.objectOrdinal),
        storageObjectOffset: storagePosition.objectOffset,
        storageFlags: storagePosition.streamFinished ? 3 : 1)
    }
    return MigrationControlRecord(
      epoch: epoch, sequence: sequence, kind: .positions,
      memoryNextSequence: memoryNextSequence, stateNextSequence: stateNextSequence,
      stateObjectCount: stateObjectCount, controlNextSequence: expectedIncomingSequence)
  }

  /// Emit positions as the next record of this control stream. The frontier
  /// values are read by the session where they are true; this type owns only
  /// their canonical control-record spelling and exact sequence.
  public mutating func makePositions(
    memoryNextSequence: UInt64, stateNextSequence: UInt64, stateObjectCount: UInt64,
    storagePosition: MigrationStoragePosition? = nil
  ) -> MigrationControlRecord? {
    guard phase != .abandoned else { return nil }
    guard let record = positionsProof(
      sequence: outgoingSequence,
      memoryNextSequence: memoryNextSequence,
      stateNextSequence: stateNextSequence,
      stateObjectCount: stateObjectCount,
      storagePosition: storagePosition)
    else { return nil }
    outgoingSequence += 1
    return record
  }

  /// Emit prepared. The caller supplies the evidence — both data streams
  /// finished and the complete machine installed, never executed — because
  /// the control plane cannot observe the machine itself. Re-emission while
  /// already prepared is deliberate: after a reconnection the destination
  /// cannot know whether the first prepared arrived, and the fact is as true
  /// the second time as the first, at the stream's next exact sequence.
  public mutating func makePrepared(streamsFinished: Bool, machineInstalled: Bool) -> MigrationControlRecord? {
    guard phase == .receiving || phase == .prepared, streamsFinished, machineInstalled
    else { return nil }
    let record = MigrationControlRecord(epoch: epoch, sequence: outgoingSequence, kind: .prepared)
    outgoingSequence += 1
    phase = .prepared
    preparedRecord = record
    return record
  }

  /// Emit the commit acknowledgement. Requires the durable decision: an
  /// acknowledgement of a commit the destination might still lose would let
  /// the source retire into a machine that does not exist. Within one
  /// connection the fact is emitted once; reconnection recovery is explicit
  /// because whether the old connection's ciphertext arrived is unknowable.
  public mutating func makeCommitAcknowledged(decisionDurable: Bool) -> MigrationControlRecord? {
    guard phase == .committed, decisionDurable, !commitAcknowledgementSent else { return nil }
    let record = MigrationControlRecord(
      epoch: epoch, sequence: outgoingSequence, kind: .commitAcknowledged)
    outgoingSequence += 1
    commitAcknowledgementSent = true
    commitAcknowledgementRecord = record
    return record
  }

  /// Re-emit the same commit acknowledgement fact on a replacement
  /// connection. This is not a second ownership decision: commit already
  /// happened exactly once, and the source's control plane treats repeated
  /// acknowledgements as the same fact at their own exact stream sequences.
  /// The old connection's emission cannot be delivery evidence, so suppressing
  /// this re-emission would strand a committed migration before retirement.
  public mutating func makeCommitAcknowledgedAfterReconnection(
    decisionDurable: Bool
  ) -> MigrationControlRecord? {
    guard phase == .committed, decisionDurable else { return nil }
    let record = MigrationControlRecord(
      epoch: epoch, sequence: outgoingSequence, kind: .commitAcknowledged)
    outgoingSequence += 1
    commitAcknowledgementSent = true
    commitAcknowledgementRecord = record
    return record
  }

  /// Emit abandonment. This exists only before the prepared promise: once
  /// prepared exists the source may commit at any time, so a unilateral
  /// destination abandonment could cross an in-flight commit and strand the
  /// one fenced machine. After prepared only the source's abort or commit can
  /// resolve the epoch; after commit the machine is this host's and there is
  /// nothing to abandon.
  public mutating func makeAbandoned() -> MigrationControlRecord? {
    guard phase == .receiving else { return nil }
    let record = MigrationControlRecord(epoch: epoch, sequence: outgoingSequence, kind: .abandoned)
    outgoingSequence += 1
    phase = .abandoned
    abandonedRecord = record
    return record
  }

  /// Accept one authenticated, canonical record of the source→destination
  /// direction. Commit is the atomic ownership move: it requires prepared,
  /// and after it an abort of this epoch is a violation, not a recovery path.
  public mutating func accept(_ record: MigrationControlRecord) -> Result<Void, MigrationControlError> {
    guard record.epoch == epoch else { return .failure(.wrongEpoch) }
    guard record.direction == .sourceToDestination else { return .failure(.kindNotPermitted) }
    guard record.sequence == expectedIncomingSequence else { return .failure(.sequenceMismatch) }
    switch record.kind {
    case .commit:
      guard phase == .prepared else { return .failure(.phaseRejects) }
      phase = .committed
    case .aborted:
      guard phase == .receiving || phase == .prepared else { return .failure(.phaseRejects) }
      phase = .abandoned
    case .positions, .prepared, .commitAcknowledged, .abandoned:
      return .failure(.kindNotPermitted)
    }
    expectedIncomingSequence += 1
    return .success(())
  }
}
