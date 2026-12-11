import XCTest
@testable import TVMMDevices

private struct BlockReadAttempt: Equatable {
  var byteOffset: UInt64
  var count: Int
}

private final class GatedBlockBackend: VirtioBlockBackend, @unchecked Sendable {
  var readAnswer: VirtioBlockReadAnswer = .wait
  var writeAnswer: VirtioBlockOperationAnswer = .wait
  var readAttempts: [BlockReadAttempt] = []
  var writeAttempts: [(byteOffset: UInt64, bytes: [UInt8])] = []
  var storage = [UInt8](repeating: 0, count: 16 * 512)

  func readBlocks(at byteOffset: UInt64, count: Int) -> VirtioBlockReadAnswer {
    readAttempts.append(BlockReadAttempt(byteOffset: byteOffset, count: count))
    return readAnswer
  }

  func writeBlocks(at byteOffset: UInt64, bytes: [UInt8]) -> VirtioBlockOperationAnswer {
    writeAttempts.append((byteOffset, bytes))
    if writeAnswer == .completed {
      let start = Int(byteOffset)
      storage.replaceSubrange(start..<(start + bytes.count), with: bytes)
    }
    return writeAnswer
  }
}

final class BlockTests: XCTestCase {
  private let descriptorTable: UInt64 = 0x1000
  private let driverArea: UInt64 = 0x2000
  private let deviceArea: UInt64 = 0x3000

  private func layout(size: Int = 8, driverArea: UInt64? = nil, deviceArea: UInt64? = nil) -> SplitVirtqueueLayout {
    guard let layout = SplitVirtqueueLayout(
      queueSize: size, descriptorTable: descriptorTable,
      driverArea: driverArea ?? self.driverArea,
      deviceArea: deviceArea ?? self.deviceArea)
    else { fatalError("test layout is architectural") }
    return layout
  }

  private func descriptor(
    _ memory: ByteMemory, index: Int, address: UInt64, length: UInt32,
    flags: UInt16, next: UInt16 = 0
  ) throws {
    try memory.writeBytes(
      at: descriptorTable + UInt64(index) * 16,
      bytes: bytesLE64(address) + bytesLE32(length) + bytesLE16(flags) + bytesLE16(next))
  }

  private func header(_ type: UInt32, sector: UInt64 = 0) -> [UInt8] {
    bytesLE32(type) + bytesLE32(0) + bytesLE64(sector)
  }

