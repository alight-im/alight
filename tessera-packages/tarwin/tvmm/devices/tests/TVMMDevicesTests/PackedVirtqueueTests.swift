import XCTest
@testable import TVMMDevices

private final class RecordingPackedMemory: VirtioMemory, @unchecked Sendable {
  let memory: ByteMemory
  private(set) var writes: [UInt64] = []

  init(memory: ByteMemory) { self.memory = memory }

  func readBytes(at address: UInt64, count: Int) throws -> [UInt8] {
    try memory.readBytes(at: address, count: count)
  }

  func writeBytes(at address: UInt64, bytes: [UInt8]) throws {
    writes.append(address)
    try memory.writeBytes(at: address, bytes: bytes)
  }
}

private final class FailOncePackedMemory: VirtioMemory, @unchecked Sendable {
  let memory: ByteMemory
  let failingAddress: UInt64
  var failed = false

  init(memory: ByteMemory, failingAddress: UInt64) {
    self.memory = memory
    self.failingAddress = failingAddress
  }

  func readBytes(at address: UInt64, count: Int) throws -> [UInt8] {
    if !failed, address == failingAddress {
      failed = true
      throw VirtioMemoryError.invalidAddress
    }
    return try memory.readBytes(at: address, count: count)
  }

  func writeBytes(at address: UInt64, bytes: [UInt8]) throws {
    try memory.writeBytes(at: address, bytes: bytes)
  }
}

final class PackedVirtqueueTests: XCTestCase {
  private let descriptorRing: UInt64 = 0x1000
  private let driverArea: UInt64 = 0x4000
  private let deviceArea: UInt64 = 0x5000
  private let avail = VirtioPackedDescriptorFlag.available
  private let used = VirtioPackedDescriptorFlag.used
  private let next = VirtioPackedDescriptorFlag.next
  private let write = VirtioPackedDescriptorFlag.write
  private let indirect = VirtioPackedDescriptorFlag.indirect

  private func layout(_ size: Int = 3) -> PackedVirtqueueLayout {
    guard let layout = PackedVirtqueueLayout(
      queueSize: size, descriptorRing: descriptorRing,
      driverArea: driverArea, deviceArea: deviceArea)
    else {
      fatalError("test layout is architectural")
    }
    return layout
  }

  private func descriptor(
    _ memory: ByteMemory, index: Int, address: UInt64, length: UInt32,
    id: UInt16, flags: UInt16, at base: UInt64? = nil
  ) throws {
    let ring = base ?? descriptorRing
    try memory.writeBytes(
      at: ring + UInt64(index) * 16,
      bytes: bytesLE64(address) + bytesLE32(length) + bytesLE16(id) + bytesLE16(flags))
  }

  func testLayoutAcceptsNonPowerOfTwoSizeAndValidatesArchitecture() {
    XCTAssertNotNil(PackedVirtqueueLayout(
      queueSize: 3, descriptorRing: 0x1000, driverArea: 0x4000, deviceArea: 0x5000))
    XCTAssertNil(PackedVirtqueueLayout(
      queueSize: 0, descriptorRing: 0x1000, driverArea: 0x4000, deviceArea: 0x5000))
    XCTAssertNil(PackedVirtqueueLayout(
      queueSize: 32_769, descriptorRing: 0x1000, driverArea: 0x4000, deviceArea: 0x5000))
    XCTAssertNil(PackedVirtqueueLayout(
      queueSize: 3, descriptorRing: 0x1008, driverArea: 0x4000, deviceArea: 0x5000))
    XCTAssertNil(PackedVirtqueueLayout(
      queueSize: 3, descriptorRing: 0x1000, driverArea: 0x4002, deviceArea: 0x5000))
    XCTAssertNil(PackedVirtqueueLayout(
      queueSize: 3, descriptorRing: 0x1000, driverArea: 0x4000, deviceArea: 0x5002))
  }

