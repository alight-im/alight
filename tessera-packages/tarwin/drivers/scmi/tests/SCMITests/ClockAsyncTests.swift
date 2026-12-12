import PlatformServices
import SCMI
import SCMISimulation
import XCTest

/// Asynchronous clock-rate changes: the protocol attributes publish the
/// platform's queue capacity, the command crosses the agent-directed lane
/// when that completion can exist, and the completion itself is the exact
/// rate evidence. Without either piece the synchronous command remains.
final class ClockAsyncTests: XCTestCase {
  private func asyncBoard(
    _ configure: (inout SimulatedSCMIConfiguration) -> Void = { _ in }
  ) -> SimulatedSCMIConfiguration {
    var configuration = board()
    configuration.hasEventChannel = true
    configuration.maximumPendingClockRateChanges = 1
    configure(&configuration)
    return configuration
  }

  private func started(
    _ configure: (inout SimulatedSCMIConfiguration) -> Void = { _ in }
  ) async throws -> Bench {
    let bench = Bench(asyncBoard(configure))
    try await bench.start().get()
    return bench
  }

  private func concreteClocks(_ bench: Bench) throws -> SCMIClocks {
    try XCTUnwrap(bench.manager.registered[ClockFamily.familyName] as? SCMIClocks)
  }

  /// A synchronous rate set's last command is the follow-up rate read, so
  /// inspect the most recent rate-set command rather than merely the tail.
  private func assertLastRateSet(_ bench: Bench, _ expected: [UInt32]) throws {
    let commands = bench.model.commands()
    let index = try XCTUnwrap(
      commands.lastIndex { $0.protocol == SCMIProtocolID.clock && $0.message == 0x5 })
    XCTAssertEqual(bench.model.commandParameters()[index], expected)
  }

  func testAsynchronousRateChangeUsesTheExactWireAndCompletionRate() async throws {
    let bench = try await started()
    let clocks = try bench.clocks

    XCTAssertEqual(try clocks.setRate(clock: 0, hertz: 5_000_000, rounding: .down).get(), 3_686_400)
    XCTAssertEqual(bench.model.commandParameters().last, [1, 0, 5_000_000, 0])
    guard let command = bench.model.commands().last else { return XCTFail("no commands") }
    XCTAssertEqual(command.protocol, SCMIProtocolID.clock)
    XCTAssertEqual(command.message, 0x5)
    XCTAssertEqual(bench.model.delayedResponses, 1)
    XCTAssertEqual(bench.model.eventInterrupts, 1)
    XCTAssertEqual(bench.model.clocks[0].history, ["3686400 Hz"])
    XCTAssertEqual(try clocks.rate(clock: 0).get(), 3_686_400)
    XCTAssertEqual(bench.model.findings, [])
  }

  func testWideAsynchronousRatePreservesBothCompletionWords() async throws {
    let bench = try await started()
    let clocks = try bench.clocks

    XCTAssertEqual(
      try clocks.setRate(clock: 1, hertz: 5_000_000_000, rounding: .closest).get(),
      5_000_000_000)
    XCTAssertEqual(bench.model.commandParameters().last, [9, 1, 705_032_704, 1])
    XCTAssertEqual(bench.model.clocks[1].history, ["5000000000 Hz"])
    XCTAssertEqual(bench.model.findings, [])
  }

  func testAsynchronousRateFallsBackWithoutCapacityOrTheEventLane() async throws {
    let noCapacity = try await started { $0.maximumPendingClockRateChanges = 0 }
    XCTAssertEqual(
      try noCapacity.clocks.setRate(clock: 0, hertz: 5_000_000, rounding: .down).get(), 3_686_400)
    try assertLastRateSet(noCapacity, [0, 0, 5_000_000, 0])
    XCTAssertEqual(noCapacity.model.delayedResponses, 0)

    let noLane = try await started { $0.hasEventChannel = false }
    XCTAssertEqual(
      try noLane.clocks.setRate(clock: 0, hertz: 5_000_000, rounding: .down).get(), 3_686_400)
    try assertLastRateSet(noLane, [0, 0, 5_000_000, 0])
    XCTAssertEqual(noLane.model.delayedResponses, 0)
    XCTAssertEqual(noLane.model.eventInterrupts, 0)

    let smallLane = try await started { $0.eventAreaBytes = 40 }
    XCTAssertEqual(
      try smallLane.clocks.setRate(clock: 0, hertz: 5_000_000, rounding: .down).get(), 3_686_400)
    try assertLastRateSet(smallLane, [0, 0, 5_000_000, 0])
    XCTAssertEqual(smallLane.model.delayedResponses, 0)
  }

