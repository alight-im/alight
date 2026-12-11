import TarwinTime
import TarwinTimeDeep
import XCTest

private struct EpochFixtureFailure: Error {}

/// Bind one admission table and one mailbox rendezvous over the same dense
/// CPU-index space unless a test deliberately asks for a mismatch. Every
/// allocation outlives the body, matching the pinned-storage contracts of
/// both kernel objects.
private func withEpochRendezvous<Result>(
  cpuCount: Int = 4,
  admissionCapacity: Int? = nil,
  bootCPU: Int = 0,
  _ body: (borrowing DeepMachineClockAdmission, borrowing DeepClockRefreshRendezvous) throws -> Result
) throws -> Result {
  let stateCount = cpuCount
  let states = UnsafeMutableBufferPointer<DeepClockRefreshCpuState>.allocate(capacity: stateCount)
  for index in states.indices {
    states.initializeElement(at: index, to: DeepClockRefreshCpuState())
  }
  defer {
    states.deinitialize()
    states.deallocate()
  }

  var references: [DeepClockRefreshCpuReference] = []
  references.reserveCapacity(stateCount)
  for index in states.indices {
    references.append(DeepClockRefreshCpuReference(UnsafePointer(states.baseAddress! + index)))
  }

  var admissionSlots = Array(
    repeating: DeepClockAdmissionSlot(), count: admissionCapacity ?? cpuCount)
  var scratch = Array(repeating: 0, count: cpuCount)
  return try admissionSlots.withUnsafeMutableBufferPointer { admissionStorage in
    guard let admission = unsafe DeepMachineClockAdmission(
      storage: admissionStorage, frequency: 1_000_000_000, bootCPU: bootCPU)
    else { throw EpochFixtureFailure() }
    return try references.withUnsafeBufferPointer { cpuBuffer in
      try scratch.withUnsafeMutableBufferPointer { scratchBuffer in
        guard let rendezvous = DeepClockRefreshRendezvous(
          cpus: cpuBuffer, targetScratch: scratchBuffer)
        else { throw EpochFixtureFailure() }
        return try body(admission, rendezvous)
      }
    }
  }
}

/// Produce real secondary-admission evidence on a scripted two-CPU exchange.
/// The waiting half serves the peer exactly as the peer CPU would between
/// the asking CPU's bracketed counter reads.
@available(macOS 15, *)
private func scriptedEpochProof(cpu: Int) -> DeepCounterEpochProof? {
  guard var sequencer = DeepCounterRoundSequencer() else { return nil }
  let exchange = CounterExchange()
  var now = UInt64(4_000_000)
  var served = UInt64(0)
  var looks = 0
  return deepAdmitSecondaryClockCPU(
    cpu: cpu, frequency: 1_000_000_000, exchange: exchange, sequencer: &sequencer,
    counter: { now },
    waiting: {
      looks += 1
      now &+= 1_000_000
      if let round = exchange.answer(after: served, counter: { now }, waiting: { false }) {
        served = round
      }
      return looks < 100_000
    }
  ).proof
}

private func recordScriptedAdmission(
  cpu: Int, into table: borrowing DeepMachineClockAdmission, file: StaticString = #filePath,
  line: UInt = #line
) throws {
  let proof = try XCTUnwrap(scriptedEpochProof(cpu: cpu), file: file, line: line)
  XCTAssertNil(table.record(cpu: cpu, outcome: .admitted(proof)), file: file, line: line)
}


private final class EpochTransitionRecorder {
  var events: [String] = []
}

private struct EpochTransitionHardware: DeepDeadlineTimerHardware {
  var counter: UInt64 = 0
  var programmed: UInt64?
  var recorder: EpochTransitionRecorder?

  mutating func readCounter() -> UInt64 {
    recorder?.events.append("read")
    return counter
  }

  mutating func programDeadline(_ counter: UInt64) -> Bool {
    recorder?.events.append("program(\(counter))")
    programmed = counter
    return true
  }

  mutating func cancelDeadline() {
    recorder?.events.append("cancel")
    programmed = nil
  }
}

