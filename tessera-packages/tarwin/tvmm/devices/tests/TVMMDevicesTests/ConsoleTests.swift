import XCTest
@testable import TVMMDevices

private final class ConsoleBackend: VirtioConsoleBackend, @unchecked Sendable {
  var writes: [(UInt32, [UInt8])] = []
  var emergency: [UInt8] = []
  var deviceReady: [Bool] = []
  var portReady: [(UInt32, Bool)] = []
  var open: [(UInt32, Bool)] = []

  func writeConsolePort(_ port: UInt32, bytes: [UInt8]) { writes.append((port, bytes)) }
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

  private func device() throws -> VirtioConsoleDevice {
    var device = VirtioConsoleDevice(maximumPortCount: 2)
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

  func testTransmitConsumesGuestBytesWithZeroUsedLength() throws {
    let memory = ByteMemory(size: 0x8000)
    let layout = layout()
    let backend = ConsoleBackend()
    var device = try device()
    try publishReadable(memory, layout: layout, bytes: [65, 66, 67])
    _ = try XCTUnwrap(
      device.processTransmit(port: 0, layout: layout, memory: memory, backend: backend))
    XCTAssertEqual(backend.writes.map(\.0), [0])
    XCTAssertEqual(backend.writes.map(\.1), [[65, 66, 67]])
    XCTAssertEqual(try memory.readUInt32(at: layout.usedRingAddress(0) + 4), 0)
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
