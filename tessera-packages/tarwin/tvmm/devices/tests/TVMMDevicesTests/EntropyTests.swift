import XCTest
@testable import TVMMDevices

private struct PatternEntropy: VirtioEntropySource {
  func randomBytes(maximum count: Int) -> [UInt8] {
    (0..<min(count, 11)).map { UInt8(truncatingIfNeeded: $0 &* 17 &+ 3) }
  }
}

final class EntropyTests: XCTestCase {
  private let descriptorTable: UInt64 = 0x1000
  private let driverArea: UInt64 = 0x2000
  private let deviceArea: UInt64 = 0x3000

  private func layout() -> SplitVirtqueueLayout {
    guard let layout = SplitVirtqueueLayout(
      queueSize: 4, descriptorTable: descriptorTable,
      driverArea: driverArea, deviceArea: deviceArea)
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

  private func initializedDevice() throws -> VirtioEntropyDevice {
    var device = VirtioEntropyDevice()
    try device.writeStatus(VirtioDeviceStatus.acknowledge.rawValue)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue)
    try device.selectFeatures(VirtioFeature.version1 | VirtioFeature.ringIndirectDescriptor)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue
        | VirtioDeviceStatus.featuresOK.rawValue)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue
        | VirtioDeviceStatus.featuresOK.rawValue | VirtioDeviceStatus.driverOK.rawValue)
    return device
  }

  func testEntropyRequestScattersRandomBytesAndPublishesWrittenLength() throws {
    let memory = ByteMemory(size: 0x8000)
    let layout = layout()
    try descriptor(memory, index: 0, address: 0x4000, length: 5, flags: 2 | 1, next: 1)
    try descriptor(memory, index: 1, address: 0x5000, length: 16, flags: 2)
    try memory.writeUInt16(at: layout.availableRingAddress(0), value: 0)
    try memory.writeUInt16(at: layout.availableIndexAddress, value: 1)

    var device = try initializedDevice()
    let interrupt = try XCTUnwrap(
      device.processOne(layout: layout, memory: memory, entropy: PatternEntropy()))
    XCTAssertTrue(interrupt)

    let expected = PatternEntropy().randomBytes(maximum: 21)
    XCTAssertEqual(try memory.readBytes(at: 0x4000, count: 5), Array(expected.prefix(5)))
    XCTAssertEqual(try memory.readBytes(at: 0x5000, count: expected.count - 5), Array(expected.dropFirst(5)))
    XCTAssertEqual(try memory.readUInt32(at: layout.usedRingAddress(0) + 4), UInt32(expected.count))
    XCTAssertNil(try device.processOne(layout: layout, memory: memory, entropy: PatternEntropy()))
  }

  func testEntropyRequestWithDeviceReadablePayloadIsRejected() throws {
    let memory = ByteMemory(size: 0x8000)
    let layout = layout()
    try descriptor(memory, index: 0, address: 0x4000, length: 1, flags: 0)
    try memory.writeUInt16(at: layout.availableRingAddress(0), value: 0)
    try memory.writeUInt16(at: layout.availableIndexAddress, value: 1)

    var device = try initializedDevice()
    XCTAssertThrowsError(
      try device.processOne(layout: layout, memory: memory, entropy: PatternEntropy())
    ) { error in
      XCTAssertEqual(error as? VirtioEntropyError, .requestContainsReadableBuffer)
    }
  }
}
