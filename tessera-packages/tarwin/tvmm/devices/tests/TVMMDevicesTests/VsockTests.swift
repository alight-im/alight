import XCTest
@testable import TVMMDevices

private final class VsockBackend: VirtioVsockBackend, @unchecked Sendable {
  var packets: [VirtioVsockPacket] = []
  var attempts = 0
  var answer: VirtioVsockTransmitAnswer = .completed

  func vsockDidReceiveFromGuest(_ packet: VirtioVsockPacket) -> VirtioVsockTransmitAnswer {
    attempts += 1
    if answer == .completed { packets.append(packet) }
    return answer
  }
}

final class VsockTests: XCTestCase {
  private func layout(
    descriptorTable: UInt64 = 0x1000, driverArea: UInt64 = 0x2000,
    deviceArea: UInt64 = 0x3000
  ) -> SplitVirtqueueLayout {
    guard let layout = SplitVirtqueueLayout(
      queueSize: 4, descriptorTable: descriptorTable, driverArea: driverArea,
      deviceArea: deviceArea)
    else { fatalError("test layout is architectural") }
    return layout
  }

  private func descriptor(
    _ memory: ByteMemory, index: Int, address: UInt64, length: UInt32,
    flags: UInt16, next: UInt16 = 0, table: UInt64 = 0x1000
  ) throws {
    try memory.writeBytes(
      at: table + UInt64(index) * 16,
      bytes: bytesLE64(address) + bytesLE32(length) + bytesLE16(flags) + bytesLE16(next))
  }

  private func device(
    features: UInt64 = VirtioVsockFeature.stream | VirtioVsockFeature.seqpacket
      | VirtioVsockFeature.noImpliedStream,
    maximumPendingReceiveBytes: Int = 1 << 20
  ) throws -> VirtioVsockDevice {
    var device = VirtioVsockDevice(
      guestCID: 3, maximumPendingReceiveBytes: maximumPendingReceiveBytes)
    try device.writeStatus(VirtioDeviceStatus.acknowledge.rawValue)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue)
    try device.selectFeatures(VirtioFeature.version1 | features)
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

  /// Post a tx chain holding `bytes` readable at `address` and ring one entry.
  private func postTx(
    _ memory: ByteMemory, layout: SplitVirtqueueLayout, bytes: [UInt8],
    address: UInt64 = 0x4000, head: UInt16 = 0, ringSlot: Int = 0,
    availableIndex: UInt16 = 1
  ) throws {
    try memory.writeBytes(at: address, bytes: bytes)
    try descriptor(
      memory, index: Int(head), address: address, length: UInt32(bytes.count), flags: 0,
      table: layout.descriptorTable)
    try memory.writeUInt16(at: layout.availableRingAddress(ringSlot), value: head)
    try memory.writeUInt16(at: layout.availableIndexAddress, value: availableIndex)
  }

  /// Post one writable rx/event buffer of `count` bytes at 0x5000.
  private func postWritable(
    _ memory: ByteMemory, layout: SplitVirtqueueLayout, count: Int, head: UInt16 = 0,
    ringSlot: Int = 0, availableIndex: UInt16 = 1
  ) throws {
    try descriptor(
      memory, index: Int(head), address: 0x5000, length: UInt32(count), flags: 2,
      table: layout.descriptorTable)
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
    _ = try device.processTransmitOne(layout: layout, memory: memory, backend: backend)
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
    _ = try device.processTransmitOne(layout: layout, memory: memory, backend: backend)
    XCTAssertEqual(backend.packets.first?.payload, [9, 8])
  }