/// Bind a small time page and lane for the high-level epoch-owned machine
/// transition forms. The fixed page and timer storage live for the body,
/// matching the kernel ownership contract.
private func withEpochClockAndLane<Result>(
  _ body: (inout DeepTimePageClock, inout DeepTimerLane, inout EpochTransitionHardware) throws -> Result
) throws -> Result {
  let bytes = UnsafeMutableRawBufferPointer.allocate(byteCount: 16_384, alignment: 16_384)
  defer { bytes.deallocate() }
  let start = DeepClockStart(
    calibration: CalibratedCounter(frequency: 1_000_000_000, evidence: .reported),
    reference: nil, originCounter: 0)
  guard let start,
    var clock = DeepTimePageClock(
      freshPage: bytes, start: start, clockResource: 7, powerResource: 9,
      verificationCounter: { 0 })
  else { throw EpochFixtureFailure() }

  var monotonicSlots = Array(repeating: TimerSlot(), count: 8)
  var bootSlots = Array(repeating: TimerSlot(), count: 8)
  var centerSlots = Array(repeating: DeepDeadlineSlot(), count: 4)
  return try monotonicSlots.withUnsafeMutableBufferPointer { monotonicStorage in
    try bootSlots.withUnsafeMutableBufferPointer { bootStorage in
      try centerSlots.withUnsafeMutableBufferPointer { centerStorage in
        guard let identities = DeepTimerLaneIdentities(
          monotonicQueue: 101, bootQueue: 202, center: 303),
          var lane = DeepTimerLane(
            monotonicStorage: monotonicStorage, bootStorage: bootStorage,
            centerStorage: centerStorage, identities: identities, wakesSystem: true)
        else { throw EpochFixtureFailure() }
        var hardware = EpochTransitionHardware()
        return try body(&clock, &lane, &hardware)
      }
    }
  }
}

/// Bind the same clock and lane with one registered UTC queue. The initial
/// UTC step gives every test real wall-clock evidence rather than a helper
/// that secretly treats unavailable UTC as zero.
private func withEpochUTCComposition<Result>(
  utcCapacity: Int = 8,
  _ body: (inout DeepTimePageClock, inout DeepTimerLane, inout DeepUTCTimerQueue,
    DeepDeadlineKey, inout EpochTransitionHardware) throws -> Result
) throws -> Result {
  try withEpochClockAndLane { clock, lane, hardware in
    guard clock.update(.stepUTC(20_000), counter: 0, authorizedBy: 7)
    else { throw EpochFixtureFailure() }
    var utcSlots = Array(repeating: TimerSlot(), count: utcCapacity)
    return try utcSlots.withUnsafeMutableBufferPointer { utcStorage in
      guard var queue = DeepUTCTimerQueue(
        storage: utcStorage, identity: 444, wakesSystem: true),
        let key = lane.registerDeadlineSource(token: 444, domain: .boot)
      else { throw EpochFixtureFailure() }
      return try body(&clock, &lane, &queue, key, &hardware)
    }
  }
}

final class DeepEpochClockRefreshTests: XCTestCase {

  func testEpochRefreshTargetsExactlyTheAdmittedCPUs() throws {
    try withEpochRendezvous(cpuCount: 5) { admission, rendezvous in
      try recordScriptedAdmission(cpu: 1, into: admission)
      try recordScriptedAdmission(cpu: 3, into: admission)
      XCTAssertNil(admission.record(cpu: 2, outcome: .outsideBracket))
      // CPU 4 has never even been measured. Neither refusal nor absence of
      // evidence may become a refresh target, while the boot CPU's epoch
      // definition and both rendezvous admissions must be targeted.
      var events: [String] = []
      let result = rendezvous.beginClockEpochRefreshAfterPublication(
        admission: admission, initiatingCpu: 0,
        publish: {
          events.append("publish")
          return true
        },
        refreshLocal: { ticket in
          events.append("local:\(ticket)")
          return true
        },
        kick: { cpu, ticket in
          events.append("kick:\(cpu):\(ticket)")
          return true
        })

      guard case .started(.pending(let ticket)) = result else {
        return XCTFail("epoch refresh must remain pending until both secondaries acknowledge")
      }
      XCTAssertEqual(events, ["publish", "local:\(ticket)", "kick:1:\(ticket)", "kick:3:\(ticket)"])
      XCTAssertEqual(rendezvous.requestedRefresh(on: 1), ticket)
      XCTAssertEqual(rendezvous.requestedRefresh(on: 3), ticket)
      XCTAssertNil(rendezvous.requestedRefresh(on: 2))
      XCTAssertNil(rendezvous.requestedRefresh(on: 4))

      XCTAssertTrue(rendezvous.acknowledgeRefresh(on: 1, ticket: ticket))
      XCTAssertEqual(rendezvous.completion(), .pending(ticket))
      XCTAssertTrue(rendezvous.acknowledgeRefresh(on: 3, ticket: ticket))
      XCTAssertEqual(rendezvous.completion(), .complete(ticket))
      XCTAssertEqual(rendezvous.completion(), .idle)
    }
  }

