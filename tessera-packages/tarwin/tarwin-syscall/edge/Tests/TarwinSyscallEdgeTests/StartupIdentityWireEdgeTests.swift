import TarwinSyscallEdge
import XCTest

private func putStartup32(_ value: UInt32, into bytes: inout [UInt8], at offset: Int) {
  for index in 0..<4 {
    bytes[offset + index] = UInt8(truncatingIfNeeded: value >> UInt32(index * 8))
  }
}

private func putStartup64(_ value: UInt64, into bytes: inout [UInt8], at offset: Int) {
  for index in 0..<8 {
    bytes[offset + index] = UInt8(truncatingIfNeeded: value >> UInt64(index * 8))
  }
}

private func startupPayload(
  tags: [UInt32] = [13, 4096], indices: [UInt32]? = nil,
  flags: UInt32 = 3, app: UInt64 = 0x0102_0304_0506_0708,
  process: UInt64 = 42, job: UInt64 = 11
) -> [UInt8] {
  let count = tags.count
  var bytes = [UInt8](repeating: 0, count: 48 + count * 8)
  putStartup32(0x5453_5254, into: &bytes, at: 0)
  putStartup32(1, into: &bytes, at: 4)
  putStartup32(UInt32(count), into: &bytes, at: 8)
  putStartup32(flags, into: &bytes, at: 12)
  putStartup64(app, into: &bytes, at: 16)
  putStartup64(process, into: &bytes, at: 24)
  putStartup64(job, into: &bytes, at: 32)
  for entry in 0..<count {
    putStartup32(tags[entry], into: &bytes, at: 48 + entry * 8)
    putStartup32(indices?[entry] ?? UInt32(entry), into: &bytes, at: 52 + entry * 8)
  }
  return bytes
}

private func assessStartup(
  _ bytes: [UInt8], _ names: [UInt64]
) -> StartupIdentityWireAssessment {
  bytes.withUnsafeBytes { payload in
    names.withUnsafeBufferPointer { received in
      unsafe assessStartupIdentityWire(payload, received: received)
    }
  }
}

final class StartupIdentityWireEdgeTests: XCTestCase {
  func testValidPayloadDecodesScalarsAndPermutedEntriesInWireOrder() {
    let bytes = startupPayload(indices: [1, 0])
    let names: [UInt64] = [440, 660]
    XCTAssertEqual(
      assessStartup(bytes, names),
      .valid(
        StartupIdentityWireFacts(
          flags: 3, app: 0x0102_0304_0506_0708, process: 42, job: 11, entryCount: 2)))
    bytes.withUnsafeBytes { payload in
      names.withUnsafeBufferPointer { received in
        XCTAssertEqual(
          unsafe startupIdentityEntryWire(payload, received: received, index: 0),
          StartupIdentityEntryWireFacts(tag: 13, receivedIndex: 1, name: 660))
        XCTAssertEqual(
          unsafe startupIdentityEntryWire(payload, received: received, index: 1),
          StartupIdentityEntryWireFacts(tag: 4096, receivedIndex: 0, name: 440))
        XCTAssertNil(unsafe startupIdentityEntryWire(payload, received: received, index: 2))
      }
    }
  }

  func testValidEmptyAndMaximumPayloads() {
    XCTAssertEqual(
      assessStartup(startupPayload(tags: []), []),
      .valid(
        StartupIdentityWireFacts(
          flags: 3, app: 0x0102_0304_0506_0708, process: 42, job: 11, entryCount: 0)))
    let tags = (4096..<4160).map(UInt32.init)
    XCTAssertEqual(
      assessStartup(startupPayload(tags: tags), (1...64).map(UInt64.init)),
      .valid(
        StartupIdentityWireFacts(
          flags: 3, app: 0x0102_0304_0506_0708, process: 42, job: 11, entryCount: 64)))
  }

  func testRejectsTooManyNamesAndExactByteCountMismatch() {
    let names = (1...65).map(UInt64.init)
    XCTAssertEqual(
      assessStartup(startupPayload(tags: (4096..<4161).map(UInt32.init)), names),
      .refused(.tooManyReceived(65)))
    let bytes = startupPayload()
    XCTAssertEqual(
      assessStartup(Array(bytes.dropLast()), [440, 660]),
      .refused(.byteCountMismatch(expected: 64, actual: 63)))
    XCTAssertEqual(
      assessStartup(bytes + [0], [440, 660]),
      .refused(.byteCountMismatch(expected: 64, actual: 65)))
    XCTAssertEqual(
      assessStartup(bytes, [440]),
      .refused(.byteCountMismatch(expected: 56, actual: 64)))
  }

  func testRejectsFixedHeaderMutations() {
    let names: [UInt64] = [440, 660]
    var badMagic = startupPayload()
    putStartup32(0, into: &badMagic, at: 0)
    XCTAssertEqual(assessStartup(badMagic, names), .refused(.badMagic(0)))

    var badVersion = startupPayload()
    putStartup32(2, into: &badVersion, at: 4)
    XCTAssertEqual(assessStartup(badVersion, names), .refused(.unsupportedVersion(2)))

    var badCount = startupPayload()
    putStartup32(1, into: &badCount, at: 8)
    XCTAssertEqual(assessStartup(badCount, names), .refused(.countMismatch(encoded: 1, received: 2)))

    XCTAssertEqual(
      assessStartup(startupPayload(flags: 8), names), .refused(.unknownFlags(8)))
    XCTAssertEqual(assessStartup(startupPayload(process: 0), names), .refused(.zeroProcess))
    XCTAssertEqual(assessStartup(startupPayload(job: 0), names), .refused(.zeroJob))

    var nonzeroReserved = startupPayload()
    nonzeroReserved[40] = 1
    XCTAssertEqual(assessStartup(nonzeroReserved, names), .refused(.nonzeroReserved(1)))
  }