  func testTransmitUnknownTypeAnsweredWithRstAndNotForwarded() throws {
    let memory = ByteMemory(size: 0x9000)
    let layout = layout()
    let backend = VsockBackend()
    var device = try device()
    let packet = streamPacket(type: 77)
    try postTx(memory, layout: layout, bytes: packet.serialized)
    _ = try device.processTransmitOne(layout: layout, memory: memory, backend: backend)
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

  func testTransmitWaitRetainsImmutablePacketAndQueueOrder() throws {
    let memory = ByteMemory(size: 0x9000)
    let layout = layout()
    let backend = VsockBackend()
    var device = try device()
    backend.answer = .wait
    let first = streamPacket(payload: [1, 2, 3, 4])
    try postTx(memory, layout: layout, bytes: first.serialized)

    XCTAssertEqual(
      try device.processTransmitOne(layout: layout, memory: memory, backend: backend),
      .waiting)
    XCTAssertEqual(backend.attempts, 1)
    XCTAssertTrue(backend.packets.isEmpty)
    XCTAssertTrue(device.hasPendingTransmitWork)
    XCTAssertEqual(try memory.readUInt16(at: layout.usedIndexAddress), 0)

    // The device owns the chain while it waits. Even if a hostile guest writes
    // the memory anyway, the retry must use the packet snapshot already taken.
    try memory.writeBytes(at: 0x4000 + UInt64(VirtioVsockPacket.headerByteCount), bytes: [9, 9, 9, 9])
    let second = streamPacket(payload: [5, 6])
    try postTx(
      memory, layout: layout, bytes: second.serialized,
      address: 0x6000, head: 1, ringSlot: 1, availableIndex: 2)

    backend.answer = .completed
    XCTAssertEqual(
      try device.processTransmitOne(layout: layout, memory: memory, backend: backend),
      .completed(interrupt: true))
    XCTAssertEqual(backend.packets, [first])
    XCTAssertFalse(device.hasPendingTransmitWork)
    XCTAssertEqual(try memory.readUInt32(at: layout.usedRingAddress(0)), 0)
    XCTAssertEqual(try memory.readUInt16(at: layout.usedIndexAddress), 1)

    _ = try device.processTransmitOne(layout: layout, memory: memory, backend: backend)
    XCTAssertEqual(backend.packets, [first, second])
    XCTAssertEqual(try memory.readUInt32(at: layout.usedRingAddress(1)), 1)
  }

  func testTransmitResetCancelsRetainedPacketBeforeBackendOwnership() throws {
    let memory = ByteMemory(size: 0x9000)
    let layout = layout()
    let backend = VsockBackend()
    var device = try device()
    backend.answer = .wait
    try postTx(memory, layout: layout, bytes: streamPacket().serialized)
    XCTAssertEqual(
      try device.processTransmitOne(layout: layout, memory: memory, backend: backend),
      .waiting)

    device.reset()
    XCTAssertFalse(device.hasPendingTransmitWork)
    XCTAssertTrue(backend.packets.isEmpty)
    XCTAssertEqual(backend.attempts, 1)
  }

  func testTransmitRejectsSourceCIDSpoofAndBreaksQueue() throws {
    let memory = ByteMemory(size: 0x9000)
    let layout = layout()
    let backend = VsockBackend()
    var device = try device()
    var packet = streamPacket()
    packet.sourceCID = 4
    try postTx(memory, layout: layout, bytes: packet.serialized)

    XCTAssertThrowsError(
      try device.processTransmitOne(layout: layout, memory: memory, backend: backend)
    ) { XCTAssertEqual($0 as? VirtioVsockError, .transmitSourceCIDInvalid) }
    XCTAssertTrue(device.transmitQueue.broken)
    XCTAssertTrue(backend.packets.isEmpty)
  }

  func testTransmitRejectsReservedDestinationCID() throws {
    let memory = ByteMemory(size: 0x9000)
    let layout = layout()
    let backend = VsockBackend()
    var device = try device()
    var packet = streamPacket()
    packet.destinationCID = 0xffff_ffff
    try postTx(memory, layout: layout, bytes: packet.serialized)

    XCTAssertThrowsError(
      try device.processTransmitOne(layout: layout, memory: memory, backend: backend)
    ) { XCTAssertEqual($0 as? VirtioVsockError, .transmitDestinationCIDInvalid) }
    XCTAssertTrue(backend.packets.isEmpty)
  }

  func testTransmitRejectsInvalidOperationAndBadControlShape() throws {
    let memory = ByteMemory(size: 0x9000)
    let layout = layout()
    let backend = VsockBackend()
    var device = try device()
    try postTx(memory, layout: layout, bytes: streamPacket(op: 0).serialized)
    XCTAssertThrowsError(
      try device.processTransmitOne(layout: layout, memory: memory, backend: backend)
    ) { XCTAssertEqual($0 as? VirtioVsockError, .transmitOperationInvalid) }

    device = try self.device()
    try postTx(
      memory, layout: layout, bytes: streamPacket(op: VirtioVsockOp.request, payload: [1]).serialized)
    XCTAssertThrowsError(
      try device.processTransmitOne(layout: layout, memory: memory, backend: backend)
    ) { XCTAssertEqual($0 as? VirtioVsockError, .transmitOperationShapeInvalid) }
  }

  func testTransmitRejectsSeqpacketWhenFeatureWasNotAccepted() throws {
    let memory = ByteMemory(size: 0x9000)
    let layout = layout()
    let backend = VsockBackend()
    var device = try device(
      features: VirtioVsockFeature.stream | VirtioVsockFeature.noImpliedStream)
    let packet = streamPacket(type: VirtioVsockType.seqpacket)
    try postTx(memory, layout: layout, bytes: packet.serialized)

    XCTAssertThrowsError(
      try device.processTransmitOne(layout: layout, memory: memory, backend: backend)
    ) { XCTAssertEqual($0 as? VirtioVsockError, .transmitTypeNotNegotiated) }
    XCTAssertTrue(backend.packets.isEmpty)
  }

  func testUnknownTypeRstWaitsForReceiveBudgetBeforeTxCompletion() throws {
    let memory = ByteMemory(size: 0x9000)
    let txLayout = layout()
    let rxLayout = layout(descriptorTable: 0x6000, driverArea: 0x7000, deviceArea: 0x8000)
    let backend = VsockBackend()
    var device = try device(maximumPendingReceiveBytes: 48)
    var incoming = streamPacket()
    incoming.sourceCID = 2
    incoming.destinationCID = 3
    incoming.sourcePort = 80
    incoming.destinationPort = 1024
    XCTAssertTrue(device.enqueueForReceive(incoming))

    try postTx(memory, layout: txLayout, bytes: streamPacket(type: 77).serialized)
    XCTAssertEqual(
      try device.processTransmitOne(layout: txLayout, memory: memory, backend: backend),
      .waiting)
    XCTAssertTrue(device.hasPendingTransmitWork)
    XCTAssertEqual(try memory.readUInt16(at: txLayout.usedIndexAddress), 0)

    // Draining the earlier rx packet frees the bounded additional resources;
    // the retained tx head can then enqueue its mandatory RST and complete.
    try postWritable(memory, layout: rxLayout, count: 512)
    _ = try device.processReceiveOne(layout: rxLayout, memory: memory)
    XCTAssertEqual(
      try device.processTransmitOne(layout: txLayout, memory: memory, backend: backend),
      .completed(interrupt: true))
    XCTAssertFalse(device.hasPendingTransmitWork)
    XCTAssertTrue(device.hasPendingReceiveWork)

    try postWritable(memory, layout: rxLayout, count: 512, ringSlot: 1, availableIndex: 2)
    _ = try device.processReceiveOne(layout: rxLayout, memory: memory)
    let written = try memory.readBytes(at: 0x5000, count: VirtioVsockPacket.headerByteCount)
    let rst = try XCTUnwrap(VirtioVsockPacket(headerBytes: written, payload: []))
    XCTAssertEqual(rst.op, VirtioVsockOp.rst)
    XCTAssertEqual(rst.destinationCID, 3)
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
    _ = try device.processTransmitOne(layout: layout, memory: memory, backend: backend)
    XCTAssertEqual(backend.packets.count, 1)
    XCTAssertTrue(device.hasPendingReceiveWork)
  }
}

// MARK: Packed-ring service

final class VsockPackedTests: XCTestCase {
  private func packedLayout(
    ring: UInt64 = 0x1000, driverArea: UInt64 = 0x2000, deviceArea: UInt64 = 0x3000
  ) -> PackedVirtqueueLayout {
    guard let layout = PackedVirtqueueLayout(
      queueSize: 8, descriptorRing: ring, driverArea: driverArea, deviceArea: deviceArea)
    else { fatalError("test layout is architectural") }
    return layout
  }

