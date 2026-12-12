import TarwinSyscallEdge
import TarwinSyscallExact
import XCTest

final class ObjectMemoryEdgeTests: XCTestCase {
  private func assessName(
    _ bytes: [UInt8], address: UInt64 = 0x1000, declaredCount: UInt64? = nil,
    userRange: Range<UInt64> = 0x1000..<0x2000
  ) -> ObjectNameWireAssessment {
    bytes.withUnsafeBytes { raw in
      assessObjectNameWire(
        address: address, byteCount: declaredCount ?? UInt64(bytes.count), copied: raw,
        userRange: userRange)
    }
  }

  func testUTF8WireAcceptsExactScalarsAndRejectsMalformedSequences() {
    for bytes in [
      Array("plain-é-😀".utf8), [UInt8](), [0xc2, 0x80], [0xe0, 0xa0, 0x80],
      [0xed, 0x9f, 0xbf], [0xf0, 0x90, 0x80, 0x80], [0xf4, 0x8f, 0xbf, 0xbf],
    ] {
      XCTAssertTrue(bytes.withUnsafeBytes { utf8WireValid($0) })
    }
    for bytes in [
      [UInt8(0x80)], [0xc0, 0x80], [0xc2], [0xe0, 0x9f, 0x80],
      [0xed, 0xa0, 0x80], [0xf0, 0x8f, 0x80, 0x80], [0xf4, 0x90, 0x80, 0x80],
      [0xf5, 0x80, 0x80, 0x80],
    ] {
      XCTAssertFalse(bytes.withUnsafeBytes { utf8WireValid($0) })
    }
  }

  func testObjectNameWireSeparatesLengthSpanCopyAndEncoding() {
    XCTAssertEqual(assessName(Array("worker".utf8)), .valid)
    XCTAssertEqual(assessName([UInt8](repeating: 65, count: 64)), .valid)
    XCTAssertEqual(
      assessName([UInt8](repeating: 65, count: 65), declaredCount: 65),
      .refused(.nameTooLong))
    XCTAssertEqual(
      assessName([65], address: 0x1fff, declaredCount: 2),
      .refused(.invalidSpan(.extendsBeyondUserEnd)))
    XCTAssertEqual(assessName([0xc0, 0x80], declaredCount: 2), .refused(.malformedUTF8))
    let missingCopy = assessObjectNameWire(
      address: 0x1000, byteCount: 1, copied: nil, userRange: 0x1000..<0x2000)
    XCTAssertEqual(missingCopy, .refused(.copyFailed))
    XCTAssertEqual(assessName([], address: 0xffff_ffff, declaredCount: 0), .valid)
  }

  func testHandleRightsWireForms() {
    XCTAssertEqual(assessHandleRightsWire(.max, operation: .duplicate), .valid)
    XCTAssertEqual(
      assessHandleRightsWire(.max, operation: .replace), .refused(.sameNotPermitted))
    XCTAssertEqual(assessHandleRightsWire(0xffff_ffff, operation: .replace), .valid)
    XCTAssertEqual(
      assessHandleRightsWire(0x1_0000_0000, operation: .duplicate),
      .refused(.reservedBits(0x1_0000_0000)))
  }

  func testObjectWaitWireWidthMaskAndOptions() {
    XCTAssertEqual(assessObjectWaitWire(1), .valid(mask: 1))
    XCTAssertEqual(assessObjectWaitWire(0), .refused(.emptyMask))
    XCTAssertEqual(assessObjectWaitWire(0x1_0000_0000), .refused(.maskNotUInt32))
    for option in [UInt64(0), 1, 2] {
      XCTAssertEqual(assessObjectWaitAsyncWire(maskWord: 8, optionWord: option), .valid(mask: 8))
    }
    XCTAssertEqual(
      assessObjectWaitAsyncWire(maskWord: 8, optionWord: 3), .refused(.unknownOption(3)))
    // Zero is valid asynchronous wire input even though a synchronous wait
    // could never wake from it; object-kind vocabulary remains separate.
    for option: UInt64 in [0, 1, 2] {
      XCTAssertEqual(assessObjectWaitAsyncWire(maskWord: 0, optionWord: option), .valid(mask: 0))
    }
    XCTAssertEqual(
      assessObjectWaitAsyncWire(maskWord: 0, optionWord: 9), .refused(.unknownOption(9)))
    XCTAssertEqual(
      assessObjectWaitAsyncWire(maskWord: UInt64(UInt32.max) + 1, optionWord: 0),
      .refused(.maskNotUInt32))
  }

  func testObjectInfoWireWidthsAndWholeOutputSpan() {
    XCTAssertEqual(
      assessObjectInfoWire(
        topicWord: 8, versionWord: 1, address: 0x1000, byteCount: 96,
        userRange: 0x1000..<0x2000),
      .valid(topic: 8, version: 1, byteCount: 96))
    XCTAssertEqual(
      assessObjectInfoWire(
        topicWord: 8, versionWord: 1, address: .max, byteCount: 0,
        userRange: 0x1000..<0x2000),
      .valid(topic: 8, version: 1, byteCount: 0))
    XCTAssertEqual(
      assessObjectInfoWire(
        topicWord: 0x1_0000_0000, versionWord: 1, address: 0x1000, byteCount: 0,
        userRange: 0x1000..<0x2000),
      .refused(.topicNotUInt32))
    XCTAssertEqual(
      assessObjectInfoWire(
        topicWord: 8, versionWord: 0x1_0000_0000, address: 0x1000, byteCount: 0,
        userRange: 0x1000..<0x2000),
      .refused(.versionNotUInt32))
    XCTAssertEqual(
      assessObjectInfoWire(
        topicWord: 8, versionWord: 1, address: 0x1fff, byteCount: 2,
        userRange: 0x1000..<0x2000),
      .refused(.invalidOutputSpan(.extendsBeyondUserEnd)))
  }

