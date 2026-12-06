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

  var snapshotSource: TvmmSnapshotSource {
    TvmmSnapshotSource(
      readMemory: { [self] first, count in
        guard first <= UInt64(Int.max), count > 0 else { return nil }
        let firstByte = Int(first) * pageBytes
        let byteCount = count * pageBytes
        guard firstByte <= sourceMemory.count,
          byteCount <= sourceMemory.count - firstByte
        else { return nil }
        return Array(sourceMemory[firstByte..<(firstByte + byteCount)])
      },
      cpuState: { [self] index in sourceCpus[index] },
      deviceState: { [self] index in sourceDevices[index] })
  }

  var snapshotTarget: TvmmSnapshotTarget {
    TvmmSnapshotTarget(
      writeMemory: { [self] first, bytes in
        guard first <= UInt64(Int.max), !bytes.isEmpty else { return false }
        let firstByte = Int(first) * pageBytes
        guard firstByte <= destinationMemory.count,
          bytes.count <= destinationMemory.count - firstByte
        else { return false }
        destinationMemory.replaceSubrange(
          firstByte..<(firstByte + bytes.count), with: bytes)
        return true
      },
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

private func storageKey(_ object: MigrationStorageObject) -> UInt64 {
  UInt64(object.kind.rawValue) << 32 | UInt64(object.index)
}

private final class MigrationStorageHarness {
  var sourceBytes: [UInt64: [UInt8]] = [:]
  var destinationBytes: [UInt64: [UInt8]] = [:]
  var extents: [UInt64: [MigrationStorageExtent]] = [:]
  var writeIntervals: [(object: UInt64, offset: UInt64, count: Int)] = []
  var zeroIntervals: [(object: UInt64, offset: UInt64, length: UInt64)] = []

  func place(_ object: MigrationStorageObject, fill: (Int) -> UInt8) {
    let count = Int(object.byteCount)
    sourceBytes[storageKey(object)] = (0..<count).map(fill)
    destinationBytes[storageKey(object)] = [UInt8](repeating: 0, count: count)
  }

  func extents(for object: MigrationStorageObject) -> [MigrationStorageExtent]? {
    extents[storageKey(object)] ?? []
  }

  func read(_ object: MigrationStorageObject, _ offset: UInt64, _ count: Int) -> [UInt8]? {
    guard let bytes = sourceBytes[storageKey(object)], offset <= UInt64(bytes.count),
      count <= bytes.count - Int(offset)
    else { return nil }
    return Array(bytes[Int(offset)..<(Int(offset) + count)])
  }

  func write(_ object: MigrationStorageObject, _ offset: UInt64, _ bytes: [UInt8]) -> Bool {
    let key = storageKey(object)
    guard var destination = destinationBytes[key], offset <= UInt64(destination.count),
      bytes.count <= destination.count - Int(offset)
    else { return false }
    destination.replaceSubrange(Int(offset)..<(Int(offset) + bytes.count), with: bytes)
    destinationBytes[key] = destination
    writeIntervals.append((key, offset, bytes.count))
    return true
  }

  func zero(_ object: MigrationStorageObject, _ offset: UInt64, _ length: UInt64) -> Bool {
    let key = storageKey(object)
    guard let destination = destinationBytes[key], offset <= UInt64(destination.count),
      length <= UInt64(destination.count) - offset
    else { return false }
    zeroIntervals.append((key, offset, length))
    return true
  }

  func matchesSource(_ object: MigrationStorageObject) -> Bool {
    sourceBytes[storageKey(object)] == destinationBytes[storageKey(object)]
  }
}

private func storageTestPlan() throws -> (
  plan: MigrationStoragePlan,
  disk0: MigrationStorageObject,
  disk1: MigrationStorageObject,
  pmem: MigrationStorageObject
) {
  let disk0 = try #require(MigrationStorageObject(kind: .disk, index: 0, byteCount: 1_048_640))
  let disk1 = try #require(MigrationStorageObject(kind: .disk, index: 1, byteCount: 200))
  let pmem = try #require(
    MigrationStorageObject(kind: .persistentMemory, index: 0, byteCount: 4096))
  let plan = try #require(MigrationStoragePlan(objects: [disk0, disk1, pmem]))
  return (plan, disk0, disk1, pmem)
}

@Test func migrationStorageWireRoundTripsCanonicalFramesAndRejectsMalformedInput() throws {
  let object = try #require(MigrationStorageObject(kind: .disk, index: 3, byteCount: 8192))
  let data = MigrationStorageFrame(
    epoch: 7, sequence: 11,
    content: .data(object: object, offset: 128, bytes: [1, 2, 3, 4]))
  let wire = try #require(encodeMigrationStorageFrame(data))
  switch decodeExactMigrationStorageFrame(wire) {
  case .success(let decoded): #expect(decoded == data)
  case .failure(let error): Issue.record("canonical storage frame failed to decode: \(error)")
  }

  let zero = MigrationStorageFrame(
    epoch: 7, sequence: 12, content: .zero(object: object, offset: 0, length: 128))
  #expect(encodeMigrationStorageFrame(zero).flatMap {
    try? decodeExactMigrationStorageFrame($0).get()
  } == zero)
  let finishObject = MigrationStorageFrame(
    epoch: 7, sequence: 13, content: .objectFinish(object: object))
  #expect(encodeMigrationStorageFrame(finishObject).flatMap {
    try? decodeExactMigrationStorageFrame($0).get()
  } == finishObject)
  let finish = MigrationStorageFrame(epoch: 7, sequence: 14, content: .finish)
  #expect(encodeMigrationStorageFrame(finish).flatMap {
    try? decodeExactMigrationStorageFrame($0).get()
  } == finish)

  var wrongVersion = wire
  wrongVersion[4] = 0
  wrongVersion[5] = 2
  #expect(decodeExactMigrationStorageFrame(wrongVersion) == .failure(.unsupportedVersion))
  #expect(decodeExactMigrationStorageFrame(Array(wire.dropLast())) == .failure(.truncated))
  #expect(decodeExactMigrationStorageFrame(wire + [0]) == .failure(.trailingBytes))

  #expect(
    encodeMigrationStorageFrame(
      MigrationStorageFrame(
        epoch: 7, sequence: 15,
        content: .data(object: object, offset: object.byteCount, bytes: [1]))) == nil)
  #expect(
    encodeMigrationStorageFrame(
      MigrationStorageFrame(
        epoch: 7, sequence: 15,
        content: .zero(object: object, offset: 0, length: object.byteCount + 1))) == nil)
}

