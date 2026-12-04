import XCTest
@testable import TVMMDevices

private final class PmemBackend: VirtioPmemBackend, @unchecked Sendable {
  var flushes = 0
  func flushPersistentMemory() throws { flushes += 1 }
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

  private func device(shared: Bool = false) throws -> VirtioPmemDevice {
    var device = VirtioPmemDevice(
      regionStart: 0x4000_0000, regionSize: 0x10_0000, sharedMemoryRegion: shared)
    try device.writeStatus(VirtioDeviceStatus.acknowledge.rawValue)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue)
    try device.selectFeatures(
      VirtioFeature.version1 | (shared ? VirtioPmemFeature.sharedMemoryRegion : 0))
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue
        | VirtioDeviceStatus.featuresOK.rawValue)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue
        | VirtioDeviceStatus.featuresOK.rawValue | VirtioDeviceStatus.driverOK.rawValue)
    return device
  }

  private func publish(
    _ memory: ByteMemory, layout: SplitVirtqueueLayout, type: UInt32
  ) throws {
    try memory.writeBytes(at: 0x4000, bytes: bytesLE32(type))
    try descriptor(memory, index: 0, address: 0x4000, length: 4, flags: 1, next: 1)
    try descriptor(memory, index: 1, address: 0x5000, length: 4, flags: 2)
    try memory.writeUInt16(at: layout.availableRingAddress(0), value: 0)
    try memory.writeUInt16(at: layout.availableIndexAddress, value: 1)
  }

  func testFlushPersistsBeforeSuccessfulCompletion() throws {
    let memory = ByteMemory(size: 0x8000)
    let layout = layout()
    let backend = PmemBackend()
    var device = try device()
    try publish(memory, layout: layout, type: VirtioPmemRequestType.flush.rawValue)
    XCTAssertTrue(try XCTUnwrap(device.processOne(layout: layout, memory: memory, backend: backend)))
    XCTAssertEqual(backend.flushes, 1)
    XCTAssertEqual(try memory.readUInt32(at: 0x5000), 0)
    XCTAssertEqual(try memory.readUInt32(at: layout.usedRingAddress(0) + 4), 4)
  }

  func testUnknownRequestReturnsWireNegativeOne() throws {
    let memory = ByteMemory(size: 0x8000)
    let layout = layout()
    let backend = PmemBackend()
    var device = try device()
    try publish(memory, layout: layout, type: 99)
    _ = try XCTUnwrap(device.processOne(layout: layout, memory: memory, backend: backend))
    XCTAssertEqual(backend.flushes, 0)
    XCTAssertEqual(try memory.readUInt32(at: 0x5000), UInt32.max)
  }

  func testSharedMemoryNegotiationZeroesPhysicalConfiguration() throws {
    let shared = try device(shared: true)
    XCTAssertEqual(shared.configurationBytes(), bytesLE64(0) + bytesLE64(0))
    let plain = try device()
    XCTAssertEqual(
      plain.configurationBytes(), bytesLE64(0x4000_0000) + bytesLE64(0x10_0000))
  }
}
