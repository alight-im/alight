import XCTest
@testable import TVMMDevices

private final class BalloonBackend: VirtioBalloonBackend, @unchecked Sendable {
  var inflated: [[UInt32]] = []
  var deflated: [[UInt32]] = []
  var inflateAttempts: [[UInt32]] = []
  var deflateAttempts: [[UInt32]] = []
  var inflateAnswers: [VirtioBalloonMemoryAnswer] = []
  var deflateAnswers: [VirtioBalloonMemoryAnswer] = []
  var statistics: [[VirtioBalloonStatistic]] = []
  var begun: [UInt32] = []
  var hinted: [(UInt32, [VirtioBalloonPageExtent])] = []
  var stops = 0
  var reported: [([VirtioBalloonPageExtent], UInt32?)] = []
  var reportAttempts: [([VirtioBalloonPageExtent], UInt32?)] = []
  var reportAnswers: [VirtioBalloonMemoryAnswer] = []

  func inflateBalloon(pages: [UInt32]) -> VirtioBalloonMemoryAnswer {
    inflateAttempts.append(pages)
    let answer = inflateAnswers.isEmpty ? .completed : inflateAnswers.removeFirst()
    if answer == .completed { inflated.append(pages) }
    return answer
  }
  func deflateBalloon(pages: [UInt32]) -> VirtioBalloonMemoryAnswer {
    deflateAttempts.append(pages)
    let answer = deflateAnswers.isEmpty ? .completed : deflateAnswers.removeFirst()
    if answer == .completed { deflated.append(pages) }
    return answer
  }
  func consumeBalloonStatistics(_ statistics: [VirtioBalloonStatistic]) {
    self.statistics.append(statistics)
  }
  func beginFreePageHinting(commandID: UInt32) { begun.append(commandID) }
  func hintFreePages(commandID: UInt32, extents: [VirtioBalloonPageExtent]) {
    hinted.append((commandID, extents))
  }
  func stopFreePageHinting() { stops += 1 }
  func reportFreePages(
    _ extents: [VirtioBalloonPageExtent], poisonValue: UInt32?
  ) -> VirtioBalloonMemoryAnswer {
    reportAttempts.append((extents, poisonValue))
    let answer = reportAnswers.isEmpty ? .completed : reportAnswers.removeFirst()
    if answer == .completed { reported.append((extents, poisonValue)) }
    return answer
  }
}

final class BalloonTests: XCTestCase {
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

