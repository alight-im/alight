import XCTest
@testable import TarwinDeviceKit

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

final class DeviceKitVersioningFuzzingTests: XCTestCase {
  private func record(_ operation: UInt8) -> [UInt8] {
    var record = [UInt8](repeating: 0, count: 64)
    record[0] = operation
    return record
  }

  private func version(
    _ yearSelector: UInt8, _ monthSelector: UInt8, at offset: Int, in input: inout [UInt8]
  ) {
    input[offset] = yearSelector
    input[offset + 1] = monthSelector
  }

  private func admissionRecord() -> [UInt8] {
    var input = record(0)
    version(1, 4, at: 2, in: &input)  // target 26.12
    version(2, 3, at: 4, in: &input)  // window end 27.11
    return input
  }

  private func trainRecord() -> [UInt8] {
    var input = record(1)
    version(3, 6, at: 2, in: &input)  // window end 28.2
    input[4] = 3
    version(2, 1, at: 8, in: &input)  // 27.1, outside the window
    version(2, 7, at: 12, in: &input)  // 27.3, inside the window
    version(2, 6, at: 16, in: &input)  // 27.2, exact outside edge
    return input
  }

  private func sunsetRecord() -> [UInt8] {
    var input = record(2)
    version(1, 3, at: 2, in: &input)  // target 26.11
    version(2, 12, at: 4, in: &input)  // train 27.8, notice month
    return input
  }

  private func catalogRecord() -> [UInt8] {
    var input = record(3)
    version(1, 3, at: 2, in: &input)  // 26.11
    input[4] = 8  // Block
    input[5] = 0  // exact spelling
    return input
  }

  private func run(
    _ input: [UInt8], operations: UInt64 = 256
  ) -> DeviceKitFuzzOutcome {
    var budget = DeviceKitFuzzBudget(operations: operations)
    return executeDeviceKitVersioningFuzzInput(input, budget: &budget)
  }

  func testWindowAdmissionEvidenceCompletes() {
    guard case .completed(let coverage) = run(admissionRecord()) else {
      return XCTFail("inside-window Driver API evidence did not complete")
    }
    XCTAssertFalse(coverage.isEmpty)

    var outside = admissionRecord()
    version(1, 3, at: 2, in: &outside)  // 26.11 is outside a window ending 27.11
    guard case .completed = run(outside) else {
      return XCTFail("outside-window Driver API evidence became a target failure")
    }
  }

  func testInvalidVersionShapeEvidenceIsOrdinaryBehavior() {
    var input = admissionRecord()
    version(1, 2, at: 2, in: &input)  // 26.10 predates the first Driver API version
    guard case .completed = run(input) else {
      return XCTFail("pre-release version evidence became a target failure")
    }

    version(0, 3, at: 2, in: &input)  // year 25
    guard case .completed = run(input) else {
      return XCTFail("out-of-range year evidence became a target failure")
    }
  }

  func testTrainUpdateBlockerEvidenceCompletes() {
    guard case .completed = run(trainRecord()) else {
      return XCTFail("train-update blocker evidence became a target failure")
    }

    var input = trainRecord()
    input[4] = 0
    guard case .completed = run(input) else {
      return XCTFail("an empty required-driver population became a target failure")
    }
  }

  func testSunsetLifecycleEvidenceCompletes() {
    guard case .completed = run(sunsetRecord()) else {
      return XCTFail("sunset notice-month evidence became a target failure")
    }

    var input = sunsetRecord()
    version(2, 3, at: 4, in: &input)  // 27.11, the exact exit month
    guard case .completed = run(input) else {
      return XCTFail("sunset exit-month evidence became a target failure")
    }
  }

  func testUnrepresentableSunsetIsOrdinaryBehavior() {
    var input = sunsetRecord()
    version(4, 4, at: 2, in: &input)  // target 99.12 cannot carry a twelve-month sunset
    guard case .completed = run(input) else {
      return XCTFail("an unrepresentable sunset schedule became a target failure")
    }
  }

  func testCatalogEvidenceCompletes() {
    guard case .completed = run(catalogRecord()) else {
      return XCTFail("exact catalog family evidence became a target failure")
    }

    for mutation in 1..<5 {
      var input = catalogRecord()
      input[5] = UInt8(mutation)
      guard case .completed = run(input) else {
        return XCTFail("hostile catalog spelling evidence became a target failure")
      }
    }
  }

  func testTargetExecutionIsDeterministic() {
    let input = admissionRecord() + trainRecord() + sunsetRecord() + catalogRecord()
    XCTAssertEqual(run(input), run(input))
  }

  func testLongScriptsHonorTheCooperativeBudget() {
    XCTAssertEqual(run(trainRecord(), operations: 1), .incomplete)
  }

  func testCampaignExecutesTheVersioningAdapter() {
    var invalid = admissionRecord()
    version(1, 2, at: 2, in: &invalid)
    let configuration = DeviceKitFuzzConfiguration(
      side: .familyProtocolMessages, seed: 0x19d4, iterations: 96,
      maximumInputBytes: 80, maximumCorpusEntries: 64, operationBudget: 128)!
    let result = runDeviceKitFuzzCampaign(
      configuration: configuration,
      seeds: [admissionRecord(), trainRecord(), sunsetRecord(), catalogRecord(), invalid],
      execute: executeDeviceKitVersioningFuzzInput)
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
      switch index % 4 {
      case 0: input.append(contentsOf: admissionRecord())
      case 1: input.append(contentsOf: trainRecord())
      case 2: input.append(contentsOf: sunsetRecord())
      default: input.append(contentsOf: catalogRecord())
      }
    }
    var best = UInt64.max
    for _ in 0..<6 {
      let start = Self.nanoseconds()
      guard case .completed = run(input, operations: UInt64(records * 16)) else {
        XCTFail("versioning benchmark script did not complete")
        break
      }
      best = min(best, Self.nanoseconds() - start)
    }
    return best
  }

  /// Records and required-driver populations are bounded, so execution cost
  /// follows scripted records rather than campaign history or retained state.
  func testExecutionBenchmarkScalesWithScriptOperationsNotHistory() {
    let small = measure(records: 8)
    let large = measure(records: 64)
    print("Versioning fuzz oracle benchmark: \(small) ns small, \(large) ns large")
    XCTAssertLessThanOrEqual(
      large, small * 12 + 5_000_000,
      "versioning fuzz oracle cost grew faster than linear script execution")
  }
}
