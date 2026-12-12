import Testing

@testable import TVMM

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

private func sessionPage(_ page: UInt64) -> [UInt8] {
  [UInt8](repeating: UInt8(truncatingIfNeeded: page + 1), count: 4096)
}

private struct SessionRig {
  var source = (0..<UInt64(4)).flatMap { sessionPage($0) }
  var destination = [UInt8](repeating: 0, count: 4 * 4096)
  var appliedState: [MigrationStateFrameContent] = []

  func readMemory(_ page: UInt64) -> [UInt8]? {
    guard page < 4 else { return nil }
    let first = Int(page) * 4096
    return Array(source[first..<(first + 4096)])
  }

  mutating func writeMemory(_ offset: UInt64, _ bytes: [UInt8]) -> Bool {
    guard offset <= UInt64(destination.count), bytes.count <= destination.count - Int(offset)
    else { return false }
    destination.replaceSubrange(Int(offset)..<(Int(offset) + bytes.count), with: bytes)
    return true
  }

  mutating func applyState(_ content: MigrationStateFrameContent) -> Bool {
    appliedState.append(content)
    return true
  }
}

private func makeSessions(epoch: UInt64 = 9) throws -> (
  source: MigrationSourceSession, destination: MigrationDestinationSession
) {
  let sourceTransfer = try #require(
    MigrationSourceTransfer(
      epoch: epoch, memoryBytes: 4 * 4096, pageShift: 12, cpuCount: 2, requiredDevices: 0b10))
  let destinationTransfer = try #require(
    MigrationDestinationTransfer(
      epoch: epoch, memoryBytes: 4 * 4096, pageShift: 12, cpuCount: 2, requiredDevices: 0b10))
  return try (
    #require(MigrationSourceSession(transfer: sourceTransfer)),
    #require(MigrationDestinationSession(transfer: destinationTransfer)))
}

/// Drive the whole data plane of both sessions: precopy, stop-and-copy and
/// the stopped-state stream, feeding every accepted frame straight into the
/// destination installation.
private func driveDataPlane(
  rig: inout SessionRig,
  source: inout MigrationSourceSession,
  destination: inout MigrationDestinationSession
) -> Bool {
  let emitMemory = { (frame: MigrationFrame, _: [UInt8]) in
    destination.acceptMemoryFrame(frame) { offset, bytes in rig.writeMemory(offset, bytes) }
  }
  let emitState = { (frame: MigrationStateFrame, _: [UInt8]) in
    destination.acceptStateFrame(frame) { content in rig.applyState(content) }
  }
  guard source.beginPrecopy(read: { rig.readMemory($0) }, emit: emitMemory)
  else { return false }
  return source.stopAndCapture(
    cpusExited: true, dmaDrained: true, inputsFrozen: true,
    dirtyWords: [0], irqTimerSaved: true, destinationMemoryDurable: true,
    readMemory: { rig.readMemory($0) },
    cpuState: { index in [0xc0, UInt8(index)] },
    deviceState: { index in [0xd0, UInt8(index)] },
    emitMemory: emitMemory, emitState: emitState)
}

@Test func sessionCarriesOneMigrationFromPrecopyToRetirement() throws {
  var rig = SessionRig()
  var (source, destination) = try makeSessions()

  // The data plane moves no ownership: positions and prepared do not exist
  // for a partial machine and commit is impossible before prepared.
  #expect(driveDataPlane(rig: &rig, source: &source, destination: &destination))
  #expect(rig.destination == rig.source)
  #expect(destination.transfer.phase == .prepared)
  #expect(source.commit(sourceFenced: true, decisionDurable: true) == nil)

  // The destination's positions record carries the installation's own exact
  // frontiers, not a caller's assertion.
  let positionsValue = destination.makePositions()
  let positions = try #require(positionsValue)
  #expect(positions.memoryNextSequence == destination.transfer.memoryNextSequence)
  #expect(positions.stateNextSequence == destination.transfer.stateNextSequence)
  #expect(positions.controlNextSequence == 0)
  #expect(accepted(source.acceptControl(positions)))

  // Prepared is the verification proof: accepting it moves the checkpoint in
  // the same step as the control plane.
  let preparedValue = destination.makePrepared()
  let prepared = try #require(preparedValue)
  #expect(accepted(source.acceptControl(prepared)))
  #expect(source.transfer.checkpoint.phase == .prepared)
  #expect(source.control.preparedReceived)

  // Commit is one indivisible step: the checkpoint commits exactly when the
  // record exists, and the destination's acceptance moves its installation in
  // the same step as its control plane.
  #expect(source.commit(sourceFenced: false, decisionDurable: true) == nil)
  let commitValue = source.commit(sourceFenced: true, decisionDurable: true)
  let commit = try #require(commitValue)
  #expect(source.transfer.checkpoint.phase == .committed)
  #expect(accepted(destination.acceptControl(commit)))
  #expect(destination.transfer.phase == .committed)
  #expect(destination.control.phase == .committed)

  // After commit nothing of this epoch moves ownership back in either half.
  #expect(source.abort() == nil)
  #expect(destination.abandon() == nil)
  #expect(rejected(
    destination.acceptControl(
      MigrationControlRecord(epoch: 9, sequence: 1, kind: .aborted)),
    as: .phaseRejects))

  // Retirement waits for the acknowledged durable decision, then both halves
  // retire together.
  #expect(!source.control.canRetire)
  let prematureRetire = source.retire()
  #expect(!prematureRetire)
  let ackValue = destination.makeCommitAcknowledged(decisionDurable: true)
  let ack = try #require(ackValue)
  #expect(accepted(source.acceptControl(ack)))
  #expect(source.control.canRetire)
  let finalRetire = source.retire()
  #expect(finalRetire)
  #expect(source.transfer.checkpoint.phase == .retired)
}