  private func device() throws -> VirtioBalloonDevice {
    var device = VirtioBalloonDevice(poisonValue: 0xaa)
    try device.writeStatus(VirtioDeviceStatus.acknowledge.rawValue)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue)
    try device.selectFeatures(
      VirtioFeature.version1 | VirtioBalloonFeature.mustTellHost
        | VirtioBalloonFeature.statisticsQueue | VirtioBalloonFeature.freePageHinting
        | VirtioBalloonFeature.pagePoison | VirtioBalloonFeature.pageReporting)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue
        | VirtioDeviceStatus.featuresOK.rawValue)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue
        | VirtioDeviceStatus.featuresOK.rawValue | VirtioDeviceStatus.driverOK.rawValue)
    return device
  }

  private func resettableDevice() throws -> VirtioBalloonDevice {
    var device = VirtioBalloonDevice(
      poisonValue: 0xaa,
      commonFeatures: VirtioFeature.ringIndirectDescriptor | VirtioFeature.ringEventIndex
        | VirtioFeature.ringReset)
    try device.writeStatus(VirtioDeviceStatus.acknowledge.rawValue)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue)
    try device.selectFeatures(
      VirtioFeature.version1 | VirtioBalloonFeature.mustTellHost
        | VirtioBalloonFeature.statisticsQueue | VirtioBalloonFeature.freePageHinting
        | VirtioBalloonFeature.pagePoison | VirtioBalloonFeature.pageReporting
        | VirtioFeature.ringReset)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue
        | VirtioDeviceStatus.featuresOK.rawValue)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue
        | VirtioDeviceStatus.featuresOK.rawValue | VirtioDeviceStatus.driverOK.rawValue)
    return device
  }

  private func publishReadable(
    _ memory: ByteMemory, layout: SplitVirtqueueLayout, bytes: [UInt8]
  ) throws {
    try memory.writeBytes(at: 0x4000, bytes: bytes)
    try descriptor(memory, index: 0, address: 0x4000, length: UInt32(bytes.count), flags: 0)
    try memory.writeUInt16(at: layout.availableRingAddress(0), value: 0)
    try memory.writeUInt16(at: layout.availableIndexAddress, value: 1)
  }

  func testInflateAndDeflateConsumeExactPageFrameArrays() throws {
    let memory = ByteMemory(size: 0x8000)
    let layout = layout()
    let backend = BalloonBackend()
    var device = try device()
    try publishReadable(memory, layout: layout, bytes: bytesLE32(0x100) + bytesLE32(0x202))
    XCTAssertEqual(
      try device.processInflateOrDeflate(.inflate, layout: layout, memory: memory, backend: backend),
      .completed(interrupt: true))
    XCTAssertEqual(backend.inflated, [[0x100, 0x202]])
    XCTAssertEqual(try memory.readUInt32(at: layout.usedRingAddress(0) + 4), 0)

    try memory.writeBytes(at: 0x1000, bytes: [UInt8](repeating: 0, count: 64))
    try publishReadable(memory, layout: layout, bytes: bytesLE32(0x100))
    try memory.writeUInt16(at: layout.availableIndexAddress, value: 2)
    XCTAssertEqual(
      try device.processInflateOrDeflate(.deflate, layout: layout, memory: memory, backend: backend),
      .completed(interrupt: true))
    XCTAssertEqual(backend.deflated, [[0x100]])
  }

  func testInflateWaitRetainsExactPagesAheadOfYoungerWork() throws {
    let memory = ByteMemory(size: 0x8000)
    let layout = layout()
    let backend = BalloonBackend()
    var device = try device()
    let first = bytesLE32(0x100) + bytesLE32(0x202)
    let second = bytesLE32(0x303)
    try memory.writeBytes(at: 0x4000, bytes: first)
    try memory.writeBytes(at: 0x4100, bytes: second)
    try descriptor(memory, index: 0, address: 0x4000, length: UInt32(first.count), flags: 0)
    try descriptor(memory, index: 1, address: 0x4100, length: UInt32(second.count), flags: 0)
    try memory.writeUInt16(at: layout.availableRingAddress(0), value: 0)
    try memory.writeUInt16(at: layout.availableRingAddress(1), value: 1)
    try memory.writeUInt16(at: layout.availableIndexAddress, value: 2)

    backend.inflateAnswers = [.wait]
    XCTAssertEqual(
      try device.processInflateOrDeflate(.inflate, layout: layout, memory: memory, backend: backend),
      .waiting)
    XCTAssertEqual(backend.inflateAttempts, [[0x100, 0x202]])
    XCTAssertTrue(backend.inflated.isEmpty)
    XCTAssertEqual(try memory.readUInt16(at: layout.usedIndexAddress), 0)

    // Even if the driver wrongly mutates the still-uncompleted command, the
    // retry is the exact ownership batch the memory service already refused.
    try memory.writeBytes(at: 0x4000, bytes: bytesLE32(0xffff) + bytesLE32(0xffff))
    XCTAssertEqual(
      try device.processInflateOrDeflate(.inflate, layout: layout, memory: memory, backend: backend),
      .completed(interrupt: true))
    XCTAssertEqual(backend.inflateAttempts, [[0x100, 0x202], [0x100, 0x202]])
    XCTAssertEqual(backend.inflated, [[0x100, 0x202]])

    XCTAssertEqual(
      try device.processInflateOrDeflate(.inflate, layout: layout, memory: memory, backend: backend),
      .completed(interrupt: true))
    XCTAssertEqual(backend.inflated, [[0x100, 0x202], [0x303]])
    XCTAssertEqual(try memory.readUInt16(at: layout.usedIndexAddress), 2)
  }

  func testDeflateWaitRetriesTheExactRetainedPages() throws {
    let memory = ByteMemory(size: 0x8000)
    let layout = layout()
    let backend = BalloonBackend()
    var device = try device()
    try publishReadable(memory, layout: layout, bytes: bytesLE32(0x100) + bytesLE32(0x202))
    backend.deflateAnswers = [.wait, .wait]

    XCTAssertEqual(
      try device.processInflateOrDeflate(.deflate, layout: layout, memory: memory, backend: backend),
      .waiting)
    try memory.writeBytes(at: 0x4000, bytes: bytesLE32(0xffff) + bytesLE32(0xffff))
    XCTAssertEqual(
      try device.processInflateOrDeflate(.deflate, layout: layout, memory: memory, backend: backend),
      .waiting)
    XCTAssertEqual(
      try device.processInflateOrDeflate(.deflate, layout: layout, memory: memory, backend: backend),
      .completed(interrupt: true))

    XCTAssertEqual(backend.deflateAttempts, [
      [0x100, 0x202], [0x100, 0x202], [0x100, 0x202],
    ])
    XCTAssertEqual(backend.deflated, [[0x100, 0x202]])
    XCTAssertEqual(try memory.readUInt16(at: layout.usedIndexAddress), 1)
  }

  func testInflateResetCancelsRetainedMemoryTransfer() throws {
    let memory = ByteMemory(size: 0x8000)
    let layout = layout()
    let backend = BalloonBackend()
    var device = try device()
    try publishReadable(memory, layout: layout, bytes: bytesLE32(0x100))
    backend.inflateAnswers = [.wait]

    XCTAssertEqual(
      try device.processInflateOrDeflate(.inflate, layout: layout, memory: memory, backend: backend),
      .waiting)
    try device.writeStatus(0)

    XCTAssertEqual(backend.inflateAttempts, [[0x100]])
    XCTAssertTrue(backend.inflated.isEmpty)
    XCTAssertEqual(try memory.readUInt16(at: layout.usedIndexAddress), 0)
    XCTAssertEqual(device.inflateQueue.nextAvailableIndex, 0)
  }

  func testInflateQueueResetCancelsOnlyThatRetainedMemoryTransfer() throws {
    let memory = ByteMemory(size: 0x8000)
    let layout = layout()
    let backend = BalloonBackend()
    var device = try resettableDevice()
    device.setTargetPageCount(7)
    try publishReadable(memory, layout: layout, bytes: bytesLE32(0x100))
    backend.inflateAnswers = [.wait]

    XCTAssertEqual(
      try device.processInflateOrDeflate(.inflate, layout: layout, memory: memory, backend: backend),
      .waiting)
    XCTAssertEqual(device.inflateQueue.nextAvailableIndex, 1)
    try device.resetQueue(.inflate)

    XCTAssertEqual(device.inflateQueue.nextAvailableIndex, 0)
    XCTAssertEqual(device.packedInflateQueue.nextAvailableIndex, 0)
    XCTAssertEqual(device.deflateQueue.nextAvailableIndex, 0)
    XCTAssertEqual(device.targetPageCount, 7)
    XCTAssertEqual(try memory.readUInt16(at: layout.usedIndexAddress), 0)
    XCTAssertTrue(backend.inflated.isEmpty)

    // Re-enable reuses the ring resources. Cancellation means the chain is
    // parsed as new work rather than completed from the retained snapshot.
    try memory.writeBytes(at: 0x4000, bytes: bytesLE32(0x202))
    XCTAssertEqual(
      try device.processInflateOrDeflate(.inflate, layout: layout, memory: memory, backend: backend),
      .completed(interrupt: true))
    XCTAssertEqual(backend.inflateAttempts, [[0x100], [0x202]])
    XCTAssertEqual(backend.inflated, [[0x202]])

    var unnegotiated = try self.device()
    XCTAssertThrowsError(try unnegotiated.resetQueue(.inflate)) { error in
      XCTAssertEqual(error as? VirtioBalloonDeviceError, .ringResetNotNegotiated)
    }
  }

  func testMalformedInflateBreaksQueueUntilReset() throws {
    let memory = ByteMemory(size: 0x8000)
    let layout = layout()
    let backend = BalloonBackend()
    var device = try device()
    try publishReadable(memory, layout: layout, bytes: [1, 2, 3])

    XCTAssertThrowsError(
      try device.processInflateOrDeflate(.inflate, layout: layout, memory: memory, backend: backend)
    ) { error in
      XCTAssertEqual(error as? VirtioBalloonDeviceError, .pageArrayLengthInvalid)
    }
    XCTAssertTrue(device.inflateQueue.broken)
    XCTAssertThrowsError(
      try device.processInflateOrDeflate(.inflate, layout: layout, memory: memory, backend: backend)
    ) { error in
      XCTAssertEqual(error as? SplitVirtqueueError, .descriptorLoop)
    }
    try device.writeStatus(0)
    XCTAssertFalse(device.inflateQueue.broken)
  }

  func testStatisticsPreserveWireOrderAndUnknownTags() throws {
    let memory = ByteMemory(size: 0x8000)
    let layout = layout()
    let backend = BalloonBackend()
    var device = try device()
    let entries = bytesLE16(4) + bytesLE64(123) + bytesLE16(777) + bytesLE64(456)
    try publishReadable(memory, layout: layout, bytes: entries)
    _ = try XCTUnwrap(device.processStatistics(layout: layout, memory: memory, backend: backend))
    XCTAssertEqual(backend.statistics, [[
      VirtioBalloonStatistic(tag: 4, value: 123),
      VirtioBalloonStatistic(tag: 777, value: 456),
    ]])
  }

  func testFreePageHintingMatchesOnlyCurrentCommandID() throws {
    let memory = ByteMemory(size: 0x9000)
    let layout = layout()
    let backend = BalloonBackend()
    var device = try device()
    XCTAssertTrue(device.beginFreePageHintRound(commandID: 7))

    try publishReadable(memory, layout: layout, bytes: bytesLE32(7))
    _ = try XCTUnwrap(device.processFreePageHinting(layout: layout, memory: memory, backend: backend))
    XCTAssertEqual(backend.begun, [7])

    try memory.writeBytes(at: 0x1000, bytes: [UInt8](repeating: 0, count: 64))
    try descriptor(memory, index: 0, address: 0x6000, length: 4096, flags: 2)
    try memory.writeUInt16(at: layout.availableRingAddress(1), value: 0)
    try memory.writeUInt16(at: layout.availableIndexAddress, value: 2)
    _ = try XCTUnwrap(device.processFreePageHinting(layout: layout, memory: memory, backend: backend))
    XCTAssertEqual(backend.hinted.count, 1)
    XCTAssertEqual(backend.hinted[0].0, 7)
    XCTAssertEqual(backend.hinted[0].1, [VirtioBalloonPageExtent(address: 0x6000, length: 4096)])

    device.stopFreePageHintRound(done: false)
    try memory.writeBytes(at: 0x1000, bytes: [UInt8](repeating: 0, count: 64))
    try descriptor(memory, index: 0, address: 0x7000, length: 4096, flags: 2)
    try memory.writeUInt16(at: layout.availableRingAddress(2), value: 0)
    try memory.writeUInt16(at: layout.availableIndexAddress, value: 3)
    _ = try XCTUnwrap(device.processFreePageHinting(layout: layout, memory: memory, backend: backend))
    XCTAssertEqual(backend.hinted.count, 1, "stale command pages are ignored")
  }

  func testFreePageReportingPassesExtentsAndNegotiatedPoisonValue() throws {
    let memory = ByteMemory(size: 0x9000)
    let layout = layout()
    let backend = BalloonBackend()
    var device = try device()
    device.writeConfiguration(at: 12, bytes: bytesLE32(0xfeedface))
    try descriptor(memory, index: 0, address: 0x6000, length: 8192, flags: 2)
    try memory.writeUInt16(at: layout.availableRingAddress(0), value: 0)
    try memory.writeUInt16(at: layout.availableIndexAddress, value: 1)
    XCTAssertEqual(
      try device.processFreePageReporting(layout: layout, memory: memory, backend: backend),
      .completed(interrupt: true))
    XCTAssertEqual(backend.reported.count, 1)
    XCTAssertEqual(backend.reported[0].0, [VirtioBalloonPageExtent(address: 0x6000, length: 8192)])
    XCTAssertEqual(backend.reported[0].1, 0xaa, "poison_val cannot change after DRIVER_OK")
  }

  func testReportingWaitRetainsExactExtentsAheadOfYoungerWork() throws {
    let memory = ByteMemory(size: 0xa000)
    let layout = layout()
    let backend = BalloonBackend()
    var device = try device()
    try descriptor(memory, index: 0, address: 0x6000, length: 4096, flags: 2)
    try descriptor(memory, index: 1, address: 0x7000, length: 8192, flags: 2)
    try memory.writeUInt16(at: layout.availableRingAddress(0), value: 0)
    try memory.writeUInt16(at: layout.availableRingAddress(1), value: 1)
    try memory.writeUInt16(at: layout.availableIndexAddress, value: 2)

    backend.reportAnswers = [.wait]
    XCTAssertEqual(
      try device.processFreePageReporting(layout: layout, memory: memory, backend: backend),
      .waiting)
    XCTAssertEqual(backend.reportAttempts.count, 1)
    XCTAssertTrue(backend.reported.isEmpty)
    XCTAssertEqual(try memory.readUInt16(at: layout.usedIndexAddress), 0)

    // The descriptor chain is uncompleted guest memory while the report
    // waits. Mutating it cannot replace the extents of the retained report.
    try descriptor(memory, index: 0, address: 0x9000, length: 4096, flags: 2)
    XCTAssertEqual(
      try device.processFreePageReporting(layout: layout, memory: memory, backend: backend),
      .completed(interrupt: true))
    XCTAssertEqual(backend.reportAttempts.count, 2)
    XCTAssertEqual(backend.reported.count, 1)
    XCTAssertEqual(backend.reported[0].0, [VirtioBalloonPageExtent(address: 0x6000, length: 4096)])
    XCTAssertEqual(backend.reported[0].1, 0xaa)

    XCTAssertEqual(
      try device.processFreePageReporting(layout: layout, memory: memory, backend: backend),
      .completed(interrupt: true))
    XCTAssertEqual(backend.reported.count, 2)
    XCTAssertEqual(backend.reported[1].0, [VirtioBalloonPageExtent(address: 0x7000, length: 8192)])
    XCTAssertEqual(try memory.readUInt16(at: layout.usedIndexAddress), 2)
  }

  func testTargetChangeIsConfigurationChangeAndActualIsDriverWritable() throws {
    var device = try device()
    let generation = device.state.configurationGeneration
    device.setTargetPageCount(99)
    XCTAssertEqual(device.state.configurationGeneration, generation &+ 1)
    device.writeConfiguration(at: 4, bytes: bytesLE32(71))
    XCTAssertEqual(device.actualPageCount, 71)
    XCTAssertEqual(
      device.configurationBytes(),
      bytesLE32(99) + bytesLE32(71) + bytesLE32(0) + bytesLE32(0xaa))
  }
  // MARK: Packed-ring service

  private func packedLayout() -> PackedVirtqueueLayout {
    guard let layout = PackedVirtqueueLayout(
      queueSize: 4, descriptorRing: 0x1000, driverArea: 0x2000, deviceArea: 0x3000)
    else { fatalError("test layout is architectural") }
    return layout
  }

  private func packedDescriptor(
    _ memory: ByteMemory, index: Int, address: UInt64, length: UInt32,
    id: UInt16, flags: UInt16
  ) throws {
    try memory.writeBytes(
      at: 0x1000 + UInt64(index) * 16,
      bytes: bytesLE64(address) + bytesLE32(length) + bytesLE16(id) + bytesLE16(flags))
  }

  private func packedDevice() throws -> VirtioBalloonDevice {
    var device = VirtioBalloonDevice(
      poisonValue: 0xaa,
      commonFeatures: VirtioFeature.ringIndirectDescriptor | VirtioFeature.ringEventIndex
        | VirtioFeature.ringPacked)
    try device.writeStatus(VirtioDeviceStatus.acknowledge.rawValue)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue)
    try device.selectFeatures(
      VirtioFeature.version1 | VirtioBalloonFeature.mustTellHost
        | VirtioBalloonFeature.statisticsQueue | VirtioBalloonFeature.freePageHinting
        | VirtioBalloonFeature.pagePoison | VirtioBalloonFeature.pageReporting
        | VirtioFeature.ringPacked)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue
        | VirtioDeviceStatus.featuresOK.rawValue)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue
        | VirtioDeviceStatus.featuresOK.rawValue | VirtioDeviceStatus.driverOK.rawValue)
    return device
  }

  private func publishPackedReadable(
    _ memory: ByteMemory, bytes: [UInt8], id: UInt16 = 0x42, at index: Int = 0
  ) throws {
    try memory.writeBytes(at: 0x4000, bytes: bytes)
    try packedDescriptor(
      memory, index: index, address: 0x4000, length: UInt32(bytes.count), id: id,
      flags: VirtioPackedDescriptorFlag.available)
  }

  func testPackedInflateConsumesExactPageArrayAndPublishesOneUsedDescriptor() throws {
    let memory = ByteMemory(size: 0x8000)
    let layout = packedLayout()
    let backend = BalloonBackend()
    var device = try packedDevice()
    try publishPackedReadable(memory, bytes: bytesLE32(0x100) + bytesLE32(0x202))

    XCTAssertEqual(
      try device.processInflateOrDeflatePacked(
        .inflate, layout: layout, memory: memory, backend: backend),
      .completed(interrupt: true))
    XCTAssertEqual(backend.inflated, [[0x100, 0x202]])
    // The one used descriptor carries the buffer identifier, no written
    // length and the pass polarity of the first pass.
    XCTAssertEqual(try memory.readUInt32(at: layout.descriptorAddress(0) + 8), 0)
    XCTAssertEqual(try memory.readUInt16(at: layout.descriptorAddress(0) + 12), 0x42)
    XCTAssertEqual(
      try memory.readUInt16(at: layout.descriptorAddress(0) + 14),
      VirtioPackedDescriptorFlag.available | VirtioPackedDescriptorFlag.used)
    XCTAssertEqual(device.packedInflateQueue.nextAvailableIndex, 1)
    XCTAssertEqual(
      try device.processInflateOrDeflatePacked(
        .inflate, layout: layout, memory: memory, backend: backend),
      .idle)
  }

  func testPackedInflateWaitRetainsExactPagesAheadOfYoungerWork() throws {
    let memory = ByteMemory(size: 0x8000)
    let layout = packedLayout()
    let backend = BalloonBackend()
    var device = try packedDevice()
    let first = bytesLE32(0x100) + bytesLE32(0x202)
    let second = bytesLE32(0x303)
    try memory.writeBytes(at: 0x4000, bytes: first)
    try memory.writeBytes(at: 0x4100, bytes: second)
    try packedDescriptor(
      memory, index: 0, address: 0x4000, length: UInt32(first.count), id: 1,
      flags: VirtioPackedDescriptorFlag.available)
    try packedDescriptor(
      memory, index: 1, address: 0x4100, length: UInt32(second.count), id: 2,
      flags: VirtioPackedDescriptorFlag.available)

    backend.inflateAnswers = [.wait]
    XCTAssertEqual(
      try device.processInflateOrDeflatePacked(
        .inflate, layout: layout, memory: memory, backend: backend),
      .waiting)
    XCTAssertEqual(backend.inflateAttempts, [[0x100, 0x202]])
    XCTAssertTrue(backend.inflated.isEmpty)
    XCTAssertEqual(device.packedInflateQueue.nextAvailableIndex, 1)

    // Mutating the still-uncompleted command cannot replace the retained
    // ownership batch.
    try memory.writeBytes(at: 0x4000, bytes: bytesLE32(0xffff) + bytesLE32(0xffff))
    XCTAssertEqual(
      try device.processInflateOrDeflatePacked(
        .inflate, layout: layout, memory: memory, backend: backend),
      .completed(interrupt: true))
    XCTAssertEqual(backend.inflateAttempts, [[0x100, 0x202], [0x100, 0x202]])
    XCTAssertEqual(backend.inflated, [[0x100, 0x202]])

    XCTAssertEqual(
      try device.processInflateOrDeflatePacked(
        .inflate, layout: layout, memory: memory, backend: backend),
      .completed(interrupt: true))
    XCTAssertEqual(backend.inflated, [[0x100, 0x202], [0x303]])
    // Both completions landed in ring order at the entries their lists
    // occupied.
    XCTAssertEqual(try memory.readUInt16(at: layout.descriptorAddress(0) + 12), 1)
    XCTAssertEqual(try memory.readUInt16(at: layout.descriptorAddress(1) + 12), 2)
  }

  func testPackedDeflateConsumesExactPageArray() throws {
    let memory = ByteMemory(size: 0x8000)
    let layout = packedLayout()
    let backend = BalloonBackend()
    var device = try packedDevice()
    try publishPackedReadable(memory, bytes: bytesLE32(0x77))

    XCTAssertEqual(
      try device.processInflateOrDeflatePacked(
        .deflate, layout: layout, memory: memory, backend: backend),
      .completed(interrupt: true))
    XCTAssertEqual(backend.deflated, [[0x77]])
    XCTAssertEqual(device.packedDeflateQueue.nextAvailableIndex, 1)
    XCTAssertEqual(device.packedInflateQueue.nextAvailableIndex, 0)
  }

  func testPackedStatisticsAreConsumedExactly() throws {
    let memory = ByteMemory(size: 0x8000)
    let layout = packedLayout()
    let backend = BalloonBackend()
    var device = try packedDevice()
    let entry = bytesLE16(3) + bytesLE64(0xfeed)
    try publishPackedReadable(memory, bytes: entry + entry)

    XCTAssertEqual(
      try device.processStatisticsPacked(layout: layout, memory: memory, backend: backend),
      true)
    XCTAssertEqual(
      backend.statistics,
      [[VirtioBalloonStatistic(tag: 3, value: 0xfeed), VirtioBalloonStatistic(tag: 3, value: 0xfeed)]])
    XCTAssertEqual(device.packedStatisticsQueue.nextAvailableIndex, 1)
  }

  func testPackedFreePageHintingCommandsAndPages() throws {
    let memory = ByteMemory(size: 0x8000)
    let layout = packedLayout()
    let backend = BalloonBackend()
    var device = try packedDevice()
    XCTAssertTrue(device.beginFreePageHintRound(commandID: 7))
    // A four-byte readable chain is the begin command of the active round.
    try memory.writeBytes(at: 0x4000, bytes: bytesLE32(7))
    try packedDescriptor(
      memory, index: 0, address: 0x4000, length: 4, id: 0,
      flags: VirtioPackedDescriptorFlag.available)
    XCTAssertEqual(
      try device.processFreePageHintingPacked(layout: layout, memory: memory, backend: backend),
      true)
    XCTAssertEqual(backend.begun, [7])
    // A writable-only chain is one batch of hinted pages of that round.
    try packedDescriptor(
      memory, index: 1, address: 0x6000, length: 4096, id: 0,
      flags: VirtioPackedDescriptorFlag.available | VirtioPackedDescriptorFlag.write)
    XCTAssertEqual(
      try device.processFreePageHintingPacked(layout: layout, memory: memory, backend: backend),
      true)
    XCTAssertEqual(backend.hinted.count, 1)
    XCTAssertEqual(backend.hinted[0].0, 7)
    XCTAssertEqual(backend.hinted[0].1, [VirtioBalloonPageExtent(address: 0x6000, length: 4096)])
  }

  func testPackedReportingWaitRetainsExactExtentsAheadOfYoungerWork() throws {
    let memory = ByteMemory(size: 0xa000)
    let layout = packedLayout()
    let backend = BalloonBackend()
    var device = try packedDevice()
    try packedDescriptor(
      memory, index: 0, address: 0x6000, length: 4096, id: 1,
      flags: VirtioPackedDescriptorFlag.available | VirtioPackedDescriptorFlag.write)
    try packedDescriptor(
      memory, index: 1, address: 0x7000, length: 8192, id: 2,
      flags: VirtioPackedDescriptorFlag.available | VirtioPackedDescriptorFlag.write)

    backend.reportAnswers = [.wait]
    XCTAssertEqual(
      try device.processFreePageReportingPacked(layout: layout, memory: memory, backend: backend),
      .waiting)
    XCTAssertEqual(backend.reportAttempts.count, 1)
    XCTAssertTrue(backend.reported.isEmpty)

    // Mutating the uncompleted descriptor cannot replace the retained
    // report's extents or poison.
    try packedDescriptor(
      memory, index: 0, address: 0x9000, length: 4096, id: 1,
      flags: VirtioPackedDescriptorFlag.available | VirtioPackedDescriptorFlag.write)
    XCTAssertEqual(
      try device.processFreePageReportingPacked(layout: layout, memory: memory, backend: backend),
      .completed(interrupt: true))
    XCTAssertEqual(backend.reported.count, 1)
    XCTAssertEqual(backend.reported[0].0, [VirtioBalloonPageExtent(address: 0x6000, length: 4096)])
    XCTAssertEqual(backend.reported[0].1, 0xaa)

    XCTAssertEqual(
      try device.processFreePageReportingPacked(layout: layout, memory: memory, backend: backend),
      .completed(interrupt: true))
    XCTAssertEqual(backend.reported.count, 2)
    XCTAssertEqual(backend.reported[1].0, [VirtioBalloonPageExtent(address: 0x7000, length: 8192)])
  }

  func testPackedRingModeMismatchIsCompositionMisuse() throws {
    let memory = ByteMemory(size: 0x8000)
    let layout = packedLayout()
    let backend = BalloonBackend()
    var device = try packedDevice()
    // A packed-negotiated device cannot be serviced through split-ring
    // operations, nor the reverse.
    let splitLayout = self.layout()
    XCTAssertThrowsError(
      try device.processInflateOrDeflate(
        .inflate, layout: splitLayout, memory: memory, backend: backend)
    ) { error in
      XCTAssertEqual(error as? VirtioBalloonDeviceError, .ringModeNotNegotiated)
    }
    var splitDevice = try self.device()
    XCTAssertThrowsError(
      try splitDevice.processInflateOrDeflatePacked(
        .inflate, layout: layout, memory: memory, backend: backend)
    ) { error in
      XCTAssertEqual(error as? VirtioBalloonDeviceError, .ringModeNotNegotiated)
    }
  }
}
