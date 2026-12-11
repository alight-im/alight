import XCTest
@testable import TVMMDevices

private final class InputBackend: VirtioInputBackend, @unchecked Sendable {
  var accepts = true
  var attempts: [[VirtioInputEvent]] = []

  func acceptInputStatusEvents(_ events: [VirtioInputEvent]) -> Bool {
    attempts.append(events)
    return accepts
  }
}

private final class FailOnceWriteMemory: VirtioMemory, @unchecked Sendable {
  let memory: ByteMemory
  let failingAddress: UInt64
  var fails = true

  init(memory: ByteMemory, failingAddress: UInt64) {
    self.memory = memory
    self.failingAddress = failingAddress
  }

  func readBytes(at address: UInt64, count: Int) throws -> [UInt8] {
    try memory.readBytes(at: address, count: count)
  }

  func writeBytes(at address: UInt64, bytes: [UInt8]) throws {
    if fails, address == failingAddress {
      fails = false
      throw VirtioMemoryError.invalidAddress
    }
    try memory.writeBytes(at: address, bytes: bytes)
  }
}

final class InputTests: XCTestCase {
  private func layout() -> SplitVirtqueueLayout {
    guard let layout = SplitVirtqueueLayout(
      queueSize: 4, descriptorTable: 0x1000, driverArea: 0x2000, deviceArea: 0x3000)
    else { fatalError("test layout is architectural") }
    return layout
  }

  private func descriptor(
    _ memory: ByteMemory, index: Int, address: UInt64, length: UInt32,
    flags: UInt16, next: UInt16 = 0
  ) throws {
    try memory.writeBytes(
      at: 0x1000 + UInt64(index) * 16,
      bytes: bytesLE64(address) + bytesLE32(length) + bytesLE16(flags) + bytesLE16(next))
  }

  private func publish(_ memory: ByteMemory, layout: SplitVirtqueueLayout, heads: [UInt16]) throws {
    for (index, head) in heads.enumerated() {
      try memory.writeUInt16(at: layout.availableRingAddress(index), value: head)
    }
    try memory.writeUInt16(at: layout.availableIndexAddress, value: UInt16(heads.count))
  }

  private func packedLayout() -> PackedVirtqueueLayout {
    guard let layout = PackedVirtqueueLayout(
      queueSize: 4, descriptorRing: 0x1000, driverArea: 0x2000, deviceArea: 0x3000)
    else { fatalError("test layout is architectural") }
    return layout
  }

  private func packedDescriptor(
    _ memory: ByteMemory, index: Int, address: UInt64, length: UInt32,
    id: UInt16, flags: UInt16
  ) throws {
    try memory.writeBytes(
      at: 0x1000 + UInt64(index) * 16,
      bytes: bytesLE64(address) + bytesLE32(length) + bytesLE16(id) + bytesLE16(flags))
  }