  func testFailedAndMalformedClockCompletionsAreTheCommandsEvidence() async throws {
    let bench = try await started()
    let clocks = try bench.clocks

    bench.model.inject(.delayedStatus(-3))
    XCTAssertTrue(isInvalid(clocks.setRate(clock: 0, hertz: 5_000_000, rounding: .down)))
    XCTAssertEqual(bench.model.clocks[0].history, [])
    bench.model.inject(.delayedOtherToken)
    XCTAssertTrue(isHardware(clocks.setRate(clock: 0, hertz: 5_000_000, rounding: .down)))
    bench.model.inject(.delayedShort)
    XCTAssertTrue(isHardware(clocks.setRate(clock: 0, hertz: 5_000_000, rounding: .down)))

    XCTAssertEqual(try clocks.setRate(clock: 0, hertz: 5_000_000, rounding: .down).get(), 3_686_400)
    // The denied completion did not change the clock. The malformed but
    // successful completions did: corruption of their wire evidence does
    // not undo a physical transition, and the final well-formed operation
    // completes a third change to the same rate.
    XCTAssertEqual(bench.model.clocks[0].history, ["3686400 Hz", "3686400 Hz", "3686400 Hz"])
    XCTAssertEqual(bench.model.delayedResponses, 4)
    XCTAssertEqual(bench.model.findings, [])
  }

  func testClockNotificationArrivingDuringRateWaitIsQueuedBeforeAnswer() async throws {
    let bench = try await started {
      $0.clocks[0].rateChangeNotifications = true
    }
    let clocks = try concreteClocks(bench)
    try clocks.setRateNotifications(clock: 0, enabled: true).get()
    bench.model.emitClockRateChange(clock: 0, agent: 8)

    XCTAssertEqual(try clocks.setRate(clock: 0, hertz: 5_000_000, rounding: .down).get(), 3_686_400)
    XCTAssertEqual(
      try clocks.takeEvents().get(),
      SCMIClockEventDrain(
        events: [.rateChanged(clock: 0, agent: 8, hertz: 1_843_200)], dropped: 0))
    XCTAssertEqual(bench.model.clockNotifications, 1)
    XCTAssertEqual(bench.model.delayedResponses, 1)
    XCTAssertEqual(bench.model.findings, [])
  }

  func testIgnoredDelayedResponseCompletesSilentlyAfterTheOperation() async throws {
    let bench = try await started { $0.hasEventChannel = false }
    func store(_ offset: UInt64, _ value: UInt32) throws {
      try bench.model.store(offset: offset, width: .u32, value: UInt64(value), ordering: .ordered).get()
    }
    // CLOCK_RATE_SET with both low flags set: asynchronous, with the
    // delayed response explicitly ignored. No event lane exists at all.
    let header = UInt32(0x5) | UInt32(SCMIProtocolID.clock) << 10 | 1 << 18
    try store(0x14, 20)
    try store(0x18, header)
    try store(0x1c, 3)
    try store(0x20, 0)
    try store(0x24, 5_000_000)
    try store(0x28, 0)
    try store(0x04, 0)
    try bench.model.ring().get()

    XCTAssertEqual(bench.model.clocks[0].hertz, 1_843_200)
    bench.model.advance(nanoseconds: 9_999)
    XCTAssertEqual(bench.model.clocks[0].hertz, 1_843_200)
    bench.model.advance(nanoseconds: 1)
    XCTAssertEqual(bench.model.clocks[0].hertz, 3_686_400)
    XCTAssertEqual(bench.model.clocks[0].history, ["3686400 Hz"])
    XCTAssertEqual(bench.model.delayedResponses, 0)
    XCTAssertEqual(bench.model.eventInterrupts, 0)
    XCTAssertEqual(bench.model.findings, [])
  }
}
