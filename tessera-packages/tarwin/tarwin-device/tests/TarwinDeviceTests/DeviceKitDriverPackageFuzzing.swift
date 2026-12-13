import XCTest
@testable import TarwinDeviceKit

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

final class DeviceKitDriverPackageFuzzingTests: XCTestCase {
  private func record(operation: UInt8 = 0) -> [UInt8] {
    var record = [UInt8](repeating: 0, count: 96)
    record[0] = operation
    return record
  }

  private func configureValidDriver(_ index: Int, in input: inout [UInt8]) {
    let base = 8 + index * 10
    input[base + 4] = 12
    input[base + 5] = 12
    input[base + 7] = 12
    input[base + 8] = 12
  }

  private func validValidationRecord() -> [UInt8] {
    var input = record()
    configureValidDriver(0, in: &input)
    return input
  }

  private func admissionRecord() -> [UInt8] {
    record(operation: 1)
  }

  private func run(
    _ input: [UInt8], operations: UInt64 = 512
  ) -> DeviceKitFuzzOutcome {
    var budget = DeviceKitFuzzBudget(operations: operations)
    return executeDeviceKitDriverPackageFuzzInput(input, budget: &budget)
  }

  func testRepresentativeValidManifestCompletes() {
    guard case .completed(let coverage) = run(validValidationRecord()) else {
      return XCTFail("a well-formed driver package did not complete")
    }
    XCTAssertFalse(coverage.isEmpty)
  }

  func testPackageLevelMalformedEvidenceIsOrdinaryBehavior() {
    var input = validValidationRecord()
    input[1] = 0x1f
    guard case .completed = run(input) else {
      return XCTFail("malformed package-level evidence became a target failure")
    }
  }

  func testDuplicateAndEmptyDriverEvidenceIsOrdinaryBehavior() {
    var input = validValidationRecord()
    input[2] = 1  // two drivers
    configureValidDriver(1, in: &input)
    input[8] = 2
    input[18] = 2
    input[9] = 1
    input[19] = 1
    guard case .completed = run(input) else {
      return XCTFail("duplicate or empty driver evidence became a target failure")
    }
  }

  func testFamilyAndSharedProcessEvidenceIsOrdinaryBehavior() {
    var input = validValidationRecord()
    let driver = 8
    input[driver + 3] = 4  // offered Display
    input[driver + 6] = 5  // used kernel-only Block
    input[driver + 9] = 1  // shared process model
    guard case .completed = run(input) else {
      return XCTFail("family authority or shared-process evidence became a target failure")
    }

    input[driver + 3] = 8  // empty offered family
    input[driver + 6] = 7  // unknown used family
    guard case .completed = run(input) else {
      return XCTFail("empty or unknown family evidence became a target failure")
    }
  }

  func testFirmwareEvidenceIsOrdinaryBehavior() {
    var input = validValidationRecord()
    input[56] = 1  // empty path
    input[60] = 2  // exact copy of the first decoded path
    input[64] = 3  // shared resource spelling
    guard case .completed = run(input) else {
      return XCTFail("firmware path evidence became a target failure")
    }
  }

  func testSignatureAndConsentEvidenceCompletes() {
    for signature in 0..<3 {
      for mode in 0..<4 {
        for generic in 0..<2 {
          var input = admissionRecord()
          input[1] = UInt8(signature)
          input[2] = UInt8(mode)
          input[3] = UInt8(generic)
          guard case .completed = run(input) else {
            return XCTFail("signature or install-consent evidence became a target failure")
          }
        }
      }
    }
  }

  func testTargetExecutionIsDeterministic() {
    var admission = admissionRecord()
    admission[1] = 2
    admission[2] = 3
    let input = validValidationRecord() + admission
    XCTAssertEqual(run(input), run(input))
  }

  func testLongScriptsHonorTheCooperativeBudget() {
    XCTAssertEqual(run(validValidationRecord(), operations: 1), .incomplete)
  }

  func testCampaignExecutesTheDriverPackageAdapter() {
    var admission = admissionRecord()
    admission[1] = 2
    admission[2] = 3
    var malformed = validValidationRecord()
    malformed[1] = 0x1f

    let configuration = DeviceKitFuzzConfiguration(
      side: .familyProtocolMessages, seed: 0x7a9c, iterations: 96,
      maximumInputBytes: 128, maximumCorpusEntries: 64, operationBudget: 256)!
    let result = runDeviceKitFuzzCampaign(
      configuration: configuration,
      seeds: [validValidationRecord(), admission, malformed],
      execute: executeDeviceKitDriverPackageFuzzInput)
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
      if index % 2 == 0 {
        input.append(contentsOf: validValidationRecord())
      } else {
        input.append(contentsOf: admissionRecord())
      }
    }
    var best = UInt64.max
    for _ in 0..<6 {
      let start = Self.nanoseconds()
      guard case .completed = run(input, operations: UInt64(records * 32)) else {
        XCTFail("driver-package benchmark script did not complete")
        break
      }
      best = min(best, Self.nanoseconds() - start)
    }
    return best
  }

  /// Records and manifest populations are bounded, so execution cost follows
  /// scripted records rather than campaign history or retained state.
  func testExecutionBenchmarkScalesWithScriptOperationsNotHistory() {
    let small = measure(records: 8)
    let large = measure(records: 64)
    print("Driver-package fuzz oracle benchmark: \(small) ns small, \(large) ns large")
    XCTAssertLessThanOrEqual(
      large, small * 12 + 5_000_000,
      "driver-package fuzz oracle cost grew faster than linear script execution")
  }
}
