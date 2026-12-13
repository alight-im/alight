import TarwinDeviceKit
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

final class DeviceKitMatchFuzzingTests: XCTestCase {
  private func run(
    _ input: [UInt8], operations: UInt64 = 256
  ) -> DeviceKitFuzzOutcome {
    var budget = DeviceKitFuzzBudget(operations: operations)
    return executeDeviceKitMatchFuzzInput(input, budget: &budget)
  }

  private func record(_ operation: UInt8) -> [UInt8] {
    var record = [UInt8](repeating: 0, count: 80)
    record[0] = operation
    return record
  }

  private func putUInt16(_ value: UInt16, at index: Int, into record: inout [UInt8]) {
    record[index] = UInt8(truncatingIfNeeded: value)
    record[index + 1] = UInt8(truncatingIfNeeded: value >> 8)
  }

  /// One valid present-form dictionary for `pci.vendor` with score zero.
  private func validDictionaryRecord() -> [UInt8] {
    var record = record(0)
    record[9] = 5  // present
    return record
  }

  /// One scalar `pci.vendor` form whose node evidence mode is selected by
  /// descriptor byte three.
  private func scalarMatchRecord(mode: UInt8) -> [UInt8] {
    var record = record(1)
    record[9] = 0  // scalar
    record[11] = mode
    return record
  }

  /// One range form at the rounded floating-point `UInt64` boundary whose
  /// node evidence mode is selected by descriptor byte three.
  private func boundaryFloatingRangeRecord(mode: UInt8) -> [UInt8] {
    var record = record(1)
    record[9] = 2  // range
    record[11] = mode
    record[12] = 8  // low edge UInt64.max
    record[16] = 8  // high edge UInt64.max
    return record
  }

  private func rankingRecord() -> [UInt8] {
    var record = record(2)
    record[60] = 2  // window end year 27
    record[61] = 3  // window end month 11
    return record
  }

  /// Encode one ranking candidate. `mask` names bits in the fixture key
  /// order, score mode six means the exact ordinary score in `score`, and
  /// version mode selects the window edge.
  private func candidate(
    _ index: Int, in record: inout [UInt8], mask: UInt8, score: UInt16,
    versionMode: UInt8, mismatch: Bool = false, scoreMode: UInt8 = 6
  ) {
    let base = 8 + index * 12
    record[base] = mask
    record[base + 1] = mismatch ? 2 : 0
    record[base + 2] = scoreMode
    putUInt16(score, at: base + 3, into: &record)
    record[base + 5] = versionMode
  }

  func testRepresentativeValidationScriptsComplete() {
    var validMask = record(0)
    validMask[9] = 3  // mask
    validMask[12] = 0xff
    validMask[16] = 0x0f

    var validPrefix = record(0)
    validPrefix[9] = 4
    validPrefix[20] = 1  // one-byte prefix

    for input in [validDictionaryRecord(), validMask, validPrefix] {
      guard case .completed(let coverage) = run(input) else {
        XCTFail("a representative dictionary-validation script did not complete")
        continue
      }
      XCTAssertFalse(coverage.isEmpty)
    }
  }

  func testMalformedDictionaryEvidenceIsOrdinaryBehavior() {
    var duplicate = validDictionaryRecord()
    duplicate[1] = 1  // two forms
    duplicate[24] = 12  // copy the first key
    duplicate[25] = 5

    var unknownKey = validDictionaryRecord()
    unknownKey[8] = 11

    var invalidScore = validDictionaryRecord()
    invalidScore[2] = 4  // 1,001

    var emptyAnyOf = validDictionaryRecord()
    emptyAnyOf[9] = 1
    emptyAnyOf[21] = 0

    var invertedRange = validDictionaryRecord()
    invertedRange[9] = 2
    invertedRange[12] = 0x1f  // ordinary low 31
    invertedRange[16] = 0x0e  // ordinary high 30; both low nibbles select ordinary values

    var impossibleMask = validDictionaryRecord()
    impossibleMask[9] = 3
    impossibleMask[12] = 0xff
    impossibleMask[16] = 0x1f  // bits outside the mask through ordinary encoding

    for input in [duplicate, unknownKey, invalidScore, emptyAnyOf, invertedRange, impossibleMask] {
      guard case .completed = run(input) else {
        XCTFail("malformed dictionary evidence became a target failure")
        continue
      }
    }
  }

  func testExactListAndHostilePropertyShapesAreOrdinaryBehavior() {
    let inputs = [
      scalarMatchRecord(mode: 0),  // exact scalar
      scalarMatchRecord(mode: 1),  // one-off scalar
      scalarMatchRecord(mode: 2),  // direct array element
      scalarMatchRecord(mode: 3),  // nested array is not flattened
      scalarMatchRecord(mode: 4),  // wrong type
      scalarMatchRecord(mode: 5),  // absent
      boundaryFloatingRangeRecord(mode: 0x80),  // exact value rounded to 2^64 as f64
      boundaryFloatingRangeRecord(mode: 0x82),  // the same value as a direct array element
    ]
    for input in inputs {
      guard case .completed = run(input) else {
        XCTFail("hostile node property evidence became a target failure")
        continue
      }
    }
  }

