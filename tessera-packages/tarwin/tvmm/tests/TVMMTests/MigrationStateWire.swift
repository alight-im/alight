import Testing

@testable import TVMM

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private func stateFrame(
  _ epoch: UInt64, _ sequence: UInt64, _ content: MigrationStateFrameContent
) -> MigrationStateFrame {
  MigrationStateFrame(epoch: epoch, sequence: sequence, content: content)
}

private func stateFrame(
  _ sequence: UInt64, _ content: MigrationStateFrameContent
) -> MigrationStateFrame {
  stateFrame(7, sequence, content)
}

private func migrationStateNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

@Test func migrationStateFramesRoundTripCanonicallyAndDecodeFromAConcatenatedStream() throws {
  let cpu = stateFrame(0, .cpu(index: 2, payload: [1, 2, 3, 4]))
  let device = stateFrame(1, .device(index: 5, payload: [9, 8]))
  let finish = stateFrame(2, .finish)
  let cpuBytes = try #require(encodeMigrationStateFrame(cpu))
  let deviceBytes = try #require(encodeMigrationStateFrame(device))
  let finishBytes = try #require(encodeMigrationStateFrame(finish))

  #expect(decodeExactMigrationStateFrame(cpuBytes) == .success(cpu))
  #expect(decodeExactMigrationStateFrame(deviceBytes) == .success(device))
  #expect(decodeExactMigrationStateFrame(finishBytes) == .success(finish))

  let stream = cpuBytes + deviceBytes + finishBytes
  guard case .success(let first) = decodeMigrationStateFrame(stream) else {
    Issue.record("first concatenated state frame was rejected")
    return
  }
  guard case .success(let second) = decodeMigrationStateFrame(Array(stream[first.consumed...]))
  else {
    Issue.record("second concatenated state frame was rejected")
    return
  }
  guard case .success(let third) = decodeMigrationStateFrame(
    Array(stream[(first.consumed + second.consumed)...]))
  else {
    Issue.record("terminal concatenated state frame was rejected")
    return
  }
  #expect(first.frame == cpu && second.frame == device && third.frame == finish)
  #expect(decodeExactMigrationStateFrame(cpuBytes + [0]) == .failure(.trailingBytes))
}

@Test func migrationStateFrameValidationRejectsMalformedShapeBeforeStateEffects() throws {
  var encoded = try #require(
    encodeMigrationStateFrame(stateFrame(0, .cpu(index: 0, payload: [1]))))

  #expect(decodeExactMigrationStateFrame(Array(encoded[..<35])) == .failure(.truncated))
  let magic = encoded[0]
  encoded[0] = 0
  #expect(decodeExactMigrationStateFrame(encoded) == .failure(.malformed))
  encoded[0] = magic
  encoded[4] = 2
  #expect(decodeExactMigrationStateFrame(encoded) == .failure(.unsupportedVersion))
  encoded[4] = 1
  encoded[28] = 1
  #expect(decodeExactMigrationStateFrame(encoded) == .failure(.malformed))
  encoded[28] = 0
  encoded[29] = 1
  #expect(decodeExactMigrationStateFrame(encoded) == .failure(.malformed))
  encoded[29] = 0

  // A CPU record has no meaningful empty architectural state, and object
  // indexes outside the machine limits are never application input.
  #expect(encodeMigrationStateFrame(stateFrame(0, .cpu(index: 512, payload: [1]))) == nil)
  #expect(encodeMigrationStateFrame(stateFrame(0, .cpu(index: 0, payload: []))) == nil)
  #expect(encodeMigrationStateFrame(stateFrame(0, .device(index: 64, payload: [1]))) == nil)

  encoded[24] = 0
  encoded[25] = 2
  #expect(decodeExactMigrationStateFrame(encoded) == .failure(.malformed))

  // A declared payload above the fixed transport bound is malformed rather
  // than a size for which the stream should wait.
  var bounded = try #require(
    encodeMigrationStateFrame(stateFrame(0, .device(index: 1, payload: [1]))))
  bounded[32] = 1
  bounded[33] = 0
  bounded[34] = 16
  bounded[35] = 0
  #expect(decodeExactMigrationStateFrame(bounded) == .failure(.malformed))
}

