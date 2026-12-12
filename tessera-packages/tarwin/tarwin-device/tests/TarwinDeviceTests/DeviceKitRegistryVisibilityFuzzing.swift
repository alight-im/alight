import TarwinDeviceKit
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

final class DeviceKitRegistryVisibilityFuzzingTests: XCTestCase {
  private func run(
    _ input: [UInt8], operations: UInt64 = 256
  ) -> DeviceKitFuzzOutcome {
    var budget = DeviceKitFuzzBudget(operations: operations)
    return executeDeviceKitRegistryVisibilityFuzzInput(input, budget: &budget)
  }

  private func record(_ operation: UInt8) -> [UInt8] {
    var record = [UInt8](repeating: 0, count: 64)
    record[0] = operation
    return record
  }

  /// One USB node viewed by a consenting application whose grant matches the
  /// node's decoded vendor/product identity. Only the vendor property is
  /// published to applications.
  private func applicationUsbRecord(operation: UInt8 = 0) -> [UInt8] {
    var record = record(operation)
    record[1] = 5  // application
    record[2] = 1  // user consent
    record[4] = 0  // UsbDevice fixture family
    record[56] = 1  // exact grant
    record[61] = 1  // publish usb.vendor
    return record
  }

  /// One Battery node viewed by the power service. Battery is a
  /// system-service family, so the complete node remains visible.
  private func powerBatteryRecord(operation: UInt8 = 1) -> [UInt8] {
    var record = record(operation)
    record[1] = 2  // authenticated system service
    record[4] = 8  // Battery fixture family
    record[15] = 7  // power service
    return record
  }

  /// One GPU node viewed through KMetal with its entitlement satisfied.
  private func kmetalGpuRecord(operation: UInt8 = 1) -> [UInt8] {
    var record = record(operation)
    record[1] = 3
    record[2] = 1
    record[4] = 2
    return record
  }

  func testRepresentativeVisibilityScriptsComplete() {
    let inputs = [
      record(0),
      powerBatteryRecord(),
      kmetalGpuRecord(),
      applicationUsbRecord(),
      applicationUsbRecord(operation: 1),
      applicationUsbRecord(operation: 2),
    ]
    for input in inputs {
      guard case .completed(let coverage) = run(input) else {
        XCTFail("a representative registry-visibility script did not complete")
        continue
      }
      XCTAssertFalse(coverage.isEmpty)
    }
  }

  func testRefusedAndWrongIdentityEvidenceIsOrdinaryBehavior() {
    var noConsent = applicationUsbRecord()
    noConsent[2] = 0
    var wrongGrant = applicationUsbRecord()
    wrongGrant[56] = 2
    var wrongService = powerBatteryRecord()
    wrongService[15] = 1
    var unknownFamily = record(1)
    unknownFamily[4] = 9
    unknownFamily[1] = 1  // even the kernel cannot use an unknown family

    for input in [noConsent, wrongGrant, wrongService, unknownFamily] {
      guard case .completed = run(input) else {
        XCTFail("authority refusal evidence became a target failure")
        continue
      }
    }
  }

  func testHiddenPropertyQueriesAreOrdinaryBehavior() {
    var correctPublished = applicationUsbRecord(operation: 2)
    correctPublished[58] = 1  // correct value
    correctPublished[59] = 0  // usb.vendor
    var correctHidden = applicationUsbRecord(operation: 2)
    correctHidden[58] = 1
    correctHidden[59] = 2  // usb.serial exists but is not published
    var absentKey = applicationUsbRecord(operation: 2)
    absentKey[58] = 3
    var absentFamily = applicationUsbRecord(operation: 2)
    absentFamily[57] = 2

    for input in [correctPublished, correctHidden, absentKey, absentFamily] {
      guard case .completed = run(input) else {
        XCTFail("a hidden or absent query fact became a target failure")
        continue
      }
    }
  }

  func testTargetExecutionIsDeterministic() {
    let input = applicationUsbRecord(operation: 2) + powerBatteryRecord() + kmetalGpuRecord()
    XCTAssertEqual(run(input), run(input))
  }

  func testLongScriptsHonorTheCooperativeBudget() {
    let input = applicationUsbRecord() + powerBatteryRecord() + kmetalGpuRecord()
    XCTAssertEqual(run(input, operations: 1), .incomplete)
  }

  func testCampaignExecutesTheRegistryVisibilityAdapter() {
    let configuration = DeviceKitFuzzConfiguration(
      side: .familyProtocolMessages, seed: 0x5e47, iterations: 96,
      maximumInputBytes: 128, maximumCorpusEntries: 64, operationBudget: 256)!
    let result = runDeviceKitFuzzCampaign(
      configuration: configuration,
      seeds: [
        applicationUsbRecord(),
        applicationUsbRecord(operation: 2),
        powerBatteryRecord(),
        kmetalGpuRecord(),
      ],
      execute: executeDeviceKitRegistryVisibilityFuzzInput)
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
      input.append(contentsOf: applicationUsbRecord(operation: UInt8(index % 3)))
    }
    var best = UInt64.max
    for _ in 0..<6 {
      let start = Self.nanoseconds()
      guard case .completed = run(input, operations: UInt64(records * 8)) else {
        XCTFail("registry visibility benchmark script did not complete")
        break
      }
      best = min(best, Self.nanoseconds() - start)
    }
    return best
  }

  /// The fixture population is bounded inside every record, so execution cost
  /// follows scripted records rather than campaign history or retained state.
  func testExecutionBenchmarkScalesWithScriptOperationsNotHistory() {
    let small = measure(records: 8)
    let large = measure(records: 64)
    print("Registry visibility fuzz oracle benchmark: \(small) ns small, \(large) ns large")
    XCTAssertLessThanOrEqual(
      large, small * 12 + 5_000_000,
      "registry visibility fuzz oracle cost grew faster than linear script execution")
  }
}
