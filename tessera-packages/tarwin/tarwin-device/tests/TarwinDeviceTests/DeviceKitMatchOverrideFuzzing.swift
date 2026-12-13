import TarwinDeviceKit
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

final class DeviceKitMatchOverrideFuzzingTests: XCTestCase {
  private func run(
    _ input: [UInt8], operations: UInt64 = 256
  ) -> DeviceKitFuzzOutcome {
    var budget = DeviceKitFuzzBudget(operations: operations)
    return executeDeviceKitMatchOverrideFuzzInput(input, budget: &budget)
  }

  private func record(count: UInt8) -> [UInt8] {
    var record = [UInt8](repeating: 0, count: 64)
    record[0] = count
    return record
  }

  /// One pin of the vendor package/driver pair present in the candidate
  /// fixture.
  private func pinVendorRecord() -> [UInt8] {
    record(count: 1)
  }

  /// Exclude the bad driver and prefer generic drivers. The first descriptor
  /// names bad-package/bad-driver as an exclusion; the second is
  /// prefer-generic.
  private func excludeBadPreferGenericRecord() -> [UInt8] {
    var record = record(count: 2)
    record[8] = 2
    record[9] = 2
    record[10] = 1
    record[14] = 1
    record[15] = 1
    record[16] = 2
    return record
  }

  private func duplicateRecord() -> [UInt8] {
    var record = pinVendorRecord()
    record[0] = 2
    record[17] = 1  // copy the previous override exactly
    return record
  }

  private func multiplePinsRecord() -> [UInt8] {
    var record = record(count: 2)
    record[14] = 1
    record[15] = 1
    record[16] = 0
    return record
  }

  private func conflictingPinAndExclusionRecord() -> [UInt8] {
    var record = pinVendorRecord()
    record[0] = 2
    record[17] = 2  // exclude the identity of the earlier pin
    return record
  }

  private func malformedIdentityRecord() -> [UInt8] {
    var record = record(count: 1)
    record[12] = 1  // force an empty package identity
    return record
  }

  func testValidOverrideScriptsComplete() {
    for input in [record(count: 0), pinVendorRecord(), excludeBadPreferGenericRecord()] {
      guard case .completed(let coverage) = run(input) else {
        XCTFail("a valid match-override script did not complete")
        continue
      }
      XCTAssertFalse(coverage.isEmpty)
    }
  }

  func testMalformedReplacementEvidenceIsOrdinaryBehavior() {
    let inputs = [
      duplicateRecord(),
      multiplePinsRecord(),
      conflictingPinAndExclusionRecord(),
      malformedIdentityRecord(),
      record(count: 17),
    ]
    for input in inputs {
      guard case .completed = run(input) else {
        XCTFail("invalid replacement evidence became a target failure")
        continue
      }
    }
  }

  func testAbsentPinnedDriverHasNoFallbackAsOrdinaryBehavior() {
    var record = record(count: 1)
    record[8] = 4
    record[9] = 4
    record[10] = 0
    guard case .completed = run(record) else {
      return XCTFail("an absent pinned driver became a target failure")
    }
  }

  func testTargetExecutionIsDeterministic() {
    let input = pinVendorRecord() + excludeBadPreferGenericRecord() + duplicateRecord()
    XCTAssertEqual(run(input), run(input))
  }

  func testLongScriptsHonorTheCooperativeBudget() {
    let input = pinVendorRecord() + excludeBadPreferGenericRecord()
    XCTAssertEqual(run(input, operations: 1), .incomplete)
  }

  func testCampaignExecutesTheMatchOverrideAdapter() {
    let configuration = DeviceKitFuzzConfiguration(
      side: .familyProtocolMessages, seed: 0x6a05, iterations: 96,
      maximumInputBytes: 128, maximumCorpusEntries: 64, operationBudget: 256)!
    let result = runDeviceKitFuzzCampaign(
      configuration: configuration,
      seeds: [
        pinVendorRecord(),
        excludeBadPreferGenericRecord(),
        duplicateRecord(),
        conflictingPinAndExclusionRecord(),
        record(count: 17),
      ],
      execute: executeDeviceKitMatchOverrideFuzzInput)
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
      input.append(contentsOf: index % 2 == 0 ? pinVendorRecord() : excludeBadPreferGenericRecord())
    }
    var best = UInt64.max
    for _ in 0..<6 {
      let start = Self.nanoseconds()
      guard case .completed = run(input, operations: UInt64(records * 16)) else {
        XCTFail("match-override benchmark script did not complete")
        break
      }
      best = min(best, Self.nanoseconds() - start)
    }
    return best
  }

  /// Candidate population is fixed, so execution cost follows decoded policy
  /// entries rather than campaign history or committed registry state.
  func testExecutionBenchmarkScalesWithScriptOperationsNotHistory() {
    let small = measure(records: 8)
    let large = measure(records: 64)
    print("Match-override fuzz oracle benchmark: \(small) ns small, \(large) ns large")
    XCTAssertLessThanOrEqual(
      large, small * 12 + 5_000_000,
      "match-override fuzz oracle cost grew faster than linear script execution")
  }
}