  private func packedDescriptor(
    _ memory: ByteMemory, index: Int, address: UInt64, length: UInt32,
    id: UInt16, flags: UInt16, ring: UInt64 = 0x1000
  ) throws {
    try memory.writeBytes(
      at: ring + UInt64(index) * 16,
      bytes: bytesLE64(address) + bytesLE32(length) + bytesLE16(id) + bytesLE16(flags))
  }

  private func device() throws -> VirtioVsockDevice {
    var device = VirtioVsockDevice(
      guestCID: 3,
      commonFeatures: VirtioFeature.ringIndirectDescriptor | VirtioFeature.ringEventIndex
        | VirtioFeature.ringPacked)
    try device.writeStatus(VirtioDeviceStatus.acknowledge.rawValue)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue)
    try device.selectFeatures(
      VirtioFeature.version1 | VirtioVsockFeature.stream | VirtioVsockFeature.seqpacket
        | VirtioVsockFeature.noImpliedStream | VirtioFeature.ringPacked)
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

  private func postPackedTx(
    _ memory: ByteMemory, bytes: [UInt8], at index: Int, address: UInt64 = 0x4000,
    id: UInt16 = 0x42
  ) throws {
    try memory.writeBytes(at: address, bytes: bytes)
    try packedDescriptor(
      memory, index: index, address: address, length: UInt32(bytes.count), id: id,
      flags: VirtioPackedDescriptorFlag.available)
  }