  private func bitmap(_ byte: UInt8, at index: Int = 0) -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: 128)
    bytes[index] = byte
    return bytes
  }

  private func device(maximumBufferedEvents: Int = 1024) throws -> VirtioInputDevice {
    let description = try XCTUnwrap(VirtioInputDescription(
      name: Array("Tessera tablet".utf8), ids: VirtioInputDeviceIDs(
        bustype: 0x18, vendor: 0x5445, product: 1, version: 1),
      properties: bitmap(3), eventBits: [3: bitmap(0x42)], absoluteAxes: [
        0: VirtioInputAbsoluteInfo(min: 0, max: 32767, fuzz: 0, flat: 0, resolution: 100)
      ]))
    var device = VirtioInputDevice(
      description: description, maximumBufferedEvents: maximumBufferedEvents)
    try device.writeStatus(VirtioDeviceStatus.acknowledge.rawValue)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue)
    try device.selectFeatures(VirtioFeature.version1)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue
        | VirtioDeviceStatus.featuresOK.rawValue)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue
        | VirtioDeviceStatus.featuresOK.rawValue | VirtioDeviceStatus.driverOK.rawValue)
    return device
  }

  private func packedDevice(maximumBufferedEvents: Int = 1024) throws -> VirtioInputDevice {
    let description = try XCTUnwrap(VirtioInputDescription(
      name: Array("Tessera tablet".utf8), ids: VirtioInputDeviceIDs(
        bustype: 0x18, vendor: 0x5445, product: 1, version: 1),
      properties: bitmap(3), eventBits: [3: bitmap(0x42)], absoluteAxes: [
        0: VirtioInputAbsoluteInfo(min: 0, max: 32767, fuzz: 0, flat: 0, resolution: 100)
      ]))
    var device = VirtioInputDevice(
      description: description, maximumBufferedEvents: maximumBufferedEvents,
      commonFeatures: VirtioFeature.ringIndirectDescriptor | VirtioFeature.ringEventIndex
        | VirtioFeature.ringPacked)
    try device.writeStatus(VirtioDeviceStatus.acknowledge.rawValue)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue)
    try device.selectFeatures(
      VirtioFeature.version1 | VirtioFeature.ringIndirectDescriptor
        | VirtioFeature.ringEventIndex | VirtioFeature.ringPacked)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue
        | VirtioDeviceStatus.featuresOK.rawValue)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue
        | VirtioDeviceStatus.featuresOK.rawValue | VirtioDeviceStatus.driverOK.rawValue)
    return device
  }

  func testConfigurationSelectsNameIdsTrimmedBitmapsAndAbsoluteAxis() throws {
    var device = try device()
    XCTAssertTrue(device.writeConfiguration(at: 0, bytes: [0x01, 0]))
    var config = device.configurationBytes()
    XCTAssertEqual(Array(config[8..<(8 + Int(config[2]))]), Array("Tessera tablet".utf8))

    XCTAssertTrue(device.writeConfiguration(at: 0, bytes: [0x03, 0]))
    config = device.configurationBytes()
    XCTAssertEqual(Array(config[8..<16]), bytesLE16(0x18) + bytesLE16(0x5445) + bytesLE16(1) + bytesLE16(1))

    XCTAssertTrue(device.writeConfiguration(at: 0, bytes: [0x11, 3]))
    config = device.configurationBytes()
    XCTAssertEqual(config[2], 1)
    XCTAssertEqual(config[8], 0x42)

    XCTAssertTrue(device.writeConfiguration(at: 0, bytes: [0x10, 0]))
    config = device.configurationBytes()
    XCTAssertEqual(config[2], 1)
    XCTAssertEqual(config[8], 3)

    XCTAssertTrue(device.writeConfiguration(at: 0, bytes: [0x12, 0]))
    config = device.configurationBytes()
    XCTAssertEqual(config[2], 20)
    XCTAssertEqual(Array(config[8..<12]), bytesLE32(0))
    XCTAssertEqual(Array(config[12..<16]), bytesLE32(32767))

    XCTAssertTrue(device.writeConfiguration(at: 0, bytes: [0x11, 9]))
    XCTAssertEqual(device.configurationBytes()[2], 0)
  }

  func testConfigurationWritePastSelectorsIsRefusedWithoutChangingSelection() throws {
    var device = try device()
    XCTAssertTrue(device.writeConfiguration(at: 0, bytes: [0x01, 0]))
    XCTAssertFalse(device.writeConfiguration(at: 1, bytes: [0, 0]))
    XCTAssertEqual(device.select, 1)
    XCTAssertEqual(device.subselect, 0)
  }

  func testEventQueueBatchesAnUpdateAcrossWritableSegmentsAndPreservesTheRemainder() throws {
    let memory = ByteMemory(size: 0x9000)
    let layout = layout()
    var device = try device()
    let events = (0..<5).map { VirtioInputEvent(type: 1, code: UInt16(30 + $0), value: UInt32($0)) }
    XCTAssertTrue(device.enqueueInputSequence(events))

    // The first chain holds two events across a non-event-aligned segment
    // boundary; the second holds the remainder of the same update.
    try descriptor(memory, index: 0, address: 0x5000, length: 9, flags: 2 | 1, next: 1)
    try descriptor(memory, index: 1, address: 0x5100, length: 7, flags: 2)
    try descriptor(memory, index: 2, address: 0x5200, length: 32, flags: 2)
    try publish(memory, layout: layout, heads: [0, 2])

    guard case .completed = try device.processEvent(layout: layout, memory: memory) else {
      XCTFail("first event buffer was not completed")
      return
    }
    let firstBytes = events.prefix(2).flatMap(\.bytes)
    XCTAssertEqual(try memory.readBytes(at: 0x5000, count: 9), Array(firstBytes.prefix(9)))
    XCTAssertEqual(try memory.readBytes(at: 0x5100, count: 7), Array(firstBytes.dropFirst(9)))
    XCTAssertEqual(try memory.readUInt32(at: layout.usedRingAddress(0) + 4), 16)
    XCTAssertEqual(device.pendingEventCount, 3)

    guard case .completed = try device.processEvent(layout: layout, memory: memory) else {
      XCTFail("second event buffer was not completed")
      return
    }
    XCTAssertEqual(try memory.readBytes(at: 0x5200, count: 24), events.dropFirst(2).flatMap(\.bytes))
    XCTAssertEqual(try memory.readUInt32(at: layout.usedRingAddress(1) + 4), 24)
    XCTAssertEqual(device.pendingEventCount, 0)
  }

  func testEventQueueWithoutInputDoesNotConsumePostedBuffer() throws {
    let memory = ByteMemory(size: 0x8000)
    let layout = layout()
    var device = try device()
    try descriptor(memory, index: 0, address: 0x5000, length: 8, flags: 2)
    try publish(memory, layout: layout, heads: [0])
    XCTAssertEqual(try device.processEvent(layout: layout, memory: memory), .idle)
    XCTAssertEqual(device.eventQueue.nextAvailableIndex, 0)
    XCTAssertEqual(try memory.readUInt16(at: layout.usedIndexAddress), 0)
  }

  func testUndersizedEventBufferCompletesEmptyWithoutConsumingInput() throws {
    let memory = ByteMemory(size: 0x8000)
    let layout = layout()
    var device = try device()
    let event = VirtioInputEvent(type: 1, code: 30, value: 1)
    XCTAssertTrue(device.enqueueInputSequence([event]))
    try descriptor(memory, index: 0, address: 0x5000, length: 7, flags: 2)
    try publish(memory, layout: layout, heads: [0])
    guard case .completed = try device.processEvent(layout: layout, memory: memory) else {
      XCTFail("undersized buffer was not completed")
      return
    }
    XCTAssertEqual(try memory.readUInt32(at: layout.usedRingAddress(0) + 4), 0)
    XCTAssertEqual(device.pendingEventCount, 1)
  }

  func testInterruptedEventScatterKeepsInputDeviceOwned() throws {
    let bytes = ByteMemory(size: 0x9000)
    let layout = layout()
    let memory = FailOnceWriteMemory(memory: bytes, failingAddress: 0x5000)
    var device = try device()
    let event = VirtioInputEvent(type: 1, code: 30, value: 1)
    XCTAssertTrue(device.enqueueInputSequence([event]))
    try descriptor(bytes, index: 0, address: 0x5000, length: 8, flags: 2)
    try descriptor(bytes, index: 1, address: 0x5100, length: 8, flags: 2)
    try publish(bytes, layout: layout, heads: [0, 1])

    XCTAssertThrowsError(try device.processEvent(layout: layout, memory: memory))
    XCTAssertEqual(device.pendingEventCount, 1)
    XCTAssertEqual(try bytes.readUInt16(at: layout.usedIndexAddress), 0)

    guard case .completed = try device.processEvent(layout: layout, memory: memory) else {
      XCTFail("the retained input event was not completed into the next buffer")
      return
    }
    XCTAssertEqual(try bytes.readBytes(at: 0x5100, count: 8), event.bytes)
    XCTAssertEqual(device.pendingEventCount, 0)
    XCTAssertEqual(try bytes.readUInt16(at: layout.usedIndexAddress), 1)
  }

  func testPackedEventQueueBatchesAcrossSegmentsAndPublishesPackedUsedRecords() throws {
    let memory = ByteMemory(size: 0x9000)
    let layout = packedLayout()
    var device = try packedDevice()
    let events = (0..<4).map { VirtioInputEvent(type: 1, code: UInt16(30 + $0), value: UInt32($0)) }
    XCTAssertTrue(device.enqueueInputSequence(events))

    let write = VirtioPackedDescriptorFlag.write
    let avail = VirtioPackedDescriptorFlag.available
    try packedDescriptor(
      memory, index: 0, address: 0x5000, length: 9, id: 0,
      flags: avail | write | VirtioPackedDescriptorFlag.next)
    try packedDescriptor(
      memory, index: 1, address: 0x5100, length: 7, id: 0x44, flags: avail | write)
    try packedDescriptor(
      memory, index: 2, address: 0x5200, length: 16, id: 0x45, flags: avail | write)

    guard case .completed = try device.processEventPacked(layout: layout, memory: memory) else {
      XCTFail("first packed event buffer was not completed")
      return
    }
    let firstBytes = events.prefix(2).flatMap(\.bytes)
    XCTAssertEqual(try memory.readBytes(at: 0x5000, count: 9), Array(firstBytes.prefix(9)))
    XCTAssertEqual(try memory.readBytes(at: 0x5100, count: 7), Array(firstBytes.dropFirst(9)))
    XCTAssertEqual(try memory.readUInt16(at: layout.descriptorAddress(0) + 12), 0x44)
    XCTAssertEqual(try memory.readUInt32(at: layout.descriptorAddress(0) + 8), 16)
    XCTAssertEqual(
      try memory.readUInt16(at: layout.descriptorAddress(0) + 14), avail | write |
        VirtioPackedDescriptorFlag.used)
    XCTAssertEqual(device.pendingEventCount, 2)

    guard case .completed = try device.processEventPacked(layout: layout, memory: memory) else {
      XCTFail("second packed event buffer was not completed")
      return
    }
    XCTAssertEqual(try memory.readBytes(at: 0x5200, count: 16), events.dropFirst(2).flatMap(\.bytes))
    XCTAssertEqual(try memory.readUInt16(at: layout.descriptorAddress(2) + 12), 0x45)
    XCTAssertEqual(try memory.readUInt32(at: layout.descriptorAddress(2) + 8), 16)
    XCTAssertEqual(device.pendingEventCount, 0)
  }

  func testPackedStatusBatchWaitsAtomicallyAndRetriesTheSameSnapshot() throws {
    let memory = ByteMemory(size: 0x9000)
    let layout = packedLayout()
    let backend = InputBackend()
    backend.accepts = false
    var device = try packedDevice()
    let events = [
      VirtioInputEvent(type: 0x11, code: 0, value: 1),
      VirtioInputEvent(type: 0x11, code: 1, value: 0),
    ]
    try memory.writeBytes(at: 0x4000, bytes: events.flatMap(\.bytes))
    try packedDescriptor(
      memory, index: 0, address: 0x4000, length: 16, id: 0x61,
      flags: VirtioPackedDescriptorFlag.available)

    XCTAssertEqual(
      try device.processStatusPacked(layout: layout, memory: memory, backend: backend), .waiting)
    XCTAssertEqual(backend.attempts, [events])
    XCTAssertEqual(
      try memory.readUInt16(at: layout.descriptorAddress(0) + 14),
      VirtioPackedDescriptorFlag.available)

    // The retry is the device-owned immutable batch, not mutable guest memory
    // underneath an uncompleted chain.
    try memory.writeBytes(at: 0x4000, bytes: [UInt8](repeating: 0xff, count: 16))
    backend.accepts = true
    guard case .completed = try device.processStatusPacked(
      layout: layout, memory: memory, backend: backend)
    else {
      XCTFail("retained packed status batch was not completed")
      return
    }
    XCTAssertEqual(backend.attempts, [events, events])
    XCTAssertEqual(try memory.readUInt16(at: layout.descriptorAddress(0) + 12), 0x61)
    XCTAssertEqual(try memory.readUInt32(at: layout.descriptorAddress(0) + 8), 0)
    XCTAssertEqual(
      try memory.readUInt16(at: layout.descriptorAddress(0) + 14),
      VirtioPackedDescriptorFlag.available | VirtioPackedDescriptorFlag.used)
  }

  func testInputServiceRefusesTheRingModeFeatureNegotiationDidNotSelect() throws {
    let memory = ByteMemory(size: 0x8000)
    let backend = InputBackend()
    var packed = try packedDevice()
    XCTAssertThrowsError(try packed.processEvent(layout: layout(), memory: memory)) { error in
      XCTAssertEqual(error as? VirtioInputError, .ringModeNotNegotiated)
    }
    var split = try device()
    XCTAssertThrowsError(
      try split.processStatusPacked(layout: packedLayout(), memory: memory, backend: backend)
    ) { error in
      XCTAssertEqual(error as? VirtioInputError, .ringModeNotNegotiated)
    }
  }

  func testStatusBatchWaitsAtomicallyAndRetriesTheSameSnapshot() throws {
    let memory = ByteMemory(size: 0x9000)
    let layout = layout()
    let backend = InputBackend()
    backend.accepts = false
    var device = try device()
    let events = [
      VirtioInputEvent(type: 0x11, code: 0, value: 1),
      VirtioInputEvent(type: 0x11, code: 1, value: 0),
    ]
    try memory.writeBytes(at: 0x4000, bytes: events.flatMap(\.bytes))
    try descriptor(memory, index: 0, address: 0x4000, length: 16, flags: 0)
    try publish(memory, layout: layout, heads: [0])

    XCTAssertEqual(
      try device.processStatus(layout: layout, memory: memory, backend: backend), .waiting)
    XCTAssertEqual(backend.attempts, [events])
    XCTAssertEqual(try memory.readUInt16(at: layout.usedIndexAddress), 0)

    // A retry uses the batch snapshot owned by the device, not bytes a
    // misbehaving guest may have changed while the chain was retained.
    try memory.writeBytes(at: 0x4000, bytes: [UInt8](repeating: 0xff, count: 16))
    backend.accepts = true
    guard case .completed = try device.processStatus(
      layout: layout, memory: memory, backend: backend)
    else {
      XCTFail("retained status batch was not completed")
      return
    }
    XCTAssertEqual(backend.attempts, [events, events])
    XCTAssertEqual(try memory.readUInt32(at: layout.usedRingAddress(0) + 4), 0)
    XCTAssertEqual(try memory.readUInt16(at: layout.usedIndexAddress), 1)
  }

  func testSequenceDroppingIsAtomicAtTheEmbedderBound() throws {
    let memory = ByteMemory(size: 0x8000)
    let layout = layout()
    var device = try device(maximumBufferedEvents: 3)
    let first = (0..<2).map { VirtioInputEvent(type: 1, code: UInt16($0), value: 1) }
    let dropped = (0..<2).map { VirtioInputEvent(type: 1, code: UInt16(10 + $0), value: 1) }
    XCTAssertTrue(device.enqueueInputSequence(first))
    XCTAssertFalse(device.enqueueInputSequence(dropped))
    XCTAssertEqual(device.pendingEventCount, 2)

    try descriptor(memory, index: 0, address: 0x5000, length: 32, flags: 2)
    try publish(memory, layout: layout, heads: [0])
    guard case .completed = try device.processEvent(layout: layout, memory: memory) else {
      XCTFail("buffered events were not completed")
      return
    }
    XCTAssertEqual(try memory.readBytes(at: 0x5000, count: 16), first.flatMap(\.bytes))
    XCTAssertEqual(device.pendingEventCount, 0)
    XCTAssertTrue(device.enqueueInputSequence(dropped))
    XCTAssertEqual(device.pendingEventCount, 2)
  }

  func testResetCancelsBufferedInputAndRetainedStatusOwnership() throws {
    let memory = ByteMemory(size: 0x8000)
    let layout = layout()
    let backend = InputBackend()
    backend.accepts = false
    var device = try device()
    XCTAssertTrue(device.enqueueInputSequence([VirtioInputEvent(type: 1, code: 30, value: 1)]))
    try memory.writeBytes(at: 0x4000, bytes: VirtioInputEvent(type: 0x11, code: 0, value: 1).bytes)
    try descriptor(memory, index: 0, address: 0x4000, length: 8, flags: 0)
    try publish(memory, layout: layout, heads: [0])
    XCTAssertEqual(
      try device.processStatus(layout: layout, memory: memory, backend: backend), .waiting)

    try device.writeStatus(0)
    XCTAssertEqual(device.pendingEventCount, 0)
    XCTAssertEqual(device.state.status, [])
    XCTAssertEqual(device.statusQueue.nextAvailableIndex, 0)
    XCTAssertEqual(backend.attempts.count, 1)
  }
}
