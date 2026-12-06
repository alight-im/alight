import Testing

@testable import TVMM

private final class MigrationAccessMachine {
  let pageBytes = 4096
  var sourceMemory: [UInt8]
  var destinationMemory: [UInt8]
  var sourceCpus: [Int: [UInt8]]
  var sourceDevices: [Int: [UInt8]]
  var installedCpus: [Int: [UInt8]] = [:]
  var installedDevices: [Int: [UInt8]] = [:]

  init(pages: Int, cpuCount: Int, devices: [Int]) {
    sourceMemory = (0..<pages).flatMap { page in
      [UInt8](repeating: UInt8(truncatingIfNeeded: page + 17), count: 4096)
    }
    destinationMemory = [UInt8](repeating: 0, count: pages * 4096)
    sourceCpus = Dictionary(
      uniqueKeysWithValues: (0..<cpuCount).map { ($0, [0xc0, UInt8($0), 1, 2]) })
    sourceDevices = Dictionary(
      uniqueKeysWithValues: devices.map { ($0, [0xd0, UInt8($0), 3, 4]) })
  }

  func readMemory(_ firstPage: UInt64, _ pageCount: Int) -> [UInt8]? {
    guard firstPage <= UInt64(Int.max), pageCount > 0 else { return nil }
    let first = Int(firstPage) * pageBytes
    let count = pageCount * pageBytes
    guard first <= sourceMemory.count, count <= sourceMemory.count - first else { return nil }
    return Array(sourceMemory[first..<(first + count)])
  }

  func writeMemory(_ firstPage: UInt64, _ bytes: [UInt8]) -> Bool {
    guard firstPage <= UInt64(Int.max), !bytes.isEmpty else { return false }
    let first = Int(firstPage) * pageBytes
    guard first <= destinationMemory.count, bytes.count <= destinationMemory.count - first
    else { return false }
    destinationMemory.replaceSubrange(first..<(first + bytes.count), with: bytes)
    return true
  }

  var snapshotSource: TvmmSnapshotSource {
    TvmmSnapshotSource(
      readMemory: { [self] first, count in readMemory(first, count) },
      cpuState: { [self] index in sourceCpus[index] },
      deviceState: { [self] index in sourceDevices[index] })
  }

  var snapshotTarget: TvmmSnapshotTarget {
    TvmmSnapshotTarget(
      writeMemory: { [self] first, bytes in writeMemory(first, bytes) },
      applyCpu: { [self] index, state in
        installedCpus[index] = state
        return true
      },
      applyDevice: { [self] index, state in
        installedDevices[index] = state
        return true
      })
  }
}

private func accessShape(
  memoryBytes: UInt64 = 4 * 4096,
  cpuCount: Int = 2,
  requiredDevices: UInt64 = 0b1010,
  disks: UInt64 = 0,
  cpuFeatures: UInt64 = 0x31
) -> TvmmSnapshotShape? {
  TvmmSnapshotShape(
    memoryBytes: memoryBytes,
    pageShift: 12,
    cpuCount: cpuCount,
    requiredDevices: requiredDevices,
    disks: disks,
    cpuFeatures: cpuFeatures)
}

private func accessPlan(shape: TvmmSnapshotShape) -> MigrationMachinePlan? {
  MigrationMachinePlan(
    architecture: .x64,
    memoryBytes: shape.memoryBytes,
    pageShift: shape.pageShift,
    sockets: 1,
    coresPerSocket: shape.cpuCount,
    threadsPerCore: 1,
    presentCpus: shape.cpuCount,
    featureMask: shape.cpuFeatures,
    requiredDevices: shape.requiredDevices,
    configuration: [4, 8, 15, 16, 23, 42])
}

private func endpointAccepted(
  _ result: Result<Int, MigrationConfidentialEndpointError>
) -> Int {
  if case .success(let count) = result { return count }
  return -1
}

@Test func migrationSnapshotAccessAdaptsExactMemoryAndStoppedState() throws {
  let shape = try #require(accessShape())
  let machine = MigrationAccessMachine(pages: 4, cpuCount: 2, devices: [1, 3])
  let source = try #require(
    MigrationSnapshotSourceAccess(shape: shape, source: machine.snapshotSource))
  let target = try #require(
    MigrationSnapshotTargetAccess(shape: shape, target: machine.snapshotTarget))

  let page = try #require(source.readMemory(2))
  #expect(page == Array(machine.sourceMemory[8192..<12288]))
  #expect(source.readMemory(4) == nil)
  #expect(source.cpuState(1) == machine.sourceCpus[1])
  #expect(source.cpuState(2) == nil)
  #expect(source.deviceState(3) == machine.sourceDevices[3])
  #expect(source.deviceState(2) == nil)

  #expect(!target.writeMemory(1, [UInt8](repeating: 1, count: 4096)))
  #expect(!target.writeMemory(0, [1, 2, 3]))
  #expect(!target.writeMemory(shape.memoryBytes, [UInt8](repeating: 1, count: 4096)))
  #expect(target.writeMemory(4096, page))
  #expect(machine.destinationMemory[4096..<8192].elementsEqual(page))

  #expect(target.applyState(.cpu(index: 1, payload: [9, 8])))
  #expect(machine.installedCpus[1] == [9, 8])
  #expect(!target.applyState(.cpu(index: 2, payload: [1])))
  #expect(target.applyState(.device(index: 3, payload: [7, 6])))
  #expect(machine.installedDevices[3] == [7, 6])
  #expect(!target.applyState(.device(index: 2, payload: [1])))
  #expect(target.applyState(.finish))
}

