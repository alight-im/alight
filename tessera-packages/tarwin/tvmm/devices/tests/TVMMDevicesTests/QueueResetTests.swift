import XCTest
@testable import TVMMDevices

/// One small split-ring harness shared by the queue-reset behavioral tests.
/// Reusing one ring after reset models the driver's re-enable step: the ring
/// memory still describes the posted chain, while the device-visible consume
/// and publish positions must have returned to their defaults.
private final class ResetQueueHarness {
  let memory = ByteMemory(size: 0x10000)
  let layout: SplitVirtqueueLayout

  init(table: UInt64 = 0x1000, driver: UInt64 = 0x2000, device: UInt64 = 0x3000) {
    guard let layout = SplitVirtqueueLayout(
      queueSize: 8, descriptorTable: table, driverArea: driver, deviceArea: device)
    else { fatalError("test layout is architectural") }
    self.layout = layout
  }

  func descriptor(
    index: Int, address: UInt64, length: UInt32, flags: UInt16, next: UInt16 = 0
  ) throws {
    try memory.writeBytes(
      at: layout.descriptorAddress(index),
      bytes: bytesLE64(address) + bytesLE32(length) + bytesLE16(flags) + bytesLE16(next))
  }

  func publish(head: UInt16, slot: Int = 0, index: UInt16 = 1) throws {
    try memory.writeUInt16(at: layout.availableRingAddress(slot), value: head)
    try memory.writeUInt16(at: layout.availableIndexAddress, value: index)
  }

  func publishReadable(_ bytes: [UInt8], at address: UInt64 = 0x4000) throws {
    try memory.writeBytes(at: address, bytes: bytes)
    try descriptor(index: 0, address: address, length: UInt32(bytes.count), flags: 0)
    try publish(head: 0)
  }

  func publishWritable(length: UInt32, at address: UInt64 = 0x5000) throws {
    try descriptor(index: 0, address: address, length: length, flags: 2)
    try publish(head: 0)
  }
}

private final class ResetEntropySource: VirtioEntropySource, @unchecked Sendable {
  var answers: [VirtioEntropyAnswer]
  var maximums: [Int] = []

  init(_ answers: [VirtioEntropyAnswer]) { self.answers = answers }

  func randomBytes(maximum count: Int) -> VirtioEntropyAnswer {
    maximums.append(count)
    return answers.isEmpty ? .wait : answers.removeFirst()
  }
}

private final class ResetVsockBackend: VirtioVsockBackend, @unchecked Sendable {
  var answer: VirtioVsockTransmitAnswer = .wait
  var attempts = 0
  var packets: [VirtioVsockPacket] = []

  func vsockDidReceiveFromGuest(_ packet: VirtioVsockPacket) -> VirtioVsockTransmitAnswer {
    attempts += 1
    if answer == .completed { packets.append(packet) }
    return answer
  }
}

private let resetRingFeatures = VirtioFeature.ringIndirectDescriptor
  | VirtioFeature.ringEventIndex | VirtioFeature.ringReset

private func selectResetFeatures(
  _ device: inout VirtioEntropyDevice, extra: UInt64 = 0
) throws {
  try device.selectFeatures(
    VirtioFeature.version1 | VirtioFeature.ringIndirectDescriptor
      | VirtioFeature.ringReset | extra)
}

final class QueueResetTests: XCTestCase {
  func testEntropyQueueResetCancelsRetainedWaitAndRequiresNegotiation() throws {
    var device = VirtioEntropyDevice(commonFeatures: resetRingFeatures)
    try selectResetFeatures(&device)
    let harness = ResetQueueHarness()
    try harness.publishWritable(length: 8)
    let entropy = ResetEntropySource([.wait, .bytes([1, 2, 3])])

    XCTAssertEqual(
      try device.processOne(layout: harness.layout, memory: harness.memory, entropy: entropy),
      .waiting)
    XCTAssertEqual(device.requestQueue.nextAvailableIndex, 1)
    XCTAssertEqual(entropy.maximums, [8])

    try device.resetQueue()
    XCTAssertEqual(device.requestQueue.nextAvailableIndex, 0)
    XCTAssertEqual(device.packedRequestQueue.nextAvailableIndex, 0)
    XCTAssertEqual(try harness.memory.readUInt16(at: harness.layout.usedIndexAddress), 0)

    // Re-enable with the same ring resources. The retained pre-transfer head
    // is gone: the source is asked about the newly posted buffer rather than
    // completing the cancelled one first.
    try harness.publishWritable(length: 3, at: 0x6000)
    XCTAssertEqual(
      try device.processOne(layout: harness.layout, memory: harness.memory, entropy: entropy),
      .completed(interrupt: true))
    XCTAssertEqual(entropy.maximums, [8, 3])
    XCTAssertEqual(try harness.memory.readBytes(at: 0x6000, count: 3), [1, 2, 3])

    var unnegotiated = VirtioEntropyDevice()
    try unnegotiated.selectFeatures(
      VirtioFeature.version1 | VirtioFeature.ringIndirectDescriptor)
    XCTAssertThrowsError(try unnegotiated.resetQueue()) { error in
      XCTAssertEqual(error as? VirtioEntropyError, .ringResetNotNegotiated)
    }
  }

