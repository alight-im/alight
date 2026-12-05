import Testing

@testable import TVMM

private func destinationKey() -> MigrationAuthenticationKey {
  MigrationAuthenticationKey([UInt8](repeating: 0x5a, count: 32))!
}

private func destinationPage(_ page: UInt64) -> [UInt8] {
  [UInt8](repeating: UInt8(truncatingIfNeeded: page + 1), count: 4096)
}

private struct DestinationRig {
  var memory = [UInt8](repeating: 0, count: 4 * 4096)
  var appliedState: [MigrationStateFrameContent] = []

  mutating func write(_ offset: UInt64, _ bytes: [UInt8]) -> Bool {
    guard offset <= UInt64(memory.count), bytes.count <= memory.count - Int(offset)
    else { return false }
    memory.replaceSubrange(Int(offset)..<(Int(offset) + bytes.count), with: bytes)
    return true
  }

  mutating func apply(_ content: MigrationStateFrameContent) -> Bool {
    appliedState.append(content)
    return true
  }
}

private func memoryFrame(
  epoch: UInt64, sequence: UInt64, firstPage: UInt64, pageCount: UInt32
) -> MigrationFrame {
  var payload: [UInt8] = []
  for page in firstPage..<(firstPage + UInt64(pageCount)) {
    payload.append(contentsOf: destinationPage(page))
  }
  return MigrationFrame(
    epoch: epoch, sequence: sequence, pageShift: 12,
    content: .memory(
      MigrationMemoryRun(firstPage: firstPage, pageCount: pageCount)!, payload))
}

@Test func migrationDestinationReceivesCompleteMachineAndCommits() throws {
  var rig = DestinationRig()
  var destination = try #require(
    MigrationDestinationTransfer(
      epoch: 9, memoryBytes: 4 * 4096, pageShift: 12, cpuCount: 2,
      requiredDevices: 0b101))
  #expect(destination.phase == .receiving)

  // Memory stream: two runs then finish. A sequence ahead of the frontier is
  // refused before anything is written.
  let earlyRun = destination.acceptMemoryFrame(
    memoryFrame(epoch: 9, sequence: 1, firstPage: 0, pageCount: 2)
  ) { offset, bytes in rig.write(offset, bytes) }
  #expect(!earlyRun)
  let firstRun = destination.acceptMemoryFrame(
    memoryFrame(epoch: 9, sequence: 0, firstPage: 0, pageCount: 2)
  ) { offset, bytes in rig.write(offset, bytes) }
  #expect(firstRun)
  let secondRun = destination.acceptMemoryFrame(
    memoryFrame(epoch: 9, sequence: 1, firstPage: 2, pageCount: 2)
  ) { offset, bytes in rig.write(offset, bytes) }
  #expect(secondRun)
  #expect(rig.memory == (0..<4).flatMap { destinationPage(UInt64($0)) })
  #expect(!destination.memory.finished)

  // State arrives before the memory finish frame: cross-stream order is not
  // a correctness relation, so both CPUs install in canonical order and the
  // machine is still not prepared while memory is open.
  let cpuFrame = { (index: UInt16, sequence: UInt64) in
    MigrationStateFrame(
      epoch: 9, sequence: sequence, content: .cpu(index: index, payload: [0xc0, UInt8(index)]))
  }
  let cpuZero = destination.acceptStateFrame(cpuFrame(0, 0)) { rig.apply($0) }
  #expect(cpuZero)
  let cpuOne = destination.acceptStateFrame(cpuFrame(1, 1)) { rig.apply($0) }
  #expect(cpuOne)
  // Devices must ascend by bit position: bit 0 before bit 2.
  let deviceAhead = destination.acceptStateFrame(
    MigrationStateFrame(epoch: 9, sequence: 2, content: .device(index: 2, payload: [0xd2]))
  ) { rig.apply($0) }
  #expect(!deviceAhead)
  // Finish while required device bit 2 is still missing is refused without
  // consuming its sequence.
  let earlyFinish = destination.acceptStateFrame(
    MigrationStateFrame(epoch: 9, sequence: 2, content: .finish)
  ) { rig.apply($0) }
  #expect(!earlyFinish)
  #expect(destination.stateNextSequence == 2)
  let deviceZero = destination.acceptStateFrame(
    MigrationStateFrame(epoch: 9, sequence: 2, content: .device(index: 0, payload: [0xd0]))
  ) { rig.apply($0) }
  #expect(deviceZero)
  let deviceTwo = destination.acceptStateFrame(
    MigrationStateFrame(epoch: 9, sequence: 3, content: .device(index: 2, payload: [0xd2]))
  ) { rig.apply($0) }
  #expect(deviceTwo)
  // State finish completes first here, while memory is still open: the
  // machine is not prepared until both streams have finished.
  let stateFinish = destination.acceptStateFrame(
    MigrationStateFrame(epoch: 9, sequence: 4, content: .finish)
  ) { rig.apply($0) }
  #expect(stateFinish)
  #expect(destination.state.finished)
  #expect(destination.phase == .receiving)
  let memoryFinish = destination.acceptMemoryFrame(
    MigrationFrame(epoch: 9, sequence: 2, pageShift: 12, content: .finish)
  ) { offset, bytes in rig.write(offset, bytes) }
  #expect(memoryFinish)
  #expect(destination.memory.finished)
  #expect(destination.phase == .prepared)
  #expect(rig.appliedState.count == 5)

  // Ownership moves only on a fenced, durable commit; nothing less.
  let unfenced = destination.commit(sourceFenced: false, decisionDurable: true)
  #expect(!unfenced)
  let undurable = destination.commit(sourceFenced: true, decisionDurable: false)
  #expect(!undurable)
  let committed = destination.commit(sourceFenced: true, decisionDurable: true)
  #expect(committed)
  #expect(destination.phase == .committed)

  // After commit the epoch is terminal: no frame of it is ever accepted again
  // and abandonment no longer exists.
  let lateFrame = destination.acceptMemoryFrame(
    MigrationFrame(epoch: 9, sequence: 3, pageShift: 12, content: .finish)
  ) { offset, bytes in rig.write(offset, bytes) }
  #expect(!lateFrame)
  let lateAbandon = destination.abandon()
  #expect(!lateAbandon)
}

