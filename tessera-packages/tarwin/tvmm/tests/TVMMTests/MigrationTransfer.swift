import Testing

@testable import TVMM

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private func sourceTransferPage(_ page: UInt64) -> [UInt8] {
  [UInt8](repeating: UInt8(truncatingIfNeeded: page + 1), count: 4096)
}

private func transferNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

@Test func migrationSourceTransfersRunningMemoryStoppedStateAndOwnership() throws {
  var source: [UInt8] = []
  for page in 0..<UInt64(4) { source.append(contentsOf: sourceTransferPage(page)) }
  var destination = [UInt8](repeating: 0, count: source.count)
  var memoryReceiver = try #require(
    MigrationMemoryReceiver(epoch: 21, memoryBytes: UInt64(source.count), pageShift: 12))
  var stateReceiver = try #require(
    MigrationStateReceiver(epoch: 21, cpuCount: 2, requiredDevices: 0b10))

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

  var transfer = try #require(
    MigrationSourceTransfer(
      epoch: 21, memoryBytes: UInt64(source.count), pageShift: 12, cpuCount: 2,
      requiredDevices: 0b10))
  let emitMemory = { (frame: MigrationFrame, wire: [UInt8]) in
    #expect(encodeMigrationFrame(frame) == wire)
    return memoryReceiver.accept(frame, write: writeMemory)
  }
  var appliedState: [MigrationStateFrameContent] = []
  let emitState = { (frame: MigrationStateFrame, wire: [UInt8]) in
    #expect(encodeMigrationStateFrame(frame) == wire)
    return stateReceiver.accept(frame) { content in
      appliedState.append(content)
      return true
    }
  }

  let began = transfer.beginPrecopy(read: readMemory, emit: emitMemory)
  #expect(began)
  #expect(transfer.checkpoint.phase == .precopy)
  #expect(transfer.initialMemoryCopied)
  #expect(memoryReceiver.copiedBytes == UInt64(source.count) && !memoryReceiver.finished)

  source[4096] = 0xa1
  let dirtyPassed = transfer.precopyPass(words: [0b10], read: readMemory, emit: emitMemory)
  #expect(dirtyPassed)
  #expect(destination[4096] == 0xa1)
  #expect(transfer.precopyPasses == 1)

  source[2 * 4096] = 0xb2
  let stopped = transfer.stopAndCapture(
    cpusExited: true,
    dmaDrained: true,
    inputsFrozen: true,
    dirtyWords: [0b100],
    irqTimerSaved: true,
    destinationMemoryDurable: true,
    readMemory: readMemory,
    cpuState: { index in [0xc0, UInt8(index)] },
    deviceState: { index in [0xd0, UInt8(index)] },
    emitMemory: emitMemory,
    emitState: emitState)

  #expect(stopped)
  #expect(transfer.checkpoint.phase == .captured)
  #expect(transfer.memoryFinished && memoryReceiver.finished)
  #expect(stateReceiver.finished)
  #expect(destination == source)
  #expect(
    appliedState == [
      .cpu(index: 0, payload: [0xc0, 0]),
      .cpu(index: 1, payload: [0xc0, 1]),
      .device(index: 1, payload: [0xd0, 1]),
      .finish,
    ])
  let prepared = transfer.prepare(destinationVerified: true)
  #expect(prepared)
  #expect(transfer.checkpoint.phase == .prepared)
  let unfencedCommit = transfer.commit(sourceFenced: false, decisionDurable: true)
  #expect(!unfencedCommit)
  let committed = transfer.commit(sourceFenced: true, decisionDurable: true)
  #expect(committed)
  let committedAbort = transfer.abort()
  #expect(!committedAbort)
  let retired = transfer.retire()
  #expect(retired)
  #expect(transfer.checkpoint.phase == .retired)
}


