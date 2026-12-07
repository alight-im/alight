import Testing

@testable import TVMM

final class ConfidentialEndpointRig {
  var source = (0..<UInt64(4)).flatMap { page in
    [UInt8](repeating: UInt8(truncatingIfNeeded: page + 1), count: 4096)
  }
  var destination = [UInt8](repeating: 0, count: 4 * 4096)
  var appliedState: [MigrationStateFrameContent] = []

  func readMemory(_ page: UInt64) -> [UInt8]? {
    guard page < 4 else { return nil }
    let first = Int(page) * 4096
    return Array(source[first..<(first + 4096)])
  }

  func writeMemory(_ offset: UInt64, _ bytes: [UInt8]) -> Bool {
    guard offset <= UInt64(destination.count), bytes.count <= destination.count - Int(offset)
    else { return false }
    destination.replaceSubrange(Int(offset)..<(Int(offset) + bytes.count), with: bytes)
    return true
  }

  func applyState(_ content: MigrationStateFrameContent) -> Bool {
    appliedState.append(content)
    return true
  }
}

func confidentialEndpointBytes32(seed: UInt8) -> [UInt8] {
  (0..<32).map { seed &+ UInt8(truncatingIfNeeded: $0 * 13) }
}

func confidentialEndpointKeys(epoch: UInt64 = 117) throws -> MigrationProvisionedKeys {
  let exporter = try #require(
    MigrationChannelExporter(confidentialEndpointBytes32(seed: 4)))
  let context = try #require(
    MigrationAttemptContext(
      epoch: epoch,
      machineIdentity: confidentialEndpointBytes32(seed: 11),
      sourceHostIdentity: confidentialEndpointBytes32(seed: 31),
      destinationHostIdentity: confidentialEndpointBytes32(seed: 61),
      attemptNonce: confidentialEndpointBytes32(seed: 91)))
  return try #require(provisionMigrationKeys(exporter: exporter, context: context))
}

func makeConfidentialEndpoints(
  keys: MigrationProvisionedKeys, epoch: UInt64 = 117, memoryBytes: UInt64 = 4 * 4096
) throws -> (
  source: MigrationConfidentialSourceEndpoint,
  destination: MigrationConfidentialDestinationEndpoint
) {
  let sourceTransfer = try #require(
    MigrationSourceTransfer(
      epoch: epoch, memoryBytes: memoryBytes, pageShift: 12, cpuCount: 2, requiredDevices: 0b10))
  let destinationTransfer = try #require(
    MigrationDestinationTransfer(
      epoch: epoch, memoryBytes: memoryBytes, pageShift: 12, cpuCount: 2, requiredDevices: 0b10))
  return try (
    #require(MigrationConfidentialSourceEndpoint(transfer: sourceTransfer, keys: keys)),
    #require(MigrationConfidentialDestinationEndpoint(transfer: destinationTransfer, keys: keys))
  )
}

func confidentialSuccess(_ result: Result<Int, MigrationConfidentialEndpointError>) -> Bool {
  if case .success = result { return true }
  return false
}

func confidentialCleanEnd(
  _ result: Result<Void, MigrationConfidentialEndpointError>
) -> Bool {
  if case .success = result { return true }
  return false
}

func feedConfidentialDestination(
  _ bytes: [UInt8], chunk: Int,
  destination: inout MigrationConfidentialDestinationEndpoint,
  rig: ConfidentialEndpointRig
) -> Result<Int, MigrationConfidentialEndpointError> {
  var accepted = 0
  var first = 0
  while first < bytes.count {
    let end = min(bytes.count, first + chunk)
    switch destination.acceptSourceBytes(
      Array(bytes[first..<end]),
      write: { rig.writeMemory($0, $1) },
      apply: { rig.applyState($0) })
    {
    case .failure(let error): return .failure(error)
    case .success(let count): accepted += count
    }
    first = end
  }
  return .success(accepted)
}

