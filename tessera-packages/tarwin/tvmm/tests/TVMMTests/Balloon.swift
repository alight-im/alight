import Testing

@testable import TVMM

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private final class BalloonPort: QueueTestRAM, BalloonHost {
  let ram = GuestAperture(base: 0, length: 16_384)

  override init() {
    super.init()
    bytes = Array(repeating: 0, count: 16_384)
  }
  var pinned = false
  var pinQueues: [Int] = []
  var resetCount = 0
  var master = false
  var applyReady = true
  var discardReady = true
  var applications: [(BalloonQueue, [UInt64])] = []
  var recordApplications = true
  var applicationCount = 0
  var discards: [[(UInt64, UInt64)]] = []
  var waiting: [(Int, Bool)] = []
  var line = false

  func pin(queue: Int, layout: SplitQueueLayout) -> Bool {
    pinQueues.append(queue)
    return true
  }
  func reset() -> Bool {
    resetCount += 1
    return true
  }
  func setBusMaster(_ enabled: Bool) -> Bool {
    master = enabled
    return true
  }
  func withPinnedPayload(_ spans: [Segment], _ body: () -> QueueTransfer) -> QueueTransfer {
    pinned = true
    defer { pinned = false }
    return body()
  }
  func readByte(_ address: UInt64) -> UInt8 {
    #expect(pinned)
    return bytes[Int(address)]
  }
  func applyBalloon(_ queue: BalloonQueue, pages: [UInt64]) -> Bool {
    #expect(pinned)
    guard applyReady else { return false }
    applicationCount += 1
    if recordApplications { applications.append((queue, pages)) }
    return true
  }
  func discardReported(_ extents: [Segment]) -> Bool {
    #expect(pinned)
    guard discardReady else { return false }
    discards.append(extents.map { ($0.address, $0.length) })
    return true
  }
  func schedule(queue: Int, waiting: Bool) {
    self.waiting.append((queue, waiting))
  }
  func inject(message: UInt64, data: UInt32) -> Bool { false }
  func setINTx(asserted: Bool) { line = asserted }
}

private func bytes32(_ values: [UInt32]) -> [UInt8] {
  var result: [UInt8] = []
  for value in values {
    for byte in 0..<4 { result.append(UInt8(truncatingIfNeeded: value >> (byte * 8))) }
  }
  return result
}

@Test func balloonInflateAndDeflateValidatePagesBeforeHostOwnership() {
  let host = BalloonPort()
  for command in [
    bytes32([]),
    bytes32([4]),
    bytes32([1, 1]),
    bytes32([1, 2, 3]) + [0],
  ] {
    #expect(!balloonPages(command, host.ram, .inflate) { _, _ in true })
  }
  var seen: [(BalloonQueue, [UInt64])] = []
  #expect(balloonPages(bytes32([1, 2]), host.ram, .inflate) { queue, pages in
    seen.append((queue, pages))
    return true
  })
  #expect(seen.count == 1)
  #expect(seen[0].0 == .inflate && seen[0].1 == [4096, 8192])
  #expect(!balloonPages(bytes32([1, 1]), host.ram, .inflate) { _, _ in true })
  #expect(!balloonPages(bytes32([1]), host.ram, .report) { _, _ in true })
}

@Test func balloonMemoryTransferRejectsDuplicatesAndWritablePayloads() {
  let host = BalloonPort()
  host.put(1024, 1, 4)  // PFN one in the first four command bytes.
  let readOnly = [Segment(address: 1024, length: 4, writable: false)]
  host.applyReady = false
  #expect(VirtioBalloon.memoryTransfer(segments: readOnly, queue: .inflate, host: host) == .waitForHost)
  #expect(host.applications.isEmpty)
  host.applyReady = true
  #expect(VirtioBalloon.memoryTransfer(segments: readOnly, queue: .deflate, host: host) == .complete(0))
  #expect(host.applications.count == 1)
  #expect(host.applications[0].0 == .deflate && host.applications[0].1 == [4096])

  #expect(
    VirtioBalloon.memoryTransfer(
      segments: [Segment(address: 1024, length: 4, writable: true)], queue: .inflate,
      host: host) == .invalid)
  host.put(1024, 1, 4)
  host.put(1028, 1, 4)
  #expect(
    VirtioBalloon.memoryTransfer(
      segments: [Segment(address: 1024, length: 8, writable: false)], queue: .inflate,
      host: host) == .invalid)
  #expect(host.applications.count == 1)
}

