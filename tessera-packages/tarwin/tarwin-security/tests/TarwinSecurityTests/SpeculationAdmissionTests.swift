import XCTest

@testable import TarwinSecurity

private let everyClass = SpeculativeMitigations(rawValue: 0xFF)
private let n1 = CpuModelIdentifier.aarch64(implementer: 0x41, part: 0xD0C, variant: 4, revision: 1)
private let e1 = CpuModelIdentifier.aarch64(implementer: 0x41, part: 0xD4A, variant: 1, revision: 1)
private let a510 = CpuModelIdentifier.aarch64(implementer: 0x41, part: 0xD46, variant: 0, revision: 2)
private let x3 = CpuModelIdentifier.aarch64(implementer: 0x41, part: 0xD4E, variant: 1, revision: 0)

private func admit(
  architecture: CpuArchitecture = .aarch64, train: UInt32 = 26, running: UInt32 = 26,
  _ cpus: [CpuSpeculationState]
) -> MachineSpeculationPolicy? {
  let table = seedMitigationTable(train: train)
  return cpus.withUnsafeBufferPointer {
    bootSpeculationAdmission(architecture, table: table, runningTrain: running, cpus: $0)
  }
}

final class SpeculationAdmissionTests: XCTestCase {
  func testMachineOfKnownFullyMitigatedCpusIsAdmitted() {
    let active = everyClass.subtracting(.coreScheduling)
    let policy = admit([
      CpuSpeculationState(identifier: a510, active: active),
      CpuSpeculationState(identifier: a510, active: active),
      CpuSpeculationState(identifier: x3, active: active),
    ])
    XCTAssertEqual(
      policy,
      MachineSpeculationPolicy(
        processPredictorBarrier: true, coreScheduling: false,
        branchHistoryClearOnUserEntry: true, returnStackFillOnUserEntry: true,
        guestEntryFlush: true, guestExitFlush: true))
  }

  func testOneUnknownCpuRefusesTheMachine() {
    let unknown = CpuModelIdentifier.aarch64(implementer: 0x41, part: 0x999, variant: 0, revision: 0)
    XCTAssertNil(
      admit([
        CpuSpeculationState(identifier: n1, active: everyClass),
        CpuSpeculationState(identifier: unknown, active: everyClass),
        CpuSpeculationState(identifier: n1, active: everyClass),
      ]))
  }

  func testOneCpuMissingAnyRequiredClassRefusesTheMachine() {
    for bit in 0..<7 {
      let short = everyClass.subtracting(SpeculativeMitigations(rawValue: 1 << UInt64(bit)))
      // The weak CPU is refused wherever it sits, including after a CPU of
      // the same model that was complete.
      for position in 0..<3 {
        var cpus = [CpuSpeculationState](
          repeating: CpuSpeculationState(identifier: n1, active: everyClass), count: 3)
        cpus[position] = CpuSpeculationState(identifier: n1, active: short)
        XCTAssertNil(admit(cpus), "class \(bit) missing on CPU \(position)")
      }
    }
  }

  func testThreadedCoreAnywhereMakesCoreSchedulingMachineWide() {
    let withoutCoreScheduling = everyClass.subtracting(.coreScheduling)
    // A threaded core that does not report core scheduling is refused.
    XCTAssertNil(
      admit([
        CpuSpeculationState(identifier: n1, active: withoutCoreScheduling),
        CpuSpeculationState(identifier: e1, active: withoutCoreScheduling),
      ]))
    let policy = admit([
      CpuSpeculationState(identifier: n1, active: withoutCoreScheduling),
      CpuSpeculationState(identifier: e1, active: everyClass),
    ])
    XCTAssertEqual(policy?.coreScheduling, true)
  }

