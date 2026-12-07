import Testing

@testable import TVMM

private final class PmemPort: QueueTestRAM, PersistentMemoryHost {
  let ram = GuestAperture(base: 0, length: 4096)
  let persistentMemory: GuestAperture
  var beginAllowed = true
  var completion: PmemFlushCompletion?
  var beginCalls = 0
  var finishCalls = 0
  var scheduleCalls = 0
  var pinCount = 0
  var resetCount = 0
  var master = false
  var pinned = false
  var line = false

  init(backing: GuestAperture = GuestAperture(base: 0x1_0000_0000, length: 8192)) {
    persistentMemory = backing
  }

  func pin(layout: SplitQueueLayout) -> Bool {
    pinCount += 1
    return true
  }
  func reset() -> Bool {
    resetCount += 1
    completion = nil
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
  func readByte(_ address: UInt64) -> UInt8 { bytes[Int(address)] }
  func writeByte(_ address: UInt64, _ value: UInt8) {
    #expect(pinned)
    bytes[Int(address)] = value
  }
  func beginFlush() -> Bool {
    guard beginAllowed else { return false }
    beginCalls += 1
    return true
  }
  func finishFlush() -> PmemFlushCompletion? {
    finishCalls += 1
    let result = completion
    completion = nil
    return result
  }
  func schedule() { scheduleCalls += 1 }
  func inject(message: UInt64, data: UInt32) -> Bool { false }
  func setINTx(asserted: Bool) { line = asserted }
}

private func flushRequest(_ type: UInt32 = 0) -> [UInt8] {
  [
    UInt8(type & 255), UInt8((type >> 8) & 255), UInt8((type >> 16) & 255),
    UInt8((type >> 24) & 255),
  ]
}

@Test func pmemConfigurationReportsExclusivePageAlignedBacking() throws {
  let host = PmemPort()
  let device = try #require(VirtioPmem(queueSize: 4, vectors: 2, pageSize: 4096, host: host))
  #expect(device.persistentMemory.base == 0x1_0000_0000 && device.persistentMemory.length == 8192)

  for backing in [
    GuestAperture(base: 0x1_0000_0001, length: 8192),
    GuestAperture(base: 0x1_0000_0000, length: 4097),
    GuestAperture(base: 0x1_0000_0000, length: 0),
    GuestAperture(base: 0xffff_ffff_ffff_f000, length: 8192),
    GuestAperture(base: 2048, length: 4096),  // overlaps ordinary RAM
  ] {
    #expect(VirtioPmem(queueSize: 4, vectors: 2, pageSize: 4096, host: PmemPort(backing: backing)) == nil)
  }

  let base: UInt64 = 0xc000_0000
  let bridge = try #require(VirtioPCIBridge(aperture: .init(base: base, length: 1 << 20)))
  try #require(bridge.install(device.function, slot: 0))
  #expect(bridge.configRead(offset: 0, width: 4) == 0x105b_1af4)
  #expect(bridge.configRead(offset: 8, width: 4) == 0x0580_0001)
  try #require(bridge.configWrite(offset: 16, width: 4, value: base))
  try #require(bridge.configWrite(offset: 4, width: 2, value: 2))

  // start and size are two immutable little-endian u64 values.
  #expect(bridge.read(address: base + 256, width: 8) == 0x1_0000_0000)
  #expect(bridge.read(address: base + 264, width: 8) == 8192)
  #expect(bridge.read(address: base + 260, width: 4) == 1)
  #expect(bridge.read(address: base + 268, width: 2) == 0)
  #expect(!bridge.write(address: base + 256, width: 4, value: 0))
  #expect(bridge.read(address: base + 272, width: 1) == nil)
}

@Test func pmemFlushTransferValidatesShapeBeforeStartingHostFlush() {
  let host = PmemPort()
  host.completion = .success
  for (index, byte) in flushRequest().enumerated() { host.bytes[100 + index] = byte }
  var active = false
  let valid = [
    Segment(address: 100, length: 4, writable: false),
    Segment(address: 200, length: 4, writable: true),
  ]
  #expect(VirtioPmem.transfer(segments: valid, host: host, flushActive: &active) == .complete(4))
  #expect(host.beginCalls == 1 && host.finishCalls == 1)
  #expect(Array(host.bytes[200..<204]) == [0, 0, 0, 0])

  host.completion = .failure
  #expect(VirtioPmem.transfer(segments: valid, host: host, flushActive: &active) == .complete(4))
  #expect(Array(host.bytes[200..<204]) == [255, 255, 255, 255])

  let malformed: [[Segment]] = [
    [Segment(address: 100, length: 3, writable: false), Segment(address: 200, length: 4, writable: true)],
    [Segment(address: 100, length: 5, writable: false), Segment(address: 200, length: 4, writable: true)],
    [Segment(address: 100, length: 4, writable: false), Segment(address: 200, length: 3, writable: true)],
    [Segment(address: 100, length: 4, writable: true), Segment(address: 200, length: 4, writable: false)],
    [Segment(address: .max, length: 2, writable: false), Segment(address: 200, length: 4, writable: true)],
  ]
  let calls = host.beginCalls
  for spans in malformed {
    #expect(VirtioPmem.transfer(segments: spans, host: host, flushActive: &active) == .invalid)
  }
  #expect(host.beginCalls == calls)
}

@Test func pmemUnknownTypeFailsWithoutConsumingBackingFlush() {
  let host = PmemPort()
  for (index, byte) in flushRequest(7).enumerated() { host.bytes[100 + index] = byte }
  let spans = [
    Segment(address: 100, length: 4, writable: false),
    Segment(address: 200, length: 8, writable: true),
  ]
  var active = false
  #expect(VirtioPmem.transfer(segments: spans, host: host, flushActive: &active) == .complete(4))
  #expect(Array(host.bytes[200..<204]) == [255, 255, 255, 255])
  #expect(Array(host.bytes[204..<208]) == [0, 0, 0, 0])
  #expect(host.beginCalls == 0 && host.finishCalls == 0 && !active)
}

@Test func pmemFlushIsAsynchronousAndRetainedAcrossDeviceLoopBackpressure() throws {
  let host = PmemPort()
  let device = try #require(VirtioPmem(queueSize: 4, vectors: 2, pageSize: 4096, host: host))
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

  // Descriptor zero is the four-byte readable flush request; descriptor one
  // is its four-byte writable response. One head is available.
  host.put(0, 1024, 8)
  host.put(8, 4, 4)
  host.put(12, 1, 2)
  host.put(14, 1, 2)
  host.put(16, 1040, 8)
  host.put(24, 4, 4)
  host.put(28, 2, 2)
  for (index, byte) in flushRequest().enumerated() { host.bytes[1024 + index] = byte }
  host.put(66, 1, 2)

  #expect(put(4096, 2, 0))
  #expect(host.beginCalls == 1 && host.finishCalls == 1)
  #expect(host.scheduleCalls == 1)
  #expect(host.load16Acquire(130) == 0 && vword(host.bytes, 1040, 4) == 0)

  // Completion readiness, not another guest kick, retries exactly the same
  // head and request bytes. The driver still owns the chain until the used
  // entry is published, so a racing overwrite cannot become a new request.
  for index in 1024..<1028 { host.bytes[index] = 0xff }
  host.completion = .success
  #expect(device.resume())
  #expect(host.beginCalls == 1 && host.finishCalls == 2)
  #expect(vword(host.bytes, 1040, 4) == 0)
  #expect(host.load16Acquire(130) == 1 && vword(host.bytes, 136, 4) == 4)
  #expect(host.line)
  #expect(bridge.read(address: base + 64, width: 1) == 1 && !host.line)
}

@Test func pmemBeginBackpressureDoesNotStartASecondFlush() {
  let host = PmemPort()
  host.beginAllowed = false
  for (index, byte) in flushRequest().enumerated() { host.bytes[100 + index] = byte }
  let spans = [
    Segment(address: 100, length: 4, writable: false),
    Segment(address: 200, length: 4, writable: true),
  ]
  var active = false
  #expect(VirtioPmem.transfer(segments: spans, host: host, flushActive: &active) == .waitForHost)
  #expect(host.beginCalls == 0 && host.finishCalls == 0 && !active)
  host.beginAllowed = true
  host.completion = .success
  #expect(VirtioPmem.transfer(segments: spans, host: host, flushActive: &active) == .complete(4))
  #expect(host.beginCalls == 1 && host.finishCalls == 1)
}

@Test func pmemStoppedStateRestoresAQuiescedQueueOnly() throws {
  func enable(_ device: VirtioPmem) throws -> VirtioPCIBridge {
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
    return bridge
  }

  let host = PmemPort()
  let device = try #require(VirtioPmem(queueSize: 4, vectors: 2, pageSize: 4096, host: host))
  _ = try enable(device)
  #expect(host.pinCount == 1)
  let state = try #require(device.function.stoppedState())

  let restoredHost = PmemPort()
  let restored = try #require(
    VirtioPmem(queueSize: 4, vectors: 2, pageSize: 4096, host: restoredHost))
  #expect(restored.function.restoreStoppedState(state))
  #expect(restoredHost.pinCount == 1)
  #expect(restoredHost.master)
  #expect(restored.function.stoppedState() == state)

