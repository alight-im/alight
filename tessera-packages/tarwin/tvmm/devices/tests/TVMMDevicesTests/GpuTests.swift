import XCTest
@testable import TVMMDevices

private final class RecordingGpuBackend: VirtioGpuBackend, @unchecked Sendable {
  var nextImage: UInt64 = 17
  var allocations: [(format: UInt32, width: UInt32, height: UInt32)] = []
  var destroyed: [UInt64] = []
  var destroyResult = true
  var pinAnswer: VirtioGpuBackingPinAnswer = .pinned(88)
  var pinnedSpans: [[VirtioGpuBackingSpan]] = []
  var unpinned: [UInt64] = []
  var transfers: [(image: UInt64, backing: UInt64, offset: UInt64, rect: VirtioGpuRect)] = []
  var transferResult = true
  var flushes: [(image: UInt64, rect: VirtioGpuRect)] = []
  var flushResult = true
  var scanouts: [(surface: UInt64, image: UInt64, rect: VirtioGpuRect)] = []
  var scanoutResult = true
  var cursorUpdates: [(surface: UInt64, image: UInt64, x: UInt32, y: UInt32, hotX: UInt32, hotY: UInt32)] = []
  var cursorUpdateResult = true
  var cursorMoves: [(surface: UInt64, x: UInt32, y: UInt32)] = []
  var cursorMoveResult = true
  var resetCalls = 0

  func gpuAllocateImage(format: UInt32, width: UInt32, height: UInt32) -> UInt64 {
    allocations.append((format, width, height))
    defer { nextImage += 1 }
    return nextImage
  }

  func gpuDestroyImage(_ image: UInt64) -> Bool {
    destroyed.append(image)
    return destroyResult
  }

  func gpuPinImageBacking(_ spans: [VirtioGpuBackingSpan]) -> VirtioGpuBackingPinAnswer {
    pinnedSpans.append(spans)
    return pinAnswer
  }

  func gpuUnpinImageBacking(_ token: UInt64) { unpinned.append(token) }

  func gpuTransferToImage(
    _ image: UInt64, backing: UInt64, offset: UInt64, rect: VirtioGpuRect
  ) -> Bool {
    transfers.append((image, backing, offset, rect))
    return transferResult
  }

  func gpuFlushImage(_ image: UInt64, rect: VirtioGpuRect) -> Bool {
    flushes.append((image, rect))
    return flushResult
  }

  func gpuSetScanout(_ surface: UInt64, image: UInt64, rect: VirtioGpuRect) -> Bool {
    scanouts.append((surface, image, rect))
    return scanoutResult
  }

  func gpuUpdateCursor(
    _ surface: UInt64, image: UInt64, x: UInt32, y: UInt32, hotX: UInt32, hotY: UInt32
  ) -> Bool {
    cursorUpdates.append((surface, image, x, y, hotX, hotY))
    return cursorUpdateResult
  }

  func gpuMoveCursor(_ surface: UInt64, x: UInt32, y: UInt32) -> Bool {
    cursorMoves.append((surface, x, y))
    return cursorMoveResult
  }

  func gpuResetDisplay() { resetCalls += 1 }
}

private func gpuHeader(_ operation: UInt32, fence: Bool = true, fenceID: UInt64 = 91) -> [UInt8] {
  bytesLE32(operation) + bytesLE32(fence ? 1 : 0) + bytesLE64(fence ? fenceID : 0)
    + bytesLE32(0) + bytesLE32(0)
}

private func gpuCreate(id: UInt32 = 2, width: UInt32 = 8, height: UInt32 = 8) -> [UInt8] {
  gpuHeader(0x101) + bytesLE32(id) + bytesLE32(1) + bytesLE32(width) + bytesLE32(height)
}

private func gpuResponseType(_ bytes: [UInt8]) -> UInt32 { le32(bytes[0..<4]) }

private func makeController() -> VirtioGpuController {
  VirtioGpuController(
    memoryLimit: 4096, maxImages: 2,
    scanouts: [VirtioGpuScanout(width: 64, height: 64, surface: 3)])
}

final class GpuTests: XCTestCase {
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

  private func publish(_ memory: ByteMemory, layout: SplitVirtqueueLayout, head: UInt16) throws {
    try memory.writeUInt16(at: layout.availableRingAddress(0), value: head)
    try memory.writeUInt16(at: layout.availableIndexAddress, value: 1)
  }

