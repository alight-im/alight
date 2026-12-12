import TarwinSyscallEdge
import TarwinSyscallExact
import XCTest

final class ThreadSleepControlWireEdgeTests: XCTestCase {
  private func evidence() -> ThreadSleepControlEvidence {
    ThreadSleepControlEvidence(
      threadSlotValid: true,
      deadlineOpen: true,
      sleeperAndSerialAvailable: true,
      ticketSerial: 23,
      terminal: .timeout)
  }

  private func plan(
    mutate: (inout ThreadSleepControlEvidence) -> Void = { _ in }
  ) -> ThreadSleepControlPlan {
    var input = evidence()
    mutate(&input)
    return assessThreadSleepControlWire(evidence: input)
  }

  func testExpiredDeadlineSucceedsWithoutPublishingASleeper() {
    let result = plan {
      $0.deadlineOpen = false
      $0.sleeperAndSerialAvailable = false
    }
    XCTAssertEqual(result.outcome, .slept(ticketSerial: nil))
    XCTAssertEqual(
      result.steps,
      [
        .validateOpaqueDeadlineWord, .inspectThreadSlot,
        .sampleDeadlineUnderPrivateKeyLock,
      ])
  }

  func testSlotEvidencePrecedesDeadlineSample() {
    let result = plan {
      $0.threadSlotValid = false
      $0.deadlineOpen = false
    }
    XCTAssertEqual(result.outcome, .refused(.cancelled))
    XCTAssertEqual(
      result.steps, [.validateOpaqueDeadlineWord, .inspectThreadSlot])
  }

  func testSleeperFailureLeavesNoSchedulerBlock() {
    let result = plan { $0.sleeperAndSerialAvailable = false }
    XCTAssertEqual(result.outcome, .refused(.cancelled))
    XCTAssertEqual(
      result.steps,
      [
        .validateOpaqueDeadlineWord, .inspectThreadSlot,
        .sampleDeadlineUnderPrivateKeyLock, .inspectSleeperAndSerial,
      ])
    XCTAssertFalse(result.steps.contains(.appendPrivateSleep))
  }

  func testTimeoutAndWakeTerminalEvidenceAreSuccessfulAfterPublication() {
    for terminal in [ThreadSleepTerminalEvidence.timeout, .woken] {
      let result = plan { $0.terminal = terminal }
      XCTAssertEqual(result.outcome, .slept(ticketSerial: 23))
      XCTAssertEqual(
        result.steps,
        [
          .validateOpaqueDeadlineWord, .inspectThreadSlot,
          .sampleDeadlineUnderPrivateKeyLock, .inspectSleeperAndSerial,
          .appendPrivateSleep, .publishSchedulerBlock, .parkUntilTerminalEnd,
        ])
    }
  }

  func testCancellationIsTheOnlyTerminalWireRefusal() {
    let result = plan { $0.terminal = .cancelled }
    XCTAssertEqual(result.outcome, .refused(.cancelled))
    XCTAssertTrue(result.steps.contains(.publishSchedulerBlock))
    XCTAssertEqual(result.steps.last, .parkUntilTerminalEnd)
  }
}
