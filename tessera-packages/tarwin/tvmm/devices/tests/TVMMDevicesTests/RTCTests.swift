import XCTest
@testable import TVMMDevices

private final class RTCTimeBackend: VirtioRTCTimeBackend, @unchecked Sendable {
  var readings: [UInt16: UInt64] = [0: 100, 1: 50]
  var cross: VirtioRTCCrossTimestamp? = VirtioRTCCrossTimestamp(clockReading: 100, counterCycles: 77)
  var answer: VirtioRTCAlarmAnswer = .armed
  var alarms: [(time: UInt64, enabled: Bool, generation: UInt64)] = []

  func clockReading(clockID: UInt16, clock: VirtioRTCClock) -> UInt64? {
    readings[clockID]
  }

  func crossTimestamp(
    clockID: UInt16, clock: VirtioRTCClock, counter: VirtioRTCCounter
  ) -> VirtioRTCCrossTimestamp? {
    cross
  }

  func setAlarm(
    clockID: UInt16, clock: VirtioRTCClock, time: UInt64, enabled: Bool,
    generation: UInt64
  ) -> VirtioRTCAlarmAnswer {
    if answer != .failure { alarms.append((time, enabled, generation)) }
    return answer
  }
}

private final class FailOnceWriteMemory: VirtioMemory, @unchecked Sendable {
  let memory: ByteMemory
  let failingAddress: UInt64
  var fails = true

  init(memory: ByteMemory, failingAddress: UInt64) {
    self.memory = memory
    self.failingAddress = failingAddress
  }

  func readBytes(at address: UInt64, count: Int) throws -> [UInt8] {
    try memory.readBytes(at: address, count: count)
  }

  func writeBytes(at address: UInt64, bytes: [UInt8]) throws {
    if fails, address == failingAddress {
      fails = false
      throw VirtioMemoryError.invalidAddress
    }
    try memory.writeBytes(at: address, bytes: bytes)
  }
}

private final class RTCHarness {
  let memory = ByteMemory(size: 0x10000)
  let layout: SplitVirtqueueLayout
  let alarmLayout: SplitVirtqueueLayout
  let backend = RTCTimeBackend()
  var device: VirtioRTCDevice
  private var nextAvailable: UInt16 = 0
  private var nextAlarmAvailable: UInt16 = 0

  init() throws {
    guard let layout = SplitVirtqueueLayout(
      queueSize: 4, descriptorTable: 0x1000, driverArea: 0x2000, deviceArea: 0x3000)
    else { throw NSError(domain: "RTCHarness", code: 1) }
    self.layout = layout
    guard let alarmLayout = SplitVirtqueueLayout(
      queueSize: 4, descriptorTable: 0x1800, driverArea: 0x2800, deviceArea: 0x3800)
    else { throw NSError(domain: "RTCHarness", code: 1) }
    self.alarmLayout = alarmLayout
    let utc = try XCTUnwrap(VirtioRTCClock(kind: .utc, alarm: true, crossCounters: [.x86Tsc]))
    let monotonic = try XCTUnwrap(
      VirtioRTCClock(kind: .monotonic, alarm: false, crossCounters: []))
    device = try XCTUnwrap(VirtioRTCDevice(clocks: [utc, monotonic]))
    try device.writeStatus(VirtioDeviceStatus.acknowledge.rawValue)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue)
    try device.selectFeatures(
      VirtioFeature.version1 | VirtioRTCFeature.alarm | VirtioFeature.ringIndirectDescriptor)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue
        | VirtioDeviceStatus.featuresOK.rawValue)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue
        | VirtioDeviceStatus.featuresOK.rawValue | VirtioDeviceStatus.driverOK.rawValue)
  }

  private func descriptor(
    _ index: Int, address: UInt64, length: UInt32, flags: UInt16, next: UInt16 = 0,
    table: UInt64? = nil
  ) throws {
    try memory.writeBytes(
      at: (table ?? layout.descriptorTable) + UInt64(index) * 16,
      bytes: bytesLE64(address) + bytesLE32(length) + bytesLE16(flags) + bytesLE16(next))
  }

  @discardableResult
  func offer(
    request: [UInt8], responseCapacity: Int = 24, memory overrideMemory: (any VirtioMemory)? = nil
  ) throws -> Bool? {
    try memory.writeBytes(at: 0x4000, bytes: request)
    try descriptor(0, address: 0x4000, length: UInt32(request.count), flags: 1, next: 1)
    try descriptor(1, address: 0x5000, length: UInt32(responseCapacity), flags: 2)
    let slot = Int(nextAvailable) % layout.queueSize
    try memory.writeUInt16(at: layout.availableRingAddress(slot), value: 0)
    nextAvailable &+= 1
    try memory.writeUInt16(at: layout.availableIndexAddress, value: nextAvailable)
    return try device.processRequest(
      layout: layout, memory: overrideMemory ?? memory, backend: backend)
  }

  @discardableResult
  func offerAlarmBuffer(
    capacity: Int = 16, memory overrideMemory: (any VirtioMemory)? = nil
  ) throws -> Bool? {
    try descriptor(0, address: 0x6000, length: UInt32(capacity), flags: 2, table: alarmLayout.descriptorTable)
    let slot = Int(nextAlarmAvailable) % layout.queueSize
    try memory.writeUInt16(at: alarmLayout.availableRingAddress(slot), value: 0)
    nextAlarmAvailable &+= 1
    try memory.writeUInt16(at: alarmLayout.availableIndexAddress, value: nextAlarmAvailable)
    return try device.processAlarm(layout: alarmLayout, memory: overrideMemory ?? memory)
  }

  func response(_ count: Int) throws -> [UInt8] {
    try memory.readBytes(at: 0x5000, count: count)
  }
}

