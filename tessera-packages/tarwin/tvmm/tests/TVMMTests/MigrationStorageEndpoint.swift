import Testing

@testable import TVMM

private final class StorageEndpointBacking {
  let object: MigrationStorageObject
  var source: [UInt8]
  var destination: [UInt8]
  var writes: [(offset: UInt64, count: Int)] = []

  init(object: MigrationStorageObject) {
    self.object = object
    source = (0..<Int(object.byteCount)).map { UInt8(truncatingIfNeeded: $0 * 17 + 5) }
    destination = [UInt8](repeating: 0, count: Int(object.byteCount))
  }

  func extents(_ object: MigrationStorageObject) -> [MigrationStorageExtent]? {
    guard object == self.object else { return nil }
    return [MigrationStorageExtent(offset: 0, length: object.byteCount)!]
  }

  func read(_ object: MigrationStorageObject, _ offset: UInt64, _ count: Int) -> [UInt8]? {
    guard object == self.object, offset <= UInt64(source.count),
      count <= source.count - Int(offset)
    else { return nil }
    return Array(source[Int(offset)..<(Int(offset) + count)])
  }

  func write(_ object: MigrationStorageObject, _ offset: UInt64, _ bytes: [UInt8]) -> Bool {
    guard object == self.object, offset <= UInt64(destination.count),
      bytes.count <= destination.count - Int(offset)
    else { return false }
    destination.replaceSubrange(Int(offset)..<(Int(offset) + bytes.count), with: bytes)
    writes.append((offset, bytes.count))
    return true
  }
}

private func storageEndpointFixture(epoch: UInt64 = 131) throws -> (
  source: MigrationConfidentialSourceEndpoint,
  destination: MigrationConfidentialDestinationEndpoint,
  object: MigrationStorageObject,
  backing: StorageEndpointBacking
) {
  let object = try #require(MigrationStorageObject(kind: .disk, index: 0, byteCount: 384))
  let plan = try #require(MigrationStoragePlan(objects: [object]))
  let keys = try confidentialEndpointKeys(epoch: epoch)
  let sourceTransfer = try #require(
    MigrationSourceTransfer(
      epoch: epoch, memoryBytes: 4 * 4096, pageShift: 12, cpuCount: 2, requiredDevices: 0b10))
  let destinationTransfer = try #require(
    MigrationDestinationTransfer(
      epoch: epoch, memoryBytes: 4 * 4096, pageShift: 12, cpuCount: 2, requiredDevices: 0b10,
      storagePlan: plan))
  let source = try #require(
    MigrationConfidentialSourceEndpoint(
      transfer: sourceTransfer, keys: keys, storagePlan: plan))
  let destination = try #require(
    MigrationConfidentialDestinationEndpoint(transfer: destinationTransfer, keys: keys))
  return (source, destination, object, StorageEndpointBacking(object: object))
}

private func emitMachineState(
  _ rig: ConfidentialEndpointRig, source: inout MigrationConfidentialSourceEndpoint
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

private func feedStorageDestination(
  _ bytes: [UInt8], chunk: Int,
  destination: inout MigrationConfidentialDestinationEndpoint,
  rig: ConfidentialEndpointRig,
  backing: StorageEndpointBacking
) -> Bool {
  var first = 0
  while first < bytes.count {
    let end = min(bytes.count, first + chunk)
    switch destination.acceptSourceBytes(
      Array(bytes[first..<end]),
      write: { rig.writeMemory($0, $1) },
      apply: { rig.applyState($0) },
      writeStorage: { backing.write($0, $1, $2) })
    {
    case .failure: return false
    case .success: break
    }
    first = end
  }
  return true
}

@Test func storagePositionsUseTheExtendedControlSpellingAndKeepTheOriginalOne() throws {
  let storagePosition = MigrationStoragePosition(
    sequence: 19, objectOrdinal: 1, objectOffset: 4096, streamFinished: false)
  var control = MigrationDestinationControl(epoch: 9)
  let extendedPositions = control.makePositions(
    memoryNextSequence: 8, stateNextSequence: 4, stateObjectCount: 3,
    storagePosition: storagePosition)
  let extended = try #require(extendedPositions)
  let extendedWire = try #require(encodeMigrationControlRecord(extended))
  #expect(extendedWire.count == MigrationControlLimit.headerBytes + 64)
  #expect(try decodeMigrationControlRecord(extendedWire).get().record == extended)
  #expect(extended.storagePosition == storagePosition)

  let originalPositions = control.makePositions(
    memoryNextSequence: 8, stateNextSequence: 4, stateObjectCount: 3)
  let original = try #require(originalPositions)
  let originalWire = try #require(encodeMigrationControlRecord(original))
  #expect(originalWire.count == MigrationControlLimit.headerBytes + 32)
  #expect(try decodeMigrationControlRecord(originalWire).get().record == original)
  #expect(original.storagePosition == nil)

  var ambiguous = extendedWire
  ambiguous[24] = 40
  if case .failure(.malformed) = decodeMigrationControlRecord(ambiguous) {} else {
    Issue.record("a payload length between the canonical positions spellings decoded")
  }
  ambiguous = extendedWire
  ambiguous[84] = 4
  if case .failure(.malformed) = decodeMigrationControlRecord(ambiguous) {} else {
    Issue.record("undefined storage-position flags decoded")
  }
}

@Test func confidentialEndpointsRequireStorageCompletionBeforePrepared() throws {
  var (source, destination, _, backing) = try storageEndpointFixture()
  let rig = ConfidentialEndpointRig()
  let machineState = try #require(emitMachineState(rig, source: &source))
  #expect(feedStorageDestination(
    machineState, chunk: 17, destination: &destination, rig: rig, backing: backing))
  #expect(rig.destination == rig.source)
  #expect(rig.appliedState.last == .finish)
  #expect(destination.endpoint.session.transfer.phase == .receiving)

  var storageStream: [UInt8] = []
  let storageEmitted = source.emitStorage(
    extents: { backing.extents($0) },
    read: { object, offset, count in backing.read(object, offset, count) }
  ) { _, bytes in
    storageStream.append(contentsOf: bytes)
    return true
  }
  #expect(storageEmitted)
  #expect(feedStorageDestination(
    storageStream, chunk: 13, destination: &destination, rig: rig, backing: backing))
  #expect(backing.destination == backing.source)
  #expect(destination.endpoint.session.transfer.phase == .prepared)

  let madePositions = destination.makePositions()
  let positions = try #require(madePositions)
  #expect(positions.record.storagePosition?.streamFinished == true)
  #expect(positions.record.storageFlags == 3)
  #expect(confidentialSuccess(feedConfidentialSource(
    positions.ciphertext, chunk: 7, source: &source)))
  #expect(source.endpoint.storage?.finished == true)
}

