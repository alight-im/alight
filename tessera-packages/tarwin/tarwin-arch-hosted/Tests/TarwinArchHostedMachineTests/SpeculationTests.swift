import KCore
import XCTest

@testable import TarwinArchHostedMachine

final class SpeculationTests: XCTestCase {
  /// A model whose user history steers the kernel and that reports nothing
  /// that would help: only the table can answer for it.
  private func exposed(_ identifier: UInt32, depth: UInt16) -> HostedProcessorModel {
    HostedProcessorModel(
      identifier: identifier, isolatesPrivilege: false, hasHistoryClear: false,
      hasPredictionBarrier: true, historyDepth: depth)
  }

  /// What a kernel branch inside a system call's handler could be steered
  /// to after user code trained the predictor.
  private func kernelTargetSeenInHandler(_ machine: HostedMachine, origin: HostedExceptionOrigin = .user) -> UInt64? {
    let seen = Recorder<UInt64?>()
    machine.setExceptionHandler { _, _, _ in seen.append(machine.userSteeredKernelBranchTarget) }
    machine.runUserBranches(target: 0xBAD)
    var frame = HostedTrapFrame(origin: origin)
    machine.takeException(&frame, cause: origin == .user ? .systemCall : .breakpoint)
    return seen.values.first ?? nil
  }