@Test func balloonFreePageReportingIsPinnedAlignedAndRetainedUnderBackpressure() throws {
  let host = BalloonPort()
  let extent = [Segment(address: 4096, length: 4096, writable: true)]
  host.discardReady = false
  #expect(VirtioBalloon.reportingTransfer(segments: extent, host: host) == .waitForHost)
  #expect(host.discards.isEmpty)
  host.discardReady = true
  #expect(VirtioBalloon.reportingTransfer(segments: extent, host: host) == .complete(0))
  try #require(host.discards.count == 1)
  try #require(host.discards[0].count == 1)
  #expect(host.discards[0][0].0 == 4096 && host.discards[0][0].1 == 4096)

  for malformed in [
    [Segment(address: 2048, length: 2048, writable: false)],
    [Segment(address: 2049, length: 4096, writable: true)],
    [Segment(address: 2048, length: 2048, writable: true)],
    [
      Segment(address: 4096, length: 8192, writable: true),
      Segment(address: 8192, length: 4096, writable: true),
    ],
  ] {
    #expect(VirtioBalloon.reportingTransfer(segments: malformed, host: host) == .invalid)
  }
  #expect(host.discards.count == 1)
}

@Test func virtioBalloonServicesInflateAndReportingQueuesWithoutSecondKick() throws {
  let host = BalloonPort()
  let device = try #require(VirtioBalloon(queueSize: 4, vectors: 8, host: host))
  let base: UInt64 = 0xc000_0000
  let bridge = try #require(VirtioPCIBridge(aperture: .init(base: base, length: 1 << 20)))
  try #require(bridge.install(device.function, slot: 0))
  func put(_ at: UInt64, _ width: Int, _ value: UInt64) -> Bool {
    bridge.write(address: base + at, width: width, value: value)
  }
  try #require(bridge.configWrite(offset: 16, width: 4, value: base))
  try #require(bridge.configWrite(offset: 4, width: 2, value: 6))
  try #require(put(20, 1, 1) && put(20, 1, 3))
  try #require(put(8, 4, 0) && put(12, 4, 0x25))
  try #require(put(8, 4, 1) && put(12, 4, 1))
  try #require(put(20, 1, 11))

  func configure(_ queue: UInt64, descriptor: UInt64, driver: UInt64, used: UInt64) throws {
    try #require(put(22, 2, queue))
    try #require(put(32, 8, descriptor) && put(40, 8, driver) && put(48, 8, used))
    try #require(put(28, 2, 1))
  }
  try configure(0, descriptor: 0, driver: 64, used: 128)
  try configure(4, descriptor: 192, driver: 256, used: 320)
  try #require(put(20, 1, 15))
  #expect(host.pinQueues == [0, 4])

  // Inflate PFN one. The first memory-service attempt is backpressured, so
  // the head is neither consumed nor partially applied.
  host.put(0, 1024, 8)
  host.put(8, 4, 4)
  host.put(12, 2, 0)
  host.put(1024, 1, 4)
  host.put(66, 1, 1)
  host.applyReady = false
  #expect(put(4096, 2, 0))
  #expect(host.waiting.count == 1)
  #expect(host.waiting[0].0 == 0 && host.waiting[0].1 && host.applications.isEmpty)
  #expect(host.load16Acquire(130) == 0)
  // The chain is still driver-owned until it completes. Even if the driver
  // rewrites both descriptors and command bytes, the memory-service retry is
  // the same ownership transfer the device first validated.
  host.put(0, 2048, 8)
  host.put(1024, 2, 4)
  host.applyReady = true
  #expect(device.resume(queue: 0))
  #expect(host.applications.count == 1)
  #expect(host.applications[0].0 == .inflate && host.applications[0].1 == [4096])
  #expect(host.load16Acquire(130) == 1 && vword(host.bytes, 136, 4) == 0)

  // Reporting queue four passes the exact writable extent to the memory
  // service and publishes no written payload length.
  host.put(192, 4096, 8)
  host.put(200, 4096, 4)
  host.put(204, 2, 2)
  host.put(258, 1, 1)
  #expect(put(4112, 2, 4))
  try #require(host.discards.count == 1)
  try #require(host.discards[0].count == 1)
  #expect(host.discards[0][0].0 == 4096 && host.discards[0][0].1 == 4096)
  #expect(host.load16Acquire(322) == 1 && vword(host.bytes, 328, 4) == 0)

  // A host target change publishes a configuration-change interrupt. Reading
  // ISR first clears the queue bit, then once more consumes the config bit.
  #expect(bridge.read(address: base + 64, width: 1) == 1 && !host.line)
  #expect(device.setTargetPages(7))
  #expect(host.line)
  #expect(device.function.read(256, 4) == 7)
  #expect(bridge.read(address: base + 64, width: 1) == 2 && !host.line)
}