  func testWithheldAdmittedCPUIsNotTargetedButRemainsEpochMember() throws {
    try withEpochRendezvous(cpuCount: 4) { admission, rendezvous in
      try recordScriptedAdmission(cpu: 1, into: admission)
      try recordScriptedAdmission(cpu: 3, into: admission)
      let proof = try XCTUnwrap(admission.proof(forCPU: 1))
      XCTAssertEqual(admission.withholdRefreshParticipant(cpu: 1), .withheld)

      var kicked: [Int] = []
      let result = rendezvous.beginClockEpochRefreshAfterPublication(
        admission: admission, initiatingCpu: 0,
        publish: { true }, refreshLocal: { _ in true },
        kick: { cpu, _ in
          kicked.append(cpu)
          return true
        })
      guard case .started(.pending(let ticket)) = result else {
        return XCTFail("only the participating remote CPU may keep the refresh pending")
      }
      XCTAssertEqual(kicked, [3])
      XCTAssertNil(rendezvous.requestedRefresh(on: 1))
      XCTAssertEqual(rendezvous.requestedRefresh(on: 3), ticket)
      // The offline CPU's membership proof survives; it is participation in
      // future repairs, not epoch membership, that was withdrawn.
      XCTAssertEqual(admission.proof(forCPU: 1), proof)
      XCTAssertEqual(admission.refreshParticipation(forCPU: 1), .withheld)

      XCTAssertTrue(rendezvous.acknowledgeRefresh(on: 3, ticket: ticket))
      XCTAssertEqual(rendezvous.completion(), .complete(ticket))
    }
  }

  func testWithheldInitiatorCannotPublishOrRequestATransition() throws {
    try withEpochRendezvous(cpuCount: 3) { admission, rendezvous in
      try recordScriptedAdmission(cpu: 1, into: admission)
      XCTAssertEqual(admission.withholdRefreshParticipant(cpu: 1), .withheld)
      var published = false
      let result = rendezvous.beginClockEpochRefreshAfterPublication(
        admission: admission, initiatingCpu: 1,
        publish: {
          published = true
          return true
        },
        refreshLocal: { _ in true },
        kick: { _, _ in true })
      XCTAssertEqual(result, .initiatingCPUUnavailable)
      XCTAssertFalse(published)
      XCTAssertNil(rendezvous.requestedRefresh(on: 0))
      XCTAssertNil(rendezvous.requestedRefresh(on: 1))
      XCTAssertEqual(rendezvous.completion(), .idle)

      let irreversible = rendezvous.beginIrreversibleClockEpochRefreshAfterPublication(
        admission: admission, initiatingCpu: 1,
        publish: {
          published = true
          return true
        },
        refreshLocal: { _ in },
        kick: { _, _ in true })
      XCTAssertEqual(irreversible, .initiatingCPUUnavailable)
      XCTAssertFalse(published)
      XCTAssertEqual(rendezvous.completion(), .idle)
    }
  }