  // A flush the backing has not completed is host operation state, not queue
  // state, so a machine in that condition has no complete stopped record yet.
  let activeHost = PmemPort()
  let activeDevice = try #require(
    VirtioPmem(queueSize: 4, vectors: 2, pageSize: 4096, host: activeHost))
  let base: UInt64 = 0xc000_0000
  let activeBridge = try enable(activeDevice)
  activeHost.put(0, 1024, 8)
  activeHost.put(8, 4, 4)
  activeHost.put(12, 1, 2)
  activeHost.put(14, 1, 2)
  activeHost.put(16, 1040, 8)
  activeHost.put(24, 4, 4)
  activeHost.put(28, 2, 2)
  for (index, byte) in flushRequest().enumerated() { activeHost.bytes[1024 + index] = byte }
  activeHost.put(66, 1, 2)
  #expect(activeHost.pinCount == 1)
  #expect(activeBridge.write(address: base + 4096, width: 2, value: 0))
  #expect(activeHost.beginCalls == 1)
  #expect(activeDevice.function.stoppedState() == nil)

  // Definite begin-flush backpressure leaves the exact request retained even
  // though no host flush generation exists. That pre-operation state is not a
  // quiesced queue either, so it is refused rather than silently dropped.
  let backpressureHost = PmemPort()
  backpressureHost.beginAllowed = false
  let backpressureDevice = try #require(
    VirtioPmem(queueSize: 4, vectors: 2, pageSize: 4096, host: backpressureHost))
  let backpressureBridge = try enable(backpressureDevice)
  backpressureHost.put(0, 1024, 8)
  backpressureHost.put(8, 4, 4)
  backpressureHost.put(12, 1, 2)
  backpressureHost.put(14, 1, 2)
  backpressureHost.put(16, 1040, 8)
  backpressureHost.put(24, 4, 4)
  backpressureHost.put(28, 2, 2)
  for (index, byte) in flushRequest().enumerated() { backpressureHost.bytes[1024 + index] = byte }
  backpressureHost.put(66, 1, 2)
  #expect(backpressureBridge.write(address: base + 4096, width: 2, value: 0))
  #expect(backpressureHost.beginCalls == 0 && backpressureHost.finishCalls == 0)
  #expect(backpressureDevice.function.stoppedState() == nil)
}