@Test func virtioBalloonReportingQueueRequiresNegotiatedFeature() throws {
  let host = BalloonPort()
  let device = try #require(VirtioBalloon(queueSize: 4, vectors: 8, host: host))
  let base: UInt64 = 0xc000_0000
  let bridge = try #require(VirtioPCIBridge(aperture: .init(base: base, length: 1 << 20)))
  try #require(bridge.install(device.function, slot: 0))
  func put(_ at: UInt64, _ width: Int, _ value: UInt64) -> Bool {
    bridge.write(address: base + at, width: width, value: value)
  }
  try #require(bridge.configWrite(offset: 16, width: 4, value: base))
  try #require(bridge.configWrite(offset: 4, width: 2, value: 6))
  try #require(put(20, 1, 1) && put(20, 1, 3))
  // MUST_TELL_HOST and DEFLATE_ON_OOM, but not PAGE_REPORTING (bit five).
  try #require(put(8, 4, 0) && put(12, 4, 0x5))
  try #require(put(8, 4, 1) && put(12, 4, 1))
  try #require(put(20, 1, 11))
  try #require(put(22, 2, 4))
  try #require(put(32, 8, 192) && put(40, 8, 256) && put(48, 8, 320))
  #expect(!put(28, 2, 1))
  #expect(host.pinQueues.isEmpty)
}

@Test func virtioBalloonConfigurationHasAtomicActualAndTargetFields() throws {
  let host = BalloonPort()
  let device = try #require(VirtioBalloon(queueSize: 4, vectors: 8, host: host))
  #expect(device.setTargetPages(17))
  #expect(device.function.read(256, 4) == 17)
  #expect(device.function.read(260, 4) == 0)
  #expect(!device.function.write(260, 1, 7))
  #expect(device.function.write(260, 4, 9))
  #expect(device.function.read(256, 8) == 9 << 32 | 17)
  #expect(device.function.write(260, 4, UInt64(UInt32.max)))
}

private func timerNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

private func balloonScaleBatchesAreConstant(_ times: [UInt64], floor: UInt64) -> Bool {
  // Timing noise can only add time. Compare post-warm-up batch minima so a
  // shared-host scheduling burst does not masquerade as algorithmic growth.
  let samples = times.dropFirst()
  guard samples.count >= 4 else { return false }
  let half = samples.count / 2
  guard let early = samples.prefix(half).min(), let late = samples.suffix(half).min()
  else { return false }
  return late <= max(early * 2, floor)
}

/// §1.3/workspace scale rule: one bounded balloon command costs proportionally
/// to the pages it names and is independent of how many commands were already
/// processed. Noise-resistant batch minima therefore must not grow over the run.
@Test func balloonTransferCostDoesNotGrowWithProcessedCommands() {
  let host = BalloonPort()
  host.applyReady = true
  host.recordApplications = false
  host.put(1024, 1, 4)
  let segments = [Segment(address: 1024, length: 4, writable: false)]
  var times: [UInt64] = []
  var checksum: UInt64 = 0
  var start = timerNanoseconds()
  for iteration in 0..<6_000 {
    if VirtioBalloon.memoryTransfer(segments: segments, queue: .inflate, host: host)
      == .complete(0)
    {
      checksum &+= 1
    }
    if (iteration + 1) % 500 == 0 {
      let end = timerNanoseconds()
      times.append(end - start)
      start = end
    }
  }
  #expect(checksum == 6_000)
  print("balloon transfer batch times (ns per 500): \(times)")
  #expect(balloonScaleBatchesAreConstant(times, floor: 250_000))
}

/// A balloon whose driver has negotiated free-page reporting and enabled
/// the inflate queue and `reporting` as its reporting queue.
private func startBalloon(
  _ device: VirtioBalloon, base: UInt64, reporting: UInt64
) throws -> VirtioPCIBridge {
  let bridge = try #require(VirtioPCIBridge(aperture: .init(base: base, length: 1 << 20)))
  try #require(bridge.install(device.function, slot: 0))
  func put(_ at: UInt64, _ width: Int, _ value: UInt64) -> Bool {
    bridge.write(address: base + at, width: width, value: value)
  }
  try #require(bridge.configWrite(offset: 16, width: 4, value: base))
  try #require(bridge.configWrite(offset: 4, width: 2, value: 6))
  try #require(put(20, 1, 1) && put(20, 1, 3))
  try #require(put(8, 4, 0) && put(12, 4, 0x25))
  try #require(put(8, 4, 1) && put(12, 4, 1))
  try #require(put(20, 1, 11))
  try #require(put(22, 2, 0))
  try #require(put(32, 8, 0) && put(40, 8, 64) && put(48, 8, 128))
  try #require(put(28, 2, 1))
  try #require(put(22, 2, reporting))
  try #require(put(32, 8, 192) && put(40, 8, 256) && put(48, 8, 320))
  try #require(put(28, 2, 1))
  return bridge
}

