import XCTest
@testable import TVMMDevices

private final class NetworkBackend: VirtioNetworkBackend, @unchecked Sendable {
  var frames: [(Int, [UInt8])] = []
  var link: [Bool] = []
  func transmitNetworkFrame(_ frame: [UInt8], queuePair: Int) { frames.append((queuePair, frame)) }
  func networkLinkStatusDidChange(up: Bool) { link.append(up) }
}

final class NetworkTests: XCTestCase {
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

  private func device(pairs: Int = 2, mergeable: Bool = false) throws -> VirtioNetworkDevice {
    var device = VirtioNetworkDevice(
      mac: [2, 3, 4, 5, 6, 7], maximumQueuePairs: pairs, mtu: 1500)
    try device.writeStatus(VirtioDeviceStatus.acknowledge.rawValue)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue)
    var accepted = VirtioFeature.version1 | VirtioNetworkFeature.checksum
      | VirtioNetworkFeature.guestChecksum | VirtioNetworkFeature.mtu
      | VirtioNetworkFeature.mac | VirtioNetworkFeature.status
      | VirtioNetworkFeature.controlQueue | VirtioNetworkFeature.controlReceive
      | VirtioNetworkFeature.controlVLAN | VirtioNetworkFeature.controlReceiveExtra
      | VirtioNetworkFeature.guestAnnounce | VirtioNetworkFeature.multiQueue
      | VirtioNetworkFeature.controlMACAddress
    if mergeable { accepted |= VirtioNetworkFeature.mergeableReceiveBuffers }
    try device.selectFeatures(accepted)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue
        | VirtioDeviceStatus.featuresOK.rawValue)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue
        | VirtioDeviceStatus.featuresOK.rawValue | VirtioDeviceStatus.driverOK.rawValue)
    return device
  }

  private func publish(
    _ memory: ByteMemory, layout: SplitVirtqueueLayout, readable: [UInt8], writable: Int = 0
  ) throws {
    try memory.writeBytes(at: 0x4000, bytes: readable)
    if writable == 0 {
      try descriptor(memory, index: 0, address: 0x4000, length: UInt32(readable.count), flags: 0)
    } else {
      try descriptor(
        memory, index: 0, address: 0x4000, length: UInt32(readable.count), flags: 1, next: 1)
      try descriptor(memory, index: 1, address: 0x5000, length: UInt32(writable), flags: 2)
    }
    try memory.writeUInt16(at: layout.availableRingAddress(0), value: 0)
    try memory.writeUInt16(at: layout.availableIndexAddress, value: 1)
  }

  private func frame() -> [UInt8] {
    [2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 0x08, 0]
      + [UInt8](repeating: 0x55, count: 46)
  }

  func testTransmitConsumesFrameAndCompletesChecksum() throws {
    let memory = ByteMemory(size: 0x9000)
    let layout = layout()
    let backend = NetworkBackend()
    var device = try device()
    var frame = frame()
    // Pretend the transport checksum field is ten bytes after offset 14.
    frame += [0, 0]
    var header = [UInt8](repeating: 0, count: 12)
    header[0] = 1
    header[6] = 14; header[8] = 10
    try publish(memory, layout: layout, readable: header + frame)
    _ = try XCTUnwrap(device.processTransmit(queuePair: 0, layout: layout, memory: memory, backend: backend))
    XCTAssertEqual(backend.frames.count, 1)
    XCTAssertEqual(backend.frames[0].0, 0)
    XCTAssertNotEqual(backend.frames[0].1[24...25], ArraySlice([0, 0]))
    XCTAssertEqual(try memory.readUInt32(at: layout.usedRingAddress(0) + 4), 0)
  }

  func testReceiveWritesModernHeaderPacketAndDataValidFlag() throws {
    let memory = ByteMemory(size: 0x9000)
    let layout = layout()
    var device = try device()
    let frame = frame()
    device.enqueueReceive(VirtioNetworkRxPacket(frame: frame, checksumValid: true), queuePair: 0)
    try descriptor(memory, index: 0, address: 0x5000, length: 1600, flags: 2)
    try memory.writeUInt16(at: layout.availableRingAddress(0), value: 0)
    try memory.writeUInt16(at: layout.availableIndexAddress, value: 1)
    _ = try XCTUnwrap(device.processReceive(queuePair: 0, layout: layout, memory: memory))
    let written = try memory.readBytes(at: 0x5000, count: 12 + frame.count)
    XCTAssertEqual(Array(written[0..<12])[0], 2)
    XCTAssertEqual(Array(written[0..<12])[10], 1)
    XCTAssertEqual(Array(written.dropFirst(12)), frame)
    XCTAssertEqual(try memory.readUInt32(at: layout.usedRingAddress(0) + 4), UInt32(12 + frame.count))
  }

  func testReceiveWithoutMergeableBuffersUsesOneScatteredBuffer() throws {
    let memory = ByteMemory(size: 0x9000)
    let layout = layout()
    var device = try device()
    let frame = frame()
    device.enqueueReceive(VirtioNetworkRxPacket(frame: frame), queuePair: 0)
    try descriptor(memory, index: 0, address: 0x5000, length: 20, flags: 3, next: 1)
    try descriptor(memory, index: 1, address: 0x6000, length: 1600, flags: 2)
    try memory.writeUInt16(at: layout.availableRingAddress(0), value: 0)
    try memory.writeUInt16(at: layout.availableIndexAddress, value: 1)

    _ = try XCTUnwrap(device.processReceive(queuePair: 0, layout: layout, memory: memory))

    let first = try memory.readBytes(at: 0x5000, count: 20)
    let rest = try memory.readBytes(at: 0x6000, count: 12 + frame.count - 20)
    let written = first + rest
    XCTAssertEqual(Array(written[0..<12])[10], 1)
    XCTAssertEqual(Array(written.dropFirst(12)), frame)
    XCTAssertEqual(try memory.readUInt32(at: layout.usedRingAddress(0) + 4), UInt32(12 + frame.count))
  }

  func testMergeableReceiveHoldsPartialBuffersThenPublishesOneAtomicPacket() throws {
    let memory = ByteMemory(size: 0x9000)
    let layout = layout()
    var device = try device(mergeable: true)
    let frame = frame()
    device.enqueueReceive(VirtioNetworkRxPacket(frame: frame, checksumValid: true), queuePair: 0)
    try descriptor(memory, index: 0, address: 0x5000, length: 24, flags: 2)
    try memory.writeUInt16(at: layout.availableRingAddress(0), value: 0)
    try memory.writeUInt16(at: layout.availableIndexAddress, value: 1)

    XCTAssertNil(try device.processReceive(queuePair: 0, layout: layout, memory: memory))
    XCTAssertEqual(try memory.readUInt16(at: layout.usedIndexAddress), 0)

    try descriptor(memory, index: 1, address: 0x6000, length: 32, flags: 2)
    try descriptor(memory, index: 2, address: 0x7000, length: 24, flags: 2)
    try memory.writeUInt16(at: layout.availableRingAddress(1), value: 1)
    try memory.writeUInt16(at: layout.availableRingAddress(2), value: 2)
    try memory.writeUInt16(at: layout.availableIndexAddress, value: 3)
    _ = try XCTUnwrap(device.processReceive(queuePair: 0, layout: layout, memory: memory))

    let first = try memory.readBytes(at: 0x5000, count: 24)
    let second = try memory.readBytes(at: 0x6000, count: 32)
    let third = try memory.readBytes(at: 0x7000, count: 16)
    XCTAssertEqual(Array(first[0..<12])[0], 2)
    XCTAssertEqual(Array(first[0..<12])[10], 3)
    XCTAssertEqual(Array(first[0..<12])[11], 0)
    XCTAssertEqual(Array(first.dropFirst(12)) + second + third, frame)
    XCTAssertEqual(try memory.readUInt16(at: layout.usedIndexAddress), 3)
    XCTAssertEqual(try memory.readUInt32(at: layout.usedRingAddress(0) + 4), 24)
    XCTAssertEqual(try memory.readUInt32(at: layout.usedRingAddress(1) + 4), 32)
    XCTAssertEqual(try memory.readUInt32(at: layout.usedRingAddress(2) + 4), 16)
  }

  func testControlEnablesSecondQueuePairAndMacFilterDropsOtherUnicast() throws {
    let memory = ByteMemory(size: 0x9000)
    let layout = layout()
    var device = try device()
    try publish(memory, layout: layout, readable: [4, 0] + bytesLE16(2), writable: 1)
    _ = try XCTUnwrap(device.processControl(layout: layout, memory: memory))
    XCTAssertEqual(try memory.readUInt8(at: 0x5000), 0)
    XCTAssertEqual(device.activeQueuePairs, 2)

    var foreign = frame(); foreign[0] = 9
    device.enqueueReceive(VirtioNetworkRxPacket(frame: foreign), queuePair: 1)
    XCTAssertNil(try device.processReceive(queuePair: 1, layout: layout, memory: memory))
    device.enqueueReceive(VirtioNetworkRxPacket(frame: frame()), queuePair: 1)
    try descriptor(memory, index: 0, address: 0x5000, length: 1600, flags: 2)
    try memory.writeUInt16(at: layout.availableIndexAddress, value: 2)
    XCTAssertNotNil(try device.processReceive(queuePair: 1, layout: layout, memory: memory))
  }

  func testControlRejectsInvalidCommandWithErrorAck() throws {
    let memory = ByteMemory(size: 0x8000)
    let layout = layout()
    var device = try device()
    try publish(memory, layout: layout, readable: [99, 1], writable: 1)
    _ = try XCTUnwrap(device.processControl(layout: layout, memory: memory))
    XCTAssertEqual(try memory.readUInt8(at: 0x5000), 1)
    XCTAssertEqual(try memory.readUInt32(at: layout.usedRingAddress(0) + 4), 1)
  }

  func testAnnounceSetAndAcknowledgeClearConfigurationStatus() throws {
    let memory = ByteMemory(size: 0x8000)
    let layout = layout()
    var device = try device()
    device.requestAnnounce()
    XCTAssertEqual(le16(Array(device.configurationBytes()[6..<8])[...]), 3)
    try publish(memory, layout: layout, readable: [3, 0], writable: 1)
    _ = try XCTUnwrap(device.processControl(layout: layout, memory: memory))
    XCTAssertEqual(try memory.readUInt8(at: 0x5000), 0)
    XCTAssertEqual(le16(Array(device.configurationBytes()[6..<8])[...]), 1)
  }
}
