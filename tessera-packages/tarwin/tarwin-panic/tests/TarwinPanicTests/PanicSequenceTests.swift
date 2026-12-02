import XCTest

@testable import TarwinPanic

final class PanicSequenceTests: XCTestCase {
  private let cause = PanicCause.kernelFault(cpu: 1, pc: 0x4000, address: 0x18, syndrome: 7)

  func testStopsOtherCPUsThenWritesTheRecordThenResets() {
    let machine = Machine(cpus: 4)
    let outcome = machine.panic(cause, on: 1)
    XCTAssertEqual(outcome.role, .owner)
    XCTAssertEqual(outcome.cause, cause)
    XCTAssertEqual(outcome.stoppedCPUs, 3)
    XCTAssertEqual(outcome.unresponsiveCPUs, 0)
    XCTAssertEqual(outcome.record, .ramAndFirmware)
    XCTAssertTrue(outcome.resetRequested)
    XCTAssertEqual(machine.journal.steps, ["watchdog", "publish", "stop-all", "record", "reset"])
    XCTAssertEqual(machine.recordedCause, cause)
    XCTAssertEqual(
      machine.recordedStatuses,
      [.captured(.interrupt), .captured(.panicking), .captured(.interrupt), .captured(.interrupt)])
    XCTAssertEqual(machine.published, [cause])
    XCTAssertTrue(machine.forced.isEmpty)
    XCTAssertTrue(machine.state.pointee.isPanicking)
    XCTAssertEqual(machine.state.pointee.owningCPU, 1)
  }

  func testThePanickingCPUIsMaskedAndCapturedBeforeAnyOtherCPUIsDisturbed() {
    let machine = Machine(cpus: 3)
    _ = machine.panic(cause, on: 2)
    XCTAssertEqual(machine.journal.first, "mask 2")
    let own = machine.journal.firstIndex(of: "capture 2")!
    let stop = machine.journal.firstIndex(of: "stop-all")!
    XCTAssertLessThan(own, stop)
    // Its registers are in the record's capture.
    XCTAssertEqual(machine.areaPointer.pointee.frame(cpu: 2, index: 0), 0x1002)
  }

  func testACPUWithInterruptsMaskedIsStoppedByNMI() {
    let machine = Machine(cpus: 4)
    machine.masked = [2]
    let outcome = machine.panic(cause, on: 0)
    XCTAssertEqual(machine.forced, [2], "only the CPU that did not answer is forced")
    XCTAssertEqual(outcome.stoppedCPUs, 3)
    XCTAssertEqual(machine.recordedStatuses[2], .captured(.nonMaskable))
    XCTAssertEqual(machine.recordedStatuses[3], .captured(.interrupt))
  }

  func testAnUnstoppableCPUDoesNotPreventTheRecordOrTheReset() {
    let machine = Machine(cpus: 4)
    machine.dead = [3]
    let outcome = machine.panic(cause, on: 0)
    XCTAssertEqual(outcome.stoppedCPUs, 2)
    XCTAssertEqual(outcome.unresponsiveCPUs, 1)
    XCTAssertEqual(machine.recordedStatuses[3], .unresponsive)
    XCTAssertEqual(outcome.record, .ramAndFirmware)
    XCTAssertEqual(machine.journal.steps.suffix(2), ["record", "reset"])
    // If it wakes after the record was fixed, it still parks, and changes nothing.
    XCTAssertTrue(machine.stop(3, .nonMaskable))
    XCTAssertEqual(machine.areaPointer.pointee.status(cpu: 3), .unresponsive)
  }

  func testTheWaitIsBoundedEvenWhenTheClockHasStopped() {
    let machine = Machine(cpus: 2)
    machine.dead = [1]
    machine.clockRunning = false
    machine.budget = PanicStopBudget(
      interruptNanoseconds: 1_000, forcedNanoseconds: 1_000, pollLimit: 500)!
    let outcome = machine.panic(cause, on: 0)
    XCTAssertTrue(outcome.resetRequested)
    XCTAssertEqual(machine.relaxes, 1_000, "both phases ran out their poll bound")
  }

  func testOfflineCPUsAreNeitherWaitedForNorReportedUnresponsive() {
    let machine = Machine(cpus: 4)
    machine.offline = [1, 3]
    let outcome = machine.panic(cause, on: 0)
    XCTAssertEqual(outcome.stoppedCPUs, 1)
    XCTAssertEqual(outcome.unresponsiveCPUs, 0)
    XCTAssertEqual(machine.recordedStatuses[1], .offline)
    XCTAssertEqual(machine.relaxes, 0)
    XCTAssertTrue(machine.forced.isEmpty)
  }

  func testAUniprocessorPanicSendsNoStop() {
    let machine = Machine(cpus: 1)
    let outcome = machine.panic(cause, on: 0)
    XCTAssertEqual(machine.journal.steps, ["watchdog", "publish", "record", "reset"])
    XCTAssertEqual(outcome.stoppedCPUs, 0)
  }