@Test func migrationStorageTransferMovesSparseDisksAndPersistentMemoryExactly() throws {
  let fixture = try storageTestPlan()
  let harness = MigrationStorageHarness()
  harness.place(fixture.disk0) { index in
    index < 100 || index >= 1_048_576 ? UInt8(truncatingIfNeeded: index * 31 + 7) : 0
  }
  harness.place(fixture.disk1) { _ in 0 }
  harness.place(fixture.pmem) { index in UInt8(truncatingIfNeeded: index / 16 + 3) }
  harness.extents[storageKey(fixture.disk0)] = [
    try #require(MigrationStorageExtent(offset: 0, length: 100)),
    try #require(MigrationStorageExtent(offset: 1_048_576, length: 64)),
  ]
  harness.extents[storageKey(fixture.pmem)] = [
    try #require(MigrationStorageExtent(offset: 0, length: 4096))
  ]

  var source = try #require(MigrationStorageSource(epoch: 29, plan: fixture.plan))
  var receiver = try #require(MigrationStorageReceiver(epoch: 29, plan: fixture.plan))
  var emitted: [(frame: MigrationStorageFrame, wire: [UInt8])] = []
  let completed = source.emit(
    extents: { harness.extents(for: $0) },
    read: { object, offset, count in harness.read(object, offset, count) }
  ) { frame, wire in
    #expect(encodeMigrationStorageFrame(frame) == wire)
    emitted.append((frame, wire))
    return receiver.accept(
      frame,
      write: { object, offset, bytes in harness.write(object, offset, bytes) },
      zero: { object, offset, length in harness.zero(object, offset, length) })
  }

  #expect(completed)
  #expect(source.finished && receiver.finished)
  #expect(source.position == receiver.position)
  for object in fixture.plan.objects { #expect(harness.matchesSource(object)) }
  #expect(!harness.zeroIntervals.isEmpty)
  #expect(emitted.last?.frame.content == .finish)
  #expect(emitted.map(\.frame.sequence) == Array(0..<UInt64(emitted.count)))
}

@Test func migrationStorageBackpressureResumeRetransmitsNoAcceptedWrite() throws {
  let fixture = try storageTestPlan()
  let harness = MigrationStorageHarness()
  harness.place(fixture.disk0) { index in
    index < 100 || index >= 1_048_576 ? UInt8(truncatingIfNeeded: index + 11) : 0
  }
  harness.place(fixture.disk1) { _ in 0 }
  harness.place(fixture.pmem) { index in UInt8(truncatingIfNeeded: index + 91) }
  harness.extents[storageKey(fixture.disk0)] = [
    try #require(MigrationStorageExtent(offset: 0, length: 100)),
    try #require(MigrationStorageExtent(offset: 1_048_576, length: 64)),
  ]
  harness.extents[storageKey(fixture.pmem)] = [
    try #require(MigrationStorageExtent(offset: 0, length: 4096))
  ]

  var source = try #require(MigrationStorageSource(epoch: 31, plan: fixture.plan))
  var receiver = try #require(MigrationStorageReceiver(epoch: 31, plan: fixture.plan))
  var emissions = 0
  #expect(
    !source.emit(
      extents: { harness.extents(for: $0) },
      read: { object, offset, count in harness.read(object, offset, count) }
    ) { frame, _ in
      emissions += 1
      guard emissions <= 2 else { return false }
      return receiver.accept(
        frame,
        write: { object, offset, bytes in harness.write(object, offset, bytes) },
        zero: { object, offset, length in harness.zero(object, offset, length) })
    })
  #expect(source.position.sequence == 2)
  #expect(receiver.nextSequence == 2)
  let firstWriteCount = harness.writeIntervals.count

  var resumed = try #require(
    MigrationStorageSource(epoch: 31, plan: fixture.plan, resumingAt: receiver.position))
  #expect(
    resumed.emit(
      extents: { harness.extents(for: $0) },
      read: { object, offset, count in harness.read(object, offset, count) }
    ) { frame, _ in
      receiver.accept(
        frame,
        write: { object, offset, bytes in harness.write(object, offset, bytes) },
        zero: { object, offset, length in harness.zero(object, offset, length) })
    })
  #expect(resumed.finished && receiver.finished)
  for object in fixture.plan.objects { #expect(harness.matchesSource(object)) }

  // Every accepted nonzero write interval is unique across the reconnect:
  // retransmission resumes at the authenticated frontier rather than writing
  // an accepted prefix a second time.
  var seen = Set<String>()
  for interval in harness.writeIntervals[..<firstWriteCount] {
    seen.insert("\(interval.object):\(interval.offset):\(interval.count)")
  }
  for interval in harness.writeIntervals[firstWriteCount...] {
    #expect(seen.insert("\(interval.object):\(interval.offset):\(interval.count)").inserted)
  }
}

