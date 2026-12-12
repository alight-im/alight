import TarwinSyscallEdge
import XCTest

private func putLaunch64(_ value: UInt64, into bytes: inout [UInt8], at offset: Int) {
  for index in 0..<8 {
    bytes[offset + index] = UInt8(truncatingIfNeeded: value >> UInt64(index * 8))
  }
}


private func putLaunchEntry(
  tag: UInt32, rights: UInt32, handle: UInt64, into bytes: inout [UInt8], index: Int
) {
  let offset = Int(LaunchServiceWireShape.headerByteCount)
    + index * Int(LaunchServiceWireShape.entryByteCount)
  putLaunch64(UInt64(tag) | UInt64(rights) << 32, into: &bytes, at: offset)
  putLaunch64(handle, into: &bytes, at: offset + 8)
}

private func launchRequestBytes(
  id: UInt64 = 0x1111, parentProcess: UInt64 = 0x2222, parentJob: UInt64 = 0x3333,
  flags: UInt32 = 1, entryCount: UInt32 = 3, stackSize: UInt64 = 1 << 20,
  name: [UInt8] = Array("worker".utf8)
) -> [UInt8] {
  var bytes = [UInt8](
    repeating: 0, count: Int(LaunchServiceWireShape.headerByteCount)
      + Int(entryCount) * Int(LaunchServiceWireShape.entryByteCount))
  putLaunch64(id, into: &bytes, at: 0)
  putLaunch64(parentProcess, into: &bytes, at: 8)
  putLaunch64(parentJob, into: &bytes, at: 16)
  putLaunch64(UInt64(flags) | UInt64(entryCount) << 32, into: &bytes, at: 24)
  putLaunch64(stackSize, into: &bytes, at: 32)
  putLaunch64(UInt64(name.count), into: &bytes, at: 40)
  for index in 0..<name.count { bytes[48 + index] = name[index] }
  let entries: [(UInt32, UInt32, UInt64)] = [
    (14, 0, 71),
    (8, 0, 72),
    (4096, 8, 73),
  ]
  for index in 0..<Int(entryCount) {
    let entry = entries[index % entries.count]
    let offset = Int(LaunchServiceWireShape.headerByteCount)
      + index * Int(LaunchServiceWireShape.entryByteCount)
    putLaunch64(UInt64(entry.0) | UInt64(entry.1) << 32, into: &bytes, at: offset)
    putLaunch64(entry.2, into: &bytes, at: offset + 8)
  }
  return bytes
}

final class LaunchServiceWireEdgeTests: XCTestCase {
  private let userRange: Range<UInt64> = 0x1000..<0x10000

  func testLaunchNextRequiresMaximumCapacityAndWholeDeclaredOutputSpan() {
    let maximum = LaunchServiceWireShape.maximumByteCount
    XCTAssertEqual(
      assessLaunchNextWire(outputAddress: 0x2001, capacity: maximum, userRange: userRange),
      .valid(capacity: maximum))
    XCTAssertEqual(
      assessLaunchNextWire(outputAddress: 0x2000, capacity: maximum - 1, userRange: userRange),
      .refused(.capacityBelowMaximum(maximum - 1)))
    XCTAssertEqual(
      assessLaunchNextWire(
        outputAddress: userRange.upperBound - maximum, capacity: maximum,
        userRange: userRange),
      .valid(capacity: maximum))
    XCTAssertEqual(
      assessLaunchNextWire(
        outputAddress: userRange.upperBound - maximum + 1, capacity: maximum,
        userRange: userRange),
      .refused(.invalidOutputSpan(.extendsBeyondUserEnd)))
    XCTAssertEqual(
      assessLaunchNextWire(
        outputAddress: userRange.upperBound - maximum, capacity: maximum + 1,
        userRange: userRange),
      .refused(.invalidOutputSpan(.extendsBeyondUserEnd)))
    XCTAssertEqual(
      assessLaunchNextWire(outputAddress: 0x0fff, capacity: maximum, userRange: userRange),
      .refused(.invalidOutputSpan(.belowUserRange)))
  }