@Test func sessionPositionsRewindCapturedTransferBeforeAcceptingControl() throws {
  var rig = SessionRig()
  var (source, destination) = try makeSessions()
  #expect(driveDataPlane(rig: &rig, source: &source, destination: &destination))
  #expect(source.transfer.checkpoint.phase == .captured)

  // No control input has been consumed yet, so sequence zero can carry a
  // reconnect frontier. The state stream is complete but the memory finish
  // (the source's memory sequence one) is uncertain. Control acceptance only
  // records the evidence; the explicit replacement-connection reconciliation
  // rewinds the capture into the stopped machine whose memory must be
  // conservatively repaired.
  let positions = MigrationControlRecord(
    epoch: 9, sequence: 0, kind: .positions,
    memoryNextSequence: 1, stateNextSequence: 4, stateObjectCount: 4)
  #expect(accepted(source.acceptControl(positions)))
  let reconciled = source.reconcilePositions()
  #expect(reconciled)
  #expect(source.transfer.memoryRepairPending)
  #expect(!source.transfer.memoryFinished)
  #expect(source.transfer.checkpoint.phase == .stopped)
  #expect(source.transfer.memorySequence == 1)
  #expect(source.transfer.stateSequence == 4)
  #expect(source.control.expectedIncomingSequence == 1)

  // A frontier ahead of everything this source emitted is valid control
  // input but impossible recovery evidence: explicit reconciliation refuses
  // it without moving the data positions. Control acceptance itself remains
  // sequence-exact because positions are evidence records, not data effects.
  let ahead = MigrationControlRecord(
    epoch: 9, sequence: 1, kind: .positions,
    memoryNextSequence: 3, stateNextSequence: 4, stateObjectCount: 4)
  #expect(accepted(source.acceptControl(ahead)))
  let aheadReconciled = source.reconcilePositions()
  #expect(!aheadReconciled)
  #expect(source.transfer.memorySequence == 1)
  #expect(source.control.expectedIncomingSequence == 2)
}

@Test func sessionAbortsInLockstepBeforeCommit() throws {
  var rig = SessionRig()
  var (source, destination) = try makeSessions()
  #expect(driveDataPlane(rig: &rig, source: &source, destination: &destination))

  // Source-initiated abort: the record and the checkpoint abortion are one
  // step, and its acceptance discards the prepared installation in one step.
  let abortedValue = source.abort()
  let aborted = try #require(abortedValue)
  #expect(source.control.phase == .aborted)
  #expect(accepted(destination.acceptControl(aborted)))
  #expect(destination.transfer.phase == .abandoned)
  #expect(destination.control.phase == .abandoned)

  // Destination-initiated abandonment: same lockstep in the other direction.
  var rig2 = SessionRig()
  var (source2, destination2) = try makeSessions()
  #expect(driveDataPlane(rig: &rig2, source: &source2, destination: &destination2))
  let abandonedValue = destination2.abandon()
  let abandoned = try #require(abandonedValue)
  #expect(destination2.transfer.phase == .abandoned)
  #expect(accepted(source2.acceptControl(abandoned)))
  #expect(source2.control.phase == .aborted)
  // A late commit has nowhere to go in either half.
  #expect(source2.commit(sourceFenced: true, decisionDurable: true) == nil)
}