@Test func migrationStorageReceiverRefusalIsAtomicAndNeverAdvancesTheFrontier() throws {
  let object = try #require(MigrationStorageObject(kind: .disk, index: 0, byteCount: 16))
  let plan = try #require(MigrationStoragePlan(objects: [object]))
  var receiver = try #require(MigrationStorageReceiver(epoch: 37, plan: plan))
  let frame = MigrationStorageFrame(
    epoch: 37, sequence: 0,
    content: .data(object: object, offset: 0, bytes: [1, 2, 3, 4]))

  #expect(!receiver.accept(frame) { _, _, _ in false })
  #expect(receiver.position == MigrationStoragePosition(
    sequence: 0, objectOrdinal: 0, objectOffset: 0, streamFinished: false))
  #expect(receiver.accept(frame) { _, _, _ in true })
  #expect(receiver.position.objectOffset == 4)

  let wrongOrder = MigrationStorageFrame(
    epoch: 37, sequence: 1, content: .objectFinish(object: object))
  #expect(!receiver.accept(wrongOrder) { _, _, _ in true })
  #expect(receiver.position.sequence == 1 && receiver.position.objectOffset == 4)

  let zero = MigrationStorageFrame(
    epoch: 37, sequence: 1, content: .zero(object: object, offset: 4, length: 12))
  #expect(receiver.accept(zero) { _, _, _ in true })
  let finishObject = MigrationStorageFrame(
    epoch: 37, sequence: 2, content: .objectFinish(object: object))
  #expect(receiver.accept(finishObject) { _, _, _ in true })
  let finish = MigrationStorageFrame(epoch: 37, sequence: 3, content: .finish)
  #expect(receiver.accept(finish) { _, _, _ in true })
  #expect(receiver.finished)
  #expect(!receiver.accept(finish) { _, _, _ in true })
}