  private func device(
    capacity: UInt64 = 16, queues: UInt16 = 1, readOnly: Bool = false
  ) throws -> VirtioBlockDevice {
    var device = VirtioBlockDevice(
      configuration: VirtioBlockConfiguration(
        capacitySectors: capacity, sizeMaximum: 4096, segmentMaximum: 8,
        blockSize: 512, queueCount: queues,
        maximumDiscardSectors: 32, maximumDiscardSegments: 4, discardSectorAlignment: 1,
        maximumWriteZeroesSectors: 32, maximumWriteZeroesSegments: 4,
        writeZeroesMayUnmap: true),
      readOnly: readOnly)
    try device.writeStatus(VirtioDeviceStatus.acknowledge.rawValue)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue)
    try device.selectFeatures(
      VirtioFeature.version1 | VirtioFeature.ringIndirectDescriptor
        | VirtioBlockFeature.flush | VirtioBlockFeature.discard
        | VirtioBlockFeature.writeZeroes
        | (queues > 1 ? VirtioBlockFeature.multiQueue : 0))
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue
        | VirtioDeviceStatus.featuresOK.rawValue)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue
        | VirtioDeviceStatus.featuresOK.rawValue | VirtioDeviceStatus.driverOK.rawValue)
    return device
  }

  private func publishTwoPartRequest(
    memory: ByteMemory, layout: SplitVirtqueueLayout, readable: [UInt8], statusAddress: UInt64,
    ringIndex: Int = 0, availableIndex: UInt16 = 1
  ) throws {
    try memory.writeBytes(at: 0x4000, bytes: readable)
    try descriptor(memory, index: 0, address: 0x4000, length: UInt32(readable.count), flags: 1, next: 1)
    try descriptor(memory, index: 1, address: statusAddress, length: 1, flags: 2)
    try memory.writeUInt16(at: layout.availableRingAddress(ringIndex), value: 0)
    try memory.writeUInt16(at: layout.availableIndexAddress, value: availableIndex)
  }

  private func readStorage(_ backend: InMemoryBlockBackend, at offset: UInt64, count: Int) -> [UInt8] {
    guard case .data(let bytes) = backend.readBlocks(at: offset, count: count) else {
      XCTFail("in-memory read failed")
      return []
    }
    return bytes
  }

  private func writeStorage(_ backend: InMemoryBlockBackend, at offset: UInt64, bytes: [UInt8]) {
    XCTAssertEqual(backend.writeBlocks(at: offset, bytes: bytes), .completed)
  }

  func testWriteThenReadUsesExactlyTheDataAndStatusBytes() throws {
    let memory = ByteMemory(size: 0x9000)
    let layout = layout()
    let backend = InMemoryBlockBackend(capacitySectors: 16)
    var device = try device()

    let payload = (0..<512).map { UInt8(truncatingIfNeeded: $0 ^ 0x5a) }
    try publishTwoPartRequest(
      memory: memory, layout: layout,
      readable: header(VirtioBlockRequestType.output.rawValue, sector: 2) + payload,
      statusAddress: 0x5000)
    XCTAssertEqual(
      try device.processOne(queue: 0, layout: layout, memory: memory, backend: backend),
      .completed(interrupt: true))
    XCTAssertEqual(try memory.readUInt8(at: 0x5000), VirtioBlockStatus.ok.rawValue)
    XCTAssertEqual(try memory.readUInt32(at: layout.usedRingAddress(0) + 4), 1)
    XCTAssertEqual(readStorage(backend, at: 1024, count: 512), payload)

    // Reuse descriptor memory for a read: one readable header, one writable
    // data buffer and a final writable status byte.
    try memory.writeBytes(at: descriptorTable, bytes: [UInt8](repeating: 0, count: 16 * 8))
    try memory.writeBytes(at: 0x4000, bytes: header(VirtioBlockRequestType.input.rawValue, sector: 2))
    try descriptor(memory, index: 0, address: 0x4000, length: 16, flags: 1, next: 1)
    try descriptor(memory, index: 1, address: 0x6000, length: 512, flags: 2 | 1, next: 2)
    try descriptor(memory, index: 2, address: 0x5001, length: 1, flags: 2)
    try memory.writeUInt16(at: layout.availableRingAddress(1), value: 0)
    try memory.writeUInt16(at: layout.availableIndexAddress, value: 2)
    XCTAssertEqual(
      try device.processOne(queue: 0, layout: layout, memory: memory, backend: backend),
      .completed(interrupt: true))
    XCTAssertEqual(try memory.readBytes(at: 0x6000, count: 512), payload)
    XCTAssertEqual(try memory.readUInt8(at: 0x5001), VirtioBlockStatus.ok.rawValue)
    XCTAssertEqual(try memory.readUInt32(at: layout.usedRingAddress(1) + 4), 513)
  }

  func testFlushReachesBackendAndReportsSuccess() throws {
    let memory = ByteMemory(size: 0x8000)
    let layout = layout()
    let backend = InMemoryBlockBackend(capacitySectors: 16)
    var device = try device()
    try publishTwoPartRequest(
      memory: memory, layout: layout,
      readable: header(VirtioBlockRequestType.flush.rawValue), statusAddress: 0x5000)
    XCTAssertEqual(
      try device.processOne(queue: 0, layout: layout, memory: memory, backend: backend),
      .completed(interrupt: true))
    XCTAssertEqual(backend.flushCount, 1)
    XCTAssertEqual(try memory.readUInt8(at: 0x5000), VirtioBlockStatus.ok.rawValue)
  }

  func testDiscardAndWriteZeroesValidateRangesAndZeroTheBackingStore() throws {
    let memory = ByteMemory(size: 0x9000)
    let layout = layout()
    let backend = InMemoryBlockBackend(capacitySectors: 16)
    writeStorage(backend, at: 0, bytes: [UInt8](repeating: 0xaa, count: 16 * 512))
    var device = try device()

    let segment = bytesLE64(1) + bytesLE32(2) + bytesLE32(0)
    try publishTwoPartRequest(
      memory: memory, layout: layout,
      readable: header(VirtioBlockRequestType.discard.rawValue) + segment,
      statusAddress: 0x5000)
    XCTAssertEqual(
      try device.processOne(queue: 0, layout: layout, memory: memory, backend: backend),
      .completed(interrupt: true))
    XCTAssertEqual(try memory.readUInt8(at: 0x5000), VirtioBlockStatus.ok.rawValue)
    XCTAssertEqual(backend.discardLog, [VirtioBlockRange(sector: 1, sectorCount: 2)])
    XCTAssertEqual(readStorage(backend, at: 512, count: 1024), [UInt8](repeating: 0, count: 1024))

    try memory.writeBytes(at: descriptorTable, bytes: [UInt8](repeating: 0, count: 16 * 8))
    writeStorage(backend, at: 4 * 512, bytes: [UInt8](repeating: 0xbb, count: 1024))
    let zeroSegment = bytesLE64(4) + bytesLE32(2) + bytesLE32(1)
    try publishTwoPartRequest(
      memory: memory, layout: layout,
      readable: header(VirtioBlockRequestType.writeZeroes.rawValue) + zeroSegment,
      statusAddress: 0x5001)
    try memory.writeUInt16(at: layout.availableIndexAddress, value: 2)
    XCTAssertEqual(
      try device.processOne(queue: 0, layout: layout, memory: memory, backend: backend),
      .completed(interrupt: true))
    XCTAssertEqual(try memory.readUInt8(at: 0x5001), VirtioBlockStatus.ok.rawValue)
    XCTAssertEqual(backend.writeZeroesLog, [VirtioBlockRange(sector: 4, sectorCount: 2, unmap: true)])
    XCTAssertEqual(readStorage(backend, at: 4 * 512, count: 1024), [UInt8](repeating: 0, count: 1024))
  }

  func testReadOnlyWriteCompletesWithIoErrorAndDoesNotWriteBackend() throws {
    let memory = ByteMemory(size: 0x8000)
    let layout = layout()
    let backend = InMemoryBlockBackend(capacitySectors: 16)
    var device = try device(readOnly: true)
    try publishTwoPartRequest(
      memory: memory, layout: layout,
      readable: header(VirtioBlockRequestType.output.rawValue, sector: 0)
        + [UInt8](repeating: 0xff, count: 512),
      statusAddress: 0x5000)
    XCTAssertEqual(
      try device.processOne(queue: 0, layout: layout, memory: memory, backend: backend),
      .completed(interrupt: true))
    XCTAssertEqual(try memory.readUInt8(at: 0x5000), VirtioBlockStatus.ioError.rawValue)
    XCTAssertEqual(readStorage(backend, at: 0, count: 512), [UInt8](repeating: 0, count: 512))
  }

  func testUnknownRequestTypeIsUnsupportedButStillCompletes() throws {
    let memory = ByteMemory(size: 0x8000)
    let layout = layout()
    let backend = InMemoryBlockBackend(capacitySectors: 16)
    var device = try device()
    try publishTwoPartRequest(
      memory: memory, layout: layout, readable: header(0xffff), statusAddress: 0x5000)
    XCTAssertEqual(
      try device.processOne(queue: 0, layout: layout, memory: memory, backend: backend),
      .completed(interrupt: true))
    XCTAssertEqual(try memory.readUInt8(at: 0x5000), VirtioBlockStatus.unsupported.rawValue)
    XCTAssertEqual(try memory.readUInt32(at: layout.usedRingAddress(0) + 4), 1)
  }

  func testSecondMultiQueueRequestQueueIsIndependent() throws {
    let memory = ByteMemory(size: 0x9000)
    let first = layout(driverArea: 0x2000, deviceArea: 0x3000)
    let second = layout(driverArea: 0x2800, deviceArea: 0x3800)
    let backend = InMemoryBlockBackend(capacitySectors: 16)
    var device = try device(queues: 2)
    try publishTwoPartRequest(
      memory: memory, layout: second,
      readable: header(VirtioBlockRequestType.flush.rawValue), statusAddress: 0x5000)
    XCTAssertEqual(
      try device.processOne(queue: 0, layout: first, memory: memory, backend: backend), .idle)
    guard case .completed = try device.processOne(
      queue: 1, layout: second, memory: memory, backend: backend)
    else {
      XCTFail("second queue did not complete its flush")
      return
    }
    XCTAssertEqual(backend.flushCount, 1)
    XCTAssertEqual(try memory.readUInt8(at: 0x5000), VirtioBlockStatus.ok.rawValue)
  }

  func testWriteWaitRetriesTheSnapshottedOperationWithoutPublishing() throws {
    let memory = ByteMemory(size: 0x9000)
    let layout = layout()
    let backend = GatedBlockBackend()
    var device = try device()
    let payload = (0..<512).map { UInt8(truncatingIfNeeded: $0 + 17) }
    try publishTwoPartRequest(
      memory: memory, layout: layout,
      readable: header(VirtioBlockRequestType.output.rawValue, sector: 2) + payload,
      statusAddress: 0x5000)

    XCTAssertEqual(
      try device.processOne(queue: 0, layout: layout, memory: memory, backend: backend), .waiting)
    XCTAssertEqual(backend.writeAttempts.map { $0.bytes }, [payload])
    XCTAssertEqual(try memory.readUInt16(at: layout.usedIndexAddress), 0)

    // Once the device has accepted the chain head, the retry is the operation
    // snapshot owned by the device. Later guest memory mutation cannot turn it
    // into a different write.
    try memory.writeBytes(at: 0x4010, bytes: [UInt8](repeating: 0xff, count: 512))
    backend.writeAnswer = .completed
    XCTAssertEqual(
      try device.processOne(queue: 0, layout: layout, memory: memory, backend: backend),
      .completed(interrupt: true))
    XCTAssertEqual(backend.writeAttempts.map { $0.bytes }, [payload, payload])
    XCTAssertEqual(Array(backend.storage[1024..<1536]), payload)
    XCTAssertEqual(try memory.readUInt8(at: 0x5000), VirtioBlockStatus.ok.rawValue)
    XCTAssertEqual(try memory.readUInt16(at: layout.usedIndexAddress), 1)
  }

  func testReadWaitPublishesNothingAndThenFillsTheOriginalBuffer() throws {
    let memory = ByteMemory(size: 0x9000)
    let layout = layout()
    let backend = GatedBlockBackend()
    var device = try device()
    try memory.writeBytes(at: 0x4000, bytes: header(VirtioBlockRequestType.input.rawValue, sector: 1))
    try descriptor(memory, index: 0, address: 0x4000, length: 16, flags: 1, next: 1)
    try descriptor(memory, index: 1, address: 0x6000, length: 512, flags: 2 | 1, next: 2)
    try descriptor(memory, index: 2, address: 0x5000, length: 1, flags: 2)
    try memory.writeUInt16(at: layout.availableRingAddress(0), value: 0)
    try memory.writeUInt16(at: layout.availableIndexAddress, value: 1)

    XCTAssertEqual(
      try device.processOne(queue: 0, layout: layout, memory: memory, backend: backend), .waiting)
    XCTAssertEqual(backend.readAttempts, [BlockReadAttempt(byteOffset: 512, count: 512)])
    XCTAssertEqual(try memory.readBytes(at: 0x6000, count: 512), [UInt8](repeating: 0, count: 512))
    XCTAssertEqual(try memory.readUInt16(at: layout.usedIndexAddress), 0)

    let payload = (0..<512).map { UInt8(truncatingIfNeeded: 255 - $0) }
    backend.readAnswer = .data(payload)
    XCTAssertEqual(
      try device.processOne(queue: 0, layout: layout, memory: memory, backend: backend),
      .completed(interrupt: true))
    XCTAssertEqual(
      backend.readAttempts,
      [BlockReadAttempt(byteOffset: 512, count: 512), BlockReadAttempt(byteOffset: 512, count: 512)])
    XCTAssertEqual(try memory.readBytes(at: 0x6000, count: 512), payload)
    XCTAssertEqual(try memory.readUInt8(at: 0x5000), VirtioBlockStatus.ok.rawValue)
    XCTAssertEqual(try memory.readUInt32(at: layout.usedRingAddress(0) + 4), 513)
  }

  func testRetainedWriteKeepsSameQueueOrderAheadOfYoungerWork() throws {
    let memory = ByteMemory(size: 0xa000)
    let layout = layout()
    let backend = GatedBlockBackend()
    var device = try device()
    let first = [UInt8](repeating: 0x11, count: 512)
    let second = [UInt8](repeating: 0x22, count: 512)

    try memory.writeBytes(
      at: 0x4000, bytes: header(VirtioBlockRequestType.output.rawValue, sector: 0) + first)
    try descriptor(memory, index: 0, address: 0x4000, length: 528, flags: 1, next: 1)
    try descriptor(memory, index: 1, address: 0x5000, length: 1, flags: 2)
    try memory.writeBytes(
      at: 0x4300, bytes: header(VirtioBlockRequestType.output.rawValue, sector: 2) + second)
    try descriptor(memory, index: 2, address: 0x4300, length: 528, flags: 1, next: 3)
    try descriptor(memory, index: 3, address: 0x5001, length: 1, flags: 2)
    try memory.writeUInt16(at: layout.availableRingAddress(0), value: 0)
    try memory.writeUInt16(at: layout.availableRingAddress(1), value: 2)
    try memory.writeUInt16(at: layout.availableIndexAddress, value: 2)

    XCTAssertEqual(
      try device.processOne(queue: 0, layout: layout, memory: memory, backend: backend), .waiting)
    XCTAssertEqual(
      try device.processOne(queue: 0, layout: layout, memory: memory, backend: backend), .waiting)
    XCTAssertEqual(backend.writeAttempts.map { $0.bytes }, [first, first])
    XCTAssertEqual(try memory.readUInt16(at: layout.usedIndexAddress), 0)

    backend.writeAnswer = .completed
    XCTAssertEqual(
      try device.processOne(queue: 0, layout: layout, memory: memory, backend: backend),
      .completed(interrupt: true))
    XCTAssertEqual(
      try device.processOne(queue: 0, layout: layout, memory: memory, backend: backend),
      .completed(interrupt: true))
    XCTAssertEqual(backend.writeAttempts.map { $0.bytes }, [first, first, first, second])
    XCTAssertEqual(try memory.readUInt16(at: layout.usedIndexAddress), 2)
    XCTAssertEqual(try memory.readUInt32(at: layout.usedRingAddress(0)), 0)
    XCTAssertEqual(try memory.readUInt32(at: layout.usedRingAddress(1)), 2)
  }

  func testResetCancelsARetainedPreOperationRequest() throws {
    let memory = ByteMemory(size: 0x8000)
    let layout = layout()
    let backend = GatedBlockBackend()
    var device = try device()
    let oldPayload = [UInt8](repeating: 0xaa, count: 512)
    try publishTwoPartRequest(
      memory: memory, layout: layout,
      readable: header(VirtioBlockRequestType.output.rawValue, sector: 0) + oldPayload,
      statusAddress: 0x5000)
    XCTAssertEqual(
      try device.processOne(queue: 0, layout: layout, memory: memory, backend: backend), .waiting)
    XCTAssertEqual(backend.writeAttempts.count, 1)

    try device.writeStatus(0)
    XCTAssertEqual(device.state.status, [])
    XCTAssertEqual(device.queues[0].nextAvailableIndex, 0)
    XCTAssertEqual(device.queues[0].nextUsedIndex, 0)
    XCTAssertEqual(try memory.readUInt16(at: layout.usedIndexAddress), 0)

    // Reinitialize the reset device and give it a new first request. The
    // cancelled pre-reset write must not be retried ahead of it.
    try device.writeStatus(VirtioDeviceStatus.acknowledge.rawValue)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue)
    try device.selectFeatures(
      VirtioFeature.version1 | VirtioFeature.ringIndirectDescriptor
        | VirtioBlockFeature.flush | VirtioBlockFeature.discard
        | VirtioBlockFeature.writeZeroes)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue
        | VirtioDeviceStatus.featuresOK.rawValue)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue
        | VirtioDeviceStatus.featuresOK.rawValue | VirtioDeviceStatus.driverOK.rawValue)
    let newPayload = [UInt8](repeating: 0xbb, count: 512)
    try memory.writeBytes(
      at: 0x4000, bytes: header(VirtioBlockRequestType.output.rawValue, sector: 0) + newPayload)
    backend.writeAnswer = .completed
    XCTAssertEqual(
      try device.processOne(queue: 0, layout: layout, memory: memory, backend: backend),
      .completed(interrupt: true))
    XCTAssertEqual(backend.writeAttempts.map { $0.bytes }, [oldPayload, newPayload])
    XCTAssertEqual(Array(backend.storage[0..<512]), newPayload)
  }

  func testOuterFramingViolationBreaksOnlyThatQueue() throws {
    let memory = ByteMemory(size: 0x8000)
    let layout = layout()
    let backend = InMemoryBlockBackend(capacitySectors: 16)
    var device = try device()
    try memory.writeBytes(at: 0x4000, bytes: header(VirtioBlockRequestType.flush.rawValue))
    try descriptor(memory, index: 0, address: 0x4000, length: 16, flags: 0)
    try memory.writeUInt16(at: layout.availableRingAddress(0), value: 0)
    try memory.writeUInt16(at: layout.availableIndexAddress, value: 1)

    XCTAssertThrowsError(
      try device.processOne(queue: 0, layout: layout, memory: memory, backend: backend)
    ) { error in
      XCTAssertEqual(error as? VirtioBlockDeviceError, .requestMissingStatusByte)
    }
    XCTAssertTrue(device.queues[0].broken)
    XCTAssertEqual(try memory.readUInt16(at: layout.usedIndexAddress), 0)
  }
}