@Test func migrationSnapshotAccessRefusesStorageOutsideTheMigrationStreams() throws {
  let machine = MigrationAccessMachine(pages: 4, cpuCount: 2, devices: [1, 3])
  let withDisk = try #require(accessShape(disks: 1))
  #expect(MigrationSnapshotSourceAccess(shape: withDisk, source: machine.snapshotSource) == nil)
  #expect(MigrationSnapshotTargetAccess(shape: withDisk, target: machine.snapshotTarget) == nil)

  let pmemBit = UInt64(1) << UInt64(VirtioPmem.fixedPCISlot)
  let withPmem = try #require(accessShape(requiredDevices: pmemBit))
  #expect(MigrationSnapshotSourceAccess(shape: withPmem, source: machine.snapshotSource) == nil)
  #expect(MigrationSnapshotTargetAccess(shape: withPmem, target: machine.snapshotTarget) == nil)
}

@Test func migrationSnapshotAccessRequiresTheAdmittedMachineShape() throws {
  let shape = try #require(accessShape())
  let plan = try #require(accessPlan(shape: shape))
  let machine = MigrationAccessMachine(pages: 4, cpuCount: 2, devices: [1, 3])

  #expect(
    migrationSnapshotSourceAccess(
      plan: plan, shape: shape, source: machine.snapshotSource) != nil)
  #expect(
    migrationSnapshotTargetAccess(
      plan: plan, shape: shape, target: machine.snapshotTarget) != nil)

  let wrongFeatures = try #require(accessShape(cpuFeatures: 0x30))
  #expect(
    migrationSnapshotSourceAccess(
      plan: plan, shape: wrongFeatures, source: machine.snapshotSource) == nil)
  let wrongDevices = try #require(accessShape(requiredDevices: 0b1000))
  #expect(
    migrationSnapshotTargetAccess(
      plan: plan, shape: wrongDevices, target: machine.snapshotTarget) == nil)
}

