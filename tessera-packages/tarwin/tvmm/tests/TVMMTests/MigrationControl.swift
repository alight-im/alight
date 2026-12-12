import Testing

@testable import TVMM

private func controlKey() -> MigrationAuthenticationKey {
  MigrationAuthenticationKey([UInt8](repeating: 0xc3, count: 32))!
}

private func controlRecord(
  _ kind: MigrationControlRecordKind, sequence: UInt64, epoch: UInt64 = 9
) -> MigrationControlRecord {
  MigrationControlRecord(epoch: epoch, sequence: sequence, kind: kind)
}

private func accepted(_ result: Result<Void, MigrationControlError>) -> Bool {
  if case .success = result { return true }
  return false
}

private func rejected(
  _ result: Result<Void, MigrationControlError>, as error: MigrationControlError
) -> Bool {
  if case .failure(let failure) = result { return failure == error }
  return false
}

private func decodeFails(
  _ bytes: [UInt8], as error: MigrationControlError
) -> Bool {
  if case .failure(let failure) = decodeMigrationControlRecord(bytes) { return failure == error }
  return false
}

private func openFails(
  key: MigrationAuthenticationKey,
  direction: MigrationAuthenticationDirection,
  bytes: [UInt8], as error: MigrationAuthenticationError
) -> Bool {
  if case .failure(let failure) = openExactAuthenticatedMigrationControlRecord(
    key: key, direction: direction, bytes: bytes)
  { return failure == error }
  return false
}

@Test func controlRecordRoundTripsThroughCanonicalEncoding() throws {
  let positions = MigrationControlRecord(
    epoch: 9, sequence: 3, kind: .positions,
    memoryNextSequence: 41, stateNextSequence: 7, stateObjectCount: 5,
    controlNextSequence: 2)
  let encoded = try #require(encodeMigrationControlRecord(positions))
  let decoded = try decodeMigrationControlRecord(encoded).get()
  #expect(decoded.consumed == encoded.count)
  #expect(decoded.record == positions)

  for kind: MigrationControlRecordKind in [.prepared, .commit, .commitAcknowledged, .abandoned, .aborted] {
    let plain = controlRecord(kind, sequence: 0)
    let bytes = try #require(encodeMigrationControlRecord(plain))
    let round = try decodeMigrationControlRecord(bytes).get()
    #expect(round.record == plain)
  }
}

@Test func controlRecordRejectsNonCanonicalSpellings() throws {
  // A payload-free kind carrying positions words has no canonical spelling.
  let dirty = MigrationControlRecord(
    epoch: 9, sequence: 0, kind: .commit, memoryNextSequence: 1)
  #expect(encodeMigrationControlRecord(dirty) == nil)

  let positions = MigrationControlRecord(
    epoch: 9, sequence: 0, kind: .positions, memoryNextSequence: 1)
  var bytes = try #require(encodeMigrationControlRecord(positions))
  // A positions record with a truncated payload is truncation, not a shorter record.
  #expect(decodeFails(Array(bytes.dropLast(4)), as: .truncated))
  // A wrong payload length for the kind is malformed.
  bytes[24] = 24
  #expect(decodeFails(bytes, as: .malformed))
  // An unknown kind is malformed.
  var commit = try #require(encodeMigrationControlRecord(controlRecord(.commit, sequence: 0)))
  commit[6] = 0x40
  #expect(decodeFails(commit, as: .malformed))
}

@Test func controlEnvelopeAuthenticatesStreamDirectionAndPosition() throws {
  let key = controlKey()
  let record = controlRecord(.commit, sequence: 0)
  let envelope = try #require(sealAuthenticatedMigrationControlRecord(key: key, record: record))
  let opened = try openExactAuthenticatedMigrationControlRecord(
    key: key, direction: .sourceToDestination, bytes: envelope).get()
  #expect(opened == record)

  // The same envelope cannot pass as the opposite direction or with a wrong key.
  #expect(openFails(key: key, direction: .destinationToSource, bytes: envelope, as: .wrongDirection))
  let otherKey = try #require(MigrationAuthenticationKey([UInt8](repeating: 0x11, count: 32)))
  #expect(
    openFails(key: otherKey, direction: .sourceToDestination, bytes: envelope,
      as: .authenticationFailed))

  // A control envelope cannot be transplanted into the memory stream.
  if case .failure(let error) = openExactAuthenticatedMigrationMemoryFrame(key: key, bytes: envelope) {
    #expect(error == .wrongStream)
  } else {
    Issue.record("control envelope opened as a memory frame")
  }
}

