import XCTest
@testable import TVMMDevices

private final class FailOnceReadMemory: VirtioMemory, @unchecked Sendable {
  let memory: ByteMemory
  let failingAddress: UInt64
  let failingRead: Int
  var reads = 0

  init(memory: ByteMemory, failingAddress: UInt64, failingRead: Int = 1) {
    self.memory = memory
    self.failingAddress = failingAddress
    self.failingRead = failingRead
  }

  func readBytes(at address: UInt64, count: Int) throws -> [UInt8] {
    if address == failingAddress {
      reads += 1
      if reads == failingRead { throw VirtioMemoryError.invalidAddress }
    }
    return try memory.readBytes(at: address, count: count)
  }

  func writeBytes(at address: UInt64, bytes: [UInt8]) throws {
    try memory.writeBytes(at: address, bytes: bytes)
  }
}

final class SplitVirtqueueTests: XCTestCase {
  private let descriptorTable: UInt64 = 0x1000
  private let driverArea: UInt64 = 0x2000
  private let deviceArea: UInt64 = 0x3000

  private func layout(_ size: Int = 4) -> SplitVirtqueueLayout {
    guard let layout = SplitVirtqueueLayout(
      queueSize: size, descriptorTable: descriptorTable,
      driverArea: driverArea, deviceArea: deviceArea)
    else {
      fatalError("test layout is architectural")
    }
    return layout
  }

  private func descriptor(
    _ memory: ByteMemory, index: Int, address: UInt64, length: UInt32,
    flags: UInt16, next: UInt16 = 0, at base: UInt64? = nil
  ) throws {
    let table = base ?? descriptorTable
    try memory.writeBytes(
      at: table + UInt64(index) * 16,
      bytes: bytesLE64(address) + bytesLE32(length) + bytesLE16(flags) + bytesLE16(next))
  }

  func testPopAndCompletePublishesExactUsedRingRecord() throws {
    let memory = ByteMemory(size: 0x8000)
    let layout = layout()
    try descriptor(memory, index: 0, address: 0x4000, length: 8, flags: 1, next: 1)
    try descriptor(memory, index: 1, address: 0x5000, length: 4, flags: 2)
    try memory.writeUInt16(at: layout.availableRingAddress(0), value: 0)
    try memory.writeUInt16(at: layout.availableIndexAddress, value: 1)

    var queue = SplitVirtqueue()
    let chain = try XCTUnwrap(
      queue.pop(layout: layout, memory: memory, features: VirtioFeature.version1))
    XCTAssertEqual(chain.head, 0)
    XCTAssertEqual(chain.segments, [
      VirtioDescriptorSegment(address: 0x4000, length: 8, writable: false),
      VirtioDescriptorSegment(address: 0x5000, length: 4, writable: true),
    ])
    XCTAssertNil(try queue.pop(layout: layout, memory: memory, features: VirtioFeature.version1))

    let interrupt = try queue.complete(
      chain, bytesWritten: 4, layout: layout, memory: memory,
      features: VirtioFeature.version1)
    XCTAssertTrue(interrupt)
    XCTAssertEqual(try memory.readUInt32(at: layout.usedRingAddress(0)), 0)
    XCTAssertEqual(try memory.readUInt32(at: layout.usedRingAddress(0) + 4), 4)
    XCTAssertEqual(try memory.readUInt16(at: layout.usedIndexAddress), 1)
  }

  func testIndirectChainPreservesSegmentOrderAndReportsUse() throws {
    let memory = ByteMemory(size: 0x9000)
    let layout = layout()
    try descriptor(memory, index: 0, address: 0x6000, length: 32, flags: 4)
    try descriptor(memory, index: 0, address: 0x4000, length: 6, flags: 1, next: 1, at: 0x6000)
    try descriptor(memory, index: 1, address: 0x5000, length: 9, flags: 2, at: 0x6000)
    try memory.writeUInt16(at: layout.availableRingAddress(0), value: 0)
    try memory.writeUInt16(at: layout.availableIndexAddress, value: 1)

    var queue = SplitVirtqueue()
    let chain = try XCTUnwrap(
      queue.pop(
        layout: layout, memory: memory,
        features: VirtioFeature.version1 | VirtioFeature.ringIndirectDescriptor))
    XCTAssertTrue(chain.usedIndirectDescriptor)
    XCTAssertEqual(chain.readableBytes, 6)
    XCTAssertEqual(chain.writableBytes, 9)
    XCTAssertEqual(chain.segments.map(\.address), [0x4000, 0x5000])
  }