@Test func migrationStorageAuthenticationBindsTheStorageStreamAndExactPosition() throws {
  let object = try #require(MigrationStorageObject(kind: .disk, index: 0, byteCount: 16))
  let key = try #require(MigrationAuthenticationKey([UInt8](repeating: 0x53, count: 32)))
  let frame = MigrationStorageFrame(
    epoch: 41, sequence: 0,
    content: .data(object: object, offset: 0, bytes: [8, 6, 7, 5]))
  let sealed = try #require(sealAuthenticatedMigrationStorageFrame(key: key, frame: frame))
  switch openExactAuthenticatedMigrationStorageFrame(key: key, bytes: sealed) {
  case .success(let opened): #expect(opened == frame)
  case .failure(let error): Issue.record("storage envelope failed authentication: \(error)")
  }
  #expect(openExactAuthenticatedMigrationMemoryFrame(key: key, bytes: sealed) == .failure(.wrongStream))

  var tampered = sealed
  tampered[tampered.count - 33] ^= 1
  #expect(
    openExactAuthenticatedMigrationStorageFrame(key: key, bytes: tampered)
      == .failure(.authenticationFailed))
}

@Test func migrationSnapshotAccessAdmitsExactStorageTransferPlansOnly() throws {
  let machine = MigrationAccessMachine(pages: 4, cpuCount: 2, devices: [1, 3])
  let pmemBit = UInt64(1) << UInt64(VirtioPmem.fixedPCISlot)
  let shape = try #require(
    accessShape(requiredDevices: 0b1010 | pmemBit, disks: 0b101))
  let disk0 = try #require(MigrationStorageObject(kind: .disk, index: 0, byteCount: 4096))
  let disk2 = try #require(MigrationStorageObject(kind: .disk, index: 2, byteCount: 8192))
  let pmem = try #require(
    MigrationStorageObject(kind: .persistentMemory, index: 0, byteCount: 4096))
  let plan = try #require(MigrationStoragePlan(objects: [disk0, disk2, pmem]))

  let source = try #require(
    MigrationSnapshotSourceAccess(
      shape: shape, source: machine.snapshotSource, storagePlan: plan))
  let target = try #require(
    MigrationSnapshotTargetAccess(
      shape: shape, target: machine.snapshotTarget, storagePlan: plan))
  #expect(source.makeStorageTransfer(epoch: 43) != nil)
  #expect(target.makeStorageReceiver(epoch: 43) != nil)
  #expect(target.makeTransfer(epoch: 43)?.storage != nil)
  #expect(target.makeTransfer(epoch: 43)?.storagePosition != nil)

  let missingDisk = try #require(MigrationStoragePlan(objects: [disk0, pmem]))
  #expect(
    MigrationSnapshotSourceAccess(
      shape: shape, source: machine.snapshotSource, storagePlan: missingDisk) == nil)
  let wrongSize = try #require(
    MigrationStorageObject(kind: .disk, index: 2, byteCount: 4096))
  let mismatched = try #require(MigrationStoragePlan(objects: [disk0, wrongSize, pmem]))
  #expect(mismatched.matches(shape))
  // Object byte counts are transfer identity even though the shape bitmask is
  // the same. The plan constructor from a shape therefore carries exact sizes
  // rather than reconstructing them from the bitmask.
  #expect(
    MigrationStoragePlan(
      shape: shape, diskBytes: [0: 4096, 2: 8192], persistentMemoryBytes: 4096) == plan)

  let machinePlan = try #require(accessPlan(shape: shape))
  #expect(migrationShapeMatchesPlan(shape, plan: machinePlan, storagePlan: plan))
  #expect(!migrationShapeMatchesPlan(shape, plan: machinePlan))
  #expect(
    migrationSnapshotSourceAccess(
      plan: machinePlan, shape: shape, source: machine.snapshotSource,
      storagePlan: plan) != nil)
}