  func testAdmissionUnionsDynamicObligationsAcrossHeterogeneousCpus() {
    // Neither core alone needs every dynamic operation. Because threads and
    // virtual CPUs may migrate, admission publishes the union rather than
    // attributing a boundary to the core that happened to boot first.
    var table = CpuMitigationTable(train: 26)
    XCTAssertTrue(
      table.append(
        CpuMitigationRow(
          architecture: .aarch64, armImplementer: 0x41, armPart: 0xF01,
          required: [.branchHistoryClearOnEntry], vulnerableToSiblingLeak: false)))
    XCTAssertTrue(
      table.append(
        CpuMitigationRow(
          architecture: .aarch64, armImplementer: 0x41, armPart: 0xF02,
          required: [.guestEntryFlush, .guestExitFlush], vulnerableToSiblingLeak: false)))
    let first = CpuModelIdentifier.aarch64(implementer: 0x41, part: 0xF01, variant: 0, revision: 0)
    let second = CpuModelIdentifier.aarch64(implementer: 0x41, part: 0xF02, variant: 0, revision: 0)
    let policy = cpusWithTable(table, [
      CpuSpeculationState(identifier: first, active: [.branchHistoryClearOnEntry, .userIndexMasking]),
      CpuSpeculationState(identifier: second, active: [.guestEntryFlush, .guestExitFlush, .userIndexMasking]),
    ])
    XCTAssertEqual(policy?.branchHistoryClearOnUserEntry, true)
    XCTAssertEqual(policy?.returnStackFillOnUserEntry, false)
    XCTAssertEqual(policy?.processPredictorBarrier, false)
    XCTAssertEqual(policy?.guestEntryFlush, true)
    XCTAssertEqual(policy?.guestExitFlush, true)
  }

  private func cpusWithTable(
    _ table: CpuMitigationTable, _ cpus: [CpuSpeculationState]
  ) -> MachineSpeculationPolicy? {
    cpus.withUnsafeBufferPointer {
      bootSpeculationAdmission(.aarch64, table: table, runningTrain: 26, cpus: $0)
    }
  }

  func testTransferOperationMappingAndCompletionProof() {
    let policy = MachineSpeculationPolicy(
      processPredictorBarrier: true, coreScheduling: true,
      branchHistoryClearOnUserEntry: true, returnStackFillOnUserEntry: true,
      guestEntryFlush: true, guestExitFlush: true)
    XCTAssertEqual(
      speculationTransferOperations(policy: policy, transfer: .userEntry),
      [.branchHistoryClear, .returnStackFill])
    XCTAssertEqual(
      speculationTransferOperations(policy: policy, transfer: .processSwitch(sameJob: false)),
      [.processPredictorBarrier])
    XCTAssertEqual(
      speculationTransferOperations(policy: policy, transfer: .processSwitch(sameJob: true)),
      [])
    XCTAssertEqual(
      speculationTransferOperations(policy: policy, transfer: .guestEntry), [.guestBufferFlush])
    XCTAssertEqual(
      speculationTransferOperations(policy: policy, transfer: .guestExit), [.guestBufferFlush])

    XCTAssertFalse(
      speculationTransferOperationsSatisfied(
        policy: policy, transfer: .userEntry, completed: [.branchHistoryClear]))
    XCTAssertTrue(
      speculationTransferOperationsSatisfied(
        policy: policy, transfer: .userEntry,
        completed: [.branchHistoryClear, .returnStackFill, .processPredictorBarrier]))
    XCTAssertFalse(
      speculationTransferOperationsSatisfied(
        policy: policy, transfer: .processSwitch(sameJob: false), completed: []))
    XCTAssertTrue(
      speculationTransferOperationsSatisfied(
        policy: policy, transfer: .processSwitch(sameJob: true), completed: []))
    XCTAssertFalse(
      speculationTransferOperationsSatisfied(
        policy: policy, transfer: .guestExit, completed: [.branchHistoryClear]))
    XCTAssertTrue(
      speculationTransferOperationsSatisfied(
        policy: policy, transfer: .guestExit, completed: [.guestBufferFlush]))
  }