private func rtcCommand(_ type: UInt16, length: Int, fill: (inout [UInt8]) -> Void = { _ in }) -> [UInt8] {
  var bytes = [UInt8](repeating: 0, count: length)
  bytes[0] = UInt8(truncatingIfNeeded: type)
  bytes[1] = UInt8(truncatingIfNeeded: type >> 8)
  fill(&bytes)
  return bytes
}

final class RTCTests: XCTestCase {
  func testConfigurationClockReadCapabilitiesAndCrossTimestamp() throws {
    let harness = try RTCHarness()

    try harness.offer(request: rtcCommand(0x1000, length: 8), responseCapacity: 16)
    var response = try harness.response(16)
    XCTAssertEqual(response[0], VirtioRTCStatus.ok.rawValue)
    XCTAssertEqual(le16(response[8..<10]), 2)

    try harness.offer(request: rtcCommand(1, length: 16) { $0[8] = 0 }, responseCapacity: 16)
    response = try harness.response(16)
    XCTAssertEqual(response[0], VirtioRTCStatus.ok.rawValue)
    XCTAssertEqual(le64(response[8..<16]), 100)

    try harness.offer(request: rtcCommand(0x1001, length: 16) { $0[8] = 0 }, responseCapacity: 16)
    response = try harness.response(16)
    XCTAssertEqual(response[8], VirtioRTCClockKind.utc.rawValue)
    XCTAssertEqual(response[10], 1)

    try harness.offer(request: rtcCommand(0x1002, length: 16) {
      $0[8] = 0
      $0[10] = VirtioRTCCounter.x86Tsc.rawValue
    }, responseCapacity: 16)
    response = try harness.response(16)
    XCTAssertEqual(response[8], 1)

    try harness.offer(request: rtcCommand(0x1002, length: 16) {
      $0[8] = 0
      $0[10] = VirtioRTCCounter.armVirtualCount.rawValue
    }, responseCapacity: 16)
    response = try harness.response(16)
    XCTAssertEqual(response[0], VirtioRTCStatus.ok.rawValue)
    XCTAssertEqual(response[8], 0)

    try harness.offer(request: rtcCommand(2, length: 16) {
      $0[8] = 0
      $0[10] = VirtioRTCCounter.x86Tsc.rawValue
    }, responseCapacity: 24)
    response = try harness.response(24)
    XCTAssertEqual(le64(response[8..<16]), 100)
    XCTAssertEqual(le64(response[16..<24]), 77)
  }

  func testMalformedUnsupportedAndUnknownClockRequestsFailInBand() throws {
    let harness = try RTCHarness()

    try harness.offer(request: rtcCommand(1, length: 16) { $0[7] = 1 }, responseCapacity: 16)
    XCTAssertEqual(try harness.response(1), [VirtioRTCStatus.invalid.rawValue])

    try harness.offer(request: rtcCommand(0x55aa, length: 8), responseCapacity: 8)
    XCTAssertEqual(try harness.response(8)[0], VirtioRTCStatus.unsupported.rawValue)

    try harness.offer(request: rtcCommand(1, length: 16) { $0[8] = 8 }, responseCapacity: 16)
    XCTAssertEqual(try harness.response(16)[0], VirtioRTCStatus.noDevice.rawValue)

    try harness.offer(request: rtcCommand(1, length: 16), responseCapacity: 4)
    XCTAssertEqual(try harness.response(1), [VirtioRTCStatus.invalid.rawValue])
  }