  func testPopAndCompletePublishesSingleUsedDescriptor() throws {
    let memory = ByteMemory(size: 0x8000)
    let layout = layout()
    try descriptor(
      memory, index: 0, address: 0x6000, length: 8, id: 0, flags: avail | next)
    try descriptor(
      memory, index: 1, address: 0x6100, length: 4, id: 0x42, flags: avail | write)

    var queue = PackedVirtqueue()
    let chain = try XCTUnwrap(
      queue.pop(layout: layout, memory: memory, features: VirtioFeature.ringPacked))
    XCTAssertEqual(chain.bufferID, 0x42)
    XCTAssertEqual(chain.ringIndex, 0)
    XCTAssertEqual(chain.ringDescriptorCount, 2)
    XCTAssertTrue(chain.wrapCounter)
    XCTAssertFalse(chain.usedIndirectDescriptor)
    XCTAssertEqual(chain.segments, [
      VirtioDescriptorSegment(address: 0x6000, length: 8, writable: false),
      VirtioDescriptorSegment(address: 0x6100, length: 4, writable: true),
    ])
    XCTAssertEqual(queue.nextAvailableIndex, 2)
    XCTAssertTrue(queue.availableWrapCounter)
    XCTAssertNil(try queue.pop(layout: layout, memory: memory, features: VirtioFeature.ringPacked))

    XCTAssertTrue(
      try queue.complete(
        chain, bytesWritten: 4, layout: layout, memory: memory,
        features: VirtioFeature.ringPacked))
    XCTAssertEqual(try memory.readUInt64(at: layout.descriptorAddress(0)), 0)
    XCTAssertEqual(try memory.readUInt32(at: layout.descriptorAddress(0) + 8), 4)
    XCTAssertEqual(try memory.readUInt16(at: layout.descriptorAddress(0) + 12), 0x42)
    XCTAssertEqual(
      try memory.readUInt16(at: layout.descriptorAddress(0) + 14),
      avail | used | write)
  }

  func testCompleteAllWritesLaterGroupDescriptorsBeforeFirst() throws {
    let byteMemory = ByteMemory(size: 0x8000)
    let memory = RecordingPackedMemory(memory: byteMemory)
    let layout = layout()
    try descriptor(
      byteMemory, index: 0, address: 0x6000, length: 4, id: 0x10,
      flags: avail | write)
    try descriptor(
      byteMemory, index: 1, address: 0x6100, length: 4, id: 0x20,
      flags: avail | write)

    var queue = PackedVirtqueue()
    let first = try XCTUnwrap(
      queue.pop(layout: layout, memory: memory, features: VirtioFeature.ringPacked))
    let second = try XCTUnwrap(
      queue.pop(layout: layout, memory: memory, features: VirtioFeature.ringPacked))

    XCTAssertTrue(
      try queue.completeAll(
        [(chain: first, bytesWritten: 4), (chain: second, bytesWritten: 2)],
        layout: layout, memory: memory, features: VirtioFeature.ringPacked))
    XCTAssertEqual(memory.writes, [layout.descriptorAddress(1), layout.descriptorAddress(0)])
    XCTAssertEqual(try byteMemory.readUInt32(at: layout.descriptorAddress(0) + 8), 4)
    XCTAssertEqual(try byteMemory.readUInt32(at: layout.descriptorAddress(1) + 8), 2)
    XCTAssertEqual(try byteMemory.readUInt16(at: layout.descriptorAddress(0) + 12), 0x10)
    XCTAssertEqual(try byteMemory.readUInt16(at: layout.descriptorAddress(1) + 12), 0x20)
    XCTAssertEqual(
      try byteMemory.readUInt16(at: layout.descriptorAddress(0) + 14),
      avail | used | write)
    XCTAssertEqual(
      try byteMemory.readUInt16(at: layout.descriptorAddress(1) + 14),
      avail | used | write)
  }

  func testUnpolarizedEntryIsNotNewWork() throws {
    let memory = ByteMemory(size: 0x8000)
    var queue = PackedVirtqueue()
    XCTAssertNil(
      try queue.pop(layout: layout(), memory: memory, features: VirtioFeature.ringPacked))
    XCTAssertFalse(queue.broken)
    XCTAssertEqual(queue.nextAvailableIndex, 0)
  }

