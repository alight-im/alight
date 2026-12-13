import XCTest
@testable import TarwinDeviceKit

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

final class DeviceKitFamilyRegistrationFuzzingTests: XCTestCase {
  private func record() -> [UInt8] {
    [UInt8](repeating: 0, count: 32)
  }

  private func run(
    _ input: [UInt8], operations: UInt64 = 128
  ) -> DeviceKitFuzzOutcome {
    var budget = DeviceKitFuzzBudget(operations: operations)
    return executeDeviceKitFamilyRegistrationFuzzInput(input, budget: &budget)
  }

  private func makeAcceptedRecord() -> [UInt8] {
    var input = record()
    // I2C is catalogued and driver-consumable. Node one is bound for
    // registration; catalog and manifest membership are present without a
    // duplicate endpoint.
    input[0] = 0
    input[1] = 0
    input[2] = 1
    input[3] = 0x06
    // The connection uses the same driver-consumable family and consumer
    // node, with catalog, use, exact endpoint grant, live target and target
    // endpoint evidence all present.
    input[4] = 0
    input[5] = 0
    input[6] = 0x1f
    input[7] = 0
    return input
  }

  func testExactAuthorityEvidenceCanBeAccepted() {
    guard case .completed(let coverage) = run(makeAcceptedRecord()) else {
      return XCTFail("exact family authority evidence did not complete")
    }
    XCTAssertFalse(coverage.isEmpty)
  }

  func testMalformedAndUnknownFamiliesAreOrdinaryInput() {
    var input = makeAcceptedRecord()
    input[0] = 7  // empty registration family spelling
    input[4] = 6  // a family absent from the served catalog
    guard case .completed = run(input) else {
      return XCTFail("malformed family evidence became a target failure")
    }
  }

  func testForeignNodeAndGrantEvidenceIsOrdinaryInput() {
    var input = makeAcceptedRecord()
    input[2] = 0  // neither bound nor published
    input[5] = 2  // zero consumer node
    input[6] = 0x4b  // near-miss grants, target and endpoint present
    guard case .completed = run(input) else {
      return XCTFail("foreign node or grant evidence became a target failure")
    }
  }

  func testRemovedAndUnavailableTargetsAreOrdinaryInput() {
    var input = makeAcceptedRecord()
    input[3] |= 1  // registration node removed
    input[7] = 7  // removed target state
    input[6] &= ~UInt8(16)  // target lacks the family endpoint
    guard case .completed = run(input) else {
      return XCTFail("removed or unavailable endpoint evidence became a target failure")
    }
  }

  func testAuthorityEvidenceIsDeterministic() {
    var input = makeAcceptedRecord()
    input[6] = 0x40
    XCTAssertEqual(run(input), run(input))
  }

  func testScriptsHonorTheCooperativeBudget() {
    XCTAssertEqual(run(makeAcceptedRecord(), operations: 1), .incomplete)
  }

  func testCampaignExecutesTheFamilyRegistrationAdapter() {
    var malformed = makeAcceptedRecord()
    malformed[0] = 7
    malformed[4] = 6
    var foreign = makeAcceptedRecord()
    foreign[2] = 0
    foreign[6] = 0x40
    var removed = makeAcceptedRecord()
    removed[3] |= 1
    removed[7] = 7
    let configuration = DeviceKitFuzzConfiguration(
      side: .familyProtocolMessages, seed: 0xf411e, iterations: 96,
      maximumInputBytes: 48, maximumCorpusEntries: 64, operationBudget: 96)!
    let result = runDeviceKitFuzzCampaign(
      configuration: configuration,
      seeds: [record(), makeAcceptedRecord(), malformed, foreign, removed],
      execute: executeDeviceKitFamilyRegistrationFuzzInput)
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
      input.append(contentsOf: index == 0 ? makeAcceptedRecord() : record())
    }
    var best = UInt64.max
    for _ in 0..<6 {
      let start = Self.nanoseconds()
      guard case .completed = run(input, operations: UInt64(records * 8)) else {
        XCTFail("family-registration benchmark script did not complete")
        break
      }
      best = min(best, Self.nanoseconds() - start)
    }
    return best
  }

  /// Records and authority sets are bounded, so execution cost follows the
  /// two operations in each record rather than campaign history.
  func testExecutionBenchmarkScalesWithScriptOperationsNotHistory() {
    let small = measure(records: 8)
    let large = measure(records: 64)
    print("Family-registration fuzz oracle benchmark: \(small) ns small, \(large) ns large")
    XCTAssertLessThanOrEqual(
      large, small * 12 + 5_000_000,
      "family-registration fuzz oracle cost grew faster than linear script execution")
  }
}