func feedConfidentialSource(
  _ bytes: [UInt8], chunk: Int,
  source: inout MigrationConfidentialSourceEndpoint
) -> Result<Int, MigrationConfidentialEndpointError> {
  var accepted = 0
  var first = 0
  while first < bytes.count {
    let end = min(bytes.count, first + chunk)
    switch source.acceptDestinationBytes(Array(bytes[first..<end])) {
    case .failure(let error): return .failure(error)
    case .success(let count): accepted += count
    }
    first = end
  }
  return .success(accepted)
}

func emitConfidentialDataPlane(
  rig: ConfidentialEndpointRig, source: inout MigrationConfidentialSourceEndpoint
) -> [UInt8]? {
  var stream: [UInt8] = []
  let emitMemory = { (_: MigrationFrame, bytes: [UInt8]) in
    stream.append(contentsOf: bytes)
    return true
  }
  let emitState = { (_: MigrationStateFrame, bytes: [UInt8]) in
    stream.append(contentsOf: bytes)
    return true
  }
  guard source.beginPrecopy(read: { rig.readMemory($0) }, emit: emitMemory),
    source.stopAndCapture(
      cpusExited: true, dmaDrained: true, inputsFrozen: true,
      dirtyWords: [0], irqTimerSaved: true, destinationMemoryDurable: true,
      readMemory: { rig.readMemory($0) },
      cpuState: { index in [0xc0, UInt8(index)] },
      deviceState: { index in [0xd0, UInt8(index)] },
      emitMemory: emitMemory, emitState: emitState)
  else { return nil }
  return stream
}

@Test func confidentialEndpointsCarryACompleteMigrationAcrossOneEncryptedStream() throws {
  let keys = try confidentialEndpointKeys()
  let rig = ConfidentialEndpointRig()
  var (source, destination) = try makeConfidentialEndpoints(keys: keys)

  let data = try #require(emitConfidentialDataPlane(rig: rig, source: &source))
  #expect(data.starts(with: [0x54, 0x56, 0x4d, 0x53]))
  #expect(!data.starts(with: [0x54, 0x56, 0x4d, 0x41]))
  #expect(confidentialSuccess(feedConfidentialDestination(
    data, chunk: 7, destination: &destination, rig: rig)))
  #expect(rig.destination == rig.source)
  #expect(rig.appliedState.count == 4)
  #expect(rig.appliedState.last == .finish)
  #expect(destination.endpoint.session.transfer.phase == .prepared)

  var reverse: [UInt8] = []
  let positionsValue = destination.makePositions()
  let positions = try #require(positionsValue)
  reverse.append(contentsOf: positions.ciphertext)
  let preparedValue = destination.makePrepared()
  let prepared = try #require(preparedValue)
  reverse.append(contentsOf: prepared.ciphertext)
  #expect(confidentialSuccess(feedConfidentialSource(reverse, chunk: 5, source: &source)))
  #expect(source.endpoint.session.transfer.checkpoint.phase == .prepared)
  #expect(source.endpoint.session.control.preparedReceived)

  let unfencedCommit = source.commit(sourceFenced: false, decisionDurable: true)
  #expect(unfencedCommit == nil)
  let commitValue = source.commit(sourceFenced: true, decisionDurable: true)
  let commit = try #require(commitValue)
  #expect(commit.plaintext != commit.ciphertext)
  #expect(confidentialSuccess(feedConfidentialDestination(
    commit.ciphertext, chunk: 3, destination: &destination, rig: rig)))
  #expect(destination.endpoint.session.transfer.phase == .committed)

  let acknowledgementValue = destination.makeCommitAcknowledged(decisionDurable: true)
  let acknowledgement = try #require(acknowledgementValue)
  #expect(confidentialSuccess(feedConfidentialSource(
    acknowledgement.ciphertext, chunk: 2, source: &source)))
  let retired = source.retire()
  #expect(retired)
  #expect(source.endpoint.session.transfer.checkpoint.phase == .retired)
  let destinationEnd = destination.finishInput()
  #expect(confidentialCleanEnd(destinationEnd))
  let sourceEnd = source.finishInput()
  #expect(confidentialCleanEnd(sourceEnd))
}