  func testWrapCounterTogglesAtRingEndAndSecondPassPolarityIsExact() throws {
    let memory = ByteMemory(size: 0x8000)
    let layout = layout(2)
    try descriptor(
      memory, index: 0, address: 0x6000, length: 1, id: 0, flags: avail | next)
    try descriptor(
      memory, index: 1, address: 0x6100, length: 1, id: 1, flags: avail | write)

    var queue = PackedVirtqueue()
    let first = try XCTUnwrap(
      queue.pop(layout: layout, memory: memory, features: VirtioFeature.ringPacked))
    XCTAssertEqual(queue.nextAvailableIndex, 0)
    XCTAssertFalse(queue.availableWrapCounter)
    XCTAssertTrue(
      try queue.complete(
        first, bytesWritten: 1, layout: layout, memory: memory,
        features: VirtioFeature.ringPacked))

    // In the second pass AVAIL is clear and USED is set. A zero-written
    // completion therefore has neither pass bit set and no WRITE bit.
    try descriptor(
      memory, index: 0, address: 0x6200, length: 2, id: 0x99,
      flags: used | write)
    let second = try XCTUnwrap(
      queue.pop(layout: layout, memory: memory, features: VirtioFeature.ringPacked))
    XCTAssertFalse(second.wrapCounter)
    XCTAssertEqual(queue.nextAvailableIndex, 1)
    XCTAssertFalse(queue.availableWrapCounter)
    XCTAssertTrue(
      try queue.complete(
        second, bytesWritten: 0, layout: layout, memory: memory,
        features: VirtioFeature.ringPacked))
    XCTAssertEqual(try memory.readUInt32(at: layout.descriptorAddress(0) + 8), 0)
    XCTAssertEqual(try memory.readUInt16(at: layout.descriptorAddress(0) + 14), 0)
  }


  func testChainCrossingRingEndChangesPolarityInsideChain() throws {
    let memory = ByteMemory(size: 0x8000)
    let layout = layout(3)
    try descriptor(
      memory, index: 1, address: 0x6000, length: 1, id: 0, flags: avail | next)
    try descriptor(
      memory, index: 2, address: 0x6100, length: 1, id: 0, flags: avail | next)
    try descriptor(
      memory, index: 0, address: 0x6200, length: 1, id: 0x55,
      flags: used | write)

    var queue = PackedVirtqueue(nextAvailableIndex: 1, availableWrapCounter: true)
    let chain = try XCTUnwrap(
      queue.pop(layout: layout, memory: memory, features: VirtioFeature.ringPacked))
    XCTAssertEqual(chain.ringIndex, 1)
    XCTAssertEqual(chain.ringDescriptorCount, 3)
    XCTAssertEqual(chain.bufferID, 0x55)
    XCTAssertEqual(chain.segments.map(\.address), [0x6000, 0x6100, 0x6200])
    XCTAssertEqual(queue.nextAvailableIndex, 1)
    XCTAssertFalse(queue.availableWrapCounter)

    XCTAssertTrue(
      try queue.complete(
        chain, bytesWritten: 1, layout: layout, memory: memory,
        features: VirtioFeature.ringPacked))
    XCTAssertEqual(
      try memory.readUInt16(at: layout.descriptorAddress(1) + 14),
      avail | used | write)
  }

  func testIndirectTableIsPositionalAndControlledByOneRingEntry() throws {
    let memory = ByteMemory(size: 0x9000)
    let layout = layout()
    try descriptor(
      memory, index: 0, address: 0x6000, length: 32, id: 0x77,
      flags: avail | indirect)
    try descriptor(
      memory, index: 0, address: 0x6100, length: 5, id: 0xffff, flags: 0, at: 0x6000)
    try descriptor(
      memory, index: 1, address: 0x6200, length: 7, id: 0xffff,
      flags: write, at: 0x6000)

    var queue = PackedVirtqueue()
    let chain = try XCTUnwrap(
      queue.pop(
        layout: layout, memory: memory,
        features: VirtioFeature.ringPacked | VirtioFeature.ringIndirectDescriptor))
    XCTAssertTrue(chain.usedIndirectDescriptor)
    XCTAssertEqual(chain.ringDescriptorCount, 1)
    XCTAssertEqual(chain.bufferID, 0x77)
    XCTAssertEqual(chain.readableBytes, 5)
    XCTAssertEqual(chain.writableBytes, 7)
    XCTAssertEqual(chain.segments.map(\.address), [0x6100, 0x6200])
  }

