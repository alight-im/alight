import TarwinTaskCore
import XCTest

final class ProcessCreateScalarContractTests: XCTestCase {
  private let userRange: Range<UInt64> = 0..<0x2000
  private let options: UInt64 = 0x1000

  private func assess(
    launch: UInt64 = 7,
    job: UInt64 = 9,
    options: UInt64? = nil,
    userRange: Range<UInt64>? = nil
  ) -> ProcessCreateScalarAssessment {
    ProcessCreateScalarContract.assess(
      launch: launch,
      job: job,
      optionsAddress: options ?? self.options,
      userRange: userRange ?? self.userRange)
  }

  func testValidAlignedOptionsExtentAndScalarProjection() {
    guard case .valid(let contract) = assess(launch: 0, job: 0) else {
      return XCTFail("valid scalar input refused")
    }

    XCTAssertEqual(contract.launch, 0)
    XCTAssertEqual(contract.job, 0)
    XCTAssertEqual(contract.optionsAddress, options)
    XCTAssertEqual(contract.optionsByteCount, UInt64(ProcessCreateOptionsWire.byteCount))
    XCTAssertEqual(contract.optionsEnd, options + UInt64(ProcessCreateOptionsWire.byteCount))
    XCTAssertEqual(contract.argumentWords.0, 0)
    XCTAssertEqual(contract.argumentWords.1, 0)
    XCTAssertEqual(contract.argumentWords.2, options)
  }

  func testZeroHandleWordsRemainObjectOwnerEvidenceAtThisBoundary() {
    guard case .valid(let contract) = assess(launch: 0, job: 0) else {
      return XCTFail("zero handle words were condemned before object proof")
    }
    XCTAssertEqual(contract.launch, 0)
    XCTAssertEqual(contract.job, 0)
  }

  func testExactEndBoundaryIsValidAndCrossingItIsRefused() {
    let exactBase = userRange.upperBound - UInt64(ProcessCreateOptionsWire.byteCount)
    guard case .valid(let contract) = assess(options: exactBase) else {
      return XCTFail("options ending exactly at the user end refused")
    }
    XCTAssertEqual(contract.optionsEnd, userRange.upperBound)

    guard case .refused = assess(options: exactBase + 8) else {
      return XCTFail("options crossing the user end accepted")
    }
    guard case .refused = assess(options: userRange.upperBound) else {
      return XCTFail("options starting at the exclusive user end accepted")
    }
  }

  func testArgumentBlockAlignmentIsRequiredExactly() {
    for offset in [UInt64(1), 2, 4, 7] {
      guard case .refused = assess(options: options + offset) else {
        XCTFail("unaligned options offset \(offset) accepted")
        continue
      }
    }
    guard case .valid = assess(options: options + 8) else {
      return XCTFail("next aligned options address refused")
    }
  }

  func testMalformedUserRangeAndOverflowingExtentAreRefused() {
    guard case .refused = assess(userRange: 0x1000..<0x1000) else {
      return XCTFail("empty user range accepted")
    }
    guard case .refused = assess(options: userRange.upperBound - 8) else {
      return XCTFail("short tail extent accepted")
    }
    guard case .refused = assess(options: UInt64.max - 63, userRange: 0..<UInt64.max) else {
      return XCTFail("overflowing options extent accepted")
    }
  }

  func testWordAssessmentRequiresExactScalarCountAndOrder() {
    let words: [UInt64] = [7, 9, options]
    let result = words.withUnsafeBufferPointer { buffer in
      ProcessCreateScalarContract.assess(words: buffer, userRange: userRange)
    }
    guard case .valid(let contract) = result else {
      return XCTFail("exact scalar words refused")
    }
    XCTAssertEqual(contract.launch, 7)
    XCTAssertEqual(contract.job, 9)
    XCTAssertEqual(contract.optionsAddress, options)

    for count in [0, 1, 2, 4] {
      var shaped = Array(words.prefix(min(count, words.count)))
      if count > words.count { shaped.append(11) }
      let refusal = shaped.withUnsafeBufferPointer { buffer in
        ProcessCreateScalarContract.assess(words: buffer, userRange: userRange)
      }
      guard case .refused = refusal else {
        XCTFail("word count \(count) accepted")
        continue
      }
    }
  }
}
