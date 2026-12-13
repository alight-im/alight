import XCTest
@testable import TarwinDeviceKit

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

final class DeviceKitStableIdentityFuzzingTests: XCTestCase {
  private func record(_ operation: UInt8) -> [UInt8] {
    var record = [UInt8](repeating: 0, count: 80)
    record[0] = operation
    record[1] = 3  // exactly 32 salt bytes
    record[2] = 1  // nonzero salt content
    record[3] = 1  // one byte of path or address evidence
    record[6] = 3  // nonzero parent identity
    return record
  }

  private func run(
    _ input: [UInt8], operations: UInt64 = 256
  ) -> DeviceKitFuzzOutcome {
    var budget = DeviceKitFuzzBudget(operations: operations)
    return executeDeviceKitStableIdentityFuzzInput(input, budget: &budget)
  }

  func testRepresentativeDerivationsComplete() {
    for operation in 0..<3 {
      guard case .completed(let coverage) = run(record(UInt8(operation))) else {
        return XCTFail("representative stable-identity evidence did not complete")
      }
      XCTAssertFalse(coverage.isEmpty)
    }
  }

  func testHardwareLengthBoundariesAreOrdinaryBehavior() {
    for selector in [UInt8(0), 2, 3, 4] {
      var input = record(0)
      input[3] = selector
      guard case .completed = run(input) else {
        return XCTFail("hardware path-length boundary evidence became a target failure")
      }
    }

    var oversizedSerial = record(0)
    oversizedSerial[4] = 4
    guard case .completed = run(oversizedSerial) else {
      return XCTFail("hardware serial-length boundary evidence became a target failure")
    }
  }

  func testChildShapeBoundariesAreOrdinaryBehavior() {
    for parentSelector in [UInt8(0), 3, 4] {
      var input = record(1)
      input[6] = parentSelector
      guard case .completed = run(input) else {
        return XCTFail("parent-identity boundary evidence became a target failure")
      }
    }

    for selector in [UInt8(0), 2, 3, 4] {
      var input = record(1)
      input[3] = selector
      guard case .completed = run(input) else {
        return XCTFail("child address-length boundary evidence became a target failure")
      }
    }
  }

  func testInvalidSaltEvidenceIsOrdinaryBehavior() {
    for selector in [UInt8(0), 1, 4] {
      var input = record(0)
      input[1] = selector
      guard case .completed = run(input) else {
        return XCTFail("invalid salt-length evidence became a target failure")
      }
    }

    var zeroSalt = record(0)
    zeroSalt[2] = 0
    guard case .completed = run(zeroSalt) else {
      return XCTFail("all-zero salt evidence became a target failure")
    }
  }

  func testPublishedDerivationEvidenceCompletes() {
    var input = record(2)
    input[4] = 3  // serial at the exact upper valid boundary
    guard case .completed = run(input) else {
      return XCTFail("published-child identity evidence became a target failure")
    }
  }

  func testTargetExecutionIsDeterministic() {
    let input = record(0) + record(1) + record(2)
    XCTAssertEqual(run(input), run(input))
  }

  func testLongScriptsHonorTheCooperativeBudget() {
    XCTAssertEqual(run(record(0), operations: 1), .incomplete)
  }

  func testCampaignExecutesTheStableIdentityAdapter() {
    var invalid = record(1)
    invalid[6] = 0
    let configuration = DeviceKitFuzzConfiguration(
      side: .familyProtocolMessages, seed: 0x51ab1e, iterations: 96,
      maximumInputBytes: 96, maximumCorpusEntries: 64, operationBudget: 128)!
    let result = runDeviceKitFuzzCampaign(
      configuration: configuration,
      seeds: [record(0), record(1), record(2), invalid],
      execute: executeDeviceKitStableIdentityFuzzInput)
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
      guard case .completed = run(input, operations: UInt64(records * 8)) else {
        XCTFail("stable-identity benchmark script did not complete")
        break
      }
      best = min(best, Self.nanoseconds() - start)
    }
    return best
  }

  /// Evidence lengths are bounded, so execution cost follows scripted records
  /// rather than campaign history or retained state.
  func testExecutionBenchmarkScalesWithScriptOperationsNotHistory() {
    let small = measure(records: 8)
    let large = measure(records: 64)
    print("Stable-identity fuzz oracle benchmark: \(small) ns small, \(large) ns large")
    XCTAssertLessThanOrEqual(
      large, small * 12 + 5_000_000,
      "stable-identity fuzz oracle cost grew faster than linear script execution")
  }
}