  func testIOMMUEventQueueResetKeepsPendingFaultsAsDeviceState() throws {
    var device = VirtioIOMMUDevice(commonFeatures: resetRingFeatures)
    try device.selectFeatures(
      VirtioFeature.version1 | VirtioFeature.ringIndirectDescriptor
        | VirtioFeature.ringReset)
    XCTAssertTrue(device.reportFault(endpoint: 8, address: 0x1000, write: false, reason: 1))
    XCTAssertTrue(device.reportFault(endpoint: 8, address: 0x2000, write: true, reason: 2))
    let harness = ResetQueueHarness()
    try harness.publishWritable(length: 24)

    XCTAssertEqual(try device.processEventOne(layout: harness.layout, memory: harness.memory), true)
    XCTAssertEqual(device.eventQueue.nextAvailableIndex, 1)
    XCTAssertEqual(device.pendingFaultCount, 1)

    try device.resetEventQueue()
    XCTAssertEqual(device.eventQueue.nextAvailableIndex, 0)
    XCTAssertEqual(device.packedEventQueue.nextAvailableIndex, 0)
    XCTAssertEqual(device.pendingFaultCount, 1)

    // Re-enable with the same buffer. The surviving fault is the exact one
    // not published before reset; it is not dropped with the ring state.
    XCTAssertEqual(try device.processEventOne(layout: harness.layout, memory: harness.memory), true)
    let fault = try harness.memory.readBytes(at: 0x5000, count: 24)
    XCTAssertEqual(fault[0], 2)
    XCTAssertEqual(le64(fault[16..<24]), 0x2000)
    XCTAssertEqual(device.pendingFaultCount, 0)

    var unnegotiated = VirtioIOMMUDevice()
    try unnegotiated.selectFeatures(
      VirtioFeature.version1 | VirtioFeature.ringIndirectDescriptor)
    XCTAssertThrowsError(try unnegotiated.resetEventQueue()) { error in
      XCTAssertEqual(error as? VirtioIOMMUError, .ringResetNotNegotiated)
    }
  }

  func testVsockTransmitQueueResetCancelsOnlyPreTransferOwnership() throws {
    var device = VirtioVsockDevice(guestCID: 3, commonFeatures: resetRingFeatures)
    try device.selectFeatures(
      VirtioFeature.version1 | VirtioFeature.ringIndirectDescriptor
        | VirtioFeature.ringReset | VirtioVsockFeature.stream
        | VirtioVsockFeature.noImpliedStream)
    let backend = ResetVsockBackend()
    let harness = ResetQueueHarness()
    let packet = VirtioVsockPacket(
      sourceCID: 3, destinationCID: 2, sourcePort: 1024, destinationPort: 80,
      type: VirtioVsockType.stream, op: VirtioVsockOp.rw, payload: [4, 5, 6])
    try harness.publishReadable(packet.serialized)

    XCTAssertEqual(
      try device.processTransmitOne(
        layout: harness.layout, memory: harness.memory, backend: backend),
      .waiting)
    XCTAssertTrue(device.hasPendingTransmitWork)
    XCTAssertEqual(device.transmitQueue.nextAvailableIndex, 1)
    XCTAssertEqual(backend.attempts, 1)

    try device.resetTransmitQueue()
    XCTAssertFalse(device.hasPendingTransmitWork)
    XCTAssertEqual(device.transmitQueue.nextAvailableIndex, 0)
    XCTAssertEqual(device.packedTransmitQueue.nextAvailableIndex, 0)

    backend.answer = .completed
    XCTAssertEqual(
      try device.processTransmitOne(
        layout: harness.layout, memory: harness.memory, backend: backend),
      .completed(interrupt: true))
    XCTAssertEqual(backend.attempts, 2)
    XCTAssertEqual(backend.packets, [packet])
  }

