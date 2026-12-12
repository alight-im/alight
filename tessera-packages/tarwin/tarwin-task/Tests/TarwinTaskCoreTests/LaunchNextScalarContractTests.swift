import TarwinTaskCore
import XCTest

final class LaunchNextScalarContractTests: XCTestCase {
  private let userRange: Range<UInt64> = 0x1000..<0x1_0000_0000
  private var maximum: UInt64 { UInt64(LaunchRequestWire.maximumByteCount) }

  private func assess(
    launch: UInt64 = 17,
    output: UInt64 = 0x2000,
    capacity: UInt64? = nil,
    userRange: Range<UInt64>? = nil
  ) -> LaunchNextScalarAssessment {
    LaunchNextScalarContract.assess(
      launch: launch,
      outputAddress: output,
      outputCapacity: capacity ?? maximum,
      userRange: userRange ?? self.userRange)
  }

  func testValidScalarShapePreservesExactFieldsAndGeometry() {
    let capacity = maximum + 137
    guard case .valid(let contract) = assess(
      launch: 0, output: 0x2001, capacity: capacity)
    else { return XCTFail("valid byte-granular Launch.next input refused") }

    XCTAssertEqual(contract.launch, 0)
    XCTAssertEqual(contract.outputAddress, 0x2001)
    XCTAssertEqual(contract.outputCapacity, capacity)
    XCTAssertEqual(contract.maximumRequestByteCount, maximum)
    XCTAssertEqual(contract.outputEnd, 0x2001 + capacity)
    XCTAssertEqual(contract.argumentWords.0, 0)
    XCTAssertEqual(contract.argumentWords.1, 0x2001)
    XCTAssertEqual(contract.argumentWords.2, capacity)
  }

  func testZeroLaunchHandleRemainsObjectOwnerEvidence() {
    // As in the other lifecycle scalar edges, zero is an object-owner invalid
    // handle rather than malformed scalar geometry. Collapsing it here would
    // change the public error from invalid-handle to invalid-argument before
    // the resource proof could run.
    guard case .valid(let contract) = assess(launch: 0) else {
      return XCTFail("zero launch handle was consumed as scalar malformed input")
    }
    XCTAssertEqual(contract.launch, 0)
  }

  func testCapacityBelowTheCanonicalMaximumIsRefused() {
    for capacity in [UInt64(0), 1, maximum - 1] {
      guard case .refused = assess(capacity: capacity) else {
        return XCTFail("capacity \(capacity) accepted")
      }
    }
    guard case .valid = assess(capacity: maximum) else {
      return XCTFail("exact maximum capacity refused")
    }
  }

  func testExactEndBoundaryIsValidAndOnePastEndIsRefused() {
    let exactBase = userRange.upperBound - maximum
    guard case .valid(let contract) = assess(output: exactBase) else {
      return XCTFail("output ending exactly at the user end refused")
    }
    XCTAssertEqual(contract.outputEnd, userRange.upperBound)

    guard case .refused = assess(output: exactBase + 1) else {
      return XCTFail("output crossing the user end accepted")
    }
    guard case .refused = assess(output: userRange.upperBound) else {
      return XCTFail("output starting at the exclusive user end accepted")
    }
  }

  func testWholeClaimedCapacityMustFitEvenWhenItExceedsTheMaximum() {
    let exactBase = userRange.upperBound - maximum
    guard case .refused = assess(output: exactBase, capacity: maximum + 1) else {
      return XCTFail("spare claimed capacity outside the user range accepted")
    }

    let largerBase = userRange.upperBound - maximum - 1
    guard case .valid(let contract) = assess(output: largerBase, capacity: maximum + 1) else {
      return XCTFail("fully contained capacity above the maximum refused")
    }
    XCTAssertEqual(contract.outputEnd, userRange.upperBound)
  }

  func testMalformedUserRangeAndOutOfRangeAddressAreRefused() {
    guard case .refused = assess(userRange: 0x1000..<0x1000) else {
      return XCTFail("empty user range accepted")
    }
    guard case .refused = assess(output: userRange.lowerBound - 1) else {
      return XCTFail("output below the user range accepted")
    }

    let highRange: Range<UInt64> = (UInt64.max - 32)..<UInt64.max
    guard case .refused = assess(
      output: UInt64.max - 8, capacity: 16, userRange: highRange)
    else {
      return XCTFail("output extent crossing the high user end accepted")
    }
  }

  func testOutputAddressIsByteGranular() {
    for output in [userRange.lowerBound, userRange.lowerBound + 1, 0x2003, 0x2007] {
      guard case .valid(let contract) = assess(output: output) else {
        return XCTFail("byte-granular output address \(output) refused")
      }
      XCTAssertEqual(contract.outputAddress, output)
    }
  }

  func testWordAssessmentRequiresExactScalarCountAndOrder() {
    let words: [UInt64] = [17, 0x2000, maximum]
    let result = words.withUnsafeBufferPointer { buffer in
      LaunchNextScalarContract.assess(words: buffer, userRange: userRange)
    }
    guard case .valid(let contract) = result else {
      return XCTFail("exact scalar words refused")
    }
    XCTAssertEqual(contract.launch, 17)
    XCTAssertEqual(contract.outputAddress, 0x2000)
    XCTAssertEqual(contract.outputCapacity, maximum)

    for count in [0, 1, 2, 4] {
      var shaped = Array(words.prefix(min(count, words.count)))
      if count > words.count { shaped.append(99) }
      let refusal = shaped.withUnsafeBufferPointer { buffer in
        LaunchNextScalarContract.assess(words: buffer, userRange: userRange)
      }
      guard case .refused = refusal else {
        XCTFail("word count \(count) accepted")
        continue
      }
    }
  }

  func testArgumentWritingIsExactAndAtomicByWidth() {
    guard case .valid(let contract) = assess(
      launch: 91, output: 0x2000, capacity: maximum + 5)
    else { return XCTFail("valid contract unavailable for writing") }

    var exact: [UInt64] = [0, 0, 0]
    XCTAssertTrue(exact.withUnsafeMutableBufferPointer {
      contract.writeArguments(into: $0)
    })
    XCTAssertEqual(exact, [91, 0x2000, maximum + 5])

    var short: [UInt64] = [0xa5, 0xa5]
    XCTAssertFalse(short.withUnsafeMutableBufferPointer {
      contract.writeArguments(into: $0)
    })
    XCTAssertEqual(short, [0xa5, 0xa5])

    var long: [UInt64] = [0xa5, 0xa5, 0xa5, 0xa5]
    XCTAssertFalse(long.withUnsafeMutableBufferPointer {
      contract.writeArguments(into: $0)
    })
    XCTAssertEqual(long, [0xa5, 0xa5, 0xa5, 0xa5])
  }
}