@Test func controlProtocolCarriesOneMigrationToCommitAndRetirement() throws {
  let key = controlKey()
  var source = MigrationSourceControl(epoch: 9)
  var destination = MigrationDestinationControl(epoch: 9)

  // Reconnect handshake: the destination advertises every stream frontier.
  let positionsValue = destination.makePositions(
    memoryNextSequence: 12, stateNextSequence: 0, stateObjectCount: 0)
  let positions = try #require(positionsValue)
  #expect(positions.controlNextSequence == 0)
  #expect(accepted(source.accept(positions)))
  #expect(source.lastPositions?.memoryNextSequence == 12)

  // Commit before prepared is impossible on both ends.
  #expect(source.makeCommit(sourceFenced: true, decisionDurable: true) == nil)
  #expect(rejected(destination.accept(controlRecord(.commit, sequence: 0)), as: .phaseRejects))

  let preparedValue = destination.makePrepared(streamsFinished: true, machineInstalled: true)
  let prepared = try #require(preparedValue)
  #expect(accepted(source.accept(prepared)))

  // Commit without fencing or durability evidence is never emitted.
  #expect(source.makeCommit(sourceFenced: false, decisionDurable: true) == nil)
  #expect(source.makeCommit(sourceFenced: true, decisionDurable: false) == nil)

  let commitValue = source.makeCommit(sourceFenced: true, decisionDurable: true)
  let commit = try #require(commitValue)
  // The wire form survives authentication and decoding end to end.
  let envelope = try #require(sealAuthenticatedMigrationControlRecord(key: key, record: commit))
  let wireCommit = try openExactAuthenticatedMigrationControlRecord(
    key: key, direction: .sourceToDestination, bytes: envelope).get()
  #expect(accepted(destination.accept(wireCommit)))
  #expect(destination.phase == .committed)

  // After commit no byte of this epoch moves ownership back.
  #expect(rejected(destination.accept(controlRecord(.aborted, sequence: 1)), as: .phaseRejects))
  #expect(source.makeAborted() == nil)
  #expect(destination.makeAbandoned() == nil)

  // Retirement waits on the acknowledged durable decision.
  #expect(!source.canRetire)
  let acknowledgementValue = destination.makeCommitAcknowledged(decisionDurable: true)
  let acknowledgement = try #require(acknowledgementValue)
  #expect(accepted(source.accept(acknowledgement)))
  #expect(source.canRetire)
}

@Test func controlProtocolAbortsExactlyUntilCommit() throws {
  var source = MigrationSourceControl(epoch: 9)
  var destination = MigrationDestinationControl(epoch: 9)

  let abortedValue = source.makeAborted()
  let aborted = try #require(abortedValue)
  #expect(accepted(destination.accept(aborted)))
  #expect(destination.phase == .abandoned)
  #expect(source.phase == .aborted)

  // A late commit of this epoch has nowhere to go: the source cannot emit one
  // and the destination rejects everything further.
  #expect(source.makeCommit(sourceFenced: true, decisionDurable: true) == nil)

  // Destination-initiated abandonment before the prepared promise ends the
  // attempt while the source keeps the machine.
  var source2 = MigrationSourceControl(epoch: 9)
  var destination2 = MigrationDestinationControl(epoch: 9)
  let abandonedValue = destination2.makeAbandoned()
  let abandoned = try #require(abandonedValue)
  #expect(accepted(source2.accept(abandoned)))
  #expect(source2.phase == .aborted)
  #expect(destination2.phase == .abandoned)
}