  func testRejectsTagAndIndexMutations() {
    let names: [UInt64] = [440, 660]
    for tag: UInt32 in [0, 17, 4095] {
      var bad = startupPayload()
      putStartup32(tag, into: &bad, at: 48)
      XCTAssertEqual(
        assessStartup(bad, names), .refused(.invalidTag(entry: 0, tag: tag)), "tag \(tag)")
    }

    var outOfRange = startupPayload()
    putStartup32(2, into: &outOfRange, at: 60)
    XCTAssertEqual(
      assessStartup(outOfRange, names), .refused(.indexOutOfRange(entry: 1, index: 2)))

    var duplicateSlot = startupPayload()
    putStartup32(0, into: &duplicateSlot, at: 60)
    XCTAssertEqual(
      assessStartup(duplicateSlot, names), .refused(.duplicateSlotUse(entry: 1, index: 0)))

    var duplicateTag = startupPayload()
    putStartup32(13, into: &duplicateTag, at: 56)
    XCTAssertEqual(
      assessStartup(duplicateTag, names), .refused(.duplicateTag(entry: 1, tag: 13)))
  }

  func testRejectsZeroDuplicateAndMalformedReceivedNames() {
    var bytes = startupPayload()
    XCTAssertEqual(assessStartup(bytes, [440, 0]), .refused(.zeroReceivedName(entry: 1, index: 1)))
    XCTAssertEqual(assessStartup(bytes, [440, 440]), .refused(.duplicateReceivedName(entry: 1, name: 440)))

    // A permutation still uses every slot exactly once; a zero in the slot
    // selected by the first record is the first record's malformed name.
    putStartup32(1, into: &bytes, at: 52)
    putStartup32(0, into: &bytes, at: 60)
    XCTAssertEqual(assessStartup(bytes, [440, 0]), .refused(.zeroReceivedName(entry: 0, index: 1)))
  }



  func testDecodeWireIncludesOutputCapacityBeforeMessageValidation() {
    let bytes = startupPayload()
    let assessment = bytes.withUnsafeBytes { payload in
      [UInt64]([440, 660]).withUnsafeBufferPointer { received in
        unsafe assessStartupIdentityDecodeWire(payload, received: received, outputCapacity: 1)
      }
    }
    XCTAssertEqual(assessment, .refused(.decodeOutputTooSmall(required: 2, available: 1)))
    let valid = bytes.withUnsafeBytes { payload in
      [UInt64]([440, 660]).withUnsafeBufferPointer { received in
        unsafe assessStartupIdentityDecodeWire(payload, received: received, outputCapacity: 2)
      }
    }
    XCTAssertEqual(
      valid,
      .valid(
        StartupIdentityWireFacts(
          flags: 3, app: 0x0102_0304_0506_0708, process: 42, job: 11, entryCount: 2)))
  }

  func testEncodeWireRequiresCapacityBeforeValidatingUniqueTags() {
    func assess(_ tags: [UInt32], capacity: Int) -> StartupIdentityEncodeWireAssessment {
      tags.withUnsafeBufferPointer { unsafe assessStartupIdentityEncodeWire($0, outputCapacity: capacity) }
    }
    XCTAssertEqual(assess([13, 4096], capacity: 64), .valid(byteCount: 64))
    XCTAssertEqual(assess([13, 4096], capacity: 65), .valid(byteCount: 64))
    XCTAssertEqual(assess([], capacity: 48), .valid(byteCount: 48))
    XCTAssertEqual(
      assess([17], capacity: 55),
      .refused(.outputTooSmall(required: 56, available: 55)))
    XCTAssertEqual(assess([17], capacity: 56), .refused(.invalidTag(index: 0, tag: 17)))
    XCTAssertEqual(
      assess([13, 4096, 4096], capacity: 72), .refused(.duplicateTag(index: 2, tag: 4096)))
    let maximum = (4096..<4160).map(UInt32.init)
    XCTAssertEqual(assess(maximum, capacity: 48 + 64 * 8), .valid(byteCount: 48 + 64 * 8))
    XCTAssertEqual(assess(maximum + [4160], capacity: 48 + 65 * 8), .refused(.tooManyTags(65)))
  }

  func testInvalidWholePayloadPublishesNoEntry() {
    var bytes = startupPayload()
    putStartup32(0, into: &bytes, at: 52) // first record duplicates slot zero later
    putStartup32(0, into: &bytes, at: 60)
    bytes.withUnsafeBytes { payload in
      [UInt64]([440, 660]).withUnsafeBufferPointer { received in
        XCTAssertNil(unsafe startupIdentityEntryWire(payload, received: received, index: 0))
      }
    }
  }
}