final class BlockPackedTests: XCTestCase {
  private func packedLayout(queueSize: Int = 8) -> PackedVirtqueueLayout {
    guard let layout = PackedVirtqueueLayout(
      queueSize: queueSize, descriptorRing: 0x1000, driverArea: 0x2000, deviceArea: 0x3000)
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

  private func header(_ type: UInt32, sector: UInt64 = 0) -> [UInt8] {
    bytesLE32(type) + bytesLE32(0) + bytesLE64(sector)
  }

  private func device(capacity: UInt64 = 16, queues: UInt16 = 1) throws -> VirtioBlockDevice {
    var device = VirtioBlockDevice(
      configuration: VirtioBlockConfiguration(
        capacitySectors: capacity, sizeMaximum: 4096, segmentMaximum: 8,
        blockSize: 512, queueCount: queues,
        maximumDiscardSectors: 32, maximumDiscardSegments: 4, discardSectorAlignment: 1,
        maximumWriteZeroesSectors: 32, maximumWriteZeroesSegments: 4,
        writeZeroesMayUnmap: true),
      commonFeatures: VirtioFeature.ringIndirectDescriptor | VirtioFeature.ringEventIndex
        | VirtioFeature.ringPacked)
    try device.writeStatus(VirtioDeviceStatus.acknowledge.rawValue)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue)
    try device.selectFeatures(
      VirtioFeature.version1 | VirtioFeature.ringIndirectDescriptor
        | VirtioFeature.ringPacked
        | VirtioBlockFeature.flush | VirtioBlockFeature.discard
        | VirtioBlockFeature.writeZeroes
        | (queues > 1 ? VirtioBlockFeature.multiQueue : 0))
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue
        | VirtioDeviceStatus.featuresOK.rawValue)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue
        | VirtioDeviceStatus.featuresOK.rawValue | VirtioDeviceStatus.driverOK.rawValue)
    return device
  }

  func testPackedWritePublishesExactlyTheStatusByteInOneUsedDescriptor() throws {
    let memory = ByteMemory(size: 0x9000)
    let layout = packedLayout()
    let backend = InMemoryBlockBackend(capacitySectors: 16)
    var device = try device()

    let payload = (0..<512).map { UInt8(truncatingIfNeeded: $0 ^ 0x5a) }
    let readable = header(VirtioBlockRequestType.output.rawValue, sector: 2) + payload
    try memory.writeBytes(at: 0x4000, bytes: readable)
    try packedDescriptor(
      memory, index: 0, address: 0x4000, length: UInt32(readable.count), id: 0,
      flags: VirtioPackedDescriptorFlag.available | VirtioPackedDescriptorFlag.next)
    try packedDescriptor(
      memory, index: 1, address: 0x5000, length: 1, id: 0x42,
      flags: VirtioPackedDescriptorFlag.available | VirtioPackedDescriptorFlag.write)

    XCTAssertEqual(
      try device.processOnePacked(queue: 0, layout: layout, memory: memory, backend: backend),
      .completed(interrupt: true))
    XCTAssertEqual(try memory.readUInt8(at: 0x5000), VirtioBlockStatus.ok.rawValue)
    // The one used descriptor overwrites the chain's first ring entry with
    // the buffer identifier, the exact written length and pass polarity.
    XCTAssertEqual(try memory.readUInt32(at: layout.descriptorAddress(0) + 8), 1)
    XCTAssertEqual(try memory.readUInt16(at: layout.descriptorAddress(0) + 12), 0x42)
    XCTAssertEqual(
      try memory.readUInt16(at: layout.descriptorAddress(0) + 14),
      VirtioPackedDescriptorFlag.available | VirtioPackedDescriptorFlag.used
        | VirtioPackedDescriptorFlag.write)
    XCTAssertEqual(device.packedQueues[0].nextAvailableIndex, 2)
    XCTAssertEqual(
      try device.processOnePacked(queue: 0, layout: layout, memory: memory, backend: backend),
      .idle)
    XCTAssertEqual(
      Array(backend.storage[1024..<1536]), payload)
  }

  func testPackedReadFillsDataAndTrailingStatusExactly() throws {
    let memory = ByteMemory(size: 0x9000)
    let layout = packedLayout()
    let backend = InMemoryBlockBackend(capacitySectors: 16)
    let payload = (0..<512).map { UInt8(truncatingIfNeeded: $0 + 7) }
    XCTAssertEqual(backend.writeBlocks(at: 1024, bytes: payload), .completed)
    var device = try device()

    try memory.writeBytes(at: 0x4000, bytes: header(VirtioBlockRequestType.input.rawValue, sector: 2))
    try packedDescriptor(
      memory, index: 0, address: 0x4000, length: 16, id: 0,
      flags: VirtioPackedDescriptorFlag.available | VirtioPackedDescriptorFlag.next)
    try packedDescriptor(
      memory, index: 1, address: 0x6000, length: 512, id: 0,
      flags: VirtioPackedDescriptorFlag.available | VirtioPackedDescriptorFlag.write
        | VirtioPackedDescriptorFlag.next)
    try packedDescriptor(
      memory, index: 2, address: 0x5001, length: 1, id: 9,
      flags: VirtioPackedDescriptorFlag.available | VirtioPackedDescriptorFlag.write)

    XCTAssertEqual(
      try device.processOnePacked(queue: 0, layout: layout, memory: memory, backend: backend),
      .completed(interrupt: true))
    XCTAssertEqual(try memory.readBytes(at: 0x6000, count: 512), payload)
    XCTAssertEqual(try memory.readUInt8(at: 0x5001), VirtioBlockStatus.ok.rawValue)
    XCTAssertEqual(try memory.readUInt32(at: layout.descriptorAddress(0) + 8), 513)
    XCTAssertEqual(try memory.readUInt16(at: layout.descriptorAddress(0) + 12), 9)
  }

  func testPackedWaitRetainsExactOperationAheadOfYoungerWork() throws {
    let memory = ByteMemory(size: 0x9000)
    let layout = packedLayout()
    let backend = GatedBlockBackend()
    backend.readAnswer = .wait
    var device = try device()

    try memory.writeBytes(at: 0x4000, bytes: header(VirtioBlockRequestType.input.rawValue, sector: 2))
    try packedDescriptor(
      memory, index: 0, address: 0x4000, length: 16, id: 1,
      flags: VirtioPackedDescriptorFlag.available | VirtioPackedDescriptorFlag.next)
    try packedDescriptor(
      memory, index: 1, address: 0x6000, length: 512, id: 0,
      flags: VirtioPackedDescriptorFlag.available | VirtioPackedDescriptorFlag.write
        | VirtioPackedDescriptorFlag.next)
    try packedDescriptor(
      memory, index: 2, address: 0x5000, length: 1, id: 0,
      flags: VirtioPackedDescriptorFlag.available | VirtioPackedDescriptorFlag.write)

    XCTAssertEqual(
      try device.processOnePacked(queue: 0, layout: layout, memory: memory, backend: backend),
      .waiting)
    XCTAssertEqual(backend.readAttempts, [BlockReadAttempt(byteOffset: 1024, count: 512)])
    // Nothing is written or published while the backend waits.
    XCTAssertEqual(try memory.readUInt8(at: 0x5000), 0)
    XCTAssertEqual(device.packedQueues[0].nextAvailableIndex, 3)

    // The retry hits the retained operation before any younger work, and
    // the backend attempt count does not double-count the validation.
    backend.readAnswer = .wait
    XCTAssertEqual(
      try device.processOnePacked(queue: 0, layout: layout, memory: memory, backend: backend),
      .waiting)
    backend.readAnswer = .data([UInt8](repeating: 0xab, count: 512))
    XCTAssertEqual(
      try device.processOnePacked(queue: 0, layout: layout, memory: memory, backend: backend),
      .completed(interrupt: true))
    XCTAssertEqual(backend.readAttempts.count, 3)
    XCTAssertEqual(try memory.readBytes(at: 0x6000, count: 512), [UInt8](repeating: 0xab, count: 512))
    XCTAssertEqual(try memory.readUInt8(at: 0x5000), VirtioBlockStatus.ok.rawValue)
  }

  func testPackedRingModeMismatchIsCompositionMisuse() throws {
    let memory = ByteMemory(size: 0x9000)
    let layout = packedLayout()
    let backend = InMemoryBlockBackend(capacitySectors: 16)
    // A device that never negotiated the packed ring must refuse packed
    // service rather than reinterpret split-ring memory.
    var splitOnly = VirtioBlockDevice(
      configuration: VirtioBlockConfiguration(
        capacitySectors: 16, sizeMaximum: 4096, segmentMaximum: 8,
        blockSize: 512, queueCount: 1,
        maximumDiscardSectors: 32, maximumDiscardSegments: 4, discardSectorAlignment: 1,
        maximumWriteZeroesSectors: 32, maximumWriteZeroesSegments: 4,
        writeZeroesMayUnmap: true))
    try splitOnly.writeStatus(VirtioDeviceStatus.acknowledge.rawValue)
    try splitOnly.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue)
    try splitOnly.selectFeatures(VirtioFeature.version1 | VirtioBlockFeature.flush)
    try splitOnly.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue
        | VirtioDeviceStatus.featuresOK.rawValue)
    XCTAssertThrowsError(
      try splitOnly.processOnePacked(queue: 0, layout: layout, memory: memory, backend: backend)
    ) { error in
      XCTAssertEqual(error as? VirtioBlockDeviceError, .ringModeNotNegotiated)
    }

    // And a packed-negotiated device must refuse split-ring service.
    var packed = try device()
    let splitLayout = SplitVirtqueueLayout(
      queueSize: 8, descriptorTable: 0x1000, driverArea: 0x2000, deviceArea: 0x3000)
    XCTAssertNotNil(splitLayout)
    if let splitLayout {
      XCTAssertThrowsError(
        try packed.processOne(queue: 0, layout: splitLayout, memory: memory, backend: backend)
      ) { error in
        XCTAssertEqual(error as? VirtioBlockDeviceError, .ringModeNotNegotiated)
      }
    }
  }
}