  func testWithholdingDoesNotRewriteAnAlreadyCapturedGeneration() throws {
    try withEpochRendezvous(cpuCount: 3) { admission, rendezvous in
      try recordScriptedAdmission(cpu: 1, into: admission)
      let first = rendezvous.beginClockEpochRefreshAfterPublication(
        admission: admission, initiatingCpu: 0,
        publish: { true }, refreshLocal: { _ in true }, kick: { _, _ in true })
      guard case .started(.pending(let ticket)) = first else {
        return XCTFail("the first refresh must be pending on CPU 1")
      }

      // Withdrawing future participation is prospective only. CPU 1 belonged
      // to this generation when it was captured, so completion still requires
      // exactly its acknowledgment rather than silently editing the machine
      // evidence after publication.
      XCTAssertEqual(admission.withholdRefreshParticipant(cpu: 1), .withheld)
      XCTAssertEqual(rendezvous.completion(), .pending(ticket))
      XCTAssertTrue(rendezvous.acknowledgeRefresh(on: 1, ticket: ticket))
      XCTAssertEqual(rendezvous.completion(), .complete(ticket))

      var kicked: [Int] = []
      let second = rendezvous.beginClockEpochRefreshAfterPublication(
        admission: admission, initiatingCpu: 0,
        publish: { true }, refreshLocal: { _ in true },
        kick: { cpu, _ in
          kicked.append(cpu)
          return true
        })
      guard case .started(.complete) = second else {
        return XCTFail("with only the boot CPU participating the next refresh must complete locally")
      }
      XCTAssertEqual(kicked, [])
    }
  }

  func testRefreshedCPUReadmissionRepairsLaneBeforeFutureTargeting() throws {
    try withEpochRendezvous(cpuCount: 3) { admission, rendezvous in
      try withEpochClockAndLane { clock, lane, hardware in
        try recordScriptedAdmission(cpu: 1, into: admission)
        XCTAssertEqual(admission.withholdRefreshParticipant(cpu: 1), .withheld)

        var maskEvents: [String] = []
        let outcome = deepAdmitRefreshedClockCPUInterrupts(
          cpu: 1, into: admission, clock: clock, lane: &lane, hardware: &hardware,
          mask: {
            maskEvents.append("mask")
            return 1
          },
          restore: { ticket in
            maskEvents.append("restore:\(ticket)")
          })
        guard case .admitted(let evidence) = outcome else {
          return XCTFail("a proven refreshed CPU must rejoin refresh participation")
        }
        XCTAssertFalse(evidence.previouslyParticipating)
        XCTAssertTrue(evidence.refresh.publicationsCurrent)
        XCTAssertEqual(maskEvents, ["mask", "restore:1"])
        XCTAssertEqual(admission.refreshParticipation(forCPU: 1), .participating)

        var kicked: [Int] = []
        let refresh = rendezvous.beginClockEpochRefreshAfterPublication(
          admission: admission, initiatingCpu: 0,
          publish: { true }, refreshLocal: { _ in true },
          kick: { cpu, _ in
            kicked.append(cpu)
            return true
          })
        guard case .started(.pending) = refresh else {
          return XCTFail("the readmitted CPU must once again be a refresh target")
        }
        XCTAssertEqual(kicked, [1])
      }
    }
  }

  func testRefreshedCPUReadmissionRefusesUnprovenOrOutOfRangeCPUBeforeMutation() throws {
    try withEpochRendezvous(cpuCount: 2) { admission, _ in
      try withEpochClockAndLane { clock, lane, hardware in
        XCTAssertEqual(
          deepAdmitRefreshedClockCPU(
            cpu: 1, into: admission, clock: clock, lane: &lane, hardware: &hardware),
          .unproven)
        XCTAssertEqual(
          deepAdmitRefreshedClockCPU(
            cpu: 2, into: admission, clock: clock, lane: &lane, hardware: &hardware),
          .cpuOutOfRange)
        XCTAssertEqual(admission.refreshParticipation(forCPU: 1), .unproven)
      }
    }
  }

