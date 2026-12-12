import TarwinTaskCore
import XCTest

final class ThreadSpawnScalarContractTests: XCTestCase {
  private let userRange: Range<UInt64> = 0x1_0000_0000..<0x2_0000_0000
  private let entry: UInt64 = 0x1_0000_4000
  private let options: UInt64 = 0x1_0008_0001

  private func assess(
    entry: UInt64? = nil,
    argument: UInt64 = 0xfeed_face_cafe_beef,
    options: UInt64? = nil,
    userRange: Range<UInt64>? = nil
  ) -> ThreadSpawnScalarAssessment {
    ThreadSpawnScalarContract.assess(
      entry: entry ?? self.entry,
      argument: argument,
      optionsAddress: options ?? self.options,
      userRange: userRange ?? self.userRange)
  }

  func testValidByteGranularOptionsExtentAndScalarProjection() {
    guard case .valid(let contract) = assess(argument: UInt64.max) else {
      return XCTFail("valid byte-granular scalar input refused")
    }

    XCTAssertEqual(contract.entry, entry)
    XCTAssertEqual(contract.argument, UInt64.max)
    XCTAssertEqual(contract.optionsAddress, options)
    XCTAssertEqual(contract.optionsByteCount, UInt64(ThreadSpawnOptionsWire.byteCount))
    XCTAssertEqual(contract.optionsEnd, options + UInt64(ThreadSpawnOptionsWire.byteCount))
    XCTAssertEqual(contract.argumentWords.0, entry)
    XCTAssertEqual(contract.argumentWords.1, UInt64.max)
    XCTAssertEqual(contract.argumentWords.2, options)
  }

  func testExactEndBoundaryIsValidAndOnePastEndIsRefused() {
    let exactBase = userRange.upperBound - UInt64(ThreadSpawnOptionsWire.byteCount)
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

  func testMalformedUserRangeZeroEntryAndOverflowingExtentAreRefused() {
    guard case .refused = assess(userRange: 0x1000..<0x1000) else {
      return XCTFail("empty user range accepted")
    }
    guard case .refused = assess(entry: 0) else {
      return XCTFail("zero entry accepted")
    }
    guard case .refused = assess(options: 0) else {
      return XCTFail("out-of-range zero options address accepted")
    }
    guard case .refused = assess(options: UInt64.max - 7) else {
      return XCTFail("overflowing options extent accepted")
    }
  }

  func testNonzeroEntryIsOpaqueUserCodeEvidenceAtThisBoundary() {
    // The scalar boundary proves only that entry is nonzero. Whether it is
    // executable user code is the memory/machine proof because three register
    // words cannot decide accessibility or permissions.
    guard case .valid(let contract) = assess(entry: userRange.upperBound + 0x2000) else {
      return XCTFail("nonzero entry refused before memory proof")
    }
    XCTAssertEqual(contract.entry, userRange.upperBound + 0x2000)
  }

  func testWordAssessmentRequiresExactScalarCountAndOrder() {
    let words: [UInt64] = [entry, 0x1234_5678_9abc_def0, options]
    let result = words.withUnsafeBufferPointer { buffer in
      ThreadSpawnScalarContract.assess(words: buffer, userRange: userRange)
    }
    guard case .valid(let contract) = result else {
      return XCTFail("exact scalar words refused")
    }
    XCTAssertEqual(contract.argument, 0x1234_5678_9abc_def0)
    XCTAssertEqual(contract.optionsAddress, options)

    for count in [0, 1, 2, 4] {
      let shaped = Array(words.prefix(min(count, words.count))) + (count > 3 ? [0] : [])
      let refusal = shaped.withUnsafeBufferPointer { buffer in
        ThreadSpawnScalarContract.assess(words: buffer, userRange: userRange)
      }
      guard case .refused = refusal else {
        XCTFail("word count \(count) accepted")
        continue
      }
    }
  }

  func testMaximumWidthValidationHasFixedCost() {
    measure {
      for iteration in 0..<2_000 {
        let valid = ThreadSpawnScalarContract.assess(
          entry: UInt64(iteration + 1),
          argument: UInt64.max &- UInt64(iteration),
          optionsAddress: options,
          userRange: userRange)
        guard case .valid = valid else {
          XCTFail("maximum-width valid input refused")
          return
        }
      }
    }
  }
}
