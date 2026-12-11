import XCTest
@testable import TVMMDevices

private final class RecordingFileSystemBackend: VirtioFileSystemBackend, @unchecked Sendable {
  var fuseInitFlags: UInt32 = (1 << 5) | (1 << 18) | (1 << 26)
  var daxMapAlignment: UInt16? = nil
  var requests: [VirtioFuseRequest] = []
  var answers: [VirtioFuseHostAnswer] = []
  var resetAnswer: VirtioFuseSessionResetAnswer = .completed
  var sessionResetCalls = 0
  var deviceResetCalls = 0
  var daxResolution: VirtioFuseDaxResolution = .error(9)
  var daxResolutions: [(nodeid: UInt64, handle: UInt64, write: Bool)] = []
  var installResult = true
  var installedDax: [[VirtioFuseDaxExtent]] = []
  var daxBytes: [UInt64: [UInt8]] = [:]

  func resolveDaxFile(nodeid: UInt64, handle: UInt64, write: Bool) -> VirtioFuseDaxResolution {
    daxResolutions.append((nodeid, handle, write))
    return daxResolution
  }

  func installDaxExtents(_ extents: [VirtioFuseDaxExtent]) -> Bool {
    guard installResult else { return false }
    installedDax.append(extents)
    return true
  }

  func readDaxByte(file: UInt64, offset: UInt64) -> UInt8 {
    daxBytes[file]?[Int(offset)] ?? 0
  }

  func writeDaxByte(file: UInt64, offset: UInt64, value: UInt8) {
    daxBytes[file]?[Int(offset)] = value
  }

  func resetFuseSession() -> VirtioFuseSessionResetAnswer {
    sessionResetCalls += 1
    return resetAnswer
  }

  func fuseRequest(
    _ request: VirtioFuseRequest, writableCapacity: UInt64
  ) -> VirtioFuseHostAnswer {
    requests.append(request)
    return answers.isEmpty ? .reply([]) : answers.removeFirst()
  }

  func fileSystemDeviceReset() { deviceResetCalls += 1 }
}

private func fuseInput(
  opcode: UInt32, unique: UInt64, nodeid: UInt64 = 1, payload: [UInt8] = [],
  order: VirtioFuseByteOrder = .little, uid: UInt32 = 1000, gid: UInt32 = 1001,
  pid: UInt32 = 77
) -> [UInt8] {
  var bytes: [UInt8] = []
  order.append32(UInt32(40 + payload.count), to: &bytes)
  order.append32(opcode, to: &bytes)
  order.append64(unique, to: &bytes)
  order.append64(nodeid, to: &bytes)
  order.append32(uid, to: &bytes)
  order.append32(gid, to: &bytes)
  order.append32(pid, to: &bytes)
  order.append32(0, to: &bytes)
  bytes.append(contentsOf: payload)
  return bytes
}

private func initPayload(
  minor: UInt32 = 34, flags: UInt32, order: VirtioFuseByteOrder = .little
) -> [UInt8] {
  var bytes: [UInt8] = []
  order.append32(7, to: &bytes)
  order.append32(minor, to: &bytes)
  order.append32(4096, to: &bytes)
  order.append32(flags, to: &bytes)
  return bytes
}

private func initInput(
  unique: UInt64 = 0x1122_3344_5566_7788, flags: UInt32 = (1 << 5) | (1 << 18) | (1 << 26),
  order: VirtioFuseByteOrder = .little
) -> [UInt8] {
  fuseInput(opcode: 26, unique: unique, payload: initPayload(flags: flags, order: order), order: order)
}

private func setupMappingPayload(
  handle: UInt64, fileOffset: UInt64, length: UInt64, flags: UInt64, windowOffset: UInt64
) -> [UInt8] {
  var bytes: [UInt8] = []
  VirtioFuseByteOrder.little.append64(handle, to: &bytes)
  VirtioFuseByteOrder.little.append64(fileOffset, to: &bytes)
  VirtioFuseByteOrder.little.append64(length, to: &bytes)
  VirtioFuseByteOrder.little.append64(flags, to: &bytes)
  VirtioFuseByteOrder.little.append64(windowOffset, to: &bytes)
  return bytes
}

private func removeMappingPayload(_ ranges: [(UInt64, UInt64)]) -> [UInt8] {
  var bytes: [UInt8] = []
  VirtioFuseByteOrder.little.append32(UInt32(ranges.count), to: &bytes)
  for range in ranges {
    VirtioFuseByteOrder.little.append64(range.0, to: &bytes)
    VirtioFuseByteOrder.little.append64(range.1, to: &bytes)
  }
  return bytes
}

private final class QueueHarness {
  let memory = ByteMemory(size: 0x10000)
  let layout: SplitVirtqueueLayout

  init() {
    guard let layout = SplitVirtqueueLayout(
      queueSize: 8, descriptorTable: 0x1000, driverArea: 0x2000, deviceArea: 0x3000)
    else { fatalError("test layout is architectural") }
    self.layout = layout
  }