  func testSpecificityAndWindowBoundaryEvidenceComplete() {
    var specificity = rankingRecord()
    // Candidate zero is a one-key class match with a higher score; candidate
    // one is a lower-scored PCI vendor/device identity and must still win.
    candidate(0, in: &specificity, mask: 0x04, score: 900, versionMode: 0)
    candidate(1, in: &specificity, mask: 0x03, score: 100, versionMode: 0)

    var window = rankingRecord()
    // Candidate zero is at the current month; candidate one is the thirteenth
    // version back and is outside even with a higher score.
    candidate(0, in: &window, mask: 0x01, score: 100, versionMode: 0)
    candidate(1, in: &window, mask: 0x03, score: 1_000, versionMode: 3)

    var mismatch = rankingRecord()
    candidate(0, in: &mismatch, mask: 0x03, score: 1_000, versionMode: 0, mismatch: true)
    candidate(1, in: &mismatch, mask: 0x04, score: 100, versionMode: 0)

    for input in [specificity, window, mismatch] {
      guard case .completed = run(input) else {
        XCTFail("ranking boundary evidence became a target failure")
        continue
      }
    }
  }

  func testInvalidWindowEvidenceIsOrdinaryBehavior() {
    var input = rankingRecord()
    input[60] = 0  // year 25, before the first Driver API version
    guard case .completed = run(input) else {
      return XCTFail("an invalid Driver API window became a target failure")
    }
  }

  func testInvalidCandidateShapeEvidenceIsOrdinaryBehavior() {
    var input = rankingRecord()
    input[60] = 1  // window end year 26, the first Driver API year
    // One month before 26.11 is not a Driver API version. The second
    // candidate's score of 1,001 is outside the dictionary ceiling. Both are
    // malformed or absent candidate evidence, never target failures.
    candidate(0, in: &input, mask: 0x01, score: 100, versionMode: 1)
    candidate(1, in: &input, mask: 0x03, score: 0, versionMode: 0, scoreMode: 4)
    guard case .completed = run(input) else {
      return XCTFail("invalid candidate shape evidence became a target failure")
    }
  }

  func testFloatingPointNumericBoundaryEvidenceIsRefusedWithoutTrapping() {
    let dictionary = MatchDictionary(
      forms: [(key: "pci.vendor", form: .range(0, UInt64.max))], score: 0)!
    XCTAssertFalse(dictionary.matches(["pci.vendor": .f64(0x1p64)]))
    XCTAssertTrue(dictionary.matches(["pci.vendor": .f64(0x1.fffffffffffffp63)]))
    XCTAssertFalse(dictionary.matches(["pci.vendor": .f64(.nan)]))
    XCTAssertFalse(dictionary.matches(["pci.vendor": .f64(.infinity)]))
  }

  func testTargetExecutionIsDeterministic() {
    var ranking = rankingRecord()
    candidate(0, in: &ranking, mask: 0x04, score: 900, versionMode: 0)
    candidate(1, in: &ranking, mask: 0x03, score: 100, versionMode: 0)
    let input = validDictionaryRecord() + scalarMatchRecord(mode: 2) + ranking
    XCTAssertEqual(run(input), run(input))
  }

  func testLongScriptsHonorTheCooperativeBudget() {
    let input = validDictionaryRecord() + scalarMatchRecord(mode: 0) + rankingRecord()
    XCTAssertEqual(run(input, operations: 1), .incomplete)
  }

  func testCampaignExecutesTheMatchAdapter() {
    var ranking = rankingRecord()
    candidate(0, in: &ranking, mask: 0x04, score: 900, versionMode: 0)
    candidate(1, in: &ranking, mask: 0x03, score: 100, versionMode: 0)
    var invalid = validDictionaryRecord()
    invalid[2] = 4

    let configuration = DeviceKitFuzzConfiguration(
      side: .familyProtocolMessages, seed: 0x6d1c, iterations: 96,
      maximumInputBytes: 160, maximumCorpusEntries: 64, operationBudget: 256)!
    let result = runDeviceKitFuzzCampaign(
      configuration: configuration,
      seeds: [
        validDictionaryRecord(),
        scalarMatchRecord(mode: 2),
        scalarMatchRecord(mode: 3),
        ranking,
        invalid,
      ],
      execute: executeDeviceKitMatchFuzzInput)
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
      switch index % 3 {
      case 0:
        input.append(contentsOf: validDictionaryRecord())
      case 1:
        input.append(contentsOf: scalarMatchRecord(mode: UInt8(index % 6)))
      default:
        var ranking = rankingRecord()
        candidate(0, in: &ranking, mask: 0x04, score: 900, versionMode: 0)
        candidate(1, in: &ranking, mask: 0x03, score: 100, versionMode: 0)
        input.append(contentsOf: ranking)
      }
    }
    var best = UInt64.max
    for _ in 0..<6 {
      let start = Self.nanoseconds()
      guard case .completed = run(input, operations: UInt64(records * 16)) else {
        XCTFail("match benchmark script did not complete")
        break
      }
      best = min(best, Self.nanoseconds() - start)
    }
    return best
  }

  /// Records and fixture populations are bounded, so execution cost follows
  /// scripted records rather than campaign history or retained state.
  func testExecutionBenchmarkScalesWithScriptOperationsNotHistory() {
    let small = measure(records: 8)
    let large = measure(records: 64)
    print("Match fuzz oracle benchmark: \(small) ns small, \(large) ns large")
    XCTAssertLessThanOrEqual(
      large, small * 12 + 5_000_000,
      "match fuzz oracle cost grew faster than linear script execution")
  }
}
