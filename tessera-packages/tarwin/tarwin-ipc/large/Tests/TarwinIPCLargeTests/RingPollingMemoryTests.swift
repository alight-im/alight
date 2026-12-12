import TarwinABI
import TarwinChannelCalls
import TarwinIPCLarge
import TarwinMM
import XCTest

/// Allocate and initialize one capture-scratch directory for polling-memory
/// tests. The backing allocations deliberately remain alive for the test
/// process, as pinned kernel storage would in production.
private func makeCaptureSpace(
  slots: Int = 1, nameWordsPerSlot: Int = 2, bytesPerSlot: Int = 128
) -> UnsafeMutablePointer<ChannelCaptureSpace> {
  let geometry = ChannelCaptureGeometry(
    slots: slots, nameWordsPerSlot: nameWordsPerSlot, bytesPerSlot: bytesPerSlot)!
  let names = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: geometry.nameWords)
  let bytes = UnsafeMutableRawBufferPointer.allocate(byteCount: geometry.byteCount, alignment: 8)
  let leases = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: geometry.slots)
  let space = UnsafeMutablePointer<ChannelCaptureSpace>.allocate(capacity: 1)
  space.initialize(to: ChannelCaptureSpace(
    geometry: geometry, names: names, bytes: bytes, leases: leases)!)
  return space
}

/// Allocate one output-window directory and matching pin-record directory.
/// The window comes from the harness because its mapping callbacks make the
/// kernel window positions byte-identical aliases of backing object frames.
private func makeOutputSpaces(
  harness: OutputPinningHarness,
  byteCapacityPerSlot: Int = 2 * outputPinPageBytes,
  nameCapacityPerSlot: Int = 16
) -> (
  output: UnsafeMutablePointer<ChannelOutputSpace>,
  pins: UnsafeMutablePointer<LargeChannelOutputPinningSpace>
) {
  let geometry = ChannelOutputGeometry(
    slots: 1, frameBytes: outputPinPageBytes,
    byteCapacityPerSlot: byteCapacityPerSlot,
    nameCapacityPerSlot: nameCapacityPerSlot)!
  let frames = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: geometry.frameWords)
  let leases = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: geometry.slots)
  let output = UnsafeMutablePointer<ChannelOutputSpace>.allocate(capacity: 1)
  output.initialize(to: ChannelOutputSpace(
    geometry: geometry, windows: harness.window, frames: frames, leases: leases)!)
  let records = UnsafeMutableBufferPointer<LargeChannelOutputPinFrame>.allocate(
    capacity: geometry.byteFramesPerSlot + geometry.nameFramesPerSlot)
  let pins = UnsafeMutablePointer<LargeChannelOutputPinningSpace>.allocate(capacity: 1)
  pins.initialize(to: LargeChannelOutputPinningSpace(frames: records, geometry: geometry)!)
  return (output, pins)
}

private func harnessMemory(_ harness: OutputPinningHarness) -> HarnessOutputMemory {
  HarnessOutputMemory(
    memory: UnsafePointer(harness.composition), addressSpace: UnsafePointer(harness.addressSpace))
}

final class RingPollingMemoryTests: XCTestCase {

  func testMappedCopyReadsAcrossMemoryObjectMappingBoundaries() {
    let harness = OutputPinningHarness()
    let object = harness.makeObject()
    let logicalBytes = 2 * outputPinPageBytes
    var backing = [UInt8](repeating: 0, count: logicalBytes)
    for index in backing.indices { backing[index] = UInt8((index * 7 + 3) & 0xff) }
    backing.withUnsafeBytes { bytes in
      XCTAssertTrue(harness.memory.writeObject(object, offset: 0, from: bytes))
    }
    let userBase: UInt64 = 0x2_0000_0000
    harness.mapObjectRange(object, objectPage: 0, at: userBase, pages: 1, protection: .read)
    harness.mapObjectRange(
      object, objectPage: 1, at: userBase + UInt64(outputPinPageBytes), pages: 1,
      protection: .read)
    let copy = LargeRingChannelUserCopy(memory: harnessMemory(harness))
    let first = userBase + UInt64(outputPinPageBytes - 17)
    let taggedFirst = first | (UInt64(6) << 56)
    var received = [UInt8](repeating: 0, count: 41)

    let loaded = received.withUnsafeMutableBytes { output in
      copy.loadUserBytes(from: taggedFirst, into: output)
    }

    XCTAssertTrue(loaded)
    let logicalFirst = outputPinPageBytes - 17
    for index in received.indices {
      XCTAssertEqual(received[index], backing[logicalFirst + index], "byte \(index)")
    }
  }

