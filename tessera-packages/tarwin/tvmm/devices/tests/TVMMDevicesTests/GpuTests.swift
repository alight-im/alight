import XCTest
@testable import TVMMDevices

private final class RecordingGpuBackend: VirtioGpuBackend, @unchecked Sendable {
  var nextImage: UInt64 = 17
  var allocations: [(format: UInt32, width: UInt32, height: UInt32)] = []
  var destroyed: [UInt64] = []
  var destroyAnswer: VirtioGpuCommitAnswer = .committed
  var allocateAnswer: VirtioGpuAllocateAnswer?
  var pinAnswer: VirtioGpuBackingPinAnswer = .pinned(88)
  var pinnedSpans: [[VirtioGpuBackingSpan]] = []
  var unpinned: [UInt64] = []
  var transfers: [(image: UInt64, backing: UInt64, offset: UInt64, rect: VirtioGpuRect)] = []
  var transferAnswer: VirtioGpuCommitAnswer = .committed
  var flushes: [(image: UInt64, rect: VirtioGpuRect)] = []
  var flushAnswer: VirtioGpuCommitAnswer = .committed
  var scanouts: [(surface: UInt64, image: UInt64, rect: VirtioGpuRect)] = []
  var scanoutAnswer: VirtioGpuCommitAnswer = .committed
  var cursorUpdates: [(surface: UInt64, image: UInt64, x: UInt32, y: UInt32, hotX: UInt32, hotY: UInt32)] = []
  var cursorUpdateAnswer: VirtioGpuCommitAnswer = .committed
  var cursorMoves: [(surface: UInt64, x: UInt32, y: UInt32)] = []
  var cursorMoveAnswer: VirtioGpuCommitAnswer = .committed
  var resetCalls = 0

  func gpuAllocateImage(format: UInt32, width: UInt32, height: UInt32) -> VirtioGpuAllocateAnswer {
    allocations.append((format, width, height))
    if let allocateAnswer { return allocateAnswer }
    defer { nextImage += 1 }
    return .allocated(nextImage)
  }

  func gpuDestroyImage(_ image: UInt64) -> VirtioGpuCommitAnswer {
    destroyed.append(image)
    return destroyAnswer
  }

  func gpuPinImageBacking(_ spans: [VirtioGpuBackingSpan]) -> VirtioGpuBackingPinAnswer {
    pinnedSpans.append(spans)
    return pinAnswer
  }

  func gpuUnpinImageBacking(_ token: UInt64) { unpinned.append(token) }

  func gpuTransferToImage(
    _ image: UInt64, backing: UInt64, offset: UInt64, rect: VirtioGpuRect
  ) -> VirtioGpuCommitAnswer {
    transfers.append((image, backing, offset, rect))
    return transferAnswer
  }

  func gpuFlushImage(_ image: UInt64, rect: VirtioGpuRect) -> VirtioGpuCommitAnswer {
    flushes.append((image, rect))
    return flushAnswer
  }

  func gpuSetScanout(_ surface: UInt64, image: UInt64, rect: VirtioGpuRect) -> VirtioGpuCommitAnswer {
    scanouts.append((surface, image, rect))
    return scanoutAnswer
  }

  func gpuUpdateCursor(
    _ surface: UInt64, image: UInt64, x: UInt32, y: UInt32, hotX: UInt32, hotY: UInt32
  ) -> VirtioGpuCommitAnswer {
    cursorUpdates.append((surface, image, x, y, hotX, hotY))
    return cursorUpdateAnswer
  }

  func gpuMoveCursor(_ surface: UInt64, x: UInt32, y: UInt32) -> VirtioGpuCommitAnswer {
    cursorMoves.append((surface, x, y))
    return cursorMoveAnswer
  }

  func gpuResetDisplay() { resetCalls += 1 }
}

extension VirtioGpuController {
  /// The reply bytes of one control command, or nil for a shape violation.
  /// Tests of definite outcomes never wait; the retention tests below use
  /// the wait-capable entry point directly.
  mutating func controlReply(
    _ command: [UInt8], writableCapacity: UInt64, backend: any VirtioGpuBackend,
    edidNegotiated: Bool = false
  ) -> [UInt8]? {
    guard case .reply(let bytes) = control(
      command, writableCapacity: writableCapacity, backend: backend,
      edidNegotiated: edidNegotiated)
    else { return nil }
    return bytes
  }

  mutating func cursorReply(_ command: [UInt8], backend: any VirtioGpuBackend) -> [UInt8]? {
    guard case .reply(let bytes) = cursor(command, backend: backend) else { return nil }
    return bytes
  }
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

