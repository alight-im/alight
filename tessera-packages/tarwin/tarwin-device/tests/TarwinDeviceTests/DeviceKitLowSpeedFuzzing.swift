import TarwinDeviceKit
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

final class DeviceKitLowSpeedFuzzingTests: XCTestCase {
  private func run(_ input: [UInt8], operations: UInt64 = 64) -> DeviceKitFuzzOutcome {
    var budget = DeviceKitFuzzBudget(operations: operations)
    return executeDeviceKitGpioFuzzInput(input, budget: &budget)
  }

  func testScriptedOwnershipConfigurationInterruptAndRevocationComplete() {
    let input: [UInt8] = [
      0, 0, 0, 0,  // consumer zero acquires line zero
      1, 0, 0, 0,  // and configures it as an input
      2, 0, 0, 1,  // then arms a rising-edge interrupt
      4, 0, 0, 0,  // revocation returns the line exactly
    ]
    guard case .completed(let coverage) = run(input) else {
      return XCTFail("a valid ownership script did not complete")
    }
    XCTAssertFalse(coverage.isEmpty)
  }

  func testRefusedDuplicateAndOutOfRangeOperationsAreOrdinaryFuzzBehavior() {
    let input: [UInt8] = [
      0, 0, 0, 0,  // acquire line zero
      0, 1, 0, 0,  // another consumer cannot acquire it
      0, 0, 15, 0,  // line fifteen is outside the eight-line controller
      3, 0, 0, 0,  // exact owner release succeeds
    ]
    guard case .completed(let coverage) = run(input) else {
      return XCTFail("expected refusals were treated as target failures")
    }
    XCTAssertFalse(coverage.isEmpty)
  }

  func testTargetExecutionIsDeterministic() {
    let input: [UInt8] = [
      0, 0, 1, 0,
      1, 0, 1, 2,
      0, 2, 1, 0,
      2, 2, 1, 5,
      3, 0, 1, 0,
      4, 2, 0, 0,
    ]
    XCTAssertEqual(run(input), run(input))
  }

  func testLongScriptHonorsTheCooperativeBudget() {
    let input: [UInt8] = [
      0, 0, 0, 0,
      3, 0, 0, 0,
    ]
    XCTAssertEqual(run(input, operations: 1), .incomplete)
  }

  func testCampaignExecutesTheGpioFamilyAdapter() {
    let configuration = DeviceKitFuzzConfiguration(
      side: .familyProtocolMessages, seed: 0x6701, iterations: 64,
      maximumInputBytes: 96, maximumCorpusEntries: 32, operationBudget: 32)!
    let result = runDeviceKitFuzzCampaign(
      configuration: configuration,
      seeds: [
        [0, 0, 0, 0],
        [0, 0, 0, 0, 1, 0, 0, 0, 2, 0, 0, 1, 4, 0, 0, 0],
        [0, 0, 15, 0, 0, 1, 0, 0],
      ],
      execute: executeDeviceKitGpioFuzzInput)
    XCTAssertNil(result.failure)
    XCTAssertEqual(result.executions, 64)
    XCTAssertGreaterThan(result.coverageEdges, 0)
  }

  private static func nanoseconds() -> UInt64 {
    var time = timespec()
    clock_gettime(CLOCK_MONOTONIC, &time)
    return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
  }

  private func script(records: Int) -> [UInt8] {
    var input: [UInt8] = []
    for record in 0..<records {
      let line = UInt8((record / 4) % DeviceKitGpioFuzzTarget.lineCount)
      switch record % 4 {
      case 0: input.append(contentsOf: [0, 0, line, 0])
      case 1: input.append(contentsOf: [1, 0, line, 0])
      case 2: input.append(contentsOf: [2, 0, line, 1])
      default: input.append(contentsOf: [3, 0, line, 0])
      }
    }
    return input
  }

  /// The oracle's fixture is fixed-size, so execution cost must follow the
  /// script's operation count rather than scan controller or consumer
  /// history. Eight times the records should cost nowhere near the sixty-four
  /// times a quadratic history scan would imply.
  func testExecutionBenchmarkScalesWithScriptOperationsNotHistory() {
    func measure(records: Int) -> UInt64 {
      let input = script(records: records)
      var best = UInt64.max
      for _ in 0..<8 {
        let start = Self.nanoseconds()
        guard case .completed = run(input) else {
          XCTFail("benchmark script did not complete")
          break
        }
        best = min(best, Self.nanoseconds() - start)
      }
      return best
    }
    let small = measure(records: 8)
    let large = measure(records: 64)
    print("GPIO fuzz oracle benchmark: \(small) ns small, \(large) ns large")
    XCTAssertLessThanOrEqual(
      large, small * 12 + 5_000_000,
      "GPIO fuzz oracle cost grew faster than linear script execution")
  }

}
