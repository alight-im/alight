import Foundation
import Synchronization
import TarwinTime
import TarwinTimeDeep
import XCTest

/// A scripted two-CPU machine: the asking side and the answering side both
/// run inside one test thread, the peer serving its rounds from inside the
/// asker's waiting exactly as it would from its own CPU between the asker's
/// two counter reads. The counter model advances in controlled steps so
/// rendezvous windows, skew and stuck-counter behavior are all driven
/// behaviorally rather than by fabricated proof tokens.
private final class ScriptedMachine {
  let exchange = CounterExchange()
  var now: UInt64 = 4_000_000
  var served = UInt64(0)
  var skew = UInt64(0)
  /// When set, the machine counter collapses once the first round has been
  /// answered: exact evidence of a counter that is not one clock, driving
  /// the admission's `.notAdvancing` outcome deterministically.
  var regressAfterFirstAnswer = false

  func counter() -> UInt64 { now }

  /// Run one admission. Every look of the asker's wait advances the machine
  /// counter and gives the peer one chance to serve its next outstanding
  /// round, bounded so a protocol failure can never spin the test.
  @available(macOS 15, *)
  func admit(
    cpu: Int, frequency: UInt64 = 1_000_000_000,
    sequencer: inout DeepCounterRoundSequencer
  ) -> DeepClockAdmissionOutcome {
    var looks = 0
    return deepAdmitSecondaryClockCPU(
      cpu: cpu, frequency: frequency, exchange: exchange, sequencer: &sequencer,
      counter: { self.now },
      waiting: {
        looks += 1
        self.now &+= 1_000_000
        if self.regressAfterFirstAnswer, self.served != 0 { self.now = 0 }
        if let round = self.exchange.answer(
          after: self.served,
          counter: { self.now + self.skew },
          waiting: { false })
        {
          self.served = round
        }
        return looks < 100_000
      })
  }

  /// Admit `cpu` and unwrap the proof; the scripted machine shares the
  /// epoch unless skewed or frozen.
  @available(macOS 15, *)
  func proof(
    cpu: Int, frequency: UInt64 = 1_000_000_000,
    sequencer: inout DeepCounterRoundSequencer
  ) -> DeepCounterEpochProof? {
    admit(cpu: cpu, frequency: frequency, sequencer: &sequencer).proof
  }
}

/// Two host threads as two live CPUs, for the admissions whose timing must
/// be real: the answering thread serves its exchange while the asking
/// thread runs the composition.
private final class AdmissionPair: Sendable {
  let exchange = CounterExchange()
  let done = Atomic<Bool>(false)

  func ticks() -> UInt64 { DispatchTime.now().uptimeNanoseconds }

  @available(macOS 15, *)
  func admit(
    cpu: Int, sequencer: inout DeepCounterRoundSequencer, skew: UInt64 = 0
  ) -> DeepClockAdmissionOutcome {
    let peer = Thread { [self] in
      _ = exchange.answerCheck(
        counter: { self.ticks() + skew },
        waiting: { !self.done.load(ordering: .acquiring) })
    }
    peer.start()
    let deadline = ticks() + 5_000_000_000
    let outcome = deepAdmitSecondaryClockCPU(
      cpu: cpu, frequency: 1_000_000_000, exchange: exchange, sequencer: &sequencer,
      counter: { self.ticks() }, waiting: { self.ticks() < deadline })
    done.store(true, ordering: .releasing)
    return outcome
  }
}

private struct TableBindingFailure: Error {}

/// Fixed-storage machine table harness. The backing array outlives every
/// use because the test body runs inside the buffer scope, which is exactly
/// the pinned-lifetime invariant the table's initializer states.
private func withMachineTable<Result>(
  capacity: Int = 8, frequency: UInt64 = 1_000_000_000, bootCPU: Int = 0,
  _ body: (borrowing DeepMachineClockAdmission) throws -> Result
) throws -> Result {
  var slots = Array(repeating: DeepClockAdmissionSlot(), count: capacity)
  return try slots.withUnsafeMutableBufferPointer { storage in
    guard let table = unsafe DeepMachineClockAdmission(
      storage: storage, frequency: frequency, bootCPU: bootCPU)
    else { throw TableBindingFailure() }
    return try body(table)
  }
}

final class DeepClockAdmissionTests: XCTestCase {

  // MARK: Rendezvous admission behavior