@Test func confidentialEndpointTamperingReleasesNoPlaintextToMigrationState() throws {
  let keys = try confidentialEndpointKeys()
  let rig = ConfidentialEndpointRig()
  var (source, destination) = try makeConfidentialEndpoints(keys: keys)
  var stream: [UInt8] = []
  let copied = source.beginPrecopy(read: { rig.readMemory($0) }, emit: { _, bytes in
    stream.append(contentsOf: bytes)
    return true
  })
  #expect(copied)

  stream[MigrationConfidentialTransportLimit.headerBytes + 9] ^= 1
  let result = feedConfidentialDestination(
    stream, chunk: stream.count, destination: &destination, rig: rig)
  if case .failure(.transport(.authenticationFailed)) = result {
    // Expected.
  } else {
    Issue.record("tampered confidential input did not fail before migration interpretation")
  }
  #expect(rig.destination.allSatisfy { $0 == 0 })
  #expect(rig.appliedState.isEmpty)
  #expect(destination.endpoint.session.transfer.memoryNextSequence == 0)
  #expect(destination.inputIsFailed)
}

@Test func replacementConfidentialConnectionRetransmitsOnlyTheUncertainCommit() throws {
  let keys = try confidentialEndpointKeys()
  let rig = ConfidentialEndpointRig()
  var (source, destination) = try makeConfidentialEndpoints(keys: keys)
  let data = try #require(emitConfidentialDataPlane(rig: rig, source: &source))
  #expect(confidentialSuccess(feedConfidentialDestination(
    data, chunk: 13, destination: &destination, rig: rig)))

  var reverse: [UInt8] = []
  let initialPositionsValue = destination.makePositions()
  let initialPositions = try #require(initialPositionsValue)
  reverse.append(contentsOf: initialPositions.ciphertext)
  let initialPreparedValue = destination.makePrepared()
  let initialPrepared = try #require(initialPreparedValue)
  reverse.append(contentsOf: initialPrepared.ciphertext)
  #expect(confidentialSuccess(feedConfidentialSource(reverse, chunk: 6, source: &source)))
  let commitValue = source.commit(sourceFenced: true, decisionDurable: true)
  let commit = try #require(commitValue)

  let fragment = Array(commit.ciphertext.prefix(11))
  #expect(confidentialSuccess(feedConfidentialDestination(
    fragment, chunk: fragment.count, destination: &destination, rig: rig)))
  #expect(destination.endpoint.session.transfer.phase == .prepared)
  #expect(destination.bufferedInputBytes == fragment.count)

  var nextSource = try #require(source.replacementConnection(transport: keys.transport))
  var nextDestination = try #require(destination.replacementConnection(transport: keys.transport))
  #expect(nextDestination.bufferedInputBytes == 0)
  let positionsValue = nextDestination.makePositions()
  let positions = try #require(positionsValue)
  #expect(confidentialSuccess(feedConfidentialSource(
    positions.ciphertext, chunk: 4, source: &nextSource)))
  let retransmittedValue = nextSource.retransmission()
  let retransmitted = try #require(retransmittedValue)
  #expect(retransmitted.record == commit.record)
  #expect(retransmitted.plaintext == commit.plaintext)
  #expect(retransmitted.ciphertext != commit.ciphertext)
  #expect(confidentialSuccess(feedConfidentialDestination(
    retransmitted.ciphertext, chunk: 3, destination: &nextDestination, rig: rig)))
  #expect(nextDestination.endpoint.session.transfer.phase == .committed)

  let acknowledgementValue = nextDestination.makeCommitAcknowledged(decisionDurable: true)
  let acknowledgement = try #require(acknowledgementValue)
  #expect(confidentialSuccess(feedConfidentialSource(
    acknowledgement.ciphertext, chunk: 5, source: &nextSource)))
  let nextRetired = nextSource.retire()
  #expect(nextRetired)
}