@Test func migrationDestinationAbandonsBeforeCommitAndNeverAfterwards() throws {
  var rig = DestinationRig()
  var destination = try #require(
    MigrationDestinationTransfer(
      epoch: 3, memoryBytes: 4 * 4096, pageShift: 12, cpuCount: 1,
      requiredDevices: 0))
  let firstRun = destination.acceptMemoryFrame(
    memoryFrame(epoch: 3, sequence: 0, firstPage: 0, pageCount: 2)
  ) { offset, bytes in rig.write(offset, bytes) }
  #expect(firstRun)
  let abandoned = destination.abandon()
  #expect(abandoned)
  #expect(destination.phase == .abandoned)
  // Positions are terminal: neither stream moves again.
  let lateRun = destination.acceptMemoryFrame(
    memoryFrame(epoch: 3, sequence: 1, firstPage: 2, pageCount: 2)
  ) { offset, bytes in rig.write(offset, bytes) }
  #expect(!lateRun)
  let lateState = destination.acceptStateFrame(
    MigrationStateFrame(epoch: 3, sequence: 0, content: .cpu(index: 0, payload: [1]))
  ) { rig.apply($0) }
  #expect(!lateState)
  let lateCommit = destination.commit(sourceFenced: true, decisionDurable: true)
  #expect(!lateCommit)
  let twiceAbandoned = destination.abandon()
  #expect(!twiceAbandoned)
  #expect(destination.memoryNextSequence == 1)
  #expect(rig.memory[..<(2 * 4096)].allSatisfy { $0 != 0 })
  #expect(rig.memory[(2 * 4096)...].allSatisfy { $0 == 0 })
}

@Test func migrationDestinationRejectsForeignEpochsAndShapeMismatch() throws {
  var rig = DestinationRig()
  #expect(
    MigrationDestinationTransfer(
      epoch: 1, memoryBytes: 4096 + 1, pageShift: 12, cpuCount: 1, requiredDevices: 0) == nil)
  #expect(
    MigrationDestinationTransfer(
      epoch: 1, memoryBytes: 4096, pageShift: 12, cpuCount: 0, requiredDevices: 0) == nil)
  #expect(
    MigrationDestinationTransfer(
      epoch: 1, memoryBytes: 4096, pageShift: 13, cpuCount: 1, requiredDevices: 0) == nil)

  var destination = try #require(
    MigrationDestinationTransfer(
      epoch: 7, memoryBytes: 4 * 4096, pageShift: 12, cpuCount: 1, requiredDevices: 0))
  // Another epoch's frame is not this machine's, whatever it carries.
  let foreign = destination.acceptMemoryFrame(
    memoryFrame(epoch: 8, sequence: 0, firstPage: 0, pageCount: 1)
  ) { offset, bytes in rig.write(offset, bytes) }
  #expect(!foreign)
  // A run beyond the machine's memory never reaches the write closure.
  var wrote = false
  let outOfBounds = destination.acceptMemoryFrame(
    memoryFrame(epoch: 7, sequence: 0, firstPage: 3, pageCount: 2)
  ) { offset, bytes in
    wrote = true
    return rig.write(offset, bytes)
  }
  #expect(!outOfBounds)
  #expect(!wrote)
  #expect(destination.memoryNextSequence == 0)
}

