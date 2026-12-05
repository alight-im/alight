import Testing

@testable import TVMM

private final class EndpointRig {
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

private func endpointKey() -> MigrationAuthenticationKey {
  MigrationAuthenticationKey((0..<32).map { UInt8($0) })!
}

private func makeEndpoints(
  key: MigrationAuthenticationKey, epoch: UInt64 = 17
) throws -> (source: MigrationSourceEndpoint, destination: MigrationDestinationEndpoint) {
  let sourceTransfer = try #require(
    MigrationSourceTransfer(
      epoch: epoch, memoryBytes: 4 * 4096, pageShift: 12, cpuCount: 2, requiredDevices: 0b10))
  let destinationTransfer = try #require(
    MigrationDestinationTransfer(
      epoch: epoch, memoryBytes: 4 * 4096, pageShift: 12, cpuCount: 2, requiredDevices: 0b10))
  return try (
    MigrationSourceEndpoint(
      session: #require(MigrationSourceSession(transfer: sourceTransfer)), key: key),
    MigrationDestinationEndpoint(
      session: #require(MigrationDestinationSession(transfer: destinationTransfer)), key: key)
  )
}

private func successful(_ result: Result<Int, MigrationEndpointError>) -> Bool {
  if case .success = result { return true }
  return false
}

private func cleanEnd(_ result: Result<Void, MigrationEndpointError>) -> Bool {
  if case .success = result { return true }
  return false
}

private func feedDestination(
  _ bytes: [UInt8], chunk: Int, destination: inout MigrationDestinationEndpoint, rig: EndpointRig
) -> Result<Int, MigrationEndpointError> {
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

private func feedSource(
  _ bytes: [UInt8], chunk: Int, source: inout MigrationSourceEndpoint
) -> Result<Int, MigrationEndpointError> {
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

/// Emit the source data plane into one byte stream. The frames remain
/// independently authenticated even though this stream interleaves memory and
/// stopped-state envelopes.
private func emitDataPlane(
  rig: EndpointRig, source: inout MigrationSourceEndpoint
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

@Test func endpointsCarryACompleteMigrationAcrossChunkedByteStreams() throws {
  let key = endpointKey()
  let rig = EndpointRig()
  var (source, destination) = try makeEndpoints(key: key)

  // Memory and stopped-state envelopes survive arbitrary transport chunks
  // and interleaving on one source→destination stream.
  let data = try #require(emitDataPlane(rig: rig, source: &source))
  #expect(successful(feedDestination(data, chunk: 7, destination: &destination, rig: rig)))
  #expect(rig.destination == rig.source)
  #expect(rig.appliedState.count == 4)
  #expect(rig.appliedState.last == .finish)
  #expect(destination.session.transfer.phase == .prepared)
  let destinationEnd = destination.finishInput()
  #expect(cleanEnd(destinationEnd))

  // Positions and prepared travel back as authenticated control envelopes,
  // split at boundaries that do not respect either TVMA or TVMC records.
  var reverse: [UInt8] = []
  let positionsValue = destination.makePositions()
  let positions = try #require(positionsValue)
  reverse.append(contentsOf: positions.bytes)
  let preparedValue = destination.makePrepared()
  let prepared = try #require(preparedValue)
  reverse.append(contentsOf: prepared.bytes)
  #expect(successful(feedSource(reverse, chunk: 5, source: &source)))
  #expect(source.session.transfer.checkpoint.phase == .prepared)
  #expect(source.session.control.preparedReceived)

  // Commit is a control envelope on the same kind of authenticated stream as
  // the data plane. Its acceptance moves the destination installation.
  let unfencedCommit = source.commit(sourceFenced: false, decisionDurable: true)
  #expect(unfencedCommit == nil)
  let commitValue = source.commit(sourceFenced: true, decisionDurable: true)
  let commit = try #require(commitValue)
  #expect(successful(feedDestination(commit.bytes, chunk: 3, destination: &destination, rig: rig)))
  #expect(destination.session.transfer.phase == .committed)
  #expect(destination.session.control.phase == .committed)

  // The acknowledgement completes retirement evidence. Every input stream
  // ends with no partial envelope silently discarded.
  let acknowledgementValue = destination.makeCommitAcknowledged(decisionDurable: true)
  let acknowledgement = try #require(acknowledgementValue)
  #expect(successful(feedSource(acknowledgement.bytes, chunk: 2, source: &source)))
  let sourceEnd = source.finishInput()
  #expect(cleanEnd(sourceEnd))
  let retired = source.retire()
  #expect(retired)
  #expect(source.session.transfer.checkpoint.phase == .retired)
}

@Test func endpointReconnectionDropsOnlyIncompleteTransportBytes() throws {
  let key = endpointKey()
  let rig = EndpointRig()
  var (source, destination) = try makeEndpoints(key: key)
  let data = try #require(emitDataPlane(rig: rig, source: &source))
  #expect(successful(feedDestination(data, chunk: 11, destination: &destination, rig: rig)))

  // The destination prepared the machine and the source committed it, but
  // the connection failed with only a fragment of the commit delivered. The
  // fragment is not migration evidence and cannot complete as a later frame.
  let positionsValue = destination.makePositions()
  let positions = try #require(positionsValue)
  #expect(successful(feedSource(positions.bytes, chunk: 4, source: &source)))
  let preparedValue = destination.makePrepared()
  let prepared = try #require(preparedValue)
  #expect(successful(feedSource(prepared.bytes, chunk: 4, source: &source)))
  let commitValue = source.commit(sourceFenced: true, decisionDurable: true)
  let commit = try #require(commitValue)
  let fragment = Array(commit.bytes.prefix(13))
  let fragmented = feedDestination(fragment, chunk: 13, destination: &destination, rig: rig)
  #expect(successful(fragmented))
  #expect(destination.bufferedInputBytes == fragment.count)
  #expect(destination.session.transfer.phase == .prepared)
  destination.reconnectInput()
  #expect(destination.bufferedInputBytes == 0)

  // After reconnection the positions frontier still proves the commit never
  // arrived. The endpoint's answer is the identical authenticated record, not
  // a freshly sequenced ownership decision.
  let reconnectedPositionsValue = destination.makePositions()
  let reconnectedPositions = try #require(reconnectedPositionsValue)
  #expect(successful(feedSource(reconnectedPositions.bytes, chunk: 6, source: &source)))
  let retransmitted = try #require(source.retransmission())
  #expect(retransmitted.record == commit.record)
  #expect(retransmitted.bytes == commit.bytes)
  #expect(successful(feedDestination(
    retransmitted.bytes, chunk: 3, destination: &destination, rig: rig)))
  #expect(destination.session.transfer.phase == .committed)

  // Reverse control transport reconnects the same way: an incomplete
  // acknowledgement fragment is dropped, while the complete retransmission is
  // exact retirement evidence.
  let acknowledgementValue = destination.makeCommitAcknowledged(decisionDurable: true)
  let acknowledgement = try #require(acknowledgementValue)
  let acknowledgementFragment = Array(acknowledgement.bytes.prefix(9))
  #expect(successful(feedSource(acknowledgementFragment, chunk: 9, source: &source)))
  #expect(source.bufferedInputBytes == acknowledgementFragment.count)
  #expect(!source.session.control.commitAcknowledged)
  source.reconnectInput()
  #expect(successful(feedSource(acknowledgement.bytes, chunk: 5, source: &source)))
  #expect(source.session.control.commitAcknowledged)
  let retired = source.retire()
  #expect(retired)
}

@Test func endpointAuthenticationFailureCommitsNoMachineBytes() throws {
  let key = endpointKey()
  let rig = EndpointRig()
  var (source, destination) = try makeEndpoints(key: key)

  var stream: [UInt8] = []
  let copied = source.beginPrecopy(read: { rig.readMemory($0) }, emit: { _, bytes in
    stream.append(contentsOf: bytes)
    return true
  })
  #expect(copied)
  // Corrupt the complete envelope after authentication was produced. Framing
  // still finds the envelope boundary, but no byte of its memory frame may be
  // committed before authentication succeeds.
  stream[MigrationAuthentication.headerBytes] ^= 1
  let result = feedDestination(stream, chunk: stream.count, destination: &destination, rig: rig)
  if case .failure(.dataTransport(.envelope(.authenticationFailed))) = result {
    // Expected.
  } else {
    Issue.record("expected an authenticated memory envelope to fail authentication")
  }
  #expect(rig.destination.allSatisfy { $0 == 0 })
  #expect(destination.session.transfer.memoryNextSequence == 0)
  #expect(destination.session.transfer.phase == .receiving)
}

@Test func endpointCancellationIsTerminalBeforeAnotherEnvelopeIsEmitted() throws {
  let key = endpointKey()
  let rig = EndpointRig()
  var (source, _) = try makeEndpoints(key: key)
  var cancel = true
  var emitted = 0

  // Cancellation is terminal rather than a pause: even after the request is
  // cleared, this transfer emits no further migration frame. The machine's
  // ownership is unchanged until the caller explicitly aborts the transfer.
  let completed = source.beginPrecopy(
    read: { rig.readMemory($0) },
    cancellation: { cancel }
  ) { _, _ in
    emitted += 1
    return true
  }
  #expect(!completed)
  #expect(emitted == 0)
  #expect(source.session.transfer.cancelled)
  cancel = false
  let restarted = source.beginPrecopy(read: { rig.readMemory($0) }, emit: { _, _ in true })
  #expect(!restarted)
  #expect(emitted == 0)
}
