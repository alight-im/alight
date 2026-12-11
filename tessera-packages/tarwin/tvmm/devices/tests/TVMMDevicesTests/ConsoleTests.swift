import XCTest
@testable import TVMMDevices

private final class ConsoleBackend: VirtioConsoleBackend, @unchecked Sendable {
  var writes: [(UInt32, [UInt8])] = []
  var emergency: [UInt8] = []
  var deviceReady: [Bool] = []
  var portReady: [(UInt32, Bool)] = []
  var open: [(UInt32, Bool)] = []
  var acceptsOutput = true
  var outputAttempts = 0

  func acceptConsolePortBytes(_ port: UInt32, bytes: [UInt8]) -> Bool {
    outputAttempts += 1
    guard acceptsOutput else { return false }
    writes.append((port, bytes))
    return true
  }
  func emergencyConsoleWrite(_ byte: UInt8) { emergency.append(byte) }
  func consoleDeviceReady(success: Bool) { deviceReady.append(success) }
  func consolePortReady(_ port: UInt32, success: Bool) { portReady.append((port, success)) }
  func consolePortOpenChanged(_ port: UInt32, open: Bool) { self.open.append((port, open)) }
}

final class ConsoleTests: XCTestCase {
  private func layout(driverArea: UInt64 = 0x2000, deviceArea: UInt64 = 0x3000) -> SplitVirtqueueLayout {
    guard let layout = SplitVirtqueueLayout(
      queueSize: 4, descriptorTable: 0x1000, driverArea: driverArea, deviceArea: deviceArea)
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
    inputLimit: Int = 65_536, controlLimit: Int = 256
  ) throws -> VirtioConsoleDevice {
    var device = VirtioConsoleDevice(
      maximumPortCount: 2, maximumBufferedInputBytes: inputLimit,
      maximumBufferedControlMessages: controlLimit)
    try device.writeStatus(VirtioDeviceStatus.acknowledge.rawValue)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue)
    try device.selectFeatures(
      VirtioFeature.version1 | VirtioConsoleFeature.size
        | VirtioConsoleFeature.multiport | VirtioConsoleFeature.emergencyWrite)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue
        | VirtioDeviceStatus.featuresOK.rawValue)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue
        | VirtioDeviceStatus.featuresOK.rawValue | VirtioDeviceStatus.driverOK.rawValue)
    return device
  }

  private func publishReadable(
    _ memory: ByteMemory, layout: SplitVirtqueueLayout, bytes: [UInt8]
  ) throws {
    try memory.writeBytes(at: 0x4000, bytes: bytes)
    try descriptor(memory, index: 0, address: 0x4000, length: UInt32(bytes.count), flags: 0)
    try memory.writeUInt16(at: layout.availableRingAddress(0), value: 0)
    try memory.writeUInt16(at: layout.availableIndexAddress, value: 1)
  }

  private func publishWritable(
    _ memory: ByteMemory, layout: SplitVirtqueueLayout, capacity: UInt32
  ) throws {
    try descriptor(memory, index: 0, address: 0x5000, length: capacity, flags: 2)
    try memory.writeUInt16(at: layout.availableRingAddress(0), value: 0)
    try memory.writeUInt16(at: layout.availableIndexAddress, value: 1)
  }

  private func packedLayout(driverArea: UInt64 = 0x2000, deviceArea: UInt64 = 0x3000)
    -> PackedVirtqueueLayout
  {
    guard let layout = PackedVirtqueueLayout(
      queueSize: 4, descriptorRing: 0x1000,
      driverArea: driverArea, deviceArea: deviceArea)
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

  private func packedDevice() throws -> VirtioConsoleDevice {
    var device = VirtioConsoleDevice(
      maximumPortCount: 2,
      commonFeatures: VirtioFeature.ringIndirectDescriptor | VirtioFeature.ringEventIndex
        | VirtioFeature.ringPacked)
    try device.writeStatus(VirtioDeviceStatus.acknowledge.rawValue)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue)
    try device.selectFeatures(
      VirtioFeature.version1 | VirtioConsoleFeature.size
        | VirtioConsoleFeature.multiport | VirtioConsoleFeature.emergencyWrite
        | VirtioFeature.ringIndirectDescriptor | VirtioFeature.ringEventIndex
        | VirtioFeature.ringPacked)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue
        | VirtioDeviceStatus.featuresOK.rawValue)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue
        | VirtioDeviceStatus.featuresOK.rawValue | VirtioDeviceStatus.driverOK.rawValue)
    return device
  }

  private func publishPackedReadable(
    _ memory: ByteMemory, bytes: [UInt8], id: UInt16 = 0x51
  ) throws {
    try memory.writeBytes(at: 0x4000, bytes: bytes)
    try packedDescriptor(
      memory, index: 0, address: 0x4000, length: UInt32(bytes.count), id: id,
      flags: VirtioPackedDescriptorFlag.available)
  }

  private func publishPackedWritable(
    _ memory: ByteMemory, capacity: UInt32, id: UInt16 = 0x52
  ) throws {
    try packedDescriptor(
      memory, index: 0, address: 0x5000, length: capacity, id: id,
      flags: VirtioPackedDescriptorFlag.available | VirtioPackedDescriptorFlag.write)
  }

  func testTransmitConsumesGuestBytesWithZeroUsedLength() throws {
    let memory = ByteMemory(size: 0x8000)
    let layout = layout()
    let backend = ConsoleBackend()
    var device = try device()
    try publishReadable(memory, layout: layout, bytes: [65, 66, 67])
    guard case .completed = try device.processTransmit(
      port: 0, layout: layout, memory: memory, backend: backend)
    else { return XCTFail("one accepted transmit chain completes") }
    XCTAssertEqual(backend.writes.map(\.0), [0])
    XCTAssertEqual(backend.writes.map(\.1), [[65, 66, 67]])
    XCTAssertEqual(try memory.readUInt32(at: layout.usedRingAddress(0) + 4), 0)
  }


  func testTransmitBackpressureRetainsHeadAndRetriesItFirst() throws {
    let memory = ByteMemory(size: 0x8000)
    let layout = layout()
    let backend = ConsoleBackend()
    var device = try device()
    backend.acceptsOutput = false

    try memory.writeBytes(at: 0x4000, bytes: [65])
    try descriptor(memory, index: 0, address: 0x4000, length: 1, flags: 0)
    try memory.writeBytes(at: 0x4100, bytes: [66])
    try descriptor(memory, index: 1, address: 0x4100, length: 1, flags: 0)
    try memory.writeUInt16(at: layout.availableRingAddress(0), value: 0)
    try memory.writeUInt16(at: layout.availableRingAddress(1), value: 1)
    try memory.writeUInt16(at: layout.availableIndexAddress, value: 2)

    XCTAssertEqual(
      try device.processTransmit(port: 0, layout: layout, memory: memory, backend: backend),
      .waiting)
    XCTAssertEqual(backend.outputAttempts, 1)
    XCTAssertEqual(backend.writes.count, 0)
    XCTAssertEqual(try memory.readUInt16(at: layout.usedIndexAddress), 0)

    backend.acceptsOutput = true
    guard case .completed = try device.processTransmit(
      port: 0, layout: layout, memory: memory, backend: backend)
    else { return XCTFail("the retained chain is retried") }
    guard case .completed = try device.processTransmit(
      port: 0, layout: layout, memory: memory, backend: backend)
    else { return XCTFail("the younger chain follows the retained head") }
    XCTAssertEqual(backend.writes.map(\.1), [[65], [66]])
    XCTAssertEqual(backend.outputAttempts, 3)
    XCTAssertEqual(try memory.readUInt16(at: layout.usedIndexAddress), 2)
  }

  func testWaitingTransmitKeepsImmutableBytes() throws {
    let memory = ByteMemory(size: 0x8000)
    let layout = layout()
    let backend = ConsoleBackend()
    var device = try device()
    backend.acceptsOutput = false
    try publishReadable(memory, layout: layout, bytes: [65, 66])

    XCTAssertEqual(
      try device.processTransmit(port: 0, layout: layout, memory: memory, backend: backend),
      .waiting)
    try memory.writeBytes(at: 0x4000, bytes: [67, 68])

    backend.acceptsOutput = true
    guard case .completed = try device.processTransmit(
      port: 0, layout: layout, memory: memory, backend: backend)
    else { return XCTFail("the retained byte snapshot is retried") }
    XCTAssertEqual(backend.writes.map(\.1), [[65, 66]])
  }

  func testRemovalRefusesDeviceOwnedOutput() throws {
    let memory = ByteMemory(size: 0x8000)
    let layout = layout()
    let backend = ConsoleBackend()
    var device = try device()
    XCTAssertTrue(try device.addPort(1))
    backend.acceptsOutput = false
    try publishReadable(memory, layout: layout, bytes: [65])
    XCTAssertEqual(
      try device.processTransmit(port: 1, layout: layout, memory: memory, backend: backend),
      .waiting)

    XCTAssertThrowsError(try device.removePort(1)) { error in
      XCTAssertEqual(error as? VirtioConsoleDeviceError, .portBusy)
    }
    backend.acceptsOutput = true
    guard case .completed = try device.processTransmit(
      port: 1, layout: layout, memory: memory, backend: backend)
    else { return XCTFail("release completes the retained chain") }
    XCTAssertTrue(try device.removePort(1))
  }

  func testHostInputBufferOverflowIsWholeRunBackpressure() throws {
    let memory = ByteMemory(size: 0x8000)
    let layout = layout()
    var device = try device(inputLimit: 3)
    XCTAssertTrue(try device.enqueueInput(port: 0, bytes: [1, 2, 3]))
    XCTAssertFalse(try device.enqueueInput(port: 0, bytes: [4]))

    try publishWritable(memory, layout: layout, capacity: 1)
    _ = try XCTUnwrap(device.processReceive(port: 0, layout: layout, memory: memory))
    XCTAssertEqual(try memory.readBytes(at: 0x5000, count: 1), [1])
    XCTAssertTrue(try device.enqueueInput(port: 0, bytes: [4]))
  }

  func testControlEventBackpressureLeavesHostOperationUncommitted() throws {
    let memory = ByteMemory(size: 0x8000)
    let layout = layout()
    var device = try device(controlLimit: 1)
    XCTAssertTrue(try device.addPort(1))
    let columns = device.columns
    let rows = device.rows
    let generation = device.state.configurationGeneration

    XCTAssertFalse(try device.resizePort(0, columns: 132, rows: 43))
    XCTAssertFalse(try device.setHostPortOpen(1, open: true))
    XCTAssertEqual(device.columns, columns)
    XCTAssertEqual(device.rows, rows)
    XCTAssertFalse(device.ports[1].hostOpen)
    XCTAssertEqual(device.state.configurationGeneration, generation)

    try publishWritable(memory, layout: layout, capacity: 8)
    _ = try XCTUnwrap(device.processControlReceive(layout: layout, memory: memory))
    XCTAssertTrue(try device.resizePort(0, columns: 132, rows: 43))
    XCTAssertEqual(device.state.configurationGeneration, generation &+ 1)
  }

  func testShortControlBufferDoesNotLoseTheDeviceMessage() throws {
    let memory = ByteMemory(size: 0x8000)
    let layout = layout()
    var device = try device()
    XCTAssertTrue(try device.addPort(1))

    try publishWritable(memory, layout: layout, capacity: 4)
    XCTAssertThrowsError(try device.processControlReceive(layout: layout, memory: memory))
    XCTAssertTrue(device.hasControlMessageForDriver)

    try descriptor(memory, index: 1, address: 0x5100, length: 8, flags: 2)
    try memory.writeUInt16(at: layout.availableRingAddress(1), value: 1)
    try memory.writeUInt16(at: layout.availableIndexAddress, value: 2)
    _ = try XCTUnwrap(device.processControlReceive(layout: layout, memory: memory))
    XCTAssertEqual(
      try memory.readBytes(at: 0x5100, count: 8),
      bytesLE32(1) + bytesLE16(VirtioConsoleControlEvent.deviceAdd.rawValue) + bytesLE16(0))
    XCTAssertFalse(device.hasControlMessageForDriver)
  }

  func testReceiveFillsOnlyAvailableInputAndLeavesEmptyBufferQueued() throws {
    let memory = ByteMemory(size: 0x8000)
    let layout = layout()
    var device = try device()
    try device.enqueueInput(port: 0, bytes: [1, 2, 3])
    try publishWritable(memory, layout: layout, capacity: 8)
    _ = try XCTUnwrap(device.processReceive(port: 0, layout: layout, memory: memory))
    XCTAssertEqual(try memory.readBytes(at: 0x5000, count: 3), [1, 2, 3])
    XCTAssertEqual(try memory.readUInt32(at: layout.usedRingAddress(0) + 4), 3)
    XCTAssertNil(try device.processReceive(port: 0, layout: layout, memory: memory))
  }

  func testControlAddReachesDriverAndDriverOpenReachesHost() throws {
    let memory = ByteMemory(size: 0x9000)
    let layout = layout()
    let backend = ConsoleBackend()
    var device = try device()
    try device.addPort(1)

    try publishWritable(memory, layout: layout, capacity: 64)
    _ = try XCTUnwrap(device.processControlReceive(layout: layout, memory: memory))
    let encoded = try memory.readBytes(at: 0x5000, count: 8)
    XCTAssertEqual(
      encoded,
      bytesLE32(1) + bytesLE16(VirtioConsoleControlEvent.deviceAdd.rawValue) + bytesLE16(0))
    XCTAssertEqual(try memory.readUInt32(at: layout.usedRingAddress(0) + 4), 8)

    try memory.writeBytes(at: 0x1000, bytes: [UInt8](repeating: 0, count: 64))
    let open = VirtioConsoleControlMessage(
      port: 1, event: VirtioConsoleControlEvent.portOpen.rawValue, value: 1).encoded
    try publishReadable(memory, layout: layout, bytes: open)
    try memory.writeUInt16(at: layout.availableIndexAddress, value: 2)
    _ = try XCTUnwrap(device.processControlTransmit(layout: layout, memory: memory, backend: backend))
    XCTAssertEqual(backend.open.count, 1)
    XCTAssertEqual(backend.open[0].0, 1)
    XCTAssertTrue(backend.open[0].1)
    XCTAssertTrue(device.ports[1].guestOpen)
  }

  func testPackedTransmitBackpressureRetriesImmutableBytesAndPublishesZeroLength() throws {
    let memory = ByteMemory(size: 0x8000)
    let layout = packedLayout()
    let backend = ConsoleBackend()
    var device = try packedDevice()
    backend.acceptsOutput = false
    try publishPackedReadable(memory, bytes: [65, 66])

    XCTAssertEqual(
      try device.processTransmitPacked(
        port: 0, layout: layout, memory: memory, backend: backend),
      .waiting)
    XCTAssertEqual(backend.outputAttempts, 1)
    XCTAssertEqual(backend.writes.count, 0)
    XCTAssertEqual(
      try memory.readUInt16(at: layout.descriptorAddress(0) + 14),
      VirtioPackedDescriptorFlag.available)

    // The driver must not rewrite an available descriptor, but the device's
    // immutable snapshot is what makes host backpressure pre-transfer even
    // if faulty guest memory changes underneath it.
    try memory.writeBytes(at: 0x4000, bytes: [67, 68])
    backend.acceptsOutput = true
    XCTAssertEqual(
      try device.processTransmitPacked(
        port: 0, layout: layout, memory: memory, backend: backend),
      .completed(interrupt: true))
    XCTAssertEqual(backend.outputAttempts, 2)
    XCTAssertEqual(backend.writes.map(\.1), [[65, 66]])
    XCTAssertEqual(try memory.readUInt16(at: layout.descriptorAddress(0) + 12), 0x51)
    XCTAssertEqual(try memory.readUInt32(at: layout.descriptorAddress(0) + 8), 0)
    XCTAssertEqual(
      try memory.readUInt16(at: layout.descriptorAddress(0) + 14),
      VirtioPackedDescriptorFlag.available | VirtioPackedDescriptorFlag.used)
  }

  func testPackedReceiveFillsAvailableInputAndPublishesExactWrittenLength() throws {
    let memory = ByteMemory(size: 0x8000)
    let layout = packedLayout()
    var device = try packedDevice()
    try device.enqueueInput(port: 0, bytes: [1, 2, 3])
    try publishPackedWritable(memory, capacity: 8)

    XCTAssertEqual(
      try device.processReceivePacked(port: 0, layout: layout, memory: memory), true)
    XCTAssertEqual(try memory.readBytes(at: 0x5000, count: 3), [1, 2, 3])
    XCTAssertEqual(try memory.readUInt16(at: layout.descriptorAddress(0) + 12), 0x52)
    XCTAssertEqual(try memory.readUInt32(at: layout.descriptorAddress(0) + 8), 3)
    XCTAssertEqual(
      try memory.readUInt16(at: layout.descriptorAddress(0) + 14),
      VirtioPackedDescriptorFlag.available | VirtioPackedDescriptorFlag.used
        | VirtioPackedDescriptorFlag.write)
    XCTAssertNil(try device.processReceivePacked(port: 0, layout: layout, memory: memory))
  }

  func testPackedControlMessagesMoveInBothDirectionsExactly() throws {
    let memory = ByteMemory(size: 0x9000)
    let layout = packedLayout()
    let backend = ConsoleBackend()
    var device = try packedDevice()
    try device.addPort(1)

    try publishPackedWritable(memory, capacity: 64)
    XCTAssertEqual(try device.processControlReceivePacked(layout: layout, memory: memory), true)
    XCTAssertEqual(
      try memory.readBytes(at: 0x5000, count: 8),
      bytesLE32(1) + bytesLE16(VirtioConsoleControlEvent.deviceAdd.rawValue) + bytesLE16(0))
    XCTAssertEqual(try memory.readUInt32(at: layout.descriptorAddress(0) + 8), 8)
    XCTAssertFalse(device.hasControlMessageForDriver)

    let open = VirtioConsoleControlMessage(
      port: 1, event: VirtioConsoleControlEvent.portOpen.rawValue, value: 1).encoded
    try publishPackedReadable(memory, bytes: open)
    XCTAssertEqual(
      try device.processControlTransmitPacked(layout: layout, memory: memory, backend: backend),
      true)
    XCTAssertEqual(backend.open.count, 1)
    XCTAssertEqual(backend.open[0].0, 1)
    XCTAssertTrue(backend.open[0].1)
    XCTAssertTrue(device.ports[1].guestOpen)
    XCTAssertEqual(try memory.readUInt32(at: layout.descriptorAddress(0) + 8), 0)
  }

  func testConsoleServiceRefusesTheRingModeFeatureNegotiationDidNotSelect() throws {
    let memory = ByteMemory(size: 0x8000)
    let backend = ConsoleBackend()
    var packed = try packedDevice()
    XCTAssertThrowsError(
      try packed.processTransmit(
        port: 0, layout: layout(), memory: memory, backend: backend)
    ) { error in
      XCTAssertEqual(error as? VirtioConsoleDeviceError, .ringModeNotNegotiated)
    }

    var split = try device()
    XCTAssertThrowsError(
      try split.processTransmitPacked(
        port: 0, layout: packedLayout(), memory: memory, backend: backend)
    ) { error in
      XCTAssertEqual(error as? VirtioConsoleDeviceError, .ringModeNotNegotiated)
    }
  }

  func testEmergencyWriteUsesLowByteEvenBeforeInitialization() throws {
    let device = VirtioConsoleDevice(maximumPortCount: 1)
    let backend = ConsoleBackend()
    device.writeConfiguration(at: 8, bytes: [0x41, 0, 0, 0], backend: backend)
    XCTAssertEqual(backend.emergency, [0x41])
  }

  func testPortZeroResizeChangesConfigurationAndQueuesControlMessage() throws {
    var device = try device()
    let generation = device.state.configurationGeneration
    try device.resizePort(0, columns: 132, rows: 43)
    XCTAssertEqual(device.state.configurationGeneration, generation &+ 1)
    XCTAssertEqual(
      device.configurationBytes(),
      bytesLE16(132) + bytesLE16(43) + bytesLE32(2) + bytesLE32(0))
    XCTAssertTrue(device.hasControlMessageForDriver)
  }
}