@Test func migrationStateReceiverEnforcesEpochSequenceCoverageAndExactlyOnceOwnership() throws {
  var receiver = try #require(
    MigrationStateReceiver(epoch: 3, cpuCount: 2, requiredDevices: 0b101))
  var applied: [MigrationStateFrameContent] = []
  func apply(_ content: MigrationStateFrameContent) -> Bool {
    applied.append(content)
    return true
  }

  let cpu0 = stateFrame(3, 0, .cpu(index: 0, payload: [10]))
  let cpu0Accepted = receiver.accept(cpu0, apply: apply)
  #expect(cpu0Accepted)
  #expect(applied.count == 1 && receiver.nextSequence == 1)
  #expect(receiver.acceptedObjectCount == 1)
  let earlyDeviceAccepted = receiver.accept(
    stateFrame(3, 1, .device(index: 0, payload: [])), apply: apply)
  #expect(!earlyDeviceAccepted)
  #expect(applied.count == 1 && receiver.nextSequence == 1)
  let replayAccepted = receiver.accept(cpu0, apply: apply)
  #expect(!replayAccepted)
  #expect(applied.count == 1)

  let gap = stateFrame(3, 3, .cpu(index: 1, payload: [11]))
  let gapAccepted = receiver.accept(gap, apply: apply)
  #expect(!gapAccepted)
  #expect(applied.count == 1)

  let duplicate = stateFrame(3, 1, .cpu(index: 0, payload: [99]))
  let duplicateAccepted = receiver.accept(duplicate, apply: apply)
  #expect(!duplicateAccepted)
  #expect(applied.count == 1)

  let cpu1Accepted = receiver.accept(stateFrame(3, 1, .cpu(index: 1, payload: [11])), apply: apply)
  #expect(cpu1Accepted)
  let device0Accepted = receiver.accept(stateFrame(3, 2, .device(index: 0, payload: [])), apply: apply)
  #expect(device0Accepted)
  let device2Accepted = receiver.accept(stateFrame(3, 3, .device(index: 2, payload: [3])), apply: apply)
  #expect(device2Accepted)
  #expect(applied.count == 4)

  // Even a manually constructed out-of-range record is rejected before any
  // bit arithmetic or application callback.
  let outOfRangeAccepted = receiver.accept(stateFrame(3, 4, .device(index: 64, payload: [1])), apply: apply)
  #expect(!outOfRangeAccepted)
  let oversizedPayload = [UInt8](repeating: 0, count: Int(MigrationStateWireLimit.payloadBytes) + 1)
  let oversizedAccepted = receiver.accept(
    stateFrame(3, 4, .device(index: 0, payload: oversizedPayload)), apply: apply)
  #expect(!oversizedAccepted)
  #expect(applied.count == 4)

  // Unrequired and repeated device records are not additional owners.
  let unrequiredAccepted = receiver.accept(stateFrame(3, 4, .device(index: 1, payload: [1])), apply: apply)
  #expect(!unrequiredAccepted)
  let repeatedDeviceAccepted = receiver.accept(stateFrame(3, 4, .device(index: 0, payload: [1])), apply: apply)
  #expect(!repeatedDeviceAccepted)
  #expect(applied.count == 4 && receiver.nextSequence == 4)

  let finishAccepted = receiver.accept(stateFrame(3, 4, .finish), apply: apply)
  #expect(finishAccepted)
  #expect(receiver.finished)
  #expect(receiver.acceptedObjectCount == 5)
  let postFinalAccepted = receiver.accept(stateFrame(3, 5, .finish), apply: apply)
  #expect(!postFinalAccepted)
  #expect(applied.count == 5)
}

@Test func migrationStateReceiverRequiresCompleteCoverageAndRetainsBackpressuredSequence() throws {
  var receiver = try #require(
    MigrationStateReceiver(epoch: 4, cpuCount: 1, requiredDevices: 1))
  let earlyFinishAccepted = receiver.accept(stateFrame(4, 0, .finish)) { _ in true }
  #expect(!earlyFinishAccepted)
  #expect(receiver.nextSequence == 0 && !receiver.finished)

  var ready = false
  let cpu = stateFrame(4, 0, .cpu(index: 0, payload: [7]))
  let blockedCpuAccepted = receiver.accept(cpu) { _ in ready }
  #expect(!blockedCpuAccepted)
  #expect(receiver.nextSequence == 0)
  ready = true
  let readyCpuAccepted = receiver.accept(cpu) { _ in ready }
  #expect(readyCpuAccepted)
  #expect(receiver.nextSequence == 1)

  // The terminal frame is not accepted while even one required device owner
  // is missing; failure does not consume that sequence position.
  let missingDeviceFinishAccepted = receiver.accept(stateFrame(4, 1, .finish)) { _ in true }
  #expect(!missingDeviceFinishAccepted)
  #expect(receiver.nextSequence == 1 && !receiver.finished)
  let deviceAccepted = receiver.accept(stateFrame(4, 1, .device(index: 0, payload: []))) { _ in true }
  #expect(deviceAccepted)
  let completeFinishAccepted = receiver.accept(stateFrame(4, 2, .finish)) { _ in true }
  #expect(completeFinishAccepted)
  #expect(receiver.finished)
}

