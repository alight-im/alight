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


private struct EpochTransitionHardware: DeepDeadlineTimerHardware {
  var counter: UInt64 = 0
  var programmed: UInt64?

  mutating func readCounter() -> UInt64 { counter }

  mutating func programDeadline(_ counter: UInt64) -> Bool {
    programmed = counter
    return true
  }

  mutating func cancelDeadline() {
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
      verificationCounter: 0)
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

}
