import TarwinTaskCore
import XCTest

final class TaskObjectInformationScalarContractTests: XCTestCase {
  private let userRange: Range<UInt64> = 0x1000..<0x1_0000_0000

  private func assess(
    object: UInt64 = 17,
    topic: UInt64 = 8,
    version: UInt64 = 1,
    output: UInt64 = 0x2000,
    capacity: UInt64 = 128,
    userRange: Range<UInt64>? = nil
  ) -> TaskObjectInformationScalarAssessment {
    TaskObjectInformationScalarContract.assess(
      object: object,
      topicWord: topic,
      versionWord: version,
      outputAddress: output,
      outputCapacity: capacity,
      userRange: userRange ?? self.userRange)
  }

  func testValidScalarShapePreservesExactFieldsAndOutputGeometry() {
    guard case .valid(let contract) = assess(
      object: 91, topic: 8, version: 1, output: 0x2001, capacity: 131)
    else { return XCTFail("valid byte-granular Object.info input refused") }

    XCTAssertEqual(contract.object, 91)
    XCTAssertEqual(contract.topic, 8)
    XCTAssertEqual(contract.version, 1)
    XCTAssertEqual(contract.outputAddress, 0x2001)
    XCTAssertEqual(contract.outputCapacity, 131)
    XCTAssertEqual(contract.outputEnd, 0x2001 + 131)
    XCTAssertEqual(contract.topicEvidence, .task(.process))
    XCTAssertEqual(contract.argumentWords.0, 91)
    XCTAssertEqual(contract.argumentWords.1, 8)
    XCTAssertEqual(contract.argumentWords.2, 1)
    XCTAssertEqual(contract.argumentWords.3, 0x2001)
    XCTAssertEqual(contract.argumentWords.4, 131)
  }

  func testZeroObjectHandleRemainsObjectOwnerEvidence() {
    guard case .valid(let contract) = assess(object: 0) else {
      return XCTFail("zero object handle was consumed as malformed scalar input")
    }
    XCTAssertEqual(contract.object, 0)
  }

  func testTopicAndVersionWordsMustBeUInt32WidthExact() {
    for word in [UInt64(UInt32.max) + 1, UInt64(1) << 32, UInt64.max] {
      guard case .refused = assess(topic: word) else {
        return XCTFail("overwide topic word \(word) accepted")
      }
      guard case .refused = assess(version: word) else {
        return XCTFail("overwide version word \(word) accepted")
      }
    }
    guard case .valid(let contract) = assess(
      topic: UInt64(UInt32.max), version: UInt64(UInt32.max))
    else { return XCTFail("maximum width-exact topic/version refused") }
    XCTAssertEqual(contract.topic, UInt32.max)
    XCTAssertEqual(contract.version, UInt32.max)
    XCTAssertEqual(contract.topicEvidence, .other(UInt32.max))
  }

  func testZeroCapacityPerformsNoAccessAndNeedsNoOutputRangeProof() {
    for output in [UInt64(0), userRange.lowerBound - 1, userRange.upperBound, UInt64.max] {
      guard case .valid(let contract) = assess(output: output, capacity: 0) else {
        return XCTFail("zero-capacity no-access input at \(output) refused")
      }
      XCTAssertNil(contract.outputEnd)
    }
    guard case .valid(let emptyRangeContract) = assess(
      output: UInt64.max, capacity: 0, userRange: 0x1000..<0x1000)
    else { return XCTFail("zero-capacity input depended on an empty user range") }
    XCTAssertNil(emptyRangeContract.outputEnd)
  }

  func testNonzeroCapacityMustBeWhollyInsideTheUserRange() {
    let exactBase = userRange.upperBound - 32
    guard case .valid(let contract) = assess(output: exactBase, capacity: 32) else {
      return XCTFail("output ending exactly at the user end refused")
    }
    XCTAssertEqual(contract.outputEnd, userRange.upperBound)

    for (output, capacity) in [
      (userRange.lowerBound - 1, UInt64(1)),
      (userRange.upperBound, UInt64(1)),
      (exactBase + 1, UInt64(32)),
      (exactBase, UInt64(33)),
    ] {
      guard case .refused = assess(output: output, capacity: capacity) else {
        return XCTFail("out-of-range output \(output)+\(capacity) accepted")
      }
    }
    guard case .refused = assess(userRange: 0x1000..<0x1000) else {
      return XCTFail("nonzero output accepted an empty user range")
    }
  }

  func testOutputAddressIsByteGranular() {
    for output in [userRange.lowerBound, userRange.lowerBound + 1, 0x2003, 0x2007] {
      guard case .valid(let contract) = assess(output: output, capacity: 8) else {
        return XCTFail("byte-granular output address \(output) refused")
      }
      XCTAssertEqual(contract.outputAddress, output)
    }
  }