  func testASecondCPUPanickingLaterParksUnderTheFirstCause() {
    let machine = Machine(cpus: 3)
    machine.dead = [1, 2]
    machine.budget = PanicStopBudget(interruptNanoseconds: 1, forcedNanoseconds: 1, pollLimit: 1)!
    _ = machine.panic(cause, on: 0)
    let parked = machine.panic(.assertion(cpu: 2, pc: 0x9, site: 4), on: 2)
    XCTAssertEqual(parked.role, .parked(owner: 0))
    XCTAssertNil(parked.record)
    XCTAssertFalse(parked.resetRequested)
    XCTAssertEqual(machine.published, [cause], "the record's cause is the first")
    XCTAssertEqual(machine.journal.steps.filter { $0 == "reset" }.count, 1)
  }

  func testAConcurrentPanickerCountsAsStoppedAndIsInTheRecord() {
    // CPU 1 ignores the stop interrupt because it is itself entering the
    // panic path; it reaches `run` when the owner forces it.
    let machine = ConcurrentMachine(cpus: 3)
    let outcome = machine.panic(cause, on: 0)
    XCTAssertEqual(machine.parked?.role, .parked(owner: 0))
    XCTAssertEqual(outcome.stoppedCPUs, 2)
    XCTAssertEqual(outcome.unresponsiveCPUs, 0)
    XCTAssertEqual(machine.recordedStatuses[1], .captured(.concurrentPanic))
    XCTAssertEqual(machine.recordedCause, cause)
  }

  func testReleaseImagesWriteNoKernelDumpAndDebugImagesDo() {
    let release = Machine(cpus: 2)
    XCTAssertFalse(release.panic(cause, on: 0).dumpWritten)
    XCTAssertFalse(release.journal.contains("dump"))
    let debug = Machine(cpus: 2)
    debug.image = .debug
    XCTAssertTrue(debug.panic(cause, on: 0).dumpWritten)
    XCTAssertEqual(debug.journal.steps.suffix(3), ["record", "dump", "reset"])
  }

  func testTheRecordOutcomeIsReportedAndNeverBlocksTheReset() {
    let machine = Machine(cpus: 2)
    machine.recordOutcome = .unavailable
    let outcome = machine.panic(cause, on: 0)
    XCTAssertEqual(outcome.record, .unavailable)
    XCTAssertEqual(machine.journal.last, "reset")
  }

  func testStagesOnlyMoveForwardAndEndHaltedWhenResetReturns() {
    let machine = Machine(cpus: 2)
    XCTAssertEqual(machine.state.pointee.currentStage, .idle)
    XCTAssertFalse(machine.state.pointee.isPanicking)
    XCTAssertNil(machine.state.pointee.owningCPU)
    _ = machine.panic(cause, on: 0)
    XCTAssertEqual(machine.state.pointee.currentStage, .halted)
  }

  func testAStopRequestWithoutAPanicIsIgnored() {
    let machine = Machine(cpus: 2)
    XCTAssertFalse(machine.stop(1, .interrupt))
    XCTAssertEqual(machine.areaPointer.pointee.status(cpu: 1), .unresponsive)
    XCTAssertTrue(machine.journal.isEmpty)
  }

  func testAnNMIOnThePanickingCPUDoesNotParkIt() {
    let machine = Machine(cpus: 2)
    _ = machine.panic(cause, on: 0)
    XCTAssertFalse(machine.stop(0, .nonMaskable))
  }

  // MARK: Nested panics

  func testAFailureWhileWritingTheRecordStillResetsUnderTheFirstCause() {
    let machine = Machine(cpus: 3)
    machine.nestedIn = "record"
    _ = machine.panic(cause, on: 0)
    let nested = machine.nestedOutcome
    XCTAssertEqual(nested?.role, .nested(during: .recording))
    XCTAssertEqual(nested?.cause, cause, "the first failure is the one reported")
    XCTAssertEqual(nested?.record, nil, "the stage that failed is not retried")
    XCTAssertEqual(nested?.resetRequested, true)
    XCTAssertEqual(machine.journal.steps.filter { $0 == "record" }.count, 1)
    XCTAssertEqual(machine.journal.steps.filter { $0 == "stop-all" }.count, 1)
    XCTAssertTrue(machine.journal.contains("reset"))
    XCTAssertEqual(machine.published, [cause])
  }

  func testAFailureWhileCapturingStillStopsTheOtherCPUsAndWritesTheRecord() {
    let machine = Machine(cpus: 3)
    machine.nestedIn = "capture"
    _ = machine.panic(cause, on: 0)
    let nested = machine.nestedOutcome
    XCTAssertEqual(nested?.role, .nested(during: .stopping))
    XCTAssertEqual(nested?.stoppedCPUs, 2)
    XCTAssertEqual(nested?.record, .ramAndFirmware)
    XCTAssertEqual(machine.recordedCause, cause)
    // The owner's partial capture is published rather than lost.
    XCTAssertEqual(machine.recordedStatuses[0], .captured(.panicking))
    XCTAssertEqual(machine.journal.steps.filter { $0 == "stop-all" }.count, 1)
    XCTAssertEqual(machine.journal.steps.filter { $0 == "record" }.count, 1)
    XCTAssertEqual(machine.journal.steps.filter { $0 == "reset" }.count, 1)
  }