  private func initializedDevice() throws -> VirtioGpuDevice {
    guard var device = VirtioGpuDevice(
      memoryLimit: 4096, maxImages: 2,
      scanouts: [VirtioGpuScanout(width: 64, height: 64, surface: 3)])
    else { fatalError("valid GPU profile") }
    let backend = RecordingGpuBackend()
    try device.writeStatus(VirtioDeviceStatus.acknowledge.rawValue, backend: backend)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue,
      backend: backend)
    try device.selectFeatures(VirtioFeature.version1 | VirtioFeature.ringIndirectDescriptor)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue
        | VirtioDeviceStatus.featuresOK.rawValue,
      backend: backend)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue
        | VirtioDeviceStatus.featuresOK.rawValue | VirtioDeviceStatus.driverOK.rawValue,
      backend: backend)
    return device
  }

  func testDeviceProfileValidationConfigurationAndEvents() throws {
    let scanout = VirtioGpuScanout(width: 64, height: 64, surface: 3)
    XCTAssertNil(VirtioGpuDevice(memoryLimit: 0, maxImages: 1, scanouts: [scanout]))
    XCTAssertNil(VirtioGpuDevice(memoryLimit: 4096, maxImages: 0, scanouts: [scanout]))
    XCTAssertNil(VirtioGpuDevice(memoryLimit: 4096, maxImages: 1, scanouts: []))
    XCTAssertNil(
      VirtioGpuDevice(
        memoryLimit: 4096, maxImages: 1,
        scanouts: [scanout, VirtioGpuScanout(width: 64, height: 64, surface: 3)]))

    guard var device = VirtioGpuDevice(memoryLimit: 4096, maxImages: 1, scanouts: [scanout])
    else { return XCTFail("valid GPU profile") }
    XCTAssertEqual(VirtioGpuDevice.deviceID, 16)
    XCTAssertEqual(device.configurationBytes(), [UInt8](repeating: 0, count: 8) + [1, 0, 0, 0] + [UInt8](repeating: 0, count: 4))
    device.displayInfoChanged()
    XCTAssertEqual(device.configurationBytes(), [1, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0])
    device.clearEvents(1)
    XCTAssertEqual(device.events, 0)
  }

  func testDisplayInfoReplyUsesExactFenceAndScanoutGeometry() throws {
    var controller = makeController()
    let backend = RecordingGpuBackend()
    let reply = try XCTUnwrap(
      controller.control(gpuHeader(0x100), writableCapacity: 408, backend: backend))
    XCTAssertEqual(reply.count, 408)
    XCTAssertEqual(gpuResponseType(reply), 0x1101)
    XCTAssertEqual(le32(reply[4..<8]), 1)
    XCTAssertEqual(le64(reply[8..<16]), 91)
    XCTAssertEqual(le32(reply[32..<36]), 64)
    XCTAssertEqual(le32(reply[36..<40]), 64)
    XCTAssertEqual(le32(reply[40..<44]), 1)
    XCTAssertTrue(reply[44..<408].allSatisfy { $0 == 0 })

    let short = try XCTUnwrap(
      controller.control(gpuHeader(0x100), writableCapacity: 407, backend: backend))
    XCTAssertEqual(short.count, 24)
    XCTAssertEqual(gpuResponseType(short), 0x1205)
    XCTAssertNil(controller.control(Array(gpuHeader(0x100).dropLast()), writableCapacity: 408, backend: backend))
  }

  func testResourceBackingTransferFlushDetachAndDestroyOwnership() throws {
    var controller = makeController()
    let backend = RecordingGpuBackend()

    let created = try XCTUnwrap(
      controller.control(gpuCreate(), writableCapacity: 24, backend: backend))
    XCTAssertEqual(gpuResponseType(created), 0x1100)
    XCTAssertEqual(backend.allocations.count, 1)
    XCTAssertEqual(backend.allocations.first?.format, 1)
    XCTAssertEqual(backend.allocations.first?.width, 8)
    XCTAssertEqual(backend.allocations.first?.height, 8)
    XCTAssertEqual(controller.chargedBytes, 256)

    var attach = gpuHeader(0x106) + bytesLE32(2) + bytesLE32(1)
    attach += bytesLE64(0x7000) + bytesLE32(256) + bytesLE32(0)
    let attached = try XCTUnwrap(
      controller.control(attach, writableCapacity: 24, backend: backend))
    XCTAssertEqual(gpuResponseType(attached), 0x1100)
    XCTAssertEqual(backend.pinnedSpans, [[VirtioGpuBackingSpan(address: 0x7000, length: 256)]])
    XCTAssertEqual(controller.image(2)?.backingToken, 88)
    XCTAssertEqual(controller.image(2)?.backingBytes, 256)

    var transfer = gpuHeader(0x105)
    transfer += bytesLE32(0) + bytesLE32(0) + bytesLE32(8) + bytesLE32(8)
    transfer += bytesLE64(0) + bytesLE32(2) + bytesLE32(0)
    let copied = try XCTUnwrap(
      controller.control(transfer, writableCapacity: 24, backend: backend))
    XCTAssertEqual(gpuResponseType(copied), 0x1100)
    XCTAssertEqual(backend.transfers.count, 1)
    XCTAssertEqual(backend.transfers.first?.image, 17)
    XCTAssertEqual(backend.transfers.first?.backing, 88)

    var flush = gpuHeader(0x104)
    flush += bytesLE32(0) + bytesLE32(0) + bytesLE32(8) + bytesLE32(8)
    flush += bytesLE32(2) + bytesLE32(0)
    let flushed = try XCTUnwrap(
      controller.control(flush, writableCapacity: 24, backend: backend))
    XCTAssertEqual(gpuResponseType(flushed), 0x1100)
    XCTAssertEqual(backend.flushes.count, 1)

    let detach = gpuHeader(0x107) + bytesLE32(2) + bytesLE32(0)
    let detached = try XCTUnwrap(
      controller.control(detach, writableCapacity: 24, backend: backend))
    XCTAssertEqual(gpuResponseType(detached), 0x1100)
    XCTAssertEqual(backend.unpinned, [88])
    XCTAssertEqual(controller.image(2)?.backingToken, 0)

    let unref = gpuHeader(0x102) + bytesLE32(2) + bytesLE32(0)
    let destroyed = try XCTUnwrap(
      controller.control(unref, writableCapacity: 24, backend: backend))
    XCTAssertEqual(gpuResponseType(destroyed), 0x1100)
    XCTAssertEqual(backend.destroyed, [17])
    XCTAssertNil(controller.image(2))
    XCTAssertEqual(controller.chargedBytes, 0)
  }

  func testBackingPinFailureAndDestroyFailureCommitNothing() throws {
    var controller = makeController()
    let backend = RecordingGpuBackend()
    _ = controller.control(gpuCreate(), writableCapacity: 24, backend: backend)

    var attach = gpuHeader(0x106) + bytesLE32(2) + bytesLE32(1)
    attach += bytesLE64(0x7000) + bytesLE32(256) + bytesLE32(0)
    backend.pinAnswer = .invalid
    let invalid = try XCTUnwrap(
      controller.control(attach, writableCapacity: 24, backend: backend))
    XCTAssertEqual(gpuResponseType(invalid), 0x1205)
    XCTAssertEqual(controller.image(2)?.backingToken, 0)

    backend.pinAnswer = .exhausted
    let exhausted = try XCTUnwrap(
      controller.control(attach, writableCapacity: 24, backend: backend))
    XCTAssertEqual(gpuResponseType(exhausted), 0x1201)
    XCTAssertEqual(controller.image(2)?.backingToken, 0)

    backend.destroyResult = false
    let unref = gpuHeader(0x102) + bytesLE32(2) + bytesLE32(0)
    let destroyFailed = try XCTUnwrap(
      controller.control(unref, writableCapacity: 24, backend: backend))
    XCTAssertEqual(gpuResponseType(destroyFailed), 0x1200)
    XCTAssertNotNil(controller.image(2))
    XCTAssertEqual(controller.chargedBytes, 256)
  }

  func testCursorUpdateAndMoveUseOnlySixtyFourPixelResources() throws {
    var controller = VirtioGpuController(
      memoryLimit: 65_536, maxImages: 2,
      scanouts: [VirtioGpuScanout(width: 64, height: 64, surface: 3)])
    let backend = RecordingGpuBackend()
    _ = controller.control(gpuCreate(width: 64, height: 64), writableCapacity: 24, backend: backend)

    var update = gpuHeader(0x300)
    update += bytesLE32(0) + bytesLE32(11) + bytesLE32(13) + bytesLE32(0)
    update += bytesLE32(2) + bytesLE32(3) + bytesLE32(5) + bytesLE32(0)
    let updated = try XCTUnwrap(controller.cursor(update, backend: backend))
    XCTAssertEqual(gpuResponseType(updated), 0x1100)
    XCTAssertEqual(backend.cursorUpdates.count, 1)
    XCTAssertEqual(backend.cursorUpdates.first?.surface, 3)
    XCTAssertEqual(backend.cursorUpdates.first?.hotX, 3)
    XCTAssertTrue(controller.hostDisplayStateCommitted)

    var move = gpuHeader(0x301)
    move += bytesLE32(0) + bytesLE32(19) + bytesLE32(23) + bytesLE32(0)
    move += bytesLE32(99) + bytesLE32(88) + bytesLE32(77) + bytesLE32(66)
    let moved = try XCTUnwrap(controller.cursor(move, backend: backend))
    XCTAssertEqual(gpuResponseType(moved), 0x1100)
    XCTAssertEqual(backend.cursorMoves.count, 1)
    XCTAssertEqual(backend.cursorMoves.first?.surface, 3)
    XCTAssertEqual(backend.cursorMoves.first?.x, 19)
    XCTAssertEqual(backend.cursorMoves.first?.y, 23)

    var bad = move
    bad[24] = 9
    let badScanout = try XCTUnwrap(controller.cursor(bad, backend: backend))
    XCTAssertEqual(gpuResponseType(badScanout), 0x1202)
  }

  func testControlQueueCopiesReplyBeforeUsedPublication() throws {
    var device = try initializedDevice()
    let backend = RecordingGpuBackend()
    let memory = ByteMemory(size: 0x8000)
    let layout = layout()
    let command = gpuCreate()
    try memory.writeBytes(at: 0x4000, bytes: command)
    try descriptor(memory, index: 0, address: 0x4000, length: UInt32(command.count), flags: 1, next: 1)
    try descriptor(memory, index: 1, address: 0x5000, length: 24, flags: 2)
    try publish(memory, layout: layout, head: 0)

    let interrupt = try XCTUnwrap(
      device.processControl(layout: layout, memory: memory, backend: backend))
    XCTAssertTrue(interrupt)
    XCTAssertEqual(try memory.readUInt32(at: 0x5000), 0x1100)
    XCTAssertEqual(try memory.readUInt32(at: 0x5004), 1)
    XCTAssertEqual(try memory.readUInt64(at: 0x5008), 91)
    XCTAssertEqual(try memory.readUInt32(at: layout.usedRingAddress(0)), 0)
    XCTAssertEqual(try memory.readUInt32(at: layout.usedRingAddress(0) + 4), 24)
    XCTAssertEqual(try memory.readUInt16(at: layout.usedIndexAddress), 1)
    XCTAssertNil(try device.processControl(layout: layout, memory: memory, backend: backend))
  }

  func testShortResponseCapacityIsAQueueShapeViolation() throws {
    var device = try initializedDevice()
    let backend = RecordingGpuBackend()
    let memory = ByteMemory(size: 0x8000)
    let layout = layout()
    let command = gpuCreate()
    try memory.writeBytes(at: 0x4000, bytes: command)
    try descriptor(memory, index: 0, address: 0x4000, length: UInt32(command.count), flags: 1, next: 1)
    try descriptor(memory, index: 1, address: 0x5000, length: 16, flags: 2)
    try publish(memory, layout: layout, head: 0)

    XCTAssertThrowsError(
      try device.processControl(layout: layout, memory: memory, backend: backend)
    ) { error in
      XCTAssertEqual(error as? VirtioGpuError, .controlShapeInvalid)
    }
    XCTAssertEqual(try memory.readUInt16(at: layout.usedIndexAddress), 0)
  }

  func testResetTearsDownDisplayGenerationAndTransportState() throws {
    var device = try initializedDevice()
    let backend = RecordingGpuBackend()
    let memory = ByteMemory(size: 0x8000)
    let layout = layout()
    let command = gpuCreate()
    try memory.writeBytes(at: 0x4000, bytes: command)
    try descriptor(memory, index: 0, address: 0x4000, length: UInt32(command.count), flags: 1, next: 1)
    try descriptor(memory, index: 1, address: 0x5000, length: 24, flags: 2)
    try publish(memory, layout: layout, head: 0)
    _ = try device.processControl(layout: layout, memory: memory, backend: backend)
    XCTAssertEqual(device.controller.images.count, 1)

    device.displayInfoChanged()
    try device.writeStatus(0, backend: backend)
    XCTAssertEqual(backend.resetCalls, 1)
    XCTAssertEqual(device.events, 0)
    XCTAssertEqual(device.state.status, [])
    XCTAssertEqual(device.controller.images, [])
    XCTAssertEqual(device.controller.chargedBytes, 0)
    XCTAssertFalse(device.controller.hostDisplayStateCommitted)
    XCTAssertEqual(device.controlQueue.nextAvailableIndex, 0)
    XCTAssertEqual(device.controlQueue.nextUsedIndex, 0)
  }
}