  func testMemoryIOWireUsesWholeByteUserSpan() {
    XCTAssertEqual(
      assessMemoryIOWire(objectOffset: 0, address: 0x1f00, byteCount: 0x100, userRange: 0x1000..<0x2000),
      .valid(byteCount: 0x100))
    XCTAssertEqual(
      assessMemoryIOWire(objectOffset: 0, address: .max, byteCount: 0, userRange: 0x1000..<0x2000),
      .valid(byteCount: 0))
    XCTAssertEqual(
      assessMemoryIOWire(objectOffset: 0, address: 0xfff, byteCount: 1, userRange: 0x1000..<0x2000),
      .refused(.invalidUserSpan(.belowUserRange)))
    XCTAssertEqual(
      assessMemoryIOWire(objectOffset: 0, address: 0x1fff, byteCount: 2, userRange: 0x1000..<0x2000),
      .refused(.invalidUserSpan(.extendsBeyondUserEnd)))
    XCTAssertEqual(
      assessMemoryIOWire(objectOffset: 0, address: .max, byteCount: 2, userRange: 0x1000..<0x2000),
      .refused(.invalidUserSpan(.startsAtOrAboveUserEnd)))
  }

  func testMemoryIOWireRejectsUnrepresentableObjectIntervalBeforeUserAccess() {
    let machineEdge = UInt64(Int.max) + 1
    XCTAssertEqual(
      assessMemoryIOWire(
        objectOffset: machineEdge, address: 0x1f00, byteCount: 0,
        userRange: 0x1000..<0x2000),
      .refused(.objectExtentNotRepresentable))
    XCTAssertEqual(
      assessMemoryIOWire(
        objectOffset: UInt64(Int.max) - 7, address: 0x1f00, byteCount: 8,
        userRange: 0x1000..<0x2000),
      .refused(.objectExtentNotRepresentable))
    XCTAssertEqual(
      assessMemoryIOWire(
        objectOffset: UInt64(Int.max) - 8, address: 0x1f00, byteCount: 8,
        userRange: 0x1000..<0x2000),
      .valid(byteCount: 8))
  }

  func testMemoryCreateWireIsExactWholePagesAndOptions() {
    XCTAssertEqual(
      assessMemoryCreateWire(size: 4096, options: 0x1f, machinePageSize: 4096), .valid)
    XCTAssertEqual(
      assessMemoryCreateWire(size: 16 * 1024, options: 0, machinePageSize: 16 * 1024), .valid)
    XCTAssertEqual(
      assessMemoryCreateWire(size: 0, options: 0, machinePageSize: 4096), .refused(.zeroSize))
    XCTAssertEqual(
      assessMemoryCreateWire(size: 8192, options: 0, machinePageSize: 16 * 1024),
      .refused(.notWholePages(.size)))
    XCTAssertEqual(
      assessMemoryCreateWire(size: 4096, options: 0x20, machinePageSize: 4096),
      .refused(.unknownCreateOptions(0x20)))
    XCTAssertEqual(
      assessMemoryCreateWire(size: 4096, options: 0, machinePageSize: 3000),
      .refused(.invalidMachinePageSize(3000)))
  }

  func testMemoryResizeAndSliceWireBoundaries() {
    XCTAssertEqual(assessMemoryResizeWire(size: 0, machinePageSize: 4096), .valid)
    XCTAssertEqual(
      assessMemoryResizeWire(size: 4097, machinePageSize: 4096),
      .refused(.notWholePages(.size)))
    XCTAssertEqual(
      assessMemorySliceWire(offset: 4096, length: 8192, options: 1, machinePageSize: 4096),
      .valid)
    XCTAssertEqual(
      assessMemorySliceWire(offset: 0, length: 0, options: 0, machinePageSize: 4096),
      .refused(.zeroLength))
    XCTAssertEqual(
      assessMemorySliceWire(offset: 1, length: 4096, options: 0, machinePageSize: 4096),
      .refused(.notWholePages(.offset)))
    XCTAssertEqual(
      assessMemorySliceWire(offset: 0, length: 1, options: 0, machinePageSize: 4096),
      .refused(.notWholePages(.length)))
    XCTAssertEqual(
      assessMemorySliceWire(offset: 0, length: 4096, options: 2, machinePageSize: 4096),
      .refused(.unknownSliceOptions(2)))

    let unrepresentableWholePages = UInt64(Int.max) + 1
    XCTAssertEqual(
      assessMemoryCreateWire(size: unrepresentableWholePages, options: 0, machinePageSize: 4096),
      .refused(.notMachineRepresentable(.size)))
    XCTAssertEqual(
      assessMemoryResizeWire(size: unrepresentableWholePages, machinePageSize: 4096),
      .refused(.notMachineRepresentable(.size)))
    XCTAssertEqual(
      assessMemorySliceWire(
        offset: unrepresentableWholePages, length: 4096, options: 0, machinePageSize: 4096),
      .refused(.notMachineRepresentable(.offset)))
    XCTAssertEqual(
      assessMemorySliceWire(
        offset: 0, length: unrepresentableWholePages, options: 0, machinePageSize: 4096),
      .refused(.notMachineRepresentable(.length)))
  }
}