@Test func migrationDestinationResumesMemoryAtTheExactAcceptedFrontier() throws {
  var rig = DestinationRig()
  var destination = try #require(
    MigrationDestinationTransfer(
      epoch: 5, memoryBytes: 4 * 4096, pageShift: 12, cpuCount: 1,
      requiredDevices: 0))

  // A transport interruption after the first run leaves the receiver at
  // sequence 1 with pages 0 and 1 covered; the source resumes there.
  let firstRun = destination.acceptMemoryFrame(
    memoryFrame(epoch: 5, sequence: 0, firstPage: 0, pageCount: 2)
  ) { offset, bytes in rig.write(offset, bytes) }
  #expect(firstRun)
  let resumeSequence = destination.memoryNextSequence
  #expect(resumeSequence == 1)
  // A replay and a gap are not the resume position; both are refused without
  // moving anything. The retransmitted frame then carries the exact frontier
  // sequence; re-covering pages is idempotent by the receiver's coverage set,
  // so the sender's copy of pages 0 and 1 inside the resume run is safe.
  let replay = destination.acceptMemoryFrame(
    memoryFrame(epoch: 5, sequence: 0, firstPage: 0, pageCount: 2)
  ) { offset, bytes in rig.write(offset, bytes) }
  #expect(!replay)
  let gap = destination.acceptMemoryFrame(
    memoryFrame(epoch: 5, sequence: 2, firstPage: 2, pageCount: 2)
  ) { offset, bytes in rig.write(offset, bytes) }
  #expect(!gap)
  #expect(destination.memoryNextSequence == 1)
  let resumed = destination.acceptMemoryFrame(
    memoryFrame(epoch: 5, sequence: resumeSequence, firstPage: 0, pageCount: 4)
  ) { offset, bytes in rig.write(offset, bytes) }
  #expect(resumed)
  #expect(rig.memory == (0..<4).flatMap { destinationPage(UInt64($0)) })
  let finished = destination.acceptMemoryFrame(
    MigrationFrame(epoch: 5, sequence: 2, pageShift: 12, content: .finish)
  ) { offset, bytes in rig.write(offset, bytes) }
  #expect(finished)
  #expect(destination.memory.finished)
}

@Test func migrationDestinationAuthenticatesEnvelopesBeforeOwnership() throws {
  let key = destinationKey()
  let wrongKey = try #require(MigrationAuthenticationKey([UInt8](repeating: 0x33, count: 32)))
  var rig = DestinationRig()
  var destination = try #require(
    MigrationDestinationTransfer(
      epoch: 11, memoryBytes: 4 * 4096, pageShift: 12, cpuCount: 1,
      requiredDevices: 0))

  let frame = memoryFrame(epoch: 11, sequence: 0, firstPage: 0, pageCount: 1)
  let envelope = try #require(sealAuthenticatedMigrationMemoryFrame(key: key, frame: frame))

  // A wrong key authenticates nothing and moves no position.
  switch destination.acceptMemoryEnvelope(
    key: wrongKey, bytes: envelope, write: { offset, bytes in rig.write(offset, bytes) })
  {
  case .failure(.envelope): break
  default: Issue.record("expected an envelope authentication failure")
  }
  #expect(destination.memoryNextSequence == 0)

  // A memory envelope transplanted into the state stream fails there too.
  switch destination.acceptStateEnvelope(key: key, bytes: envelope, apply: { rig.apply($0) }) {
  case .failure(.envelope): break
  default: Issue.record("expected stream-transplant rejection")
  }

  // The genuine envelope writes exactly its payload and consumes exactly its
  // bytes off a concatenated stream.
  var doubled = envelope
  doubled.append(contentsOf: envelope)
  switch destination.acceptMemoryEnvelope(
    key: key, bytes: doubled, write: { offset, bytes in rig.write(offset, bytes) })
  {
  case .success(let consumed):
    #expect(consumed == envelope.count)
  case .failure(let error):
    Issue.record("unexpected rejection: \(error)")
  }
  #expect(destination.memoryNextSequence == 1)
  #expect(rig.memory[..<4096].allSatisfy { $0 == 1 })

  // State envelopes round-trip through the same authenticated intake.
  let stateFrame = MigrationStateFrame(
    epoch: 11, sequence: 0, content: .cpu(index: 0, payload: [0xaa]))
  let stateEnvelope = try #require(
    sealAuthenticatedMigrationStateFrame(key: key, frame: stateFrame))
  switch destination.acceptStateEnvelope(key: key, bytes: stateEnvelope, apply: { rig.apply($0) }) {
  case .success(let consumed):
    #expect(consumed == stateEnvelope.count)
  case .failure(let error):
    Issue.record("unexpected rejection: \(error)")
  }
  #expect(rig.appliedState.count == 1)
  #expect(destination.stateNextSequence == 1)
}
