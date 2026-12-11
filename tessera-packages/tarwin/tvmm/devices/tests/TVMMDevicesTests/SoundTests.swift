import XCTest
@testable import TVMMDevices

private final class RecordingSoundBackend: VirtioSoundBackend, @unchecked Sendable {
  var soundGranted = true
  var transitions: [(stream: UInt32, operation: UInt32, buffer: UInt32, period: UInt32, channels: UInt32)] = []
  var transitionResult = true
  var outputAnswer: VirtioSoundOutputAnswer = .consumed
  var consumedOutput: [(stream: UInt32, bytes: [UInt8])] = []
  var inputAnswer: VirtioSoundInputAnswer = .frames([], final: false)
  var producedRequests: [(stream: UInt32, count: Int)] = []

  func soundTransition(
    stream: UInt32, operation: UInt32, bufferBytes: UInt32, periodBytes: UInt32,
    channels: UInt32
  ) -> Bool {
    transitions.append((stream, operation, bufferBytes, periodBytes, channels))
    return transitionResult
  }

  func soundConsumeOutput(stream: UInt32, bytes: [UInt8]) -> VirtioSoundOutputAnswer {
    consumedOutput.append((stream, bytes))
    return outputAnswer
  }

  func soundProduceInput(stream: UInt32, count: Int) -> VirtioSoundInputAnswer {
    producedRequests.append((stream, count))
    return inputAnswer
  }
}

/// One queue's own memory, ring layout and publication frontier. Every queue
/// of the device gets an independent harness, exactly as the four virtqueues
/// have independent ring memory in a real machine.
private final class QueueHarness {
  let memory = ByteMemory(size: 0x10000)
  let layout: SplitVirtqueueLayout
  let descriptorTable: UInt64
  private(set) var published: UInt16 = 0

  init(table: UInt64, driver: UInt64, device: UInt64) {
    descriptorTable = table
    guard let layout = SplitVirtqueueLayout(
      queueSize: 8, descriptorTable: table, driverArea: driver, deviceArea: device)
    else { fatalError("test layout is architectural") }
    self.layout = layout
  }

  func descriptor(
    index: Int, address: UInt64, length: UInt32, flags: UInt16, next: UInt16 = 0
  ) throws {
    try memory.writeBytes(
      at: descriptorTable + UInt64(index) * 16,
      bytes: bytesLE64(address) + bytesLE32(length) + bytesLE16(flags) + bytesLE16(next))
  }

  func publish(head: UInt16) throws {
    try memory.writeUInt16(at: layout.availableRingAddress(Int(published)), value: head)
    published &+= 1
    try memory.writeUInt16(at: layout.availableIndexAddress, value: published)
  }

  var usedCount: UInt16 {
    (try? memory.readUInt16(at: layout.usedIndexAddress)) ?? 0
  }

  func usedLength(_ index: Int) throws -> UInt32 {
    try memory.readUInt32(at: layout.usedRingAddress(index) + 4)
  }
}

final class SoundTests: XCTestCase {
  private func controlHarness() -> QueueHarness { QueueHarness(table: 0x1000, driver: 0x2000, device: 0x3000) }
  private func ioHarness() -> QueueHarness { QueueHarness(table: 0x1000, driver: 0x2000, device: 0x3000) }

  private func makeDevice() -> VirtioSoundDevice? {
    VirtioSoundDevice(streams: [
      VirtioSoundStream(id: 0, maxBuffer: 4096, input: false),
      VirtioSoundStream(id: 1, maxBuffer: 4096, input: true),
    ])
  }