@Test func emitMigrationStateFramesStreamsEveryOwnerOnceAndTerminates() throws {
  var emitted: [MigrationStateFrame] = []
  var wires: [[UInt8]] = []
  let ok = emitMigrationStateFrames(
    epoch: 8,
    firstSequence: 0,
    cpuCount: 2,
    requiredDevices: 0b1001,
    cpuState: { index in [UInt8(index + 20)] },
    deviceState: { index in index == 0 ? [] : [UInt8(index)] },
    emit: { frame, wire in
      #expect(encodeMigrationStateFrame(frame) == wire)
      emitted.append(frame)
      wires.append(wire)
      return true
    })

  #expect(ok)
  #expect(emitted.map(\.sequence) == [0, 1, 2, 3, 4])
  #expect(
    emitted.map(\.content) == [
      .cpu(index: 0, payload: [20]),
      .cpu(index: 1, payload: [21]),
      .device(index: 0, payload: []),
      .device(index: 3, payload: [3]),
      .finish,
    ])
  for wire in wires {
    guard case .success = decodeExactMigrationStateFrame(wire) else {
      Issue.record("emitted state frame did not decode exactly")
      return
    }
  }

  var receiver = try #require(
    MigrationStateReceiver(epoch: 8, cpuCount: 2, requiredDevices: 0b1001))
  for frame in emitted {
    let accepted = receiver.accept(frame) { _ in true }
    #expect(accepted)
  }
  #expect(receiver.finished)
}

@Test func emitMigrationStateFramesStopsRatherThanInventingMissingState() {
  var emissions = 0
  let missingCpu = emitMigrationStateFrames(
    epoch: 1,
    firstSequence: 0,
    cpuCount: 2,
    requiredDevices: 0,
    cpuState: { index in index == 0 ? [1] : nil },
    deviceState: { _ in [] },
    emit: { _, _ in
      emissions += 1
      return true
    })
  #expect(!missingCpu)
  #expect(emissions == 1)

  emissions = 0
  let invalidGeometry = emitMigrationStateFrames(
    epoch: 1,
    firstSequence: 0,
    cpuCount: 0,
    requiredDevices: 0,
    cpuState: { _ in [1] },
    deviceState: { _ in [] },
    emit: { _, _ in
      emissions += 1
      return true
    })
  #expect(!invalidGeometry)
  #expect(emissions == 0)
}