  func testMachineEpochStepRefusesWithheldInitiatorBeforePublication() throws {
    try withEpochRendezvous(cpuCount: 2) { admission, rendezvous in
      try withEpochClockAndLane { clock, lane, hardware in
        XCTAssertEqual(admission.withholdRefreshParticipant(cpu: 0), .withheld)
        var kicked = false
        let result = deepStepUTCAndRefreshMachineEpoch(
          to: 10_000, clock: &clock, lane: &lane, hardware: &hardware, authorizedBy: 7,
          admission: admission, rendezvous: rendezvous, initiatingCpu: 0,
          kick: { _, _ in
            kicked = true
            return true
          })
        XCTAssertEqual(result, .initiatingCPUUnavailable)
        XCTAssertFalse(kicked)
        XCTAssertNil(clock.read(counter: { 0 })?.utc)
        XCTAssertEqual(rendezvous.completion(), .idle)
      }
    }
  }

  func testMismatchedAdmissionAndMailboxSpacesMutateNothing() throws {
    try withEpochRendezvous(cpuCount: 4, admissionCapacity: 5) { admission, rendezvous in
      var published = false
      let result = rendezvous.beginClockEpochRefreshAfterPublication(
        admission: admission, initiatingCpu: 0,
        publish: {
          published = true
          return true
        },
        refreshLocal: { _ in true },
        kick: { _, _ in true })
      XCTAssertEqual(result, .admissionMailboxMismatch)
      XCTAssertFalse(published)
      for cpu in 0..<4 {
        XCTAssertNil(rendezvous.requestedRefresh(on: cpu))
      }
      XCTAssertEqual(rendezvous.completion(), .idle)
    }
  }

  func testUnprovenInitiatingCPUMutateNothing() throws {
    try withEpochRendezvous(cpuCount: 4) { admission, rendezvous in
      var published = false
      let result = rendezvous.beginClockEpochRefreshAfterPublication(
        admission: admission, initiatingCpu: 1,
        publish: {
          published = true
          return true
        },
        refreshLocal: { _ in true },
        kick: { _, _ in true })
      XCTAssertEqual(result, .initiatingCPUUnproven)
      XCTAssertFalse(published)
      XCTAssertNil(rendezvous.requestedRefresh(on: 0))
      XCTAssertEqual(rendezvous.completion(), .idle)
    }
  }

  func testRejectedEpochPublicationLeavesNoPhantomGeneration() throws {
    try withEpochRendezvous(cpuCount: 2) { admission, rendezvous in
      let rejected = rendezvous.beginClockEpochRefreshAfterPublication(
        admission: admission, initiatingCpu: 0,
        publish: { false },
        refreshLocal: { _ in true },
        kick: { _, _ in true })
      XCTAssertEqual(rejected, .started(.rejected))
      XCTAssertNil(rendezvous.requestedRefresh(on: 0))
      XCTAssertEqual(rendezvous.completion(), .idle)

      let accepted = rendezvous.beginClockEpochRefreshAfterPublication(
        admission: admission, initiatingCpu: 0,
        publish: { true },
        refreshLocal: { _ in true },
        kick: { _, _ in true })
      // The failed publication consumes no visible generation but does consume
      // reservation evidence, so the first real refresh is the next odd ticket.
      XCTAssertEqual(accepted, .started(.complete(3)))
    }
  }

  func testBusyEpochRefreshCannotOverwriteTheActiveGenerationTargets() throws {
    try withEpochRendezvous(cpuCount: 3) { admission, rendezvous in
      try recordScriptedAdmission(cpu: 1, into: admission)
      let first = rendezvous.beginClockEpochRefreshAfterPublication(
        admission: admission, initiatingCpu: 0,
        publish: { true }, refreshLocal: { _ in true }, kick: { _, _ in true })
      guard case .started(.pending(let firstTicket)) = first else {
        return XCTFail("the first epoch refresh must be pending on CPU 1")
      }

      // Even if a CPU-online admission is incorrectly allowed to interleave,
      // a busy start must reserve nothing and must not overwrite the captured
      // target list the active generation still polls. CPU 2 was not part of
      // the first generation and must never become completion evidence for it.
      try recordScriptedAdmission(cpu: 2, into: admission)
      let busy = rendezvous.beginClockEpochRefreshAfterPublication(
        admission: admission, initiatingCpu: 0,
        publish: { true }, refreshLocal: { _ in true }, kick: { _, _ in true })
      XCTAssertEqual(busy, .started(.busy))
      XCTAssertNil(rendezvous.requestedRefresh(on: 2))
      XCTAssertTrue(rendezvous.acknowledgeRefresh(on: 1, ticket: firstTicket))
      XCTAssertEqual(rendezvous.completion(), .complete(firstTicket))
    }
  }