  private func initializedDevice() throws -> VirtioSoundDevice {
    guard var device = makeDevice() else { fatalError("valid stream profile") }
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

  private func controlChain(
    _ harness: QueueHarness, head: Int = 0, request: [UInt8], writable: UInt32 = 256
  ) throws {
    try harness.memory.writeBytes(at: 0x4000, bytes: request)
    try harness.descriptor(
      index: head, address: 0x4000, length: UInt32(request.count), flags: 1, next: UInt16(head + 1))
    try harness.descriptor(index: head + 1, address: 0x5000, length: writable, flags: 2)
  }

  private func setParamsMessage(
    stream: UInt32, buffer: UInt32, period: UInt32, channels: UInt8 = 2,
    format: UInt8 = 5, rate: UInt8 = 7, features: UInt32 = 0, padding: UInt8 = 0
  ) -> [UInt8] {
    bytesLE32(VirtioSoundControl.pcmSetParams) + bytesLE32(stream)
      + bytesLE32(buffer) + bytesLE32(period) + bytesLE32(features)
      + [channels, format, rate, padding]
  }

  private func lifecycleMessage(_ operation: UInt32, stream: UInt32) -> [UInt8] {
    bytesLE32(operation) + bytesLE32(stream)
  }

  @discardableResult
  private func runControl(
    _ device: inout VirtioSoundDevice, harness: QueueHarness, request: [UInt8],
    backend: RecordingSoundBackend, writable: UInt32 = 256
  ) throws -> (status: UInt32, usedLength: UInt32) {
    let slot = Int(harness.published)
    try controlChain(harness, request: request, writable: writable)
    try harness.publish(head: 0)
    let interrupt = try XCTUnwrap(
      device.processControl(layout: harness.layout, memory: harness.memory, backend: backend))
    XCTAssertTrue(interrupt)
    let status = try harness.memory.readUInt32(at: 0x5000)
    return (status, try harness.usedLength(slot))
  }

  private func configureStream(
    _ device: inout VirtioSoundDevice, harness: QueueHarness,
    stream: UInt32, backend: RecordingSoundBackend
  ) throws {
    let (status, _) = try runControl(
      &device, harness: harness,
      request: setParamsMessage(stream: stream, buffer: 1024, period: 256), backend: backend)
    XCTAssertEqual(status, VirtioSoundStatus.ok)
  }

  private func startedStream(
    _ device: inout VirtioSoundDevice, harness: QueueHarness,
    stream: UInt32, backend: RecordingSoundBackend
  ) throws {
    try configureStream(&device, harness: harness, stream: stream, backend: backend)
    let (prepared, _) = try runControl(
      &device, harness: harness,
      request: lifecycleMessage(VirtioSoundControl.pcmPrepare, stream: stream), backend: backend)
    XCTAssertEqual(prepared, VirtioSoundStatus.ok)
    let (started, _) = try runControl(
      &device, harness: harness,
      request: lifecycleMessage(VirtioSoundControl.pcmStart, stream: stream), backend: backend)
    XCTAssertEqual(started, VirtioSoundStatus.ok)
  }

  func testConfigurationPublishesStreamCountOnly() throws {
    guard let device = makeDevice() else { return XCTFail("valid stream profile") }
    XCTAssertEqual(
      device.configurationBytes(),
      bytesLE32(0) + bytesLE32(2) + bytesLE32(0) + bytesLE32(0))
  }

  func testPCMInfoQueryReturnsExactStreamRecords() throws {
    var device = try initializedDevice()
    let harness = controlHarness()
    let backend = RecordingSoundBackend()
    let query = bytesLE32(VirtioSoundControl.pcmInfo) + bytesLE32(0) + bytesLE32(2) + bytesLE32(32)
    let (status, usedLength) = try runControl(
      &device, harness: harness, request: query, backend: backend)
    XCTAssertEqual(status, VirtioSoundStatus.ok)
    XCTAssertEqual(usedLength, 4 + 64)
    let first = try harness.memory.readBytes(at: 0x5004, count: 32)
    XCTAssertEqual(first[0], 1)  // one virtual HDA function group
    XCTAssertEqual(first[4], 0)  // message transport only
    XCTAssertEqual(first[8], 1 << 5)  // S16
    XCTAssertEqual(first[16], 1 << 7)  // 48000
    XCTAssertEqual(first[24], 0)  // output
    XCTAssertEqual(first[25], 1)
    XCTAssertEqual(first[26], 2)
    let second = try harness.memory.readBytes(at: 0x5004 + 32, count: 32)
    XCTAssertEqual(second[24], 1)  // input direction
  }

  func testPCMInfoQueryHonoursStrideAndRejectsOutOfRange() throws {
    var device = try initializedDevice()
    let harness = controlHarness()
    let backend = RecordingSoundBackend()
    let query = bytesLE32(VirtioSoundControl.pcmInfo) + bytesLE32(0) + bytesLE32(2) + bytesLE32(40)
    let (status, usedLength) = try runControl(
      &device, harness: harness, request: query, backend: backend)
    XCTAssertEqual(status, VirtioSoundStatus.ok)
    XCTAssertEqual(usedLength, 4 + 80)

    let bad = bytesLE32(VirtioSoundControl.pcmInfo) + bytesLE32(1) + bytesLE32(2) + bytesLE32(32)
    let (badStatus, _) = try runControl(
      &device, harness: harness, request: bad, backend: backend)
    XCTAssertEqual(badStatus, VirtioSoundStatus.badMessage)
  }

  func testJackAndChmapQueriesAnswerEmptyOnlyForZeroCounts() throws {
    var device = try initializedDevice()
    let harness = controlHarness()
    let backend = RecordingSoundBackend()
    let empty = bytesLE32(VirtioSoundControl.jackInfo) + bytesLE32(0) + bytesLE32(0) + bytesLE32(32)
    let (status, usedLength) = try runControl(
      &device, harness: harness, request: empty, backend: backend)
    XCTAssertEqual(status, VirtioSoundStatus.ok)
    XCTAssertEqual(usedLength, 4)

    let nonzero = bytesLE32(VirtioSoundControl.chmapInfo) + bytesLE32(0) + bytesLE32(1) + bytesLE32(32)
    let (badStatus, _) = try runControl(
      &device, harness: harness, request: nonzero, backend: backend)
    XCTAssertEqual(badStatus, VirtioSoundStatus.badMessage)
  }

  func testUnknownControlOperationIsNotSupported() throws {
    var device = try initializedDevice()
    let harness = controlHarness()
    let backend = RecordingSoundBackend()
    let (status, _) = try runControl(
      &device, harness: harness,
      request: bytesLE32(0x0300) + bytesLE32(0) + bytesLE32(0) + bytesLE32(0),
      backend: backend)
    XCTAssertEqual(status, VirtioSoundStatus.notSupported)
  }

  func testSetParamsValidationAndCommit() throws {
    var device = try initializedDevice()
    let harness = controlHarness()
    let backend = RecordingSoundBackend()
    try configureStream(&device, harness: harness, stream: 0, backend: backend)
    XCTAssertEqual(device.streams[0].state, .configured)
    XCTAssertEqual(device.streams[0].buffer, 1024)
    XCTAssertEqual(device.streams[0].period, 256)
    XCTAssertEqual(device.streams[0].frame, 4)
    XCTAssertEqual(backend.transitions.map(\.operation), [VirtioSoundControl.pcmSetParams])

    let (unsupported, _) = try runControl(
      &device, harness: harness,
      request: setParamsMessage(stream: 0, buffer: 1024, period: 256, format: 3),
      backend: backend)
    XCTAssertEqual(unsupported, VirtioSoundStatus.notSupported)

    let (badPeriod, _) = try runControl(
      &device, harness: harness,
      request: setParamsMessage(stream: 0, buffer: 1000, period: 256),
      backend: backend)
    XCTAssertEqual(badPeriod, VirtioSoundStatus.badMessage)

    // A host-transition refusal is IO_ERR and leaves the stream state unchanged.
    let refusing = RecordingSoundBackend()
    refusing.transitionResult = false
    var device2 = try initializedDevice()
    let harness2 = controlHarness()
    let (ioErr, _) = try runControl(
      &device2, harness: harness2,
      request: setParamsMessage(stream: 0, buffer: 1024, period: 256),
      backend: refusing)
    XCTAssertEqual(ioErr, VirtioSoundStatus.ioError)
    XCTAssertEqual(device2.streams[0].state, .idle)
  }

  func testStreamLifecycleSequencing() throws {
    var device = try initializedDevice()
    let harness = controlHarness()
    let backend = RecordingSoundBackend()
    try configureStream(&device, harness: harness, stream: 0, backend: backend)

    // Start before prepare is BAD_MSG.
    let (early, _) = try runControl(
      &device, harness: harness,
      request: lifecycleMessage(VirtioSoundControl.pcmStart, stream: 0), backend: backend)
    XCTAssertEqual(early, VirtioSoundStatus.badMessage)
    XCTAssertEqual(device.streams[0].state, .configured)

    // prepare, start, stop, release in order all commit their exact states.
    let sequence: [(UInt32, VirtioSoundStreamState)] = [
      (VirtioSoundControl.pcmPrepare, .prepared),
      (VirtioSoundControl.pcmStart, .started),
      (VirtioSoundControl.pcmStop, .stopped),
      (VirtioSoundControl.pcmRelease, .configured),
    ]
    for (operation, expected) in sequence {
      let (status, _) = try runControl(
        &device, harness: harness,
        request: lifecycleMessage(operation, stream: 0), backend: backend)
      XCTAssertEqual(status, VirtioSoundStatus.ok)
      XCTAssertEqual(device.streams[0].state, expected)
    }
    // A second stop is not a legal transition from stopped.
    let (badStop, _) = try runControl(
      &device, harness: harness,
      request: lifecycleMessage(VirtioSoundControl.pcmStop, stream: 0), backend: backend)
    XCTAssertEqual(badStop, VirtioSoundStatus.badMessage)
    // An ungranted audio service refuses every transition as IO_ERR.
    let ungranted = RecordingSoundBackend()
    ungranted.soundGranted = false
    let (refused, _) = try runControl(
      &device, harness: harness,
      request: lifecycleMessage(VirtioSoundControl.pcmPrepare, stream: 0), backend: ungranted)
    XCTAssertEqual(refused, VirtioSoundStatus.ioError)
  }

  private func transmitChain(
    _ harness: QueueHarness, stream: UInt32, frames: [UInt8]
  ) throws {
    try harness.memory.writeBytes(at: 0x4000, bytes: bytesLE32(stream) + frames)
    try harness.descriptor(
      index: 0, address: 0x4000, length: UInt32(4 + frames.count), flags: 1, next: 1)
    try harness.descriptor(index: 1, address: 0x5000, length: 8, flags: 2)
  }

  func testTransmitConsumesFramesAndCompletesWithOKStatus() throws {
    var device = try initializedDevice()
    let control = controlHarness()
    let backend = RecordingSoundBackend()
    try startedStream(&device, harness: control, stream: 0, backend: backend)

    let tx = ioHarness()
    let frames: [UInt8] = [1, 2, 3, 4, 5, 6, 7, 8]
    try transmitChain(tx, stream: 0, frames: frames)
    try tx.publish(head: 0)
    let result = try device.processTransmit(layout: tx.layout, memory: tx.memory, backend: backend)
    guard case .completed(let interrupt) = result else {
      return XCTFail("consumed output completes")
    }
    XCTAssertTrue(interrupt)
    XCTAssertEqual(backend.consumedOutput.count, 1)
    XCTAssertEqual(backend.consumedOutput[0].bytes, frames)
    XCTAssertEqual(try tx.memory.readUInt32(at: 0x5000), VirtioSoundStatus.ok)
    XCTAssertEqual(try tx.memory.readUInt32(at: 0x5004), 0)  // latency
    XCTAssertEqual(try tx.usedLength(0), 8)
    // The synchronous handoff leaves no stream accounting behind.
    XCTAssertEqual(device.streams[0].pending, 0)
  }

  func testTransmitWaitRetainsHeadAndRetryConsumesOnce() throws {
    var device = try initializedDevice()
    let control = controlHarness()
    let backend = RecordingSoundBackend()
    backend.outputAnswer = .wait
    try startedStream(&device, harness: control, stream: 0, backend: backend)
    let waitsBefore = backend.consumedOutput.count

    let tx = ioHarness()
    try transmitChain(tx, stream: 0, frames: [1, 2, 3, 4])
    try tx.publish(head: 0)
    let first = try device.processTransmit(layout: tx.layout, memory: tx.memory, backend: backend)
    XCTAssertEqual(first, .waiting)
    XCTAssertEqual(backend.consumedOutput.count, waitsBefore + 1)
    // Nothing was published to the used ring.
    XCTAssertEqual(tx.usedCount, 0)
    // The retry answers the same retained chain before any younger work.
    backend.outputAnswer = .consumed
    let second = try device.processTransmit(layout: tx.layout, memory: tx.memory, backend: backend)
    guard case .completed = second else { return XCTFail("retry completes") }
    XCTAssertEqual(backend.consumedOutput.count, waitsBefore + 2)
    XCTAssertEqual(
      backend.consumedOutput[waitsBefore].bytes, backend.consumedOutput[waitsBefore + 1].bytes)
    XCTAssertEqual(tx.usedCount, 1)
  }

  func testTransmitToInputStreamIsIOError() throws {
    var device = try initializedDevice()
    let backend = RecordingSoundBackend()
    let tx = ioHarness()
    try transmitChain(tx, stream: 1, frames: [1, 2, 3, 4])
    try tx.publish(head: 0)
    let result = try device.processTransmit(layout: tx.layout, memory: tx.memory, backend: backend)
    guard case .completed = result else { return XCTFail("direction error completes") }
    XCTAssertEqual(try tx.memory.readUInt32(at: 0x5000), VirtioSoundStatus.ioError)
    XCTAssertTrue(backend.consumedOutput.isEmpty)
  }

  func testTransmitWithoutStartedStreamIsIOError() throws {
    var device = try initializedDevice()
    let backend = RecordingSoundBackend()
    let tx = ioHarness()
    try transmitChain(tx, stream: 0, frames: [1, 2, 3, 4])
    try tx.publish(head: 0)
    let result = try device.processTransmit(layout: tx.layout, memory: tx.memory, backend: backend)
    guard case .completed = result else { return XCTFail("unprepared stream completes") }
    XCTAssertEqual(try tx.memory.readUInt32(at: 0x5000), VirtioSoundStatus.ioError)
    XCTAssertTrue(backend.consumedOutput.isEmpty)
  }

  private func receiveChain(
    _ harness: QueueHarness, stream: UInt32, writable: UInt32
  ) throws {
    try harness.memory.writeBytes(at: 0x4000, bytes: bytesLE32(stream))
    try harness.descriptor(index: 0, address: 0x4000, length: 4, flags: 1, next: 1)
    try harness.descriptor(index: 1, address: 0x5000, length: writable, flags: 2)
  }

  private func preparedInputStream(
    _ device: inout VirtioSoundDevice, harness: QueueHarness, backend: RecordingSoundBackend
  ) throws {
    try configureStream(&device, harness: harness, stream: 1, backend: backend)
    let (prepared, _) = try runControl(
      &device, harness: harness,
      request: lifecycleMessage(VirtioSoundControl.pcmPrepare, stream: 1), backend: backend)
    XCTAssertEqual(prepared, VirtioSoundStatus.ok)
  }

  func testReceiveFillsPostAndAppendsStatus() throws {
    var device = try initializedDevice()
    let control = controlHarness()
    let backend = RecordingSoundBackend()
    try preparedInputStream(&device, harness: control, backend: backend)

    let rx = ioHarness()
    let frames: [UInt8] = Array(repeating: 0x5A, count: 16)
    backend.inputAnswer = .frames(frames, final: false)
    try receiveChain(rx, stream: 1, writable: 24)
    try rx.publish(head: 0)
    let result = try device.processReceive(layout: rx.layout, memory: rx.memory, backend: backend)
    guard case .completed = result else { return XCTFail("produced input completes") }
    XCTAssertEqual(backend.producedRequests.count, 1)
    XCTAssertEqual(backend.producedRequests[0].stream, 1)
    XCTAssertEqual(backend.producedRequests[0].count, 16)
    XCTAssertEqual(try rx.memory.readBytes(at: 0x5000, count: 16), frames)
    XCTAssertEqual(try rx.memory.readUInt32(at: 0x5010), VirtioSoundStatus.ok)
    XCTAssertEqual(try rx.usedLength(0), 24)
  }

  func testReceiveFinalShortInputIsValid() throws {
    var device = try initializedDevice()
    let control = controlHarness()
    let backend = RecordingSoundBackend()
    try preparedInputStream(&device, harness: control, backend: backend)

    let rx = ioHarness()
    backend.inputAnswer = .frames([9, 9, 9, 9], final: true)
    try receiveChain(rx, stream: 1, writable: 24)
    try rx.publish(head: 0)
    let result = try device.processReceive(layout: rx.layout, memory: rx.memory, backend: backend)
    guard case .completed = result else { return XCTFail("final short input completes") }
    XCTAssertEqual(try rx.usedLength(0), 12)
  }

  func testReceiveNonFinalShortInputIsIOError() throws {
    var device = try initializedDevice()
    let control = controlHarness()
    let backend = RecordingSoundBackend()
    try preparedInputStream(&device, harness: control, backend: backend)

    let rx = ioHarness()
    backend.inputAnswer = .frames([9, 9, 9, 9], final: false)
    try receiveChain(rx, stream: 1, writable: 24)
    try rx.publish(head: 0)
    let result = try device.processReceive(layout: rx.layout, memory: rx.memory, backend: backend)
    guard case .completed = result else { return XCTFail("invalid production completes") }
    XCTAssertEqual(try rx.memory.readUInt32(at: 0x5000), VirtioSoundStatus.ioError)
  }

  func testReceiveWaitRetainsHeadUntilProduction() throws {
    var device = try initializedDevice()
    let control = controlHarness()
    let backend = RecordingSoundBackend()
    backend.inputAnswer = .wait
    try preparedInputStream(&device, harness: control, backend: backend)

    let rx = ioHarness()
    try receiveChain(rx, stream: 1, writable: 24)
    try rx.publish(head: 0)
    let first = try device.processReceive(layout: rx.layout, memory: rx.memory, backend: backend)
    XCTAssertEqual(first, .waiting)
    XCTAssertEqual(rx.usedCount, 0)

    backend.inputAnswer = .frames(Array(repeating: 0x11, count: 16), final: false)
    let second = try device.processReceive(layout: rx.layout, memory: rx.memory, backend: backend)
    guard case .completed = second else { return XCTFail("retry completes") }
    XCTAssertEqual(rx.usedCount, 1)
  }

  func testEventBufferIsRetainedNotFabricated() throws {
    var device = try initializedDevice()
    let events = ioHarness()
    try events.descriptor(index: 0, address: 0x5000, length: 8, flags: 2)
    try events.publish(head: 0)
    let first = try device.processEvent(layout: events.layout, memory: events.memory)
    XCTAssertEqual(first, .waiting)
    // Never completed: the used index does not move.
    XCTAssertEqual(events.usedCount, 0)
    // Further service calls neither consume younger buffers nor complete.
    let second = try device.processEvent(layout: events.layout, memory: events.memory)
    XCTAssertEqual(second, .waiting)
  }

  func testMalformedEventBufferBreaksService() throws {
    var device = try initializedDevice()
    let events = ioHarness()
    // Only four writable bytes cannot hold even one virtio_snd_event.
    try events.descriptor(index: 0, address: 0x5000, length: 4, flags: 2)
    try events.publish(head: 0)
    XCTAssertThrowsError(try device.processEvent(layout: events.layout, memory: events.memory)) {
      error in
      XCTAssertEqual(error as? VirtioSoundError, .eventShapeInvalid)
    }
  }

  func testMalformedTransmitShapeBreaksService() throws {
    var device = try initializedDevice()
    let control = controlHarness()
    let backend = RecordingSoundBackend()
    try startedStream(&device, harness: control, stream: 0, backend: backend)

    let tx = ioHarness()
    // Nine writable bytes instead of exactly eight is not a transmit message.
    try tx.memory.writeBytes(at: 0x4000, bytes: bytesLE32(0) + [1, 2, 3, 4])
    try tx.descriptor(index: 0, address: 0x4000, length: 8, flags: 1, next: 1)
    try tx.descriptor(index: 1, address: 0x5000, length: 9, flags: 2)
    try tx.publish(head: 0)
    XCTAssertThrowsError(
      try device.processTransmit(layout: tx.layout, memory: tx.memory, backend: backend)
    ) { error in
      XCTAssertEqual(error as? VirtioSoundError, .transmitShapeInvalid)
    }
  }

  func testResetRestoresStreamsAndDropsRetainedChains() throws {
    var device = try initializedDevice()
    let control = controlHarness()
    let backend = RecordingSoundBackend()
    backend.outputAnswer = .wait
    try startedStream(&device, harness: control, stream: 0, backend: backend)

    let tx = ioHarness()
    try transmitChain(tx, stream: 0, frames: [1, 2, 3, 4])
    try tx.publish(head: 0)
    _ = try device.processTransmit(layout: tx.layout, memory: tx.memory, backend: backend)

    try device.writeStatus(0)
    XCTAssertEqual(device.streams[0].state, .idle)
    XCTAssertEqual(device.streams[0].buffer, 0)
    XCTAssertEqual(device.transmitQueue.nextAvailableIndex, 0)
    XCTAssertEqual(device.state.status, [])
  }
}

// MARK: Packed-ring service

/// One packed queue's own memory, ring layout and publication frontier.
private final class PackedQueueHarness {
  let memory = ByteMemory(size: 0x10000)
  let layout: PackedVirtqueueLayout
  private(set) var nextDescriptor = 0

