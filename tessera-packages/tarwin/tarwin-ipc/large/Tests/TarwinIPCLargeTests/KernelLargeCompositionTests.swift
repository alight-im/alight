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

  func testCanonicalGeometryKeepsPinAndWindowShapesConsistentAcrossFrameSizes() {
    // The pin reversal records of the whole table are exactly the output
    // geometry's frame-number words, and every slot's records are the worst
    // case payload plus name frames of one slot, whatever power-of-two frame
    // size at or above the handle-name word width the machine has.
    for frameBytes in [8, 4096, 16_384] {
      for slots in [1, 2, 7] {
        guard let geometry = KernelLargeChannelGeometry(slots: slots, frameBytes: frameBytes)
        else {
          XCTFail("canonical geometry refused \(slots) slots of \(frameBytes)-byte frames")
          continue
        }
        XCTAssertEqual(geometry.capture.slots, slots)
        XCTAssertEqual(geometry.output.slots, slots)
        XCTAssertEqual(geometry.precaptureStates, slots)
        XCTAssertEqual(
          geometry.pinFrameRecordsPerSlot,
          geometry.output.byteFramesPerSlot + geometry.output.nameFramesPerSlot)
        XCTAssertEqual(geometry.pinFrameRecords, geometry.output.frameWords)
        XCTAssertEqual(
          geometry.output.windowBytesPerSlot % frameBytes, 0,
          "a slot's window is frame-aligned at the primitive's frame size")
        // The canonical shape admits the complete wire surface in both
        // directions: the capture scratch takes a largest copy-path message
        // and the output window a largest payload and handle vector.
        XCTAssertEqual(geometry.capture.bytesPerSlot, 65_536)
        XCTAssertEqual(geometry.capture.nameWordsPerSlot, 64)
        XCTAssertEqual(geometry.output.byteCapacityPerSlot, 65_536)
        XCTAssertEqual(geometry.output.nameCapacityPerSlot, 64 * 8)
      }
    }
  }

  func testCaptureTableCapacityIsExactArithmeticOverBothQueueDirections() {
    // Every entry of every channel queue can hold one capture at once, and a
    // channel has a queue in each direction: the table is exactly channels
    // times two times the queue depth.
    XCTAssertEqual(largeMessageCaptureTableCapacity(channelCount: 1, messagesPerChannel: 1), 2)
    XCTAssertEqual(largeMessageCaptureTableCapacity(channelCount: 3, messagesPerChannel: 7), 42)
    XCTAssertEqual(
      largeMessageCaptureTableCapacity(channelCount: 128, messagesPerChannel: 1024), 262_144)
    // An empty geometry is a valid empty table, not a refusal.
    XCTAssertEqual(largeMessageCaptureTableCapacity(channelCount: 0, messagesPerChannel: 1024), 0)
    XCTAssertEqual(largeMessageCaptureTableCapacity(channelCount: 8, messagesPerChannel: 0), 0)
    XCTAssertEqual(largeMessageCaptureTableCapacity(channelCount: 0, messagesPerChannel: 0), 0)
  }

  func testCaptureTableCapacityRefusesNegativeOverflowingAndTokenExhaustingShapes() {
    // Negative extents are not geometries.
    XCTAssertNil(largeMessageCaptureTableCapacity(channelCount: -1, messagesPerChannel: 1))
    XCTAssertNil(largeMessageCaptureTableCapacity(channelCount: 1, messagesPerChannel: -1))
    // The doubling of the queue count is itself overflow-checked.
    XCTAssertNil(
      largeMessageCaptureTableCapacity(channelCount: Int.max / 2 + 1, messagesPerChannel: 1))
    XCTAssertEqual(
      largeMessageCaptureTableCapacity(channelCount: Int.max / 2, messagesPerChannel: 0), 0)
    // The multiplication by the queue depth is overflow-checked even when
    // the doubled queue count itself is representable.
    XCTAssertNil(
      largeMessageCaptureTableCapacity(channelCount: Int.max / 2, messagesPerChannel: 2))
    // Capture tokens carry a slot in 32 bits with zero reserved, so the
    // table admits fewer than 2^32 records: the largest representable even
    // count below the boundary is admitted and the next one is refused.
    XCTAssertEqual(
      largeMessageCaptureTableCapacity(channelCount: 1, messagesPerChannel: 2_147_483_647),
      4_294_967_294)
    XCTAssertNil(
      largeMessageCaptureTableCapacity(channelCount: 1, messagesPerChannel: 2_147_483_648))
    XCTAssertNil(
      largeMessageCaptureTableCapacity(channelCount: 2, messagesPerChannel: 2_147_483_647))
  }

  func testCaptureTableCoverageFollowsTheRequiredCapacityExactly() {
    // A table exactly the required size covers its geometry; one record
    // fewer does not, because a smaller capture queued elsewhere must never
    // turn a writable queue slot into memory-manager exhaustion.
    XCTAssertTrue(largeMessageCaptureTableCovers(
      capacity: 42, channelCount: 3, messagesPerChannel: 7))
    XCTAssertTrue(largeMessageCaptureTableCovers(
      capacity: 43, channelCount: 3, messagesPerChannel: 7))
    XCTAssertFalse(largeMessageCaptureTableCovers(
      capacity: 41, channelCount: 3, messagesPerChannel: 7))
    // The empty geometry is covered by an empty table.
    XCTAssertTrue(largeMessageCaptureTableCovers(
      capacity: 0, channelCount: 0, messagesPerChannel: 0))
    // A negative capacity and a geometry whose required capacity is not
    // representable both fail closed.
    XCTAssertFalse(largeMessageCaptureTableCovers(
      capacity: -1, channelCount: 3, messagesPerChannel: 7))
    XCTAssertFalse(largeMessageCaptureTableCovers(
      capacity: Int.max, channelCount: 1, messagesPerChannel: 2_147_483_648))
    XCTAssertFalse(largeMessageCaptureTableCovers(
      capacity: Int.max, channelCount: -1, messagesPerChannel: 7))
  }
}