  func testIrreversibleEpochRefreshRetriesExactAdmittedDelivery() throws {
    try withEpochRendezvous(cpuCount: 3) { admission, rendezvous in
      try recordScriptedAdmission(cpu: 1, into: admission)
      XCTAssertNil(admission.record(cpu: 2, outcome: .noAnswer))

      var kickAttempts: [Int] = []
      let result = rendezvous.beginIrreversibleClockEpochRefreshAfterPublication(
        admission: admission, initiatingCpu: 0,
        publish: { true },
        refreshLocal: { _ in },
        kick: { cpu, _ in
          kickAttempts.append(cpu)
          return false
        })
      guard case .started(let start) = result,
        case .deliveryRefused(let ticket, let refusedCPU) = start
      else {
        return XCTFail("the one admitted remote CPU must be the explicit refused delivery")
      }
      XCTAssertEqual(refusedCPU, 1)
      XCTAssertEqual(kickAttempts, [1])
      XCTAssertEqual(rendezvous.requestedRefresh(on: 1), ticket)
      XCTAssertNil(rendezvous.requestedRefresh(on: 2))

      // Retrying arranges the same exact generation rather than republishing
      // the irreversible clock mutation under another ticket.
      XCTAssertEqual(rendezvous.retryDelivery(kick: { _, requested in
        XCTAssertEqual(requested, ticket)
        return true
      }), .pending(ticket))
      XCTAssertTrue(rendezvous.acknowledgeRefresh(on: 1, ticket: ticket))
      XCTAssertEqual(rendezvous.completion(), .complete(ticket))
    }
  }

  func testMachineEpochUTCStepTargetsAdmissionEvidenceAndPublishesOnce() throws {
    try withEpochRendezvous(cpuCount: 4) { admission, rendezvous in
      try withEpochClockAndLane { clock, lane, hardware in
        try recordScriptedAdmission(cpu: 1, into: admission)
        try recordScriptedAdmission(cpu: 3, into: admission)
        XCTAssertNil(admission.record(cpu: 2, outcome: .outsideBracket))
        var kicked: [Int] = []
        let result = deepStepUTCAndRefreshMachineEpoch(
          to: 10_000, clock: &clock, lane: &lane, hardware: &hardware, authorizedBy: 7,
          admission: admission, rendezvous: rendezvous, initiatingCpu: 0,
          kick: { cpu, ticket in
            kicked.append(cpu)
            return rendezvous.acknowledgeRefresh(on: cpu, ticket: ticket)
          })

        guard case .complete(let ticket, let local) = result else {
          return XCTFail("synchronously acknowledged admitted CPUs must complete the machine step")
        }
        XCTAssertEqual(kicked, [1, 3])
        XCTAssertTrue(local.publicationsCurrent)
        XCTAssertEqual(clock.read(counter: { 0 })?.utc, 10_000)
        XCTAssertNil(rendezvous.requestedRefresh(on: 2))
        XCTAssertEqual(rendezvous.completion(), .idle)
        XCTAssertEqual(ticket & 1, 1)
      }
    }
  }

  func testMachineEpochStepRefusesAnUnprovenInitiatorBeforePublication() throws {
    try withEpochRendezvous(cpuCount: 2) { admission, rendezvous in
      try withEpochClockAndLane { clock, lane, hardware in
        var kicked = false
        let result = deepStepUTCAndRefreshMachineEpoch(
          to: 10_000, clock: &clock, lane: &lane, hardware: &hardware, authorizedBy: 7,
          admission: admission, rendezvous: rendezvous, initiatingCpu: 1,
          kick: { _, _ in
            kicked = true
            return true
          })
        XCTAssertEqual(result, .initiatingCPUUnproven)
        XCTAssertFalse(kicked)
        XCTAssertNil(clock.read(counter: { 0 })?.utc)
        XCTAssertNil(rendezvous.requestedRefresh(on: 0))
      }
    }
  }

