import PlatformServices
import SCMI
import SCMISimulation
import XCTest

/// Asynchronous voltage-level changes: version-2 attributes bit 31 is the
/// regulator's immutable capability evidence, the delayed response names
/// the exact signed domain level, and the synchronous command remains the
/// fallback wherever that completion cannot exist.
final class RegulatorAsyncTests: XCTestCase {
  private func asyncBoard(
    _ configure: (inout SimulatedSCMIConfiguration) -> Void = { _ in }
  ) -> SimulatedSCMIConfiguration {
    var configuration = board()
    configuration.hasEventChannel = true
    configuration.regulators[0].asynchronousLevelSet = true
    configuration.regulators[1].asynchronousLevelSet = true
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

  func testAsynchronousLevelChangeUsesTheExactWireAndCompletion() async throws {
    let bench = try await started()
    let regulators = try bench.regulators

    try regulators.setVoltage(regulator: 0, microvolts: 1_000_000).get()
    XCTAssertEqual(bench.model.commandParameters().last, [0, 1, 1_000_000])
    guard let command = bench.model.commands().last else { return XCTFail("no commands") }
    XCTAssertEqual(command.protocol, SCMIProtocolID.voltage)
    XCTAssertEqual(command.message, 0x7)
    XCTAssertEqual(bench.model.delayedResponses, 1)
    XCTAssertEqual(bench.model.eventInterrupts, 1)
    XCTAssertEqual(bench.model.regulators[0].history, ["1000000 uV"])
    XCTAssertEqual(try regulators.voltage(regulator: 0).get(), 1_000_000)
    XCTAssertEqual(bench.model.findings, [])
  }

  func testNegativeLevelPreservesItsSignedCompletionWord() async throws {
    let bench = try await started()
    let regulators = try bench.regulators
    let word = UInt32(bitPattern: Int32(-4_000_000))

    try regulators.setVoltage(regulator: 1, microvolts: -4_000_000).get()
    XCTAssertEqual(bench.model.commandParameters().last, [1, 1, word])
    XCTAssertEqual(bench.model.regulators[1].history, ["-4000000 uV"])
    XCTAssertEqual(try regulators.voltage(regulator: 1).get(), -4_000_000)
    XCTAssertEqual(bench.model.findings, [])
  }

  func testAsynchronousLevelFallsBackWithoutCapabilityVersionLaneOrRoom() async throws {
    let incapable = try await started { $0.regulators[0].asynchronousLevelSet = false }
    try incapable.regulators.setVoltage(regulator: 0, microvolts: 1_000_000).get()
    XCTAssertEqual(incapable.model.commandParameters().last, [0, 0, 1_000_000])
    XCTAssertEqual(incapable.model.delayedResponses, 0)

    let old = try await started { $0.voltageVersion = 0x1_0000 }
    try old.regulators.setVoltage(regulator: 0, microvolts: 1_000_000).get()
    XCTAssertEqual(old.model.commandParameters().last, [0, 0, 1_000_000])
    XCTAssertEqual(old.model.delayedResponses, 0)

    let noLane = try await started { $0.hasEventChannel = false }
    try noLane.regulators.setVoltage(regulator: 0, microvolts: 1_000_000).get()
    XCTAssertEqual(noLane.model.commandParameters().last, [0, 0, 1_000_000])
    XCTAssertEqual(noLane.model.delayedResponses, 0)

    let smallLane = try await started { $0.eventAreaBytes = 36 }
    try smallLane.regulators.setVoltage(regulator: 0, microvolts: 1_000_000).get()
    XCTAssertEqual(smallLane.model.commandParameters().last, [0, 0, 1_000_000])
    XCTAssertEqual(smallLane.model.delayedResponses, 0)
  }

  func testFailedDelayedResponseIsTheCommandsErrorAndNoLevelChange() async throws {
    let bench = try await started()
    bench.model.inject(.delayedStatus(-3))
    let regulators = try bench.regulators
    XCTAssertTrue(isInvalid(regulators.setVoltage(regulator: 0, microvolts: 1_000_000)))
    XCTAssertEqual(bench.model.regulators[0].history, [])
    XCTAssertEqual(try regulators.voltage(regulator: 0).get(), 800_000)
    XCTAssertEqual(bench.model.findings, [])
  }

  func testMalformedDelayedResponseDoesNotJamTheEventLane() async throws {
    let bench = try await started()
    let regulators = try bench.regulators

    bench.model.inject(.delayedOtherToken)
    XCTAssertTrue(isHardware(regulators.setVoltage(regulator: 0, microvolts: 1_000_000)))
    try regulators.setVoltage(regulator: 0, microvolts: 1_000_000).get()
    XCTAssertEqual(bench.model.regulators[0].history, ["1000000 uV", "1000000 uV"])
    XCTAssertEqual(bench.model.delayedResponses, 2)
    XCTAssertEqual(bench.model.findings, [])
  }

  func testImmutableAttributesAreAskedOnceAcrossRepeatedSets() async throws {
    let bench = try await started()
    let regulators = try bench.regulators
    try regulators.setVoltage(regulator: 0, microvolts: 1_000_000).get()
    let before = bench.model.commandCount
    try regulators.setVoltage(regulator: 0, microvolts: 1_100_000).get()
    XCTAssertEqual(bench.model.commandCount, before + 1)
    XCTAssertEqual(bench.model.commandParameters().last, [0, 1, 1_100_000])
    XCTAssertEqual(bench.model.regulators[0].history, ["1000000 uV", "1100000 uV"])
    XCTAssertEqual(bench.model.findings, [])
  }
}