  func testUnnegotiatedIndirectIsProtocolViolation() throws {
    let memory = ByteMemory(size: 0x9000)
    try descriptor(
      memory, index: 0, address: 0x6000, length: 16, id: 1,
      flags: avail | indirect)
    var queue = PackedVirtqueue()
    XCTAssertThrowsError(
      try queue.pop(layout: layout(), memory: memory, features: VirtioFeature.ringPacked)
    ) { error in
      XCTAssertEqual(error as? PackedVirtqueueError, .indirectNotNegotiated)
    }
    XCTAssertTrue(queue.broken)
    XCTAssertThrowsError(
      try queue.pop(layout: layout(), memory: memory, features: VirtioFeature.ringPacked)
    ) { error in
      XCTAssertEqual(error as? PackedVirtqueueError, .queueBroken)
    }
  }

  func testReadableAfterWritableDescriptorIsRejected() throws {
    let memory = ByteMemory(size: 0x8000)
    try descriptor(
      memory, index: 0, address: 0x6000, length: 1, id: 0,
      flags: avail | write | next)
    try descriptor(
      memory, index: 1, address: 0x6100, length: 1, id: 1, flags: avail)
    var queue = PackedVirtqueue()
    XCTAssertThrowsError(
      try queue.pop(layout: layout(), memory: memory, features: VirtioFeature.ringPacked)
    ) { error in
      XCTAssertEqual(error as? PackedVirtqueueError, .descriptorDirectionInvalid)
    }
    XCTAssertTrue(queue.broken)
  }

  func testTruncatedChainIsRejectedWithoutConsumingInput() throws {
    let memory = ByteMemory(size: 0x8000)
    try descriptor(
      memory, index: 0, address: 0x6000, length: 1, id: 0, flags: avail | next)
    var queue = PackedVirtqueue()
    XCTAssertThrowsError(
      try queue.pop(layout: layout(), memory: memory, features: VirtioFeature.ringPacked)
    ) { error in
      XCTAssertEqual(error as? PackedVirtqueueError, .chainTruncated)
    }
    XCTAssertTrue(queue.broken)
    XCTAssertEqual(queue.nextAvailableIndex, 0)
  }

  func testReservedAndMixedMainRingFlagsAreRejected() throws {
    let memory = ByteMemory(size: 0x8000)
    try descriptor(
      memory, index: 0, address: 0x6000, length: 1, id: 0,
      flags: avail | 0x20)
    var queue = PackedVirtqueue()
    XCTAssertThrowsError(
      try queue.pop(layout: layout(), memory: memory, features: VirtioFeature.ringPacked)
    ) { error in
      XCTAssertEqual(error as? PackedVirtqueueError, .descriptorFlagsInvalid)
    }
  }


  func testPackedIndirectEntryReservedFlagsAndIDsAreIgnored() throws {
    let memory = ByteMemory(size: 0x9000)
    let layout = layout()
    try descriptor(
      memory, index: 0, address: 0x6000, length: 32, id: 0x77,
      flags: avail | indirect)
    try descriptor(
      memory, index: 0, address: 0x6100, length: 5, id: 0xaaaa,
      flags: next | indirect, at: 0x6000)
    try descriptor(
      memory, index: 1, address: 0x6200, length: 7, id: 0xbbbb,
      flags: write | next | indirect, at: 0x6000)

    var queue = PackedVirtqueue()
    let chain = try XCTUnwrap(
      queue.pop(
        layout: layout, memory: memory,
        features: VirtioFeature.ringPacked | VirtioFeature.ringIndirectDescriptor))
    XCTAssertEqual(chain.bufferID, 0x77)
    XCTAssertEqual(chain.segments, [
      VirtioDescriptorSegment(address: 0x6100, length: 5, writable: false),
      VirtioDescriptorSegment(address: 0x6200, length: 7, writable: true),
    ])
  }

