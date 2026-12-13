import XCTest
@testable import TarwinDeviceKit

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

final class DeviceKitSessionRecoveryFuzzingTests: XCTestCase {
  private func record() -> [UInt8] {
    [UInt8](repeating: 0, count: 96)
  }

  private func run(
    _ input: [UInt8], operations: UInt64 = 256
  ) -> DeviceKitFuzzOutcome {
    var budget = DeviceKitFuzzBudget(operations: operations)
    return executeDeviceKitSessionRecoveryFuzzInput(input, budget: &budget)
  }

  private func descriptor(_ input: inout [UInt8], event: Int) -> Int {
    let base = 56 + event * 6
    input[base + 1] = 0  // exact generation/item/stream evidence by default
    return base
  }

  private func makeRecoveringRecord() -> [UInt8] {
    var input = record()
    input[0] = 1  // one stream-format step
    input[1] = 2  // report that stream's data gap
    input[8] = 0  // streamFormat
    input[9] = 4  // identifier one
    input[92] = 7  // initial endpoint generation seven

    var base = descriptor(&input, event: 0)
    input[base] = 0  // fail generation seven
    base = descriptor(&input, event: 1)
    input[base] = 1  // replacement generation eight
    base = descriptor(&input, event: 2)
    input[base] = 2  // connect succeeds
    base = descriptor(&input, event: 3)
    input[base] = 3  // stream restoration succeeds
    base = descriptor(&input, event: 4)
    input[base] = 4  // overrun delivery succeeds
    input[base + 4] = 1
    for event in 5..<6 {
      base = descriptor(&input, event: event)
      input[base] = 6  // foreign generation noise leaves the recovered session alone
    }
    return input
  }

  func testTransparentRecoveryScriptCompletes() {
    guard case .completed(let coverage) = run(makeRecoveringRecord()) else {
      return XCTFail("a complete transparent-recovery script did not complete")
    }
    XCTAssertFalse(coverage.isEmpty)
  }

  func testUncertainAnswersAndStaleEvidenceAreOrdinaryBehavior() {
    var input = makeRecoveringRecord()
    let connect = 56 + 2 * 6
    input[connect + 2] = 1  // uncertain connect is retried
    let secondConnect = 56 + 3 * 6
    input[secondConnect] = 2
    input[secondConnect + 2] = 0  // the repeated connect succeeds
    let restore = 56 + 4 * 6
    input[restore] = 3
    input[restore + 2] = 0  // restoration then succeeds exactly once
    let stale = 56 + 5 * 6
    input[stale] = 3
    input[stale + 1] = 1  // stale restoration evidence
    input[stale + 2] = 2
    guard case .completed = run(input) else {
      return XCTFail("uncertain or stale recovery evidence became a target failure")
    }
  }

  func testRejectedMandatoryRestorationIsOrdinaryBehavior() {
    var input = makeRecoveringRecord()
    let restore = 56 + 3 * 6
    input[restore + 2] = 2  // replacement definitely refuses the stream format
    guard case .completed(let coverage) = run(input) else {
      return XCTFail("rejected mandatory restoration became a target failure")
    }
    XCTAssertFalse(coverage.isEmpty)
  }

  func testDeviceRemovalIsOrdinaryTerminalBehavior() {
    var input = makeRecoveringRecord()
    let removal = 56 + 5 * 6
    input[removal] = 5
    guard case .completed(let coverage) = run(input) else {
      return XCTFail("device removal became a target failure")
    }
    XCTAssertFalse(coverage.isEmpty)
  }

  func testInvalidPlansAreOrdinaryHostileInput() {
    var zeroIdentifier = record()
    zeroIdentifier[0] = 1
    zeroIdentifier[8] = 1  // openHandle
    zeroIdentifier[9] = 0  // identifier zero
    guard case .completed(let zeroCoverage) = run(zeroIdentifier) else {
      return XCTFail("zero session-object identity became a target failure")
    }
    XCTAssertFalse(zeroCoverage.isEmpty)

    var duplicateGap = record()
    duplicateGap[0] = 1
    duplicateGap[1] = 3  // duplicate first gap stream
    duplicateGap[8] = 0
    duplicateGap[9] = 4
    guard case .completed(let duplicateCoverage) = run(duplicateGap) else {
      return XCTFail("duplicate gap evidence became a target failure")
    }
    XCTAssertFalse(duplicateCoverage.isEmpty)
  }

  func testZeroInitialGenerationIsRefusedAsOrdinaryInput() {
    guard case .completed(let coverage) = run(record()) else {
      return XCTFail("zero initial-generation evidence became a target failure")
    }
    XCTAssertFalse(coverage.isEmpty)
  }

  func testTargetExecutionIsDeterministic() {
    let input = makeRecoveringRecord() + record()
    XCTAssertEqual(run(input), run(input))
  }

  func testScriptsHonorTheCooperativeBudget() {
    XCTAssertEqual(run(makeRecoveringRecord(), operations: 1), .incomplete)
  }

  func testCampaignExecutesTheSessionRecoveryAdapter() {
    var invalid = record()
    invalid[0] = 1
    invalid[9] = 0
    let configuration = DeviceKitFuzzConfiguration(
      side: .familyProtocolMessages, seed: 0x52ec0e, iterations: 96,
      maximumInputBytes: 128, maximumCorpusEntries: 64, operationBudget: 160)!
    let result = runDeviceKitFuzzCampaign(
      configuration: configuration,
      seeds: [record(), makeRecoveringRecord(), invalid],
      execute: executeDeviceKitSessionRecoveryFuzzInput)
    XCTAssertNil(result.failure)
    XCTAssertEqual(result.executions, 96)
    XCTAssertGreaterThan(result.coverageEdges, 0)
  }

  private static func nanoseconds() -> UInt64 {
    var time = timespec()
    clock_gettime(CLOCK_MONOTONIC, &time)
    return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
  }

  private func measure(records: Int) -> UInt64 {
    var input: [UInt8] = []
    for index in 0..<records {
      input.append(contentsOf: index == 0 ? makeRecoveringRecord() : record())
    }
    var best = UInt64.max
    for _ in 0..<6 {
      let start = Self.nanoseconds()
      guard case .completed = run(input, operations: UInt64(records * 32)) else {
        XCTFail("session-recovery benchmark script did not complete")
        break
      }
      best = min(best, Self.nanoseconds() - start)
    }
    return best
  }

  /// Record populations and scripts are bounded, so execution cost follows
  /// scripted events rather than campaign history or retained recovery state.
  func testExecutionBenchmarkScalesWithScriptOperationsNotHistory() {
    let small = measure(records: 8)
    let large = measure(records: 64)
    print("Session-recovery fuzz oracle benchmark: \(small) ns small, \(large) ns large")
    XCTAssertLessThanOrEqual(
      large, small * 12 + 5_000_000,
      "session-recovery fuzz oracle cost grew faster than linear script execution")
  }
}