  func testOrdinaryDescriptorsMayPrecedeOneIndirectTable() throws {
    let memory = ByteMemory(size: 0x9000)
    let layout = layout()
    try descriptor(memory, index: 0, address: 0x4000, length: 3, flags: 1, next: 1)
    try descriptor(memory, index: 1, address: 0x6000, length: 32, flags: 4 | 2)
    try descriptor(memory, index: 0, address: 0x4100, length: 5, flags: 1, next: 1, at: 0x6000)
    try descriptor(memory, index: 1, address: 0x5000, length: 7, flags: 2, at: 0x6000)
    try memory.writeUInt16(at: layout.availableRingAddress(0), value: 0)
    try memory.writeUInt16(at: layout.availableIndexAddress, value: 1)

    var queue = SplitVirtqueue()
    let chain = try XCTUnwrap(
      queue.pop(
        layout: layout, memory: memory,
        features: VirtioFeature.version1 | VirtioFeature.ringIndirectDescriptor))
    XCTAssertTrue(chain.usedIndirectDescriptor)
    XCTAssertEqual(chain.segments.map(\.address), [0x4000, 0x4100, 0x5000])
    XCTAssertEqual(chain.readableBytes, 8)
    XCTAssertEqual(chain.writableBytes, 7)
  }

  func testIndirectEntriesFollowTheirNextFieldsRatherThanTableOrder() throws {
    let memory = ByteMemory(size: 0x9000)
    let layout = layout()
    try descriptor(memory, index: 0, address: 0x6000, length: 48, flags: 4)
    try descriptor(memory, index: 0, address: 0x4000, length: 1, flags: 1, next: 2, at: 0x6000)
    try descriptor(memory, index: 1, address: 0x4200, length: 1, flags: 2, at: 0x6000)
    try descriptor(memory, index: 2, address: 0x4100, length: 1, flags: 1, next: 1, at: 0x6000)
    try memory.writeUInt16(at: layout.availableRingAddress(0), value: 0)
    try memory.writeUInt16(at: layout.availableIndexAddress, value: 1)

    var queue = SplitVirtqueue()
    let chain = try XCTUnwrap(
      queue.pop(
        layout: layout, memory: memory,
        features: VirtioFeature.version1 | VirtioFeature.ringIndirectDescriptor))
    XCTAssertEqual(chain.segments.map(\.address), [0x4000, 0x4100, 0x4200])
  }

  func testUnnegotiatedIndirectChainIsAProtocolViolation() throws {
    let memory = ByteMemory(size: 0x9000)
    let layout = layout()
    try descriptor(memory, index: 0, address: 0x6000, length: 16, flags: 4)
    try memory.writeUInt16(at: layout.availableRingAddress(0), value: 0)
    try memory.writeUInt16(at: layout.availableIndexAddress, value: 1)

    var queue = SplitVirtqueue()
    XCTAssertThrowsError(
      try queue.pop(layout: layout, memory: memory, features: VirtioFeature.version1)
    ) { error in
      XCTAssertEqual(error as? SplitVirtqueueError, .indirectNotNegotiated)
    }
    XCTAssertTrue(queue.broken)
  }

  func testReadableAfterWritableDescriptorIsRejected() throws {
    let memory = ByteMemory(size: 0x8000)
    let layout = layout()
    try descriptor(memory, index: 0, address: 0x5000, length: 4, flags: 1 | 2, next: 1)
    try descriptor(memory, index: 1, address: 0x4000, length: 4, flags: 0)
    try memory.writeUInt16(at: layout.availableRingAddress(0), value: 0)
    try memory.writeUInt16(at: layout.availableIndexAddress, value: 1)

    var queue = SplitVirtqueue()
    XCTAssertThrowsError(
      try queue.pop(layout: layout, memory: memory, features: VirtioFeature.version1)
    ) { error in
      XCTAssertEqual(error as? SplitVirtqueueError, .descriptorDirectionInvalid)
    }
  }