  func testMalformedIndirectTableShapeIsRejected() throws {
    let memory = ByteMemory(size: 0x9000)
    try descriptor(
      memory, index: 0, address: 0x6000, length: 17, id: 1,
      flags: avail | indirect)
    var queue = PackedVirtqueue()
    XCTAssertThrowsError(
      try queue.pop(
        layout: layout(), memory: memory,
        features: VirtioFeature.ringPacked | VirtioFeature.ringIndirectDescriptor)
    ) { error in
      XCTAssertEqual(error as? PackedVirtqueueError, .indirectDescriptorInvalid)
    }
  }

  func testResetClearsBrokenStateAndInputPosition() throws {
    let memory = ByteMemory(size: 0x8000)
    try descriptor(
      memory, index: 0, address: 0x6000, length: 1, id: 0, flags: avail | next)
    var queue = PackedVirtqueue()
    XCTAssertThrowsError(
      try queue.pop(layout: layout(), memory: memory, features: VirtioFeature.ringPacked))
    XCTAssertTrue(queue.broken)

    queue.reset()
    XCTAssertFalse(queue.broken)
    XCTAssertEqual(queue.nextAvailableIndex, 0)
    XCTAssertTrue(queue.availableWrapCounter)
  }

  func testInvalidCompletionMetadataDoesNotPublish() throws {
    let memory = ByteMemory(size: 0x8000)
    let layout = layout()
    try descriptor(
      memory, index: 0, address: 0x6000, length: 1, id: 1, flags: avail | write)
    var queue = PackedVirtqueue()
    let chain = PackedVirtqueueChain(
      bufferID: 1, ringIndex: 3, ringDescriptorCount: 1, wrapCounter: true,
      segments: [], usedIndirectDescriptor: false)
    XCTAssertThrowsError(
      try queue.complete(
        chain, bytesWritten: 0, layout: layout, memory: memory,
        features: VirtioFeature.ringPacked)
    ) { error in
      XCTAssertEqual(error as? PackedVirtqueueError, .completionInvalid)
    }
    XCTAssertEqual(try memory.readUInt64(at: layout.descriptorAddress(0)), 0x6000)

    let validChain = try XCTUnwrap(
      queue.pop(layout: layout, memory: memory, features: VirtioFeature.ringPacked))
    XCTAssertThrowsError(
      try queue.complete(
        validChain, bytesWritten: UInt64(UInt32.max) + 1, layout: layout,
        memory: memory, features: VirtioFeature.ringPacked)
    ) { error in
      XCTAssertEqual(error as? PackedVirtqueueError, .usedLengthTooLarge)
    }
    XCTAssertEqual(try memory.readUInt64(at: layout.descriptorAddress(0)), 0x6000)
  }

  func testDescriptorEventSuppressionMatchesOffsetAndWrap() throws {
    let memory = ByteMemory(size: 0x8000)
    let layout = layout()
    try descriptor(
      memory, index: 1, address: 0x6000, length: 1, id: 0x33, flags: avail | write)
    var queue = PackedVirtqueue(nextAvailableIndex: 1, availableWrapCounter: true)
    let chain = try XCTUnwrap(
      queue.pop(layout: layout, memory: memory, features: VirtioFeature.ringPacked))

    try memory.writeBytes(
      at: layout.driverArea,
      bytes: PackedVirtqueue.eventSuppressionBytes(
        offset: 1, wrap: true, flags: VirtioPackedEventFlag.descriptor))
    XCTAssertTrue(
      try queue.complete(
        chain, bytesWritten: 1, layout: layout, memory: memory,
        features: VirtioFeature.ringPacked | VirtioFeature.ringEventIndex))

    try memory.writeBytes(
      at: layout.driverArea,
      bytes: PackedVirtqueue.eventSuppressionBytes(
        offset: 2, wrap: true, flags: VirtioPackedEventFlag.descriptor))
    XCTAssertFalse(
      try queue.interruptNeeded(
        for: chain, layout: layout, memory: memory,
        features: VirtioFeature.ringPacked | VirtioFeature.ringEventIndex))

    try memory.writeBytes(
      at: layout.driverArea,
      bytes: PackedVirtqueue.eventSuppressionBytes(
        offset: 1, wrap: false, flags: VirtioPackedEventFlag.descriptor))
    XCTAssertFalse(
      try queue.interruptNeeded(
        for: chain, layout: layout, memory: memory,
        features: VirtioFeature.ringPacked | VirtioFeature.ringEventIndex))
  }