@Test func confidentialEndpointCompositionRefusesMismatchedEpochsAndRoles() throws {
  let keys = try confidentialEndpointKeys()
  let otherKeys = try confidentialEndpointKeys(epoch: 118)
  let sourceTransfer = try #require(
    MigrationSourceTransfer(
      epoch: 117, memoryBytes: 4 * 4096, pageShift: 12, cpuCount: 2, requiredDevices: 0b10))
  let destinationTransfer = try #require(
    MigrationDestinationTransfer(
      epoch: 117, memoryBytes: 4 * 4096, pageShift: 12, cpuCount: 2, requiredDevices: 0b10))
  #expect(MigrationConfidentialSourceEndpoint(transfer: sourceTransfer, keys: otherKeys) == nil)
  #expect(MigrationConfidentialDestinationEndpoint(transfer: destinationTransfer, keys: otherKeys) == nil)

  let sourceSession = try #require(MigrationSourceSession(transfer: sourceTransfer))
  let destinationSession = try #require(MigrationDestinationSession(transfer: destinationTransfer))
  let sourceEndpoint = MigrationSourceEndpoint(session: sourceSession, key: keys.authentication)
  let destinationEndpoint = MigrationDestinationEndpoint(
    session: destinationSession, key: keys.authentication)
  let sourcePeer = try #require(
    MigrationConfidentialPeer(role: .source, transport: keys.transport, epoch: keys.epoch))
  let destinationPeer = try #require(
    MigrationConfidentialPeer(role: .destination, transport: keys.transport, epoch: keys.epoch))
  #expect(MigrationConfidentialSourceEndpoint(endpoint: sourceEndpoint, transport: destinationPeer) == nil)
  #expect(MigrationConfidentialDestinationEndpoint(endpoint: destinationEndpoint, transport: sourcePeer) == nil)
  #expect(MigrationConfidentialSourceEndpoint(endpoint: sourceEndpoint, transport: sourcePeer) != nil)
  #expect(
    MigrationConfidentialDestinationEndpoint(endpoint: destinationEndpoint, transport: destinationPeer)
      != nil)
}

@Test func endpointFailurePoisonsOnlyTheConnectionWhoseInputWasAmbiguous() throws {
  let keys = try confidentialEndpointKeys()
  let rig = ConfidentialEndpointRig()
  var (source, destination) = try makeConfidentialEndpoints(keys: keys)
  var rawSource = try #require(
    MigrationConfidentialPeer(role: .source, transport: keys.transport, epoch: keys.epoch))
  let badResult = rawSource.protect(Array("not a migration envelope".utf8))
  let bad = try badResult.get()

  let result = destination.acceptSourceBytes(
    bad, write: { rig.writeMemory($0, $1) }, apply: { rig.applyState($0) })
  if case .failure(.endpoint(.framing(_))) = result {
    // Expected.
  } else {
    Issue.record("authentic non-migration plaintext did not fail at the migration endpoint")
  }
  #expect(destination.inputIsFailed)
  let poisoned = destination.acceptSourceBytes(
    bad, write: { rig.writeMemory($0, $1) }, apply: { rig.applyState($0) })
  if case .failure(.inputPoisoned) = poisoned {
    // Expected.
  } else {
    Issue.record("the failed migration endpoint interpreted later input on the same connection")
  }

  var nextSource = try #require(source.replacementConnection(transport: keys.transport))
  var nextDestination = try #require(destination.replacementConnection(transport: keys.transport))
  #expect(!nextDestination.inputIsFailed)
  let data = try #require(emitConfidentialDataPlane(rig: rig, source: &nextSource))
  #expect(confidentialSuccess(feedConfidentialDestination(
    data, chunk: 19, destination: &nextDestination, rig: rig)))
  #expect(rig.destination == rig.source)
}

