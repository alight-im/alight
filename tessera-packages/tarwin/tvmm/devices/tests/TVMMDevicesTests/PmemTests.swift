import XCTest
@testable import TVMMDevices

private final class ControlledPmemBackend: VirtioPmemBackend, @unchecked Sendable {
  var beginAllowed = true
  var completion: VirtioPmemFlushCompletion?
  var resetAllowed = true
  var beginCalls = 0
  var finishCalls = 0
  var resetCalls = 0
  var consumedCompletions: [VirtioPmemFlushCompletion] = []

  func beginPersistentMemoryFlush() -> Bool {
    guard beginAllowed else { return false }
    beginCalls += 1
    return true
  }

  func finishPersistentMemoryFlush() -> VirtioPmemFlushCompletion? {
    finishCalls += 1
    let answer = completion
    completion = nil
    return answer
  }

  func resetPersistentMemoryFlush() -> Bool {
    resetCalls += 1
    guard resetAllowed else { return false }
    if let completion {
      consumedCompletions.append(completion)
      self.completion = nil
    }
    return true
  }
}

final class PmemTests: XCTestCase {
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

  private func device(
    shared: Bool = false, backend: ControlledPmemBackend
  ) throws -> VirtioPmemDevice {
    var device = VirtioPmemDevice(
      regionStart: 0x4000_0000, regionSize: 0x10_0000, sharedMemoryRegion: shared)
    try device.writeStatus(VirtioDeviceStatus.acknowledge.rawValue, backend: backend)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue,
      backend: backend)
    try device.selectFeatures(
      VirtioFeature.version1 | (shared ? VirtioPmemFeature.sharedMemoryRegion : 0))
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue
        | VirtioDeviceStatus.featuresOK.rawValue, backend: backend)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue
        | VirtioDeviceStatus.featuresOK.rawValue | VirtioDeviceStatus.driverOK.rawValue,
      backend: backend)
    return device
  }

  private func publishFlush(
    _ memory: ByteMemory, layout: SplitVirtqueueLayout,
    head: UInt16, requestAddress: UInt64, responseAddress: UInt64,
    type: UInt32 = VirtioPmemRequestType.flush.rawValue,
    responseCapacity: UInt32 = 4, availableIndex: UInt16? = nil
  ) throws {
    try memory.writeBytes(at: requestAddress, bytes: bytesLE32(type))
    let first = Int(head)
    try descriptor(memory, index: first, address: requestAddress, length: 4, flags: 1, next: UInt16(first + 1))
    try descriptor(memory, index: first + 1, address: responseAddress, length: responseCapacity, flags: 2)
    try memory.writeUInt16(at: layout.availableRingAddress(Int(head)), value: head)
    try memory.writeUInt16(at: layout.availableIndexAddress, value: availableIndex ?? head + 1)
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

  private func packedDevice(backend: ControlledPmemBackend) throws -> VirtioPmemDevice {
    var device = VirtioPmemDevice(
      regionStart: 0x4000_0000, regionSize: 0x10_0000, sharedMemoryRegion: false,
      commonFeatures: VirtioFeature.ringIndirectDescriptor | VirtioFeature.ringEventIndex
        | VirtioFeature.ringPacked)
    try device.writeStatus(VirtioDeviceStatus.acknowledge.rawValue, backend: backend)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue,
      backend: backend)
    try device.selectFeatures(
      VirtioFeature.version1 | VirtioFeature.ringIndirectDescriptor
        | VirtioFeature.ringEventIndex | VirtioFeature.ringPacked)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue
        | VirtioDeviceStatus.featuresOK.rawValue, backend: backend)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue
        | VirtioDeviceStatus.featuresOK.rawValue | VirtioDeviceStatus.driverOK.rawValue,
      backend: backend)
    return device
  }

  private func publishPackedFlush(
    _ memory: ByteMemory, type: UInt32 = VirtioPmemRequestType.flush.rawValue
  ) throws {
    try memory.writeBytes(at: 0x4000, bytes: bytesLE32(type))
    let avail = VirtioPackedDescriptorFlag.available
    try packedDescriptor(
      memory, index: 0, address: 0x4000, length: 4, id: 0,
      flags: avail | VirtioPackedDescriptorFlag.next)
    try packedDescriptor(
      memory, index: 1, address: 0x5000, length: 4, id: 0x91,
      flags: avail | VirtioPackedDescriptorFlag.write)
  }

  func testPackedFlushIsAsynchronousAndPublishesOnePackedUsedDescriptor() throws {
    let memory = ByteMemory(size: 0x9000)
    let layout = packedLayout()
    let backend = ControlledPmemBackend()
    var device = try packedDevice(backend: backend)
    try publishPackedFlush(memory)

    XCTAssertEqual(
      try device.processOnePacked(layout: layout, memory: memory, backend: backend), .waiting)
    XCTAssertEqual(backend.beginCalls, 1)
    XCTAssertEqual(backend.finishCalls, 1)
    XCTAssertTrue(device.flushInProgress)
    XCTAssertTrue(device.requestIsRetained)
    XCTAssertEqual(
      try memory.readUInt16(at: layout.descriptorAddress(0) + 14),
      VirtioPackedDescriptorFlag.available | VirtioPackedDescriptorFlag.next)

    // The device-owned request type cannot be rewritten by memory mutation
    // while its backing flush is still in progress.
    try memory.writeBytes(at: 0x4000, bytes: bytesLE32(99))
    backend.completion = .success
    XCTAssertEqual(
      try device.processOnePacked(layout: layout, memory: memory, backend: backend),
      .completed(interrupt: true))
    XCTAssertEqual(backend.beginCalls, 1)
    XCTAssertEqual(backend.finishCalls, 2)
    XCTAssertEqual(try memory.readUInt32(at: 0x5000), 0)
    XCTAssertEqual(try memory.readUInt16(at: layout.descriptorAddress(0) + 12), 0x91)
    XCTAssertEqual(try memory.readUInt32(at: layout.descriptorAddress(0) + 8), 4)
    XCTAssertEqual(
      try memory.readUInt16(at: layout.descriptorAddress(0) + 14),
      VirtioPackedDescriptorFlag.available | VirtioPackedDescriptorFlag.used
        | VirtioPackedDescriptorFlag.write)
    XCTAssertFalse(device.flushInProgress)
    XCTAssertFalse(device.requestIsRetained)
  }

  func testPackedUnknownRequestReturnsNegativeOneWithoutBackingFlush() throws {
    let memory = ByteMemory(size: 0x8000)
    let layout = packedLayout()
    let backend = ControlledPmemBackend()
    var device = try packedDevice(backend: backend)
    try publishPackedFlush(memory, type: 99)

    XCTAssertEqual(
      try device.processOnePacked(layout: layout, memory: memory, backend: backend),
      .completed(interrupt: true))
    XCTAssertEqual(backend.beginCalls, 0)
    XCTAssertEqual(backend.finishCalls, 0)
    XCTAssertEqual(try memory.readUInt32(at: 0x5000), UInt32.max)
    XCTAssertEqual(try memory.readUInt32(at: layout.descriptorAddress(0) + 8), 4)
  }

  func testPmemServiceRefusesTheRingModeFeatureNegotiationDidNotSelect() throws {
    let memory = ByteMemory(size: 0x8000)
    let backend = ControlledPmemBackend()
    var packed = try packedDevice(backend: backend)
    XCTAssertThrowsError(
      try packed.processOne(layout: layout(), memory: memory, backend: backend)
    ) { error in
      XCTAssertEqual(error as? VirtioPmemDeviceError, .ringModeNotNegotiated)
    }
    var split = try device(backend: backend)
    XCTAssertThrowsError(
      try split.processOnePacked(layout: packedLayout(), memory: memory, backend: backend)
    ) { error in
      XCTAssertEqual(error as? VirtioPmemDeviceError, .ringModeNotNegotiated)
    }
  }

  func testFlushIsAsynchronousAndRetainedAheadOfYoungerWork() throws {
    let memory = ByteMemory(size: 0x9000)
    let layout = layout()
    let backend = ControlledPmemBackend()
    var device = try device(backend: backend)
    try publishFlush(memory, layout: layout, head: 0, requestAddress: 0x4000, responseAddress: 0x5000)
    try descriptor(memory, index: 2, address: 0x4100, length: 4, flags: 1, next: 3)
    try descriptor(memory, index: 3, address: 0x5100, length: 4, flags: 2)
    try memory.writeBytes(at: 0x4100, bytes: bytesLE32(0))
    try memory.writeUInt16(at: layout.availableRingAddress(1), value: 2)
    try memory.writeUInt16(at: layout.availableIndexAddress, value: 2)

    XCTAssertEqual(
      try device.processOne(layout: layout, memory: memory, backend: backend), .waiting)
    XCTAssertEqual(backend.beginCalls, 1)
    XCTAssertEqual(backend.finishCalls, 1)
    XCTAssertTrue(device.flushInProgress)
    XCTAssertTrue(device.requestIsRetained)
    XCTAssertEqual(try memory.readUInt16(at: layout.usedIndexAddress), 0)
    XCTAssertEqual(try memory.readUInt32(at: 0x5000), 0)

    // A retry while incomplete neither starts a second flush nor consumes the
    // younger chain. Even changing guest memory cannot change the request the
    // device already owns.
    try memory.writeBytes(at: 0x4000, bytes: bytesLE32(99))
    XCTAssertEqual(
      try device.processOne(layout: layout, memory: memory, backend: backend), .waiting)
    XCTAssertEqual(backend.beginCalls, 1)
    XCTAssertEqual(backend.finishCalls, 2)

    backend.completion = .success
    XCTAssertEqual(
      try device.processOne(layout: layout, memory: memory, backend: backend),
      .completed(interrupt: true))
    XCTAssertEqual(backend.beginCalls, 1)
    XCTAssertEqual(backend.finishCalls, 3)
    XCTAssertFalse(device.flushInProgress)
    XCTAssertFalse(device.requestIsRetained)
    XCTAssertEqual(try memory.readUInt32(at: 0x5000), 0)
    XCTAssertEqual(try memory.readUInt32(at: layout.usedRingAddress(0)), 0)
    XCTAssertEqual(try memory.readUInt32(at: layout.usedRingAddress(0) + 4), 4)
    XCTAssertEqual(try memory.readUInt16(at: layout.usedIndexAddress), 1)

    backend.completion = .failure
    XCTAssertEqual(
      try device.processOne(layout: layout, memory: memory, backend: backend),
      .completed(interrupt: true))
    XCTAssertEqual(try memory.readUInt32(at: 0x5100), UInt32.max)
    XCTAssertEqual(try memory.readUInt32(at: layout.usedRingAddress(1)), 2)
    XCTAssertEqual(try memory.readUInt16(at: layout.usedIndexAddress), 2)
  }

  func testBeginBackpressureDoesNotStartASecondFlush() throws {
    let memory = ByteMemory(size: 0x8000)
    let layout = layout()
    let backend = ControlledPmemBackend()
    backend.beginAllowed = false
    var device = try device(backend: backend)
    try publishFlush(memory, layout: layout, head: 0, requestAddress: 0x4000, responseAddress: 0x5000)

    XCTAssertEqual(
      try device.processOne(layout: layout, memory: memory, backend: backend), .waiting)
    XCTAssertEqual(backend.beginCalls, 0)
    XCTAssertEqual(backend.finishCalls, 0)
    XCTAssertFalse(device.flushInProgress)
    XCTAssertTrue(device.requestIsRetained)

    backend.beginAllowed = true
    backend.completion = .success
    XCTAssertEqual(
      try device.processOne(layout: layout, memory: memory, backend: backend),
      .completed(interrupt: true))
    XCTAssertEqual(backend.beginCalls, 1)
    XCTAssertEqual(backend.finishCalls, 1)
    XCTAssertEqual(try memory.readUInt32(at: 0x5000), 0)
  }

  func testUnknownRequestReturnsWireNegativeOneWithoutBackingFlush() throws {
    let memory = ByteMemory(size: 0x8000)
    let layout = layout()
    let backend = ControlledPmemBackend()
    var device = try device(backend: backend)
    try publishFlush(
      memory, layout: layout, head: 0, requestAddress: 0x4000, responseAddress: 0x5000,
      type: 99, responseCapacity: 8)

    XCTAssertEqual(
      try device.processOne(layout: layout, memory: memory, backend: backend),
      .completed(interrupt: true))
    XCTAssertEqual(backend.beginCalls, 0)
    XCTAssertEqual(backend.finishCalls, 0)
    XCTAssertEqual(try memory.readUInt32(at: 0x5000), UInt32.max)
    // Extra writable capacity is driver space, not part of the response; the
    // used length and bytes after the architectural response remain exact.
    XCTAssertEqual(try memory.readUInt32(at: 0x5004), 0)
    XCTAssertEqual(try memory.readUInt32(at: layout.usedRingAddress(0) + 4), 4)
  }

  func testResetWhileFlushInFlightConsumesBackingGenerationAndCancelsChain() throws {
    let memory = ByteMemory(size: 0x8000)
    let layout = layout()
    let backend = ControlledPmemBackend()
    var device = try device(backend: backend)
    try publishFlush(memory, layout: layout, head: 0, requestAddress: 0x4000, responseAddress: 0x5000)

    XCTAssertEqual(
      try device.processOne(layout: layout, memory: memory, backend: backend), .waiting)
    backend.completion = .success
    try device.writeStatus(0, backend: backend)

    XCTAssertEqual(backend.resetCalls, 1)
    XCTAssertEqual(backend.consumedCompletions, [.success])
    XCTAssertFalse(device.flushInProgress)
    XCTAssertFalse(device.requestIsRetained)
    XCTAssertEqual(device.requestQueue.nextAvailableIndex, 0)
    XCTAssertEqual(try memory.readUInt16(at: layout.usedIndexAddress), 0)
    XCTAssertEqual(try memory.readUInt32(at: 0x5000), 0)
  }

  func testResetRefusalLeavesDeviceAndFlushOwnershipUntouched() throws {
    let memory = ByteMemory(size: 0x8000)
    let layout = layout()
    let backend = ControlledPmemBackend()
    var device = try device(backend: backend)
    try publishFlush(memory, layout: layout, head: 0, requestAddress: 0x4000, responseAddress: 0x5000)

    XCTAssertEqual(
      try device.processOne(layout: layout, memory: memory, backend: backend), .waiting)
    backend.resetAllowed = false
    XCTAssertThrowsError(try device.writeStatus(0, backend: backend)) { error in
      XCTAssertEqual(error as? VirtioPmemDeviceError, .resetRefused)
    }
    XCTAssertTrue(device.flushInProgress)
    XCTAssertTrue(device.requestIsRetained)
    XCTAssertTrue(device.state.status.contains(.driverOK))

    backend.completion = .failure
    XCTAssertEqual(
      try device.processOne(layout: layout, memory: memory, backend: backend),
      .completed(interrupt: true))
    XCTAssertEqual(try memory.readUInt32(at: 0x5000), UInt32.max)
  }

  func testMalformedShapeBreaksQueueBeforeStartingBackingFlush() throws {
    let memory = ByteMemory(size: 0x8000)
    let layout = layout()
    let backend = ControlledPmemBackend()
    var device = try device(backend: backend)
    try memory.writeBytes(at: 0x4000, bytes: bytesLE32(0))
    try descriptor(memory, index: 0, address: 0x4000, length: 3, flags: 1, next: 1)
    try descriptor(memory, index: 1, address: 0x5000, length: 4, flags: 2)
    try memory.writeUInt16(at: layout.availableRingAddress(0), value: 0)
    try memory.writeUInt16(at: layout.availableIndexAddress, value: 1)

    XCTAssertThrowsError(try device.processOne(layout: layout, memory: memory, backend: backend)) { error in
      XCTAssertEqual(error as? VirtioPmemDeviceError, .requestHeaderInvalid)
    }
    XCTAssertTrue(device.requestQueue.broken)
    XCTAssertEqual(backend.beginCalls, 0)
    XCTAssertEqual(backend.finishCalls, 0)
    XCTAssertEqual(try memory.readUInt16(at: layout.usedIndexAddress), 0)

    try device.writeStatus(0, backend: backend)
    XCTAssertFalse(device.requestQueue.broken)
  }

  func testSharedMemoryNegotiationZeroesPhysicalConfiguration() throws {
    let backend = ControlledPmemBackend()
    let shared = try device(shared: true, backend: backend)
    XCTAssertEqual(shared.configurationBytes(), bytesLE64(0) + bytesLE64(0))
    let plain = try device(backend: backend)
    XCTAssertEqual(
      plain.configurationBytes(), bytesLE64(0x4000_0000) + bytesLE64(0x10_0000))
  }
}