  func testGroupedInterruptEvidenceIsTheExactUnionOfPositions() throws {
    let memory = ByteMemory(size: 0x8000)
    let layout = layout()
    let queue = PackedVirtqueue()
    let positions = [
      (position: 1, wrap: true),
      (position: 2, wrap: true),
    ]
    try memory.writeBytes(
      at: layout.driverArea,
      bytes: PackedVirtqueue.eventSuppressionBytes(
        offset: 1, wrap: true, flags: VirtioPackedEventFlag.descriptor))
    XCTAssertTrue(
      try queue.interruptNeeded(
        forAny: positions, layout: layout, memory: memory,
        features: VirtioFeature.ringPacked | VirtioFeature.ringEventIndex))
    try memory.writeBytes(
      at: layout.driverArea,
      bytes: PackedVirtqueue.eventSuppressionBytes(
        offset: 2, wrap: false, flags: VirtioPackedEventFlag.descriptor))
    XCTAssertFalse(
      try queue.interruptNeeded(
        forAny: positions, layout: layout, memory: memory,
        features: VirtioFeature.ringPacked | VirtioFeature.ringEventIndex))
  }

  func testEnableAndDisableEventSuppressionAreExact() throws {
    let memory = ByteMemory(size: 0x8000)
    let layout = layout()
    try descriptor(
      memory, index: 0, address: 0x6000, length: 1, id: 1, flags: avail | write)
    var queue = PackedVirtqueue()
    let chain = try XCTUnwrap(
      queue.pop(layout: layout, memory: memory, features: VirtioFeature.ringPacked))

    try memory.writeBytes(
      at: layout.driverArea,
      bytes: PackedVirtqueue.eventSuppressionBytes(
        offset: 0, wrap: false, flags: VirtioPackedEventFlag.disable))
    XCTAssertFalse(
      try queue.complete(
        chain, bytesWritten: 1, layout: layout, memory: memory,
        features: VirtioFeature.ringPacked))

    try memory.writeBytes(
      at: layout.driverArea,
      bytes: PackedVirtqueue.eventSuppressionBytes(
        offset: 0, wrap: false, flags: VirtioPackedEventFlag.enable))
    XCTAssertTrue(
      try queue.interruptNeeded(
        for: chain, layout: layout, memory: memory,
        features: VirtioFeature.ringPacked))

    try memory.writeBytes(
      at: layout.deviceArea,
      bytes: PackedVirtqueue.eventSuppressionBytes(
        offset: 0, wrap: true, flags: VirtioPackedEventFlag.descriptor))
    XCTAssertTrue(
      try queue.driverNotificationNeeded(
        for: chain, layout: layout, memory: memory,
        features: VirtioFeature.ringPacked | VirtioFeature.ringEventIndex))
  }


  func testIndirectTableLongerThanQueueIsRejected() throws {
    let memory = ByteMemory(size: 0x9000)
    let layout = layout(2)
    try descriptor(
      memory, index: 0, address: 0x6000, length: 48, id: 1,
      flags: avail | indirect)
    var queue = PackedVirtqueue()
    XCTAssertThrowsError(
      try queue.pop(
        layout: layout, memory: memory,
        features: VirtioFeature.ringPacked | VirtioFeature.ringIndirectDescriptor)
    ) { error in
      XCTAssertEqual(error as? PackedVirtqueueError, .descriptorChainTooLong)
    }
  }

