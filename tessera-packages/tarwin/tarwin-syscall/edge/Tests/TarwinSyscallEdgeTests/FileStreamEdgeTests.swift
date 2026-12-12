import TarwinSyscallEdge
import TarwinSyscallExact
import XCTest

final class FileStreamEdgeTests: XCTestCase {
  private let user: Range<UInt64> = 0x1000..<0x2000

  func testFileScatterWireEntryCapAndWholeListSpan() {
    XCTAssertEqual(
      assessFileScatterWire(buffersAddress: 0x1000, countWord: 2, userRange: user),
      .valid(entryCount: 2, byteCount: 32))
    XCTAssertEqual(
      assessFileScatterWire(buffersAddress: 0xffff_ffff, countWord: 0, userRange: user),
      .valid(entryCount: 0, byteCount: 0))
    XCTAssertEqual(
      assessFileScatterWire(buffersAddress: 0x1ff0, countWord: 1, userRange: user),
      .valid(entryCount: 1, byteCount: 16))
    XCTAssertEqual(
      assessFileScatterWire(buffersAddress: 0x1ff1, countWord: 1, userRange: user),
      .refused(.invalidBufferSpan(.extendsBeyondUserEnd)))
    XCTAssertEqual(
      assessFileScatterWire(buffersAddress: 0x0800, countWord: 1, userRange: user),
      .refused(.invalidBufferSpan(.belowUserRange)))
    XCTAssertEqual(
      assessFileScatterWire(buffersAddress: 0x0800, countWord: 1025, userRange: user),
      .refused(.tooManyEntries(1025)))
    XCTAssertEqual(
      assessFileScatterWire(buffersAddress: 0x1000, countWord: 1024, userRange: user),
      .refused(.invalidBufferSpan(.extendsBeyondUserEnd)))
  }

  func testFileScalarWireClosedSelectorsAndCloneDistinctness() {
    XCTAssertEqual(assessFileSyncWire(optionWord: 0), .valid)
    XCTAssertEqual(assessFileSyncWire(optionWord: 1), .valid)
    XCTAssertEqual(assessFileSyncWire(optionWord: 2), .refused(.invalidSyncOption(2)))
    XCTAssertEqual(assessFileAllocateWire(optionsWord: 0), .valid)
    XCTAssertEqual(assessFileAllocateWire(optionsWord: 3), .valid)
    XCTAssertEqual(assessFileAllocateWire(optionsWord: 4), .refused(.invalidAllocateOptions(4)))
    XCTAssertEqual(assessFileLockWire(modeWord: 0), .valid)
    XCTAssertEqual(assessFileLockWire(modeWord: 1), .valid)
    XCTAssertEqual(assessFileLockWire(modeWord: 2), .refused(.invalidLockMode(2)))
    XCTAssertEqual(assessFileCloneWire(file: 10, source: 11), .valid)
    XCTAssertEqual(assessFileCloneWire(file: 10, source: 10), .refused(.sameFileHandles))
  }

  func testFileInfoWireRequiresWholeFixedOutputRecord() {
    XCTAssertEqual(assessFileInfoWire(outputAddress: 0x1fd0, userRange: user), .valid)
    XCTAssertEqual(
      assessFileInfoWire(outputAddress: 0x1fd1, userRange: user),
      .refused(.invalidOutputSpan(.extendsBeyondUserEnd)))
    XCTAssertEqual(
      assessFileInfoWire(outputAddress: 0x0fff, userRange: user),
      .refused(.invalidOutputSpan(.belowUserRange)))
  }

  func testDeviceListWireClassCapacityAndOptionalOutputSpan() {
    XCTAssertEqual(
      assessDeviceListWire(
        deviceClassWord: 4, outputAddress: 0xffff_ffff, capacityWord: 0, userRange: user),
      .valid(capacity: 0))
    XCTAssertEqual(
      assessDeviceListWire(
        deviceClassWord: 0, outputAddress: 0x1ff0, capacityWord: 16, userRange: user),
      .valid(capacity: 16))
    XCTAssertEqual(
      assessDeviceListWire(
        deviceClassWord: 5, outputAddress: 0x1000, capacityWord: 0, userRange: user),
      .refused(.unknownDeviceClass(5)))
    XCTAssertEqual(
      assessDeviceListWire(
        deviceClassWord: 0, outputAddress: 0x1000, capacityWord: UInt64(UInt32.max) + 1,
        userRange: user),
      .refused(.capacityNotUInt32(UInt64(UInt32.max) + 1)))
    XCTAssertEqual(
      assessDeviceListWire(
        deviceClassWord: 0, outputAddress: 0x1ff0, capacityWord: 17, userRange: user),
      .refused(.invalidOutputSpan(.extendsBeyondUserEnd)))
  }

  func testStreamDescriptorAndPacketWireFixedWholeSpans() {
    XCTAssertEqual(assessStreamDescriptorWire(descriptorAddress: 0x1fa0, userRange: user), .valid)
    XCTAssertEqual(
      assessStreamDescriptorWire(descriptorAddress: 0x1fa1, userRange: user),
      .refused(.invalidDescriptorSpan(.extendsBeyondUserEnd)))
    XCTAssertEqual(
      assessStreamDescriptorWire(descriptorAddress: 0x0fff, userRange: user),
      .refused(.invalidDescriptorSpan(.belowUserRange)))
    XCTAssertEqual(assessStreamEnqueueWire(packetAddress: 0x1fe0, userRange: user), .valid)
    XCTAssertEqual(
      assessStreamEnqueueWire(packetAddress: 0x1fe1, userRange: user),
      .refused(.invalidPacketSpan(.extendsBeyondUserEnd)))
  }

  func testStreamControlWireIndependentOptionalUInt32Spans() {
    XCTAssertEqual(
      assessStreamControlWire(
        inputAddress: 0xffff_ffff, inputLengthWord: 0,
        outputAddress: 0xffff_fffe, outputLengthWord: 0, userRange: user),
      .valid(inputLength: 0, outputLength: 0))
    XCTAssertEqual(
      assessStreamControlWire(
        inputAddress: 0x1000, inputLengthWord: 4,
        outputAddress: 0x1000, outputLengthWord: 4, userRange: user),
      .valid(inputLength: 4, outputLength: 4))
    XCTAssertEqual(
      assessStreamControlWire(
        inputAddress: 0x1000, inputLengthWord: UInt64(UInt32.max) + 1,
        outputAddress: 0x1000, outputLengthWord: 0, userRange: user),
      .refused(.inputLengthNotUInt32(UInt64(UInt32.max) + 1)))
    XCTAssertEqual(
      assessStreamControlWire(
        inputAddress: 0x1000, inputLengthWord: 0,
        outputAddress: 0x1000, outputLengthWord: UInt64(UInt32.max) + 1, userRange: user),
      .refused(.outputLengthNotUInt32(UInt64(UInt32.max) + 1)))
    XCTAssertEqual(
      assessStreamControlWire(
        inputAddress: 0x1fff, inputLengthWord: 2,
        outputAddress: 0x1000, outputLengthWord: 0, userRange: user),
      .refused(.invalidInputSpan(.extendsBeyondUserEnd)))
    XCTAssertEqual(
      assessStreamControlWire(
        inputAddress: 0x1000, inputLengthWord: 0,
        outputAddress: 0x1fff, outputLengthWord: 2, userRange: user),
      .refused(.invalidOutputSpan(.extendsBeyondUserEnd)))
  }
}