@Test func migrationSourceInitialCopyFailureRetriesFromTheExactSequence() throws {
  let memoryBytes = MigrationWireLimit.bytes + 4096
  var destination = [UInt8](repeating: 0, count: Int(memoryBytes))
  var receiver = try #require(
    MigrationMemoryReceiver(epoch: 25, memoryBytes: memoryBytes, pageShift: 12))
  func read(_ page: UInt64) -> [UInt8]? {
    guard page < 257 else { return nil }
    return sourceTransferPage(page)
  }
  func write(_ offset: UInt64, _ bytes: [UInt8]) -> Bool {
    guard offset <= UInt64(destination.count), bytes.count <= destination.count - Int(offset)
    else { return false }
    destination.replaceSubrange(Int(offset)..<(Int(offset) + bytes.count), with: bytes)
    return true
  }
  var transfer = try #require(
    MigrationSourceTransfer(
      epoch: 25, memoryBytes: memoryBytes, pageShift: 12, cpuCount: 1, requiredDevices: 0))
  var acceptedBeforeFailure = 0
  let interrupted = transfer.beginPrecopy(read: read) { frame, _ in
    guard acceptedBeforeFailure == 0 else { return false }
    guard receiver.accept(frame, write: write) else { return false }
    acceptedBeforeFailure += 1
    return true
  }
  #expect(!interrupted)
  #expect(transfer.checkpoint.phase == .precopy)
  #expect(transfer.memorySequence == 1 && !transfer.initialMemoryCopied)

  var retriedFrames: [MigrationFrame] = []
  let retried = transfer.beginPrecopy(read: read) { frame, _ in
    retriedFrames.append(frame)
    return receiver.accept(frame, write: write)
  }
  #expect(retried)
  #expect(transfer.initialMemoryCopied)
  #expect(transfer.memorySequence == 2 && receiver.nextSequence == 2)
  #expect(retriedFrames.map(\.sequence) == [1])
  #expect(retriedFrames.count == 1)
  #expect(receiver.copiedBytes == memoryBytes)
}

@Test func migrationSourceStopFailureResumesAtTheUnacceptedStateObject() throws {
  let page = sourceTransferPage(0)
  var transfer = try #require(
    MigrationSourceTransfer(
      epoch: 22, memoryBytes: 4096, pageShift: 12, cpuCount: 2, requiredDevices: 1))
  var memoryEmissions: [MigrationFrame] = []
  let read = { (_: UInt64) -> [UInt8]? in page }
  let emitMemory = { (frame: MigrationFrame, _: [UInt8]) in
    memoryEmissions.append(frame)
    return true
  }
  let beganSmall = transfer.beginPrecopy(read: read, emit: emitMemory)
  #expect(beganSmall)
  let memoryAfterPrecopy = memoryEmissions.count

  var firstStateEmissions: [MigrationStateFrame] = []
  var acceptFirstStateOnly = true
  let interrupted = transfer.stopAndCapture(
    cpusExited: true,
    dmaDrained: true,
    inputsFrozen: true,
    dirtyWords: [0],
    irqTimerSaved: true,
    destinationMemoryDurable: true,
    readMemory: read,
    cpuState: { index in [UInt8(index + 1)] },
    deviceState: { _ in [9] },
    emitMemory: emitMemory,
    emitState: { frame, _ in
      guard !(acceptFirstStateOnly && firstStateEmissions.count == 1) else { return false }
      firstStateEmissions.append(frame)
      return true
    })

  #expect(!interrupted)
  #expect(firstStateEmissions.map(\.content) == [.cpu(index: 0, payload: [1])])
  #expect(transfer.checkpoint.phase == .stopped)
  #expect(transfer.memoryFinished)
  #expect(transfer.stateSequence == 1 && transfer.stateObjectCount == 1)
  #expect(memoryEmissions.count == memoryAfterPrecopy + 1)

  acceptFirstStateOnly = false
  var resumedState: [MigrationStateFrame] = []
  let resumed = transfer.stopAndCapture(
    cpusExited: true,
    dmaDrained: true,
    inputsFrozen: true,
    dirtyWords: [0],
    irqTimerSaved: true,
    destinationMemoryDurable: true,
    readMemory: read,
    cpuState: { index in [UInt8(index + 1)] },
    deviceState: { _ in [9] },
    emitMemory: emitMemory,
    emitState: { frame, _ in
      resumedState.append(frame)
      return true
    })

  #expect(resumed)
  #expect(
    resumedState.map(\.content) == [
      .cpu(index: 1, payload: [2]), .device(index: 0, payload: [9]), .finish,
    ])
  #expect(resumedState.map(\.sequence) == [1, 2, 3])
  #expect(transfer.checkpoint.phase == .captured)
  #expect(transfer.stateSequence == 4 && transfer.stateObjectCount == 4)
  // Memory was already finished before the interrupted state emission; no
  // memory frame is duplicated for the state retry.
  #expect(memoryEmissions.count == memoryAfterPrecopy + 1)
}

