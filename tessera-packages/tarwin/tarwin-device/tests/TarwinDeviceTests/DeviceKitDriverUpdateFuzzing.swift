import XCTest
@testable import TarwinDeviceKit

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

final class DeviceKitDriverUpdateFuzzingTests: XCTestCase {
  private func record() -> [UInt8] {
    [UInt8](repeating: 0, count: 96)
  }

  private func run(
    _ input: [UInt8], operations: UInt64 = 256
  ) -> DeviceKitFuzzOutcome {
    var budget = DeviceKitFuzzBudget(operations: operations)
    return executeDeviceKitDriverUpdateFuzzInput(input, budget: &budget)
  }

  private func descriptor(_ input: inout [UInt8], event: Int) -> Int {
    16 + event * 10
  }

  private func makeUpdateRecord() -> [UInt8] {
    var input = record()
    // The zero discovery mask admits node one. The zero initial clock starts
    // the script at monotonic millisecond zero.
    var base = descriptor(&input, event: 0)
    input[base] = 1  // install v1 over current v0 while no request is outstanding
    input[base + 5] = 1
    input[base + 6] = 0

    base = descriptor(&input, event: 1)
    input[base] = 3  // fire the exact idle timer 99 ms early
    input[base + 2] = 2

    base = descriptor(&input, event: 2)
    input[base] = 3  // one more millisecond reaches the continuous idle point
    input[base + 2] = 1

    base = descriptor(&input, event: 3)
    input[base] = 4  // complete the exact replacement with work outstanding
    input[base + 4] = 1

    base = descriptor(&input, event: 4)
    input[base] = 1  // install the same version again while idle
    input[base + 5] = 1
    input[base + 6] = 1

    base = descriptor(&input, event: 5)
    input[base] = 3  // fire the exact second idle timer at its deadline
    input[base + 2] = 3
    return input
  }

  func testContinuousIdleReplacementScriptCompletes() {
    guard case .completed(let coverage) = run(makeUpdateRecord()) else {
      return XCTFail("a continuous-idle update script did not complete")
    }
    XCTAssertFalse(coverage.isEmpty)
  }

  func testUnknownNodeReportsAreOrdinaryHostileInput() {
    var input = makeUpdateRecord()
    input[0] = 0x80  // suppress even the default discovery of node one
    guard case .completed = run(input) else {
      return XCTFail("unknown-node update evidence became a target failure")
    }
  }

  func testStaleTimerGenerationsAreOrdinaryHostileInput() {
    var input = makeUpdateRecord()
    let timer = 16 + 2 * 10
    input[timer + 3] = 1  // the consumed preceding generation, not the live one
    guard case .completed = run(input) else {
      return XCTFail("stale timer evidence became a target failure")
    }
  }

  func testRemovalRetiresUpdateOwnershipAsOrdinaryBehavior() {
    var input = makeUpdateRecord()
    let removal = 16 + 3 * 10
    input[removal] = 5  // removal commitment replaces the completion report
    guard case .completed = run(input) else {
      return XCTFail("removal during replacement became a target failure")
    }
  }

  func testUpdateInstalledDuringReplacementWaitsForCompletion() {
    var input = makeUpdateRecord()
    let nestedInstall = 16 + 3 * 10
    input[nestedInstall] = 1  // install while the first replacement is in flight
    input[nestedInstall + 5] = 2
    input[nestedInstall + 6] = 1
    let completion = 16 + 4 * 10
    input[completion] = 4  // exact completion starts the newer offer's own interval
    input[completion + 4] = 0
    let timer = 16 + 5 * 10
    input[timer] = 3
    input[timer + 2] = 3
    guard case .completed = run(input) else {
      return XCTFail("an update installed during replacement became a target failure")
    }
  }

  func testForeignGenerationsAndNodeNoiseAreDeterministic() {
    var input = makeUpdateRecord()
    let foreignTimer = 16 + 1 * 10
    input[foreignTimer + 3] = 4  // all-ones generation
    input[foreignTimer + 1] = 4  // a node the center does not supervise
    let foreignCompletion = 16 + 3 * 10
    input[foreignCompletion + 3] = 4
    XCTAssertEqual(run(input), run(input))
  }

  func testScriptsHonorTheCooperativeBudget() {
    XCTAssertEqual(run(makeUpdateRecord(), operations: 1), .incomplete)
  }

  func testCampaignExecutesTheDriverUpdateAdapter() {
    var unknown = makeUpdateRecord()
    unknown[0] = 0x80
    var removal = makeUpdateRecord()
    removal[16 + 3 * 10] = 5
    let configuration = DeviceKitFuzzConfiguration(
      side: .familyProtocolMessages, seed: 0xd21e57, iterations: 96,
      maximumInputBytes: 128, maximumCorpusEntries: 64, operationBudget: 160)!
    let result = runDeviceKitFuzzCampaign(
      configuration: configuration,
      seeds: [record(), makeUpdateRecord(), unknown, removal],
      execute: executeDeviceKitDriverUpdateFuzzInput)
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
      input.append(contentsOf: index == 0 ? makeUpdateRecord() : record())
    }
    var best = UInt64.max
    for _ in 0..<6 {
      let start = Self.nanoseconds()
      guard case .completed = run(input, operations: UInt64(records * 32)) else {
        XCTFail("driver-update benchmark script did not complete")
        break
      }
      best = min(best, Self.nanoseconds() - start)
    }
    return best
  }

  /// Records, nodes and scripts are bounded, so execution cost follows
  /// scripted events rather than campaign history or retained update state.
  func testExecutionBenchmarkScalesWithScriptOperationsNotHistory() {
    let small = measure(records: 8)
    let large = measure(records: 64)
    print("Driver-update fuzz oracle benchmark: \(small) ns small, \(large) ns large")
    XCTAssertLessThanOrEqual(
      large, small * 12 + 5_000_000,
      "driver-update fuzz oracle cost grew faster than linear script execution")
  }
}
