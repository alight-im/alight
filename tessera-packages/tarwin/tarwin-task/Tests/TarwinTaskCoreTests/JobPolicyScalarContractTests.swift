import TarwinTaskCore
import XCTest

final class JobPolicyScalarContractTests: XCTestCase {
  private let userRange: Range<UInt64> = 0x4000..<0x4040
  private let options: UInt64 = 0x4000

  private func assess(
    job: UInt64 = 7,
    options: UInt64? = nil,
    userRange: Range<UInt64>? = nil
  ) -> JobPolicyScalarAssessment {
    JobPolicyScalarContract.assess(
      job: job,
      optionsAddress: options ?? self.options,
      userRange: userRange ?? self.userRange)
  }

  func testValidAlignedInputExposesExactGeometryAndProjection() {
    guard case .valid(let contract) = assess(job: 0) else {
      return XCTFail("valid scalar input refused")
    }

    XCTAssertEqual(contract.job, 0)
    XCTAssertEqual(contract.optionsAddress, options)
    XCTAssertEqual(contract.optionsByteCount, UInt64(JobPolicyWire.byteCount))
    XCTAssertEqual(contract.optionsEnd, userRange.upperBound)
    XCTAssertEqual(contract.argumentWords.0, 0)
    XCTAssertEqual(contract.argumentWords.1, options)
  }

  func testExactEndAndAlignmentBoundariesAreExact() {
    guard case .valid(let contract) = assess() else {
      return XCTFail("exact final argument block refused")
    }
    XCTAssertEqual(contract.optionsEnd, userRange.upperBound)

    for address in [options + 1, options + 4, userRange.upperBound - 8, userRange.upperBound] {
      guard case .refused = assess(options: address) else {
        XCTFail("malformed options address \(address) accepted")
        continue
      }
    }
  }

  func testMalformedRangeAndOverflowAreRefused() {
    guard case .refused = assess(userRange: 0x4000..<0x4000) else {
      return XCTFail("empty user range accepted")
    }
    guard case .refused = assess(options: 0x3fff) else {
      return XCTFail("options below the user range accepted")
    }
    guard case .refused = assess(options: UInt64.max - 63, userRange: 0..<UInt64.max) else {
      return XCTFail("overflowing options extent accepted")
    }
  }

  func testWordAssessmentRequiresExactScalarCountAndOrder() {
    let words: [UInt64] = [7, options]
    let result = words.withUnsafeBufferPointer { buffer in
      JobPolicyScalarContract.assess(words: buffer, userRange: userRange)
    }
    guard case .valid(let contract) = result else {
      return XCTFail("exact scalar words refused")
    }
    XCTAssertEqual(contract.job, 7)
    XCTAssertEqual(contract.optionsAddress, options)

    for count in [0, 1, 3] {
      var shaped = Array(words.prefix(min(count, words.count)))
      if count > words.count { shaped.append(9) }
      let refusal = shaped.withUnsafeBufferPointer { buffer in
        JobPolicyScalarContract.assess(words: buffer, userRange: userRange)
      }
      guard case .refused = refusal else {
        XCTFail("word count \(count) accepted")
        continue
      }
    }
  }
}
