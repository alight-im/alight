import XCTest
@testable import TVMMDevices

private func entropyPattern(maximum count: Int) -> [UInt8] {
  (0..<min(count, 11)).map { UInt8(truncatingIfNeeded: $0 &* 17 &+ 3) }
}

private struct PatternEntropy: VirtioEntropySource {
  func randomBytes(maximum count: Int) -> VirtioEntropyAnswer {
    .bytes(entropyPattern(maximum: count))
  }
}

private final class ControlledEntropy: VirtioEntropySource, @unchecked Sendable {
  var answers: [VirtioEntropyAnswer]
  var maximums: [Int] = []

  init(_ answers: [VirtioEntropyAnswer]) {
    self.answers = answers
  }

  func randomBytes(maximum count: Int) -> VirtioEntropyAnswer {
    maximums.append(count)
    return answers.isEmpty ? .wait : answers.removeFirst()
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

  private func publishFirstBufferPair(_ memory: ByteMemory, layout: SplitVirtqueueLayout) throws {
    try descriptor(memory, index: 0, address: 0x4000, length: 5, flags: 2 | 1, next: 1)
    try descriptor(memory, index: 1, address: 0x5000, length: 16, flags: 2)
    try memory.writeUInt16(at: layout.availableRingAddress(0), value: 0)
    try memory.writeUInt16(at: layout.availableIndexAddress, value: 1)
  }

  func testEntropyRequestScattersRandomBytesAndPublishesWrittenLength() throws {
    let memory = ByteMemory(size: 0x8000)
    let layout = layout()
    try publishFirstBufferPair(memory, layout: layout)

    var device = try initializedDevice()
    let result = try device.processOne(layout: layout, memory: memory, entropy: PatternEntropy())
    XCTAssertEqual(result, .completed(interrupt: true))

    let expected = entropyPattern(maximum: 21)
    XCTAssertEqual(try memory.readBytes(at: 0x4000, count: 5), Array(expected.prefix(5)))
    XCTAssertEqual(try memory.readBytes(at: 0x5000, count: expected.count - 5), Array(expected.dropFirst(5)))
    XCTAssertEqual(try memory.readUInt32(at: layout.usedRingAddress(0) + 4), UInt32(expected.count))
    XCTAssertEqual(
      try device.processOne(layout: layout, memory: memory, entropy: PatternEntropy()), .idle)
  }

  func testEntropyWaitRetainsChainAheadOfYoungerWork() throws {
    let memory = ByteMemory(size: 0x8000)
    let layout = layout()
    try publishFirstBufferPair(memory, layout: layout)
    try descriptor(memory, index: 2, address: 0x6000, length: 7, flags: 2)
    try memory.writeUInt16(at: layout.availableRingAddress(1), value: 2)
    try memory.writeUInt16(at: layout.availableIndexAddress, value: 2)
    let entropy = ControlledEntropy([
      .wait,
      .bytes([9, 8, 7]),
      .bytes([70, 71]),
    ])
    var device = try initializedDevice()

    let initial = try device.processOne(layout: layout, memory: memory, entropy: entropy)
    XCTAssertEqual(initial, .waiting)
    XCTAssertEqual(entropy.maximums, [21])
    XCTAssertEqual(try memory.readBytes(at: 0x4000, count: 5), [0, 0, 0, 0, 0])
    XCTAssertEqual(try memory.readUInt16(at: layout.usedIndexAddress), 0)

    let retried = try device.processOne(layout: layout, memory: memory, entropy: entropy)
    XCTAssertEqual(retried, .completed(interrupt: true))
    XCTAssertEqual(entropy.maximums, [21, 21])
    XCTAssertEqual(try memory.readBytes(at: 0x4000, count: 3), [9, 8, 7])
    XCTAssertEqual(try memory.readUInt32(at: layout.usedRingAddress(0)), 0)
    XCTAssertEqual(try memory.readUInt32(at: layout.usedRingAddress(0) + 4), 3)
    XCTAssertEqual(try memory.readUInt16(at: layout.usedIndexAddress), 1)

    let younger = try device.processOne(layout: layout, memory: memory, entropy: entropy)
    XCTAssertEqual(younger, .completed(interrupt: true))
    XCTAssertEqual(try memory.readBytes(at: 0x6000, count: 2), [70, 71])
    XCTAssertEqual(try memory.readUInt32(at: layout.usedRingAddress(1)), 2)
    XCTAssertEqual(try memory.readUInt32(at: layout.usedRingAddress(1) + 4), 2)
    XCTAssertEqual(try memory.readUInt16(at: layout.usedIndexAddress), 2)
  }

  func testEntropyResetCancelsRetainedHostWait() throws {
    let memory = ByteMemory(size: 0x8000)
    let layout = layout()
    try publishFirstBufferPair(memory, layout: layout)
    let entropy = ControlledEntropy([.wait])
    var device = try initializedDevice()

    let initial = try device.processOne(layout: layout, memory: memory, entropy: entropy)
    XCTAssertEqual(initial, .waiting)
    try device.writeStatus(0)

    XCTAssertEqual(device.requestQueue.nextAvailableIndex, 0)
    XCTAssertEqual(try memory.readUInt16(at: layout.usedIndexAddress), 0)
    XCTAssertEqual(try memory.readBytes(at: 0x4000, count: 5), [0, 0, 0, 0, 0])
    XCTAssertEqual(entropy.maximums, [21])
  }

  func testEntropyRequestWithDeviceReadablePayloadBreaksQueueUntilReset() throws {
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
    XCTAssertTrue(device.requestQueue.broken)
    XCTAssertThrowsError(
      try device.processOne(layout: layout, memory: memory, entropy: PatternEntropy())
    ) { error in
      XCTAssertEqual(error as? SplitVirtqueueError, .descriptorLoop)
    }
    try device.writeStatus(0)
    XCTAssertFalse(device.requestQueue.broken)
  }

  func testEntropySourceContractViolationBreaksQueueWithoutPublishing() throws {
    let memory = ByteMemory(size: 0x8000)
    let layout = layout()
    try publishFirstBufferPair(memory, layout: layout)
    let entropy = ControlledEntropy([.bytes([])])
    var device = try initializedDevice()

    XCTAssertThrowsError(
      try device.processOne(layout: layout, memory: memory, entropy: entropy)
    ) { error in
      XCTAssertEqual(error as? VirtioEntropyError, .entropySourceReturnedNoBytes)
    }
    XCTAssertTrue(device.requestQueue.broken)
    XCTAssertEqual(try memory.readUInt16(at: layout.usedIndexAddress), 0)
    XCTAssertEqual(try memory.readBytes(at: 0x4000, count: 5), [0, 0, 0, 0, 0])
  }

  private func packedLayout(_ size: Int = 4) -> PackedVirtqueueLayout {
    guard let layout = PackedVirtqueueLayout(
      queueSize: size, descriptorRing: descriptorTable,
      driverArea: driverArea, deviceArea: deviceArea)
    else { fatalError("test layout is architectural") }
    return layout
  }

  private func packedDescriptor(
    _ memory: ByteMemory, index: Int, address: UInt64, length: UInt32,
    id: UInt16, flags: UInt16, at base: UInt64? = nil
  ) throws {
    try memory.writeBytes(
      at: (base ?? descriptorTable) + UInt64(index) * 16,
      bytes: bytesLE64(address) + bytesLE32(length) + bytesLE16(id) + bytesLE16(flags))
  }

  private func initializedPackedDevice() throws -> VirtioEntropyDevice {
    var device = VirtioEntropyDevice(
      commonFeatures: VirtioFeature.ringIndirectDescriptor | VirtioFeature.ringEventIndex
        | VirtioFeature.ringPacked)
    try device.writeStatus(VirtioDeviceStatus.acknowledge.rawValue)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue)
    try device.selectFeatures(
      VirtioFeature.version1 | VirtioFeature.ringIndirectDescriptor
        | VirtioFeature.ringEventIndex | VirtioFeature.ringPacked)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue
        | VirtioDeviceStatus.featuresOK.rawValue)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue
        | VirtioDeviceStatus.featuresOK.rawValue | VirtioDeviceStatus.driverOK.rawValue)
    return device
  }

  private func publishFirstPackedBufferPair(_ memory: ByteMemory) throws {
    let available = VirtioPackedDescriptorFlag.available
    let next = VirtioPackedDescriptorFlag.next
    let write = VirtioPackedDescriptorFlag.write
    try packedDescriptor(
      memory, index: 0, address: 0x4000, length: 5, id: 0,
      flags: available | write | next)
    try packedDescriptor(
      memory, index: 1, address: 0x5000, length: 16, id: 0x42,
      flags: available | write)
  }

  func testPackedEntropyRequestScattersBytesAndPublishesOneUsedDescriptor() throws {
    let memory = ByteMemory(size: 0x8000)
    let layout = packedLayout()
    try publishFirstPackedBufferPair(memory)

    var device = try initializedPackedDevice()
    let result = try device.processOnePacked(
      layout: layout, memory: memory, entropy: PatternEntropy())
    XCTAssertEqual(result, .completed(interrupt: true))

    let expected = entropyPattern(maximum: 21)
    XCTAssertEqual(try memory.readBytes(at: 0x4000, count: 5), Array(expected.prefix(5)))
    XCTAssertEqual(
      try memory.readBytes(at: 0x5000, count: expected.count - 5), Array(expected.dropFirst(5)))
    XCTAssertEqual(try memory.readUInt64(at: layout.descriptorAddress(0)), 0)
    XCTAssertEqual(
      try memory.readUInt32(at: layout.descriptorAddress(0) + 8), UInt32(expected.count))
    XCTAssertEqual(try memory.readUInt16(at: layout.descriptorAddress(0) + 12), 0x42)
    XCTAssertEqual(
      try memory.readUInt16(at: layout.descriptorAddress(0) + 14),
      VirtioPackedDescriptorFlag.available | VirtioPackedDescriptorFlag.used
        | VirtioPackedDescriptorFlag.write)
    XCTAssertEqual(device.packedRequestQueue.nextAvailableIndex, 2)
    XCTAssertEqual(
      try device.processOnePacked(layout: layout, memory: memory, entropy: PatternEntropy()),
      .idle)
  }

  func testPackedEntropyIndirectRequestScattersAcrossTheWholeTable() throws {
    let memory = ByteMemory(size: 0x9000)
    let layout = packedLayout()
    let available = VirtioPackedDescriptorFlag.available
    let indirect = VirtioPackedDescriptorFlag.indirect
    let write = VirtioPackedDescriptorFlag.write
    try packedDescriptor(
      memory, index: 0, address: 0x7000, length: 32, id: 0x77,
      flags: available | indirect)
    try packedDescriptor(
      memory, index: 0, address: 0x4000, length: 5, id: 0xffff,
      flags: write, at: 0x7000)
    try packedDescriptor(
      memory, index: 1, address: 0x5000, length: 16, id: 0xffff,
      flags: write, at: 0x7000)

    var device = try initializedPackedDevice()
    XCTAssertEqual(
      try device.processOnePacked(layout: layout, memory: memory, entropy: PatternEntropy()),
      .completed(interrupt: true))

    let expected = entropyPattern(maximum: 21)
    XCTAssertEqual(try memory.readBytes(at: 0x4000, count: 5), Array(expected.prefix(5)))
    XCTAssertEqual(
      try memory.readBytes(at: 0x5000, count: expected.count - 5), Array(expected.dropFirst(5)))
    XCTAssertEqual(device.packedRequestQueue.nextAvailableIndex, 1)
    XCTAssertEqual(try memory.readUInt16(at: layout.descriptorAddress(0) + 12), 0x77)
    XCTAssertEqual(
      try memory.readUInt32(at: layout.descriptorAddress(0) + 8), UInt32(expected.count))
  }

  func testPackedEntropyCompletionHonoursDriverEventSuppression() throws {
    let memory = ByteMemory(size: 0x8000)
    let layout = packedLayout()
    try publishFirstPackedBufferPair(memory)
    try memory.writeBytes(
      at: layout.driverArea,
      bytes: PackedVirtqueue.eventSuppressionBytes(
        offset: 0, wrap: false, flags: VirtioPackedEventFlag.disable))

    var device = try initializedPackedDevice()
    XCTAssertEqual(
      try device.processOnePacked(layout: layout, memory: memory, entropy: PatternEntropy()),
      .completed(interrupt: false))
  }

  func testPackedEntropySecondPassUsesInvertedAvailabilityPolarity() throws {
    let memory = ByteMemory(size: 0x8000)
    let layout = packedLayout(2)
    try publishFirstPackedBufferPair(memory)
    var device = try initializedPackedDevice()
    XCTAssertEqual(
      try device.processOnePacked(layout: layout, memory: memory, entropy: PatternEntropy()),
      .completed(interrupt: true))
    XCTAssertEqual(device.packedRequestQueue.nextAvailableIndex, 0)
    XCTAssertFalse(device.packedRequestQueue.availableWrapCounter)

    // On the second pass a conforming available descriptor has AVAIL clear
    // and USED set. Its zero-or-more-byte completion has both pass bits clear.
    try packedDescriptor(
      memory, index: 0, address: 0x6000, length: 7, id: 0x99,
      flags: VirtioPackedDescriptorFlag.used | VirtioPackedDescriptorFlag.write)
    XCTAssertEqual(
      try device.processOnePacked(layout: layout, memory: memory, entropy: PatternEntropy()),
      .completed(interrupt: true))
    let expected = entropyPattern(maximum: 7)
    XCTAssertEqual(try memory.readBytes(at: 0x6000, count: expected.count), expected)
    XCTAssertEqual(try memory.readUInt16(at: layout.descriptorAddress(0) + 12), 0x99)
    XCTAssertEqual(
      try memory.readUInt16(at: layout.descriptorAddress(0) + 14),
      VirtioPackedDescriptorFlag.write)
  }

  func testPackedEntropyWaitRetriesTheSameChainBeforeYoungerWork() throws {
    let memory = ByteMemory(size: 0x8000)
    let layout = packedLayout()
    try publishFirstPackedBufferPair(memory)
    try packedDescriptor(
      memory, index: 2, address: 0x6000, length: 7, id: 0x43,
      flags: VirtioPackedDescriptorFlag.available | VirtioPackedDescriptorFlag.write)
    let entropy = ControlledEntropy([
      .wait,
      .bytes([9, 8, 7]),
      .bytes([70, 71]),
    ])
    var device = try initializedPackedDevice()

    XCTAssertEqual(
      try device.processOnePacked(layout: layout, memory: memory, entropy: entropy), .waiting)
    XCTAssertEqual(entropy.maximums, [21])
    XCTAssertEqual(try memory.readBytes(at: 0x4000, count: 5), [0, 0, 0, 0, 0])
    XCTAssertEqual(try memory.readUInt16(at: layout.descriptorAddress(0) + 14), 0)

    XCTAssertEqual(
      try device.processOnePacked(layout: layout, memory: memory, entropy: entropy),
      .completed(interrupt: true))
    XCTAssertEqual(entropy.maximums, [21, 21])
    XCTAssertEqual(try memory.readBytes(at: 0x4000, count: 3), [9, 8, 7])
    XCTAssertEqual(try memory.readUInt16(at: layout.descriptorAddress(0) + 12), 0x42)
    XCTAssertEqual(try memory.readUInt32(at: layout.descriptorAddress(0) + 8), 3)
    XCTAssertEqual(try memory.readUInt16(at: layout.descriptorAddress(2) + 14),
      VirtioPackedDescriptorFlag.available | VirtioPackedDescriptorFlag.write)

    XCTAssertEqual(
      try device.processOnePacked(layout: layout, memory: memory, entropy: entropy),
      .completed(interrupt: true))
    XCTAssertEqual(entropy.maximums, [21, 21, 7])
    XCTAssertEqual(try memory.readBytes(at: 0x6000, count: 2), [70, 71])
    XCTAssertEqual(try memory.readUInt16(at: layout.descriptorAddress(2) + 12), 0x43)
    XCTAssertEqual(try memory.readUInt32(at: layout.descriptorAddress(2) + 8), 2)
  }

  func testPackedEntropyResetCancelsRetainedHostWait() throws {
    let memory = ByteMemory(size: 0x8000)
    let layout = packedLayout()
    try publishFirstPackedBufferPair(memory)
    let entropy = ControlledEntropy([.wait])
    var device = try initializedPackedDevice()

    XCTAssertEqual(
      try device.processOnePacked(layout: layout, memory: memory, entropy: entropy), .waiting)
    try device.writeStatus(0)

    XCTAssertEqual(device.packedRequestQueue.nextAvailableIndex, 0)
    XCTAssertTrue(device.packedRequestQueue.availableWrapCounter)
    XCTAssertEqual(try memory.readBytes(at: 0x4000, count: 5), [0, 0, 0, 0, 0])
    XCTAssertEqual(entropy.maximums, [21])
  }

  func testPackedEntropyReadablePayloadBreaksPackedQueueUntilReset() throws {
    let memory = ByteMemory(size: 0x8000)
    let layout = packedLayout()
    try packedDescriptor(
      memory, index: 0, address: 0x4000, length: 1, id: 1,
      flags: VirtioPackedDescriptorFlag.available)

    var device = try initializedPackedDevice()
    XCTAssertThrowsError(
      try device.processOnePacked(layout: layout, memory: memory, entropy: PatternEntropy())
    ) { error in
      XCTAssertEqual(error as? VirtioEntropyError, .requestContainsReadableBuffer)
    }
    XCTAssertTrue(device.packedRequestQueue.broken)
    XCTAssertThrowsError(
      try device.processOnePacked(layout: layout, memory: memory, entropy: PatternEntropy())
    ) { error in
      XCTAssertEqual(error as? PackedVirtqueueError, .queueBroken)
    }
    try device.writeStatus(0)
    XCTAssertFalse(device.packedRequestQueue.broken)
  }

  func testEntropyServiceRefusesTheRingModeFeatureNegotiationDidNotSelect() throws {
    let memory = ByteMemory(size: 0x8000)
    var packedDevice = try initializedPackedDevice()
    XCTAssertThrowsError(
      try packedDevice.processOne(layout: layout(), memory: memory, entropy: PatternEntropy())
    ) { error in
      XCTAssertEqual(error as? VirtioEntropyError, .ringModeNotNegotiated)
    }
    XCTAssertFalse(packedDevice.requestQueue.broken)
    XCTAssertFalse(packedDevice.packedRequestQueue.broken)

    var splitDevice = try initializedDevice()
    XCTAssertThrowsError(
      try splitDevice.processOnePacked(
        layout: packedLayout(), memory: memory, entropy: PatternEntropy())
    ) { error in
      XCTAssertEqual(error as? VirtioEntropyError, .ringModeNotNegotiated)
    }
    XCTAssertFalse(splitDevice.requestQueue.broken)
    XCTAssertFalse(splitDevice.packedRequestQueue.broken)
  }
}