  func testMachineTransferContractPreservesPerModelDecisionParity() {
    // The machine-level contract is a conservative transport of the existing
    // per-model decisions, not a second interpretation of them. Compare every
    // job-sharing and sibling shape rather than asserting one example.
    for barrier in [false, true] {
      for siblingLeak in [false, true] {
        let required: SpeculativeMitigations = barrier ? [.processPredictorBarrier] : []
        let model = CpuSecurityModel(
          architecture: .aarch64, required: required, vulnerableToSiblingLeak: siblingLeak)
        let policy = MachineSpeculationPolicy(
          processPredictorBarrier: barrier, coreScheduling: siblingLeak,
          branchHistoryClearOnUserEntry: false, returnStackFillOnUserEntry: false,
          guestEntryFlush: false, guestExitFlush: false)
        for sameJob in [false, true] {
          XCTAssertEqual(
            !speculationTransferOperations(
              policy: policy, transfer: .processSwitch(sameJob: sameJob)).isEmpty,
            processSwitchNeedsPredictorBarrier(sameJob: sameJob, model: model))
        }
        for firstJob in [UInt64?.none, .some(1), .some(2)] {
          for secondJob in [UInt64?.none, .some(1), .some(2)] {
            XCTAssertEqual(
              speculationSiblingPairAllowed(
                policy: policy, firstJob: firstJob, secondJob: secondJob),
              siblingPairAllowed(model: model, firstJob: firstJob, secondJob: secondJob))
          }
        }
      }
    }
  }

  func testMachinePolicyOwnsSiblingPlacement() {
    let relaxed = MachineSpeculationPolicy(
      processPredictorBarrier: false, coreScheduling: false,
      branchHistoryClearOnUserEntry: false, returnStackFillOnUserEntry: false,
      guestEntryFlush: false, guestExitFlush: false)
    let strict = MachineSpeculationPolicy(
      processPredictorBarrier: false, coreScheduling: true,
      branchHistoryClearOnUserEntry: false, returnStackFillOnUserEntry: false,
      guestEntryFlush: false, guestExitFlush: false)
    XCTAssertTrue(speculationSiblingPairAllowed(policy: relaxed, firstJob: 1, secondJob: 2))
    XCTAssertTrue(speculationSiblingPairAllowed(policy: strict, firstJob: 1, secondJob: 1))
    XCTAssertTrue(speculationSiblingPairAllowed(policy: strict, firstJob: 1, secondJob: nil))
    XCTAssertTrue(speculationSiblingPairAllowed(policy: strict, firstJob: nil, secondJob: 2))
    XCTAssertFalse(speculationSiblingPairAllowed(policy: strict, firstJob: 1, secondJob: 2))
  }

  func testEmptyMachineWrongArchitectureAndOtherTrainAreRefused() {
    let cpu = CpuSpeculationState(identifier: n1, active: everyClass)
    XCTAssertNil(admit([]))
    XCTAssertNil(admit(architecture: .x64, [cpu]))
    XCTAssertNil(admit(train: 26, running: 27, [cpu]))
    XCTAssertNotNil(admit([cpu]))
  }

  func testAdmissionAtManyCpuScale() {
    // 4,096 cores alternating between two models, so the previous-identity
    // shortcut never applies and every CPU searches the table.
    let cpus = (0..<4_096).map {
      CpuSpeculationState(identifier: $0 % 2 == 0 ? n1 : x3, active: everyClass)
    }
    var best = UInt64.max
    for _ in 0..<3 {
      let start = DispatchTime.now().uptimeNanoseconds
      for _ in 0..<5 { XCTAssertNotNil(admit(cpus)) }
      best = min(best, DispatchTime.now().uptimeNanoseconds - start)
    }
    XCTAssertLessThan(best, 2_000_000_000, "speculation admission at 4096 CPUs")
  }
}