  init(ring: UInt64, driver: UInt64, device: UInt64, size: Int = 8) {
    guard let layout = PackedVirtqueueLayout(
      queueSize: size, descriptorRing: ring, driverArea: driver, deviceArea: device)
    else { fatalError("test layout is architectural") }
    self.layout = layout
  }

  func descriptor(
    index: Int, address: UInt64, length: UInt32, id: UInt16, flags: UInt16
  ) throws {
    try memory.writeBytes(
      at: layout.descriptorRing + UInt64(index) * 16,
      bytes: bytesLE64(address) + bytesLE32(length) + bytesLE16(id) + bytesLE16(flags))
  }

  /// Publish one direct two-entry chain and answer its first ring index.
  @discardableResult
  func publishPair(
    readableAddress: UInt64, readableLength: UInt32,
    writableAddress: UInt64, writableLength: UInt32, id: UInt16 = 0x42
  ) throws -> Int {
    let start = nextDescriptor
    let available = VirtioPackedDescriptorFlag.available
    try descriptor(
      index: start, address: readableAddress, length: readableLength, id: 0,
      flags: available | VirtioPackedDescriptorFlag.next)
    try descriptor(
      index: start + 1, address: writableAddress, length: writableLength, id: id,
      flags: available | VirtioPackedDescriptorFlag.write)
    nextDescriptor += 2
    return start
  }