/// The reporting queue is the driver's third queue when the driver numbers
/// the queues this configuration has (as Linux does), and then the fifth
/// is not a second one; reports on it reach the memory service (VM-053).
@Test func virtioBalloonTakesReportsOnTheQueueTheDriverNumbersThird() throws {
  let host = BalloonPort()
  let device = try #require(VirtioBalloon(queueSize: 4, vectors: 8, host: host))
  let base: UInt64 = 0xc000_0000
  let bridge = try startBalloon(device, base: base, reporting: 2)
  func put(_ at: UInt64, _ width: Int, _ value: UInt64) -> Bool {
    bridge.write(address: base + at, width: width, value: value)
  }
  #expect(host.pinQueues == [0, 2])
  // Neither the fifth queue nor the one between them can be enabled now.
  for other: UInt64 in [3, 4] {
    try #require(put(22, 2, other))
    try #require(put(32, 8, 384) && put(40, 8, 448) && put(48, 8, 512))
    #expect(!put(28, 2, 1))
  }
  try #require(put(20, 1, 15))

  host.put(192, 8192, 8)
  host.put(200, 4096, 4)
  host.put(204, 2, 2)
  host.put(258, 1, 1)
  // The queue's notification: its own offset in the notify region.
  try #require(put(22, 2, 2))
  let offset = UInt64(try #require(bridge.read(address: base + 30, width: 2)))
  #expect(put(4096 + offset * 4, 2, 2))
  try #require(host.discards.count == 1)
  #expect(host.discards[0].count == 1)
  #expect(host.discards[0][0].0 == 8192 && host.discards[0][0].1 == 4096)
  #expect(host.load16Acquire(322) == 1)
}

/// A stopped balloon's record puts a new device where the first stood
/// (§24.4): the same queues, the size asked and the size the driver said,
/// and a report the guest made before the record is served after it.
@Test func virtioBalloonStoppedStateRestoresQueuesAndSizes() throws {
  let host = BalloonPort()
  let device = try #require(VirtioBalloon(queueSize: 4, vectors: 8, host: host))
  let base: UInt64 = 0xc000_0000
  let bridge = try startBalloon(device, base: base, reporting: 2)
  func put(_ at: UInt64, _ width: Int, _ value: UInt64) -> Bool {
    bridge.write(address: base + at, width: width, value: value)
  }
  try #require(put(20, 1, 15))
  #expect(device.setTargetPages(3))
  // The driver says it holds two pages.
  try #require(put(260, 4, 2))
  // A report the memory service is not ready for stays on its queue.
  host.put(192, 8192, 8)
  host.put(200, 4096, 4)
  host.put(204, 2, 2)
  host.put(258, 1, 1)
  host.discardReady = false
  try #require(put(22, 2, 2))
  let offset = UInt64(try #require(bridge.read(address: base + 30, width: 2)))
  #expect(put(4096 + offset * 4, 2, 2))
  #expect(host.discards.isEmpty)
  let record = try #require(device.function.stoppedState())

  let restoredHost = BalloonPort()
  restoredHost.bytes = host.bytes
  let restored = try #require(VirtioBalloon(queueSize: 4, vectors: 8, host: restoredHost))
  try #require(restored.function.restoreStoppedState(record))
  #expect(restoredHost.pinQueues == [0, 2] && restoredHost.master)
  #expect(restored.targetPages == 3 && restored.actualPages == 2)
  #expect(restored.function.read(256, 4) == 3 && restored.function.read(260, 4) == 2)
  #expect(restored.resume(queue: 2))
  try #require(restoredHost.discards.count == 1)
  #expect(restoredHost.discards[0][0].0 == 8192 && restoredHost.discards[0][0].1 == 4096)
  #expect(restoredHost.load16Acquire(322) == 1)

  // A record cut short is refused, and so is one for a device a guest
  // has already started.
  let other = try #require(VirtioBalloon(queueSize: 4, vectors: 8, host: BalloonPort()))
  #expect(!other.function.restoreStoppedState(Array(record.dropLast())))
  #expect(!restored.function.restoreStoppedState(record))
}

/// What the host asks of the balloon is the host's: a driver that resets
/// the device, as a guest restarting does, finds the same size asked and
/// holds nothing.
@Test func virtioBalloonTargetOutlivesADriverReset() throws {
  let host = BalloonPort()
  let device = try #require(VirtioBalloon(queueSize: 4, vectors: 8, host: host))
  let base: UInt64 = 0xc000_0000
  let bridge = try startBalloon(device, base: base, reporting: 4)
  func put(_ at: UInt64, _ width: Int, _ value: UInt64) -> Bool {
    bridge.write(address: base + at, width: width, value: value)
  }
  try #require(put(20, 1, 15))
  #expect(device.setTargetPages(5))
  try #require(put(260, 4, 5))
  try #require(put(20, 1, 0))
  #expect(host.resetCount >= 1)
  #expect(device.function.read(256, 4) == 5 && device.function.read(260, 4) == 0)
  // The driver that comes next may number its queues the other way.
  _ = try #require(put(20, 1, 1) && put(20, 1, 3))
  try #require(put(8, 4, 0) && put(12, 4, 0x25))
  try #require(put(8, 4, 1) && put(12, 4, 1))
  try #require(put(20, 1, 11))
  try #require(put(22, 2, 2))
  try #require(put(32, 8, 192) && put(40, 8, 256) && put(48, 8, 320))
  #expect(put(28, 2, 1))
}

@Test func virtioBalloonQueueResetCancelsRetainedInflateAndPermitsReenable() throws {
  let host = BalloonPort()
  let device = try #require(VirtioBalloon(queueSize: 4, vectors: 8, host: host))
  let base: UInt64 = 0xc000_0000
  let bridge = try #require(VirtioPCIBridge(aperture: .init(base: base, length: 1 << 20)))
  try #require(bridge.install(device.function, slot: 0))
  func put(_ at: UInt64, _ width: Int, _ value: UInt64) -> Bool {
    bridge.write(address: base + at, width: width, value: value)
  }
  try #require(bridge.configWrite(offset: 16, width: 4, value: base))
  try #require(bridge.configWrite(offset: 4, width: 2, value: 6))
  try #require(put(20, 1, 1) && put(20, 1, 3))
  // The balloon low feature bits with VERSION_1 and VIRTIO_F_RING_RESET.
  try #require(put(8, 4, 0) && put(12, 4, 0x25))
  try #require(put(8, 4, 1) && put(12, 4, 0x101))
  try #require(put(20, 1, 11))
  try #require(put(22, 2, 0))
  try #require(put(32, 8, 0) && put(40, 8, 64) && put(48, 8, 128))
  try #require(put(28, 2, 1))
  try #require(put(20, 1, 15))
  #expect(host.pinQueues == [0])

  // Inflate PFN one. Memory-service backpressure retains the chain with
  // neither ring advanced nor any page applied.
  host.put(0, 1024, 8)
  host.put(8, 4, 4)
  host.put(12, 2, 0)
  host.put(1024, 1, 4)
  host.put(66, 1, 1)
  host.applyReady = false
  #expect(put(4096, 2, 0))
  #expect(host.waiting.count == 1 && host.applications.isEmpty)
  #expect(host.load16Acquire(130) == 0)

  // Resetting the queue completes synchronously, disables only that queue
  // and cancels the retained transfer. Memory-service readiness afterwards
  // cannot apply the old epoch's pages or publish used state.
  #expect(put(58, 2, 1))
  #expect(bridge.read(address: base + 28, width: 2) == 0)
  #expect(bridge.read(address: base + 58, width: 2) == 0)
  host.applyReady = true
  #expect(!device.resume(queue: 0))
  #expect(host.applications.isEmpty)
  #expect(host.load16Acquire(130) == 0)

  // The driver configures the new epoch as during initial discovery, posts
  // the inflate again and the first fresh kick applies it exactly once.
  try #require(put(24, 2, 4))
  try #require(put(32, 8, 0) && put(40, 8, 64) && put(48, 8, 128))
  try #require(put(28, 2, 1))
  #expect(host.pinQueues == [0, 0])
  #expect(put(4096, 2, 0))
  #expect(host.applications.count == 1)
  #expect(host.applications[0].0 == .inflate && host.applications[0].1 == [4096])
  #expect(host.load16Acquire(130) == 1 && vword(host.bytes, 136, 4) == 0)
}