@Test func migrationSourcePositionsRewindRepairsMemoryAndExactStateSuffix() throws {
  var source: [UInt8] = []
  for page in 0..<UInt64(4) { source.append(contentsOf: sourceTransferPage(page)) }
  var destination = [UInt8](repeating: 0, count: source.count)
  var memoryReceiver = try #require(
    MigrationMemoryReceiver(epoch: 29, memoryBytes: UInt64(source.count), pageShift: 12))
  var stateReceiver = try #require(
    MigrationStateReceiver(epoch: 29, cpuCount: 2, requiredDevices: 0b10))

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

  var transfer = try #require(
    MigrationSourceTransfer(
      epoch: 29, memoryBytes: UInt64(source.count), pageShift: 12, cpuCount: 2,
      requiredDevices: 0b10))
  #expect(transfer.beginPrecopy(read: readMemory) { frame, _ in
    memoryReceiver.accept(frame, write: writeMemory)
  })

  // Queue acceptance and destination acceptance are deliberately different in
  // this simulation: the memory finish, device record and state finish are
  // the uncertain tail lost with the old connection. The receivers therefore
  // hold exactly the prefix the destination's positions record will carry.
  var lostMemory: [MigrationFrame] = []
  var lostState: [MigrationStateFrame] = []
  let firstCaptureSucceeded = transfer.stopAndCapture(
    cpusExited: true,
    dmaDrained: true,
    inputsFrozen: true,
    dirtyWords: [0],
    irqTimerSaved: true,
    destinationMemoryDurable: true,
    readMemory: readMemory,
    cpuState: { index in [0xc0, UInt8(index)] },
    deviceState: { index in [0xd0, UInt8(index)] },
    emitMemory: { frame, _ in
      if frame.sequence == 0 { return memoryReceiver.accept(frame, write: writeMemory) }
      lostMemory.append(frame)
      return true
    },
    emitState: { frame, _ in
      if frame.sequence < 2 {
        return stateReceiver.accept(frame) { _ in true }
      }
      lostState.append(frame)
      return true
    })
  #expect(firstCaptureSucceeded)
  #expect(transfer.checkpoint.phase == .captured)
  #expect(lostMemory.map(\.sequence) == [1])
  #expect(lostState.map(\.sequence) == [2, 3])

  let positionsReconciled = transfer.reconcilePositions(
    memoryNextSequence: memoryReceiver.nextSequence,
    stateNextSequence: stateReceiver.nextSequence,
    stateObjectCount: UInt64(stateReceiver.acceptedObjectCount))
  #expect(positionsReconciled)
  #expect(transfer.memoryRepairPending)
  #expect(!transfer.memoryFinished)
  #expect(transfer.checkpoint.phase == .stopped)
  #expect(transfer.stateSequence == 2 && transfer.stateObjectCount == 2)
  #expect(transfer.checkpoint.nextCpu == 2 && transfer.checkpoint.savedDevices == 0)

  var repairedMemory: [MigrationFrame] = []
  var repairedState: [MigrationStateFrame] = []
  let repairCaptureSucceeded = transfer.stopAndCapture(
    cpusExited: true,
    dmaDrained: true,
    inputsFrozen: true,
    dirtyWords: [0],
    irqTimerSaved: true,
    destinationMemoryDurable: true,
    readMemory: readMemory,
    cpuState: { index in [0xc0, UInt8(index)] },
    deviceState: { index in [0xd0, UInt8(index)] },
    emitMemory: { frame, _ in
      repairedMemory.append(frame)
      return memoryReceiver.accept(frame, write: writeMemory)
    },
    emitState: { frame, _ in
      repairedState.append(frame)
      return stateReceiver.accept(frame) { _ in true }
    })
  #expect(repairCaptureSucceeded)

  #expect(transfer.checkpoint.phase == .captured)
  #expect(!transfer.memoryRepairPending)
  #expect(memoryReceiver.finished && stateReceiver.finished)
  #expect(destination == source)
  #expect(repairedMemory.map(\.sequence) == [1, 2])
  #expect(repairedMemory.last?.content == .finish)
  #expect(repairedState.map(\.sequence) == [2, 3])
  #expect(
    repairedState.map(\.content) == [
      .device(index: 1, payload: [0xd0, 1]), .finish,
    ])
}