  func testAlarmExpirationUsesTheHeldBufferExactlyOnce() throws {
    let harness = try RTCHarness()
    try harness.offer(request: rtcCommand(0x1004, length: 24) {
      for index in 0..<8 { $0[8 + index] = UInt8(200 >> (index * 8)) }
      $0[16] = 0
      $0[18] = 1
    }, responseCapacity: 8)
    XCTAssertEqual(try harness.response(8)[0], VirtioRTCStatus.ok.rawValue)
    XCTAssertEqual(harness.backend.alarms.last?.generation, 1)

    XCTAssertNil(try harness.offerAlarmBuffer())
    XCTAssertTrue(harness.device.alarmBufferHeld)
    XCTAssertFalse(harness.device.alarmFired(clockID: 0, generation: 0, backend: harness.backend))
    XCTAssertFalse(harness.device.alarmFired(clockID: 0, generation: 1, backend: harness.backend))

    harness.backend.readings[0] = 250
    XCTAssertTrue(harness.device.alarmFired(clockID: 0, generation: 1, backend: harness.backend))
    XCTAssertTrue(harness.device.hasPendingAlarmNotification)
    XCTAssertEqual(try harness.device.processAlarm(layout: harness.alarmLayout, memory: harness.memory), true)
    XCTAssertFalse(harness.device.alarmBufferHeld)

    let notification = try harness.memory.readBytes(at: 0x6000, count: 16)
    XCTAssertEqual(le16(notification[0..<2]), 0x2000)
    XCTAssertEqual(le16(notification[8..<10]), 0)
    XCTAssertEqual(
      try harness.memory.readUInt32(at: harness.alarmLayout.usedRingAddress(0) + 4), 16)
  }

  func testInterruptedAlarmScatterRetriesTheSameHeldBuffer() throws {
    let harness = try RTCHarness()
    try harness.offer(request: rtcCommand(0x1004, length: 24) {
      for index in 0..<8 { $0[8 + index] = UInt8(200 >> (index * 8)) }
      $0[16] = 0
      $0[18] = 1
    }, responseCapacity: 8)
    harness.backend.readings[0] = 250
    XCTAssertTrue(harness.device.alarmFired(clockID: 0, generation: 1, backend: harness.backend))

    let failing = FailOnceWriteMemory(memory: harness.memory, failingAddress: 0x6000)
    XCTAssertThrowsError(try harness.offerAlarmBuffer(memory: failing))
    XCTAssertTrue(harness.device.alarmBufferHeld)
    XCTAssertTrue(harness.device.hasPendingAlarmNotification)
    XCTAssertEqual(try harness.memory.readUInt16(at: harness.alarmLayout.usedIndexAddress), 0)

    XCTAssertEqual(
      try harness.device.processAlarm(layout: harness.alarmLayout, memory: failing), true)
    XCTAssertFalse(harness.device.alarmBufferHeld)
    XCTAssertFalse(harness.device.hasPendingAlarmNotification)
    XCTAssertEqual(try harness.memory.readUInt16(at: harness.alarmLayout.usedIndexAddress), 1)
    let notification = try harness.memory.readBytes(at: 0x6000, count: 16)
    XCTAssertEqual(le16(notification[0..<2]), 0x2000)
    XCTAssertNil(try harness.device.processAlarm(layout: harness.alarmLayout, memory: harness.memory))
    XCTAssertEqual(try harness.memory.readUInt16(at: harness.alarmLayout.usedIndexAddress), 1)
  }

  func testInterruptedAlarmCompletionKeepsExpirationPendingUntilPublication() throws {
    let harness = try RTCHarness()
    try harness.offer(request: rtcCommand(0x1004, length: 24) {
      for index in 0..<8 { $0[8 + index] = UInt8(200 >> (index * 8)) }
      $0[16] = 0
      $0[18] = 1
    }, responseCapacity: 8)
    XCTAssertNil(try harness.offerAlarmBuffer())
    harness.backend.readings[0] = 250
    XCTAssertTrue(harness.device.alarmFired(clockID: 0, generation: 1, backend: harness.backend))

    let failing = FailOnceWriteMemory(
      memory: harness.memory, failingAddress: harness.alarmLayout.usedRingAddress(0))
    XCTAssertThrowsError(
      try harness.device.processAlarm(layout: harness.alarmLayout, memory: failing))
    XCTAssertTrue(harness.device.alarmBufferHeld)
    XCTAssertTrue(harness.device.hasPendingAlarmNotification)
    XCTAssertEqual(try harness.memory.readUInt16(at: harness.alarmLayout.usedIndexAddress), 0)

    XCTAssertEqual(
      try harness.device.processAlarm(layout: harness.alarmLayout, memory: failing), true)
    XCTAssertFalse(harness.device.alarmBufferHeld)
    XCTAssertFalse(harness.device.hasPendingAlarmNotification)
    XCTAssertEqual(try harness.memory.readUInt16(at: harness.alarmLayout.usedIndexAddress), 1)
  }