  func testPackedTransmitDeliversValidatedPacketAndPublishesOneUsedDescriptor() throws {
    let memory = ByteMemory(size: 0x9000)
    let layout = packedLayout()
    let backend = VsockBackend()
    var device = try device()
    let packet = streamPacket()
    try postPackedTx(memory, bytes: packet.serialized, at: 0)

    XCTAssertEqual(
      try device.processTransmitOnePacked(layout: layout, memory: memory, backend: backend),
      .completed(interrupt: true))
    XCTAssertEqual(backend.packets, [packet])
    // Transmit completes with used length zero: no WRITE bit, no length.
    let used = layout.descriptorAddress(0)
    XCTAssertEqual(try memory.readUInt32(at: used + 8), 0)
    XCTAssertEqual(try memory.readUInt16(at: used + 12), 0x42)
    XCTAssertEqual(
      try memory.readUInt16(at: used + 14),
      VirtioPackedDescriptorFlag.available | VirtioPackedDescriptorFlag.used)
    XCTAssertEqual(device.packedTransmitQueue.nextAvailableIndex, 1)
  }

  func testPackedTransmitWaitRetainsExactPacketAheadOfYoungerWork() throws {
    let memory = ByteMemory(size: 0x9000)
    let layout = packedLayout()
    let backend = VsockBackend()
    var device = try device()
    let first = streamPacket(payload: [1, 1, 1, 1])
    let second = streamPacket(payload: [2, 2, 2, 2])
    try postPackedTx(memory, bytes: first.serialized, at: 0, id: 1)
    try postPackedTx(memory, bytes: second.serialized, at: 1, address: 0x4100, id: 2)

    backend.answer = .wait
    XCTAssertEqual(
      try device.processTransmitOnePacked(layout: layout, memory: memory, backend: backend),
      .waiting)
    XCTAssertEqual(backend.attempts, 1)
    XCTAssertTrue(backend.packets.isEmpty)

    // Mutating the still-uncompleted memory cannot replace the retained
    // immutable packet snapshot.
    try memory.writeBytes(at: 0x4000, bytes: streamPacket(payload: [9, 9, 9, 9]).serialized)
    backend.answer = .completed
    XCTAssertEqual(
      try device.processTransmitOnePacked(layout: layout, memory: memory, backend: backend),
      .completed(interrupt: true))
    XCTAssertEqual(backend.attempts, 2)
    XCTAssertEqual(backend.packets, [first])

    XCTAssertEqual(
      try device.processTransmitOnePacked(layout: layout, memory: memory, backend: backend),
      .completed(interrupt: true))
    XCTAssertEqual(backend.packets, [first, second])
  }

