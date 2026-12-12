import TarwinDeviceKit
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

final class DeviceKitPciAdmissionFuzzingTests: XCTestCase {
  private func run(
    _ input: [UInt8], operations: UInt64 = 512
  ) -> DeviceKitFuzzOutcome {
    var budget = DeviceKitFuzzBudget(operations: operations)
    return executeDeviceKitPciSvaErrorFuzzInput(input, budget: &budget)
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

  /// An SVA admission record with all three capabilities present and valid,
  /// full platform support and a page-request allocation inside capacity.
  /// Capability widths use the edge selector's maximum case (6), which the
  /// width mapping clamps to the architected twenty bits.
  private func validSvaRecord() -> [UInt8] {
    var record = record(0)
    record[1] = 0x3f  // needs SVA, all capabilities, full platform support
    record[4] = 6  // PRI capacity at the fixture ceiling
    record[8] = 6  // device PASID width twenty bits
    record[9] = 6  // platform PASID width twenty bits
    record[12] = 1  // requested allocation of one page request
    return record
  }

  /// A well-formed AER sample: one unmasked fatal uncorrectable error, one
  /// masked correctable error and no logging evidence. The capabilities
  /// dword is absent so the first-error pointer is not promoted.
  private func validAerRecord() -> [UInt8] {
    var record = record(1)
    write32(1 << 13, into: &record, at: 4)  // advisory nonfatal correctable status
    write32(1 << 13, into: &record, at: 8)  // masked, so it is not reported
    write32(1 << 18, into: &record, at: 12)  // malformed-TLP uncorrectable status
    write32(1 << 18, into: &record, at: 20)  // severity makes it fatal
    return record
  }

  /// A well-formed AER sample whose logged malformed TLP carries header and
  /// prefix evidence. The capabilities dword admits exactly the architected
  /// bits: first-error pointer 18, completion-timeout logging incapable,
  /// TLP prefix log present.
  private func validLoggedAerRecord() -> [UInt8] {
    var record = validAerRecord()
    write32(18 | (1 << 11), into: &record, at: 24)  // pointer 18, prefix present
    record[28] = 7  // capabilities, header log and prefix log present
    write32(0xdead_beef, into: &record, at: 32)
    write32(0x0102_0304, into: &record, at: 48)
    return record
  }

  func testValidAdmissionScriptsComplete() {
    let inputs = [
      validSvaRecord(),
      validAerRecord(),
      validLoggedAerRecord(),
    ]
    for input in inputs {
      guard case .completed(let coverage) = run(input) else {
        XCTFail("a valid PCI admission script did not complete")
        continue
      }
      XCTAssertFalse(coverage.isEmpty)
    }
  }

  func testMalformedAdmissionEvidenceIsOrdinaryFuzzBehavior() {
    var badWidth = validSvaRecord()
    badWidth[8] = 7  // device PASID width just past the architected twenty
    var zeroAllocation = validSvaRecord()
    zeroAllocation[12] = 0  // a zero page-request allocation is never exact
    var reservedBits = validAerRecord()
    write32(1 << 1, into: &reservedBits, at: 12)  // reserved uncorrectable bit
    reservedBits[3] = 4  // pass the status dword through unmasked
    var prefixWithoutLog = validLoggedAerRecord()
    prefixWithoutLog[28] = 6  // prefix evidence without its header log

    for input in [badWidth, zeroAllocation, reservedBits, prefixWithoutLog] {
      guard case .completed(let coverage) = run(input) else {
        XCTFail("malformed PCI admission evidence was treated as a target failure")
        continue
      }
      XCTAssertFalse(coverage.isEmpty)
    }
  }

  func testAdmissionRefusalsRemainExactBehavior() {
    var missingPri = validSvaRecord()
    missingPri[1] = 0x3b  // the PRI capability is absent
    var acsBlocked = validSvaRecord()
    acsBlocked[1] = 0x3f | 0x40  // ACS translation blocking refuses the feature
    var notNeeded = validSvaRecord()
    notNeeded[1] = 0x3e  // the family does not need shared virtual addressing

    for input in [missingPri, acsBlocked, notNeeded] {
      guard case .completed = run(input) else {
        XCTFail("an SVA admission refusal became a target failure")
        continue
      }
    }
  }

  func testTargetExecutionIsDeterministic() {
    let input = validSvaRecord() + validAerRecord() + validLoggedAerRecord()
    XCTAssertEqual(run(input), run(input))
  }

  func testLongScriptsHonorTheCooperativeBudget() {
    let input = validAerRecord() + validAerRecord()
    XCTAssertEqual(run(input, operations: 1), .incomplete)
  }

  func testCampaignExecutesThePciAdmissionAdapter() {
    let configuration = DeviceKitFuzzConfiguration(
      side: .familyProtocolMessages, seed: 0x4a7d, iterations: 96,
      maximumInputBytes: 128, maximumCorpusEntries: 64, operationBudget: 512)!
    let result = runDeviceKitFuzzCampaign(
      configuration: configuration,
      seeds: [
        validSvaRecord(),
        validAerRecord(),
        validLoggedAerRecord(),
      ],
      execute: executeDeviceKitPciSvaErrorFuzzInput)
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
        XCTFail("PCI admission fuzz benchmark script did not complete")
        break
      }
      best = min(best, Self.nanoseconds() - start)
    }
    return best
  }

  /// The fixture population is fixed, so execution cost follows scripted
  /// records rather than campaign history or prior state.
  func testExecutionBenchmarkScalesWithScriptOperationsNotHistory() {
    let small = measure(record: validLoggedAerRecord(), records: 8)
    let large = measure(record: validLoggedAerRecord(), records: 64)
    print("PCI admission fuzz oracle benchmark: \(small) ns small, \(large) ns large")
    XCTAssertLessThanOrEqual(
      large, small * 12 + 5_000_000,
      "PCI admission fuzz oracle cost grew faster than linear script execution")
  }
}