  func testInterruptedRequestCompletionRetriesCachedResponseWithoutRecommit() throws {
    let harness = try RTCHarness()
    let failing = FailOnceWriteMemory(
      memory: harness.memory, failingAddress: harness.layout.usedRingAddress(0))
    XCTAssertThrowsError(
      try harness.offer(request: rtcCommand(0x1004, length: 24) {
        for index in 0..<8 { $0[8 + index] = UInt8(200 >> (index * 8)) }
        $0[16] = 0
        $0[18] = 1
      }, responseCapacity: 8, memory: failing))
    XCTAssertEqual(harness.backend.alarms.count, 1)
    XCTAssertEqual(try harness.memory.readUInt16(at: harness.layout.usedIndexAddress), 0)

    XCTAssertEqual(
      try harness.device.processRequest(
        layout: harness.layout, memory: failing, backend: harness.backend), true)
    XCTAssertEqual(harness.backend.alarms.count, 1)
    XCTAssertEqual(try harness.response(8)[0], VirtioRTCStatus.ok.rawValue)
    XCTAssertEqual(try harness.memory.readUInt16(at: harness.layout.usedIndexAddress), 1)
  }

  func testReplacementDisableAndResetCancelStaleAlarmGenerations() throws {
    let harness = try RTCHarness()
    func setAlarm(_ time: UInt64) throws {
      try harness.offer(request: rtcCommand(0x1004, length: 24) {
        for index in 0..<8 { $0[8 + index] = UInt8(truncatingIfNeeded: time >> (index * 8)) }
        $0[16] = 0
        $0[18] = 1
      }, responseCapacity: 8)
    }

    try setAlarm(200)
    try harness.offer(request: rtcCommand(0x1005, length: 16) {
      $0[8] = 0
      $0[10] = 0
    }, responseCapacity: 8)
    harness.backend.answer = .disabled
    // Repeat the disable with the answer the operation requires; the first
    // incoherent host answer above must have failed in band without commit.
    try harness.offer(request: rtcCommand(0x1005, length: 16) {
      $0[8] = 0
      $0[10] = 0
    }, responseCapacity: 8)
    XCTAssertEqual(try harness.response(8)[0], VirtioRTCStatus.ok.rawValue)
    harness.backend.readings[0] = 250
    XCTAssertFalse(harness.device.alarmFired(clockID: 0, generation: 1, backend: harness.backend))
    XCTAssertFalse(harness.device.alarmFired(clockID: 0, generation: 2, backend: harness.backend))

    harness.backend.answer = .armed
    try setAlarm(200)
    XCTAssertTrue(harness.device.alarmFired(clockID: 0, generation: 3, backend: harness.backend))
    harness.device.reset()
    XCTAssertFalse(harness.device.alarmFired(clockID: 0, generation: 3, backend: harness.backend))
    XCTAssertFalse(harness.device.hasPendingAlarmNotification)
  }

  func testIncoherentHostAlarmAnswerCommitsNothing() throws {
    let harness = try RTCHarness()
    harness.backend.answer = .disabled
    try harness.offer(request: rtcCommand(0x1004, length: 24) {
      for index in 0..<8 { $0[8 + index] = UInt8(200 >> (index * 8)) }
      $0[16] = 0
      $0[18] = 1
    }, responseCapacity: 8)
    XCTAssertEqual(try harness.response(8)[0], VirtioRTCStatus.ioError.rawValue)
    harness.backend.readings[0] = 250
    XCTAssertFalse(harness.device.alarmFired(clockID: 0, generation: 1, backend: harness.backend))
  }
}

// MARK: Packed-ring service

private final class PackedRTCHarness {
  let memory = ByteMemory(size: 0x10000)
  let layout: PackedVirtqueueLayout
  let alarmLayout: PackedVirtqueueLayout
  let backend = RTCTimeBackend()
  var device: VirtioRTCDevice
  private var nextDescriptor = 0
  private var nextAlarmDescriptor = 0

