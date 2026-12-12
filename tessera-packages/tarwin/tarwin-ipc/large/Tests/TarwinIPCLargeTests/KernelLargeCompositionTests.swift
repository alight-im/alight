import TarwinABI
import TarwinChannelCalls
import TarwinIPCLarge
import XCTest

private struct JoinedProbeInput: ChannelUserInput {
  let userRange: Range<UInt64>

  mutating func withCaptured(
    names: Range<UInt64>, bytes: Range<UInt64>?,
    _ body: (UnsafeBufferPointer<UInt64>, UnsafeRawBufferPointer?) -> CallResult
  ) -> CallResult? {
    body(UnsafeBufferPointer(start: nil, count: 0), nil)
  }
}

private struct JoinedProbeOutput: ChannelUserOutput {
  let userRange: Range<UInt64>

  mutating func withWritable(
    bytes: Range<UInt64>, names: Range<UInt64>,
    _ body: (UnsafeMutableRawBufferPointer, UnsafeMutableBufferPointer<UInt64>) -> CallResult
  ) -> CallResult? {
    body(
      UnsafeMutableRawBufferPointer(start: nil, count: 0),
      UnsafeMutableBufferPointer(start: nil, count: 0))
  }
}

final class KernelLargeCompositionTests: XCTestCase {
  func testCanonicalGeometryJoinsCaptureOutputAndPinStorageShapes() {
    guard let geometry = KernelLargeChannelGeometry(slots: 3, frameBytes: 4096) else {
      XCTFail("canonical large-channel geometry was refused")
      return
    }

    XCTAssertEqual(geometry.capture.slots, 3)
    XCTAssertEqual(geometry.output.slots, 3)
    XCTAssertEqual(geometry.capture.nameWordsPerSlot, 64)
    XCTAssertEqual(geometry.capture.bytesPerSlot, 65_536)
    XCTAssertEqual(geometry.output.byteCapacityPerSlot, 65_536)
    XCTAssertEqual(geometry.output.nameCapacityPerSlot, 512)
    XCTAssertEqual(
      geometry.pinFrameRecordsPerSlot,
      geometry.output.byteFramesPerSlot + geometry.output.nameFramesPerSlot)
    XCTAssertEqual(geometry.pinFrameRecordsPerSlot, 19)
    XCTAssertEqual(geometry.pinFrameRecords, 57)
    XCTAssertEqual(geometry.pinFrameRecords, geometry.output.frameWords)
    XCTAssertEqual(geometry.output.windowBytesPerSlot, 19 * 4096)
    XCTAssertEqual(geometry.precaptureStates, 3)

    guard let largeFrame = KernelLargeChannelGeometry(slots: 2, frameBytes: 16_384) else {
      XCTFail("canonical 16 KiB-frame geometry was refused")
      return
    }
    XCTAssertEqual(largeFrame.output.byteFramesPerSlot, 5)
    XCTAssertEqual(largeFrame.output.nameFramesPerSlot, 2)
    XCTAssertEqual(largeFrame.pinFrameRecordsPerSlot, 7)
    XCTAssertEqual(largeFrame.pinFrameRecords, 14)
  }

  func testJoinedUserMemoryRequiresOneRangeAndForwardsBothDirections() {
    let range: Range<UInt64> = 4096..<65536
    guard
      var memory = LargeChannelUserMemory(
        input: JoinedProbeInput(userRange: range),
        output: JoinedProbeOutput(userRange: range))
    else {
      XCTFail("matching production memory boundaries refused to join")
      return
    }

    XCTAssertEqual(memory.userRange, range)
    XCTAssertNil(LargeChannelUserMemory(
      input: JoinedProbeInput(userRange: range),
      output: JoinedProbeOutput(userRange: 8192..<65536)))

    let input = memory.withCaptured(names: 0..<0, bytes: nil) { names, bytes in
      XCTAssertEqual(names.count, 0)
      XCTAssertNil(bytes)
      return CallResult(status: 31)
    }
    let output = memory.withWritable(bytes: 0..<0, names: 0..<0) { bytes, names in
      XCTAssertEqual(bytes.count, 0)
      XCTAssertEqual(names.count, 0)
      return CallResult(status: 32)
    }
    XCTAssertEqual(input?.status, 31)
    XCTAssertEqual(output?.status, 32)
  }

  func testCanonicalGeometryRefusesInvalidSlotsAndFrameShapes() {
    XCTAssertNil(KernelLargeChannelGeometry(slots: 0, frameBytes: 4096))
    XCTAssertNil(KernelLargeChannelGeometry(slots: 1, frameBytes: 4095))
    XCTAssertNil(KernelLargeChannelGeometry(slots: 1, frameBytes: 4))
  }
}
