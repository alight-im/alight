import XCTest
@testable import TarwinDeviceKit

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

final class DeviceKitPowerLifecycleFuzzingTests: XCTestCase {
  private func record(_ operation: UInt8) -> [UInt8] {
    var record = [UInt8](repeating: 0, count: 80)
    record[0] = operation
    return record
  }

  private func run(
    _ input: [UInt8], operations: UInt64 = 256
  ) -> DeviceKitFuzzOutcome {
    var budget = DeviceKitFuzzBudget(operations: operations)
    return executeDeviceKitPowerLifecycleFuzzInput(input, budget: &budget)
  }

  func testRestartScriptsComplete() {
    guard case .completed(let coverage) = run(record(0)) else {
      return XCTFail("a single restart decision did not complete")
    }
    XCTAssertFalse(coverage.isEmpty)

    var exhausted = record(0)
    exhausted[1] = 4  // five zero-distance failures in one budget window
    guard case .completed = run(exhausted) else {
      return XCTFail("restart exhaustion evidence became a target failure")
    }
  }

  func testRestartWindowAndResetEvidenceIsOrdinaryBehavior() {
    var input = record(0)
    input[1] = 5  // six events
    input[8] = 9  // exactly the ten-minute window
    input[10] = 10  // just beyond the window
    input[12] = 0x80  // reset before a zero-distance failure
    input[14] = 11  // wrapping monotonic-distance evidence
    guard case .completed = run(input) else {
      return XCTFail("restart window or reset evidence became a target failure")
    }
  }

  func testRuntimePowerEvidenceCompletes() {
    guard case .completed = run(record(1)) else {
      return XCTFail("active runtime-power evidence became a target failure")
    }

    var suspended = record(1)
    suspended[10] = 1  // idle since now; zero idle delay has already elapsed
    guard case .completed = run(suspended) else {
      return XCTFail("suspendable runtime-power evidence became a target failure")
    }

    var assertion = suspended
    assertion[11] = 1  // one zero-latency assertion
    guard case .completed = run(assertion) else {
      return XCTFail("power assertion evidence became a target failure")
    }
  }

  func testOperatingPointEvidenceCompletes() {
    guard case .completed = run(record(2)) else {
      return XCTFail("empty operating-point evidence became a target failure")
    }

    var selected = record(2)
    selected[1] = 1  // one level-zero point
    guard case .completed = run(selected) else {
      return XCTFail("operating-point selection evidence became a target failure")
    }

    var duplicate = record(2)
    duplicate[1] = 2  // two default zero-level points
    guard case .completed = run(duplicate) else {
      return XCTFail("ambiguous operating-point evidence became a target failure")
    }
  }

  func testOperatingCeilingBoundariesAreOrdinaryBehavior() {
    var input = record(2)
    input[1] = 3  // three points
    input[8] = 0  // level zero
    input[10] = 1  // level one
    input[12] = 2  // maximum level
    input[60] = 6  // high-bit policy ceiling
    input[64] = 5  // maximum thermal cap
    guard case .completed = run(input) else {
      return XCTFail("operating-ceiling boundary evidence became a target failure")
    }
  }

  func testTargetExecutionIsDeterministic() {
    let input = record(0) + record(1) + record(2)
    XCTAssertEqual(run(input), run(input))
  }

  func testLongScriptsHonorTheCooperativeBudget() {
    XCTAssertEqual(run(record(0), operations: 1), .incomplete)
  }

  func testCampaignExecutesThePowerLifecycleAdapter() {
    var exhausted = record(0)
    exhausted[1] = 4
    var suspended = record(1)
    suspended[10] = 1
    let configuration = DeviceKitFuzzConfiguration(
      side: .familyProtocolMessages, seed: 0x70e21f, iterations: 96,
      maximumInputBytes: 96, maximumCorpusEntries: 64, operationBudget: 128)!
    let result = runDeviceKitFuzzCampaign(
      configuration: configuration,
      seeds: [record(0), exhausted, suspended, record(2)],
      execute: executeDeviceKitPowerLifecycleFuzzInput)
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
      input.append(contentsOf: record(UInt8(index % 3)))
    }
    var best = UInt64.max
    for _ in 0..<6 {
      let start = Self.nanoseconds()
      guard case .completed = run(input, operations: UInt64(records * 16)) else {
        XCTFail("power/lifecycle benchmark script did not complete")
        break
      }
      best = min(best, Self.nanoseconds() - start)
    }
    return best
  }

  /// Records and fixture populations are bounded, so execution cost follows
  /// scripted records rather than campaign history or retained state.
  func testExecutionBenchmarkScalesWithScriptOperationsNotHistory() {
    let small = measure(records: 8)
    let large = measure(records: 64)
    print("Power/lifecycle fuzz oracle benchmark: \(small) ns small, \(large) ns large")
    XCTAssertLessThanOrEqual(
      large, small * 12 + 5_000_000,
      "power/lifecycle fuzz oracle cost grew faster than linear script execution")
  }
}