  /// The typed machine transition is not merely the lane form plus a remote
  /// ticket: the initiating CPU's UTC projection is republished inside the
  /// same machine publication before its comparator repair. A deadline 100 ns
  /// in the future before the step is exactly 50 ns in the future after UTC
  /// moves halfway toward it.
  func testTypedUTCMachineEpochStepRepairsInitiatingProjection() throws {
    try withEpochRendezvous(cpuCount: 2) { admission, rendezvous in
      try withEpochUTCComposition { clock, lane, queue, key, hardware in
        let snapshot = clock.withKernelClocks(counter: 0) { clocks, _ in clocks }
        let clocks = try XCTUnwrap(snapshot)
        _ = try XCTUnwrap(
          queue.arm(deadlineUTC: 20_100, clock: clocks, counter: 0,
            tolerance: .strict, cookie: 501))
        XCTAssertTrue(queue.publish(into: &lane, key: key, clock: clocks, counter: 0))

        let result = queue.stepUTCAndRefreshMachineEpoch(
          to: 20_050, clock: &clock, into: &lane, key: key,
          hardware: &hardware, authorizedBy: 7,
          admission: admission, rendezvous: rendezvous, initiatingCpu: 0,
          kick: { _, _ in true })
        guard case .complete(_, let local) = result else {
          return XCTFail("the boot-only machine step must complete locally: \(result)")
        }
        XCTAssertTrue(local.publicationsCurrent)
        XCTAssertEqual(
          local.comparator, .armed(counter: 50, changed: true, uncertain: false))
        XCTAssertEqual(hardware.programmed, 50)
        XCTAssertEqual(clock.read(counter: { 0 })?.utc, 20_050)
      }
    }
  }

  /// Explicit-target boot composition uses the same typed projection rather
  /// than a hand-written republication closure. The malformed list without
  /// the initiator is refused before publication; the valid list repairs the
  /// initiating lane exactly as the epoch-owned form does.
  func testTypedUTCExplicitTargetMachineStepUsesTheSameProjection() throws {
    try withEpochUTCComposition { clock, lane, queue, key, hardware in
      let snapshot = clock.withKernelClocks(counter: 0) { clocks, _ in clocks }
      let clocks = try XCTUnwrap(snapshot)
      _ = try XCTUnwrap(
        queue.arm(deadlineUTC: 20_100, clock: clocks, counter: 0,
          tolerance: .strict, cookie: 502))
      XCTAssertTrue(queue.publish(into: &lane, key: key, clock: clocks, counter: 0))

      let states = UnsafeMutableBufferPointer<DeepClockRefreshCpuState>.allocate(capacity: 1)
      states.initializeElement(at: 0, to: DeepClockRefreshCpuState())
      defer {
        states.deinitialize()
        states.deallocate()
      }
      let reference = DeepClockRefreshCpuReference(UnsafePointer(states.baseAddress!))
      var scratch = Array(repeating: 0, count: 1)
      try [reference].withUnsafeBufferPointer { cpuBuffer in
        try scratch.withUnsafeMutableBufferPointer { scratchBuffer in
          guard let rendezvous = DeepClockRefreshRendezvous(
            cpus: cpuBuffer, targetScratch: scratchBuffer)
          else { throw EpochFixtureFailure() }
          var missing = [1]
          missing.withUnsafeBufferPointer { targetBuffer in
            XCTAssertEqual(
              queue.stepUTCAndRefreshMachine(
                to: 20_025, clock: &clock, into: &lane, key: key,
                hardware: &hardware, authorizedBy: 7, rendezvous: rendezvous,
                initiatingCpu: 0, targets: targetBuffer, kick: { _, _ in true }),
              .invalid)
          }
          XCTAssertEqual(clock.read(counter: { 0 })?.utc, 20_000)

          var targets = [0]
          let result = targets.withUnsafeBufferPointer { targetBuffer in
            queue.stepUTCAndRefreshMachine(
              to: 20_025, clock: &clock, into: &lane, key: key,
              hardware: &hardware, authorizedBy: 7, rendezvous: rendezvous,
              initiatingCpu: 0, targets: targetBuffer, kick: { _, _ in true })
          }
          guard case .complete(_, let local) = result else {
            return XCTFail("the one-CPU explicit step must complete locally: \(result)")
          }
          XCTAssertEqual(
            local.comparator, .armed(counter: 75, changed: true, uncertain: false))
          XCTAssertEqual(hardware.programmed, 75)
        }
      }
    }
  }