@Test func migrationStateEmissionResumesAtTheExactUnacceptedObject() throws {
  let devices: UInt64 = 0b1001
  var firstEmission: [MigrationStateFrame] = []
  let interrupted = emitMigrationStateFrames(
    epoch: 9,
    firstSequence: 0,
    cpuCount: 2,
    requiredDevices: devices,
    cpuState: { index in [UInt8(index + 30)] },
    deviceState: { index in index == 0 ? [] : [UInt8(index + 40)] },
    emit: { frame, _ in
      guard firstEmission.count < 3 else { return false }
      firstEmission.append(frame)
      return true
    })
  #expect(!interrupted)
  #expect(firstEmission.map(\.sequence) == [0, 1, 2])
  #expect(
    firstEmission.map(\.content) == [
      .cpu(index: 0, payload: [30]),
      .cpu(index: 1, payload: [31]),
      .device(index: 0, payload: []),
    ])

  var receiver = try #require(
    MigrationStateReceiver(epoch: 9, cpuCount: 2, requiredDevices: devices))
  for frame in firstEmission {
    #expect(receiver.accept(frame) { _ in true })
  }
  #expect(receiver.nextSequence == 3 && !receiver.finished)

  var stateReads: [MigrationStateFrameContent] = []
  var resumedEmission: [MigrationStateFrame] = []
  let resumed = emitMigrationStateFramesResuming(
    epoch: 9,
    firstSequence: receiver.nextSequence,
    firstObject: receiver.acceptedObjectCount,
    cpuCount: 2,
    requiredDevices: devices,
    cpuState: { index in
      stateReads.append(.cpu(index: UInt16(index), payload: []))
      return [UInt8(index + 30)]
    },
    deviceState: { index in
      stateReads.append(.device(index: UInt16(index), payload: []))
      return index == 0 ? [] : [UInt8(index + 40)]
    },
    emit: { frame, wire in
      #expect(encodeMigrationStateFrame(frame) == wire)
      resumedEmission.append(frame)
      return true
    })

  #expect(resumed)
  #expect(stateReads == [.device(index: 3, payload: [])])
  #expect(resumedEmission.map(\.sequence) == [3, 4])
  #expect(resumedEmission.map(\.content) == [.device(index: 3, payload: [43]), .finish])
  for frame in resumedEmission {
    #expect(receiver.accept(frame) { _ in true })
  }
  #expect(receiver.finished)

  // When only the terminal owner remains, the suffix is exactly that frame;
  // when it too was accepted there is nothing to retransmit.
  var terminal: [MigrationStateFrame] = []
  let finishOnly = emitMigrationStateFramesResuming(
    epoch: 9,
    firstSequence: 4,
    firstObject: 4,
    cpuCount: 2,
    requiredDevices: devices,
    cpuState: { _ in nil },
    deviceState: { _ in nil },
    emit: { frame, _ in
      terminal.append(frame)
      return true
    })
  #expect(finishOnly)
  #expect(terminal.map(\.content) == [.finish])
  let complete = emitMigrationStateFramesResuming(
    epoch: 9,
    firstSequence: 5,
    firstObject: 5,
    cpuCount: 2,
    requiredDevices: devices,
    cpuState: { _ in nil },
    deviceState: { _ in nil },
    emit: { _, _ in false })
  #expect(complete)
  let beyondEnd = emitMigrationStateFramesResuming(
    epoch: 9,
    firstSequence: 5,
    firstObject: 6,
    cpuCount: 2,
    requiredDevices: devices,
    cpuState: { _ in [0] },
    deviceState: { _ in [] },
    emit: { _, _ in true })
  #expect(!beyondEnd)
}

@Test func migrationStateResumeSkipCostDoesNotGrowWithAcceptedPrefix() throws {
  let devices: UInt64 = 0xffff_ffff_ffff_ffff
  let positions = [0, 128, 256, 384, 511]
  func measure(_ firstObject: Int) {
    let emitted = emitMigrationStateFramesResuming(
      epoch: 10,
      firstSequence: UInt64(firstObject),
      firstObject: firstObject,
      cpuCount: 512,
      requiredDevices: devices,
      cpuState: { _ in [1] },
      deviceState: { _ in [] },
      emit: { _, _ in false })
    #expect(!emitted)
  }
  for firstObject in positions { measure(firstObject) }
  var times: [UInt64] = []
  for firstObject in positions {
    let start = migrationStateNanoseconds()
    for _ in 0..<100 { measure(firstObject) }
    times.append(migrationStateNanoseconds() - start)
  }
  print("migration state resume first-object times (ns per 100): \(times)")
  let low = times.min() ?? 0
  let high = times.max() ?? 0
  #expect(high <= max(low * 3, 5_000_000))
}

@Test func migrationStateAcceptCostDoesNotGrowWithCoverageHistory() throws {
  var receiver = try #require(
    MigrationStateReceiver(epoch: 5, cpuCount: 512, requiredDevices: 0))
  var batchTimes: [UInt64] = []
  var sequence: UInt64 = 0
  var applied = 0

  for batch in 0..<8 {
    let start = migrationStateNanoseconds()
    for cpu in (batch * 64)..<((batch + 1) * 64) {
      let accepted = receiver.accept(
        stateFrame(5, sequence, .cpu(index: UInt16(cpu), payload: [1]))
      ) { _ in
        applied += 1
        return true
      }
      #expect(accepted)
      sequence += 1
    }
    batchTimes.append(migrationStateNanoseconds() - start)
  }

  #expect(applied == 512 && receiver.acceptedCpus == 512)
  let early = batchTimes[..<4].sorted()[2]
  let late = batchTimes[4...].sorted()[2]
  print("migration state CPU batch times (ns per 64 accepts): \(batchTimes)")
  #expect(late <= max(early * 2, 250_000))
}