  func testUserTrainingSteersTheKernelUntilTheCPUIsAdmitted() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let row = try XCTUnwrap(HostedSpeculationModelTable.row(at: 1))
    machine.installProcessorModel(exposed(row.identifier, depth: row.sequenceLength))
    machine.run(cpu: 0) {
      XCTAssertNil(machine.entrySpeculationControl)
      // Unmitigated, the model does leak: this is what the entry is for.
      XCTAssertEqual(kernelTargetSeenInHandler(machine), 0xBAD)
      XCTAssertEqual(machine.entryHistoryClearCount, 0)
      XCTAssertEqual(machine.admitSpeculation(), .mitigated(.branchSequence(row.sequenceLength)))
      XCTAssertNil(kernelTargetSeenInHandler(machine))
      XCTAssertEqual(machine.entryHistoryClearCount, 1)
      // A kernel-to-kernel exception has no user history to clear.
      _ = kernelTargetSeenInHandler(machine, origin: .kernel)
      XCTAssertEqual(machine.entryHistoryClearCount, 1)
    }
  }

  /// A CPU already online but not yet admitted has resolved nothing that
  /// depends on its model, so reconfiguring the machine's hardware applies
  /// to it at once: an exposed model's user training steers the kernel
  /// before admission even when the CPU came online before the install.
  func testInstallOnAnUnadmittedOnlineCPUTakesEffectAtOnce() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let row = try XCTUnwrap(HostedSpeculationModelTable.row(at: 1))
    machine.run(cpu: 0) {
      machine.installProcessorModel(exposed(row.identifier, depth: row.sequenceLength))
      XCTAssertNil(machine.entrySpeculationControl)
      XCTAssertEqual(kernelTargetSeenInHandler(machine), 0xBAD)
      XCTAssertEqual(machine.admitSpeculation(), .mitigated(.branchSequence(row.sequenceLength)))
      XCTAssertNil(kernelTargetSeenInHandler(machine))
    }
  }

  func testEveryTableRowClearsTheHistoryOfItsModel() throws {
    for index in 0..<HostedSpeculationModelTable.count {
      let row = try XCTUnwrap(HostedSpeculationModelTable.row(at: index))
      XCTAssertEqual(HostedSpeculationModelTable.lookup(identifier: row.identifier), row)
      let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
      // A zero row is a model known not to be exposed.
      var model = exposed(row.identifier, depth: max(row.sequenceLength, 1))
      model.isolatesPrivilege = row.sequenceLength == 0
      machine.installProcessorModel(model)
      machine.run(cpu: 0) {
        guard case .mitigated = machine.admitSpeculation() else { return XCTFail("row \(index) not admitted") }
        XCTAssertNil(kernelTargetSeenInHandler(machine), "row \(index)")
      }
    }
    XCTAssertNil(HostedSpeculationModelTable.row(at: HostedSpeculationModelTable.count))
  }

  func testASequenceShorterThanTheHistoryLeavesUserHistoryBehind() throws {
    // Why the table is per model: the same sequence on a CPU that
    // remembers more does not clear it.
    let row = try XCTUnwrap(HostedSpeculationModelTable.row(at: 1))
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    machine.installProcessorModel(exposed(row.identifier, depth: row.sequenceLength + 1))
    machine.run(cpu: 0) {
      machine.admitSpeculation()
      XCTAssertEqual(kernelTargetSeenInHandler(machine), 0xBAD)
    }
  }

  func testAdmissionPrefersWhatTheHardwareReportsAndRefusesWhatItCannotMitigate() {
    var model = exposed(0xFFFF_0000, depth: 64)
    XCTAssertEqual(hostedSpeculationAdmission(model), .unsupported(.unknownBranchHistoryExposure))
    model.hasHistoryClear = true
    XCTAssertEqual(hostedSpeculationAdmission(model), .mitigated(.clearInstruction))
    model.isolatesPrivilege = true
    XCTAssertEqual(hostedSpeculationAdmission(model), .mitigated(.none))
    model.hasPredictionBarrier = false
    XCTAssertEqual(hostedSpeculationAdmission(model), .unsupported(.noPredictionBarrier))
  }

  func testAnUnsupportedCPUGetsNoControlAndTheClearInstructionClearsAnyDepth() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    machine.installProcessorModel(exposed(0xFFFF_0000, depth: 500))
    machine.run(cpu: 0) {
      XCTAssertEqual(machine.admitSpeculation(), .unsupported(.unknownBranchHistoryExposure))
      XCTAssertNil(machine.entrySpeculationControl)
      var model = exposed(0xFFFF_0000, depth: 500)
      model.hasHistoryClear = true
      machine.installProcessorModel(model)
      XCTAssertEqual(machine.admitSpeculation(), .mitigated(.clearInstruction))
      XCTAssertNil(kernelTargetSeenInHandler(machine))
    }
    XCTAssertNil(machine.admitSpeculation(), "a host thread is no CPU")
  }

  func testAnIsolatedCPUNeedsNothingAtEntry() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    machine.run(cpu: 0) {
      XCTAssertEqual(machine.admitSpeculation(), .mitigated(HostedEntrySpeculationControl.none))
      XCTAssertNil(kernelTargetSeenInHandler(machine))
      XCTAssertEqual(machine.entryHistoryClearCount, 0, "nothing was spent on it")
    }
  }

  func testTrainingCrossesToTheNextProcessOnlyWithinOneJob() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 2))
    machine.run(cpu: 0) {
      machine.admitSpeculation()
      machine.runUserBranches(target: 0x1111)
      XCTAssertFalse(machine.crossProcessBoundary(fromJob: 7, toJob: 7))
      XCTAssertEqual(machine.inheritedUserBranchTarget, 0x1111, "one job: no barrier, the training stays")
      XCTAssertTrue(machine.crossProcessBoundary(fromJob: 7, toJob: 8))
      XCTAssertNil(machine.inheritedUserBranchTarget)
      // An unknown job is never evidence of sharing one.
      machine.runUserBranches(target: 0x2222)
      XCTAssertTrue(machine.crossProcessBoundary(fromJob: 0, toJob: 0))
      XCTAssertNil(machine.inheritedUserBranchTarget)
      XCTAssertEqual(machine.predictionBarrierCount, 2)
      machine.runUserBranches(target: 0x3333)
    }
    machine.run(cpu: 1) {
      XCTAssertNil(machine.inheritedUserBranchTarget, "a predictor belongs to its CPU")
      XCTAssertEqual(machine.predictionBarrierCount, 0)
    }
    XCTAssertTrue(hostedProcessPredictionBarrierRequired(fromJob: 1, toJob: 0))
    XCTAssertFalse(machine.predictionBarrier(), "a host thread is no CPU")
  }

  func testACPUWithoutABarrierCannotTakeOne() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    var model = HostedProcessorModel.isolated
    model.hasPredictionBarrier = false
    machine.installProcessorModel(model)
    machine.run(cpu: 0) {
      XCTAssertEqual(machine.admitSpeculation(), .unsupported(.noPredictionBarrier))
      machine.runUserBranches(target: 0x1111)
      XCTAssertFalse(machine.crossProcessBoundary(fromJob: 1, toJob: 2))
      XCTAssertEqual(machine.inheritedUserBranchTarget, 0x1111)
    }
  }
}
