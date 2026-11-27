import XCTest
@testable import TVMMDevices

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
    memory: ByteMemory, layout: SplitVirtqueueLayout, readable: [UInt8], statusAddress: UInt64
  ) throws {
    try memory.writeBytes(at: 0x4000, bytes: readable)
    try descriptor(memory, index: 0, address: 0x4000, length: UInt32(readable.count), flags: 1, next: 1)
    try descriptor(memory, index: 1, address: statusAddress, length: 1, flags: 2)
    try memory.writeUInt16(at: layout.availableRingAddress(0), value: 0)
    try memory.writeUInt16(at: layout.availableIndexAddress, value: 1)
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
    XCTAssertTrue(try XCTUnwrap(device.processOne(queue: 0, layout: layout, memory: memory, backend: backend)))
    XCTAssertEqual(try memory.readUInt8(at: 0x5000), VirtioBlockStatus.ok.rawValue)
    XCTAssertEqual(try memory.readUInt32(at: layout.usedRingAddress(0) + 4), 1)
    XCTAssertEqual(try backend.readBlocks(at: 1024, count: 512), payload)

    // Reuse descriptor memory for a read: one readable header, one writable
    // data buffer and a final writable status byte.
    try memory.writeBytes(at: descriptorTable, bytes: [UInt8](repeating: 0, count: 16 * 8))
    try memory.writeBytes(at: 0x4000, bytes: header(VirtioBlockRequestType.input.rawValue, sector: 2))
    try descriptor(memory, index: 0, address: 0x4000, length: 16, flags: 1, next: 1)
    try descriptor(memory, index: 1, address: 0x6000, length: 512, flags: 2 | 1, next: 2)
    try descriptor(memory, index: 2, address: 0x5001, length: 1, flags: 2)
    try memory.writeUInt16(at: layout.availableRingAddress(1), value: 0)
    try memory.writeUInt16(at: layout.availableIndexAddress, value: 2)
    XCTAssertTrue(try XCTUnwrap(device.processOne(queue: 0, layout: layout, memory: memory, backend: backend)))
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
    _ = try XCTUnwrap(device.processOne(queue: 0, layout: layout, memory: memory, backend: backend))
    XCTAssertEqual(backend.flushCount, 1)
    XCTAssertEqual(try memory.readUInt8(at: 0x5000), VirtioBlockStatus.ok.rawValue)
  }

  func testDiscardAndWriteZeroesValidateRangesAndZeroTheBackingStore() throws {
    let memory = ByteMemory(size: 0x9000)
    let layout = layout()
    let backend = InMemoryBlockBackend(capacitySectors: 16)
    try backend.writeBlocks(at: 0, bytes: [UInt8](repeating: 0xaa, count: 16 * 512))
    var device = try device()

    let segment = bytesLE64(1) + bytesLE32(2) + bytesLE32(0)
    try publishTwoPartRequest(
      memory: memory, layout: layout,
      readable: header(VirtioBlockRequestType.discard.rawValue) + segment,
      statusAddress: 0x5000)
    _ = try XCTUnwrap(device.processOne(queue: 0, layout: layout, memory: memory, backend: backend))
    XCTAssertEqual(try memory.readUInt8(at: 0x5000), VirtioBlockStatus.ok.rawValue)
    XCTAssertEqual(backend.discardLog, [VirtioBlockRange(sector: 1, sectorCount: 2)])
    XCTAssertEqual(try backend.readBlocks(at: 512, count: 1024), [UInt8](repeating: 0, count: 1024))

    try memory.writeBytes(at: descriptorTable, bytes: [UInt8](repeating: 0, count: 16 * 8))
    try backend.writeBlocks(at: 4 * 512, bytes: [UInt8](repeating: 0xbb, count: 1024))
    let zeroSegment = bytesLE64(4) + bytesLE32(2) + bytesLE32(1)
    try publishTwoPartRequest(
      memory: memory, layout: layout,
      readable: header(VirtioBlockRequestType.writeZeroes.rawValue) + zeroSegment,
      statusAddress: 0x5001)
    try memory.writeUInt16(at: layout.availableIndexAddress, value: 2)
    _ = try XCTUnwrap(device.processOne(queue: 0, layout: layout, memory: memory, backend: backend))
    XCTAssertEqual(try memory.readUInt8(at: 0x5001), VirtioBlockStatus.ok.rawValue)
    XCTAssertEqual(backend.writeZeroesLog, [VirtioBlockRange(sector: 4, sectorCount: 2, unmap: true)])
    XCTAssertEqual(try backend.readBlocks(at: 4 * 512, count: 1024), [UInt8](repeating: 0, count: 1024))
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
    _ = try XCTUnwrap(device.processOne(queue: 0, layout: layout, memory: memory, backend: backend))
    XCTAssertEqual(try memory.readUInt8(at: 0x5000), VirtioBlockStatus.ioError.rawValue)
    XCTAssertEqual(try backend.readBlocks(at: 0, count: 512), [UInt8](repeating: 0, count: 512))
  }

  func testUnknownRequestTypeIsUnsupportedButStillCompletes() throws {
    let memory = ByteMemory(size: 0x8000)
    let layout = layout()
    let backend = InMemoryBlockBackend(capacitySectors: 16)
    var device = try device()
    try publishTwoPartRequest(
      memory: memory, layout: layout, readable: header(0xffff), statusAddress: 0x5000)
    _ = try XCTUnwrap(device.processOne(queue: 0, layout: layout, memory: memory, backend: backend))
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
    XCTAssertNil(try device.processOne(queue: 0, layout: first, memory: memory, backend: backend))
    XCTAssertNotNil(try device.processOne(queue: 1, layout: second, memory: memory, backend: backend))
    XCTAssertEqual(backend.flushCount, 1)
    XCTAssertEqual(try memory.readUInt8(at: 0x5000), VirtioBlockStatus.ok.rawValue)
  }
}