  init() throws {
    guard let layout = PackedVirtqueueLayout(
      queueSize: 8, descriptorRing: 0x1000, driverArea: 0x2000, deviceArea: 0x3000)
    else { throw NSError(domain: "PackedRTCHarness", code: 1) }
    self.layout = layout
    guard let alarmLayout = PackedVirtqueueLayout(
      queueSize: 4, descriptorRing: 0x1800, driverArea: 0x2800, deviceArea: 0x3800)
    else { throw NSError(domain: "PackedRTCHarness", code: 1) }
    self.alarmLayout = alarmLayout
    let utc = try XCTUnwrap(VirtioRTCClock(kind: .utc, alarm: true, crossCounters: [.x86Tsc]))
    let monotonic = try XCTUnwrap(
      VirtioRTCClock(kind: .monotonic, alarm: false, crossCounters: []))
    device = try XCTUnwrap(VirtioRTCDevice(
      clocks: [utc, monotonic],
      commonFeatures: VirtioFeature.ringIndirectDescriptor | VirtioFeature.ringEventIndex
        | VirtioFeature.ringPacked))
    try device.writeStatus(VirtioDeviceStatus.acknowledge.rawValue)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue)
    try device.selectFeatures(
      VirtioFeature.version1 | VirtioRTCFeature.alarm | VirtioFeature.ringIndirectDescriptor
        | VirtioFeature.ringPacked)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue
        | VirtioDeviceStatus.featuresOK.rawValue)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue
        | VirtioDeviceStatus.featuresOK.rawValue | VirtioDeviceStatus.driverOK.rawValue)
  }

  private func descriptor(
    _ index: Int, address: UInt64, length: UInt32, id: UInt16, flags: UInt16, ring: UInt64? = nil
  ) throws {
    try memory.writeBytes(
      at: (ring ?? layout.descriptorRing) + UInt64(index) * 16,
      bytes: bytesLE64(address) + bytesLE32(length) + bytesLE16(id) + bytesLE16(flags))
  }

  /// Offer one two-descriptor request chain and service it once. Returns the
  /// index the chain started at, whose entry the used descriptor overwrites.
  @discardableResult
  func offer(
    request: [UInt8], responseCapacity: Int = 24, memory overrideMemory: (any VirtioMemory)? = nil
  ) throws -> (interrupt: Bool?, start: Int) {
    let start = nextDescriptor
    let available = VirtioPackedDescriptorFlag.available
    try memory.writeBytes(at: 0x4000, bytes: request)
    try descriptor(
      start, address: 0x4000, length: UInt32(request.count), id: 0,
      flags: available | VirtioPackedDescriptorFlag.next)
    try descriptor(
      start + 1, address: 0x5000, length: UInt32(responseCapacity), id: UInt16(start + 1),
      flags: available | VirtioPackedDescriptorFlag.write)
    nextDescriptor += 2
    let interrupt = try device.processRequestPacked(
      layout: layout, memory: overrideMemory ?? memory, backend: backend)
    return (interrupt, start)
  }

  @discardableResult
  func offerAlarmBuffer(
    capacity: Int = 16, memory overrideMemory: (any VirtioMemory)? = nil
  ) throws -> (interrupt: Bool?, start: Int) {
    let start = nextAlarmDescriptor
    try descriptor(
      start, address: 0x6000, length: UInt32(capacity), id: UInt16(start),
      flags: VirtioPackedDescriptorFlag.available | VirtioPackedDescriptorFlag.write,
      ring: alarmLayout.descriptorRing)
    nextAlarmDescriptor += 1
    let interrupt = try device.processAlarmPacked(
      layout: alarmLayout, memory: overrideMemory ?? memory)
    return (interrupt, start)
  }

  func response(_ count: Int) throws -> [UInt8] {
    try memory.readBytes(at: 0x5000, count: count)
  }
}