  func testLaunchCompleteStatusWidthAndSuccessFailureHandleShape() {
    XCTAssertEqual(
      assessLaunchCompleteWire(id: 9, statusWord: 0, process: 42, channel: 43),
      .validSuccess(id: 9, process: 42, channel: 43))
    // Zero handle names are object-resolution evidence in the kernel, not
    // malformed success wire: LibTessera refuses them before trapping, while
    // the kernel answers InvalidHandle after authority resolution.
    XCTAssertEqual(
      assessLaunchCompleteWire(id: 9, statusWord: 0, process: 0, channel: 0),
      .validSuccess(id: 9, process: 0, channel: 0))
    XCTAssertEqual(
      assessLaunchCompleteWire(id: 0, statusWord: 0, process: 42, channel: 43),
      .refused(.successWithZeroId))
    XCTAssertEqual(
      assessLaunchCompleteWire(id: 9, statusWord: 0x1_0000_0000, process: 0, channel: 0),
      .refused(.statusNotUInt32(0x1_0000_0000)))
    XCTAssertEqual(
      assessLaunchCompleteWire(id: 0, statusWord: 90, process: 0, channel: 0),
      .validFailure(id: 0, error: 90))
    XCTAssertEqual(
      assessLaunchCompleteWire(id: 9, statusWord: 26, process: 42, channel: 0),
      .refused(.failureWithProcessHandle(42)))
    XCTAssertEqual(
      assessLaunchCompleteWire(id: 9, statusWord: 26, process: 0, channel: 43),
      .refused(.failureWithChannelHandle(43)))
  }

  func testLaunchRequestWireDecodesExactHeaderAndEntries() {
    let bytes = launchRequestBytes()
    let assessment = bytes.withUnsafeBytes { unsafe assessLaunchRequestWire($0) }
    XCTAssertEqual(
      assessment,
      .valid(
        LaunchRequestWireFacts(
          id: 0x1111, parentProcess: 0x2222, parentJob: 0x3333, flags: 1,
          entryCount: 3, stackSize: 1 << 20, nameByteCount: 6)))
    bytes.withUnsafeBytes { raw in
      XCTAssertEqual(
        unsafe launchRequestEntryWire(raw, index: 0),
        LaunchRequestEntryWireFacts(tag: 14, rights: 0, handle: 71))
      XCTAssertEqual(
        unsafe launchRequestEntryWire(raw, index: 1),
        LaunchRequestEntryWireFacts(tag: 8, rights: 0, handle: 72))
      XCTAssertEqual(
        unsafe launchRequestEntryWire(raw, index: 2),
        LaunchRequestEntryWireFacts(tag: 4096, rights: 8, handle: 73))
      XCTAssertNil(unsafe launchRequestEntryWire(raw, index: 3))
    }
  }


  func testLaunchRequestEntrySequenceAdmitsEveryFixedPrefixForm() {
    let cases: [([UInt32], UInt32)] = [
      ([14], 1),
      ([14, 13], 2),
      ([14, 8], 2),
      ([14, 13, 8], 3),
      ([14, 13, 8, 9, 10, 11, 4096], 3),
    ]
    for (tags, fixed) in cases {
      var bytes = launchRequestBytes(entryCount: UInt32(tags.count))
      for index in 0..<tags.count {
        putLaunchEntry(
          tag: tags[index], rights: index >= Int(fixed) ? 8 : 0,
          handle: UInt64(70 + index), into: &bytes, index: index)
      }
      XCTAssertEqual(
        bytes.withUnsafeBytes { unsafe assessLaunchRequestEntrySequence($0) },
        .valid(fixedCount: fixed, parentCount: UInt32(tags.count) - fixed),
        "tags \(tags)")
    }
  }

  func testLaunchRequestEntrySequenceAdmitsMaximumScale() {
    var bytes = launchRequestBytes(entryCount: UInt32(LaunchServiceWireShape.maximumEntryCount))
    let fixed: [UInt32] = [14, 13, 8]
    for index in 0..<Int(UInt32(LaunchServiceWireShape.maximumEntryCount)) {
      let parent = index - fixed.count
      putLaunchEntry(
        tag: index < fixed.count ? fixed[index] : UInt32(4096 + parent),
        rights: index < fixed.count ? 0 : 8,
        handle: UInt64(1000 + index), into: &bytes, index: index)
    }
    XCTAssertEqual(
      bytes.withUnsafeBytes { unsafe assessLaunchRequestEntrySequence($0) },
      .valid(fixedCount: 3, parentCount: 256))
  }