@Test func migrationSourceCancellationBeforeStartEmitsNothingAndAborts() throws {
  var transfer = try #require(
    MigrationSourceTransfer(
      epoch: 26, memoryBytes: 4096, pageShift: 12, cpuCount: 1, requiredDevices: 0))
  var emissions = 0
  let began = transfer.beginPrecopy(
    read: { _ in sourceTransferPage(0) },
    cancellation: { true },
    emit: { _, _ in
      emissions += 1
      return true
    })

  #expect(!began)
  #expect(transfer.cancelled)
  #expect(emissions == 0)
  #expect(transfer.checkpoint.phase == .running)
  let aborted = transfer.abort()
  #expect(aborted)
  #expect(transfer.checkpoint.phase == .aborted)
}

@Test func migrationSourceCancellationStopsInitialCopyAtAFrameBoundary() throws {
  let memoryBytes = MigrationWireLimit.bytes + 4096
  var transfer = try #require(
    MigrationSourceTransfer(
      epoch: 27, memoryBytes: memoryBytes, pageShift: 12, cpuCount: 1, requiredDevices: 0))
  var cancel = false
  var accepted: [MigrationFrame] = []
  let interrupted = transfer.beginPrecopy(
    read: { page in page < 257 ? sourceTransferPage(page) : nil },
    cancellation: { cancel },
    emit: { frame, _ in
      accepted.append(frame)
      cancel = true
      return true
    })

  #expect(!interrupted)
  #expect(transfer.cancelled)
  #expect(accepted.map(\.sequence) == [0])
  #expect(transfer.memorySequence == 1)
  #expect(transfer.initialMemoryCopiedPages == 256)
  #expect(!transfer.initialMemoryCopied)

  cancel = false
  let continued = transfer.beginPrecopy(
    read: { page in page < 257 ? sourceTransferPage(page) : nil },
    cancellation: { cancel },
    emit: { _, _ in true })
  #expect(!continued)
  #expect(transfer.memorySequence == 1)
  let abortedAgain = transfer.abort()
  #expect(abortedAgain)
  #expect(transfer.checkpoint.phase == .aborted)
}

@Test func migrationSourceCancellationBeforeSealLeavesExactStoppedPositions() throws {
  let page = sourceTransferPage(0)
  var transfer = try #require(
    MigrationSourceTransfer(
      epoch: 28, memoryBytes: 4096, pageShift: 12, cpuCount: 1, requiredDevices: 1))
  let began = transfer.beginPrecopy(read: { _ in page }, emit: { _, _ in true })
  #expect(began)

  var cancel = false
  var stateFrames: [MigrationStateFrame] = []
  let captured = transfer.stopAndCapture(
    cpusExited: true,
    dmaDrained: true,
    inputsFrozen: true,
    dirtyWords: [0],
    irqTimerSaved: true,
    destinationMemoryDurable: true,
    readMemory: { _ in page },
    cpuState: { _ in [7] },
    deviceState: { _ in [8] },
    cancellation: { cancel },
    emitMemory: { _, _ in true },
    emitState: { frame, _ in
      stateFrames.append(frame)
      if frame.content == .finish { cancel = true }
      return true
    })

  #expect(!captured)
  #expect(transfer.cancelled)
  #expect(transfer.checkpoint.phase == .stopped)
  #expect(transfer.memoryFinished)
  #expect(stateFrames.map(\.sequence) == [0, 1, 2])
  #expect(transfer.stateSequence == 3 && transfer.stateObjectCount == 3)
  #expect(transfer.checkpoint.nextCpu == 1 && transfer.checkpoint.savedDevices == 1)
  let abortedAtEnd = transfer.abort()
  #expect(abortedAtEnd)
  #expect(transfer.checkpoint.phase == .aborted)
}