@Test func storagePositionsRewindUncertainEmissionToTheAcceptedFrontier() throws {
  var (source, destination, object, backing) = try storageEndpointFixture(epoch: 137)
  let rig = ConfidentialEndpointRig()
  let machineState = try #require(emitMachineState(rig, source: &source))
  #expect(feedStorageDestination(
    machineState, chunk: 29, destination: &destination, rig: rig, backing: backing))

  var frames: [[UInt8]] = []
  let interrupted = source.emitStorage(
    extents: { backing.extents($0) },
    read: { object, offset, count in backing.read(object, offset, count) }
  ) { _, bytes in
    guard frames.count < 2 else { return false }
    frames.append(bytes)
    return true
  }
  #expect(!interrupted)
  #expect(frames.count == 2)
  #expect(source.endpoint.storage?.position.sequence == 2)

  #expect(feedStorageDestination(
    frames[0], chunk: 11, destination: &destination, rig: rig, backing: backing))

  // A positions record on the still ordered connection may have been made
  // before the second frame arrives. It is control evidence only there: it
  // must not rewind the storage source to sequence one and thereby duplicate
  // sequence one on that same connection.
  let sameConnectionPositionsResult = destination.makePositions()
  let sameConnectionPositions = try #require(sameConnectionPositionsResult)
  #expect(sameConnectionPositions.record.storageNextSequence == 1)
  #expect(confidentialSuccess(feedConfidentialSource(
    sameConnectionPositions.ciphertext, chunk: 5, source: &source)))
  #expect(source.endpoint.storage?.position.sequence == 2)

  // The uncertain second frame consumed a confidential sequence on the old
  // connection. Exactly as in production retransmission, the resume uses a
  // replacement connection with fresh directional keys; its connect positions
  // are then the first evidence allowed to rewind the storage frontier.
  let reconnectKeys = try confidentialEndpointKeys(epoch: 137)
  source = try #require(source.replacementConnection(transport: reconnectKeys.transport))
  destination = try #require(destination.replacementConnection(transport: reconnectKeys.transport))
  let madePositions = destination.makePositions()
  let positions = try #require(madePositions)
  #expect(positions.record.storageNextSequence == 1)
  #expect(positions.record.storageObjectOffset == object.byteCount)
  #expect(confidentialSuccess(feedConfidentialSource(
    positions.ciphertext, chunk: 5, source: &source)))
  #expect(source.endpoint.storage?.position.sequence == 1)
  #expect(source.endpoint.storage?.position.objectOffset == object.byteCount)

  var resumedStream: [UInt8] = []
  let completed = source.emitStorage(
    extents: { backing.extents($0) },
    read: { object, offset, count in backing.read(object, offset, count) }
  ) { _, bytes in
    resumedStream.append(contentsOf: bytes)
    return true
  }
  #expect(completed)
  #expect(feedStorageDestination(
    resumedStream, chunk: 19, destination: &destination, rig: rig, backing: backing))
  #expect(backing.destination == backing.source)
  #expect(destination.endpoint.session.transfer.phase == .prepared)
  #expect(backing.writes.count == 1)
}

@Test func storageEmissionScalesAcrossManyWholeObjectsWithoutExtraDataFrames() throws {
  let objectCount = 8
  let objects = try (0..<objectCount).map {
    try #require(MigrationStorageObject(kind: .disk, index: UInt32($0), byteCount: 1_048_576))
  }
  let plan = try #require(MigrationStoragePlan(objects: objects))
  var source = try #require(MigrationStorageSource(epoch: 151, plan: plan))
  var receiver = try #require(MigrationStorageReceiver(epoch: 151, plan: plan))
  var writeCount = 0
  var bytesWritten = 0
  let extent = try #require(MigrationStorageExtent(offset: 0, length: 1_048_576))
  let completed = source.emit(
    extents: { object in objects.contains(object) ? [extent] : nil },
    read: { object, offset, count in
      guard object.byteCount == 1_048_576, offset == 0, count == 1_048_576 else { return nil }
      return [UInt8](repeating: UInt8(object.index + 1), count: count)
    }
  ) { frame, _ in
    receiver.accept(
      frame,
      write: { object, offset, bytes in
        guard object.byteCount == 1_048_576, offset == 0, bytes.count == 1_048_576
        else { return false }
        writeCount += 1
        bytesWritten += bytes.count
        return true
      })
  }
  #expect(completed)
  #expect(source.finished && receiver.finished)
  #expect(writeCount == objectCount)
  #expect(bytesWritten == objectCount * 1_048_576)
}