final class RTCPackedTests: XCTestCase {
  func testPackedClockReadPublishesExactResponseInOneUsedDescriptor() throws {
    let harness = try PackedRTCHarness()
    let offer = try harness.offer(
      request: rtcCommand(1, length: 16) { $0[8] = 0 }, responseCapacity: 16)
    XCTAssertEqual(offer.interrupt, true)
    let response = try harness.response(16)
    XCTAssertEqual(response[0], VirtioRTCStatus.ok.rawValue)
    XCTAssertEqual(le64(response[8..<16]), 100)

    // Exactly one used descriptor, at the chain's first ring entry, carrying
    // the last descriptor's buffer identifier and the exact written length.
    let used = harness.layout.descriptorAddress(offer.start)
    XCTAssertEqual(try harness.memory.readUInt32(at: used + 8), 16)
    XCTAssertEqual(try harness.memory.readUInt16(at: used + 12), UInt16(offer.start + 1))
    XCTAssertEqual(
      try harness.memory.readUInt16(at: used + 14),
      VirtioPackedDescriptorFlag.available | VirtioPackedDescriptorFlag.used
        | VirtioPackedDescriptorFlag.write)
    XCTAssertEqual(harness.device.packedRequestQueue.nextAvailableIndex, offer.start + 2)
  }

  func testPackedFailedPublicationRetriesTheCachedResponseExactly() throws {
    let harness = try PackedRTCHarness()
    // The first write into the response buffer fails. The retry must publish
    // the cached response of the first execution rather than ask the time
    // service again: exactly one alarm operation reaches the backend.
    let failing = FailOnceWriteMemory(memory: harness.memory, failingAddress: 0x5000)
    XCTAssertThrowsError(
      try harness.offer(
        request: rtcCommand(0x1004, length: 24) {
          for index in 0..<8 { $0[8 + index] = UInt8(200 >> (index * 8)) }
          $0[16] = 0
          $0[18] = 1
        }, responseCapacity: 16, memory: failing)
    )
    XCTAssertEqual(harness.backend.alarms.count, 1)

    let retry = try harness.device.processRequestPacked(
      layout: harness.layout, memory: failing, backend: harness.backend)
    XCTAssertEqual(retry, true)
    XCTAssertEqual(harness.backend.alarms.count, 1)
    XCTAssertEqual(try harness.response(16)[0], VirtioRTCStatus.ok.rawValue)
  }

  func testPackedAlarmExpirationUsesTheHeldBufferExactlyOnce() throws {
    let harness = try PackedRTCHarness()
    try harness.offer(request: rtcCommand(0x1004, length: 24) {
      for index in 0..<8 { $0[8 + index] = UInt8(200 >> (index * 8)) }
      $0[16] = 0
      $0[18] = 1
    }, responseCapacity: 8)
    XCTAssertEqual(harness.backend.alarms.count, 1)

    // The posted alarm buffer is held while no expiration is pending.
    let posted = try harness.offerAlarmBuffer()
    XCTAssertNil(posted.interrupt)
    XCTAssertTrue(harness.device.alarmBufferHeld)

    harness.backend.readings[0] = 250
    XCTAssertTrue(harness.device.alarmFired(
      clockID: 0, generation: harness.backend.alarms[0].generation, backend: harness.backend))
    let fired = try harness.device.processAlarmPacked(
      layout: harness.alarmLayout, memory: harness.memory)
    XCTAssertEqual(fired, true)
    XCTAssertFalse(harness.device.alarmBufferHeld)
    let notification = try harness.memory.readBytes(at: 0x6000, count: 16)
    XCTAssertEqual(le16(notification[0..<2]), 0x2000)
    XCTAssertEqual(le16(notification[8..<10]), 0)
    // The one used descriptor carries the exact 16-byte notification.
    let used = harness.alarmLayout.descriptorAddress(posted.start)
    XCTAssertEqual(try harness.memory.readUInt32(at: used + 8), 16)

    // No second expiration is pending: servicing again finds nothing new.
    XCTAssertNil(try harness.device.processAlarmPacked(
      layout: harness.alarmLayout, memory: harness.memory))
  }

  func testPackedRingModeMismatchIsCompositionMisuse() throws {
    let harness = try PackedRTCHarness()
    var device = harness.device
    let splitLayout = SplitVirtqueueLayout(
      queueSize: 4, descriptorTable: 0x1000, driverArea: 0x2000, deviceArea: 0x3000)
    XCTAssertThrowsError(
      try device.processRequest(
        layout: try XCTUnwrap(splitLayout), memory: harness.memory, backend: harness.backend)
    ) { error in
      XCTAssertEqual(error as? VirtioRTCDeviceError, .ringModeNotNegotiated)
    }
    XCTAssertThrowsError(
      try device.processAlarm(
        layout: try XCTUnwrap(splitLayout), memory: harness.memory)
    ) { error in
      XCTAssertEqual(error as? VirtioRTCDeviceError, .ringModeNotNegotiated)
    }
  }
}