  func publish(
    input: [UInt8], outputCapacity: UInt32 = 256, chain: Int = 0, availableIndex: UInt16? = nil
  ) throws {
    let inputAddress = UInt64(0x4000 + chain * 0x1000)
    let outputAddress = UInt64(0x8000 + chain * 0x1000)
    try memory.writeBytes(at: inputAddress, bytes: input)
    let descriptorCount = outputCapacity == 0 ? 1 : 2
    try writeDescriptor(
      chain * 2, address: inputAddress, length: UInt32(input.count),
      flags: outputCapacity == 0 ? 0 : 1, next: UInt16(chain * 2 + 1))
    if outputCapacity != 0 {
      try writeDescriptor(chain * 2 + 1, address: outputAddress, length: outputCapacity, flags: 2)
    }
    let ringIndex = availableIndex.map { Int($0) - 1 } ?? chain
    try memory.writeUInt16(at: layout.availableRingAddress(ringIndex), value: UInt16(chain * 2))
    try memory.writeUInt16(
      at: layout.availableIndexAddress,
      value: availableIndex ?? UInt16(ringIndex + 1))
    XCTAssertLessThanOrEqual(descriptorCount, 2)
  }

  private func writeDescriptor(
    _ index: Int, address: UInt64, length: UInt32, flags: UInt16, next: UInt16 = 0
  ) throws {
    try memory.writeBytes(
      at: layout.descriptorAddress(index),
      bytes: bytesLE64(address) + bytesLE32(length) + bytesLE16(flags) + bytesLE16(next))
  }

  func usedEntry(_ index: Int = 0) throws -> (head: UInt32, length: UInt32) {
    let bytes = try memory.readBytes(at: layout.usedRingAddress(index), count: 8)
    return (le32(bytes[0..<4]), le32(bytes[4..<8]))
  }

  func outputBytes(_ count: Int, chain: Int = 0) throws -> [UInt8] {
    try memory.readBytes(at: UInt64(0x8000 + chain * 0x1000), count: count)
  }
}

final class FileSystemTests: XCTestCase {
  private func makeDevice(
    requestQueues: Int = 2, daxWindowSize: UInt64 = 0, daxAlignmentBits: UInt16? = nil,
    commonFeatures: UInt64 = VirtioFeature.ringIndirectDescriptor | VirtioFeature.ringEventIndex
  ) -> VirtioFileSystemDevice? {
    VirtioFileSystemDevice(
      requestQueues: requestQueues, tag: Array("granted".utf8),
      daxWindowSize: daxWindowSize, daxAlignmentBits: daxAlignmentBits,
      commonFeatures: commonFeatures)
  }

