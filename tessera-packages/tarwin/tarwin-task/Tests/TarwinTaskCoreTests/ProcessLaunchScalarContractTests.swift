import TarwinTaskCore
import XCTest

final class ProcessLaunchScalarContractTests: XCTestCase {
  private let userRange: Range<UInt64> = 0x1_0000_0000..<0x2_0000_0000
  private let options: UInt64 = 0x1_0008_0001

  private func assess(
    executable: UInt64 = 11,
    options: UInt64? = nil,
    port: UInt64 = 22,
    key: UInt64 = 33,
    userRange: Range<UInt64>? = nil
  ) -> ProcessLaunchScalarAssessment {
    ProcessLaunchScalarContract.assess(
      executable: executable,
      optionsAddress: options ?? self.options,
      port: port,
      key: key,
      userRange: userRange ?? self.userRange)
  }

  func testValidByteGranularOptionsExtentAndScalarProjection() {
    guard case .valid(let contract) = assess(
      executable: 0, port: 0, key: UInt64.max)
    else { return XCTFail("valid byte-granular scalar input refused") }

    XCTAssertEqual(contract.executable, 0)
    XCTAssertEqual(contract.optionsAddress, options)
    XCTAssertEqual(contract.port, 0)
    XCTAssertEqual(contract.key, UInt64.max)
    XCTAssertEqual(contract.optionsByteCount, UInt64(ProcessLaunchOptionsWire.byteCount))
    XCTAssertEqual(contract.optionsEnd, options + UInt64(ProcessLaunchOptionsWire.byteCount))
    XCTAssertEqual(contract.argumentWords.0, 0)
    XCTAssertEqual(contract.argumentWords.1, options)
    XCTAssertEqual(contract.argumentWords.2, 0)
    XCTAssertEqual(contract.argumentWords.3, UInt64.max)
  }

  func testZeroHandleWordsRemainObjectOwnerEvidenceAtThisBoundary() {
    // Zero is not malformed scalar input: preflight owns the public
    // invalid-handle result and its exact object/rights proof. Collapsing it
    // into invalid-argument here would change the syscall error contract.
    guard case .valid(let contract) = assess(executable: 0, port: 0) else {
      return XCTFail("zero handle words were condemned before object proof")
    }
    XCTAssertEqual(contract.executable, 0)
    XCTAssertEqual(contract.port, 0)
  }

  func testExactEndBoundaryIsValidAndOnePastEndIsRefused() {
    let exactBase = userRange.upperBound - UInt64(ProcessLaunchOptionsWire.byteCount)
    guard case .valid(let contract) = assess(options: exactBase) else {
      return XCTFail("options ending exactly at the user end refused")
    }
    XCTAssertEqual(contract.optionsEnd, userRange.upperBound)

    guard case .refused = assess(options: exactBase + 1) else {
      return XCTFail("options crossing the user end accepted")
    }
    guard case .refused = assess(options: userRange.upperBound) else {
      return XCTFail("options starting at the exclusive user end accepted")
    }
  }

  func testMalformedUserRangeAndOverflowingExtentAreRefused() {
    guard case .refused = assess(userRange: 0x1000..<0x1000) else {
      return XCTFail("empty user range accepted")
    }
    guard case .refused = assess(options: userRange.lowerBound - 1) else {
      return XCTFail("options below the user range accepted")
    }
    guard case .refused = assess(options: UInt64.max - 7) else {
      return XCTFail("overflowing options extent accepted")
    }
  }

  func testWordAssessmentRequiresExactScalarCountAndOrder() {
    let words: [UInt64] = [11, options, 22, 33]
    let result = words.withUnsafeBufferPointer { buffer in
      ProcessLaunchScalarContract.assess(words: buffer, userRange: userRange)
    }
    guard case .valid(let contract) = result else {
      return XCTFail("exact scalar words refused")
    }
    XCTAssertEqual(contract.executable, 11)
    XCTAssertEqual(contract.optionsAddress, options)
    XCTAssertEqual(contract.port, 22)
    XCTAssertEqual(contract.key, 33)

    for count in [0, 1, 2, 3, 5] {
      var shaped = Array(words.prefix(min(count, words.count)))
      if count > words.count { shaped.append(44) }
      let refusal = shaped.withUnsafeBufferPointer { buffer in
        ProcessLaunchScalarContract.assess(words: buffer, userRange: userRange)
      }
      guard case .refused = refusal else {
        XCTFail("word count \(count) accepted")
        continue
      }
    }
  }
}