  /// Publish one single-entry chain of either direction.
  @discardableResult
  func publishSingle(
    address: UInt64, length: UInt32, writable: Bool, id: UInt16 = 0x42
  ) throws -> Int {
    let start = nextDescriptor
    var flags = VirtioPackedDescriptorFlag.available
    if writable { flags |= VirtioPackedDescriptorFlag.write }
    try descriptor(index: start, address: address, length: length, id: id, flags: flags)
    nextDescriptor += 1
    return start
  }

  func usedWord(_ index: Int, offset: UInt64) throws -> UInt32 {
    try memory.readUInt32(at: layout.descriptorAddress(index) + offset)
  }
}

final class SoundPackedTests: XCTestCase {
  private func makeDevice() -> VirtioSoundDevice? {
    VirtioSoundDevice(
      streams: [
        VirtioSoundStream(id: 0, maxBuffer: 4096, input: false),
        VirtioSoundStream(id: 1, maxBuffer: 4096, input: true),
      ],
      commonFeatures: VirtioFeature.ringIndirectDescriptor | VirtioFeature.ringEventIndex
        | VirtioFeature.ringPacked)
  }

  private func initializedDevice() throws -> VirtioSoundDevice {
    guard var device = makeDevice() else { fatalError("valid stream profile") }
    try device.writeStatus(VirtioDeviceStatus.acknowledge.rawValue)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue)
    try device.selectFeatures(
      VirtioFeature.version1 | VirtioFeature.ringIndirectDescriptor | VirtioFeature.ringPacked)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue
        | VirtioDeviceStatus.featuresOK.rawValue)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue
        | VirtioDeviceStatus.featuresOK.rawValue | VirtioDeviceStatus.driverOK.rawValue)
    return device
  }

  private func harness() -> PackedQueueHarness {
    PackedQueueHarness(ring: 0x1000, driver: 0x2000, device: 0x3000)
  }

  func testPackedControlQueryAnswersExactPayloadInOneUsedDescriptor() throws {
    var device = try initializedDevice()
    let harness = harness()
    let backend = RecordingSoundBackend()
    let query = bytesLE32(VirtioSoundControl.pcmInfo) + bytesLE32(0) + bytesLE32(2) + bytesLE32(32)
    try harness.memory.writeBytes(at: 0x4000, bytes: query)
    let start = try harness.publishPair(
      readableAddress: 0x4000, readableLength: UInt32(query.count),
      writableAddress: 0x5000, writableLength: 256)

    let interrupt = try XCTUnwrap(
      device.processControlPacked(layout: harness.layout, memory: harness.memory, backend: backend))
    XCTAssertTrue(interrupt)
    XCTAssertEqual(try harness.memory.readUInt32(at: 0x5000), VirtioSoundStatus.ok)
    // The used descriptor carries the exact 68-byte answer and the buffer id.
    XCTAssertEqual(try harness.usedWord(start, offset: 8), 4 + 64)
    XCTAssertEqual(try harness.memory.readUInt16(at: harness.layout.descriptorAddress(start) + 12), 0x42)
    XCTAssertEqual(
      try harness.memory.readUInt16(at: harness.layout.descriptorAddress(start) + 14),
      VirtioPackedDescriptorFlag.available | VirtioPackedDescriptorFlag.used
        | VirtioPackedDescriptorFlag.write)
    XCTAssertEqual(device.packedControlQueue.nextAvailableIndex, start + 2)
    let first = try harness.memory.readBytes(at: 0x5004, count: 32)
    XCTAssertEqual(first[8], 1 << 5)
    XCTAssertEqual(first[16], 1 << 7)
  }

  private func configuredOutputStream(
    _ device: inout VirtioSoundDevice, harness: PackedQueueHarness,
    backend: RecordingSoundBackend
  ) throws {
    for message in [
      bytesLE32(VirtioSoundControl.pcmSetParams) + bytesLE32(0) + bytesLE32(1024) + bytesLE32(256)
        + bytesLE32(0) + [2, 5, 7, 0],
      bytesLE32(VirtioSoundControl.pcmPrepare) + bytesLE32(0),
      bytesLE32(VirtioSoundControl.pcmStart) + bytesLE32(0),
    ] {
      try harness.memory.writeBytes(at: 0x4000, bytes: message)
      _ = try harness.publishPair(
        readableAddress: 0x4000, readableLength: UInt32(message.count),
        writableAddress: 0x5000, writableLength: 256)
      let interrupt = try XCTUnwrap(
        device.processControlPacked(
          layout: harness.layout, memory: harness.memory, backend: backend))
      XCTAssertTrue(interrupt)
      XCTAssertEqual(try harness.memory.readUInt32(at: 0x5000), VirtioSoundStatus.ok)
    }
  }

  func testPackedTransmitConsumedExactlyOnceAheadOfYoungerWork() throws {
    var device = try initializedDevice()
    let control = harness()
    let backend = RecordingSoundBackend()
    try configuredOutputStream(&device, harness: control, backend: backend)

    let tx = PackedQueueHarness(ring: 0x1800, driver: 0x2800, device: 0x3800)
    // Transmit chains are a readable header+frames run with exactly eight
    // writable status bytes at the end.
    func publishTransmit(_ harness: PackedQueueHarness, frameBytes: [UInt8], at address: UInt64) throws -> Int {
      try harness.memory.writeBytes(at: address, bytes: bytesLE32(0) + frameBytes)
      let start = harness.nextDescriptor
      let available = VirtioPackedDescriptorFlag.available
      try harness.descriptor(
        index: start, address: address, length: UInt32(4 + frameBytes.count), id: 0,
        flags: available | VirtioPackedDescriptorFlag.next)
      try harness.descriptor(
        index: start + 1, address: 0x6000, length: 8, id: UInt16(start + 1),
        flags: available | VirtioPackedDescriptorFlag.write)
      return start
    }

    let first = try publishTransmit(tx, frameBytes: [1, 2, 3, 4], at: 0x4000)
    backend.outputAnswer = .wait
    XCTAssertEqual(
      try device.processTransmitPacked(layout: tx.layout, memory: tx.memory, backend: backend),
      .waiting)
    XCTAssertEqual(backend.consumedOutput.count, 1)
    XCTAssertEqual(backend.consumedOutput[0].bytes, [1, 2, 3, 4])

    backend.outputAnswer = .consumed
    XCTAssertEqual(
      try device.processTransmitPacked(layout: tx.layout, memory: tx.memory, backend: backend),
      .completed(interrupt: true))
    // No re-consumption of the first chain: exactly one consume call per
    // attempt, and the retried acceptance is the same frame bytes.
    XCTAssertEqual(backend.consumedOutput.count, 2)
    XCTAssertEqual(backend.consumedOutput[1].bytes, [1, 2, 3, 4])
    XCTAssertEqual(try tx.memory.readUInt32(at: 0x6000), VirtioSoundStatus.ok)
    XCTAssertEqual(try tx.usedWord(first, offset: 8), 8)
  }

  func testPackedReceiveFillsFramesAndTrailingStatus() throws {
    var device = try initializedDevice()
    let control = harness()
    let backend = RecordingSoundBackend()
    // Configure, prepare and start the input stream.
    for message in [
      bytesLE32(VirtioSoundControl.pcmSetParams) + bytesLE32(1) + bytesLE32(1024) + bytesLE32(256)
        + bytesLE32(0) + [2, 5, 7, 0],
      bytesLE32(VirtioSoundControl.pcmPrepare) + bytesLE32(1),
      bytesLE32(VirtioSoundControl.pcmStart) + bytesLE32(1),
    ] {
      try control.memory.writeBytes(at: 0x4000, bytes: message)
      _ = try control.publishPair(
        readableAddress: 0x4000, readableLength: UInt32(message.count),
        writableAddress: 0x5000, writableLength: 256)
      _ = try device.processControlPacked(
        layout: control.layout, memory: control.memory, backend: backend)
    }

    let rx = PackedQueueHarness(ring: 0x1800, driver: 0x2800, device: 0x3800)
    try rx.memory.writeBytes(at: 0x4000, bytes: bytesLE32(1))
    let start = rx.nextDescriptor
    let available = VirtioPackedDescriptorFlag.available
    try rx.descriptor(
      index: start, address: 0x4000, length: 4, id: 0,
      flags: available | VirtioPackedDescriptorFlag.next)
    try rx.descriptor(
      index: start + 1, address: 0x6000, length: 4 + 8, id: 0x33,
      flags: available | VirtioPackedDescriptorFlag.write)
    backend.inputAnswer = .frames([9, 8, 7, 6], final: false)
    XCTAssertEqual(
      try device.processReceivePacked(layout: rx.layout, memory: rx.memory, backend: backend),
      .completed(interrupt: true))
    XCTAssertEqual(backend.producedRequests.count, 1)
    XCTAssertEqual(backend.producedRequests.first?.stream, 1)
    XCTAssertEqual(backend.producedRequests.first?.count, 4)
    XCTAssertEqual(try rx.memory.readBytes(at: 0x6000, count: 4), [9, 8, 7, 6])
    XCTAssertEqual(try rx.memory.readUInt32(at: 0x6004), VirtioSoundStatus.ok)
    XCTAssertEqual(try rx.usedWord(start, offset: 8), 4 + 8)
  }

  func testPackedEventBufferIsRetainedForTheResetGeneration() throws {
    var device = try initializedDevice()
    let events = PackedQueueHarness(ring: 0x1800, driver: 0x2800, device: 0x3800)
    _ = try events.publishSingle(address: 0x6000, length: 16, writable: true)
    XCTAssertEqual(
      try device.processEventPacked(layout: events.layout, memory: events.memory),
      .waiting)
    // The held buffer is neither completed nor overtaken by younger posts.
    _ = try events.publishSingle(address: 0x6100, length: 16, writable: true)
    XCTAssertEqual(
      try device.processEventPacked(layout: events.layout, memory: events.memory),
      .waiting)
    XCTAssertEqual(device.packedEventQueue.nextAvailableIndex, 1)
    // Reset is the cancellation point.
    try device.writeStatus(0)
    XCTAssertEqual(device.packedEventQueue.nextAvailableIndex, 0)
  }

  func testPackedRingModeMismatchIsCompositionMisuse() throws {
    var device = try initializedDevice()
    let harness = harness()
    let backend = RecordingSoundBackend()
    guard let splitLayout = SplitVirtqueueLayout(
      queueSize: 4, descriptorTable: 0x1000, driverArea: 0x2000, deviceArea: 0x3000)
    else { fatalError("test layout is architectural") }
    XCTAssertThrowsError(
      try device.processControl(layout: splitLayout, memory: harness.memory, backend: backend)
    ) { error in
      XCTAssertEqual(error as? VirtioSoundError, .ringModeNotNegotiated)
    }
    XCTAssertThrowsError(
      try device.processTransmit(layout: splitLayout, memory: harness.memory, backend: backend)
    ) { error in
      XCTAssertEqual(error as? VirtioSoundError, .ringModeNotNegotiated)
    }
  }
}