@Test func migrationSourceRefusesIncoherentGeometryAndStopEvidence() throws {
  #expect(
    MigrationSourceTransfer(
      epoch: 1, memoryBytes: 4096, pageShift: 13, cpuCount: 1, requiredDevices: 0) == nil)
  #expect(
    MigrationSourceTransfer(
      epoch: 1, memoryBytes: 4097, pageShift: 12, cpuCount: 1, requiredDevices: 0) == nil)
  #expect(
    MigrationSourceTransfer(
      epoch: 1, memoryBytes: 4096, pageShift: 12, cpuCount: 0, requiredDevices: 0) == nil)

  let page = sourceTransferPage(0)
  var transfer = try #require(
    MigrationSourceTransfer(
      epoch: 23, memoryBytes: 4096, pageShift: 12, cpuCount: 1, requiredDevices: 0))
  let prematurePass = transfer.precopyPass(words: [0], read: { _ in nil }, emit: { _, _ in true })
  #expect(!prematurePass)
  let prematureStop = transfer.stopAndCapture(
    cpusExited: true, dmaDrained: true, inputsFrozen: true, dirtyWords: [0],
    irqTimerSaved: true, destinationMemoryDurable: true,
    readMemory: { _ in nil }, cpuState: { _ in nil }, deviceState: { _ in nil },
    emitMemory: { _, _ in true }, emitState: { _, _ in true })
  #expect(!prematureStop)
  let beganGeometry = transfer.beginPrecopy(read: { _ in page }, emit: { _, _ in true })
  #expect(beganGeometry)
  let repeatedBegin = transfer.beginPrecopy(read: { _ in page }, emit: { _, _ in true })
  #expect(!repeatedBegin)

  let refused = transfer.stopAndCapture(
    cpusExited: false,
    dmaDrained: true,
    inputsFrozen: true,
    dirtyWords: [0],
    irqTimerSaved: true,
    destinationMemoryDurable: true,
    readMemory: { _ in page },
    cpuState: { _ in [1] },
    deviceState: { _ in [] },
    emitMemory: { _, _ in true },
    emitState: { _, _ in true })
  #expect(!refused)
  #expect(transfer.checkpoint.phase == .precopy)
}

@Test func migrationSourceDirtyPassCostDoesNotGrowWithPassHistory() throws {
  let pages = 64
  var memory = [UInt8](repeating: 0, count: pages * 4096)
  memory[0] = 1
  var transfer = try #require(
    MigrationSourceTransfer(
      epoch: 24, memoryBytes: UInt64(memory.count), pageShift: 12, cpuCount: 1,
      requiredDevices: 0))
  func read(_ page: UInt64) -> [UInt8]? {
    guard page < UInt64(pages) else { return nil }
    let first = Int(page) * 4096
    return Array(memory[first..<(first + 4096)])
  }
  let beganBenchmark = transfer.beginPrecopy(read: read, emit: { _, _ in true })
  #expect(beganBenchmark)

  var times: [UInt64] = []
  for _ in 0..<8 {
    let start = transferNanoseconds()
    let pass = transfer.precopyPass(words: [1], read: read, emit: { _, _ in true })
    #expect(pass)
    times.append(transferNanoseconds() - start)
  }
  print("migration source dirty-pass times (ns per one-page pass): \(times)")
  let early = times[..<4].sorted()[2]
  let late = times[4...].sorted()[2]
  #expect(late <= max(early * 2, 250_000))
}