  func testPackedUnknownTypeIsAnsweredWithRstThroughPackedReceive() throws {
    let memory = ByteMemory(size: 0x9000)
    let txLayout = packedLayout()
    let rxLayout = packedLayout(ring: 0x1800, driverArea: 0x2800, deviceArea: 0x3800)
    let backend = VsockBackend()
    var device = try device()
    let offending = streamPacket(type: 99, payload: [])
    try postPackedTx(memory, bytes: offending.serialized, at: 0)

    XCTAssertEqual(
      try device.processTransmitOnePacked(layout: txLayout, memory: memory, backend: backend),
      .completed(interrupt: true))
    XCTAssertTrue(backend.packets.isEmpty, "unknown type is never forwarded")
    XCTAssertTrue(device.hasPendingReceiveWork)

    // Post one packed rx buffer; the RST must fit it whole.
    try packedDescriptor(
      memory, index: 0, address: 0x5000, length: 128, id: 7,
      flags: VirtioPackedDescriptorFlag.available | VirtioPackedDescriptorFlag.write,
      ring: 0x1800)
    XCTAssertEqual(
      try device.processReceiveOnePacked(layout: rxLayout, memory: memory),
      true)
    let answer = try memory.readBytes(at: 0x5000, count: VirtioVsockPacket.headerByteCount)
    let rst = try XCTUnwrap(VirtioVsockPacket(headerBytes: answer, payload: []))
    XCTAssertEqual(rst.op, VirtioVsockOp.rst)
    XCTAssertEqual(rst.type, 99)
    XCTAssertEqual(rst.destinationCID, 3)
    XCTAssertEqual(try memory.readUInt32(at: rxLayout.descriptorAddress(0) + 8), 44)
    XCTAssertFalse(device.hasPendingReceiveWork)
  }

  func testPackedTransportResetEventPublishesExactFourBytes() throws {
    let memory = ByteMemory(size: 0x9000)
    let eventLayout = packedLayout(ring: 0x1800, driverArea: 0x2800, deviceArea: 0x3800)
    var device = try device()
    device.applyTransportReset(newGuestCID: 4)
    XCTAssertTrue(device.hasPendingEventWork)

    try packedDescriptor(
      memory, index: 0, address: 0x5000, length: 16, id: 3,
      flags: VirtioPackedDescriptorFlag.available | VirtioPackedDescriptorFlag.write,
      ring: 0x1800)
    XCTAssertEqual(
      try device.processEventOnePacked(layout: eventLayout, memory: memory),
      true)
    XCTAssertEqual(try memory.readBytes(at: 0x5000, count: 4), bytesLE32(0))
    XCTAssertEqual(try memory.readUInt32(at: eventLayout.descriptorAddress(0) + 8), 4)
    XCTAssertFalse(device.hasPendingEventWork)
  }

  func testPackedRingModeMismatchIsCompositionMisuse() throws {
    let memory = ByteMemory(size: 0x9000)
    let backend = VsockBackend()
    var device = try device()
    guard let splitLayout = SplitVirtqueueLayout(
      queueSize: 4, descriptorTable: 0x1000, driverArea: 0x2000, deviceArea: 0x3000)
    else { fatalError("test layout is architectural") }
    XCTAssertThrowsError(
      try device.processTransmitOne(layout: splitLayout, memory: memory, backend: backend)
    ) { error in
      XCTAssertEqual(error as? VirtioVsockError, .ringModeNotNegotiated)
    }
    XCTAssertThrowsError(
      try device.processReceiveOne(layout: splitLayout, memory: memory)
    ) { error in
      XCTAssertEqual(error as? VirtioVsockError, .ringModeNotNegotiated)
    }
  }
}
