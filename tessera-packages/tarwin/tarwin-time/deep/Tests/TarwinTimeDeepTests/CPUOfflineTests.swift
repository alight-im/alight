import TarwinTime
import TarwinTimeDeep
import XCTest

struct OfflineHardware: DeepDeadlineTimerHardware {
  var counter: UInt64 = 0
  var programmed: UInt64?
  var programs = 0
  var cancels = 0
  var events: [String] = []

  mutating func readCounter() -> UInt64 {
    events.append("read")
    return counter
  }

  mutating func programDeadline(_ counter: UInt64) -> Bool {
    events.append("program(\(counter))")
    programmed = counter
    programs += 1
    return true
  }

  mutating func cancelDeadline() {
    events.append("cancel")
    programmed = nil
    cancels += 1
  }
}

struct OfflineFixtureFailure: Error {}

/// Produce real secondary-admission evidence with the peer serving its
/// rounds from inside the asker's waiting, exactly as it would on its own
/// CPU between the asker's bracketed counter reads.
@available(macOS 15, *)
func offlineScriptedProof(cpu: Int, frequency: UInt64 = 1_000_000_000) -> DeepCounterEpochProof? {
  guard var sequencer = DeepCounterRoundSequencer() else { return nil }
  let exchange = CounterExchange()
  var now = UInt64(4_000_000)
  var served = UInt64(0)
  var looks = 0
  return deepAdmitSecondaryClockCPU(
    cpu: cpu, frequency: frequency, exchange: exchange, sequencer: &sequencer,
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

func recordOfflineAdmission(
  cpu: Int, frequency: UInt64 = 1_000_000_000, into table: borrowing DeepMachineClockAdmission,
  file: StaticString = #filePath, line: UInt = #line
) throws {
  let proof = try XCTUnwrap(offlineScriptedProof(cpu: cpu, frequency: frequency), file: file, line: line)
  XCTAssertNil(table.record(cpu: cpu, outcome: .admitted(proof)), file: file, line: line)
}

func allocateMigrationEntries(
  _ count: Int, _ body: (UnsafeMutableBufferPointer<DeepTimerMigrationEntry>) throws -> Void
) rethrows {
  let entries = UnsafeMutableBufferPointer<DeepTimerMigrationEntry>.allocate(capacity: count)
  defer { entries.deallocate() }
  try body(entries)
}

func allocateUTCMigrationEntries(
  _ count: Int, _ body: (UnsafeMutableBufferPointer<DeepUTCTimerMigrationEntry>) throws -> Void
) rethrows {
  let entries = UnsafeMutableBufferPointer<DeepUTCTimerMigrationEntry>.allocate(capacity: count)
  defer { entries.deallocate() }
  try body(entries)
}

func allocateCPUTimerMigrationEntries(
  _ count: Int, _ body: (UnsafeMutableBufferPointer<DeepCPUTimerMigrationEntry>) throws -> Void
) rethrows {
  let entries = UnsafeMutableBufferPointer<DeepCPUTimerMigrationEntry>.allocate(capacity: count)
  defer { entries.deallocate() }
  try body(entries)
}

/// Reference-type ownership keeps a noncopyable UTC queue usable inside the
/// nonescaping CPU-offline hooks while the caller's backing storage remains
/// pinned by the surrounding buffer scope.
final class CPUOfflineUTCQueueBox {
  var queue: DeepUTCTimerQueue

  init?(storage: UnsafeMutableBufferPointer<TimerSlot>, identity: UInt64, wakesSystem: Bool = true) {
    guard let bound = unsafe DeepUTCTimerQueue(
      storage: storage, identity: identity, wakesSystem: wakesSystem)
    else { return nil }
    queue = consume bound
  }
}

/// Reference-type ownership for a noncopyable ThreadCpu queue used inside
/// the nonescaping CPU-offline hooks.
final class CPUOfflineThreadQueueBox {
  var queue: DeepThreadCPUTimerQueue

  init?(storage: UnsafeMutableBufferPointer<TimerSlot>, identity: UInt64, thread: UInt64) {
    guard let bound = unsafe DeepThreadCPUTimerQueue(
      storage: storage, identity: identity, thread: thread)
    else { return nil }
    queue = consume bound
  }
}

/// Reference-type ownership for a noncopyable ProcessCpu queue used inside
/// the nonescaping CPU-offline hooks.
final class CPUOfflineProcessQueueBox {
  var queue: DeepProcessCPUTimerQueue

  init?(storage: UnsafeMutableBufferPointer<TimerSlot>, identity: UInt64, process: UInt64) {
    guard let bound = unsafe DeepProcessCPUTimerQueue(
      storage: storage, identity: identity, process: process)
    else { return nil }
    queue = consume bound
  }
}

/// Reference-type ownership for an external system-clock queue whose owner
/// uses the typed CPU-offline adapter.
final class CPUOfflineSystemQueueBox {
  var queue: OneShotTimers

  init?(
    storage: UnsafeMutableBufferPointer<TimerSlot>, identity: UInt64,
    domain: TimerDomain, wakesSystem: Bool = true
  ) {
    guard let bound = unsafe OneShotTimers(
      storage: storage, identity: identity, domain: domain,
      wakesSystem: wakesSystem)
    else { return nil }
    queue = consume bound
  }
}

/// Bind one time page, one machine admission table and two distinct lanes in
/// caller-pinned storage. The helper's nesting is the lifetime contract the
/// kernel objects state: every backing store outlives the test body.
func withOfflineMachine<Result>(
  sourceCapacity: Int = 8, destinationCapacity: Int = 8,
  destinationWakesSystem: Bool = true, machineFrequency: UInt64 = 1_000_000_000,
  _ body: (
    inout DeepTimePageClock, inout DeepTimerLane, inout DeepTimerLane,
    borrowing DeepMachineClockAdmission, inout OfflineHardware, inout OfflineHardware
  ) throws -> Result
) throws -> Result {
  let page = UnsafeMutableRawBufferPointer.allocate(byteCount: 16_384, alignment: 16_384)
  defer { page.deallocate() }
  let start = DeepClockStart(
    calibration: CalibratedCounter(frequency: machineFrequency, evidence: .reported),
    reference: nil, originCounter: 0)
  guard let start,
    var clock = DeepTimePageClock(
      freshPage: page, start: start, clockResource: 7, powerResource: 9,
      verificationCounter: { 0 })
  else { throw OfflineFixtureFailure() }

  var admissionSlots = Array(repeating: DeepClockAdmissionSlot(), count: 4)
  var sourceMonotonic = Array(repeating: TimerSlot(), count: sourceCapacity)
  var sourceBoot = Array(repeating: TimerSlot(), count: sourceCapacity)
  var sourceCenter = Array(repeating: DeepDeadlineSlot(), count: 8)
  var destinationMonotonic = Array(repeating: TimerSlot(), count: destinationCapacity)
  var destinationBoot = Array(repeating: TimerSlot(), count: destinationCapacity)
  var destinationCenter = Array(repeating: DeepDeadlineSlot(), count: 8)

  return try admissionSlots.withUnsafeMutableBufferPointer { admissionStorage in
    guard let admission = unsafe DeepMachineClockAdmission(
      storage: admissionStorage, frequency: machineFrequency, bootCPU: 0)
    else { throw OfflineFixtureFailure() }
    try recordOfflineAdmission(cpu: 1, frequency: machineFrequency, into: admission)
    return try sourceMonotonic.withUnsafeMutableBufferPointer { sourceMonotonicStorage in
      try sourceBoot.withUnsafeMutableBufferPointer { sourceBootStorage in
        try sourceCenter.withUnsafeMutableBufferPointer { sourceCenterStorage in
          try destinationMonotonic.withUnsafeMutableBufferPointer { destinationMonotonicStorage in
            try destinationBoot.withUnsafeMutableBufferPointer { destinationBootStorage in
              try destinationCenter.withUnsafeMutableBufferPointer { destinationCenterStorage in
                guard let sourceIdentities = DeepTimerLaneIdentities(
                  monotonicQueue: 11, bootQueue: 22, center: 33),
                  let destinationIdentities = DeepTimerLaneIdentities(
                    monotonicQueue: 44, bootQueue: 55, center: 66),
                  var source = unsafe DeepTimerLane(
                    monotonicStorage: sourceMonotonicStorage,
                    bootStorage: sourceBootStorage,
                    centerStorage: sourceCenterStorage,
                    identities: sourceIdentities, wakesSystem: true),
                  var destination = unsafe DeepTimerLane(
                    monotonicStorage: destinationMonotonicStorage,
                    bootStorage: destinationBootStorage,
                    centerStorage: destinationCenterStorage,
                    identities: destinationIdentities,
                    wakesSystem: destinationWakesSystem)
                else { throw OfflineFixtureFailure() }
                var sourceHardware = OfflineHardware()
                var destinationHardware = OfflineHardware()
                return try body(
                  &clock, &source, &destination, admission,
                  &sourceHardware, &destinationHardware)
              }
            }
          }
        }
      }
    }
  }
}

func kernelClocks(
  from clock: borrowing DeepTimePageClock, file: StaticString = #filePath, line: UInt = #line
) throws -> SystemClocks {
  try XCTUnwrap(clock.withKernelClocks(counter: 0) { clocks, _ in clocks }, file: file, line: line)
}

func quiesceProof(
  cpu: Int, admission: borrowing DeepMachineClockAdmission,
  lane: inout DeepTimerLane, hardware: inout OfflineHardware,
  file: StaticString = #filePath, line: UInt = #line
) throws -> DeepTimerLaneOfflineQuiesceProof {
  let outcome = deepQuiesceTimerLaneForCPUOffline(
    cpu: cpu, admission: admission, lane: &lane, hardware: &hardware)
  guard case .quiesced(let proof) = outcome else {
    XCTFail("valid source CPU must quiesce, got \(outcome)", file: file, line: line)
    throw OfflineFixtureFailure()
  }
  return proof
}

final class DeepCPUOfflineTests: XCTestCase {

  func testCompleteEvacuationMovesExactTimersBeforeWithholdingSource() throws {
    try withOfflineMachine { clock, source, destination, admission, sourceHardware, destinationHardware in
      let clocks = try kernelClocks(from: clock)
      let monotonicKey = try XCTUnwrap(source.arm(
        on: .monotonic, deadline: 200, clock: clocks, counter: 0,
        tolerance: .strict, cookie: 101))
      let bootKey = try XCTUnwrap(source.arm(
        on: .boot, deadline: 150, clock: clocks, counter: 0,
        tolerance: .strict, cookie: 202, wakeSource: true))
      XCTAssertEqual(
        source.replanComparator(clock: clocks, hardware: &sourceHardware),
        .armed(counter: 150, changed: true, uncertain: false))

      let proof = try quiesceProof(
        cpu: 0, admission: admission, lane: &source, hardware: &sourceHardware)
      XCTAssertTrue(proof.comparatorDisarmed)
      XCTAssertEqual(sourceHardware.programmed, nil)
      XCTAssertEqual(sourceHardware.cancels, 1)

      allocateMigrationEntries(2) { entries in
        let outcome = unsafe deepEvacuateOfflineTimerLane(
          proof: proof, source: &source, destination: &destination,
          admission: admission, destinationCPU: 1, clock: clock,
          destinationHardware: &destinationHardware, output: entries)
        guard case .complete(let evidence) = outcome else {
          return XCTFail("complete valid evacuation was refused: \(outcome)")
        }
        XCTAssertEqual(evidence.moved, 2)
        XCTAssertTrue(evidence.sourceComparatorDisarmed)
        XCTAssertEqual(
          evidence.destinationComparator,
          .armed(counter: 150, changed: true, uncertain: false))
        XCTAssertEqual(evidence.withholding, .withheld)

        XCTAssertEqual(source.timerCount, 0)
        XCTAssertEqual(destination.timerCount, 2)
        XCTAssertEqual(admission.refreshParticipation(forCPU: 0), .withheld)
        XCTAssertEqual(admission.refreshParticipation(forCPU: 1), .participating)
        XCTAssertEqual(destinationHardware.programmed, 150)

        let moved = [entries[0], entries[1]]
        XCTAssertEqual(Set(moved.map(\.cookie)), [101, 202])
        for entry in moved {
          switch entry.cookie {
          case 101:
            XCTAssertEqual(entry.domain, .monotonic)
            XCTAssertEqual(entry.source, monotonicKey)
          case 202:
            XCTAssertEqual(entry.domain, .boot)
            XCTAssertEqual(entry.source, bootKey)
            XCTAssertTrue(destination.isWakeSource(entry.destination))
          default:
            XCTFail("unexpected migration cookie \(entry.cookie)")
          }
          XCTAssertNotEqual(entry.source, entry.destination)
        }
      }
    }
  }

  func testSmallOutputIsExactPreflightAndMutatesNothing() throws {
    try withOfflineMachine { clock, source, destination, admission, sourceHardware, destinationHardware in
      let clocks = try kernelClocks(from: clock)
      _ = try XCTUnwrap(source.arm(
        on: .monotonic, deadline: 200, clock: clocks, counter: 0,
        tolerance: .strict, cookie: 101))
      _ = try XCTUnwrap(source.arm(
        on: .boot, deadline: 150, clock: clocks, counter: 0,
        tolerance: .strict, cookie: 202))
      let proof = try quiesceProof(
        cpu: 0, admission: admission, lane: &source, hardware: &sourceHardware)

      allocateMigrationEntries(1) { entries in
        let outcome = unsafe deepEvacuateOfflineTimerLane(
          proof: proof, source: &source, destination: &destination,
          admission: admission, destinationCPU: 1, clock: clock,
          destinationHardware: &destinationHardware, output: entries)
        XCTAssertEqual(outcome, .outputTooSmall(required: 2, available: 1))
      }
      XCTAssertEqual(source.timerCount, 2)
      XCTAssertEqual(destination.timerCount, 0)
      XCTAssertEqual(admission.refreshParticipation(forCPU: 0), .participating)
      XCTAssertEqual(destinationHardware.programmed, nil)
    }
  }

  func testWakeIncapableDestinationIsRefusedBeforeDestructiveExport() throws {
    try withOfflineMachine(destinationWakesSystem: false) {
      clock, source, destination, admission, sourceHardware, destinationHardware in
      let clocks = try kernelClocks(from: clock)
      _ = try XCTUnwrap(source.arm(
        on: .boot, deadline: 150, clock: clocks, counter: 0,
        tolerance: .strict, cookie: 202, wakeSource: true))
      let proof = try quiesceProof(
        cpu: 0, admission: admission, lane: &source, hardware: &sourceHardware)

      allocateMigrationEntries(1) { entries in
        let outcome = unsafe deepEvacuateOfflineTimerLane(
          proof: proof, source: &source, destination: &destination,
          admission: admission, destinationCPU: 1, clock: clock,
          destinationHardware: &destinationHardware, output: entries)
        XCTAssertEqual(outcome, .destinationCannotAccept)
      }
      XCTAssertEqual(source.timerCount, 1)
      XCTAssertEqual(destination.timerCount, 0)
      XCTAssertEqual(admission.refreshParticipation(forCPU: 0), .participating)
    }
  }

  func testUnprovenOrUnavailableDestinationCannotReceiveLiveTimers() throws {
    try withOfflineMachine { clock, source, destination, admission, sourceHardware, destinationHardware in
      let clocks = try kernelClocks(from: clock)
      _ = try XCTUnwrap(source.arm(
        on: .boot, deadline: 150, clock: clocks, counter: 0,
        tolerance: .strict, cookie: 202))
      let proof = try quiesceProof(
        cpu: 0, admission: admission, lane: &source, hardware: &sourceHardware)

      allocateMigrationEntries(1) { entries in
        let unproven = unsafe deepEvacuateOfflineTimerLane(
          proof: proof, source: &source, destination: &destination,
          admission: admission, destinationCPU: 2, clock: clock,
          destinationHardware: &destinationHardware, output: entries)
        XCTAssertEqual(unproven, .destinationCPUUnproven)
      }
      XCTAssertEqual(source.timerCount, 1)
      XCTAssertEqual(destination.timerCount, 0)

      XCTAssertEqual(admission.withholdRefreshParticipant(cpu: 1), .withheld)
      allocateMigrationEntries(1) { entries in
        let unavailable = unsafe deepEvacuateOfflineTimerLane(
          proof: proof, source: &source, destination: &destination,
          admission: admission, destinationCPU: 1, clock: clock,
          destinationHardware: &destinationHardware, output: entries)
        XCTAssertEqual(unavailable, .destinationCPUUnavailable)
      }
      XCTAssertEqual(source.timerCount, 1)
      XCTAssertEqual(destination.timerCount, 0)
    }
  }

  func testQuiesceProofCannotBePairedWithAnotherLane() throws {
    try withOfflineMachine { clock, source, destination, admission, sourceHardware, destinationHardware in
      let proof = try quiesceProof(
        cpu: 0, admission: admission, lane: &source, hardware: &sourceHardware)
      allocateMigrationEntries(1) { entries in
        // The roles are deliberately reversed: the proof names the original
        // source identities, so presenting the destination as the evacuated
        // lane must fail before any queue or participation mutation.
        let outcome = unsafe deepEvacuateOfflineTimerLane(
          proof: proof, source: &destination, destination: &source,
          admission: admission, destinationCPU: 1, clock: clock,
          destinationHardware: &destinationHardware, output: entries)
        XCTAssertEqual(outcome, .proofLaneMismatch)
      }
      XCTAssertEqual(source.timerCount, 0)
      XCTAssertEqual(destination.timerCount, 0)
      XCTAssertEqual(admission.refreshParticipation(forCPU: 0), .participating)
    }
  }

  func testQuiesceProofCannotCrossCounterEpochs() throws {
    try withOfflineMachine { _, source, _, firstAdmission, sourceHardware, _ in
      let proof = try quiesceProof(
        cpu: 0, admission: firstAdmission, lane: &source, hardware: &sourceHardware)

      try withOfflineMachine(machineFrequency: 2_000_000_000) {
        foreignClock, foreignSource, foreignDestination, foreignAdmission, _, foreignDestinationHardware in
        allocateMigrationEntries(1) { entries in
          let outcome = unsafe deepEvacuateOfflineTimerLane(
            proof: proof, source: &foreignSource, destination: &foreignDestination,
            admission: foreignAdmission, destinationCPU: 1, clock: foreignClock,
            destinationHardware: &foreignDestinationHardware, output: entries)
          XCTAssertEqual(outcome, .proofForeignEpoch)
        }
        XCTAssertEqual(foreignSource.timerCount, 0)
        XCTAssertEqual(foreignDestination.timerCount, 0)
        XCTAssertEqual(foreignAdmission.refreshParticipation(forCPU: 0), .participating)
      }
    }
  }

  func testExternalRefusalPreservesExactPartialMachineEvidence() throws {
    try withOfflineMachine { clock, source, destination, admission, sourceHardware, destinationHardware in
      let clocks = try kernelClocks(from: clock)
      _ = try XCTUnwrap(source.arm(
        on: .boot, deadline: 150, clock: clocks, counter: 0,
        tolerance: .strict, cookie: 202))
      let proof = try quiesceProof(
        cpu: 0, admission: admission, lane: &source, hardware: &sourceHardware)

      allocateMigrationEntries(1) { entries in
        let outcome = unsafe deepEvacuateOfflineTimerLane(
          proof: proof, source: &source, destination: &destination,
          admission: admission, destinationCPU: 1, clock: clock,
          destinationHardware: &destinationHardware, output: entries,
          evacuateExternal: { _, _, _, _ in false })
        XCTAssertEqual(
          outcome,
          .externalEvacuationRefused(
            moved: 1, comparator: .armed(counter: 150, changed: true, uncertain: false)))
      }
      XCTAssertEqual(source.timerCount, 0)
      XCTAssertEqual(destination.timerCount, 1)
      XCTAssertEqual(destinationHardware.programmed, 150)
      // Offline did not complete, so future clock transitions still capture
      // the source CPU rather than silently dropping its rendezvous obligation.
      XCTAssertEqual(admission.refreshParticipation(forCPU: 0), .participating)
    }
  }

  func testExternalPreflightRefusalPreventsEveryOwnershipMutation() throws {
    try withOfflineMachine { clock, source, destination, admission, sourceHardware, destinationHardware in
      let clocks = try kernelClocks(from: clock)
      _ = try XCTUnwrap(source.arm(
        on: .boot, deadline: 150, clock: clocks, counter: 0,
        tolerance: .strict, cookie: 202))
      let proof = try quiesceProof(
        cpu: 0, admission: admission, lane: &source, hardware: &sourceHardware)
      var evacuationRan = false

      allocateMigrationEntries(1) { entries in
        let outcome = unsafe deepEvacuateOfflineTimerLane(
          proof: proof, source: &source, destination: &destination,
          admission: admission, destinationCPU: 1, clock: clock,
          destinationHardware: &destinationHardware, output: entries,
          preflightExternal: { _, _ in false },
          evacuateExternal: { _, _, _, _ in
            evacuationRan = true
            return true
          })
        XCTAssertEqual(outcome, .externalPreflightRefused)
      }
      XCTAssertFalse(evacuationRan)
      XCTAssertEqual(source.timerCount, 1)
      XCTAssertEqual(destination.timerCount, 0)
      XCTAssertEqual(destinationHardware.programmed, nil)
      XCTAssertEqual(admission.refreshParticipation(forCPU: 0), .participating)
    }
  }

  func testUTCOfflineEvacuationMovesCompleteQueueAndWithdrawsSourceRegistration() throws {
    try withOfflineMachine { clock, source, destination, admission, sourceHardware, destinationHardware in
      XCTAssertTrue(clock.stepUTC(to: 10_000, counter: 0, authorizedBy: 7))
      var sourceSlots = Array(repeating: TimerSlot(), count: 4)
      var destinationSlots = Array(repeating: TimerSlot(), count: 4)

      try sourceSlots.withUnsafeMutableBufferPointer { sourceStorage in
        try destinationSlots.withUnsafeMutableBufferPointer { destinationStorage in
          let sourceBox = try XCTUnwrap(CPUOfflineUTCQueueBox(
            storage: sourceStorage, identity: 101))
          let destinationBox = try XCTUnwrap(CPUOfflineUTCQueueBox(
            storage: destinationStorage, identity: 102))
          let sourceUTCKey = try XCTUnwrap(source.registerDeadlineSource(
            token: 101, domain: .boot))
          let destinationUTCKey = try XCTUnwrap(destination.registerDeadlineSource(
            token: 102, domain: .boot))
          let clocks = try kernelClocks(from: clock)
          let utcKey = try XCTUnwrap(sourceBox.queue.arm(
            deadlineUTC: 10_150, clock: clocks, counter: 0,
            tolerance: .strict, cookie: 909, wakeSource: true))
          XCTAssertTrue(sourceBox.queue.publish(
            into: &source, key: sourceUTCKey, clock: clocks, counter: 0))

          let plan = try XCTUnwrap(DeepUTCOfflineEvacuationPlan(
            sourceKey: sourceUTCKey, destinationKey: destinationUTCKey,
            sourceQueueIdentity: 101, destinationQueueIdentity: 102))
          let proof = try quiesceProof(
            cpu: 0, admission: admission, lane: &source, hardware: &sourceHardware)
          var evacuationOutcome: DeepUTCOfflineEvacuationOutcome?
          var movedUTCEntry: DeepUTCTimerMigrationEntry?

          allocateMigrationEntries(1) { laneEntries in
            allocateUTCMigrationEntries(1) { utcEntries in
              let outcome = unsafe deepEvacuateOfflineTimerLane(
                proof: proof, source: &source, destination: &destination,
                admission: admission, destinationCPU: 1, clock: clock,
                destinationHardware: &destinationHardware, output: laneEntries,
                preflightExternal: { sourceLane, destinationLane in
                  unsafe plan.preflight(
                    sourceQueue: sourceBox.queue,
                    destinationQueue: destinationBox.queue,
                    sourceLane: sourceLane, destinationLane: destinationLane,
                    output: utcEntries
                  ).isReady
                },
                evacuateExternal: { sourceLane, destinationLane, clocks, sample in
                  let evacuated = unsafe plan.evacuate(
                    sourceQueue: &sourceBox.queue,
                    destinationQueue: &destinationBox.queue,
                    sourceLane: &sourceLane, destinationLane: &destinationLane,
                    clock: clocks, counter: sample,
                    output: utcEntries)
                  evacuationOutcome = evacuated
                  if evacuated.complete { movedUTCEntry = utcEntries[0] }
                  return evacuated.complete
                })
              guard case .complete(let evidence) = outcome else {
                return XCTFail("preflighted UTC evacuation was refused: \(outcome)")
              }
              XCTAssertEqual(evidence.moved, 0)
              XCTAssertEqual(
                evidence.destinationComparator,
                .armed(counter: 150, changed: true, uncertain: false))
            }
          }

          guard case .complete(let batch) = evacuationOutcome else {
            return XCTFail("UTC evacuation did not complete: \(String(describing: evacuationOutcome))")
          }
          XCTAssertEqual(batch.moved, 1)
          XCTAssertEqual(batch.remaining, 0)
          XCTAssertEqual(sourceBox.queue.count, 0)
          XCTAssertEqual(destinationBox.queue.count, 1)
          let movedEntry = try XCTUnwrap(movedUTCEntry)
          XCTAssertEqual(movedEntry.cookie, 909)
          XCTAssertEqual(movedEntry.source, utcKey)
          XCTAssertNotEqual(movedEntry.destination, utcKey)
          XCTAssertTrue(destinationBox.queue.isWakeSource(movedEntry.destination))
          XCTAssertNil(source.deadlineSourceDomain(sourceUTCKey))
          XCTAssertEqual(destination.deadlineSourceDomain(destinationUTCKey), .boot)
          XCTAssertEqual(destinationHardware.programmed, 150)
          XCTAssertEqual(admission.refreshParticipation(forCPU: 0), .withheld)
        }
      }
    }
  }

  func testUTCOfflinePreflightRefusesFullDestinationBeforeAnyMigration() throws {
    try withOfflineMachine { clock, source, destination, admission, sourceHardware, destinationHardware in
      XCTAssertTrue(clock.stepUTC(to: 10_000, counter: 0, authorizedBy: 7))
      var sourceSlots = Array(repeating: TimerSlot(), count: 2)
      var destinationSlots = Array(repeating: TimerSlot(), count: 1)

      try sourceSlots.withUnsafeMutableBufferPointer { sourceStorage in
        try destinationSlots.withUnsafeMutableBufferPointer { destinationStorage in
          let sourceBox = try XCTUnwrap(CPUOfflineUTCQueueBox(
            storage: sourceStorage, identity: 101))
          let destinationBox = try XCTUnwrap(CPUOfflineUTCQueueBox(
            storage: destinationStorage, identity: 102))
          let sourceUTCKey = try XCTUnwrap(source.registerDeadlineSource(
            token: 101, domain: .boot))
          let destinationUTCKey = try XCTUnwrap(destination.registerDeadlineSource(
            token: 102, domain: .boot))
          let clocks = try kernelClocks(from: clock)
          _ = try XCTUnwrap(sourceBox.queue.arm(
            deadlineUTC: 10_150, clock: clocks, counter: 0,
            tolerance: .strict, cookie: 909))
          _ = try XCTUnwrap(sourceBox.queue.arm(
            deadlineUTC: 10_300, clock: clocks, counter: 0,
            tolerance: .strict, cookie: 911))
          _ = try XCTUnwrap(destinationBox.queue.arm(
            deadlineUTC: 10_250, clock: clocks, counter: 0,
            tolerance: .strict, cookie: 910))
          let plan = try XCTUnwrap(DeepUTCOfflineEvacuationPlan(
            sourceKey: sourceUTCKey, destinationKey: destinationUTCKey,
            sourceQueueIdentity: 101, destinationQueueIdentity: 102))

          allocateUTCMigrationEntries(1) { shortEntries in
            let preflight = unsafe plan.preflight(
              sourceQueue: sourceBox.queue,
              destinationQueue: destinationBox.queue,
              sourceLane: source, destinationLane: destination,
              output: shortEntries)
            XCTAssertEqual(preflight, .outputTooSmall(required: 2, available: 1))
          }
          allocateUTCMigrationEntries(2) { utcEntries in
            let preflight = unsafe plan.preflight(
              sourceQueue: sourceBox.queue,
              destinationQueue: destinationBox.queue,
              sourceLane: source, destinationLane: destination,
              output: utcEntries)
            XCTAssertEqual(preflight, .destinationCannotAccept)
          }
          XCTAssertEqual(sourceBox.queue.count, 2)
          XCTAssertEqual(destinationBox.queue.count, 1)
          XCTAssertEqual(source.deadlineSourceDomain(sourceUTCKey), .boot)
          XCTAssertEqual(destination.deadlineSourceDomain(destinationUTCKey), .boot)
        }
      }
    }
  }

  func testProcessCPUOfflineEvacuationUsesOneCoherentAccountingSample() throws {
    try withOfflineMachine { clock, source, destination, admission, sourceHardware, destinationHardware in
      var sourceSlots = Array(repeating: TimerSlot(), count: 4)
      var destinationSlots = Array(repeating: TimerSlot(), count: 4)
      try sourceSlots.withUnsafeMutableBufferPointer { sourceStorage in
        try destinationSlots.withUnsafeMutableBufferPointer { destinationStorage in
          let sourceBox = try XCTUnwrap(CPUOfflineProcessQueueBox(
            storage: sourceStorage, identity: 301, process: 601))
          let destinationBox = try XCTUnwrap(CPUOfflineProcessQueueBox(
            storage: destinationStorage, identity: 302, process: 601))
          let sourceKey = try XCTUnwrap(source.registerDeadlineSource(
            token: 301, domain: .monotonic))
          let destinationKey = try XCTUnwrap(destination.registerDeadlineSource(
            token: 302, domain: .monotonic))
          let clocks = try kernelClocks(from: clock)
          let now = try XCTUnwrap(clocks.read(counter: 0))
          let initial = ProcessCPUAccountingSample(nanoseconds: 100, activeConsumers: 2)
          let armed = try XCTUnwrap(sourceBox.queue.arm(
            deadline: 160, sample: initial, at: now,
            tolerance: .strict, cookie: 808))
          XCTAssertTrue(sourceBox.queue.publishAccounting(
            into: &source, key: sourceKey, sample: initial, at: now))

          let plan = try XCTUnwrap(DeepProcessCPUOfflineEvacuationPlan(
            sourceKey: sourceKey, destinationKey: destinationKey,
            sourceQueueIdentity: 301, destinationQueueIdentity: 302))
          let proof = try quiesceProof(
            cpu: 0, admission: admission, lane: &source, hardware: &sourceHardware)
          var evacuationOutcome: DeepCPUTimerOfflineEvacuationOutcome?
          var movedCPUEntry: DeepCPUTimerMigrationEntry?

          allocateMigrationEntries(1) { laneEntries in
            allocateCPUTimerMigrationEntries(1) { cpuEntries in
              let outcome = unsafe deepEvacuateOfflineTimerLane(
                proof: proof, source: &source, destination: &destination,
                admission: admission, destinationCPU: 1, clock: clock,
                destinationHardware: &destinationHardware, output: laneEntries,
                preflightExternal: { sourceLane, destinationLane in
                  unsafe plan.preflight(
                    sourceQueue: sourceBox.queue,
                    destinationQueue: destinationBox.queue,
                    sourceLane: sourceLane, destinationLane: destinationLane,
                    output: cpuEntries
                  ).isReady
                },
                evacuateExternal: { sourceLane, destinationLane, clocks, sample in
                  let evacuated = unsafe plan.evacuate(
                    sourceQueue: &sourceBox.queue,
                    destinationQueue: &destinationBox.queue,
                    sourceLane: &sourceLane, destinationLane: &destinationLane,
                    clock: clocks, counter: sample,
                    sample: ProcessCPUAccountingSample(nanoseconds: 120, activeConsumers: 2),
                    output: cpuEntries)
                  evacuationOutcome = evacuated
                  if evacuated.complete { movedCPUEntry = cpuEntries[0] }
                  return evacuated.complete
                })
              guard case .complete(let evidence) = outcome else {
                return XCTFail("preflighted ProcessCpu evacuation was refused: \(outcome)")
              }
              XCTAssertEqual(evidence.moved, 0)
              XCTAssertEqual(
                evidence.destinationComparator,
                .armed(counter: 20, changed: true, uncertain: false))
            }
          }

          guard case .complete(let batch) = evacuationOutcome else {
            return XCTFail("ProcessCpu evacuation did not complete: \(String(describing: evacuationOutcome))")
          }
          XCTAssertEqual(batch.moved, 1)
          XCTAssertEqual(batch.remaining, 0)
          XCTAssertEqual(sourceBox.queue.count, 0)
          XCTAssertEqual(destinationBox.queue.count, 1)
          let moved = try XCTUnwrap(movedCPUEntry)
          XCTAssertEqual(moved.cookie, 808)
          XCTAssertEqual(moved.source, armed)
          XCTAssertNotEqual(moved.destination, armed)
          XCTAssertNil(source.deadlineSourceDomain(sourceKey))
          XCTAssertEqual(destination.deadlineSourceDomain(destinationKey), .monotonic)
          XCTAssertEqual(destinationHardware.programmed, 20)
        }
      }
    }
  }

  func testThreadCPUOfflineEvacuationMovesQueueAndWithdrawsRegistration() throws {
    try withOfflineMachine { clock, source, destination, admission, sourceHardware, destinationHardware in
      var sourceSlots = Array(repeating: TimerSlot(), count: 4)
      var destinationSlots = Array(repeating: TimerSlot(), count: 4)
      try sourceSlots.withUnsafeMutableBufferPointer { sourceStorage in
        try destinationSlots.withUnsafeMutableBufferPointer { destinationStorage in
          let sourceBox = try XCTUnwrap(CPUOfflineThreadQueueBox(
            storage: sourceStorage, identity: 201, thread: 501))
          let destinationBox = try XCTUnwrap(CPUOfflineThreadQueueBox(
            storage: destinationStorage, identity: 202, thread: 501))
          let sourceKey = try XCTUnwrap(source.registerDeadlineSource(
            token: 201, domain: .monotonic))
          let destinationKey = try XCTUnwrap(destination.registerDeadlineSource(
            token: 202, domain: .monotonic))
          let clocks = try kernelClocks(from: clock)
          let now = try XCTUnwrap(clocks.read(counter: 0))
          let armed = try XCTUnwrap(sourceBox.queue.arm(
            deadline: 120, consumedCPUTime: 100, at: now,
            tolerance: .strict, cookie: 707))
          XCTAssertTrue(sourceBox.queue.publishAccounting(
            into: &source, key: sourceKey, consumedCPUTime: 100, at: now))

          let plan = try XCTUnwrap(DeepThreadCPUOfflineEvacuationPlan(
            sourceKey: sourceKey, destinationKey: destinationKey,
            sourceQueueIdentity: 201, destinationQueueIdentity: 202))
          let proof = try quiesceProof(
            cpu: 0, admission: admission, lane: &source, hardware: &sourceHardware)
          var evacuationOutcome: DeepCPUTimerOfflineEvacuationOutcome?
          var movedCPUEntry: DeepCPUTimerMigrationEntry?

          allocateMigrationEntries(1) { laneEntries in
            allocateCPUTimerMigrationEntries(1) { cpuEntries in
              let outcome = unsafe deepEvacuateOfflineTimerLane(
                proof: proof, source: &source, destination: &destination,
                admission: admission, destinationCPU: 1, clock: clock,
                destinationHardware: &destinationHardware, output: laneEntries,
                preflightExternal: { sourceLane, destinationLane in
                  unsafe plan.preflight(
                    sourceQueue: sourceBox.queue,
                    destinationQueue: destinationBox.queue,
                    sourceLane: sourceLane, destinationLane: destinationLane,
                    output: cpuEntries
                  ).isReady
                },
                evacuateExternal: { sourceLane, destinationLane, clocks, sample in
                  let evacuated = unsafe plan.evacuate(
                    sourceQueue: &sourceBox.queue,
                    destinationQueue: &destinationBox.queue,
                    sourceLane: &sourceLane, destinationLane: &destinationLane,
                    clock: clocks, counter: sample,
                    consumedCPUTime: 110,
                    output: cpuEntries)
                  evacuationOutcome = evacuated
                  if evacuated.complete { movedCPUEntry = cpuEntries[0] }
                  return evacuated.complete
                })
              guard case .complete(let evidence) = outcome else {
                return XCTFail("preflighted ThreadCpu evacuation was refused: \(outcome)")
              }
              XCTAssertEqual(evidence.moved, 0)
              XCTAssertEqual(
                evidence.destinationComparator,
                .armed(counter: 10, changed: true, uncertain: false))
            }
          }

          guard case .complete(let batch) = evacuationOutcome else {
            return XCTFail("ThreadCpu evacuation did not complete: \(String(describing: evacuationOutcome))")
          }
          XCTAssertEqual(batch.moved, 1)
          XCTAssertEqual(batch.remaining, 0)
          XCTAssertEqual(sourceBox.queue.count, 0)
          XCTAssertEqual(destinationBox.queue.count, 1)
          let moved = try XCTUnwrap(movedCPUEntry)
          XCTAssertEqual(moved.cookie, 707)
          XCTAssertEqual(moved.source, armed)
          XCTAssertNotEqual(moved.destination, armed)
          XCTAssertNil(source.deadlineSourceDomain(sourceKey))
          XCTAssertEqual(destination.deadlineSourceDomain(destinationKey), .monotonic)
          XCTAssertEqual(destinationHardware.programmed, 10)
          XCTAssertEqual(admission.refreshParticipation(forCPU: 0), .withheld)
        }
      }
    }
  }

  func testProcessCPUOfflinePreflightIsExactAndPreMutation() throws {
    try withOfflineMachine { clock, source, destination, _, _, _ in
      var sourceSlots = Array(repeating: TimerSlot(), count: 2)
      var destinationSlots = Array(repeating: TimerSlot(), count: 2)
      try sourceSlots.withUnsafeMutableBufferPointer { sourceStorage in
        try destinationSlots.withUnsafeMutableBufferPointer { destinationStorage in
          let sourceBox = try XCTUnwrap(CPUOfflineProcessQueueBox(
            storage: sourceStorage, identity: 301, process: 601))
          let destinationBox = try XCTUnwrap(CPUOfflineProcessQueueBox(
            storage: destinationStorage, identity: 302, process: 602))
          let sourceKey = try XCTUnwrap(source.registerDeadlineSource(
            token: 301, domain: .monotonic))
          let destinationKey = try XCTUnwrap(destination.registerDeadlineSource(
            token: 302, domain: .monotonic))
          let clocks = try kernelClocks(from: clock)
          let now = try XCTUnwrap(clocks.read(counter: 0))
          let sample = ProcessCPUAccountingSample(nanoseconds: 100, activeConsumers: 1)
          XCTAssertNotNil(sourceBox.queue.arm(
            deadline: 130, sample: sample, at: now,
            tolerance: .strict, cookie: 801))
          XCTAssertNotNil(sourceBox.queue.arm(
            deadline: 160, sample: sample, at: now,
            tolerance: .strict, cookie: 802))

          let plan = try XCTUnwrap(DeepProcessCPUOfflineEvacuationPlan(
            sourceKey: sourceKey, destinationKey: destinationKey,
            sourceQueueIdentity: 301, destinationQueueIdentity: 302))
          allocateCPUTimerMigrationEntries(1) { shortEntries in
            XCTAssertEqual(
              unsafe plan.preflight(
                sourceQueue: sourceBox.queue,
                destinationQueue: destinationBox.queue,
                sourceLane: source, destinationLane: destination,
                output: shortEntries),
              .outputTooSmall(required: 2, available: 1))
          }
          allocateCPUTimerMigrationEntries(2) { entries in
            XCTAssertEqual(
              unsafe plan.preflight(
                sourceQueue: sourceBox.queue,
                destinationQueue: destinationBox.queue,
                sourceLane: source, destinationLane: destination,
                output: entries),
              .destinationCannotAccept)
          }
          XCTAssertEqual(sourceBox.queue.count, 2)
          XCTAssertEqual(destinationBox.queue.count, 0)
          XCTAssertEqual(source.deadlineSourceDomain(sourceKey), .monotonic)
          XCTAssertEqual(destination.deadlineSourceDomain(destinationKey), .monotonic)
        }
      }
    }
  }

  /// CPU-time CPU-offline preflight also distinguishes the exact queue object
  /// from the live registration token that names it. A same-clock registration
  /// alone is not ownership-transfer evidence for consumed-CPU deadlines.
  func testCPUTimerOfflinePreflightRejectsQueueAndTokenIdentityMismatch() throws {
    try withOfflineMachine { _, source, destination, _, _, _ in
      var threadSourceSlots = Array(repeating: TimerSlot(), count: 1)
      var threadDestinationSlots = Array(repeating: TimerSlot(), count: 1)
      var processSourceSlots = Array(repeating: TimerSlot(), count: 1)
      var processDestinationSlots = Array(repeating: TimerSlot(), count: 1)
      try threadSourceSlots.withUnsafeMutableBufferPointer { threadSourceStorage in
        try threadDestinationSlots.withUnsafeMutableBufferPointer { threadDestinationStorage in
          try processSourceSlots.withUnsafeMutableBufferPointer { processSourceStorage in
            try processDestinationSlots.withUnsafeMutableBufferPointer { processDestinationStorage in
              let threadSourceBox = try XCTUnwrap(CPUOfflineThreadQueueBox(
                storage: threadSourceStorage, identity: 201, thread: 501))
              let threadDestinationBox = try XCTUnwrap(CPUOfflineThreadQueueBox(
                storage: threadDestinationStorage, identity: 202, thread: 501))
              let processSourceBox = try XCTUnwrap(CPUOfflineProcessQueueBox(
                storage: processSourceStorage, identity: 301, process: 601))
              let processDestinationBox = try XCTUnwrap(CPUOfflineProcessQueueBox(
                storage: processDestinationStorage, identity: 302, process: 601))
              let threadSourceKey = try XCTUnwrap(source.registerDeadlineSource(
                token: 999, domain: .monotonic))
              let threadDestinationKey = try XCTUnwrap(destination.registerDeadlineSource(
                token: 202, domain: .monotonic))
              let processSourceKey = try XCTUnwrap(source.registerDeadlineSource(
                token: 301, domain: .monotonic))
              let processDestinationKey = try XCTUnwrap(destination.registerDeadlineSource(
                token: 999, domain: .monotonic))

              let threadPlan = try XCTUnwrap(DeepThreadCPUOfflineEvacuationPlan(
                sourceKey: threadSourceKey, destinationKey: threadDestinationKey,
                sourceQueueIdentity: 201, destinationQueueIdentity: 202))
              let wrongThreadPlan = try XCTUnwrap(DeepThreadCPUOfflineEvacuationPlan(
                sourceKey: threadSourceKey, destinationKey: threadDestinationKey,
                sourceQueueIdentity: 998, destinationQueueIdentity: 202))
              let processPlan = try XCTUnwrap(DeepProcessCPUOfflineEvacuationPlan(
                sourceKey: processSourceKey, destinationKey: processDestinationKey,
                sourceQueueIdentity: 301, destinationQueueIdentity: 302))
              let wrongProcessPlan = try XCTUnwrap(DeepProcessCPUOfflineEvacuationPlan(
                sourceKey: processSourceKey, destinationKey: processDestinationKey,
                sourceQueueIdentity: 301, destinationQueueIdentity: 998))
              XCTAssertNil(DeepThreadCPUOfflineEvacuationPlan(
                sourceKey: threadSourceKey, destinationKey: threadDestinationKey,
                sourceQueueIdentity: 0, destinationQueueIdentity: 202))
              XCTAssertNil(DeepProcessCPUOfflineEvacuationPlan(
                sourceKey: processSourceKey, destinationKey: processDestinationKey,
                sourceQueueIdentity: 301, destinationQueueIdentity: 0))

              allocateCPUTimerMigrationEntries(1) { entries in
                XCTAssertEqual(
                  unsafe threadPlan.preflight(
                    sourceQueue: threadSourceBox.queue,
                    destinationQueue: threadDestinationBox.queue,
                    sourceLane: source, destinationLane: destination,
                    output: entries),
                  .sourceRegistrationTokenMismatch)
                XCTAssertEqual(
                  unsafe wrongThreadPlan.preflight(
                    sourceQueue: threadSourceBox.queue,
                    destinationQueue: threadDestinationBox.queue,
                    sourceLane: source, destinationLane: destination,
                    output: entries),
                  .sourceQueueIdentityMismatch)
                XCTAssertEqual(
                  unsafe processPlan.preflight(
                    sourceQueue: processSourceBox.queue,
                    destinationQueue: processDestinationBox.queue,
                    sourceLane: source, destinationLane: destination,
                    output: entries),
                  .destinationRegistrationTokenMismatch)
                XCTAssertEqual(
                  unsafe wrongProcessPlan.preflight(
                    sourceQueue: processSourceBox.queue,
                    destinationQueue: processDestinationBox.queue,
                    sourceLane: source, destinationLane: destination,
                    output: entries),
                  .destinationQueueIdentityMismatch)
              }
              XCTAssertEqual(threadSourceBox.queue.count, 0)
              XCTAssertEqual(threadDestinationBox.queue.count, 0)
              XCTAssertEqual(processSourceBox.queue.count, 0)
              XCTAssertEqual(processDestinationBox.queue.count, 0)
            }
          }
        }
      }
    }
  }

  func testSystemClockOfflineEvacuationMovesExactQueueAndWithdrawsRegistration() throws {
    try withOfflineMachine { clock, source, destination, admission, sourceHardware, destinationHardware in
      var sourceSlots = Array(repeating: TimerSlot(), count: 4)
      var destinationSlots = Array(repeating: TimerSlot(), count: 4)
      try sourceSlots.withUnsafeMutableBufferPointer { sourceStorage in
        try destinationSlots.withUnsafeMutableBufferPointer { destinationStorage in
          let sourceBox = try XCTUnwrap(CPUOfflineSystemQueueBox(
            storage: sourceStorage, identity: 401, domain: .monotonic))
          let destinationBox = try XCTUnwrap(CPUOfflineSystemQueueBox(
            storage: destinationStorage, identity: 402, domain: .monotonic))
          let sourceKey = try XCTUnwrap(source.registerDeadlineSource(
            token: 401, domain: .monotonic))
          let destinationKey = try XCTUnwrap(destination.registerDeadlineSource(
            token: 402, domain: .monotonic))
          let clocks = try kernelClocks(from: clock)
          let now = try XCTUnwrap(clocks.read(counter: 0))
          let armed = try XCTUnwrap(sourceBox.queue.arm(
            deadline: 150, at: now, tolerance: .strict, cookie: 909))
          let plan = try XCTUnwrap(DeepSystemClockOfflineEvacuationPlan(
            domain: .monotonic, sourceKey: sourceKey, destinationKey: destinationKey,
            sourceQueueIdentity: 401, destinationQueueIdentity: 402))
          XCTAssertTrue(plan.publish(
            queue: sourceBox.queue, into: &source, key: sourceKey,
            clock: clocks, counter: 0))

          let proof = try quiesceProof(
            cpu: 0, admission: admission, lane: &source, hardware: &sourceHardware)
          var evacuationOutcome: DeepSystemClockOfflineEvacuationOutcome?
          var movedEntry: DeepTimerMigrationEntry?

          allocateMigrationEntries(1) { entries in
            let outcome = unsafe deepEvacuateOfflineTimerLane(
              proof: proof, source: &source, destination: &destination,
              admission: admission, destinationCPU: 1, clock: clock,
              destinationHardware: &destinationHardware, output: entries,
              preflightExternal: { sourceLane, destinationLane in
                unsafe plan.preflight(
                  sourceQueue: sourceBox.queue,
                  destinationQueue: destinationBox.queue,
                  sourceLane: sourceLane, destinationLane: destinationLane,
                  output: entries
                ).isReady
              },
              evacuateExternal: { sourceLane, destinationLane, clocks, sample in
                let evacuated = unsafe plan.evacuate(
                  sourceQueue: &sourceBox.queue,
                  destinationQueue: &destinationBox.queue,
                  sourceLane: &sourceLane, destinationLane: &destinationLane,
                  clock: clocks, counter: sample,
                  output: entries)
                evacuationOutcome = evacuated
                if evacuated.complete { movedEntry = entries[0] }
                return evacuated.complete
              })
            guard case .complete(let evidence) = outcome else {
              return XCTFail("preflighted system-clock evacuation was refused: \(outcome)")
            }
            XCTAssertEqual(evidence.moved, 0)
            XCTAssertEqual(
              evidence.destinationComparator,
              .armed(counter: 150, changed: true, uncertain: false))
          }

          guard case .complete(let batch) = evacuationOutcome else {
            return XCTFail("system-clock evacuation did not complete: \(String(describing: evacuationOutcome))")
          }
          XCTAssertEqual(batch.moved, 1)
          XCTAssertEqual(batch.remaining, 0)
          XCTAssertEqual(sourceBox.queue.count, 0)
          XCTAssertEqual(destinationBox.queue.count, 1)
          let moved = try XCTUnwrap(movedEntry)
          XCTAssertEqual(moved.domain, .monotonic)
          XCTAssertEqual(moved.cookie, 909)
          XCTAssertEqual(moved.source.timer, armed)
          XCTAssertNotEqual(moved.destination.timer, armed)
          XCTAssertNil(source.deadlineSourceDomain(sourceKey))
          XCTAssertEqual(destination.deadlineSourceDomain(destinationKey), .monotonic)
          XCTAssertEqual(destinationHardware.programmed, 150)
        }
      }
    }
  }

  func testSystemClockOfflinePreflightRejectsQueueClockMeaningMismatch() throws {
    try withOfflineMachine { clock, source, destination, _, _, _ in
      var sourceSlots = Array(repeating: TimerSlot(), count: 1)
      var destinationSlots = Array(repeating: TimerSlot(), count: 1)
      try sourceSlots.withUnsafeMutableBufferPointer { sourceStorage in
        try destinationSlots.withUnsafeMutableBufferPointer { destinationStorage in
          let sourceBox = try XCTUnwrap(CPUOfflineSystemQueueBox(
            storage: sourceStorage, identity: 411, domain: .boot))
          let destinationBox = try XCTUnwrap(CPUOfflineSystemQueueBox(
            storage: destinationStorage, identity: 412, domain: .monotonic))
          let sourceKey = try XCTUnwrap(source.registerDeadlineSource(
            token: 411, domain: .monotonic))
          let destinationKey = try XCTUnwrap(destination.registerDeadlineSource(
            token: 412, domain: .monotonic))
          let plan = try XCTUnwrap(DeepSystemClockOfflineEvacuationPlan(
            domain: .monotonic, sourceKey: sourceKey, destinationKey: destinationKey,
            sourceQueueIdentity: 411, destinationQueueIdentity: 412))
          allocateMigrationEntries(1) { entries in
            XCTAssertEqual(
              unsafe plan.preflight(
                sourceQueue: sourceBox.queue,
                destinationQueue: destinationBox.queue,
                sourceLane: source, destinationLane: destination,
                output: entries),
              .sourceClockMismatch)
          }
          let clocks = try kernelClocks(from: clock)
          XCTAssertFalse(plan.publish(
            queue: sourceBox.queue, into: &source, key: sourceKey,
            clock: clocks, counter: 0))
          XCTAssertEqual(sourceBox.queue.count, 0)
          XCTAssertEqual(destinationBox.queue.count, 0)
          XCTAssertEqual(source.deadlineSourceDomain(sourceKey), .monotonic)
          XCTAssertEqual(destination.deadlineSourceDomain(destinationKey), .monotonic)
        }
      }
    }
  }

  /// CPU-offline preflight distinguishes a wrong same-clock queue from a
  /// live registration whose token merely has the right domain. Both are
  /// pre-mutation ownership-evidence failures rather than migration data.
  func testSystemClockOfflinePreflightRejectsQueueAndTokenIdentityMismatch() throws {
    try withOfflineMachine { _, source, destination, _, _, _ in
      var sourceSlots = Array(repeating: TimerSlot(), count: 1)
      var destinationSlots = Array(repeating: TimerSlot(), count: 1)
      try sourceSlots.withUnsafeMutableBufferPointer { sourceStorage in
        try destinationSlots.withUnsafeMutableBufferPointer { destinationStorage in
          let sourceBox = try XCTUnwrap(CPUOfflineSystemQueueBox(
            storage: sourceStorage, identity: 421, domain: .monotonic))
          let destinationBox = try XCTUnwrap(CPUOfflineSystemQueueBox(
            storage: destinationStorage, identity: 422, domain: .monotonic))
          let sourceKey = try XCTUnwrap(source.registerDeadlineSource(
            token: 999, domain: .monotonic))
          let destinationKey = try XCTUnwrap(destination.registerDeadlineSource(
            token: 422, domain: .monotonic))
          let tokenMismatchPlan = try XCTUnwrap(DeepSystemClockOfflineEvacuationPlan(
            domain: .monotonic, sourceKey: sourceKey, destinationKey: destinationKey,
            sourceQueueIdentity: 421, destinationQueueIdentity: 422))
          let queueMismatchPlan = try XCTUnwrap(DeepSystemClockOfflineEvacuationPlan(
            domain: .monotonic, sourceKey: sourceKey, destinationKey: destinationKey,
            sourceQueueIdentity: 998, destinationQueueIdentity: 422))
          XCTAssertNil(DeepSystemClockOfflineEvacuationPlan(
            domain: .monotonic, sourceKey: sourceKey, destinationKey: destinationKey,
            sourceQueueIdentity: 0, destinationQueueIdentity: 422))
          allocateMigrationEntries(1) { entries in
            XCTAssertEqual(
              unsafe tokenMismatchPlan.preflight(
                sourceQueue: sourceBox.queue,
                destinationQueue: destinationBox.queue,
                sourceLane: source, destinationLane: destination,
                output: entries),
              .sourceRegistrationTokenMismatch)
            XCTAssertEqual(
              unsafe queueMismatchPlan.preflight(
                sourceQueue: sourceBox.queue,
                destinationQueue: destinationBox.queue,
                sourceLane: source, destinationLane: destination,
                output: entries),
              .sourceQueueIdentityMismatch)
          }
          XCTAssertEqual(sourceBox.queue.count, 0)
          XCTAssertEqual(destinationBox.queue.count, 0)
        }
      }
    }
  }

  /// Publication through a bound plan also fails closed when registration
  /// token evidence does not name the exact queue; false is ownership
  /// evidence, not merely a center write result.
  func testSystemClockOfflinePublishRejectsRegistrationTokenMismatch() throws {
    try withOfflineMachine { clock, source, destination, _, _, _ in
      var sourceSlots = Array(repeating: TimerSlot(), count: 1)
      var destinationSlots = Array(repeating: TimerSlot(), count: 1)
      try sourceSlots.withUnsafeMutableBufferPointer { sourceStorage in
        try destinationSlots.withUnsafeMutableBufferPointer { destinationStorage in
          let sourceBox = try XCTUnwrap(CPUOfflineSystemQueueBox(
            storage: sourceStorage, identity: 431, domain: .monotonic))
          let destinationBox = try XCTUnwrap(CPUOfflineSystemQueueBox(
            storage: destinationStorage, identity: 432, domain: .monotonic))
          let sourceKey = try XCTUnwrap(source.registerDeadlineSource(
            token: 999, domain: .monotonic))
          let destinationKey = try XCTUnwrap(destination.registerDeadlineSource(
            token: 432, domain: .monotonic))
          let plan = try XCTUnwrap(DeepSystemClockOfflineEvacuationPlan(
            domain: .monotonic, sourceKey: sourceKey, destinationKey: destinationKey,
            sourceQueueIdentity: 431, destinationQueueIdentity: 432))
          let clocks = try kernelClocks(from: clock)
          XCTAssertFalse(plan.publish(
            queue: sourceBox.queue, into: &source, key: sourceKey,
            clock: clocks, counter: 0))
          XCTAssertTrue(plan.publish(
            queue: destinationBox.queue, into: &destination, key: destinationKey,
            clock: clocks, counter: 0))
        }
      }
    }
  }

  func testInterruptFormMasksAcrossMigrationRepairAndParticipationMutation() throws {
    try withOfflineMachine { clock, source, destination, admission, sourceHardware, destinationHardware in
      let clocks = try kernelClocks(from: clock)
      _ = try XCTUnwrap(source.arm(
        on: .boot, deadline: 150, clock: clocks, counter: 0,
        tolerance: .strict, cookie: 202))
      let proof = try quiesceProof(
        cpu: 0, admission: admission, lane: &source, hardware: &sourceHardware)
      var events: [String] = []

      allocateMigrationEntries(1) { entries in
        let outcome = unsafe deepEvacuateOfflineTimerLaneInterrupts(
          proof: proof, source: &source, destination: &destination,
          admission: admission, destinationCPU: 1, clock: clock,
          destinationHardware: &destinationHardware, output: entries,
          mask: {
            events.append("mask")
            return 91
          },
          restore: { ticket in
            events.append("restore(\(ticket))")
          })
        guard case .complete = outcome else {
          return XCTFail("interrupt-safe evacuation was refused: \(outcome)")
        }
      }
      XCTAssertEqual(events.first, "mask")
      XCTAssertEqual(events.last, "restore(91)")
      XCTAssertEqual(admission.refreshParticipation(forCPU: 0), .withheld)
    }
  }
}