  func testLaunchRequestEntrySequenceRejectsWrongOrderKernelTagsZeroHandlesAndDuplicates() {
    var missing = launchRequestBytes(entryCount: 1)
    putLaunchEntry(tag: 8, rights: 0, handle: 70, into: &missing, index: 0)
    XCTAssertEqual(
      missing.withUnsafeBytes { unsafe assessLaunchRequestEntrySequence($0) },
      .refused(.missingExecutable(tag: 8)))

    var kernelInParent = launchRequestBytes(entryCount: 3)
    putLaunchEntry(tag: 14, rights: 0, handle: 70, into: &kernelInParent, index: 0)
    putLaunchEntry(tag: 8, rights: 0, handle: 71, into: &kernelInParent, index: 1)
    putLaunchEntry(tag: 13, rights: 0, handle: 72, into: &kernelInParent, index: 2)
    XCTAssertEqual(
      kernelInParent.withUnsafeBytes { unsafe assessLaunchRequestEntrySequence($0) },
      .refused(.misorderedKernelTag(index: 2, tag: 13)))

    var zeroFixed = launchRequestBytes(entryCount: 2)
    putLaunchEntry(tag: 14, rights: 0, handle: 70, into: &zeroFixed, index: 0)
    putLaunchEntry(tag: 8, rights: 0, handle: 0, into: &zeroFixed, index: 1)
    XCTAssertEqual(
      zeroFixed.withUnsafeBytes { unsafe assessLaunchRequestEntrySequence($0) },
      .refused(.zeroHandle(index: 1)))

    var zeroParent = launchRequestBytes(entryCount: 2)
    putLaunchEntry(tag: 14, rights: 0, handle: 70, into: &zeroParent, index: 0)
    putLaunchEntry(tag: 4096, rights: 0, handle: 0, into: &zeroParent, index: 1)
    XCTAssertEqual(
      zeroParent.withUnsafeBytes { unsafe assessLaunchRequestEntrySequence($0) },
      .refused(.zeroHandle(index: 1)))

    var duplicate = launchRequestBytes(entryCount: 3)
    putLaunchEntry(tag: 14, rights: 0, handle: 70, into: &duplicate, index: 0)
    putLaunchEntry(tag: 8, rights: 0, handle: 71, into: &duplicate, index: 1)
    putLaunchEntry(tag: 4096, rights: 0, handle: 70, into: &duplicate, index: 2)
    XCTAssertEqual(
      duplicate.withUnsafeBytes { unsafe assessLaunchRequestEntrySequence($0) },
      .refused(.duplicateHandle(index: 2, firstIndex: 0, handle: 70)))

    var reservedParent = launchRequestBytes(entryCount: 2)
    putLaunchEntry(tag: 14, rights: 0, handle: 70, into: &reservedParent, index: 0)
    putLaunchEntry(tag: 12, rights: 0, handle: 71, into: &reservedParent, index: 1)
    XCTAssertEqual(
      reservedParent.withUnsafeBytes { unsafe assessLaunchRequestEntrySequence($0) },
      .refused(.invalidParentTag(index: 1, tag: 12)))

    var nonzeroFixedRights = launchRequestBytes(entryCount: 2)
    putLaunchEntry(tag: 14, rights: 0, handle: 70, into: &nonzeroFixedRights, index: 0)
    putLaunchEntry(tag: 8, rights: 4, handle: 71, into: &nonzeroFixedRights, index: 1)
    XCTAssertEqual(
      nonzeroFixedRights.withUnsafeBytes { unsafe assessLaunchRequestEntrySequence($0) },
      .refused(.nonzeroFixedRights(index: 1, tag: 8, rights: 4)))

    var duplicateTag = launchRequestBytes(entryCount: 3)
    putLaunchEntry(tag: 14, rights: 0, handle: 70, into: &duplicateTag, index: 0)
    putLaunchEntry(tag: 4096, rights: 0, handle: 71, into: &duplicateTag, index: 1)
    putLaunchEntry(tag: 4096, rights: 0, handle: 72, into: &duplicateTag, index: 2)
    XCTAssertEqual(
      duplicateTag.withUnsafeBytes { unsafe assessLaunchRequestEntrySequence($0) },
      .refused(.duplicateTag(index: 2, firstIndex: 1, tag: 4096)))
  }

  func testLaunchRequestEntrySequenceSeparatesMalformedShapeAndEmptyOutput() {
    let empty = launchRequestBytes(entryCount: 0)
    XCTAssertEqual(
      empty.withUnsafeBytes { unsafe assessLaunchRequestEntrySequence($0) },
      .refused(.noEntries))
    let malformed = Array(launchRequestBytes().dropLast())
    XCTAssertEqual(
      malformed.withUnsafeBytes { unsafe assessLaunchRequestEntrySequence($0) },
      .refused(
        .malformedRecord(
          .byteCountMismatch(
            expected: LaunchServiceWireShape.headerByteCount
              + 3 * LaunchServiceWireShape.entryByteCount,
            actual: LaunchServiceWireShape.headerByteCount
              + 3 * LaunchServiceWireShape.entryByteCount - 1))))
  }