  private func initializedDevice(_ device: inout VirtioFileSystemDevice) throws {
    let backend = RecordingFileSystemBackend()
    try device.writeStatus(VirtioDeviceStatus.acknowledge.rawValue, backend: backend)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue,
      backend: backend)
    try device.selectFeatures(VirtioFeature.version1 | VirtioFeature.ringIndirectDescriptor)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue
        | VirtioDeviceStatus.featuresOK.rawValue,
      backend: backend)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue
        | VirtioDeviceStatus.featuresOK.rawValue | VirtioDeviceStatus.driverOK.rawValue,
      backend: backend)
  }

  private func initializedDeviceWithRingReset(_ device: inout VirtioFileSystemDevice) throws {
    let backend = RecordingFileSystemBackend()
    try device.writeStatus(VirtioDeviceStatus.acknowledge.rawValue, backend: backend)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue,
      backend: backend)
    try device.selectFeatures(
      VirtioFeature.version1 | VirtioFeature.ringIndirectDescriptor
        | VirtioFeature.ringReset)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue
        | VirtioDeviceStatus.featuresOK.rawValue,
      backend: backend)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue
        | VirtioDeviceStatus.featuresOK.rawValue | VirtioDeviceStatus.driverOK.rawValue,
      backend: backend)
  }

  private func negotiate(
    _ device: inout VirtioFileSystemDevice, _ harness: QueueHarness,
    backend: RecordingFileSystemBackend, order: VirtioFuseByteOrder = .little,
    flags: UInt32 = (1 << 5) | (1 << 18) | (1 << 26)
  ) throws -> VirtioFileSystemQueueResult {
    try harness.publish(input: initInput(flags: flags, order: order))
    return try device.process(
      queue: 1, layout: harness.layout, memory: harness.memory, backend: backend)
  }

  func testProfileValidationAndReadOnlyConfiguration() {
    XCTAssertNil(VirtioFileSystemDevice(requestQueues: 0, tag: [65]))
    XCTAssertNil(VirtioFileSystemDevice(requestQueues: 65, tag: [65]))
    XCTAssertNil(VirtioFileSystemDevice(requestQueues: 1, tag: []))
    XCTAssertNil(VirtioFileSystemDevice(requestQueues: 1, tag: [0]))
    XCTAssertNil(VirtioFileSystemDevice(requestQueues: 1, tag: [0xc0, 0x80]))
    XCTAssertNil(VirtioFileSystemDevice(requestQueues: 1, tag: [65], daxWindowSize: 4096))
    XCTAssertNil(
      VirtioFileSystemDevice(
        requestQueues: 1, tag: [65], daxWindowSize: 4097, daxAlignmentBits: 12))

    guard let device = makeDevice(requestQueues: 3) else { return XCTFail("valid fs profile") }
    XCTAssertEqual(VirtioFileSystemDevice.deviceID, 26)
    XCTAssertEqual(device.requestQueueCount, 3)
    let configuration = device.configurationBytes()
    XCTAssertEqual(Array(configuration[0..<7]), Array("granted".utf8))
    XCTAssertEqual(configuration[7], 0)
    XCTAssertEqual(le32(configuration[36..<40]), 3)
    XCTAssertNil(device.daxWindow)
  }

  func testInitNegotiatesEndiannessAndFiltersUnavailableDaxAlignment() throws {
    var device = try XCTUnwrap(makeDevice())
    try initializedDevice(&device)
    let backend = RecordingFileSystemBackend()
    let harness = QueueHarness()

    XCTAssertEqual(
      try negotiate(&device, harness, backend: backend), .completed(interrupt: true))
    XCTAssertTrue(device.sessionInitialized)
    XCTAssertEqual(device.sessionByteOrder, .little)
    XCTAssertNil(device.sessionDaxMapAlignment)
    let used = try harness.usedEntry()
    XCTAssertEqual(used.length, 80)
    let reply = try harness.outputBytes(80)
    XCTAssertEqual(le32(reply[0..<4]), 80)
    XCTAssertEqual(le32(reply[4..<8]), 0)
    XCTAssertEqual(le64(reply[8..<16]), 0x1122_3344_5566_7788)
    XCTAssertEqual(le32(reply[16..<20]), 7)
    XCTAssertEqual(le32(reply[20..<24]), 34)
    XCTAssertEqual(le32(reply[28..<32]), (1 << 5) | (1 << 18))

    var bigDevice = try XCTUnwrap(makeDevice())
    try initializedDevice(&bigDevice)
    let bigBackend = RecordingFileSystemBackend()
    let bigHarness = QueueHarness()
    XCTAssertEqual(
      try negotiate(&bigDevice, bigHarness, backend: bigBackend, order: .big),
      .completed(interrupt: true))
    XCTAssertEqual(bigDevice.sessionByteOrder, .big)
    let bigReply = try bigHarness.outputBytes(80)
    XCTAssertEqual(Array(bigReply[0..<4]), [0, 0, 0, 80])
    XCTAssertEqual(Array(bigReply[16..<20]), [0, 0, 0, 7])
    XCTAssertEqual(Array(bigReply[20..<24]), [0, 0, 0, 34])
  }

  func testNormalRequestsUseSessionIdentityAndFolderServiceAnswers() throws {
    var device = try XCTUnwrap(makeDevice())
    try initializedDevice(&device)
    let backend = RecordingFileSystemBackend()
    let harness = QueueHarness()
    _ = try negotiate(&device, harness, backend: backend)

    let lookup = fuseInput(opcode: 1, unique: 9, payload: Array("file\0".utf8))
    backend.answers = [.reply([0xaa, 0xbb])]
    try harness.publish(input: lookup, chain: 0, availableIndex: 2)
    XCTAssertEqual(
      try device.process(queue: 1, layout: harness.layout, memory: harness.memory, backend: backend),
      .completed(interrupt: true))
    XCTAssertEqual(backend.requests.count, 1)
    XCTAssertEqual(backend.requests[0].opcode, 1)
    XCTAssertEqual(backend.requests[0].unique, 9)
    XCTAssertEqual(backend.requests[0].uid, 1000)
    XCTAssertEqual(backend.requests[0].gid, 1001)
    XCTAssertEqual(backend.requests[0].pid, 77)
    XCTAssertEqual(backend.requests[0].payload, Array("file\0".utf8))
    XCTAssertFalse(backend.requests[0].highPriority)
    XCTAssertEqual(try harness.usedEntry(1).length, 18)
    let reply = try harness.outputBytes(18)
    XCTAssertEqual(le32(reply[0..<4]), 18)
    XCTAssertEqual(le64(reply[8..<16]), 9)
    XCTAssertEqual(Array(reply[16..<18]), [0xaa, 0xbb])

    backend.answers = [.error(2)]
    try harness.publish(input: lookup, chain: 0, availableIndex: 3)
    XCTAssertEqual(
      try device.process(queue: 1, layout: harness.layout, memory: harness.memory, backend: backend),
      .completed(interrupt: true))
    let errorReply = try harness.outputBytes(16)
    XCTAssertEqual(le32(errorReply[4..<8]), UInt32(0) &- 2)
  }

  func testWaitRetainsChainHeadBeforeYoungerWork() throws {
    var device = try XCTUnwrap(makeDevice())
    try initializedDevice(&device)
    let backend = RecordingFileSystemBackend()
    let harness = QueueHarness()
    _ = try negotiate(&device, harness, backend: backend)

    let first = fuseInput(opcode: 1, unique: 21, payload: [1])
    let second = fuseInput(opcode: 1, unique: 22, payload: [2])
    try harness.publish(input: first, chain: 0, availableIndex: 2)
    try harness.publish(input: second, chain: 1, availableIndex: 3)
    backend.answers = [.wait]
    XCTAssertEqual(
      try device.process(queue: 1, layout: harness.layout, memory: harness.memory, backend: backend),
      .waiting)
    XCTAssertEqual(backend.requests.count, 1)
    XCTAssertEqual(try memoryUInt16(harness, at: harness.layout.usedIndexAddress), 1)

    // Retrying before the first head completes must not consume the younger chain.
    backend.answers = [.reply([0x11])]
    XCTAssertEqual(
      try device.process(queue: 1, layout: harness.layout, memory: harness.memory, backend: backend),
      .completed(interrupt: true))
    XCTAssertEqual(backend.requests.count, 2)
    XCTAssertEqual(backend.requests[1].unique, 21)
    XCTAssertEqual(try harness.usedEntry(1).head, 0)

    backend.answers = [.reply([0x22])]
    XCTAssertEqual(
      try device.process(queue: 1, layout: harness.layout, memory: harness.memory, backend: backend),
      .completed(interrupt: true))
    XCTAssertEqual(backend.requests[2].unique, 22)
    XCTAssertEqual(try harness.usedEntry(2).head, 2)
  }

  private func memoryUInt16(_ harness: QueueHarness, at address: UInt64) throws -> UInt16 {
    try harness.memory.readUInt16(at: address)
  }

  func testWaitingRequestKeepsImmutableWireBytes() throws {
    var device = try XCTUnwrap(makeDevice())
    try initializedDevice(&device)
    let backend = RecordingFileSystemBackend()
    let harness = QueueHarness()
    _ = try negotiate(&device, harness, backend: backend)

    let original = fuseInput(opcode: 1, unique: 21, payload: [1])
    try harness.publish(input: original, chain: 0, availableIndex: 2)
    backend.answers = [.wait]
    XCTAssertEqual(
      try device.process(queue: 1, layout: harness.layout, memory: harness.memory, backend: backend),
      .waiting)
    XCTAssertEqual(backend.requests.count, 1)
    XCTAssertEqual(backend.requests[0].unique, 21)
    XCTAssertEqual(backend.requests[0].payload, [1])

    // Guest writes after the first wait cannot rewrite the operation that is
    // already inside the device. The replacement is deliberately the same
    // chain length, so only the immutable snapshot distinguishes them.
    let rewritten = fuseInput(opcode: 1, unique: 99, payload: [9])
    XCTAssertEqual(rewritten.count, original.count)
    try harness.memory.writeBytes(at: 0x4000, bytes: rewritten)

    backend.answers = [.reply([0x11])]
    XCTAssertEqual(
      try device.process(queue: 1, layout: harness.layout, memory: harness.memory, backend: backend),
      .completed(interrupt: true))
    XCTAssertEqual(backend.requests.count, 2)
    XCTAssertEqual(backend.requests[1].unique, 21)
    XCTAssertEqual(backend.requests[1].payload, [1])
    let reply = try harness.outputBytes(17)
    XCTAssertEqual(le64(reply[8..<16]), 21)
  }

  func testRetainedRequestNeverJoinsALaterSession() throws {
    var device = try XCTUnwrap(makeDevice())
    try initializedDevice(&device)
    let backend = RecordingFileSystemBackend()
    let firstHarness = QueueHarness()
    _ = try negotiate(&device, firstHarness, backend: backend)

    try firstHarness.publish(
      input: fuseInput(opcode: 1, unique: 31, payload: [1]), chain: 0, availableIndex: 2)
    backend.answers = [.wait]
    XCTAssertEqual(
      try device.process(
        queue: 1, layout: firstHarness.layout, memory: firstHarness.memory, backend: backend),
      .waiting)
    XCTAssertEqual(backend.requests.count, 1)
    let requestsBeforeDestroy = backend.requests.count

    let secondHarness = QueueHarness()
    try secondHarness.publish(input: fuseInput(opcode: 38, unique: 32))
    backend.answers = [.reply([])]
    XCTAssertEqual(
      try device.process(
        queue: 2, layout: secondHarness.layout, memory: secondHarness.memory, backend: backend),
      .completed(interrupt: true))
    XCTAssertFalse(device.sessionInitialized)

    // The first operation never started, so it cannot execute as work of a
    // reinitialized session or restart the backend operation now. It receives
    // the original session's EIO completion and ownership leaves the device.
    XCTAssertEqual(
      try device.process(
        queue: 1, layout: firstHarness.layout, memory: firstHarness.memory, backend: backend),
      .completed(interrupt: true))
    XCTAssertEqual(backend.requests.count, requestsBeforeDestroy + 1)
    let reply = try firstHarness.outputBytes(16)
    XCTAssertEqual(le64(reply[8..<16]), 31)
    XCTAssertEqual(le32(reply[4..<8]), UInt32(0) &- 5)
  }

  func testHighPriorityOneWayMessagesCompleteWithoutOutputAndOnlyOnHiprio() throws {
    var device = try XCTUnwrap(makeDevice())
    try initializedDevice(&device)
    let backend = RecordingFileSystemBackend()
    let harness = QueueHarness()
    _ = try negotiate(&device, harness, backend: backend)

    let forget = fuseInput(opcode: 2, unique: 30, payload: bytesLE64(1))
    backend.answers = [.reply([])]
    try harness.publish(input: forget, outputCapacity: 0)
    XCTAssertEqual(
      try device.process(queue: 0, layout: harness.layout, memory: harness.memory, backend: backend),
      .completed(interrupt: true))
    XCTAssertEqual(backend.requests.count, 1)
    XCTAssertTrue(backend.requests[0].highPriority)
    XCTAssertEqual(try harness.usedEntry().length, 0)

    backend.answers = [.reply([])]
    try harness.publish(input: forget, outputCapacity: 0, availableIndex: 2)
    XCTAssertThrowsError(
      try device.process(queue: 1, layout: harness.layout, memory: harness.memory, backend: backend)
    ) { error in
      XCTAssertEqual(error as? VirtioFileSystemError, .requestLengthInvalid)
    }
  }

  func testReinitializationWaitsForSessionTeardownThenNegotiatesAgain() throws {
    var device = try XCTUnwrap(makeDevice())
    try initializedDevice(&device)
    let backend = RecordingFileSystemBackend()
    let harness = QueueHarness()
    _ = try negotiate(&device, harness, backend: backend)

    backend.resetAnswer = .wait
    try harness.publish(input: initInput(unique: 44), chain: 0, availableIndex: 2)
    XCTAssertEqual(
      try device.process(queue: 1, layout: harness.layout, memory: harness.memory, backend: backend),
      .waiting)
    XCTAssertEqual(backend.sessionResetCalls, 1)

    backend.resetAnswer = .completed
    XCTAssertEqual(
      try device.process(queue: 1, layout: harness.layout, memory: harness.memory, backend: backend),
      .completed(interrupt: true))
    XCTAssertEqual(backend.sessionResetCalls, 2)
    XCTAssertEqual(le64(try harness.outputBytes(16)[8..<16]), 44)
  }

  func testDestroyEndsSessionAndFollowingRequestsAreNotAccepted() throws {
    var device = try XCTUnwrap(makeDevice())
    try initializedDevice(&device)
    let backend = RecordingFileSystemBackend()
    let harness = QueueHarness()
    _ = try negotiate(&device, harness, backend: backend)

    backend.answers = [.reply([])]
    try harness.publish(input: fuseInput(opcode: 38, unique: 50), chain: 0, availableIndex: 2)
    XCTAssertEqual(
      try device.process(queue: 1, layout: harness.layout, memory: harness.memory, backend: backend),
      .completed(interrupt: true))
    XCTAssertFalse(device.sessionInitialized)
    XCTAssertNil(device.sessionByteOrder)

    try harness.publish(input: fuseInput(opcode: 1, unique: 51), chain: 0, availableIndex: 3)
    XCTAssertThrowsError(
      try device.process(queue: 1, layout: harness.layout, memory: harness.memory, backend: backend)
    ) { error in
      XCTAssertEqual(error as? VirtioFileSystemError, .requestLengthInvalid)
    }
    XCTAssertTrue(device.requestQueues[0].broken)
  }

  func testDaxResolutionWaitRetainsTheSameMappingChain() throws {
    var device = try XCTUnwrap(makeDevice(daxWindowSize: 8192, daxAlignmentBits: 12))
    try initializedDevice(&device)
    let backend = RecordingFileSystemBackend()
    backend.daxMapAlignment = 12
    backend.daxResolution = .wait
    let harness = QueueHarness()
    _ = try negotiate(&device, harness, backend: backend)

    let setup = fuseInput(
      opcode: 48, unique: 55,
      payload: setupMappingPayload(handle: 5, fileOffset: 0, length: 4096, flags: 3, windowOffset: 0))
    try harness.publish(input: setup, chain: 0, availableIndex: 2)
    XCTAssertEqual(
      try device.process(queue: 1, layout: harness.layout, memory: harness.memory, backend: backend),
      .waiting)
    XCTAssertEqual(backend.daxResolutions.count, 1)
    XCTAssertEqual(backend.installedDax, [])

    backend.daxResolution = .file(VirtioFuseDaxFile(file: 7, size: 8192, writable: true))
    XCTAssertEqual(
      try device.process(queue: 1, layout: harness.layout, memory: harness.memory, backend: backend),
      .completed(interrupt: true))
    XCTAssertEqual(backend.daxResolutions.count, 2)
    XCTAssertEqual(backend.daxResolutions[0].handle, backend.daxResolutions[1].handle)
    XCTAssertEqual(device.daxWindow?.live.count, 1)
    XCTAssertEqual(le64(try harness.outputBytes(16)[8..<16]), 55)
  }

  func testDaxSetupSharedMemoryAccessAndBatchRemovalAreAtomic() throws {
    var device = try XCTUnwrap(makeDevice(daxWindowSize: 8192, daxAlignmentBits: 12))
    try initializedDevice(&device)
    let backend = RecordingFileSystemBackend()
    backend.daxMapAlignment = 12
    backend.daxBytes[7] = [1, 2, 3, 4] + [UInt8](repeating: 0, count: 4092)
    backend.daxResolution = .file(VirtioFuseDaxFile(file: 7, size: 8192, writable: true))
    let harness = QueueHarness()
    _ = try negotiate(&device, harness, backend: backend)
    XCTAssertEqual(device.sessionDaxMapAlignment, 12)

    let setup = fuseInput(
      opcode: 48, unique: 60,
      payload: setupMappingPayload(handle: 5, fileOffset: 0, length: 4096, flags: 3, windowOffset: 0))
    try harness.publish(input: setup, chain: 0, availableIndex: 2)
    XCTAssertEqual(
      try device.process(queue: 1, layout: harness.layout, memory: harness.memory, backend: backend),
      .completed(interrupt: true))
    XCTAssertEqual(backend.daxResolutions.count, 1)
    XCTAssertEqual(backend.daxResolutions[0].nodeid, 1)
    XCTAssertEqual(backend.daxResolutions[0].handle, 5)
    XCTAssertTrue(backend.daxResolutions[0].write)
    XCTAssertEqual(backend.installedDax.count, 1)
    XCTAssertEqual(backend.installedDax[0].count, 1)
    XCTAssertEqual(device.daxWindow?.live.count, 1)

    XCTAssertEqual(try device.readSharedMemory(offset: 0, width: 4, backend: backend), 0x0403_0201)
    XCTAssertTrue(try device.writeSharedMemory(offset: 1, width: 2, value: 0xaabb, backend: backend))
    XCTAssertEqual(backend.daxBytes[7]?[1], 0xbb)
    XCTAssertEqual(backend.daxBytes[7]?[2], 0xaa)

    let remove = fuseInput(
      opcode: 49, unique: 61, payload: removeMappingPayload([(0, 4096)]))
    try harness.publish(input: remove, chain: 0, availableIndex: 3)
    XCTAssertEqual(
      try device.process(queue: 1, layout: harness.layout, memory: harness.memory, backend: backend),
      .completed(interrupt: true))
    XCTAssertEqual(backend.installedDax.last ?? [], [])
    XCTAssertEqual(device.daxWindow?.live ?? [], [])
    XCTAssertEqual(try device.readSharedMemory(offset: 0, width: 4, backend: backend), 0)
  }

  func testDaxFailuresCommitNoTranslation() throws {
    var device = try XCTUnwrap(makeDevice(daxWindowSize: 8192, daxAlignmentBits: 12))
    try initializedDevice(&device)
    let backend = RecordingFileSystemBackend()
    backend.daxMapAlignment = 12
    backend.daxResolution = .file(VirtioFuseDaxFile(file: 7, size: 8192, writable: false))
    let harness = QueueHarness()
    _ = try negotiate(&device, harness, backend: backend)

    let writableSetup = fuseInput(
      opcode: 48, unique: 70,
      payload: setupMappingPayload(handle: 5, fileOffset: 0, length: 4096, flags: 1, windowOffset: 0))
    try harness.publish(input: writableSetup, chain: 0, availableIndex: 2)
    XCTAssertEqual(
      try device.process(queue: 1, layout: harness.layout, memory: harness.memory, backend: backend),
      .completed(interrupt: true))
    let denied = try harness.outputBytes(16)
    XCTAssertEqual(le32(denied[4..<8]), UInt32(0) &- 13)
    XCTAssertEqual(device.daxWindow?.live ?? [], [])

    backend.daxResolution = .file(VirtioFuseDaxFile(file: 7, size: 8192, writable: true))
    backend.installResult = false
    try harness.publish(input: writableSetup, chain: 0, availableIndex: 3)
    XCTAssertEqual(
      try device.process(queue: 1, layout: harness.layout, memory: harness.memory, backend: backend),
      .completed(interrupt: true))
    let noMemory = try harness.outputBytes(16)
    XCTAssertEqual(le32(noMemory[4..<8]), UInt32(0) &- 12)
    XCTAssertEqual(device.daxWindow?.live ?? [], [])
  }

  func testResetDropsSessionDaxAndRetainedBackpressureWithBackendGeneration() throws {
    var device = try XCTUnwrap(makeDevice(daxWindowSize: 8192, daxAlignmentBits: 12))
    try initializedDevice(&device)
    let backend = RecordingFileSystemBackend()
    backend.daxMapAlignment = 12
    backend.daxResolution = .file(VirtioFuseDaxFile(file: 7, size: 8192, writable: true))
    let harness = QueueHarness()
    _ = try negotiate(&device, harness, backend: backend)

    let setup = fuseInput(
      opcode: 48, unique: 80,
      payload: setupMappingPayload(handle: 5, fileOffset: 0, length: 4096, flags: 3, windowOffset: 0))
    try harness.publish(input: setup, chain: 0, availableIndex: 2)
    _ = try device.process(queue: 1, layout: harness.layout, memory: harness.memory, backend: backend)
    XCTAssertEqual(device.daxWindow?.live.count, 1)

    backend.answers = [.wait]
    try harness.publish(input: fuseInput(opcode: 1, unique: 81), chain: 0, availableIndex: 3)
    XCTAssertEqual(
      try device.process(queue: 1, layout: harness.layout, memory: harness.memory, backend: backend),
      .waiting)

    try device.writeStatus(0, backend: backend)
    XCTAssertEqual(backend.deviceResetCalls, 1)
    XCTAssertFalse(device.sessionInitialized)
    XCTAssertNil(device.sessionByteOrder)
    XCTAssertNil(device.sessionDaxMapAlignment)
    XCTAssertEqual(device.daxWindow?.live ?? [], [])
    XCTAssertEqual(device.state.status, [])
  }

  private func packedLayout() -> PackedVirtqueueLayout {
    guard let layout = PackedVirtqueueLayout(
      queueSize: 8, descriptorRing: 0x1000, driverArea: 0x2000, deviceArea: 0x3000)
    else { fatalError("test layout is architectural") }
    return layout
  }

  private func publishPacked(
    _ memory: ByteMemory, input: [UInt8], chain: Int = 0, outputCapacity: UInt32 = 256
  ) throws {
    let inputAddress = UInt64(0x4000 + chain * 0x1000)
    let outputAddress = UInt64(0x8000 + chain * 0x1000)
    try memory.writeBytes(at: inputAddress, bytes: input)
    let inputFlags = VirtioPackedDescriptorFlag.available
      | (outputCapacity == 0 ? 0 : VirtioPackedDescriptorFlag.next)
    let bufferID = UInt16(0x60 + chain)
    try memory.writeBytes(
      at: packedLayout().descriptorAddress(chain * 2),
      bytes: bytesLE64(inputAddress) + bytesLE32(UInt32(input.count))
        + bytesLE16(outputCapacity == 0 ? bufferID : 0) + bytesLE16(inputFlags))
    if outputCapacity != 0 {
      try memory.writeBytes(
        at: packedLayout().descriptorAddress(chain * 2 + 1),
        bytes: bytesLE64(outputAddress) + bytesLE32(outputCapacity) + bytesLE16(bufferID)
          + bytesLE16(VirtioPackedDescriptorFlag.available | VirtioPackedDescriptorFlag.write))
    }
  }

  private func initializedPackedDevice(_ device: inout VirtioFileSystemDevice) throws {
    let backend = RecordingFileSystemBackend()
    try device.writeStatus(VirtioDeviceStatus.acknowledge.rawValue, backend: backend)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue,
      backend: backend)
    try device.selectFeatures(
      VirtioFeature.version1 | VirtioFeature.ringIndirectDescriptor | VirtioFeature.ringPacked)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue
        | VirtioDeviceStatus.featuresOK.rawValue,
      backend: backend)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue
        | VirtioDeviceStatus.featuresOK.rawValue | VirtioDeviceStatus.driverOK.rawValue,
      backend: backend)
  }

  private func makePackedDevice() throws -> VirtioFileSystemDevice {
    var device = try XCTUnwrap(makeDevice(
      commonFeatures: VirtioFeature.ringIndirectDescriptor | VirtioFeature.ringEventIndex
        | VirtioFeature.ringPacked))
    try initializedPackedDevice(&device)
    return device
  }

  func testPackedInitPublishesTheSessionReplyInTheListsFirstRingEntry() throws {
    var device = try makePackedDevice()
    let backend = RecordingFileSystemBackend()
    let memory = ByteMemory(size: 0x10000)
    let layout = packedLayout()
    try publishPacked(memory, input: initInput())

    XCTAssertEqual(
      try device.processPacked(queue: 1, layout: layout, memory: memory, backend: backend),
      .completed(interrupt: true))
    XCTAssertTrue(device.sessionInitialized)
    let reply = try memory.readBytes(at: 0x8000, count: 80)
    XCTAssertEqual(le32(reply[0..<4]), 80)
    XCTAssertEqual(le32(reply[4..<8]), 0)
    XCTAssertEqual(le64(reply[8..<16]), 0x1122_3344_5566_7788)
    XCTAssertEqual(le32(reply[16..<20]), 7)
    XCTAssertEqual(try memory.readUInt32(at: layout.descriptorAddress(0) + 8), 80)
    XCTAssertEqual(try memory.readUInt16(at: layout.descriptorAddress(0) + 12), 0x60)
    XCTAssertEqual(device.packedRequestQueues[0].nextAvailableIndex, 2)
  }

  func testPackedWaitRetriesTheImmutableWireBytesBeforeYoungerWork() throws {
    var device = try makePackedDevice()
    let backend = RecordingFileSystemBackend()
    let memory = ByteMemory(size: 0x10000)
    let layout = packedLayout()
    try publishPacked(memory, input: initInput())
    _ = try device.processPacked(queue: 1, layout: layout, memory: memory, backend: backend)

    let original = fuseInput(opcode: 1, unique: 21, payload: [1])
    let younger = fuseInput(opcode: 1, unique: 22, payload: [2])
    try publishPacked(memory, input: original, chain: 1)
    try publishPacked(memory, input: younger, chain: 2)
    backend.answers = [.wait]
    XCTAssertEqual(
      try device.processPacked(queue: 1, layout: layout, memory: memory, backend: backend), .waiting)
    XCTAssertEqual(backend.requests.count, 1)
    XCTAssertEqual(backend.requests[0].unique, 21)

    let rewritten = fuseInput(opcode: 1, unique: 99, payload: [9])
    XCTAssertEqual(rewritten.count, original.count)
    try memory.writeBytes(at: 0x5000, bytes: rewritten)
    backend.answers = [.reply([0x11])]
    XCTAssertEqual(
      try device.processPacked(queue: 1, layout: layout, memory: memory, backend: backend),
      .completed(interrupt: true))
    XCTAssertEqual(backend.requests.count, 2)
    XCTAssertEqual(backend.requests[1].unique, 21)
    XCTAssertEqual(backend.requests[1].payload, [1])
    XCTAssertEqual(try memory.readUInt16(at: layout.descriptorAddress(2) + 12), 0x61)

    backend.answers = [.reply([0x22])]
    XCTAssertEqual(
      try device.processPacked(queue: 1, layout: layout, memory: memory, backend: backend),
      .completed(interrupt: true))
    XCTAssertEqual(backend.requests[2].unique, 22)
    XCTAssertEqual(try memory.readUInt16(at: layout.descriptorAddress(4) + 12), 0x62)
  }

  func testQueueResetCancelsOnlyThatQueuesRetainedRequest() throws {
    var device = try XCTUnwrap(makeDevice(
      commonFeatures: VirtioFeature.ringIndirectDescriptor | VirtioFeature.ringEventIndex
        | VirtioFeature.ringReset))
    try initializedDeviceWithRingReset(&device)
    let backend = RecordingFileSystemBackend()
    let negotiationHarness = QueueHarness()
    let firstHarness = QueueHarness()
    let secondHarness = QueueHarness()

    XCTAssertEqual(
      try negotiate(&device, negotiationHarness, backend: backend), .completed(interrupt: true))
    XCTAssertTrue(device.sessionInitialized)

    let firstInput = fuseInput(opcode: 1, unique: 21, payload: [1])
    // FUSE_INIT consumes the first available entry of normal request queue 1
    // even when the test harness uses a separate memory image for it.
    try firstHarness.publish(input: firstInput, availableIndex: 2)
    try secondHarness.publish(input: fuseInput(opcode: 1, unique: 22, payload: [2]))
    backend.answers = [.wait, .wait]
    XCTAssertEqual(
      try device.process(
        queue: 1, layout: firstHarness.layout, memory: firstHarness.memory, backend: backend),
      .waiting)
    XCTAssertEqual(
      try device.process(
        queue: 2, layout: secondHarness.layout, memory: secondHarness.memory, backend: backend),
      .waiting)
    XCTAssertEqual(backend.requests.map(\.unique), [21, 22])
    XCTAssertEqual(device.requestQueues[0].nextAvailableIndex, 2)
    XCTAssertEqual(device.requestQueues[1].nextAvailableIndex, 1)

    try device.resetQueue(1)
    XCTAssertEqual(device.requestQueues[0].nextAvailableIndex, 0)
    XCTAssertEqual(device.requestQueues[1].nextAvailableIndex, 1)
    XCTAssertEqual(backend.deviceResetCalls, 0)
    XCTAssertTrue(device.sessionInitialized)

    backend.answers = [.reply([])]
    XCTAssertEqual(
      try device.process(
        queue: 2, layout: secondHarness.layout, memory: secondHarness.memory, backend: backend),
      .completed(interrupt: true))
    XCTAssertEqual(backend.requests.map(\.unique), [21, 22, 22])

    // Queue reset cancels the pre-transfer operation. When the driver
    // re-enables the queue it reinitializes the ring and may offer the request
    // again as new work; it is not retained inside the device across reset.
    try firstHarness.publish(input: firstInput)
    backend.answers = [.reply([])]
    XCTAssertEqual(
      try device.process(
        queue: 1, layout: firstHarness.layout, memory: firstHarness.memory, backend: backend),
      .completed(interrupt: true))
    XCTAssertEqual(backend.requests.map(\.unique), [21, 22, 22, 21])

    var unnegotiated = try XCTUnwrap(makeDevice())
    try initializedDevice(&unnegotiated)
    XCTAssertThrowsError(try unnegotiated.resetQueue(1)) { error in
      XCTAssertEqual(error as? VirtioFileSystemError, .ringResetNotNegotiated)
    }
    XCTAssertThrowsError(try device.resetQueue(3)) { error in
      XCTAssertEqual(error as? VirtioFileSystemError, .invalidQueue)
    }
  }

  func testFileSystemServiceRefusesTheRingModeFeatureNegotiationDidNotSelect() throws {
    var splitOnly = try XCTUnwrap(makeDevice())
    try initializedDevice(&splitOnly)
    let memory = ByteMemory(size: 0x10000)
    XCTAssertThrowsError(
      try splitOnly.processPacked(
        queue: 1, layout: packedLayout(), memory: memory, backend: RecordingFileSystemBackend())
    ) { error in
      XCTAssertEqual(error as? VirtioFileSystemError, .ringModeNotNegotiated)
    }

    var packed = try makePackedDevice()
    let harness = QueueHarness()
    XCTAssertThrowsError(
      try packed.process(
        queue: 1, layout: harness.layout, memory: harness.memory,
        backend: RecordingFileSystemBackend())
    ) { error in
      XCTAssertEqual(error as? VirtioFileSystemError, .ringModeNotNegotiated)
    }
  }
}