  func testSynchronizedPeerIsAdmittedWithRendezvousEvidence() throws {
    let machine = ScriptedMachine()
    var sequencer = try XCTUnwrap(DeepCounterRoundSequencer())
    let outcome = machine.admit(cpu: 3, sequencer: &sequencer)
    guard case .admitted(let proof) = outcome else {
      return XCTFail("synchronized peer must be admitted, got \(outcome)")
    }
    XCTAssertEqual(proof.cpu, 3)
    XCTAssertEqual(proof.frequency, 1_000_000_000)
    guard case .rendezvous(let firstRound) = proof.evidence else {
      return XCTFail("secondary membership must be rendezvous evidence")
    }
    XCTAssertEqual(firstRound, 1)
    // The admission consumed exactly its own pair of rounds.
    XCTAssertEqual(sequencer.nextFirstRound, 3)
  }

  func testLiveSynchronizedPeerIsAdmitted() throws {
    let pair = AdmissionPair()
    var sequencer = try XCTUnwrap(DeepCounterRoundSequencer())
    guard case .admitted(let proof) = pair.admit(cpu: 2, sequencer: &sequencer) else {
      return XCTFail("live synchronized peer must be admitted")
    }
    XCTAssertEqual(proof.cpu, 2)
  }

  func testSkewedPeerIsRefusedAsOutsideBracket() throws {
    let pair = AdmissionPair()
    var sequencer = try XCTUnwrap(DeepCounterRoundSequencer())
    let outcome = pair.admit(cpu: 1, sequencer: &sequencer, skew: 1_000_000_000)
    XCTAssertEqual(outcome, .outsideBracket)
    XCTAssertNil(outcome.proof)
  }

  func testCounterThatRegressesBetweenRoundsIsNotAdvancing() throws {
    // The peer answers both rounds in bracket, but the machine counter
    // itself falls behind the first round's closing read: exact evidence
    // the counter is not one clock, distinct from skew or silence.
    let machine = ScriptedMachine()
    machine.regressAfterFirstAnswer = true
    var sequencer = try XCTUnwrap(DeepCounterRoundSequencer())
    let outcome = machine.admit(cpu: 1, sequencer: &sequencer)
    XCTAssertEqual(outcome, .notAdvancing)
    XCTAssertNil(outcome.proof)
  }

  func testScriptedSkewedPeerIsOutsideTheBracket() throws {
    let machine = ScriptedMachine()
    machine.skew = 500_000_000
    var sequencer = try XCTUnwrap(DeepCounterRoundSequencer())
    XCTAssertEqual(machine.admit(cpu: 1, sequencer: &sequencer), .outsideBracket)
  }

  func testPeerThatNeverAnswersIsNoAnswer() throws {
    let exchange = CounterExchange()
    var sequencer = try XCTUnwrap(DeepCounterRoundSequencer())
    var looks = 0
    let outcome = deepAdmitSecondaryClockCPU(
      cpu: 2, frequency: 1_000_000_000, exchange: exchange, sequencer: &sequencer,
      counter: { 5 }, waiting: { looks += 1; return looks < 64 })
    XCTAssertEqual(outcome, .noAnswer)
    XCTAssertEqual(looks, 64)
  }

  func testZeroFrequencyCannotSizeARendezvous() throws {
    let exchange = CounterExchange()
    var sequencer = try XCTUnwrap(DeepCounterRoundSequencer())
    let outcome = deepAdmitSecondaryClockCPU(
      cpu: 2, frequency: 0, exchange: exchange, sequencer: &sequencer,
      counter: { 0 }, waiting: { false })
    XCTAssertEqual(outcome, .invalidFrequency)
    // Nothing was asked: evidence that cannot exist consumes no rounds.
    XCTAssertEqual(sequencer.nextFirstRound, 1)
  }

  // MARK: Round sequencer ownership

  func testSequencerAllocatesDistinctMonotonicallyIncreasingPairs() throws {
    var sequencer = try XCTUnwrap(DeepCounterRoundSequencer())
    var previous = UInt64(0)
    for _ in 0..<32 {
      let pair = try XCTUnwrap(sequencer.allocate())
      XCTAssertGreaterThan(pair, previous)
      previous = pair
    }
  }