  private func wideLayout() -> SplitVirtqueueLayout {
    guard let layout = SplitVirtqueueLayout(
      queueSize: 8, descriptorTable: 0x1000, driverArea: 0x2000, deviceArea: 0x3000)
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
      memoryLimit: 65_536, maxImages: 2,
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
      controller.controlReply(gpuHeader(0x100), writableCapacity: 408, backend: backend))
    XCTAssertEqual(reply.count, 408)
    XCTAssertEqual(gpuResponseType(reply), 0x1101)
    XCTAssertEqual(le32(reply[4..<8]), 1)
    XCTAssertEqual(le64(reply[8..<16]), 91)
    XCTAssertEqual(le32(reply[32..<36]), 64)
    XCTAssertEqual(le32(reply[36..<40]), 64)
    XCTAssertEqual(le32(reply[40..<44]), 1)
    XCTAssertTrue(reply[44..<408].allSatisfy { $0 == 0 })

    let short = try XCTUnwrap(
      controller.controlReply(gpuHeader(0x100), writableCapacity: 407, backend: backend))
    XCTAssertEqual(short.count, 24)
    XCTAssertEqual(gpuResponseType(short), 0x1205)
    XCTAssertNil(controller.controlReply(Array(gpuHeader(0x100).dropLast()), writableCapacity: 408, backend: backend))
  }

  func testResourceBackingTransferFlushDetachAndDestroyOwnership() throws {
    var controller = makeController()
    let backend = RecordingGpuBackend()

    let created = try XCTUnwrap(
      controller.controlReply(gpuCreate(), writableCapacity: 24, backend: backend))
    XCTAssertEqual(gpuResponseType(created), 0x1100)
    XCTAssertEqual(backend.allocations.count, 1)
    XCTAssertEqual(backend.allocations.first?.format, 1)
    XCTAssertEqual(backend.allocations.first?.width, 8)
    XCTAssertEqual(backend.allocations.first?.height, 8)
    XCTAssertEqual(controller.chargedBytes, 256)

    var attach = gpuHeader(0x106) + bytesLE32(2) + bytesLE32(1)
    attach += bytesLE64(0x7000) + bytesLE32(256) + bytesLE32(0)
    let attached = try XCTUnwrap(
      controller.controlReply(attach, writableCapacity: 24, backend: backend))
    XCTAssertEqual(gpuResponseType(attached), 0x1100)
    XCTAssertEqual(backend.pinnedSpans, [[VirtioGpuBackingSpan(address: 0x7000, length: 256)]])
    XCTAssertEqual(controller.image(2)?.backingToken, 88)
    XCTAssertEqual(controller.image(2)?.backingBytes, 256)

    var transfer = gpuHeader(0x105)
    transfer += bytesLE32(0) + bytesLE32(0) + bytesLE32(8) + bytesLE32(8)
    transfer += bytesLE64(0) + bytesLE32(2) + bytesLE32(0)
    let copied = try XCTUnwrap(
      controller.controlReply(transfer, writableCapacity: 24, backend: backend))
    XCTAssertEqual(gpuResponseType(copied), 0x1100)
    XCTAssertEqual(backend.transfers.count, 1)
    XCTAssertEqual(backend.transfers.first?.image, 17)
    XCTAssertEqual(backend.transfers.first?.backing, 88)

    var flush = gpuHeader(0x104)
    flush += bytesLE32(0) + bytesLE32(0) + bytesLE32(8) + bytesLE32(8)
    flush += bytesLE32(2) + bytesLE32(0)
    let flushed = try XCTUnwrap(
      controller.controlReply(flush, writableCapacity: 24, backend: backend))
    XCTAssertEqual(gpuResponseType(flushed), 0x1100)
    XCTAssertEqual(backend.flushes.count, 1)

    let detach = gpuHeader(0x107) + bytesLE32(2) + bytesLE32(0)
    let detached = try XCTUnwrap(
      controller.controlReply(detach, writableCapacity: 24, backend: backend))
    XCTAssertEqual(gpuResponseType(detached), 0x1100)
    XCTAssertEqual(backend.unpinned, [88])
    XCTAssertEqual(controller.image(2)?.backingToken, 0)

    let unref = gpuHeader(0x102) + bytesLE32(2) + bytesLE32(0)
    let destroyed = try XCTUnwrap(
      controller.controlReply(unref, writableCapacity: 24, backend: backend))
    XCTAssertEqual(gpuResponseType(destroyed), 0x1100)
    XCTAssertEqual(backend.destroyed, [17])
    XCTAssertNil(controller.image(2))
    XCTAssertEqual(controller.chargedBytes, 0)
  }

  func testBackingPinFailureAndDestroyFailureCommitNothing() throws {
    var controller = makeController()
    let backend = RecordingGpuBackend()
    _ = controller.controlReply(gpuCreate(), writableCapacity: 24, backend: backend)

    var attach = gpuHeader(0x106) + bytesLE32(2) + bytesLE32(1)
    attach += bytesLE64(0x7000) + bytesLE32(256) + bytesLE32(0)
    backend.pinAnswer = .invalid
    let invalid = try XCTUnwrap(
      controller.controlReply(attach, writableCapacity: 24, backend: backend))
    XCTAssertEqual(gpuResponseType(invalid), 0x1205)
    XCTAssertEqual(controller.image(2)?.backingToken, 0)

    backend.pinAnswer = .exhausted
    let exhausted = try XCTUnwrap(
      controller.controlReply(attach, writableCapacity: 24, backend: backend))
    XCTAssertEqual(gpuResponseType(exhausted), 0x1201)
    XCTAssertEqual(controller.image(2)?.backingToken, 0)

    backend.destroyAnswer = .failed
    let unref = gpuHeader(0x102) + bytesLE32(2) + bytesLE32(0)
    let destroyFailed = try XCTUnwrap(
      controller.controlReply(unref, writableCapacity: 24, backend: backend))
    XCTAssertEqual(gpuResponseType(destroyFailed), 0x1200)
    XCTAssertNotNil(controller.image(2))
    XCTAssertEqual(controller.chargedBytes, 256)
  }

  func testCursorUpdateAndMoveUseOnlySixtyFourPixelResources() throws {
    var controller = VirtioGpuController(
      memoryLimit: 65_536, maxImages: 2,
      scanouts: [VirtioGpuScanout(width: 64, height: 64, surface: 3)])
    let backend = RecordingGpuBackend()
    _ = controller.controlReply(gpuCreate(width: 64, height: 64), writableCapacity: 24, backend: backend)

    var update = gpuHeader(0x300)
    update += bytesLE32(0) + bytesLE32(11) + bytesLE32(13) + bytesLE32(0)
    update += bytesLE32(2) + bytesLE32(3) + bytesLE32(5) + bytesLE32(0)
    let updated = try XCTUnwrap(controller.cursorReply(update, backend: backend))
    XCTAssertEqual(gpuResponseType(updated), 0x1100)
    XCTAssertEqual(backend.cursorUpdates.count, 1)
    XCTAssertEqual(backend.cursorUpdates.first?.surface, 3)
    XCTAssertEqual(backend.cursorUpdates.first?.hotX, 3)
    XCTAssertTrue(controller.hostDisplayStateCommitted)

    var move = gpuHeader(0x301)
    move += bytesLE32(0) + bytesLE32(19) + bytesLE32(23) + bytesLE32(0)
    move += bytesLE32(99) + bytesLE32(88) + bytesLE32(77) + bytesLE32(66)
    let moved = try XCTUnwrap(controller.cursorReply(move, backend: backend))
    XCTAssertEqual(gpuResponseType(moved), 0x1100)
    XCTAssertEqual(backend.cursorMoves.count, 1)
    XCTAssertEqual(backend.cursorMoves.first?.surface, 3)
    XCTAssertEqual(backend.cursorMoves.first?.x, 19)
    XCTAssertEqual(backend.cursorMoves.first?.y, 23)

    var bad = move
    bad[24] = 9
    let badScanout = try XCTUnwrap(controller.cursorReply(bad, backend: backend))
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

    let outcome = try device.processControl(layout: layout, memory: memory, backend: backend)
    XCTAssertEqual(outcome, .completed(interrupt: true))
    XCTAssertEqual(try memory.readUInt32(at: 0x5000), 0x1100)
    XCTAssertEqual(try memory.readUInt32(at: 0x5004), 1)
    XCTAssertEqual(try memory.readUInt64(at: 0x5008), 91)
    XCTAssertEqual(try memory.readUInt32(at: layout.usedRingAddress(0)), 0)
    XCTAssertEqual(try memory.readUInt32(at: layout.usedRingAddress(0) + 4), 24)
    XCTAssertEqual(try memory.readUInt16(at: layout.usedIndexAddress), 1)
    XCTAssertEqual(
      try device.processControl(layout: layout, memory: memory, backend: backend), .idle)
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

  private func postControlChain(
    _ memory: ByteMemory, layout: SplitVirtqueueLayout,
    command: [UInt8], descriptorIndex: Int, availableIndex: UInt16
  ) throws {
    let commandAddress = UInt64(0x4000 + descriptorIndex * 0x400)
    let replyAddress = UInt64(0x5000 + descriptorIndex * 0x400)
    try memory.writeBytes(at: commandAddress, bytes: command)
    try descriptor(
      memory, index: descriptorIndex * 2, address: commandAddress,
      length: UInt32(command.count), flags: 1, next: UInt16(descriptorIndex * 2 + 1))
    try descriptor(
      memory, index: descriptorIndex * 2 + 1, address: replyAddress, length: 24, flags: 2)
    try memory.writeUInt16(
      at: layout.availableRingAddress(Int(availableIndex)), value: UInt16(descriptorIndex * 2))
    try memory.writeUInt16(at: layout.availableIndexAddress, value: availableIndex + 1)
  }

  private func createdTransferCommand() -> [UInt8] {
    var transfer = gpuHeader(0x105)
    transfer += bytesLE32(0) + bytesLE32(0) + bytesLE32(8) + bytesLE32(8)
    transfer += bytesLE64(0) + bytesLE32(2) + bytesLE32(0)
    return transfer
  }

  private func createAndAttach(_ device: inout VirtioGpuDevice, layout: SplitVirtqueueLayout,
    memory: ByteMemory, backend: RecordingGpuBackend) throws
  {
    var index: UInt16 = 0
    for command in [gpuCreate(), gpuHeader(0x106) + bytesLE32(2) + bytesLE32(1)
      + bytesLE64(0x7000) + bytesLE32(256) + bytesLE32(0)]
    {
      try postControlChain(
        memory, layout: layout, command: command, descriptorIndex: Int(index), availableIndex: index)
      index += 1
      _ = try device.processControl(layout: layout, memory: memory, backend: backend)
    }
    XCTAssertEqual(device.controller.image(2)?.backingToken, 88)
  }

  func testTransferWaitRetainsChainWithImmutableCommandSnapshot() throws {
    var device = try initializedDevice()
    let backend = RecordingGpuBackend()
    let memory = ByteMemory(size: 0x8000)
    let layout = wideLayout()
    try createAndAttach(&device, layout: layout, memory: memory, backend: backend)

    let transfer = createdTransferCommand()
    try postControlChain(
      memory, layout: layout, command: transfer, descriptorIndex: 2, availableIndex: 2)
    backend.transferAnswer = .wait
    XCTAssertEqual(
      try device.processControl(layout: layout, memory: memory, backend: backend), .waiting)
    // Nothing committed and nothing published: the frame copy never changed hands.
    XCTAssertEqual(backend.transfers.count, 1)
    XCTAssertEqual(try memory.readUInt16(at: layout.usedIndexAddress), 2)

    // Guest mutation of the chain memory after the first attempt cannot
    // change the operation the device retries.
    try memory.writeBytes(at: 0x4000 + 2 * 0x400, bytes: [UInt8](repeating: 0, count: transfer.count))
    backend.transferAnswer = .committed
    XCTAssertEqual(
      try device.processControl(layout: layout, memory: memory, backend: backend),
      .completed(interrupt: true))
    XCTAssertEqual(backend.transfers.count, 2)
    XCTAssertEqual(backend.transfers.last?.rect.width, 8)
    XCTAssertEqual(try memory.readUInt32(at: 0x5000 + 2 * 0x400), 0x1100)
    XCTAssertEqual(try memory.readUInt16(at: layout.usedIndexAddress), 3)
  }

  func testWaitingHeadBlocksYoungerControlChains() throws {
    var device = try initializedDevice()
    let backend = RecordingGpuBackend()
    let memory = ByteMemory(size: 0x8000)
    let layout = wideLayout()
    try createAndAttach(&device, layout: layout, memory: memory, backend: backend)

    try postControlChain(
      memory, layout: layout, command: createdTransferCommand(), descriptorIndex: 2,
      availableIndex: 2)
    try postControlChain(
      memory, layout: layout, command: gpuCreate(id: 3), descriptorIndex: 3, availableIndex: 3)
    backend.transferAnswer = .wait
    XCTAssertEqual(
      try device.processControl(layout: layout, memory: memory, backend: backend), .waiting)
    // A younger chain may not pass the retained head: no second image exists
    // and no further allocation attempt was made.
    let allocationsBefore = backend.allocations.count
    XCTAssertEqual(
      try device.processControl(layout: layout, memory: memory, backend: backend), .waiting)
    XCTAssertEqual(backend.allocations.count, allocationsBefore)
    XCTAssertNil(device.controller.image(3))
    XCTAssertEqual(try memory.readUInt16(at: layout.usedIndexAddress), 2)

    backend.transferAnswer = .committed
    XCTAssertEqual(
      try device.processControl(layout: layout, memory: memory, backend: backend),
      .completed(interrupt: true))
    XCTAssertEqual(
      try device.processControl(layout: layout, memory: memory, backend: backend),
      .completed(interrupt: true))
    XCTAssertNotNil(device.controller.image(3))
    XCTAssertEqual(try memory.readUInt16(at: layout.usedIndexAddress), 4)
  }

  func testAllocateWaitCommitsNothingAndRetriesWholeCommand() throws {
    var device = try initializedDevice()
    let backend = RecordingGpuBackend()
    let memory = ByteMemory(size: 0x8000)
    let layout = layout()
    try postControlChain(
      memory, layout: layout, command: gpuCreate(), descriptorIndex: 0, availableIndex: 0)
    backend.allocateAnswer = .wait
    XCTAssertEqual(
      try device.processControl(layout: layout, memory: memory, backend: backend), .waiting)
    XCTAssertNil(device.controller.image(2))
    XCTAssertEqual(device.controller.chargedBytes, 0)
    XCTAssertEqual(try memory.readUInt16(at: layout.usedIndexAddress), 0)

    backend.allocateAnswer = nil
    XCTAssertEqual(
      try device.processControl(layout: layout, memory: memory, backend: backend),
      .completed(interrupt: true))
    // Exactly one image exists: the retried command is the same operation,
    // not a second creation.
    XCTAssertEqual(device.controller.images.count, 1)
    XCTAssertEqual(device.controller.image(2)?.width, 8)
    XCTAssertEqual(device.controller.chargedBytes, 256)
    XCTAssertEqual(try memory.readUInt16(at: layout.usedIndexAddress), 1)
  }

  func testResetCancelsARetainedCommandWithoutHostEffect() throws {
    var device = try initializedDevice()
    let backend = RecordingGpuBackend()
    let memory = ByteMemory(size: 0x8000)
    let layout = layout()
    try postControlChain(
      memory, layout: layout, command: gpuCreate(), descriptorIndex: 0, availableIndex: 0)
    backend.allocateAnswer = .wait
    XCTAssertEqual(
      try device.processControl(layout: layout, memory: memory, backend: backend), .waiting)
    let allocationAttempts = backend.allocations.count

    // Mutating the chain memory distinguishes a retry of the retained
    // snapshot, which must never happen again, from any later driver
    // publication in the next reset generation.
    try memory.writeBytes(at: 0x4000, bytes: [UInt8](repeating: 0, count: 40))
    try device.writeStatus(0, backend: backend)
    backend.allocateAnswer = nil
    _ = try device.processControl(layout: layout, memory: memory, backend: backend)
    // The reset generation forgot the retained command: no late commit of
    // the pre-reset snapshot exists, whatever the next generation posts.
    XCTAssertEqual(backend.allocations.count, allocationAttempts)
    XCTAssertEqual(device.controller.images, [])
    XCTAssertEqual(device.controller.chargedBytes, 0)
  }

  func testCursorWaitRetainsCommandUntilDisplayServiceCommits() throws {
    var device = try initializedDevice()
    let backend = RecordingGpuBackend()
    let memory = ByteMemory(size: 0x8000)
    let layout = layout()
    let create = gpuCreate(width: 64, height: 64)
    try postControlChain(
      memory, layout: layout, command: create, descriptorIndex: 0, availableIndex: 0)
    _ = try device.processControl(layout: layout, memory: memory, backend: backend)

    var update = gpuHeader(0x300)
    update += bytesLE32(0) + bytesLE32(11) + bytesLE32(13) + bytesLE32(0)
    update += bytesLE32(2) + bytesLE32(3) + bytesLE32(5) + bytesLE32(0)
    try memory.writeBytes(at: 0x6000, bytes: update)
    try descriptor(memory, index: 0, address: 0x6000, length: UInt32(update.count), flags: 1, next: 1)
    try descriptor(memory, index: 1, address: 0x6800, length: 24, flags: 2)
    // The cursor queue's driver area is a second layout in this test memory.
    try memory.writeUInt16(at: layout.availableRingAddress(0), value: 0)
    try memory.writeUInt16(at: layout.availableIndexAddress, value: 1)

    backend.cursorUpdateAnswer = .wait
    XCTAssertEqual(
      try device.processCursor(layout: layout, memory: memory, backend: backend), .waiting)
    XCTAssertEqual(backend.cursorUpdates.count, 1)
    XCTAssertFalse(device.controller.hostDisplayStateCommitted)

    backend.cursorUpdateAnswer = .committed
    XCTAssertEqual(
      try device.processCursor(layout: layout, memory: memory, backend: backend),
      .completed(interrupt: true))
    XCTAssertEqual(backend.cursorUpdates.count, 2)
    XCTAssertTrue(device.controller.hostDisplayStateCommitted)
    XCTAssertEqual(try memory.readUInt32(at: 0x6800), 0x1100)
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

  private func initializedPackedDevice() throws -> VirtioGpuDevice {
    guard var device = VirtioGpuDevice(
      memoryLimit: 65_536, maxImages: 2,
      scanouts: [VirtioGpuScanout(width: 64, height: 64, surface: 3)],
      commonFeatures: VirtioFeature.ringIndirectDescriptor | VirtioFeature.ringEventIndex
        | VirtioFeature.ringPacked)
    else { fatalError("valid GPU profile") }
    let backend = RecordingGpuBackend()
    try device.writeStatus(VirtioDeviceStatus.acknowledge.rawValue, backend: backend)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue,
      backend: backend)
    try device.selectFeatures(
      VirtioFeature.version1 | VirtioFeature.ringIndirectDescriptor
        | VirtioFeature.ringEventIndex | VirtioFeature.ringPacked)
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

  private func publishPackedControl(
    _ memory: ByteMemory, command: [UInt8], outputCapacity: UInt32 = 24
  ) throws {
    try memory.writeBytes(at: 0x4000, bytes: command)
    try packedDescriptor(
      memory, index: 0, address: 0x4000, length: UInt32(command.count), id: 0,
      flags: VirtioPackedDescriptorFlag.available | VirtioPackedDescriptorFlag.next)
    try packedDescriptor(
      memory, index: 1, address: 0x5000, length: outputCapacity, id: 0x51,
      flags: VirtioPackedDescriptorFlag.available | VirtioPackedDescriptorFlag.write)
  }

  func testPackedControlPublishesReplyInTheListsFirstRingEntry() throws {
    var device = try initializedPackedDevice()
    let backend = RecordingGpuBackend()
    let memory = ByteMemory(size: 0x8000)
    let layout = packedLayout()
    try publishPackedControl(memory, command: gpuCreate())

    XCTAssertEqual(
      try device.processControlPacked(layout: layout, memory: memory, backend: backend),
      .completed(interrupt: true))
    XCTAssertEqual(backend.allocations.count, 1)
    XCTAssertEqual(device.controller.image(2)?.width, 8)
    XCTAssertEqual(try memory.readUInt32(at: 0x5000), 0x1100)
    XCTAssertEqual(try memory.readUInt32(at: layout.descriptorAddress(0) + 8), 24)
    XCTAssertEqual(try memory.readUInt16(at: layout.descriptorAddress(0) + 12), 0x51)
    XCTAssertEqual(
      try memory.readUInt16(at: layout.descriptorAddress(0) + 14),
      VirtioPackedDescriptorFlag.available | VirtioPackedDescriptorFlag.used
        | VirtioPackedDescriptorFlag.write)
    XCTAssertEqual(device.packedControlQueue.nextAvailableIndex, 2)
  }

  func testPackedControlWaitRetriesTheImmutableCommandSnapshot() throws {
    var device = try initializedPackedDevice()
    let backend = RecordingGpuBackend()
    let memory = ByteMemory(size: 0x8000)
    let layout = packedLayout()
    let command = gpuCreate()
    try publishPackedControl(memory, command: command)
    backend.allocateAnswer = .wait

    XCTAssertEqual(
      try device.processControlPacked(layout: layout, memory: memory, backend: backend), .waiting)
    XCTAssertNil(device.controller.image(2))
    try memory.writeBytes(at: 0x4000, bytes: [UInt8](repeating: 0, count: command.count))

    backend.allocateAnswer = nil
    XCTAssertEqual(
      try device.processControlPacked(layout: layout, memory: memory, backend: backend),
      .completed(interrupt: true))
    XCTAssertEqual(device.controller.images.count, 1)
    XCTAssertEqual(device.controller.image(2)?.height, 8)
    XCTAssertEqual(try memory.readUInt32(at: 0x5000), 0x1100)
  }

  func testControlQueueResetCancelsRetainedPreCommitCommand() throws {
    guard var device = VirtioGpuDevice(
      memoryLimit: 65_536, maxImages: 2,
      scanouts: [VirtioGpuScanout(width: 64, height: 64, surface: 3)],
      commonFeatures: VirtioFeature.ringIndirectDescriptor | VirtioFeature.ringEventIndex
        | VirtioFeature.ringReset)
    else { return XCTFail("valid GPU profile") }
    try device.selectFeatures(
      VirtioFeature.version1 | VirtioFeature.ringIndirectDescriptor
        | VirtioFeature.ringReset)
    let backend = RecordingGpuBackend()
    let memory = ByteMemory(size: 0x8000)
    let layout = layout()
    let command = gpuCreate()
    try memory.writeBytes(at: 0x4000, bytes: command)
    try descriptor(
      memory, index: 0, address: 0x4000, length: UInt32(command.count), flags: 1, next: 1)
    try descriptor(memory, index: 1, address: 0x5000, length: 256, flags: 2)
    try publish(memory, layout: layout, head: 0)
    backend.allocateAnswer = .wait

    XCTAssertEqual(
      try device.processControl(layout: layout, memory: memory, backend: backend), .waiting)
    XCTAssertEqual(device.controlQueue.nextAvailableIndex, 1)
    XCTAssertEqual(backend.allocations.count, 1)
    XCTAssertNil(device.controller.image(2))

    try device.resetControlQueue()
    XCTAssertEqual(device.controlQueue.nextAvailableIndex, 0)
    XCTAssertEqual(device.packedControlQueue.nextAvailableIndex, 0)
    XCTAssertEqual(backend.resetCalls, 0)
    XCTAssertNil(device.controller.image(2))

    backend.allocateAnswer = nil
    XCTAssertEqual(
      try device.processControl(layout: layout, memory: memory, backend: backend),
      .completed(interrupt: true))
    XCTAssertEqual(backend.allocations.count, 2)
    XCTAssertEqual(device.controller.image(2)?.width, 8)
    XCTAssertEqual(try memory.readUInt32(at: 0x5000), 0x1100)

    var unnegotiated = try initializedDevice()
    XCTAssertThrowsError(try unnegotiated.resetControlQueue()) { error in
      XCTAssertEqual(error as? VirtioGpuError, .ringResetNotNegotiated)
    }
  }

  func testGpuServiceRefusesTheRingModeFeatureNegotiationDidNotSelect() throws {
    let memory = ByteMemory(size: 0x8000)
    var splitOnly = try initializedDevice()
    XCTAssertThrowsError(
      try splitOnly.processControlPacked(layout: packedLayout(), memory: memory,
        backend: RecordingGpuBackend())
    ) { error in
      XCTAssertEqual(error as? VirtioGpuError, .ringModeNotNegotiated)
    }

    var packed = try initializedPackedDevice()
    XCTAssertThrowsError(
      try packed.processControl(layout: layout(), memory: memory, backend: RecordingGpuBackend())
    ) { error in
      XCTAssertEqual(error as? VirtioGpuError, .ringModeNotNegotiated)
    }
  }

  // MARK: EDID (virtio 1.3 section 5.7, VIRTIO_GPU_F_EDID)

  private func edidBlob() -> [UInt8] {
    // The fixed 128-byte base block of a VESA EDID: header, vendor and
    // timing data are opaque to the device, which transports exact bytes.
    var blob = [UInt8](repeating: 0, count: 128)
    blob[0] = 0x00
    blob[1] = 0xff
    blob[7] = 0x00
    blob[18] = 1
    blob[19] = 4
    return blob
  }

  private func edidController() -> VirtioGpuController {
    VirtioGpuController(
      memoryLimit: 65_536, maxImages: 2,
      scanouts: [
        VirtioGpuScanout(width: 64, height: 64, surface: 3, edid: edidBlob()),
        VirtioGpuScanout(width: 32, height: 32, surface: 4),
      ])
  }

  private func edidCommand(scanout: UInt32, padding: UInt32 = 0) -> [UInt8] {
    gpuHeader(0x010a) + bytesLE32(scanout) + bytesLE32(padding)
  }

  func testEdidFeatureIsOfferedOnlyByEdidDevices() throws {
    let scanout = VirtioGpuScanout(width: 64, height: 64, surface: 3, edid: edidBlob())
    guard let plain = VirtioGpuDevice(memoryLimit: 4096, maxImages: 1, scanouts: [scanout]),
      var offering = VirtioGpuDevice(
        memoryLimit: 4096, maxImages: 1, scanouts: [scanout], edid: true)
    else { return XCTFail("valid GPU profiles") }
    XCTAssertEqual(plain.state.offeredFeatures & VirtioGpuFeature.edid, 0)
    XCTAssertNotEqual(offering.state.offeredFeatures & VirtioGpuFeature.edid, 0)

    var plainSelection = plain
    XCTAssertThrowsError(
      try plainSelection.selectFeatures(VirtioFeature.version1 | VirtioGpuFeature.edid)
    ) { error in
      XCTAssertEqual(error as? VirtioDeviceStateError, .unofferedFeature)
    }
    XCTAssertNoThrow(
      try offering.selectFeatures(VirtioFeature.version1 | VirtioGpuFeature.edid))

    // An EDID field beyond virtio's fixed 1024 bytes cannot be represented
    // on the wire, so the construction is invalid rather than truncated.
    let oversized = VirtioGpuScanout(
      width: 64, height: 64, surface: 3, edid: [UInt8](repeating: 0, count: 1025))
    XCTAssertNil(VirtioGpuDevice(memoryLimit: 4096, maxImages: 1, scanouts: [oversized]))
  }

  func testGetEdidReturnsTheScanoutBlobInTheFixedWidthResponse() throws {
    var controller = edidController()
    let backend = RecordingGpuBackend()
    let reply = try XCTUnwrap(
      controller.controlReply(
        edidCommand(scanout: 0), writableCapacity: VirtioGpuWire.edidResponseBytes,
        backend: backend, edidNegotiated: true))
    XCTAssertEqual(reply.count, 1056)
    XCTAssertEqual(gpuResponseType(reply), 0x1104)
    XCTAssertEqual(le32(reply[4..<8]), 1)
    XCTAssertEqual(le64(reply[8..<16]), 91)
    XCTAssertEqual(le32(reply[24..<28]), 128)
    XCTAssertEqual(le32(reply[28..<32]), 0)
    XCTAssertEqual(Array(reply[32..<160]), edidBlob())
    XCTAssertTrue(reply[160...].allSatisfy { $0 == 0 })
  }

  func testGetEdidWithoutDisplayDataAnswersAnEmptyBlob() throws {
    var controller = edidController()
    let backend = RecordingGpuBackend()
    let reply = try XCTUnwrap(
      controller.controlReply(
        edidCommand(scanout: 1), writableCapacity: VirtioGpuWire.edidResponseBytes,
        backend: backend, edidNegotiated: true))
    XCTAssertEqual(reply.count, 1056)
    XCTAssertEqual(gpuResponseType(reply), 0x1104)
    XCTAssertEqual(le32(reply[24..<28]), 0)
    XCTAssertTrue(reply[28...].allSatisfy { $0 == 0 })
  }

  func testGetEdidRejectsInvalidScanoutReservedBytesAndShortCapacity() throws {
    var controller = edidController()
    let backend = RecordingGpuBackend()

    let badScanout = try XCTUnwrap(
      controller.controlReply(
        edidCommand(scanout: 2), writableCapacity: VirtioGpuWire.edidResponseBytes,
        backend: backend, edidNegotiated: true))
    XCTAssertEqual(gpuResponseType(badScanout), 0x1202)

    let reserved = try XCTUnwrap(
      controller.controlReply(
        edidCommand(scanout: 0, padding: 1), writableCapacity: VirtioGpuWire.edidResponseBytes,
        backend: backend, edidNegotiated: true))
    XCTAssertEqual(gpuResponseType(reserved), 0x1205)

    let truncated = try XCTUnwrap(
      controller.controlReply(
        Array(edidCommand(scanout: 0).dropLast(4)),
        writableCapacity: VirtioGpuWire.edidResponseBytes, backend: backend,
        edidNegotiated: true))
    XCTAssertEqual(gpuResponseType(truncated), 0x1205)

    let shortWritable = try XCTUnwrap(
      controller.controlReply(
        edidCommand(scanout: 0), writableCapacity: VirtioGpuWire.edidResponseBytes - 1,
        backend: backend, edidNegotiated: true))
    XCTAssertEqual(gpuResponseType(shortWritable), 0x1205)
    XCTAssertEqual(shortWritable.count, 24)
  }

  func testGetEdidWithoutTheNegotiatedFeatureIsUnsupported() throws {
    var controller = edidController()
    let backend = RecordingGpuBackend()
    let reply = try XCTUnwrap(
      controller.controlReply(
        edidCommand(scanout: 0), writableCapacity: VirtioGpuWire.edidResponseBytes,
        backend: backend))
    XCTAssertEqual(reply.count, 24)
    XCTAssertEqual(gpuResponseType(reply), 0x1200)
  }

  func testGetEdidThroughTheControlQueuePublishesTheWholeStructure() throws {
    guard var device = VirtioGpuDevice(
      memoryLimit: 65_536, maxImages: 2,
      scanouts: [VirtioGpuScanout(width: 64, height: 64, surface: 3, edid: edidBlob())],
      edid: true)
    else { return XCTFail("valid GPU profile") }
    let backend = RecordingGpuBackend()
    try device.writeStatus(VirtioDeviceStatus.acknowledge.rawValue, backend: backend)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue,
      backend: backend)
    try device.selectFeatures(
      VirtioFeature.version1 | VirtioFeature.ringIndirectDescriptor | VirtioGpuFeature.edid)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue
        | VirtioDeviceStatus.featuresOK.rawValue,
      backend: backend)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue
        | VirtioDeviceStatus.featuresOK.rawValue | VirtioDeviceStatus.driverOK.rawValue,
      backend: backend)

    let memory = ByteMemory(size: 0x8000)
    let layout = layout()
    let command = edidCommand(scanout: 0)
    try memory.writeBytes(at: 0x4000, bytes: command)
    try descriptor(memory, index: 0, address: 0x4000, length: UInt32(command.count), flags: 1, next: 1)
    try descriptor(memory, index: 1, address: 0x5000, length: 1056, flags: 2)
    try publish(memory, layout: layout, head: 0)

    XCTAssertEqual(
      try device.processControl(layout: layout, memory: memory, backend: backend),
      .completed(interrupt: true))
    XCTAssertEqual(try memory.readUInt32(at: 0x5000), 0x1104)
    XCTAssertEqual(try memory.readUInt32(at: 0x5000 + 24), 128)
    XCTAssertEqual(try memory.readUInt8(at: 0x5000 + 32 + 1), 0xff)
    XCTAssertEqual(try memory.readUInt8(at: 0x5000 + 1056 - 1), 0)
    XCTAssertEqual(try memory.readUInt32(at: layout.usedRingAddress(0) + 4), 1056)
    XCTAssertEqual(try memory.readUInt16(at: layout.usedIndexAddress), 1)
  }
}
