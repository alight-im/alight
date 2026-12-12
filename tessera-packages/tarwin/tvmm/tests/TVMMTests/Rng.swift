import Testing

@testable import TVMM

private final class EntropyPort: QueueTestRAM, EntropyHost {
  let ram = GuestAperture(base: 0, length: 4096)
  var entropyBytes: [UInt8] = []
  var entropyRequests: [Int] = []
  var waiting: [Bool] = []
  var pinned = false
  var pinCount = 0
  var resetCount = 0
  var master = false
  var line = false

  func pin(layout: SplitQueueLayout) -> Bool {
    pinCount += 1
    return true
  }
  func reset() -> Bool {
    resetCount += 1
    waiting.removeAll()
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
  func writeByte(_ address: UInt64, _ value: UInt8) {
    #expect(pinned)
    bytes[Int(address)] = value
  }
  func entropy(_ capacity: Int) -> [UInt8] {
    entropyRequests.append(capacity)
    let result = Array(entropyBytes.prefix(capacity))
    entropyBytes.removeFirst(result.count)
    return result
  }
  func schedule(waitingForEntropy: Bool) {
    waiting.append(waitingForEntropy)
  }
  func inject(message: UInt64, data: UInt32) -> Bool { false }
  func setINTx(asserted: Bool) { line = asserted }
}

@Test func rngRejectsWritableChainViolationsBeforeTouchingHostEntropy() {
  let host = EntropyPort()
  host.entropyBytes = [1, 2, 3]
  for spans in [
    [Segment(address: 0, length: 1, writable: false)],
    [Segment(address: 0, length: DeviceIoLimit.bytes + 1, writable: true)],
    [Segment(address: .max, length: 2, writable: true)],
  ] {
    #expect(VirtioRNG.transfer(segments: spans, quota: 8, host: host) == .invalid)
  }
  // A legal zero-length buffer is consumed without asking the entropy service.
  #expect(
    VirtioRNG.transfer(
      segments: [Segment(address: 0, length: 0, writable: true)], quota: 8, host: host)
      == .complete(0))
  #expect(host.entropyRequests.isEmpty && host.entropyBytes == [1, 2, 3])
}

@Test func rngScatterIsBoundedByQuotaAndNeverRecyclesEntropy() {
  let host = EntropyPort()
  host.entropyBytes = [9, 8, 7, 6]
  let spans = [
    Segment(address: 100, length: 2, writable: true),
    Segment(address: 200, length: 2, writable: true),
  ]
  #expect(VirtioRNG.transfer(segments: spans, quota: 3, host: host) == .complete(3))
  #expect(host.entropyRequests == [3])
  #expect(host.bytes[100...101] == [9, 8] && host.bytes[200] == 7 && host.bytes[201] == 0)
  #expect(host.entropyBytes == [6])
  #expect(VirtioRNG.transfer(segments: spans, quota: 1, host: host) == .complete(1))
  #expect(host.bytes[100] == 6 && host.entropyBytes.isEmpty)
  #expect(VirtioRNG.transfer(segments: spans, quota: 4, host: host) == .waitForHost)
}

@Test func virtioRngRetainsPostedBuffersUntilEntropyIsReady() throws {
  let host = EntropyPort()
  let device = try #require(VirtioRNG(queueSize: 4, vectors: 2, quota: 8, host: host))
  let base: UInt64 = 0xc000_0000
  let bridge = try #require(VirtioPCIBridge(aperture: .init(base: base, length: 1 << 20)))
  try #require(bridge.install(device.function, slot: 0))
  func put(_ at: UInt64, _ width: Int, _ value: UInt64) -> Bool {
    bridge.write(address: base + at, width: width, value: value)
  }
  try #require(bridge.configWrite(offset: 16, width: 4, value: base))
  try #require(bridge.configWrite(offset: 4, width: 2, value: 6))
  try #require(put(20, 1, 1) && put(20, 1, 3) && put(8, 4, 1) && put(12, 4, 1))
  try #require(put(20, 1, 11))
  try #require(put(22, 2, 0) && put(32, 8, 0) && put(40, 8, 64) && put(48, 8, 128))
  try #require(put(28, 2, 1) && put(20, 1, 15))
  #expect(host.pinCount == 1)

  // One four-byte device-writable descriptor at guest byte 1024, one available head.
  host.put(0, 1024, 8)
  host.put(8, 4, 4)
  host.put(12, 2, 2)
  host.put(66, 1, 2)
  #expect(put(4096, 2, 0))
  #expect(host.entropyRequests == [4])
  #expect(host.waiting == [true])
  #expect(host.load16Acquire(130) == 0 && host.bytes[1024...1027] == [0, 0, 0, 0])

  // Availability of host entropy, not a second guest kick, retries the same head.
  host.entropyBytes = [0xde, 0xad, 0xbe, 0xef]
  #expect(device.resume())
  #expect(host.entropyRequests == [4, 4])
  #expect(host.bytes[1024...1027] == [0xde, 0xad, 0xbe, 0xef])
  #expect(host.load16Acquire(130) == 1 && vword(host.bytes, 136, 4) == 4)
  #expect(host.line)
  #expect(bridge.read(address: base + 64, width: 1) == 1 && !host.line)
}

