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