  func testVsockReceiveAndEventResetsKeepAcceptedDeviceState() throws {
    var device = VirtioVsockDevice(guestCID: 3, commonFeatures: resetRingFeatures)
    try device.selectFeatures(
      VirtioFeature.version1 | VirtioFeature.ringIndirectDescriptor
        | VirtioFeature.ringReset | VirtioVsockFeature.stream
        | VirtioVsockFeature.noImpliedStream)
    let packet = VirtioVsockPacket(
      sourceCID: 2, destinationCID: 3, sourcePort: 80, destinationPort: 1024,
      type: VirtioVsockType.stream, op: VirtioVsockOp.rw, payload: [7])
    XCTAssertTrue(device.enqueueForReceive(packet))

    let receive = ResetQueueHarness()
    try receive.publishWritable(length: 8)
    XCTAssertEqual(try device.processReceiveOne(layout: receive.layout, memory: receive.memory), true)
    XCTAssertEqual(device.receiveQueue.nextAvailableIndex, 1)
    XCTAssertTrue(device.hasPendingReceiveWork)

    try device.resetReceiveQueue()
    XCTAssertEqual(device.receiveQueue.nextAvailableIndex, 0)
    XCTAssertTrue(device.hasPendingReceiveWork)

    try receive.descriptor(index: 0, address: 0x5000, length: 64, flags: 2)
    XCTAssertEqual(try device.processReceiveOne(layout: receive.layout, memory: receive.memory), true)
    let bytes = try receive.memory.readBytes(at: 0x5000, count: packet.serialized.count)
    XCTAssertEqual(bytes, packet.serialized)
    XCTAssertFalse(device.hasPendingReceiveWork)

    device.applyTransportReset(newGuestCID: 4)
    let events = ResetQueueHarness(table: 0x6000, driver: 0x7000, device: 0x8000)
    try events.publishWritable(length: 3, at: 0x6800)
    XCTAssertEqual(try device.processEventOne(layout: events.layout, memory: events.memory), true)
    XCTAssertEqual(device.eventQueue.nextAvailableIndex, 1)
    XCTAssertTrue(device.hasPendingEventWork)

    try device.resetEventQueue()
    XCTAssertEqual(device.eventQueue.nextAvailableIndex, 0)
    XCTAssertTrue(device.hasPendingEventWork)
    try events.descriptor(index: 0, address: 0x6800, length: 4, flags: 2)
    XCTAssertEqual(try device.processEventOne(layout: events.layout, memory: events.memory), true)
    XCTAssertEqual(try events.memory.readBytes(at: 0x6800, count: 4), bytesLE32(0))
    XCTAssertFalse(device.hasPendingEventWork)
  }

  func testSoundEventQueueResetCancelsTheHeldEventBuffer() throws {
    guard var device = VirtioSoundDevice(
      streams: [VirtioSoundStream(id: 0, maxBuffer: 4096, input: false)],
      commonFeatures: resetRingFeatures)
    else { return XCTFail("valid sound profile") }
    try device.selectFeatures(
      VirtioFeature.version1 | VirtioFeature.ringIndirectDescriptor
        | VirtioFeature.ringReset)
    let harness = ResetQueueHarness()
    try harness.publishWritable(length: 16)

    XCTAssertEqual(
      try device.processEvent(layout: harness.layout, memory: harness.memory), .waiting)
    XCTAssertEqual(device.eventQueue.nextAvailableIndex, 1)
    XCTAssertEqual(
      try device.processEvent(layout: harness.layout, memory: harness.memory), .waiting)
    XCTAssertEqual(device.eventQueue.nextAvailableIndex, 1)

    try device.resetQueue(.event)
    XCTAssertEqual(device.eventQueue.nextAvailableIndex, 0)
    XCTAssertEqual(device.packedEventQueue.nextAvailableIndex, 0)

    // Re-enable with the same buffer. Cancellation does not fabricate a
    // completion or consume a younger buffer: exactly one buffer is held again.
    XCTAssertEqual(
      try device.processEvent(layout: harness.layout, memory: harness.memory), .waiting)
    XCTAssertEqual(device.eventQueue.nextAvailableIndex, 1)

    var unnegotiated = try XCTUnwrap(
      VirtioSoundDevice(streams: [VirtioSoundStream(id: 0, maxBuffer: 4096, input: false)]))
    try unnegotiated.selectFeatures(
      VirtioFeature.version1 | VirtioFeature.ringIndirectDescriptor)
    XCTAssertThrowsError(try unnegotiated.resetQueue(.event)) { error in
      XCTAssertEqual(error as? VirtioSoundError, .ringResetNotNegotiated)
    }
  }
}