  func testSequencerExhaustionIsExactAndAsksNothing() throws {
    // A sequencer reconstructed near the end of the round space has exactly
    // one pair left, then none.
    var sequencer = try XCTUnwrap(DeepCounterRoundSequencer(firstRound: UInt64.max - 3))
    XCTAssertEqual(sequencer.allocate(), UInt64.max - 3)
    XCTAssertNil(sequencer.allocate())
    XCTAssertNil(sequencer.allocate())

    let exchange = CounterExchange()
    let outcome = deepAdmitSecondaryClockCPU(
      cpu: 1, frequency: 1_000_000_000, exchange: exchange, sequencer: &sequencer,
      counter: { 0 }, waiting: { true })
    XCTAssertEqual(outcome, .roundsExhausted)
  }

  func testSequencerRejectsUnservableStartRounds() {
    XCTAssertNil(DeepCounterRoundSequencer(firstRound: 0))
    XCTAssertNil(DeepCounterRoundSequencer(firstRound: UInt64.max - 1))
    XCTAssertNil(DeepCounterRoundSequencer(firstRound: UInt64.max))
  }

  func testRetriedAdmissionConsumesHigherRoundsThanTheFailure() throws {
    // The answering CPU serves rounds strictly after the ones it already
    // served; a retry reusing the first attempt's rounds could never be
    // answered. The sequencer makes correct retry structural: the second
    // admission's proof names rounds above the abandoned attempt's pair.
    let machine = ScriptedMachine()
    var sequencer = try XCTUnwrap(DeepCounterRoundSequencer())
    // First admission concludes successfully and consumes rounds 1 and 2.
    XCTAssertNotNil(machine.proof(cpu: 4, sequencer: &sequencer))
    // A later re-admission of another CPU on the same exchange (after a
    // CPU-offline cycle, for example) must ask higher rounds.
    guard let retry = machine.proof(cpu: 5, sequencer: &sequencer),
      case .rendezvous(let firstRound) = retry.evidence
    else { return XCTFail("re-admission on the same exchange must succeed") }
    XCTAssertEqual(firstRound, 3)
  }

  // MARK: Boot CPU evidence

  func testBootCPUMembershipIsEpochDefinitionEvidence() {
    let proof = deepBootClockCPUProof(cpu: 0, frequency: 24_000_000)
    XCTAssertEqual(proof.cpu, 0)
    XCTAssertEqual(proof.frequency, 24_000_000)
    XCTAssertEqual(proof.evidence, .clockDefinition)
  }

  // MARK: Machine table binding and recording

  func testBindingRecordsTheBootCPUAsEpochDefinition() throws {
    try withMachineTable { table in
      XCTAssertEqual(table.state(forCPU: 0), DeepClockAdmissionSlot.admittedState)
      let proof = table.proof(forCPU: 0)
      XCTAssertEqual(proof?.evidence, .clockDefinition)
      XCTAssertEqual(proof?.frequency, 1_000_000_000)
      for cpu in 1..<8 {
        XCTAssertEqual(table.state(forCPU: cpu), 0)
        XCTAssertNil(table.proof(forCPU: cpu))
      }
    }
  }

  func testBindingRefusesStorageThatCannotHoldTheBootCPU() {
    func refused(
      storage: UnsafeMutableBufferPointer<DeepClockAdmissionSlot>, frequency: UInt64, bootCPU: Int
    ) -> Bool {
      guard case .some = unsafe DeepMachineClockAdmission(
        storage: storage, frequency: frequency, bootCPU: bootCPU)
      else { return true }
      return false
    }

    var slots = Array(repeating: DeepClockAdmissionSlot(), count: 2)
    slots.withUnsafeMutableBufferPointer { storage in
      XCTAssertTrue(refused(storage: storage, frequency: 1_000_000_000, bootCPU: 2))
      XCTAssertTrue(refused(storage: storage, frequency: 1_000_000_000, bootCPU: -1))
      XCTAssertTrue(refused(storage: storage, frequency: 0, bootCPU: 0))
    }
  }

  func testRecordedAdmissionReconstructsTheExactProof() throws {
    try withMachineTable { table in
      let machine = ScriptedMachine()
      var sequencer = try XCTUnwrap(DeepCounterRoundSequencer())
      let proof = try XCTUnwrap(machine.proof(cpu: 5, sequencer: &sequencer))
      XCTAssertNil(table.record(cpu: 5, outcome: .admitted(proof)))
      XCTAssertEqual(table.proof(forCPU: 5), proof)
      XCTAssertEqual(table.state(forCPU: 5), DeepClockAdmissionSlot.admittedState)
    }
  }