  /// Machine initiation has the same interrupt-order contract as the lane
  /// form: masking precedes the first counter read and restoration follows
  /// the corrected comparator program.
  func testTypedUTCMachineEpochInterruptStepRestoresAfterProgramming() throws {
    try withEpochRendezvous(cpuCount: 2) { admission, rendezvous in
      try withEpochUTCComposition { clock, lane, queue, key, hardware in
        let recorder = EpochTransitionRecorder()
        hardware.recorder = recorder
        let snapshot = clock.withKernelClocks(counter: 0) { clocks, _ in clocks }
        let clocks = try XCTUnwrap(snapshot)
        _ = try XCTUnwrap(
          queue.arm(deadlineUTC: 20_100, clock: clocks, counter: 0,
            tolerance: .strict, cookie: 503))

        let result = queue.stepUTCAndRefreshMachineEpochInterrupts(
          to: 20_050, clock: &clock, into: &lane, key: key,
          hardware: &hardware, authorizedBy: 7,
          admission: admission, rendezvous: rendezvous, initiatingCpu: 0,
          kick: { _, _ in true },
          mask: {
            recorder.events.append("mask")
            return 91
          },
          restore: { ticket in
            recorder.events.append("restore(\(ticket))")
          })
        guard case .complete = result else {
          return XCTFail("typed interrupt machine step was rejected: \(result)")
        }
        XCTAssertEqual(recorder.events.first, "mask")
        XCTAssertEqual(recorder.events.last, "restore(91)")
        XCTAssertTrue(recorder.events.contains("program(50)"))
      }
    }
  }

  /// A machine resume uses the typed UTC projection in the new counter epoch.
  /// The wall-clock deadline that passed during a 1,000 ns sleep becomes
  /// fire-now comparator evidence rather than preserving the pre-sleep 100 ns
  /// program merely because the center registration itself survived.
  func testTypedUTCMachineEpochResumeRepairsSleepExpiredProjection() throws {
    try withEpochRendezvous(cpuCount: 2) { admission, rendezvous in
      try withEpochUTCComposition { clock, lane, queue, key, hardware in
        let snapshot = clock.withKernelClocks(counter: 0) { clocks, _ in clocks }
        let clocks = try XCTUnwrap(snapshot)
        _ = try XCTUnwrap(
          queue.arm(deadlineUTC: 20_100, clock: clocks, counter: 0,
            tolerance: .strict, cookie: 504))
        XCTAssertTrue(queue.publish(into: &lane, key: key, clock: clocks, counter: 0))
        _ = try XCTUnwrap(
          queue.refreshLaneAfterClockPublication(
            clock: clock, into: &lane, key: key, hardware: &hardware))
        XCTAssertEqual(hardware.programmed, 100)

        let suspended = deepSuspendClockAndDisarmMachineEpoch(
          clock: &clock, lane: &lane, hardware: &hardware, authorizedBy: 9,
          admission: admission, rendezvous: rendezvous, initiatingCpu: 0,
          kick: { _, _ in true })
        guard case .complete = suspended else {
          return XCTFail("boot-only machine suspend must complete: \(suspended)")
        }
        hardware.counter = 200

        let result = queue.resumeClockAndRefreshMachineEpoch(
          sleptNS: 1_000, clock: &clock, into: &lane, key: key,
          hardware: &hardware, authorizedBy: 9,
          admission: admission, rendezvous: rendezvous, initiatingCpu: 0,
          kick: { _, _ in true })
        guard case .complete(_, let local) = result else {
          return XCTFail("boot-only machine resume must complete locally: \(result)")
        }
        XCTAssertTrue(local.publicationsCurrent)
        XCTAssertEqual(local.comparator, .fireNow)
      }
    }
  }

}