@Test func sessionSourceAbortResolvesAPreparedDestination() throws {
  var rig = SessionRig()
  var (source, destination) = try makeSessions()
  #expect(driveDataPlane(rig: &rig, source: &source, destination: &destination))

  let positionsValue = destination.makePositions()
  let positions = try #require(positionsValue)
  #expect(accepted(source.acceptControl(positions)))
  let preparedValue = destination.makePrepared()
  let prepared = try #require(preparedValue)
  #expect(accepted(source.acceptControl(prepared)))
  #expect(source.control.preparedReceived)
  #expect(destination.control.phase == .prepared)

  // The destination cannot abandon after that promise, but the source still
  // owns the machine until commit and its abort resolves the epoch in both
  // halves without crossing an ownership decision.
  let postPreparedAbandonment = destination.abandon()
  #expect(postPreparedAbandonment == nil)
  let abortedValue = source.abort()
  let aborted = try #require(abortedValue)
  #expect(source.control.phase == .aborted)
  #expect(accepted(destination.acceptControl(aborted)))
  #expect(destination.control.phase == .abandoned)
  #expect(destination.transfer.phase == .abandoned)
}

@Test func sessionRejectsOutOfPhaseControlWithoutMovingEitherHalf() throws {
  var (source, destination) = try makeSessions()

  // A commit record of the right sequence but before prepared is a phase
  // violation and neither half moves.
  let earlyCommit = MigrationControlRecord(epoch: 9, sequence: 0, kind: .commit)
  #expect(rejected(destination.acceptControl(earlyCommit), as: .phaseRejects))
  #expect(destination.transfer.phase == .receiving)
  #expect(destination.control.phase == .receiving)
  #expect(destination.control.expectedIncomingSequence == 0)

  // Wrong epochs, directions and sequences move nothing on the source either.
  #expect(rejected(
    source.acceptControl(MigrationControlRecord(epoch: 10, sequence: 0, kind: .positions)),
    as: .wrongEpoch))
  #expect(rejected(
    source.acceptControl(MigrationControlRecord(epoch: 9, sequence: 0, kind: .commit)),
    as: .kindNotPermitted))
  #expect(rejected(
    source.acceptControl(MigrationControlRecord(epoch: 9, sequence: 1, kind: .positions)),
    as: .sequenceMismatch))
  #expect(source.control.expectedIncomingSequence == 0)
  #expect(source.transfer.checkpoint.phase == .running)
}

@Test func sessionPreparedReemissionIsTheSameFactAfterReconnection() throws {
  var rig = SessionRig()
  var (source, destination) = try makeSessions()
  #expect(driveDataPlane(rig: &rig, source: &source, destination: &destination))

  let firstValue = destination.makePrepared()
  let first = try #require(firstValue)
  #expect(accepted(source.acceptControl(first)))
  #expect(source.transfer.checkpoint.phase == .prepared)

  // After a reconnection the destination cannot know whether the first
  // prepared arrived, so it re-emits the same fact at its stream's next
  // sequence. Acceptance is the idempotent fact, not a phase violation, and
  // the checkpoint moves exactly once.
  let secondValue = destination.makePrepared()
  let second = try #require(secondValue)
  #expect(second.sequence == first.sequence + 1)
  #expect(accepted(source.acceptControl(second)))
  #expect(source.transfer.checkpoint.phase == .prepared)
  #expect(source.control.preparedReceived)

  // Commit afterwards is undisturbed.
  let commitValue = source.commit(sourceFenced: true, decisionDurable: true)
  #expect(commitValue != nil)
}

@Test func sessionReconnectionResumesFromTheExactFrontiers() throws {
  var rig = SessionRig()
  var (source, destination) = try makeSessions()
  #expect(driveDataPlane(rig: &rig, source: &source, destination: &destination))
  let preparedValue = destination.makePrepared()
  let prepared = try #require(preparedValue)
  #expect(accepted(source.acceptControl(prepared)))
  let commitValue = source.commit(sourceFenced: true, decisionDurable: true)
  let commit = try #require(commitValue)

  // The connection drops with the commit uncertain. After reconnection the
  // destination advertises its frontier; still zero, so the source re-emits
  // the identical record at the identical sequence and the destination
  // accepts it as the one ownership decision.
  let missedPositionsValue = destination.makePositions()
  let missedPositions = try #require(missedPositionsValue)
  #expect(missedPositions.controlNextSequence == 0)
  #expect(missedPositions.memoryNextSequence == destination.transfer.memoryNextSequence)
  let retransmitted = try #require(source.retransmission(positions: missedPositions))
  #expect(retransmitted == commit)
  #expect(accepted(destination.acceptControl(retransmitted)))
  #expect(destination.transfer.phase == .committed)

  // Once the frontier is past the commit nothing is retransmitted: a lost
  // acknowledgement afterwards is not an abort.
  let arrivedPositionsValue = destination.makePositions()
  let arrivedPositions = try #require(arrivedPositionsValue)
  #expect(arrivedPositions.controlNextSequence == 1)
  #expect(source.retransmission(positions: arrivedPositions) == nil)
}
