import XCTest
@testable import TVMMDevices

private final class InputBackend: VirtioInputBackend, @unchecked Sendable {
  var events: [VirtioInputEvent] = []
  func inputStatusEvent(_ event: VirtioInputEvent) { events.append(event) }
}

final class InputTests: XCTestCase {
  private func layout() -> SplitVirtqueueLayout {
    guard let layout = SplitVirtqueueLayout(
      queueSize: 4, descriptorTable: 0x1000, driverArea: 0x2000, deviceArea: 0x3000)
    else { fatalError("test layout is architectural") }
    return layout
  }

  private func descriptor(
    _ memory: ByteMemory, address: UInt64, length: UInt32, flags: UInt16
  ) throws {
    try memory.writeBytes(
      at: 0x1000, bytes: bytesLE64(address) + bytesLE32(length) + bytesLE16(flags) + bytesLE16(0))
    try memory.writeUInt16(at: 0x2004, value: 0)
    try memory.writeUInt16(at: 0x2002, value: 1)
  }

  private func device() throws -> VirtioInputDevice {
    let description = VirtioInputDescription(
      name: Array("Tessera tablet".utf8), ids: VirtioInputDeviceIDs(
        bustype: 0x18, vendor: 0x5445, product: 1, version: 1),
      properties: [3], eventBits: [3: [0x42]], absoluteAxes: [
        0: VirtioInputAbsoluteInfo(min: 0, max: 32767, fuzz: 0, flat: 0, resolution: 100)
      ])
    var device = VirtioInputDevice(description: description)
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

  func testConfigurationSelectsNameIdsEventsAndAbsoluteAxis() throws {
    var device = try device()
    device.writeConfiguration(at: 0, bytes: [0x01, 0])
    var config = device.configurationBytes()
    XCTAssertEqual(config[2], UInt8("Tessera tablet".count))
    XCTAssertEqual(Array(config[8..<(8 + Int(config[2]))]), Array("Tessera tablet".utf8))

    device.writeConfiguration(at: 0, bytes: [0x03, 0])
    config = device.configurationBytes()
    XCTAssertEqual(config[2], 8)
    XCTAssertEqual(Array(config[8..<16]), bytesLE16(0x18) + bytesLE16(0x5445) + bytesLE16(1) + bytesLE16(1))

    device.writeConfiguration(at: 0, bytes: [0x11, 3])
    config = device.configurationBytes()
    XCTAssertEqual(config[2], 1)
    XCTAssertEqual(config[8], 0x42)

    device.writeConfiguration(at: 0, bytes: [0x12, 0])
    config = device.configurationBytes()
    XCTAssertEqual(config[2], 20)
    XCTAssertEqual(Array(config[8..<12]), bytesLE32(0))
    XCTAssertEqual(Array(config[12..<16]), bytesLE32(32767))

    device.writeConfiguration(at: 0, bytes: [0x11, 9])
    XCTAssertEqual(device.configurationBytes()[2], 0)
  }

  func testEventQueueWritesOneInputEventWithUsedLengthEight() throws {
    let memory = ByteMemory(size: 0x8000)
    let layout = layout()
    var device = try device()
    let event = VirtioInputEvent(type: 1, code: 30, value: 1)
    device.enqueueInputSequence([event, VirtioInputEvent(type: 0, code: 0, value: 0)])
    try descriptor(memory, address: 0x5000, length: 8, flags: 2)
    _ = try XCTUnwrap(device.processEvent(layout: layout, memory: memory))
    XCTAssertEqual(try memory.readBytes(at: 0x5000, count: 8), event.bytes)
    XCTAssertEqual(try memory.readUInt32(at: layout.usedRingAddress(0) + 4), 8)
  }

  func testStatusQueuePassesLedEventToBackendWithZeroUsedLength() throws {
    let memory = ByteMemory(size: 0x8000)
    let layout = layout()
    let backend = InputBackend()
    var device = try device()
    let event = VirtioInputEvent(type: 0x11, code: 0, value: 1)
    try memory.writeBytes(at: 0x4000, bytes: event.bytes)
    try descriptor(memory, address: 0x4000, length: 8, flags: 0)
    _ = try XCTUnwrap(device.processStatus(layout: layout, memory: memory, backend: backend))
    XCTAssertEqual(backend.events, [event])
    XCTAssertEqual(try memory.readUInt32(at: layout.usedRingAddress(0) + 4), 0)
  }
}