  func testRefusalOutcomesAreRecordedWithDistinctStates() throws {
    try withMachineTable { table in
      XCTAssertNil(table.record(cpu: 1, outcome: .noAnswer))
      XCTAssertNil(table.record(cpu: 2, outcome: .outsideBracket))
      XCTAssertNil(table.record(cpu: 3, outcome: .notAdvancing))
      XCTAssertEqual(table.state(forCPU: 1), DeepClockAdmissionSlot.refusedNoAnswer)
      XCTAssertEqual(table.state(forCPU: 2), DeepClockAdmissionSlot.refusedOutsideBracket)
      XCTAssertEqual(table.state(forCPU: 3), DeepClockAdmissionSlot.refusedNotAdvancing)
      XCTAssertNil(table.proof(forCPU: 1))
    }
  }

  func testRefusedCPUMayBeRetriedAndAdmittedLater() throws {
    try withMachineTable { table in
      XCTAssertNil(table.record(cpu: 4, outcome: .noAnswer))
      XCTAssertEqual(table.state(forCPU: 4), DeepClockAdmissionSlot.refusedNoAnswer)
      let machine = ScriptedMachine()
      var sequencer = try XCTUnwrap(DeepCounterRoundSequencer())
      let proof = try XCTUnwrap(machine.proof(cpu: 4, sequencer: &sequencer))
      XCTAssertNil(table.record(cpu: 4, outcome: .admitted(proof)))
      XCTAssertEqual(table.proof(forCPU: 4), proof)
    }
  }

  func testAdmittedCPUCannotBeRecordedAgainInTheSameEpoch() throws {
    try withMachineTable { table in
      let machine = ScriptedMachine()
      var sequencer = try XCTUnwrap(DeepCounterRoundSequencer())
      let proof = try XCTUnwrap(machine.proof(cpu: 6, sequencer: &sequencer))
      XCTAssertNil(table.record(cpu: 6, outcome: .admitted(proof)))
      XCTAssertEqual(table.record(cpu: 6, outcome: .admitted(proof)), .alreadyAdmitted)
      // Even a refusal cannot erase admitted membership: the epoch's
      // evidence is stable within one epoch.
      XCTAssertEqual(table.record(cpu: 6, outcome: .noAnswer), .alreadyAdmitted)
      XCTAssertEqual(table.proof(forCPU: 6), proof)
      // The boot CPU's definition is equally stable.
      XCTAssertEqual(table.record(cpu: 0, outcome: .outsideBracket), .alreadyAdmitted)
    }
  }

  func testForeignFrequencyProofIsNotRecorded() throws {
    try withMachineTable(frequency: 24_000_000) { table in
      let machine = ScriptedMachine()
      var sequencer = try XCTUnwrap(DeepCounterRoundSequencer())
      // The proof is real rendezvous evidence — measured at a frequency
      // that is not this table's epoch, which is exactly what a clock
      // restart would leave behind.
      let foreign = try XCTUnwrap(machine.proof(cpu: 2, sequencer: &sequencer))
      XCTAssertEqual(table.record(cpu: 2, outcome: .admitted(foreign)), .foreignEpoch)
      XCTAssertEqual(table.state(forCPU: 2), 0)
      XCTAssertEqual(table.record(cpu: 2, outcome: .invalidFrequency), .foreignEpoch)
    }
  }

  /// Membership evidence is CPU-bound at the table boundary. A genuine
  /// rendezvous proof for one CPU cannot be recorded as membership of
  /// another, because epoch evidence is execution evidence rather than a
  /// transferable machine-wide fact.
  func testProofForAnotherCPUIsNotRecorded() throws {
    try withMachineTable { table in
      let machine = ScriptedMachine()
      var sequencer = try XCTUnwrap(DeepCounterRoundSequencer())
      let proof = try XCTUnwrap(machine.proof(cpu: 2, sequencer: &sequencer))
      XCTAssertEqual(table.record(cpu: 3, outcome: .admitted(proof)), .proofCPUMismatch)
      XCTAssertEqual(table.state(forCPU: 3), 0)
      XCTAssertNil(table.proof(forCPU: 3))
      XCTAssertEqual(table.state(forCPU: 2), 0)
      XCTAssertNil(table.proof(forCPU: 2))
    }
  }

  func testRoundExhaustionLeavesTheCPUUnmeasured() throws {
    try withMachineTable { table in
      XCTAssertEqual(table.record(cpu: 3, outcome: .roundsExhausted), .unmeasurable)
      XCTAssertEqual(table.state(forCPU: 3), 0)
      XCTAssertNil(table.proof(forCPU: 3))
    }
  }