  func testMappedCopyRefusesHolesAndWriteAccesses() {
    let harness = OutputPinningHarness()
    let object = harness.makeObject()
    let userBase: UInt64 = 0x2_1000_0000
    harness.map(object, at: userBase, pages: 1, protection: .read)
    let copy = LargeRingChannelUserCopy(memory: harnessMemory(harness))
    var output = [UInt8](repeating: 0, count: 8)

    XCTAssertFalse(output.withUnsafeMutableBytes { bytes in
      copy.loadUserBytes(from: userBase + UInt64(outputPinPageBytes), into: bytes)
    })
    XCTAssertFalse(copy.storeUserByte(1, to: userBase))
    XCTAssertFalse(copy.storeUserWord(1, to: userBase))
    let source = [UInt8](repeating: 1, count: 1)
    XCTAssertFalse(source.withUnsafeBytes { bytes in
      copy.storeUserBytes(bytes, to: userBase)
    })
    XCTAssertTrue(copy.loadUserBytes(
      from: userBase + UInt64(outputPinPageBytes),
      into: UnsafeMutableRawBufferPointer(start: nil, count: 0)))
  }

  func testRingMemoryCapturesAcrossMappedObjectsAndPreservesPayloadFaultOrder() {
    let harness = OutputPinningHarness()
    let object = harness.makeObject()
    var source = [UInt8](repeating: 0, count: 2 * outputPinPageBytes)
    for index in source.indices { source[index] = UInt8((index * 5 + 11) & 0xff) }
    source.withUnsafeBytes { bytes in
      XCTAssertTrue(harness.memory.writeObject(object, offset: 0, from: bytes))
    }
    let userBase: UInt64 = 0x2_2000_0000
    harness.mapObjectRange(object, objectPage: 0, at: userBase, pages: 1, protection: .read)
    harness.mapObjectRange(
      object, objectPage: 1, at: userBase + UInt64(outputPinPageBytes), pages: 1,
      protection: .read)

    let captureSpace = makeCaptureSpace()
    let spaces = makeOutputSpaces(harness: harness)
    guard var memory = LargeRingChannelMemory(
      memory: harnessMemory(harness), userRange: 0..<(UInt64(1) << 47),
      captureSpace: UnsafePointer(captureSpace), outputSpace: UnsafePointer(spaces.output),
      pinSpace: UnsafePointer(spaces.pins), inputSlot: 0, outputSlot: 0,
      frameBase: OutputPinningHarness.frameBase, mapping: harness.mapping)
    else {
      XCTFail("ring memory refused valid fixed geometry")
      return
    }

    let nameAddress = userBase + UInt64(outputPinPageBytes - 8)
    let byteAddress = userBase + UInt64(outputPinPageBytes - 6)
    var capturedNames: [UInt64] = []
    var capturedBytes: [UInt8]?
    let answer = memory.withCaptured(
      names: nameAddress..<(nameAddress + 16), bytes: byteAddress..<(byteAddress + 18)
    ) { names, bytes in
      capturedNames = Array(names)
      capturedBytes = bytes.map { Array($0) }
      return CallResult(first: 33)
    }

    XCTAssertEqual(answer?.first, 33)
    let wordFirst = outputPinPageBytes - 8
    let expectedNames = (0..<2).map { word -> UInt64 in
      var value: UInt64 = 0
      for byte in 0..<8 {
        value |= UInt64(source[wordFirst + word * 8 + byte]) << UInt64(byte * 8)
      }
      return value
    }
    XCTAssertEqual(capturedNames, expectedNames)
    let byteFirst = outputPinPageBytes - 6
    XCTAssertEqual(capturedBytes, Array(source[byteFirst..<(byteFirst + 18)]))

    var sawNilPayload = false
    let faulted = memory.withCaptured(
      names: nameAddress..<(nameAddress + 16),
      bytes: (userBase + UInt64(2 * outputPinPageBytes))..<(userBase + UInt64(2 * outputPinPageBytes) + 4)
    ) { names, bytes in
      XCTAssertEqual(Array(names), expectedNames)
      sawNilPayload = bytes == nil
      return CallResult(first: 34)
    }
    XCTAssertEqual(faulted?.first, 34)
    XCTAssertTrue(sawNilPayload)
  }