@Test func refusedDataEmissionConsumesNoConfidentialSequence() throws {
  let keys = try confidentialEndpointKeys()
  let rig = ConfidentialEndpointRig()
  var (source, destination) = try makeConfidentialEndpoints(keys: keys)
  var initialWire: [UInt8] = []
  let initialCopied = source.beginPrecopy(read: { rig.readMemory($0) }, emit: { _, bytes in
    initialWire.append(contentsOf: bytes)
    return true
  })
  #expect(initialCopied)
  #expect(confidentialSuccess(feedConfidentialDestination(
    initialWire, chunk: 29, destination: &destination, rig: rig)))
  #expect(rig.destination == rig.source)

  // Dirty two non-contiguous pages so the pass has two memory frames. Accept
  // the first and refuse the second before ciphertext publication. The
  // refused offer must consume neither migration nor confidential ordering
  // evidence; the retried cumulative bitmap therefore arrives without a gap.
  rig.source[0] = 0xa5
  rig.source[2 * 4096] = 0x5a
  var wire: [UInt8] = []
  var acceptedFrames = 0
  let interrupted = source.precopyPass(words: [0b101], read: { rig.readMemory($0) }) { _, bytes in
    guard acceptedFrames == 0 else { return false }
    acceptedFrames += 1
    wire.append(contentsOf: bytes)
    return true
  }
  #expect(!interrupted)
  #expect(acceptedFrames == 1)

  let resumed = source.precopyPass(words: [0b101], read: { rig.readMemory($0) }) { _, bytes in
    wire.append(contentsOf: bytes)
    return true
  }
  #expect(resumed)
  #expect(confidentialSuccess(feedConfidentialDestination(
    wire, chunk: 31, destination: &destination, rig: rig)))
  #expect(rig.destination == rig.source)
}

private func exactBoundaryMemoryEnvelope(keys: MigrationProvisionedKeys) throws -> [UInt8] {
  let run = try #require(MigrationMemoryRun(firstPage: 0, pageCount: 1))
  let frame = MigrationFrame(
    epoch: keys.epoch, sequence: 0, pageShift: 12,
    content: .memory(run, [UInt8](repeating: 0x6d, count: 4096)))
  return try #require(sealAuthenticatedMigrationMemoryFrame(key: keys.authentication, frame: frame))
}

@Test func concatenatedMigrationEnvelopesAreNotOneConfidentialRecord() throws {
  let keys = try confidentialEndpointKeys()
  let rig = ConfidentialEndpointRig()
  var (_, destination) = try makeConfidentialEndpoints(keys: keys)
  var rawSource = try #require(
    MigrationConfidentialPeer(role: .source, transport: keys.transport, epoch: keys.epoch))
  let envelope = try exactBoundaryMemoryEnvelope(keys: keys)
  let protected = try rawSource.protect(envelope + envelope).get()
  let result = destination.acceptSourceBytes(
    protected, write: { rig.writeMemory($0, $1) }, apply: { rig.applyState($0) })
  if case .failure(.endpoint(.framing(_))) = result {
    // Expected: one confidential record must be exactly one migration envelope.
  } else {
    Issue.record("two migration envelopes in one confidential record were interpreted")
  }
  #expect(destination.endpoint.session.transfer.memoryNextSequence == 0)
  #expect(rig.destination == [UInt8](repeating: 0, count: rig.destination.count))
}

@Test func splitMigrationEnvelopeIsNotReassembledAcrossConfidentialRecords() throws {
  let keys = try confidentialEndpointKeys()
  let rig = ConfidentialEndpointRig()
  var (_, destination) = try makeConfidentialEndpoints(keys: keys)
  var rawSource = try #require(
    MigrationConfidentialPeer(role: .source, transport: keys.transport, epoch: keys.epoch))
  let envelope = try exactBoundaryMemoryEnvelope(keys: keys)
  let firstHalf = Array(envelope.dropLast())
  let protected = try rawSource.protect(firstHalf).get()
  let result = destination.acceptSourceBytes(
    protected, write: { rig.writeMemory($0, $1) }, apply: { rig.applyState($0) })
  if case .failure(.endpoint(.framing(_))) = result {
    // Expected: TVMS record boundaries are migration envelope boundaries.
  } else {
    Issue.record("a migration envelope fragment was buffered for a later confidential record")
  }
  #expect(destination.inputIsFailed)
  #expect(destination.endpoint.session.transfer.memoryNextSequence == 0)
  #expect(rig.destination == [UInt8](repeating: 0, count: rig.destination.count))
}
