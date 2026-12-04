import XCTest
@testable import TVMMDevices

private final class BalloonBackend: VirtioBalloonBackend, @unchecked Sendable {
  var inflated: [[UInt32]] = []
  var deflated: [[UInt32]] = []
  var statistics: [[VirtioBalloonStatistic]] = []
  var begun: [UInt32] = []
  var hinted: [(UInt32, [VirtioBalloonPageExtent])] = []
  var stops = 0
  var reported: [([VirtioBalloonPageExtent], UInt32?)] = []

  func inflateBalloon(pages: [UInt32]) { inflated.append(pages) }
  func deflateBalloon(pages: [UInt32]) { deflated.append(pages) }
  func consumeBalloonStatistics(_ statistics: [VirtioBalloonStatistic]) {
    self.statistics.append(statistics)
  }
  func beginFreePageHinting(commandID: UInt32) { begun.append(commandID) }
  func hintFreePages(commandID: UInt32, extents: [VirtioBalloonPageExtent]) {
    hinted.append((commandID, extents))
  }
  func stopFreePageHinting() { stops += 1 }
  func reportFreePages(_ extents: [VirtioBalloonPageExtent], poisonValue: UInt32?) {
    reported.append((extents, poisonValue))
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
    _ = try XCTUnwrap(
      device.processInflateOrDeflate(.inflate, layout: layout, memory: memory, backend: backend))
    XCTAssertEqual(backend.inflated, [[0x100, 0x202]])
    XCTAssertEqual(try memory.readUInt32(at: layout.usedRingAddress(0) + 4), 0)

    try memory.writeBytes(at: 0x1000, bytes: [UInt8](repeating: 0, count: 64))
    try publishReadable(memory, layout: layout, bytes: bytesLE32(0x100))
    try memory.writeUInt16(at: layout.availableIndexAddress, value: 2)
    _ = try XCTUnwrap(
      device.processInflateOrDeflate(.deflate, layout: layout, memory: memory, backend: backend))
    XCTAssertEqual(backend.deflated, [[0x100]])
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
    _ = try XCTUnwrap(device.processFreePageReporting(layout: layout, memory: memory, backend: backend))
    XCTAssertEqual(backend.reported.count, 1)
    XCTAssertEqual(backend.reported[0].0, [VirtioBalloonPageExtent(address: 0x6000, length: 8192)])
    XCTAssertEqual(backend.reported[0].1, 0xaa, "poison_val cannot change after DRIVER_OK")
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
}