  func testRingMemoryWritesThroughPinnedOutputAndNestedSlotLeasesRefuse() {
    let harness = OutputPinningHarness(windowPages: 16)
    let object = harness.makeObject()
    let userBase: UInt64 = 0x2_3000_0000
    harness.map(object, at: userBase, pages: 2)
    let captureSpace = makeCaptureSpace()
    let spaces = makeOutputSpaces(harness: harness)
    guard var memory = LargeRingChannelMemory(
      memory: harnessMemory(harness), userRange: 0..<(UInt64(1) << 47),
      captureSpace: UnsafePointer(captureSpace), outputSpace: UnsafePointer(spaces.output),
      pinSpace: UnsafePointer(spaces.pins), inputSlot: 0, outputSlot: 0,
      frameBase: OutputPinningHarness.frameBase, mapping: harness.mapping)
    else {
      XCTFail("ring memory refused valid fixed geometry")
      return
    }
    let first = userBase + UInt64(outputPinPageBytes - 13)
    var nestedOutputRan = false
    var nestedInputRan = false

    var nestedOutputMemory = memory
    let answer = memory.withWritable(
      bytes: first..<(first + 50), names: 0..<0
    ) { bytes, names in
      XCTAssertEqual(bytes.count, 50)
      XCTAssertEqual(names.count, 0)
      bytes[0] = 0x5a
      bytes[13] = 0xa5
      let nestedOutput: CallResult? = nestedOutputMemory.withWritable(
        bytes: first..<(first + 1), names: 0..<0
      ) { _, _ in
        nestedOutputRan = true
        return CallResult()
      }
      XCTAssertNil(nestedOutput)
      return CallResult(first: 44)
    }

    XCTAssertEqual(answer?.first, 44)
    XCTAssertFalse(nestedOutputRan)

    var nestedInputMemory = memory
    let inputAnswer = memory.withCaptured(names: 0..<0, bytes: nil) { _, _ in
      let nestedInput: CallResult? = nestedInputMemory.withCaptured(
        names: 0..<0, bytes: nil
      ) { _, _ in
        nestedInputRan = true
        return CallResult()
      }
      XCTAssertNil(nestedInput)
      return CallResult(first: 45)
    }

    XCTAssertEqual(inputAnswer?.first, 45)
    XCTAssertFalse(nestedInputRan)
    XCTAssertEqual(
      harness.readByte(object, offset: outputPinPageBytes - 13), 0x5a)
    XCTAssertEqual(harness.readByte(object, offset: outputPinPageBytes), 0xa5)
    XCTAssertEqual(harness.pagePinned(object, page: 0), false)
    XCTAssertEqual(harness.pagePinned(object, page: 1), false)
  }

  func testRingMemoryRefusesWrongSlotsAndPinGeometry() {
    let harness = OutputPinningHarness(windowPages: 16)
    let captureSpace = makeCaptureSpace()
    let spaces = makeOutputSpaces(harness: harness)
    XCTAssertNil(LargeRingChannelMemory(
      memory: harnessMemory(harness), userRange: 0..<(UInt64(1) << 47),
      captureSpace: UnsafePointer(captureSpace), outputSpace: UnsafePointer(spaces.output),
      pinSpace: UnsafePointer(spaces.pins), inputSlot: 1, outputSlot: 0,
      frameBase: OutputPinningHarness.frameBase, mapping: harness.mapping))
    XCTAssertNil(LargeRingChannelMemory(
      memory: harnessMemory(harness), userRange: 0..<(UInt64(1) << 47),
      captureSpace: UnsafePointer(captureSpace), outputSpace: UnsafePointer(spaces.output),
      pinSpace: UnsafePointer(spaces.pins), inputSlot: 0, outputSlot: -1,
      frameBase: OutputPinningHarness.frameBase, mapping: harness.mapping))

    let shortRecords = UnsafeMutableBufferPointer<LargeChannelOutputPinFrame>.allocate(capacity: 1)
    let shortPins = UnsafeMutablePointer<LargeChannelOutputPinningSpace>.allocate(capacity: 1)
    shortPins.initialize(to: LargeChannelOutputPinningSpace(
      frames: shortRecords, slots: 1, framesPerSlot: 1)!)
    XCTAssertNil(LargeRingChannelMemory(
      memory: harnessMemory(harness), userRange: 0..<(UInt64(1) << 47),
      captureSpace: UnsafePointer(captureSpace), outputSpace: UnsafePointer(spaces.output),
      pinSpace: UnsafePointer(shortPins), inputSlot: 0, outputSlot: 0,
      frameBase: OutputPinningHarness.frameBase, mapping: harness.mapping))
  }
}