@Test func migrationMachineAccessCarriesOneMachineEndToEndConfidentially() throws {
  let shape = try #require(accessShape())
  let plan = try #require(accessPlan(shape: shape))
  let offer = try #require(MigrationMachineOffer(epoch: 44, plan: plan))
  let machine = MigrationAccessMachine(pages: 4, cpuCount: 2, devices: [1, 3])
  let sourceAccess = try #require(
    migrationSnapshotSourceAccess(plan: plan, shape: shape, source: machine.snapshotSource))
  let targetAccess = try #require(
    migrationSnapshotTargetAccess(plan: plan, shape: shape, target: machine.snapshotTarget))

  // Admission is the first host-control-plane exchange: the destination
  // proves architecture and feature compatibility before attempt keys exist.
  let answered = try answerMigrationMachineOfferBytes(
    offer.canonicalBytes(), hostArchitecture: .x64, hostCommonFeatures: 0xff,
    machineComposerAdmits: { candidate in candidate == plan }
  ).get()
  #expect(answered.answer.decision == .accepted)
  var sourceAdmission = MigrationSourceAdmission(offer: offer)
  let admissionOutcome = try sourceAdmission.acceptAnswerBytes(answered.answer.canonicalBytes()).get()
  #expect(admissionOutcome == .admitted)

  let context = try #require(
    offer.attemptContext(
      sourceHostIdentity: [UInt8](repeating: 1, count: 32),
      destinationHostIdentity: [UInt8](repeating: 2, count: 32),
      attemptNonce: [UInt8](repeating: 3, count: 32)))
  let exporter = try #require(MigrationChannelExporter([UInt8](repeating: 7, count: 32)))
  let keys = try #require(provisionMigrationKeys(exporter: exporter, context: context))
  let sourceTransfer = try #require(sourceAccess.makeTransfer(epoch: offer.epoch))
  let destinationTransfer = try #require(targetAccess.makeTransfer(epoch: offer.epoch))
  var source = try #require(
    MigrationConfidentialSourceEndpoint(transfer: sourceTransfer, keys: keys))
  var destination = try #require(
    MigrationConfidentialDestinationEndpoint(transfer: destinationTransfer, keys: keys))

  // The complete data plane travels as one ciphertext byte stream. Arbitrary
  // chunking exercises both confidential reassembly and migration envelope
  // reassembly without making transport order a second ownership plane.
  var ciphertext: [UInt8] = []
  let precopied = source.beginPrecopy(read: { sourceAccess.readMemory($0) }) { _, bytes in
    ciphertext.append(contentsOf: bytes)
    return true
  }
  #expect(precopied)
  let captured = source.stopAndCapture(
    cpusExited: true, dmaDrained: true, inputsFrozen: true,
    dirtyWords: [0], irqTimerSaved: true, destinationMemoryDurable: true,
    readMemory: { sourceAccess.readMemory($0) },
    cpuState: { sourceAccess.cpuState($0) },
    deviceState: { sourceAccess.deviceState($0) },
    emitMemory: { _, bytes in
      ciphertext.append(contentsOf: bytes)
      return true
    },
    emitState: { _, bytes in
      ciphertext.append(contentsOf: bytes)
      return true
    })
  #expect(captured)

  var position = 0
  var acceptedEnvelopes = 0
  for length in [1, 17, 4096, 3, 8192, 511] {
    guard position < ciphertext.count else { break }
    let end = min(ciphertext.count, position + length)
    let accepted = endpointAccepted(
      destination.acceptSourceBytes(
        Array(ciphertext[position..<end]),
        write: { targetAccess.writeMemory($0, $1) },
        apply: { targetAccess.applyState($0) }))
    #expect(accepted >= 0)
    if accepted >= 0 { acceptedEnvelopes += accepted }
    position = end
  }
  while position < ciphertext.count {
    let end = min(ciphertext.count, position + 997)
    let accepted = endpointAccepted(
      destination.acceptSourceBytes(
        Array(ciphertext[position..<end]),
        write: { targetAccess.writeMemory($0, $1) },
        apply: { targetAccess.applyState($0) }))
    #expect(accepted >= 0)
    if accepted >= 0 { acceptedEnvelopes += accepted }
    position = end
  }
  #expect(acceptedEnvelopes > 0)
  #expect(destination.endpoint.session.transfer.phase == .prepared)
  #expect(machine.destinationMemory == machine.sourceMemory)
  #expect(machine.installedCpus == machine.sourceCpus)
  #expect(machine.installedDevices == machine.sourceDevices)

  // Positions and prepared are encrypted destination-to-source control
  // records; source commit and destination acknowledgement follow the same
  // authenticated channel. Ownership moves only in lockstep on both ends.
  let positionsValue = destination.makePositions()
  let positions = try #require(positionsValue)
  #expect(endpointAccepted(source.acceptDestinationBytes(positions.ciphertext)) == 1)
  let preparedValue = destination.makePrepared()
  let prepared = try #require(preparedValue)
  #expect(endpointAccepted(source.acceptDestinationBytes(prepared.ciphertext)) == 1)
  #expect(source.endpoint.session.transfer.checkpoint.phase == .prepared)

  let unfencedCommit = source.commit(sourceFenced: false, decisionDurable: true)
  #expect(unfencedCommit == nil)
  let commitValue = source.commit(sourceFenced: true, decisionDurable: true)
  let commit = try #require(commitValue)
  #expect(endpointAccepted(destination.acceptSourceBytes(
    commit.ciphertext,
    write: { targetAccess.writeMemory($0, $1) },
    apply: { targetAccess.applyState($0) })) == 1)
  #expect(destination.endpoint.session.transfer.phase == .committed)

  let acknowledgementValue = destination.makeCommitAcknowledged(decisionDurable: true)
  let acknowledgement = try #require(acknowledgementValue)
  #expect(endpointAccepted(source.acceptDestinationBytes(acknowledgement.ciphertext)) == 1)
  let retired = source.retire()
  #expect(retired)
  #expect(source.endpoint.session.transfer.checkpoint.phase == .retired)
}

@Test func migrationSnapshotAccessScalesAcrossPageRunBoundaries() throws {
  // 300 pages is above the 256-page maximum payload of one 4 KiB migration
  // memory frame, so initial precopy must split at exactly the wire bound
  // while the destination adapter sees only page-aligned complete runs.
  let shape = try #require(accessShape(memoryBytes: 300 * 4096))
  let machine = MigrationAccessMachine(pages: 300, cpuCount: 1, devices: [1])
  let source = try #require(
    MigrationSnapshotSourceAccess(shape: shape, source: machine.snapshotSource))
  let target = try #require(
    MigrationSnapshotTargetAccess(shape: shape, target: machine.snapshotTarget))
  var sourceTransfer = try #require(source.makeTransfer(epoch: 88))
  var destinationTransfer = try #require(target.makeTransfer(epoch: 88))
  var frames = 0

  let precopied = sourceTransfer.beginPrecopy(read: { source.readMemory($0) }) { frame, _ in
    frames += 1
    return destinationTransfer.acceptMemoryFrame(frame) { target.writeMemory($0, $1) }
  }
  #expect(precopied)
  #expect(frames == 2)
  #expect(machine.destinationMemory == machine.sourceMemory)
  #expect(destinationTransfer.memory.copiedBytes == shape.memoryBytes)
}