  func testUnterminatedFullRingDirectChainIsRejected() throws {
    let memory = ByteMemory(size: 0x8000)
    let layout = layout(2)
    try descriptor(
      memory, index: 0, address: 0x6000, length: 1, id: 0, flags: avail | next)
    try descriptor(
      memory, index: 1, address: 0x6100, length: 1, id: 1,
      flags: avail | next)
    var queue = PackedVirtqueue()
    XCTAssertThrowsError(
      try queue.pop(layout: layout, memory: memory, features: VirtioFeature.ringPacked)
    ) { error in
      XCTAssertEqual(error as? PackedVirtqueueError, .descriptorChainTooLong)
    }
  }

  func testInterruptEvidenceFailureLeavesCompletionUnpublished() throws {
    let bytes = ByteMemory(size: 0x8000)
    let layout = layout()
    let memory = FailOncePackedMemory(memory: bytes, failingAddress: layout.driverArea)
    try descriptor(
      bytes, index: 0, address: 0x6000, length: 1, id: 0x44, flags: avail | write)

    var queue = PackedVirtqueue()
    let chain = try XCTUnwrap(
      queue.pop(layout: layout, memory: memory, features: VirtioFeature.ringPacked))
    XCTAssertThrowsError(
      try queue.complete(
        chain, bytesWritten: 1, layout: layout, memory: memory,
        features: VirtioFeature.ringPacked))
    XCTAssertEqual(try bytes.readUInt64(at: layout.descriptorAddress(0)), 0x6000)

    XCTAssertTrue(
      try queue.complete(
        chain, bytesWritten: 1, layout: layout, memory: memory,
        features: VirtioFeature.ringPacked))
    XCTAssertEqual(try bytes.readUInt16(at: layout.descriptorAddress(0) + 12), 0x44)
    XCTAssertEqual(
      try bytes.readUInt16(at: layout.descriptorAddress(0) + 14), avail | used | write)
  }

  func testPackedChainDataMovementUsesExactlyTheWritableSegmentStream() throws {
    let memory = ByteMemory(size: 0x8000)
    try memory.writeBytes(at: 0x5000, bytes: [10, 11, 12])
    let chain = PackedVirtqueueChain(
      bufferID: 7, ringIndex: 0, ringDescriptorCount: 1, wrapCounter: true,
      segments: [
        VirtioDescriptorSegment(address: 0x5000, length: 3, writable: false),
        VirtioDescriptorSegment(address: 0x6000, length: 4, writable: true),
        VirtioDescriptorSegment(address: 0x7000, length: 5, writable: true),
      ], usedIndirectDescriptor: false)

    XCTAssertEqual(try gatherReadableBytes(chain, memory: memory), [10, 11, 12])
    try scatterWritableBytes([1, 2, 3, 4, 5, 6], into: chain, memory: memory)
    XCTAssertEqual(try memory.readBytes(at: 0x6000, count: 4), [1, 2, 3, 4])
    XCTAssertEqual(try memory.readBytes(at: 0x7000, count: 5), [5, 6, 0, 0, 0])

    try writeWritableBytes([8, 9, 10], at: 3, into: chain, memory: memory)
    XCTAssertEqual(try memory.readBytes(at: 0x6000, count: 4), [1, 2, 3, 8])
    XCTAssertEqual(try memory.readBytes(at: 0x7000, count: 5), [9, 10, 0, 0, 0])
  }

  func testPackedChainOversizeWriteFailsBeforeChangingAnyByte() throws {
    let memory = ByteMemory(size: 0x8000)
    let chain = PackedVirtqueueChain(
      bufferID: 7, ringIndex: 0, ringDescriptorCount: 1, wrapCounter: true,
      segments: [
        VirtioDescriptorSegment(address: 0x6000, length: 2, writable: true),
        VirtioDescriptorSegment(address: 0x7000, length: 2, writable: true),
      ], usedIndirectDescriptor: false)

    XCTAssertThrowsError(
      try writeWritableBytes([1, 2, 3, 4, 5], at: 0, into: chain, memory: memory)
    ) { error in
      XCTAssertEqual(error as? VirtioChainDataError, .writeLengthExceedsWritableBuffers)
    }
    XCTAssertEqual(try memory.readBytes(at: 0x6000, count: 2), [0, 0])
    XCTAssertEqual(try memory.readBytes(at: 0x7000, count: 2), [0, 0])
  }
}
