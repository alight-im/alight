import TarwinDeviceKit
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

final class DeviceKitPciFeatureFuzzingTests: XCTestCase {
  private func run(
    _ input: [UInt8], operations: UInt64 = 512
  ) -> DeviceKitFuzzOutcome {
    var budget = DeviceKitFuzzBudget(operations: operations)
    return executeDeviceKitPciFeatureFuzzInput(input, budget: &budget)
  }

  private func record(_ operation: UInt8) -> [UInt8] {
    var record = [UInt8](repeating: 0, count: 64)
    record[0] = operation
    return record
  }

  private func write32(_ value: UInt32, into record: inout [UInt8], at index: Int) {
    record[index] = UInt8(value & 0xff)
    record[index + 1] = UInt8((value >> 8) & 0xff)
    record[index + 2] = UInt8((value >> 16) & 0xff)
    record[index + 3] = UInt8((value >> 24) & 0xff)
  }

  /// A resize record with support for 1, 2 and 4 MiB, a current 1 MiB BAR
  /// and a platform maximum at the top architectural size.
  private func validResizeRecord() -> [UInt8] {
    var record = record(0)
    record[1] = 1
    record[2] = 0x07
    record[6] = 3
    record[14] = 6
    record[22] = 1
    return record
  }

  /// Two valid but different L1 PM Substate capability words. Neither uses
  /// the reserved T_POWER_ON scale and both set the aggregate support bit.
  private func validL1TimingRecord() -> [UInt8] {
    var record = record(1)
    write32(0x0021_0810, into: &record, at: 24)
    write32(0x0012_0410, into: &record, at: 28)
    return record
  }

  /// Two canonical VF BAR windows for two virtual functions. Descriptor
  /// integers choose exact lower/upper page-count boundaries; aperture bases
  /// remain aligned and disjoint by fixture position.
  private func validSriovAssignmentRecord() -> [UInt8] {
    var record = record(2)
    record[1] = 2  // two virtual functions
    record[3] = 1  // display-class VF evidence for aperture conversion
    record[4] = 2  // two windows

    record[16] = 0  // BAR zero
    record[17] = 1  // prefetchable
    record[18] = 3  // minimum one-page per-VF slice
    record[20] = 6  // maximum thirty-two-page aperture
    record[22] = 0

    record[32] = 1  // BAR one
    record[33] = 0  // non-prefetchable
    record[34] = 3
    record[36] = 6
    record[38] = 0
    return record
  }

  /// The same canonical resource script with both windows using 64 KiB
  /// composition pages. Page units scale every extent, so this remains an
  /// accepted uniform-page publication rather than merely malformed evidence.
  private func validLargePageSriovAssignmentRecord() -> [UInt8] {
    var record = validSriovAssignmentRecord()
    record[24] = 3
    record[40] = 3
    return record
  }

  func testValidPciFeatureScriptsComplete() {
    let inputs = [
      validResizeRecord(),
      validL1TimingRecord(),
      validSriovAssignmentRecord(),
      validLargePageSriovAssignmentRecord(),
    ]
    for input in inputs {
      guard case .completed(let coverage) = run(input) else {
        XCTFail("a valid PCI feature script did not complete")
        continue
      }
      XCTAssertFalse(coverage.isEmpty)
    }
  }

  func testMalformedFeatureEvidenceIsOrdinaryFuzzBehavior() {
    var badResize = validResizeRecord()
    badResize[5] = 0xf0  // unrepresentable high supported-size bits
    var badL1 = validL1TimingRecord()
    write32(0x0003_0010, into: &badL1, at: 24)  // reserved T_POWER_ON scale
    var duplicateWindows = validSriovAssignmentRecord()
    duplicateWindows[32] = 0  // duplicate BAR zero resource evidence
    var mixedPages = validSriovAssignmentRecord()
    mixedPages[40] = 3  // the second window alone uses a different page size

    for input in [badResize, badL1, duplicateWindows, mixedPages] {
      guard case .completed(let coverage) = run(input) else {
        XCTFail("malformed PCI evidence was treated as a target failure")
        continue
      }
      XCTAssertFalse(coverage.isEmpty)
    }
  }

  func testResourcePublicationRefusalsRemainExactBehavior() {
    var wrongIndex = validSriovAssignmentRecord()
    wrongIndex[2] = 1
    var duplicateRequester = validSriovAssignmentRecord()
    duplicateRequester[2] = 2
    var overlappingWindows = validSriovAssignmentRecord()
    overlappingWindows[2] = 8

    for input in [wrongIndex, duplicateRequester, overlappingWindows] {
      guard case .completed = run(input) else {
        XCTFail("an SR-IOV publication refusal became a target failure")
        continue
      }
    }
  }

  func testTargetExecutionIsDeterministic() {
    let input = validResizeRecord() + validL1TimingRecord() + validSriovAssignmentRecord()
    XCTAssertEqual(run(input), run(input))
  }

  func testLongScriptsHonorTheCooperativeBudget() {
    let input = validSriovAssignmentRecord() + validSriovAssignmentRecord()
    XCTAssertEqual(run(input, operations: 1), .incomplete)
  }

  func testCampaignExecutesThePciFeatureAdapter() {
    let configuration = DeviceKitFuzzConfiguration(
      side: .familyProtocolMessages, seed: 0x9c1e, iterations: 96,
      maximumInputBytes: 128, maximumCorpusEntries: 64, operationBudget: 512)!
    let result = runDeviceKitFuzzCampaign(
      configuration: configuration,
      seeds: [
        validResizeRecord(),
        validL1TimingRecord(),
        validSriovAssignmentRecord(),
        validLargePageSriovAssignmentRecord(),
      ],
      execute: executeDeviceKitPciFeatureFuzzInput)
    XCTAssertNil(result.failure)
    XCTAssertEqual(result.executions, 96)
    XCTAssertGreaterThan(result.coverageEdges, 0)
  }

  private static func nanoseconds() -> UInt64 {
    var time = timespec()
    clock_gettime(CLOCK_MONOTONIC, &time)
    return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
  }

  private func repeated(_ record: [UInt8], records: Int) -> [UInt8] {
    var input: [UInt8] = []
    for _ in 0..<records { input.append(contentsOf: record) }
    return input
  }

  private func measure(record: [UInt8], records: Int) -> UInt64 {
    let input = repeated(record, records: records)
    var best = UInt64.max
    for _ in 0..<6 {
      let start = Self.nanoseconds()
      guard case .completed = run(input) else {
        XCTFail("PCI feature fuzz benchmark script did not complete")
        break
      }
      best = min(best, Self.nanoseconds() - start)
    }
    return best
  }

  /// The fixture population is fixed, so execution cost follows scripted
  /// records, VFs and windows rather than campaign history or prior state.
  func testExecutionBenchmarkScalesWithScriptOperationsNotHistory() {
    let small = measure(record: validSriovAssignmentRecord(), records: 8)
    let large = measure(record: validSriovAssignmentRecord(), records: 64)
    print("PCI feature fuzz oracle benchmark: \(small) ns small, \(large) ns large")
    XCTAssertLessThanOrEqual(
      large, small * 12 + 5_000_000,
      "PCI feature fuzz oracle cost grew faster than linear script execution")
  }
}