  func testLaunchRequestPublicationValidatesIdentityFlagsAndComposesEntries() {
    let bytes = launchRequestBytes()
    XCTAssertEqual(
      bytes.withUnsafeBytes { unsafe assessLaunchRequestPublicationWire($0) },
      .valid(
        LaunchRequestPublicationFacts(
          header: LaunchRequestWireFacts(
            id: 0x1111, parentProcess: 0x2222, parentJob: 0x3333, flags: 1,
            entryCount: 3, stackSize: 1 << 20, nameByteCount: 6),
          fixedEntryCount: 2, parentEntryCount: 1)))

    var zeroId = bytes
    putLaunch64(0, into: &zeroId, at: 0)
    XCTAssertEqual(
      zeroId.withUnsafeBytes { unsafe assessLaunchRequestPublicationWire($0) },
      .refused(.zeroId))
    var zeroProcess = bytes
    putLaunch64(0, into: &zeroProcess, at: 8)
    XCTAssertEqual(
      zeroProcess.withUnsafeBytes { unsafe assessLaunchRequestPublicationWire($0) },
      .refused(.zeroParentProcess))
    var zeroJob = bytes
    putLaunch64(0, into: &zeroJob, at: 16)
    XCTAssertEqual(
      zeroJob.withUnsafeBytes { unsafe assessLaunchRequestPublicationWire($0) },
      .refused(.zeroParentJob))
    var badFlags = bytes
    putLaunch64(UInt64(8) | UInt64(3) << 32, into: &badFlags, at: 24)
    XCTAssertEqual(
      badFlags.withUnsafeBytes { unsafe assessLaunchRequestPublicationWire($0) },
      .refused(.unknownFlags(8)))

    var badEntry = bytes
    putLaunchEntry(tag: 8, rights: 0, handle: 70, into: &badEntry, index: 0)
    XCTAssertEqual(
      badEntry.withUnsafeBytes { unsafe assessLaunchRequestPublicationWire($0) },
      .refused(.entrySequence(.missingExecutable(tag: 8))))
    let malformed = Array(bytes.dropLast())
    XCTAssertEqual(
      malformed.withUnsafeBytes { unsafe assessLaunchRequestPublicationWire($0) },
      .refused(
        .malformedRecord(
          .byteCountMismatch(
            expected: LaunchServiceWireShape.headerByteCount
              + 3 * LaunchServiceWireShape.entryByteCount,
            actual: LaunchServiceWireShape.headerByteCount
              + 3 * LaunchServiceWireShape.entryByteCount - 1))))
  }

  func testLaunchRequestWireRejectsInconsistentShape() {
    let bytes = launchRequestBytes()
    XCTAssertEqual(
      Array(bytes.dropLast()).withUnsafeBytes { unsafe assessLaunchRequestWire($0) },
      .refused(
        .byteCountMismatch(
          expected: UInt64(bytes.count), actual: UInt64(bytes.count - 1))))
    XCTAssertEqual(
      Array(bytes.prefix(127)).withUnsafeBytes { unsafe assessLaunchRequestWire($0) },
      .refused(.shortHeader(actual: 127)))

    var tooMany = launchRequestBytes(entryCount: 0)
    putLaunch64(UInt64(260) << 32, into: &tooMany, at: 24)
    XCTAssertEqual(
      tooMany.withUnsafeBytes { unsafe assessLaunchRequestWire($0) },
      .refused(.tooManyEntries(260)))

    var longName = launchRequestBytes()
    putLaunch64(65, into: &longName, at: 40)
    XCTAssertEqual(
      longName.withUnsafeBytes { unsafe assessLaunchRequestWire($0) },
      .refused(.nameTooLong(65)))

    var badUTF8 = launchRequestBytes(name: [0xff])
    badUTF8[48] = 0xff
    XCTAssertEqual(
      badUTF8.withUnsafeBytes { unsafe assessLaunchRequestWire($0) },
      .refused(.malformedUTF8Name))

    var badPadding = launchRequestBytes()
    badPadding[48 + 6] = 1
    XCTAssertEqual(
      badPadding.withUnsafeBytes { unsafe assessLaunchRequestWire($0) },
      .refused(.nonzeroNamePadding(offset: 54)))
    var badReserved = launchRequestBytes()
    badReserved[127] = 1
    XCTAssertEqual(
      badReserved.withUnsafeBytes { unsafe assessLaunchRequestWire($0) },
      .refused(.nonzeroReserved(offset: 127)))
  }

  func testLaunchRequestCountMustMatchExactRecordLength() {
    var bytes = launchRequestBytes(entryCount: 1)
    // Keep one physical entry but claim none. The strict view is exact, so
    // even a record large enough for entries is malformed when the count's
    // extent does not equal the bytes handed to it.
    putLaunch64(0, into: &bytes, at: 24)
    XCTAssertEqual(
      bytes.withUnsafeBytes { unsafe assessLaunchRequestWire($0) },
      .refused(
        .byteCountMismatch(
          expected: LaunchServiceWireShape.headerByteCount,
          actual: LaunchServiceWireShape.headerByteCount
            + LaunchServiceWireShape.entryByteCount)))
  }
}