/// VIRTIO_F_RING_RESET cancellation is visible at the device boundary: the
/// retained pre-entropy head is dropped with the old queue epoch, entropy is
/// not consumed while the queue is disabled, and a freshly re-enabled queue
/// starts both ring positions at zero.
@Test func virtioRngQueueResetCancelsRetainedChainAndReenablesFreshQueue() throws {
  let host = EntropyPort()
  let device = try #require(VirtioRNG(queueSize: 4, vectors: 2, quota: 8, host: host))
  let base: UInt64 = 0xc000_0000
  let bridge = try #require(VirtioPCIBridge(aperture: .init(base: base, length: 1 << 20)))
  try #require(bridge.install(device.function, slot: 0))
  func put(_ at: UInt64, _ width: Int, _ value: UInt64) -> Bool {
    bridge.write(address: base + at, width: width, value: value)
  }
  try #require(bridge.configWrite(offset: 16, width: 4, value: base))
  try #require(bridge.configWrite(offset: 4, width: 2, value: 6))
  try #require(put(20, 1, 1) && put(20, 1, 3))
  try #require(put(8, 4, 1) && put(12, 4, 0x101))  // VERSION_1 and RING_RESET
  try #require(put(20, 1, 11))
  try #require(put(22, 2, 0) && put(32, 8, 0) && put(40, 8, 64) && put(48, 8, 128))
  try #require(put(28, 2, 1) && put(20, 1, 15))
  #expect(host.pinCount == 1)

  // A posted four-byte buffer waits because the entropy service is empty.
  host.put(0, 1024, 8)
  host.put(8, 4, 4)
  host.put(12, 2, 2)
  host.put(66, 1, 2)
  #expect(put(4096, 2, 0))
  #expect(host.entropyRequests == [4])
  #expect(host.waiting == [true])
  #expect(host.load16Acquire(130) == 0)

  // Resetting the queue completes synchronously, disables only that queue and
  // cancels the retained chain without consuming entropy or publishing used
  // state. Later entropy readiness cannot make the old epoch complete.
  #expect(put(58, 2, 1))
  #expect(bridge.read(address: base + 28, width: 2) == 0)
  #expect(bridge.read(address: base + 58, width: 2) == 0)
  host.entropyBytes = [0xde, 0xad, 0xbe, 0xef]
  #expect(!device.resume())
  #expect(host.entropyRequests == [4])
  #expect(host.entropyBytes == [0xde, 0xad, 0xbe, 0xef])
  #expect(host.load16Acquire(130) == 0)

  // The driver may reuse the same memory for the new epoch, but it must
  // configure the queue as during initial discovery because reset returned
  // those fields to their defaults. Pinning happens again, indices are the
  // default zeroes, and the first fresh kick fills the reposted buffer once.
  #expect(put(24, 2, 4) && put(32, 8, 0) && put(40, 8, 64) && put(48, 8, 128))
  #expect(put(28, 2, 1))
  #expect(host.pinCount == 2)
  #expect(put(4096, 2, 0))
  #expect(host.entropyRequests == [4, 4])
  #expect(host.bytes[1024...1027] == [0xde, 0xad, 0xbe, 0xef])
  #expect(host.load16Acquire(130) == 1 && vword(host.bytes, 136, 4) == 4)
}

/// A driver's start of the entropy function at `base` with its queue at
/// guest bytes 0 (descriptors), 64 (driver area) and 128 (device area).
private func startRng(_ device: VirtioRNG, base: UInt64) throws -> VirtioPCIBridge {
  let bridge = try #require(VirtioPCIBridge(aperture: .init(base: base, length: 1 << 20)))
  try #require(bridge.install(device.function, slot: 0))
  func put(_ at: UInt64, _ width: Int, _ value: UInt64) -> Bool {
    bridge.write(address: base + at, width: width, value: value)
  }
  try #require(bridge.configWrite(offset: 16, width: 4, value: base))
  try #require(bridge.configWrite(offset: 4, width: 2, value: 6))
  try #require(put(20, 1, 1) && put(20, 1, 3) && put(8, 4, 1) && put(12, 4, 1))
  try #require(put(20, 1, 11))
  try #require(put(22, 2, 0) && put(32, 8, 0) && put(40, 8, 64) && put(48, 8, 128))
  try #require(put(28, 2, 1) && put(20, 1, 15))
  return bridge
}