  func testTaskTopicProjectionCarriesCanonicalVersionOneRecordSizes() {
    let expectations: [(UInt64, TaskObjectInformationTopic, UInt64)] = [
      (7, .thread, UInt64(ThreadInformationWire.byteCount)),
      (8, .process, UInt64(ProcessInformationWire.byteCount)),
      (9, .job, UInt64(JobInformationWire.byteCount)),
    ]
    for (wireTopic, topic, required) in expectations {
      guard case .valid(let contract) = assess(topic: wireTopic, capacity: required) else {
        XCTFail("task topic \(wireTopic) refused")
        continue
      }
      guard case .valid(let request) = contract.taskRequest() else {
        XCTFail("version-one task topic \(wireTopic) did not project")
        continue
      }
      XCTAssertEqual(request.topic, topic)
      XCTAssertEqual(request.requiredByteCount, required)
      XCTAssertEqual(request.outputSizing, .sufficient)
    }
  }

  func testForeignTopicIsValidScalarInputButNotTaskOwnerEvidence() {
    guard case .valid(let contract) = assess(topic: 6, version: 1) else {
      return XCTFail("well-formed foreign topic consumed as malformed scalar input")
    }
    XCTAssertEqual(contract.topicEvidence, .other(6))
    XCTAssertEqual(contract.taskRequest(), .foreignTopic(6))
  }

  func testUnsupportedVersionIsObjectEvidenceIndependentOfCapacity() {
    guard case .valid(let contract) = assess(topic: 8, version: 2, capacity: 0) else {
      return XCTFail("valid scalar shape refused before version evidence")
    }
    XCTAssertEqual(contract.taskRequest(), .unsupportedVersion(2))
  }

  func testShortOutputIsBufferSizingEvidenceNotMalformedInput() {
    let required = UInt64(ProcessInformationWire.byteCount)
    guard case .valid(let contract) = assess(topic: 8, version: 1, capacity: required - 1) else {
      return XCTFail("short but geometrically valid output consumed as malformed scalar input")
    }
    guard case .valid(let request) = contract.taskRequest() else {
      return XCTFail("version-one process request did not project")
    }
    XCTAssertEqual(request.outputSizing, .tooSmall(required: required))
  }

  func testWordAssessmentRequiresExactScalarCountAndOrder() {
    let words: [UInt64] = [17, 9, 1, 0x2001, 96]
    let result = words.withUnsafeBufferPointer { buffer in
      TaskObjectInformationScalarContract.assess(words: buffer, userRange: userRange)
    }
    guard case .valid(let contract) = result else {
      return XCTFail("exact scalar words refused")
    }
    XCTAssertEqual(contract.object, 17)
    XCTAssertEqual(contract.topic, 9)
    XCTAssertEqual(contract.version, 1)
    XCTAssertEqual(contract.outputAddress, 0x2001)
    XCTAssertEqual(contract.outputCapacity, 96)

    for count in [0, 1, 4, 6] {
      var shaped = Array(words.prefix(min(count, words.count)))
      while shaped.count < count { shaped.append(99) }
      let refusal = shaped.withUnsafeBufferPointer { buffer in
        TaskObjectInformationScalarContract.assess(words: buffer, userRange: userRange)
      }
      guard case .refused = refusal else {
        XCTFail("word count \(count) accepted")
        continue
      }
    }
  }

  func testArgumentWritingIsExactAndAtomicByWidth() {
    guard case .valid(let contract) = assess(
      object: 91, topic: 7, version: 1, output: 0x2000, capacity: 48)
    else { return XCTFail("valid contract unavailable for writing") }

    var exact: [UInt64] = [0, 0, 0, 0, 0]
    XCTAssertTrue(exact.withUnsafeMutableBufferPointer {
      contract.writeArguments(into: $0)
    })
    XCTAssertEqual(exact, [91, 7, 1, 0x2000, 48])

    var short: [UInt64] = [0xa5, 0xa5, 0xa5, 0xa5]
    XCTAssertFalse(short.withUnsafeMutableBufferPointer {
      contract.writeArguments(into: $0)
    })
    XCTAssertEqual(short, [0xa5, 0xa5, 0xa5, 0xa5])

    var long: [UInt64] = [0xa5, 0xa5, 0xa5, 0xa5, 0xa5, 0xa5]
    XCTAssertFalse(long.withUnsafeMutableBufferPointer {
      contract.writeArguments(into: $0)
    })
    XCTAssertEqual(long, [0xa5, 0xa5, 0xa5, 0xa5, 0xa5, 0xa5])
  }
}
