import XCTest
@testable import TVMMDevices

private final class VsockBackend: VirtioVsockBackend, @unchecked Sendable {
  var packets: [VirtioVsockPacket] = []
  func vsockDidReceiveFromGuest(_ packet: VirtioVsockPacket) { packets.append(packet) }
}

final class VsockTests: XCTestCase {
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

  private func device() throws -> VirtioVsockDevice {
    var device = VirtioVsockDevice(guestCID: 3)
    try device.writeStatus(VirtioDeviceStatus.acknowledge.rawValue)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue)
    try device.selectFeatures(
      VirtioFeature.version1 | VirtioVsockFeature.stream | VirtioVsockFeature.seqpacket
        | VirtioVsockFeature.noImpliedStream)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue
        | VirtioDeviceStatus.featuresOK.rawValue)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue
        | VirtioDeviceStatus.featuresOK.rawValue | VirtioDeviceStatus.driverOK.rawValue)
    return device
  }

  private func streamPacket(
    op: UInt16 = VirtioVsockOp.rw, type: UInt16 = VirtioVsockType.stream,
    payload: [UInt8] = [1, 2, 3, 4]
  ) -> VirtioVsockPacket {
    VirtioVsockPacket(
      sourceCID: 3, destinationCID: 2, sourcePort: 1024, destinationPort: 80,
      type: type, op: op, bufferAllocation: 4096, forwardCount: 7, payload: payload)
  }

  /// Post a tx chain holding `bytes` readable at 0x4000 and ring one entry.
  private func postTx(_ memory: ByteMemory, layout: SplitVirtqueueLayout, bytes: [UInt8]) throws {
    try memory.writeBytes(at: 0x4000, bytes: bytes)
    try descriptor(memory, index: 0, address: 0x4000, length: UInt32(bytes.count), flags: 0)
    try memory.writeUInt16(at: layout.availableRingAddress(0), value: 0)
    try memory.writeUInt16(at: layout.availableIndexAddress, value: 1)
  }

  /// Post one writable rx/event buffer of `count` bytes at 0x5000.
  private func postWritable(
    _ memory: ByteMemory, layout: SplitVirtqueueLayout, count: Int, head: UInt16 = 0,
    ringSlot: Int = 0, availableIndex: UInt16 = 1
  ) throws {
    try descriptor(memory, index: Int(head), address: 0x5000, length: UInt32(count), flags: 2)
    try memory.writeUInt16(at: layout.availableRingAddress(ringSlot), value: head)
    try memory.writeUInt16(at: layout.availableIndexAddress, value: availableIndex)
  }

  func testTransmitDeliversValidatedStreamPacketToBackend() throws {
    let memory = ByteMemory(size: 0x9000)
    let layout = layout()
    let backend = VsockBackend()
    var device = try device()
    let packet = streamPacket()
    try postTx(memory, layout: layout, bytes: packet.serialized)
    _ = try XCTUnwrap(
      device.processTransmitOne(layout: layout, memory: memory, backend: backend))
    XCTAssertEqual(backend.packets, [packet])
    XCTAssertEqual(try memory.readUInt32(at: layout.usedRingAddress(0) + 4), 0)
  }

  func testTransmitUsesHeaderLengthNotBufferCapacity() throws {
    let memory = ByteMemory(size: 0x9000)
    let layout = layout()
    let backend = VsockBackend()
    var device = try device()
    let packet = streamPacket(payload: [9, 8])
    // Slack beyond the header's length is buffer capacity, not payload.
    try postTx(memory, layout: layout, bytes: packet.serialized + [0xaa, 0xbb, 0xcc])
    _ = try XCTUnwrap(
      device.processTransmitOne(layout: layout, memory: memory, backend: backend))
    XCTAssertEqual(backend.packets.first?.payload, [9, 8])
  }

  func testTransmitUnknownTypeAnsweredWithRstAndNotForwarded() throws {
    let memory = ByteMemory(size: 0x9000)
    let layout = layout()
    let backend = VsockBackend()
    var device = try device()
    let packet = streamPacket(type: 77)
    try postTx(memory, layout: layout, bytes: packet.serialized)
    _ = try XCTUnwrap(
      device.processTransmitOne(layout: layout, memory: memory, backend: backend))
    XCTAssertTrue(backend.packets.isEmpty)
    XCTAssertTrue(device.hasPendingReceiveWork)

    try postWritable(memory, layout: layout, count: 512)
    _ = try XCTUnwrap(device.processReceiveOne(layout: layout, memory: memory))
    let written = try memory.readBytes(at: 0x5000, count: VirtioVsockPacket.headerByteCount)
    let rst = try XCTUnwrap(VirtioVsockPacket(headerBytes: written, payload: []))
    XCTAssertEqual(rst.op, VirtioVsockOp.rst)
    // The reply is mirrored towards the source of the offending packet.
    XCTAssertEqual(rst.destinationCID, 3)
    XCTAssertEqual(rst.sourceCID, 2)
    XCTAssertEqual(rst.sourcePort, 80)
    XCTAssertEqual(rst.destinationPort, 1024)
  }

  func testTransmitRejectsWritableChain() throws {
    let memory = ByteMemory(size: 0x9000)
    let layout = layout()
    let backend = VsockBackend()
    var device = try device()
    // A writable descriptor in tx is a protocol violation.
    try descriptor(memory, index: 0, address: 0x4000, length: 64, flags: 2)
    try memory.writeUInt16(at: layout.availableRingAddress(0), value: 0)
    try memory.writeUInt16(at: layout.availableIndexAddress, value: 1)
    XCTAssertThrowsError(
      try device.processTransmitOne(layout: layout, memory: memory, backend: backend)
    ) { XCTAssertEqual($0 as? VirtioVsockError, .transmitContainsWritableBuffer) }
  }

  func testTransmitRejectsTruncatedHeader() throws {
    let memory = ByteMemory(size: 0x9000)
    let layout = layout()
    let backend = VsockBackend()
    var device = try device()
    // Fewer readable bytes than the 44-byte header.
    try postTx(memory, layout: layout, bytes: [UInt8](repeating: 0, count: 20))
    XCTAssertThrowsError(
      try device.processTransmitOne(layout: layout, memory: memory, backend: backend)
    ) { XCTAssertEqual($0 as? VirtioVsockError, .transmitPacketTruncatedHeader) }
  }

  func testTransmitRejectsLengthOverflow() throws {
    let memory = ByteMemory(size: 0x9000)
    let layout = layout()
    let backend = VsockBackend()
    var device = try device()
    // A length field naming more payload than the chain supplies.
    var packet = streamPacket(payload: [1, 2, 3, 4])
    packet.length = 1000
    try postTx(memory, layout: layout, bytes: packet.serialized)
    XCTAssertThrowsError(
      try device.processTransmitOne(layout: layout, memory: memory, backend: backend)
    ) { XCTAssertEqual($0 as? VirtioVsockError, .transmitPacketLengthOverflow) }
  }

  func testReceiveWritesWholePacketAndConsumesPending() throws {
    let memory = ByteMemory(size: 0x9000)
    let layout = layout()
    var device = try device()
    let packet = streamPacket()
    XCTAssertTrue(device.enqueueForReceive(packet))
    try postWritable(memory, layout: layout, count: 512)
    _ = try XCTUnwrap(device.processReceiveOne(layout: layout, memory: memory))
    let written = try memory.readBytes(at: 0x5000, count: packet.serialized.count)
    XCTAssertEqual(written, packet.serialized)
    XCTAssertEqual(
      try memory.readUInt32(at: layout.usedRingAddress(0) + 4),
      UInt32(packet.serialized.count))
    XCTAssertFalse(device.hasPendingReceiveWork)
    XCTAssertEqual(device.pendingReceiveBytes, 0)
  }

  func testReceiveNeverFragmentsAcrossSmallBuffers() throws {
    let memory = ByteMemory(size: 0x9000)
    let layout = layout()
    var device = try device()
    let packet = streamPacket(payload: [UInt8](repeating: 0x5a, count: 400))
    XCTAssertTrue(device.enqueueForReceive(packet))

    // A buffer too small for the whole packet is completed empty and the
    // packet stays pending rather than being split.
    try postWritable(memory, layout: layout, count: 100)
    _ = try XCTUnwrap(device.processReceiveOne(layout: layout, memory: memory))
    XCTAssertEqual(try memory.readUInt32(at: layout.usedRingAddress(0) + 4), 0)
    XCTAssertTrue(device.hasPendingReceiveWork)

    try postWritable(memory, layout: layout, count: 512, ringSlot: 1, availableIndex: 2)
    _ = try XCTUnwrap(device.processReceiveOne(layout: layout, memory: memory))
    let written = try memory.readBytes(at: 0x5000, count: packet.serialized.count)
    XCTAssertEqual(written, packet.serialized)
    XCTAssertFalse(device.hasPendingReceiveWork)
  }

  func testReceiveBudgetAppliesBackPressure() throws {
    var device = try device()
    let bytes = device.maximumPendingReceiveBytes - VirtioVsockPacket.headerByteCount
    let large = streamPacket(payload: [UInt8](repeating: 1, count: bytes))
    XCTAssertTrue(device.enqueueForReceive(large))
    // The budget is exhausted: back pressure instead of silent loss.
    XCTAssertFalse(device.enqueueForReceive(streamPacket()))
  }

  func testTransportResetPublishesEventAndNewConfigCID() throws {
    let memory = ByteMemory(size: 0x9000)
    let layout = layout()
    var device = try device()
    device.applyTransportReset(newGuestCID: 42)
    XCTAssertEqual(device.guestCID, 42)
    XCTAssertEqual(device.configurationBytes, bytesLE64(42))
    XCTAssertTrue(device.hasPendingEventWork)

    try postWritable(memory, layout: layout, count: 4)
    _ = try XCTUnwrap(device.processEventOne(layout: layout, memory: memory))
    XCTAssertEqual(try memory.readUInt32(at: 0x5000), VirtioVsockEvent.transportReset)
    XCTAssertEqual(try memory.readUInt32(at: layout.usedRingAddress(0) + 4), 4)
    XCTAssertFalse(device.hasPendingEventWork)
  }

  func testEventStaysPendingWhenBufferTooSmall() throws {
    let memory = ByteMemory(size: 0x9000)
    let layout = layout()
    var device = try device()
    device.applyTransportReset(newGuestCID: 42)
    try postWritable(memory, layout: layout, count: 3)
    _ = try XCTUnwrap(device.processEventOne(layout: layout, memory: memory))
    XCTAssertTrue(device.hasPendingEventWork)
    XCTAssertEqual(try memory.readUInt32(at: layout.usedRingAddress(0) + 4), 0)
  }

  func testResetClearsQueuesPendingAndEvents() throws {
    var device = try device()
    XCTAssertTrue(device.enqueueForReceive(streamPacket()))
    device.applyTransportReset(newGuestCID: 42)
    device.reset()
    XCTAssertFalse(device.hasPendingReceiveWork)
    XCTAssertFalse(device.hasPendingEventWork)
    XCTAssertEqual(device.pendingReceiveBytes, 0)
    XCTAssertEqual(device.guestCID, 42)
  }

  func testPeerFreeBufferSpaceUsesWrappingCreditArithmetic() throws {
    // transmitCount below the peer's forward count wraps rather than
    // trapping: the accounting is modulo 2^32 as the wire defines it.
    XCTAssertEqual(
      VirtioVsockDevice.peerFreeBufferSpace(
        peerBufferAllocation: 4096, transmitCount: 100, peerForwardCount: 100),
      4096)
    XCTAssertEqual(
      VirtioVsockDevice.peerFreeBufferSpace(
        peerBufferAllocation: 4096, transmitCount: 300, peerForwardCount: 100),
      3896)
  }

  func testRxAndEventQueuesAreIndependentOfTxProgress() throws {
    // Deadlock avoidance is structural: pending rx work must not block tx
    // processing even when no rx buffer has been posted at all.
    let memory = ByteMemory(size: 0x9000)
    let layout = layout()
    let backend = VsockBackend()
    var device = try device()
    XCTAssertTrue(device.enqueueForReceive(streamPacket()))
    try postTx(memory, layout: layout, bytes: streamPacket().serialized)
    _ = try XCTUnwrap(
      device.processTransmitOne(layout: layout, memory: memory, backend: backend))
    XCTAssertEqual(backend.packets.count, 1)
    XCTAssertTrue(device.hasPendingReceiveWork)
  }
}