  func testAFailureWhileStoppingTwiceGivesUpStoppingAndRecords() {
    let machine = Machine(cpus: 3)
    machine.nestedIn = "stop-all"
    machine.nestTwice = true
    _ = machine.panic(cause, on: 0)
    XCTAssertEqual(machine.journal.steps.filter { $0 == "stop-all" }.count, 2)
    XCTAssertEqual(machine.journal.steps.filter { $0 == "record" }.count, 1)
    XCTAssertEqual(machine.journal.steps.filter { $0 == "reset" }.count, 1)
    XCTAssertEqual(machine.recordedCause, cause)
  }

  func testAFailureWhileDumpingSkipsTheDumpAndResets() {
    let machine = Machine(cpus: 2)
    machine.image = .debug
    machine.nestedIn = "dump"
    _ = machine.panic(cause, on: 0)
    XCTAssertEqual(machine.nestedOutcome?.role, .nested(during: .dumping))
    XCTAssertEqual(machine.nestedOutcome?.dumpWritten, false)
    XCTAssertEqual(machine.journal.steps.filter { $0 == "dump" }.count, 1)
    XCTAssertTrue(machine.journal.contains("reset"))
  }

  func testAFailureWhileResettingHaltsInsteadOfLooping() {
    let machine = Machine(cpus: 2)
    machine.nestedIn = "reset"
    _ = machine.panic(cause, on: 0)
    XCTAssertEqual(machine.nestedOutcome?.role, .nested(during: .resetting))
    XCTAssertEqual(machine.nestedOutcome?.resetRequested, false)
    XCTAssertEqual(machine.journal.steps.filter { $0 == "reset" }.count, 1)
  }

  func testStopBudgetRejectsUnboundedOrEmptyWaits() {
    XCTAssertNil(PanicStopBudget(interruptNanoseconds: 0, forcedNanoseconds: 1, pollLimit: 1))
    XCTAssertNil(PanicStopBudget(interruptNanoseconds: 1, forcedNanoseconds: 0, pollLimit: 1))
    XCTAssertNil(PanicStopBudget(interruptNanoseconds: 1, forcedNanoseconds: 1, pollLimit: 0))
  }

  // MARK: Scale

  /// The whole sequence at the CPU limit of section 32: stopping, sealing
  /// and accounting are one pass over the CPUs each.
  func testPanicSequenceBenchmarkAt4096CPUs() {
    measure {
      let machine = Machine(cpus: 4096, registers: 8, frames: 2)
      machine.masked = Set(stride(from: 1, to: 4096, by: 7))
      let outcome = machine.panic(cause, on: 0)
      XCTAssertEqual(outcome.stoppedCPUs, 4095)
    }
  }
}

/// A machine on which CPU 1 enters the panic path itself instead of
/// answering the stop interrupt.
final class ConcurrentMachine {
  let machine: Machine
  var parked: PanicOutcome?
  var recordedStatuses: [PanicCaptureStatus] { machine.recordedStatuses }
  var recordedCause: PanicCause? { machine.recordedCause }

  init(cpus: UInt32) {
    machine = Machine(cpus: cpus)
    machine.masked = [1]
  }

  func panic(_ cause: PanicCause, on cpu: UInt32) -> PanicOutcome {
    var platform = ConcurrentPlatform(inner: Platform(machine: machine, cpu: cpu), owner: self)
    return machine.state.pointee.run(
      cause, cpu: cpu, image: .release, area: machine.areaPointer.pointee, platform: &platform)
  }
}

struct ConcurrentPlatform: PanicPlatform {
  var inner: Platform
  let owner: ConcurrentMachine
  mutating func maskInterrupts() { inner.maskInterrupts() }
  mutating func monotonicNow() -> UInt64 { inner.monotonicNow() }
  mutating func relax() {
    inner.relax()
    // While the owner waits, CPU 1 reaches its own panic.
    if owner.parked == nil {
      owner.parked = owner.machine.panic(.assertion(cpu: 1, pc: 0x77, site: 1), on: 1)
    }
  }
  func isOnline(_ cpu: UInt32) -> Bool { inner.isOnline(cpu) }
  mutating func capture(cpu: UInt32, into area: borrowing PanicCaptureArea) {
    inner.capture(cpu: cpu, into: area)
  }
  mutating func extendWatchdog() { inner.extendWatchdog() }
  mutating func publish(_ cause: PanicCause, time: UInt64) { inner.publish(cause, time: time) }
  mutating func requestStop(excluding cpu: UInt32) { inner.requestStop(excluding: cpu) }
  mutating func forceStop(_ cpu: UInt32) { inner.forceStop(cpu) }
  mutating func writeRecord(_ cause: PanicCause, from area: borrowing PanicCaptureArea)
    -> PanicRecordOutcome
  { inner.writeRecord(cause, from: area) }
  mutating func writeKernelDump() -> Bool { inner.writeKernelDump() }
  mutating func reset() { inner.reset() }
}