/// §24.4: a stopped entropy device carries where its queue stands, so a
/// request the guest made before the snapshot is answered after it, once,
/// and requests answered before it are not answered again.
@Test func virtioRngStoppedStateCarriesItsQueueToAFreshFunction() throws {
  let host = EntropyPort()
  let device = try #require(VirtioRNG(queueSize: 4, vectors: 2, quota: 8, host: host))
  let base: UInt64 = 0xc000_0000
  let bridge = try startRng(device, base: base)

  // Two requests of four bytes, at guest bytes 1024 and 1028; entropy for
  // the first only.
  for index in UInt64(0)..<2 {
    host.put(index * 16, 1024 + index * 4, 8)
    host.put(index * 16 + 8, 4, 4)
    host.put(index * 16 + 12, 2, 2)
    host.put(68 + index * 2, index, 2)
  }
  host.put(66, 2, 2)
  host.entropyBytes = [1, 2, 3, 4]
  #expect(bridge.write(address: base + 4096, width: 2, value: 0))
  #expect(host.load16Acquire(130) == 1)
  #expect(host.bytes[1024...1031] == [1, 2, 3, 4, 0, 0, 0, 0])
  // The second chain is still driver-owned while it waits for entropy. The
  // stopped state therefore carries the chain decoded before backpressure,
  // not whatever the driver writes over its descriptor meanwhile.
  host.put(16, 2048, 8)
  let record = try #require(device.function.stoppedState())

  let restoredHost = EntropyPort()
  restoredHost.bytes = host.bytes
  restoredHost.entropyBytes = [9, 8, 7, 6, 5]
  let restored = try #require(VirtioRNG(queueSize: 4, vectors: 2, quota: 8, host: restoredHost))
  try #require(restored.function.restoreStoppedState(record))
  #expect(restored.function.stoppedState() == record)
  #expect(restoredHost.pinCount == 1 && restoredHost.master)
  // The restore asks for a turn; the turn fills the request left waiting.
  #expect(restoredHost.waiting == [false])
  #expect(restored.resume())
  #expect(restoredHost.load16Acquire(130) == 2)
  #expect(restoredHost.bytes[1024...1031] == [1, 2, 3, 4, 9, 8, 7, 6])
  #expect(restoredHost.entropyBytes == [5])

  // A record cut short is refused, and so is one for a function a guest
  // has already started.
  let other = try #require(
    VirtioRNG(queueSize: 4, vectors: 2, quota: 8, host: EntropyPort()))
  #expect(!other.function.restoreStoppedState(Array(record.dropLast())))
  #expect(!restored.function.restoreStoppedState(record))
}

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// §1.3/workspace scale rule for §24.3 virtio-rng: a request costs the
/// same however many the device has served.
@Test func virtioRngRequestCostDoesNotGrowWithRequestsServed() throws {
  func now() -> UInt64 {
    var time = timespec()
    clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
    return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
  }
  let host = EntropyPort()
  let device = try #require(VirtioRNG(queueSize: 4, vectors: 2, quota: 8, host: host))
  let base: UInt64 = 0xc000_0000
  let bridge = try startRng(device, base: base)
  host.put(0, 1024, 8)
  host.put(8, 8, 4)
  host.put(12, 2, 2)
  var times: [UInt64] = []
  var start = now()
  var served = 0
  for request in 0..<60_000 {
    host.entropyBytes = [UInt8](repeating: UInt8(truncatingIfNeeded: request), count: 8)
    host.entropyRequests.removeAll(keepingCapacity: true)
    host.put(68 + UInt64(request % 4) * 2, 0, 2)
    host.put(66, UInt64((request + 1) & 0xffff), 2)
    if bridge.write(address: base + 4096, width: 2, value: 0),
      host.bytes[1031] == UInt8(truncatingIfNeeded: request)
    {
      served += 1
    }
    if (request + 1) % 5000 == 0 {
      let end = now()
      times.append(end - start)
      start = end
    }
  }
  #expect(served == 60_000)
  #expect(host.load16Acquire(130) == UInt16(truncatingIfNeeded: 60_000))
  print("virtio-rng request batch times (ns per 5000): \(times)")
  let samples = times.dropFirst()
  let half = samples.count / 2
  let early = samples.prefix(half).min() ?? 0
  let late = samples.suffix(half).min() ?? .max
  #expect(late <= max(early * 2, 2_000_000))
}