  func testOutOfRangeCPURecordsNothing() throws {
    try withMachineTable { table in
      XCTAssertEqual(table.record(cpu: 8, outcome: .noAnswer), .cpuOutOfRange)
      XCTAssertEqual(table.record(cpu: -1, outcome: .noAnswer), .cpuOutOfRange)
      XCTAssertNil(table.state(forCPU: 8))
      XCTAssertNil(table.proof(forCPU: -1))
    }
  }

  func testAdmittedCPUsAreListedInIncreasingOrder() throws {
    try withMachineTable { table in
      var firstRound = UInt64(1)
      for cpu in [1, 3, 6] {
        // Admittance evidence is recorded exactly as the rendezvous
        // produced it; rounds need only be distinct and increasing here
        // because each CPU pair owns its own exchange in machine
        // composition.
        guard let proof = admitScriptedProof(
          cpu: cpu, frequency: 1_000_000_000, firstRound: firstRound)
        else { return XCTFail("scripted admission must succeed") }
        firstRound &+= 2
        XCTAssertNil(table.record(cpu: cpu, outcome: .admitted(proof)))
      }
      XCTAssertNil(table.record(cpu: 2, outcome: .outsideBracket))
      var output = Array(repeating: -1, count: 8)
      let selection = output.withUnsafeMutableBufferPointer { table.admittedCPUs(into: $0) }
      // Boot CPU plus the three admitted secondaries, ordered.
      XCTAssertEqual(selection.written, 4)
      XCTAssertEqual(selection.admitted, 4)
      XCTAssertFalse(selection.truncated)
      XCTAssertEqual(Array(output.prefix(4)), [0, 1, 3, 6])
    }
  }

  func testAdmittedCPUsTruncationIsExact() throws {
    try withMachineTable { table in
      guard let proof = admitScriptedProof(cpu: 1, frequency: 1_000_000_000, firstRound: 1)
      else { return XCTFail("scripted admission must succeed") }
      XCTAssertNil(table.record(cpu: 1, outcome: .admitted(proof)))
      var output = Array(repeating: -1, count: 1)
      // The boot CPU fills the one-element output; the remaining admission
      // is exact truncation evidence in the count, never a silent drop.
      let selection = output.withUnsafeMutableBufferPointer { table.admittedCPUs(into: $0) }
      XCTAssertEqual(selection.written, 1)
      XCTAssertEqual(selection.admitted, 2)
      XCTAssertTrue(selection.truncated)
      XCTAssertEqual(output, [0])
    }
  }

  // MARK: Refresh participation lifecycle

  func testRefreshParticipationStartsWithExecutionAndWithholdingKeepsMembership() throws {
    try withMachineTable { table in
      XCTAssertEqual(table.refreshParticipation(forCPU: 0), .participating)
      XCTAssertEqual(table.refreshParticipation(forCPU: 2), .unproven)
      XCTAssertEqual(table.refreshParticipation(forCPU: 8), .outOfRange)

      guard let proof = admitScriptedProof(cpu: 2, frequency: 1_000_000_000, firstRound: 1)
      else { return XCTFail("scripted admission must succeed") }
      XCTAssertNil(table.record(cpu: 2, outcome: .admitted(proof)))
      XCTAssertEqual(table.refreshParticipation(forCPU: 2), .participating)

      XCTAssertEqual(table.withholdRefreshParticipant(cpu: 2), .withheld)
      XCTAssertEqual(table.refreshParticipation(forCPU: 2), .withheld)
      // Offline participation evidence never erases counter-epoch membership.
      XCTAssertEqual(table.proof(forCPU: 2), proof)
      XCTAssertEqual(table.withholdRefreshParticipant(cpu: 2), .alreadyWithheld)
      XCTAssertEqual(table.refreshParticipation(forCPU: 2), .withheld)
    }
  }

  func testRefreshWithholdingRefusalsAreExactAndMutateNothing() throws {
    try withMachineTable { table in
      XCTAssertEqual(table.withholdRefreshParticipant(cpu: 3), .unproven)
      XCTAssertEqual(table.refreshParticipation(forCPU: 3), .unproven)
      XCTAssertEqual(table.withholdRefreshParticipant(cpu: 8), .cpuOutOfRange)
      XCTAssertEqual(table.withholdRefreshParticipant(cpu: -1), .cpuOutOfRange)
      XCTAssertNil(table.state(forCPU: 8))
    }
  }