@Test func controlDestinationCannotAbandonAfterThePreparedPromise() throws {
  var destination = MigrationDestinationControl(epoch: 12)
  let earlyAbandonment = destination.makeAbandoned()
  #expect(earlyAbandonment != nil)

  var preparedDestination = MigrationDestinationControl(epoch: 12)
  let preparedValue = preparedDestination.makePrepared(streamsFinished: true, machineInstalled: true)
  #expect(preparedValue != nil)
  // Prepared is a promise even before the network proves its delivery: the
  // source may commit once it receives that fact, so only a source abort or
  // commit may resolve the epoch from here.
  let postPreparedAbandonment = preparedDestination.makeAbandoned()
  #expect(postPreparedAbandonment == nil)
}

@Test func controlSequencesAreExactlyOnceInBothDirections() throws {
  var source = MigrationSourceControl(epoch: 9)
  var destination = MigrationDestinationControl(epoch: 9)

  // A gap or replay in either direction is rejected without consuming.
  #expect(rejected(source.accept(controlRecord(.positions, sequence: 1)), as: .sequenceMismatch))
  let positions = MigrationControlRecord(
    epoch: 9, sequence: 0, kind: .positions, controlNextSequence: 0)
  #expect(accepted(source.accept(positions)))
  #expect(rejected(source.accept(positions), as: .sequenceMismatch))

  // A record of the wrong direction or epoch never reaches sequence state.
  #expect(rejected(source.accept(controlRecord(.commit, sequence: 1)), as: .kindNotPermitted))
  #expect(rejected(destination.accept(controlRecord(.prepared, sequence: 0)), as: .kindNotPermitted))
  #expect(rejected(source.accept(controlRecord(.positions, sequence: 1, epoch: 10)), as: .wrongEpoch))
  #expect(source.expectedIncomingSequence == 1)
}

@Test func controlFrontierResolvesAnUncertainCommitAfterReconnection() throws {
  var source = MigrationSourceControl(epoch: 9)
  var destination = MigrationDestinationControl(epoch: 9)

  #expect(accepted(source.accept(controlRecord(.prepared, sequence: 0))))
  // The destination finished installing the machine, so a commit it then
  // receives is the ownership decision, not a phase violation.
  _ = destination.makePrepared(streamsFinished: true, machineInstalled: true)
  let commitValue = source.makeCommit(sourceFenced: true, decisionDurable: true)
  let commit = try #require(commitValue)
  #expect(commit.sequence == 0)

  // Case one: the commit never arrived. The destination's frontier is still
  // 0, so the source retransmits the identical record at the identical
  // sequence and the destination accepts it as the one ownership decision.
  let missed = MigrationControlRecord(
    epoch: 9, sequence: 2, kind: .positions, controlNextSequence: 0)
  let retransmitted = try #require(source.retransmission(positions: missed))
  #expect(retransmitted == commit)
  #expect(accepted(destination.accept(retransmitted)))
  #expect(destination.phase == .committed)

  // Case two: the commit did arrive. The frontier is past its sequence and
  // nothing is retransmitted — a lost acknowledgement is not an abort.
  let arrived = MigrationControlRecord(
    epoch: 9, sequence: 3, kind: .positions, controlNextSequence: 1)
  #expect(source.retransmission(positions: arrived) == nil)
  #expect(rejected(destination.accept(commit), as: .sequenceMismatch))

  // A record of another kind or epoch is no retransmission evidence.
  #expect(source.retransmission(positions: controlRecord(.prepared, sequence: 4)) == nil)
  let alien = MigrationControlRecord(
    epoch: 10, sequence: 0, kind: .positions, controlNextSequence: 0)
  #expect(source.retransmission(positions: alien) == nil)
}

@Test func commitAcknowledgementIsIdempotentAcrossReconnection() throws {
  var source = MigrationSourceControl(epoch: 9)
  #expect(accepted(source.accept(controlRecord(.prepared, sequence: 0))))
  let emittedCommit = source.makeCommit(sourceFenced: true, decisionDurable: true)
  _ = try #require(emittedCommit)
  #expect(accepted(source.accept(controlRecord(.commitAcknowledged, sequence: 1))))
  #expect(source.canRetire)
  // The destination cannot know whether the first acknowledgement arrived, so
  // its re-emission at the stream's next sequence is accepted as the same
  // fact rather than rejected as a protocol violation.
  #expect(accepted(source.accept(controlRecord(.commitAcknowledged, sequence: 2))))
  #expect(source.canRetire)
}