  func testEventIndexUsesWrappingNeedEventComparison() throws {
    let memory = ByteMemory(size: 0x8000)
    let layout = layout()
    try descriptor(memory, index: 0, address: 0x4000, length: 1, flags: 2)
    try memory.writeUInt16(at: layout.availableRingAddress(0), value: 0)
    try memory.writeUInt16(at: layout.availableIndexAddress, value: 1)
    try memory.writeUInt16(at: layout.usedEventAddress, value: 0)

    var queue = SplitVirtqueue()
    let chain = try XCTUnwrap(
      queue.pop(layout: layout, memory: memory, features: VirtioFeature.version1))
    XCTAssertTrue(
      try queue.complete(
        chain, bytesWritten: 1, layout: layout, memory: memory,
        features: VirtioFeature.version1 | VirtioFeature.ringEventIndex))

    // Once the driver's event index has caught up with the published used
    // index, publishing only the same index again is not a new event.
    XCTAssertFalse(virtioNeedEvent(event: 1, new: 1, old: 0))
    XCTAssertTrue(virtioNeedEvent(event: 0, new: 1, old: 0))
    XCTAssertFalse(virtioNeedEvent(event: 0, new: 0, old: 0xffff))
  }

  func testInterruptEvidenceFailureLeavesCompletionUnpublished() throws {
    let bytes = ByteMemory(size: 0x8000)
    let layout = layout()
    let memory = FailOnceReadMemory(memory: bytes, failingAddress: layout.usedEventAddress)
    try descriptor(bytes, index: 0, address: 0x4000, length: 1, flags: 2)
    try bytes.writeUInt16(at: layout.availableRingAddress(0), value: 0)
    try bytes.writeUInt16(at: layout.availableIndexAddress, value: 1)

    var queue = SplitVirtqueue()
    let chain = try XCTUnwrap(
      queue.pop(layout: layout, memory: memory, features: VirtioFeature.version1))
    XCTAssertThrowsError(
      try queue.complete(
        chain, bytesWritten: 1, layout: layout, memory: memory,
        features: VirtioFeature.version1 | VirtioFeature.ringEventIndex))
    XCTAssertEqual(try bytes.readUInt16(at: layout.usedIndexAddress), 0)
    XCTAssertEqual(try bytes.readUInt64(at: layout.usedRingAddress(0)), 0)
    XCTAssertEqual(queue.nextUsedIndex, 0)

    XCTAssertTrue(
      try queue.complete(
        chain, bytesWritten: 1, layout: layout, memory: memory,
        features: VirtioFeature.version1 | VirtioFeature.ringEventIndex))
    XCTAssertEqual(try bytes.readUInt16(at: layout.usedIndexAddress), 1)
    XCTAssertEqual(try bytes.readUInt32(at: layout.usedRingAddress(0)), 0)
    XCTAssertEqual(try bytes.readUInt32(at: layout.usedRingAddress(0) + 4), 1)
  }

  func testPostPublicationInterruptEvidenceFailureAnswersInterrupt() throws {
    let bytes = ByteMemory(size: 0x8000)
    let layout = layout()
    let memory = FailOnceReadMemory(
      memory: bytes, failingAddress: layout.usedEventAddress, failingRead: 2)
    try descriptor(bytes, index: 0, address: 0x4000, length: 1, flags: 2)
    try bytes.writeUInt16(at: layout.availableRingAddress(0), value: 0)
    try bytes.writeUInt16(at: layout.availableIndexAddress, value: 1)

    var queue = SplitVirtqueue()
    let chain = try XCTUnwrap(
      queue.pop(layout: layout, memory: memory, features: VirtioFeature.version1))
    XCTAssertTrue(
      try queue.complete(
        chain, bytesWritten: 1, layout: layout, memory: memory,
        features: VirtioFeature.version1 | VirtioFeature.ringEventIndex))
    XCTAssertEqual(try bytes.readUInt16(at: layout.usedIndexAddress), 1)
    XCTAssertEqual(queue.nextUsedIndex, 1)
  }

  func testAvailableRingCannotAdvanceByMoreThanQueueSize() throws {
    let memory = ByteMemory(size: 0x8000)
    let layout = layout(4)
    try memory.writeUInt16(at: layout.availableIndexAddress, value: 5)
    var queue = SplitVirtqueue()
    XCTAssertThrowsError(
      try queue.pop(layout: layout, memory: memory, features: VirtioFeature.version1)
    ) { error in
      XCTAssertEqual(error as? SplitVirtqueueError, .availableIndexExceedsQueue)
    }
  }
}