  func testRefreshParticipantSelectionExcludesOnlyWithheldMembership() throws {
    try withMachineTable { table in
      var firstRound = UInt64(1)
      for cpu in [1, 3, 6] {
        guard let proof = admitScriptedProof(
          cpu: cpu, frequency: 1_000_000_000, firstRound: firstRound)
        else { return XCTFail("scripted admission must succeed") }
        firstRound &+= 2
        XCTAssertNil(table.record(cpu: cpu, outcome: .admitted(proof)))
      }
      XCTAssertEqual(table.withholdRefreshParticipant(cpu: 3), .withheld)
      XCTAssertNil(table.record(cpu: 4, outcome: .noAnswer))

      var admittedOutput = Array(repeating: -1, count: 8)
      let admitted = admittedOutput.withUnsafeMutableBufferPointer {
        table.admittedCPUs(into: $0)
      }
      XCTAssertEqual(admitted.admitted, 4)
      XCTAssertEqual(Array(admittedOutput.prefix(4)), [0, 1, 3, 6])

      var participantOutput = Array(repeating: -1, count: 8)
      let participants = participantOutput.withUnsafeMutableBufferPointer {
        table.refreshParticipantCPUs(into: $0)
      }
      XCTAssertEqual(participants.written, 3)
      XCTAssertEqual(participants.participants, 3)
      XCTAssertFalse(participants.truncated)
      XCTAssertEqual(Array(participantOutput.prefix(3)), [0, 1, 6])

      var shortOutput = Array(repeating: -1, count: 1)
      let short = shortOutput.withUnsafeMutableBufferPointer {
        table.refreshParticipantCPUs(into: $0)
      }
      XCTAssertEqual(short.written, 1)
      XCTAssertEqual(short.participants, 3)
      XCTAssertTrue(short.truncated)
      XCTAssertEqual(shortOutput, [0])
    }
  }

  // MARK: Joined admission composition

  func testJoinedAdmissionRecordsWithoutSeparateCallerWork() throws {
    try withMachineTable { table in
      let pair = AdmissionPair()
      var sequencer = try XCTUnwrap(DeepCounterRoundSequencer())
      let peer = Thread {
        _ = pair.exchange.answerCheck(
          counter: { pair.ticks() },
          waiting: { !pair.done.load(ordering: .acquiring) })
      }
      peer.start()
      let deadline = pair.ticks() + 5_000_000_000
      let result = deepAdmitSecondaryClockCPU(
        into: table, cpu: 2, exchange: pair.exchange, sequencer: &sequencer,
        counter: { pair.ticks() }, waiting: { pair.ticks() < deadline })
      pair.done.store(true, ordering: .releasing)
      XCTAssertNil(result.recording)
      guard case .admitted(let proof) = result.outcome else {
        return XCTFail("joined admission must admit a synchronized peer")
      }
      // The table's reconstructed proof is the admission's own evidence:
      // nothing about the CPU's membership exists outside the machine
      // record.
      XCTAssertEqual(table.proof(forCPU: 2), proof)
    }
  }

  func testJoinedAdmissionRecordsRefusalEvidence() throws {
    try withMachineTable { table in
      let exchange = CounterExchange()
      var sequencer = try XCTUnwrap(DeepCounterRoundSequencer())
      var looks = 0
      let result = deepAdmitSecondaryClockCPU(
        into: table, cpu: 5, exchange: exchange, sequencer: &sequencer,
        counter: { 0 }, waiting: { looks += 1; return looks < 8 })
      XCTAssertEqual(result.outcome, .noAnswer)
      XCTAssertNil(result.recording)
      XCTAssertEqual(table.state(forCPU: 5), DeepClockAdmissionSlot.refusedNoAnswer)
    }
  }
}

/// Run one scripted rendezvous admission on a private exchange and return
/// its proof. Used where a test needs exact rendezvous evidence for one CPU
/// without standing up the full threaded harness.
@available(macOS 15, *)
private func admitScriptedProof(
  cpu: Int, frequency: UInt64, firstRound: UInt64
) -> DeepCounterEpochProof? {
  guard var sequencer = DeepCounterRoundSequencer(firstRound: firstRound) else { return nil }
  let machine = ScriptedMachine()
  return machine.proof(cpu: cpu, frequency: frequency, sequencer: &sequencer)
}
