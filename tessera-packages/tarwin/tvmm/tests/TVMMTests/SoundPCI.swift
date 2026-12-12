import Testing

@testable import TVMM

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private final class SoundPort: QueueTestRAM, SoundHost {
  let ram = GuestAperture(base: 0, length: 16_384)

  override init() {
    super.init()
    bytes = Array(repeating: 0, count: 16_384)
  }

  var audioGranted = true
  var pinned = false
  var pinCount = 0
  var transitionResult = true
  var transitions: [(UInt64, UInt64, UInt64, UInt64, UInt64)] = []
  var outputAnswer: SoundIoAnswer = .completed
  var recordOutput = true
  var outputBytes: [[UInt8]] = []
  var outputCalls = 0
  var inputAnswer: SoundInputAnswer = .wait
  var inputCalls = 0
  var inputStreams: [UInt64] = []
  var waiting: [(Int, Bool)] = []
  var line = false

  func pin(queue: Int, layout: SplitQueueLayout) -> Bool { true }
  func reset() -> Bool {
    waiting.removeAll()
    return true
  }
  func setBusMaster(_ enabled: Bool) -> Bool { true }
  func withPinnedPayload(_ spans: [Segment], _ body: () -> QueueTransfer) -> QueueTransfer {
    pinCount += 1
    pinned = true
    defer { pinned = false }
    return body()
  }
  func readByte(_ address: UInt64) -> UInt8 {
    #expect(pinned)
    return bytes[Int(address)]
  }
  func writeByte(_ address: UInt64, _ value: UInt8) {
    #expect(pinned)
    bytes[Int(address)] = value
  }
  func transition(
    stream: UInt64, operation: UInt64, bufferBytes: UInt64, periodBytes: UInt64, channels: UInt64
  ) -> Bool {
    transitions.append((stream, operation, bufferBytes, periodBytes, channels))
    return transitionResult
  }
  func consumeOutput(stream: UInt64, bytes: [UInt8]) -> SoundIoAnswer {
    outputCalls += 1
    guard outputAnswer == .completed else { return outputAnswer }
    if recordOutput { outputBytes.append(bytes) }
    return .completed
  }
  func produceInput(stream: UInt64, count: Int) -> SoundInputAnswer {
    inputCalls += 1
    inputStreams.append(stream)
    return inputAnswer
  }
  func schedule(queue: Int, waitingForAudio: Bool) { waiting.append((queue, waitingForAudio)) }
  func inject(message: UInt64, data: UInt32) -> Bool { false }
  func setINTx(asserted: Bool) { line = asserted }
}

private func soundStreams() -> [PcmStream] {
  [PcmStream(id: 0, maxBuffer: 4096, input: false), PcmStream(id: 1, maxBuffer: 4096, input: true)]
}

private func putBytes(_ host: SoundPort, _ at: Int, _ contents: [UInt8]) {
  for (index, byte) in contents.enumerated() { host.bytes[at + index] = byte }
}

private func le32(_ value: UInt64) -> [UInt8] {
  [
    UInt8(value & 255), UInt8((value >> 8) & 255), UInt8((value >> 16) & 255),
    UInt8((value >> 24) & 255),
  ]
}

private func soundRequest(_ operation: UInt64, stream: UInt64 = 0, tail: [UInt8] = []) -> [UInt8] {
  le32(operation) + le32(stream) + tail
}

private func soundStatus(_ bytes: [UInt8], _ at: Int) -> UInt64 {
  vword(bytes, at, 4)
}

private func setParamsRequest(
  stream: UInt64 = 0, buffer: UInt64 = 1024, period: UInt64 = 256, channels: UInt8 = 2,
  format: UInt8 = 5, rate: UInt8 = 7, padding: UInt8 = 0
) -> [UInt8] {
  soundRequest(0x0101, stream: stream, tail: le32(buffer) + le32(period) + le32(0) + [
    channels, format, rate, padding,
  ])
}

private func prepareOutput(_ host: SoundPort, _ streams: inout [PcmStream]) {
  var request = setParamsRequest()
  putBytes(host, 100, request)
  #expect(
    VirtioSound.transfer(
      queue: 0,
      segments: [Segment(address: 100, length: 24, writable: false),
        Segment(address: 200, length: 4, writable: true)],
      streams: &streams, host: host) == .complete(4))
  request = soundRequest(0x0102)
  putBytes(host, 100, request)
  #expect(
    VirtioSound.transfer(
      queue: 0,
      segments: [Segment(address: 100, length: 8, writable: false),
        Segment(address: 200, length: 4, writable: true)],
      streams: &streams, host: host) == .complete(4))
}

@Test func virtioSoundPublishesStreamCountAndRejectsBadProfiles() throws {
  let host = SoundPort()
  let device = try #require(VirtioSound(queueSize: 4, vectors: 6, streams: soundStreams(), host: host))
  #expect(device.streamCount == 2)
  #expect(device.function.read(256, 4) == 0)
  #expect(device.function.read(260, 4) == 2)
  #expect(device.function.read(264, 4) == 0)
  #expect(device.function.read(268, 4) == 0)
  #expect(!device.function.write(256, 4, 1))
  #expect(VirtioSound(queueSize: 4, vectors: 6, streams: [], host: host) == nil)
  #expect(
    VirtioSound(
      queueSize: 4, vectors: 6,
      streams: [PcmStream(id: 0, maxBuffer: DeviceIoLimit.bytes + 1, input: false)], host: host)
      == nil)
  #expect(
    VirtioSound(
      queueSize: 4, vectors: 6,
      streams: [PcmStream(id: 1, maxBuffer: 4096, input: false)], host: host) == nil)
}

@Test func virtioSoundPcmInfoUsesExactQueryShapeAndStreamDescription() {
  let host = SoundPort()
  var streams = soundStreams()
  var request = le32(0x0100) + le32(0) + le32(2) + le32(32)
  putBytes(host, 100, request)
  let segments = [
    Segment(address: 100, length: 16, writable: false),
    Segment(address: 190, length: 0, writable: false),
    Segment(address: 200, length: 68, writable: true),
  ]
  #expect(VirtioSound.transfer(queue: 0, segments: segments, streams: &streams, host: host) == .complete(68))
  #expect(soundStatus(host.bytes, 200) == 0x8000)
  #expect(vword(host.bytes, 204, 4) == 1 && vword(host.bytes, 208, 4) == 0)
  #expect(vword(host.bytes, 212, 8) == 1 << 5 && vword(host.bytes, 220, 8) == 1 << 7)
  #expect(host.bytes[228] == 0 && host.bytes[229] == 1 && host.bytes[230] == 2)
  #expect(host.bytes[260] == 1 && host.bytes[261] == 1 && host.bytes[262] == 2)
  #expect(host.bytes[231...235].allSatisfy { $0 == 0 })

  request = le32(0x0100) + le32(1) + le32(2) + le32(32)
  putBytes(host, 100, request)
  #expect(VirtioSound.transfer(queue: 0, segments: segments, streams: &streams, host: host) == .complete(4))
  #expect(soundStatus(host.bytes, 200) == 0x8001)
  request = le32(0x0100) + le32(0) + le32(1) + le32(31)
  putBytes(host, 100, request)
  #expect(VirtioSound.transfer(queue: 0, segments: segments, streams: &streams, host: host) == .complete(4))
  #expect(soundStatus(host.bytes, 200) == 0x8001)

  // A zero-count jack or channel-map query is the only valid query for a
  // profile whose configuration advertises zero of those items.
  request = le32(1) + le32(0) + le32(0) + le32(0)
  putBytes(host, 100, request)
  #expect(VirtioSound.transfer(queue: 0, segments: segments, streams: &streams, host: host) == .complete(4))
  #expect(soundStatus(host.bytes, 200) == 0x8000)
}

@Test func virtioSoundControlLifecycleIsAtomicAcrossHostFailure() {
  let host = SoundPort()
  var streams = soundStreams()
  let segments = [
    Segment(address: 100, length: 24, writable: false),
    Segment(address: 200, length: 4, writable: true),
  ]
  putBytes(host, 100, setParamsRequest())
  host.transitionResult = false
  #expect(VirtioSound.transfer(queue: 0, segments: segments, streams: &streams, host: host) == .complete(4))
  #expect(soundStatus(host.bytes, 200) == 0x8003)
  #expect(streams[0].state == .idle && streams[0].buffer == 0)

  host.transitionResult = true
  #expect(VirtioSound.transfer(queue: 0, segments: segments, streams: &streams, host: host) == .complete(4))
  #expect(soundStatus(host.bytes, 200) == 0x8000)
  #expect(streams[0].state == .configured && streams[0].buffer == 1024 && streams[0].period == 256)
  #expect(host.transitions.last?.0 == 0 && host.transitions.last?.1 == 0x0101)
  #expect(host.transitions.last?.2 == 1024 && host.transitions.last?.3 == 256)
  #expect(host.transitions.last?.4 == 2)

  // SET_PARAMS is a valid transition from PREPARE when no I/O message is pending.
  putBytes(host, 100, soundRequest(0x0102))
  #expect(
    VirtioSound.transfer(
      queue: 0,
      segments: [Segment(address: 100, length: 8, writable: false), segments[1]],
      streams: &streams, host: host) == .complete(4))
  #expect(streams[0].state == .prepared)
  putBytes(host, 100, setParamsRequest(buffer: 2048, period: 512))
  #expect(VirtioSound.transfer(queue: 0, segments: segments, streams: &streams, host: host) == .complete(4))
  #expect(soundStatus(host.bytes, 200) == 0x8000)
  #expect(streams[0].state == .configured && streams[0].buffer == 2048 && streams[0].period == 512)

  for operation in [UInt64(0x0102), 0x0104, 0x0105] {
    let request = soundRequest(operation)
    putBytes(host, 100, request)
    #expect(
      VirtioSound.transfer(
        queue: 0,
        segments: [Segment(address: 100, length: 8, writable: false), segments[1]],
        streams: &streams, host: host) == .complete(4))
    #expect(soundStatus(host.bytes, 200) == 0x8000)
  }
  #expect(streams[0].state == .stopped)

  // STOP admits only START or RELEASE: neither reparameterization nor a
  // direct PREPARE may bypass RELEASE.
  putBytes(host, 100, setParamsRequest())
  #expect(VirtioSound.transfer(queue: 0, segments: segments, streams: &streams, host: host) == .complete(4))
  #expect(soundStatus(host.bytes, 200) == 0x8001)
  putBytes(host, 100, soundRequest(0x0102))
  #expect(
    VirtioSound.transfer(
      queue: 0,
      segments: [Segment(address: 100, length: 8, writable: false), segments[1]],
      streams: &streams, host: host) == .complete(4))
  #expect(soundStatus(host.bytes, 200) == 0x8001)
  #expect(streams[0].state == .stopped)

  putBytes(host, 100, soundRequest(0x0103))
  #expect(
    VirtioSound.transfer(
      queue: 0,
      segments: [Segment(address: 100, length: 8, writable: false), segments[1]],
      streams: &streams, host: host) == .complete(4))
  #expect(soundStatus(host.bytes, 200) == 0x8000)
  #expect(streams[0].state == .configured)

  putBytes(host, 100, setParamsRequest(padding: 1))
  #expect(
    VirtioSound.transfer(queue: 0, segments: segments, streams: &streams, host: host) == .complete(4))
  #expect(soundStatus(host.bytes, 200) == 0x8002)
  putBytes(host, 100, soundRequest(0x0102, stream: 9))
  #expect(
    VirtioSound.transfer(
      queue: 0,
      segments: [Segment(address: 100, length: 8, writable: false), segments[1]],
      streams: &streams, host: host) == .complete(4))
  #expect(soundStatus(host.bytes, 200) == 0x8001)
  putBytes(host, 100, soundRequest(0x0300))
  #expect(soundStatus(host.bytes, 200) == 0x8001)
  #expect(
    VirtioSound.transfer(
      queue: 0,
      segments: [Segment(address: 100, length: 8, writable: false), segments[1]],
      streams: &streams, host: host) == .complete(4))
  #expect(soundStatus(host.bytes, 200) == 0x8002)
}

@Test func virtioSoundOutputConsumesWholeFramesOnlyAfterAtomicHostAcceptance() {
  let host = SoundPort()
  var streams = soundStreams()
  prepareOutput(host, &streams)
  let frameCount = 256
  var request = le32(0) + (0..<frameCount).map { UInt8($0 & 255) }
  putBytes(host, 300, request)
  let segments = [
    Segment(address: 300, length: UInt64(request.count), writable: false),
    Segment(address: 700, length: 8, writable: true),
  ]
  for index in 0..<8 { host.bytes[700 + index] = 0xff }

  host.outputAnswer = .wait
  #expect(VirtioSound.transfer(queue: 2, segments: segments, streams: &streams, host: host) == .waitForHost)
  #expect(host.outputCalls == 1 && host.outputBytes.isEmpty && streams[0].pending == 0)
  #expect(host.bytes[700] == 0xff)

  host.outputAnswer = .completed
  #expect(VirtioSound.transfer(queue: 2, segments: segments, streams: &streams, host: host) == .complete(8))
  #expect(host.outputBytes.count == 1 && host.outputBytes[0].count == frameCount)
  #expect(host.outputBytes[0] == Array(request.dropFirst(4)))
  #expect(soundStatus(host.bytes, 700) == 0x8000 && vword(host.bytes, 704, 4) == 0)
  #expect(streams[0].pending == 0)

  // A non-frame-aligned or wrong-direction message is completed with IO_ERR;
  // it neither reaches the host nor breaks the queue transport.
  request = le32(1) + [1, 2, 3, 4]
  putBytes(host, 300, request)
  let wrongDirection = [
    Segment(address: 300, length: 8, writable: false), segments[1],
  ]
  #expect(VirtioSound.transfer(queue: 2, segments: wrongDirection, streams: &streams, host: host) == .complete(8))
  #expect(soundStatus(host.bytes, 700) == 0x8003)
  #expect(host.outputCalls == 2)

  let badShape = [
    Segment(address: 300, length: 8, writable: false),
    Segment(address: 700, length: 9, writable: true),
  ]
  #expect(VirtioSound.transfer(queue: 2, segments: badShape, streams: &streams, host: host) == .invalid)
}

@Test func virtioSoundInputFillsThePostedBufferAndSupportsFinalShortFrames() {
  let host = SoundPort()
  var streams = soundStreams()
  // Configure and prepare the input stream.
  var request = setParamsRequest(stream: 1)
  putBytes(host, 100, request)
  var control = [
    Segment(address: 100, length: 24, writable: false),
    Segment(address: 200, length: 4, writable: true),
  ]
  #expect(VirtioSound.transfer(queue: 0, segments: control, streams: &streams, host: host) == .complete(4))
  request = soundRequest(0x0102, stream: 1)
  putBytes(host, 100, request)
  control[0] = Segment(address: 100, length: 8, writable: false)
  #expect(VirtioSound.transfer(queue: 0, segments: control, streams: &streams, host: host) == .complete(4))

  putBytes(host, 300, le32(1))
  let segments = [
    Segment(address: 300, length: 4, writable: false),
    Segment(address: 700, length: 256, writable: true),
    Segment(address: 956, length: 8, writable: true),
  ]
  host.inputAnswer = .frames(Array(repeating: 0x5a, count: 256), final: false)
  #expect(VirtioSound.transfer(queue: 3, segments: segments, streams: &streams, host: host) == .complete(264))
  #expect(host.bytes[700] == 0x5a && host.bytes[955] == 0x5a)
  #expect(soundStatus(host.bytes, 956) == 0x8000 && vword(host.bytes, 960, 4) == 0)

  host.inputAnswer = .frames(Array(repeating: 0x33, count: 128), final: true)
  #expect(VirtioSound.transfer(queue: 3, segments: segments, streams: &streams, host: host) == .complete(136))
  #expect(host.bytes[700] == 0x33 && host.bytes[827] == 0x33)
  #expect(soundStatus(host.bytes, 828) == 0x8000)

  host.inputAnswer = .frames(Array(repeating: 0x44, count: 128), final: false)
  #expect(VirtioSound.transfer(queue: 3, segments: segments, streams: &streams, host: host) == .complete(8))
  #expect(soundStatus(host.bytes, 700) == 0x8003)

  for index in 0..<264 { host.bytes[700 + index] = 0xff }
  host.inputAnswer = .wait
  #expect(VirtioSound.transfer(queue: 3, segments: segments, streams: &streams, host: host) == .waitForHost)
  #expect(host.bytes[700] == 0xff && streams[1].pending == 0)

  #expect(
    VirtioSound.transfer(
      queue: 3,
      segments: [Segment(address: 300, length: 8, writable: false), segments[1], segments[2]],
      streams: &streams, host: host) == .invalid)
}

@Test func virtioSoundEventQueueRetainsOnlyValidEmptyBuffers() {
  let host = SoundPort()
  var streams = soundStreams()
  let writable = [Segment(address: 700, length: 8, writable: true)]
  #expect(VirtioSound.transfer(queue: 1, segments: writable, streams: &streams, host: host) == .waitForHost)
  #expect(host.pinCount == 0)
  let mixed = [
    Segment(address: 300, length: 1, writable: false),
    Segment(address: 700, length: 8, writable: true),
  ]
  #expect(VirtioSound.transfer(queue: 1, segments: mixed, streams: &streams, host: host) == .invalid)
}

@Test func virtioSoundPciRetainsWaitingOutputFramesExactly() throws {
  let host = SoundPort()
  let device = try #require(VirtioSound(queueSize: 4, vectors: 6, streams: soundStreams(), host: host))
  let base: UInt64 = 0xc000_0000
  let bridge = try #require(VirtioPCIBridge(aperture: .init(base: base, length: 1 << 20)))
  try #require(bridge.install(device.function, slot: 0))
  func put(_ at: UInt64, _ width: Int, _ value: UInt64) -> Bool {
    bridge.write(address: base + at, width: width, value: value)
  }
  try #require(bridge.configWrite(offset: 16, width: 4, value: base))
  try #require(bridge.configWrite(offset: 4, width: 2, value: 6))
  try #require(put(20, 1, 1) && put(20, 1, 3))
  try #require(put(8, 4, 0) && put(12, 4, 0))
  try #require(put(8, 4, 1) && put(12, 4, 1))
  try #require(put(20, 1, 11))
  func configure(_ queue: UInt64, descriptor: UInt64, driver: UInt64, used: UInt64) throws {
    try #require(put(22, 2, queue))
    try #require(put(32, 8, descriptor) && put(40, 8, driver) && put(48, 8, used))
    try #require(put(28, 2, 1))
  }
  try configure(0, descriptor: 1024, driver: 1088, used: 1152)
  try configure(2, descriptor: 1280, driver: 1344, used: 1408)
  try #require(put(20, 1, 15))

  // Configure and prepare output stream zero through the control queue.
  func controlChain(length: UInt64) {
    host.put(1024, 2000, 8)
    host.put(1032, length, 4)
    host.put(1036, 1, 2)
    host.put(1038, 1, 2)
    host.put(1040, 2100, 8)
    host.put(1048, 4, 4)
    host.put(1052, 2, 2)
  }
  controlChain(length: 24)
  putBytes(host, 2000, setParamsRequest())
  host.put(1090, 1, 2)
  #expect(put(4096, 2, 0))
  #expect(soundStatus(host.bytes, 2100) == 0x8000 && host.load16Acquire(1154) == 1)
  controlChain(length: 8)
  putBytes(host, 2000, soundRequest(0x0102))
  host.put(1090, 2, 2)
  #expect(put(4096, 2, 0))
  #expect(soundStatus(host.bytes, 2100) == 0x8000 && host.load16Acquire(1154) == 2)

  // The first TX attempt is definite pre-transfer audio backpressure.
  let frameCount = 256
  let request = le32(0) + (0..<frameCount).map { UInt8($0 & 255) }
  putBytes(host, 2200, request)
  host.put(1280, 2200, 8)
  host.put(1288, UInt64(request.count), 4)
  host.put(1292, 1, 2)
  host.put(1294, 1, 2)
  host.put(1296, 2400, 8)
  host.put(1304, 8, 4)
  host.put(1308, 2, 2)
  host.put(1346, 1, 2)
  host.outputAnswer = .wait
  #expect(put(4104, 2, 2))
  #expect(host.waiting.count == 1 && host.waiting[0].0 == 2 && host.waiting[0].1)
  #expect(host.outputCalls == 1 && host.outputBytes.isEmpty)
  #expect(host.load16Acquire(1410) == 0)

  // The head is still driver-owned. Rewriting both its stream identifier and
  // every frame byte must not change the transfer the device first accepted.
  putBytes(host, 2200, le32(1) + Array(repeating: 0xe1, count: frameCount))
  host.outputAnswer = .completed
  #expect(device.resume(queue: 2))
  #expect(host.outputBytes.count == 1)
  #expect(host.outputBytes[0] == Array(request.dropFirst(4)))
  #expect(soundStatus(host.bytes, 2400) == 0x8000)
  #expect(host.load16Acquire(1410) == 1 && vword(host.bytes, 1416, 4) == 8)
}

@Test func virtioSoundControlQueueCompletesPcmInfoThroughThePciTransport() throws {
  let host = SoundPort()
  let device = try #require(VirtioSound(queueSize: 4, vectors: 6, streams: soundStreams(), host: host))
  let base: UInt64 = 0xc000_0000
  let bridge = try #require(VirtioPCIBridge(aperture: .init(base: base, length: 1 << 20)))
  try #require(bridge.install(device.function, slot: 0))
  #expect(bridge.configRead(offset: 0, width: 4) == 0x1059_1af4)
  func put(_ at: UInt64, _ width: Int, _ value: UInt64) -> Bool {
    bridge.write(address: base + at, width: width, value: value)
  }
  try #require(bridge.configWrite(offset: 16, width: 4, value: base))
  try #require(bridge.configWrite(offset: 4, width: 2, value: 6))
  try #require(put(20, 1, 1) && put(20, 1, 3))
  try #require(put(8, 4, 0) && put(12, 4, 0))
  try #require(put(8, 4, 1) && put(12, 4, 1))
  try #require(put(20, 1, 11))

  // Queue 0, four slots: one two-descriptor control message.
  let d: UInt64 = 1024
  try #require(put(22, 2, 0) && put(32, 8, d) && put(40, 8, d + 64) && put(48, 8, d + 128))
  try #require(put(28, 2, 1))
  try #require(put(20, 1, 15))
  host.put(d, 2000, 8)
  host.put(d + 8, 16, 4)
  host.put(d + 12, 1, 2)
  host.put(d + 14, 1, 2)
  host.put(d + 16, 2100, 8)
  host.put(d + 24, 68, 4)
  host.put(d + 28, 2, 2)
  putBytes(host, 2000, le32(0x0100) + le32(0) + le32(2) + le32(32))
  host.put(d + 66, 1, 2)

  #expect(put(4096, 2, 0))
  #expect(host.load16Acquire(d + 130) == 1 && vword(host.bytes, Int(d + 136), 4) == 68)
  #expect(soundStatus(host.bytes, 2100) == 0x8000 && host.bytes[2136 + 24] == 1)
  #expect(host.line)
}

@Test func virtioSoundStoppedStateRestoresIdleAndConfiguredStreams() throws {
  func enable(_ device: VirtioSound) throws -> VirtioPCIBridge {
    let base: UInt64 = 0xc000_0000
    let bridge = try #require(VirtioPCIBridge(aperture: .init(base: base, length: 1 << 20)))
    try #require(bridge.install(device.function, slot: 0))
    func put(_ at: UInt64, _ width: Int, _ value: UInt64) -> Bool {
      bridge.write(address: base + at, width: width, value: value)
    }
    try #require(bridge.configWrite(offset: 16, width: 4, value: base))
    try #require(bridge.configWrite(offset: 4, width: 2, value: 6))
    try #require(put(20, 1, 1) && put(20, 1, 3))
    try #require(put(8, 4, 0) && put(12, 4, 0))
    try #require(put(8, 4, 1) && put(12, 4, 1))
    try #require(put(20, 1, 11))
    try #require(put(22, 2, 0) && put(32, 8, 1024) && put(40, 8, 1088) && put(48, 8, 1152))
    try #require(put(28, 2, 1) && put(20, 1, 15))
    return bridge
  }

  let host = SoundPort()
  let device = try #require(VirtioSound(queueSize: 4, vectors: 6, streams: soundStreams(), host: host))
  _ = try enable(device)
  let state = try #require(device.function.stoppedState())

  let restoredHost = SoundPort()
  let restored = try #require(
    VirtioSound(queueSize: 4, vectors: 6, streams: soundStreams(), host: restoredHost))
  #expect(restored.function.restoreStoppedState(state))
  #expect(restored.function.stoppedState() == state)

  // A configured stream is part of the device record. Restore recreates the
  // host service's stream ownership with the same parameter transition rather
  // than dropping the configured half of the machine.
  let activeHost = SoundPort()
  let activeDevice = try #require(
    VirtioSound(queueSize: 4, vectors: 6, streams: soundStreams(), host: activeHost))
  let activeBridge = try enable(activeDevice)
  activeHost.put(1024, 2000, 8)
  activeHost.put(1032, 24, 4)
  activeHost.put(1036, 1, 2)
  activeHost.put(1038, 1, 2)
  activeHost.put(1040, 2100, 8)
  activeHost.put(1048, 4, 4)
  activeHost.put(1052, 2, 2)
  putBytes(activeHost, 2000, setParamsRequest())
  activeHost.put(1090, 1, 2)
  #expect(activeBridge.write(address: 0xc000_0000 + 4096, width: 2, value: 0))
  #expect(activeHost.transitions.count == 1)
  let activeState = try #require(activeDevice.function.stoppedState())

  let restoredActiveHost = SoundPort()
  let restoredActive = try #require(
    VirtioSound(queueSize: 4, vectors: 6, streams: soundStreams(), host: restoredActiveHost))
  #expect(restoredActive.function.restoreStoppedState(activeState))
  #expect(restoredActive.function.stoppedState() == activeState)
  #expect(restoredActiveHost.transitions.count == 1)
  let transition = try #require(restoredActiveHost.transitions.first)
  #expect(transition.0 == 0 && transition.1 == 257 && transition.2 == 1024)
  #expect(transition.3 == 256 && transition.4 == 2)

  // PREPARE, START and STOP are likewise restored as host-resource ownership,
  // not as a bare tvmm enum value. The queue positions advance normally while
  // each control message completes.
  for (avail, operation) in [(UInt64(2), UInt64(0x0102)), (3, 0x0104), (4, 0x0105)] {
    activeHost.put(1032, 8, 4)
    putBytes(activeHost, 2000, soundRequest(operation))
    activeHost.put(1090, avail, 2)
    #expect(activeBridge.write(address: 0xc000_0000 + 4096, width: 2, value: 0))
    #expect(soundStatus(activeHost.bytes, 2100) == 0x8000)
  }
  let stoppedStreamState = try #require(activeDevice.function.stoppedState())
  let restoredStoppedHost = SoundPort()
  let restoredStopped = try #require(
    VirtioSound(queueSize: 4, vectors: 6, streams: soundStreams(), host: restoredStoppedHost))
  #expect(restoredStopped.function.restoreStoppedState(stoppedStreamState))
  #expect(restoredStopped.function.stoppedState() == stoppedStreamState)
  #expect(restoredStoppedHost.transitions.map { $0.1 } == [257, 258, 260, 261])

  // A host that cannot recreate the stream refuses the whole record before
  // the device can run with only tvmm's half of the state.
  let failingHost = SoundPort()
  failingHost.transitionResult = false
  let failingRestore = try #require(
    VirtioSound(queueSize: 4, vectors: 6, streams: soundStreams(), host: failingHost))
  #expect(!failingRestore.function.restoreStoppedState(activeState))

  // Stream state is outside input: an unknown lifecycle value is rejected
  // before queues are pinned or a host transition is attempted. The first
  // stream-state byte follows the counted fixed queue record and stream count.
  var malformed = activeState
  malformed[4 + (3 + 6 * 4) + 1] = 99
  let malformedHost = SoundPort()
  let malformedRestore = try #require(
    VirtioSound(queueSize: 4, vectors: 6, streams: soundStreams(), host: malformedHost))
  #expect(!malformedRestore.function.restoreStoppedState(malformed))
  #expect(malformedHost.transitions.isEmpty)
}

@Test func virtioSoundStoppedStateRestoresRetainedOutputInputExactly() throws {
  let base: UInt64 = 0xc000_0000
  let host = SoundPort()
  let device = try #require(VirtioSound(queueSize: 4, vectors: 6, streams: soundStreams(), host: host))
  let bridge = try #require(VirtioPCIBridge(aperture: .init(base: base, length: 1 << 20)))
  try #require(bridge.install(device.function, slot: 0))
  func put(_ at: UInt64, _ width: Int, _ value: UInt64) -> Bool {
    bridge.write(address: base + at, width: width, value: value)
  }
  try #require(bridge.configWrite(offset: 16, width: 4, value: base))
  try #require(bridge.configWrite(offset: 4, width: 2, value: 6))
  try #require(put(20, 1, 1) && put(20, 1, 3))
  try #require(put(8, 4, 0) && put(12, 4, 0))
  try #require(put(8, 4, 1) && put(12, 4, 1))
  try #require(put(20, 1, 11))
  try #require(put(22, 2, 0) && put(32, 8, 1024) && put(40, 8, 1088) && put(48, 8, 1152))
  try #require(put(28, 2, 1) && put(20, 1, 15))

  func postControl(_ request: [UInt8], avail: UInt64) {
    host.put(1024, 2000, 8)
    host.put(1032, UInt64(request.count), 4)
    host.put(1036, 1, 2)
    host.put(1038, 1, 2)
    host.put(1040, 2100, 8)
    host.put(1048, 4, 4)
    host.put(1052, 2, 2)
    putBytes(host, 2000, request)
    host.put(1090, avail, 2)
    #expect(bridge.write(address: base + 4096, width: 2, value: 0))
    #expect(soundStatus(host.bytes, 2100) == 0x8000)
  }
  postControl(setParamsRequest(), avail: 1)
  postControl(soundRequest(0x0102), avail: 2)
  postControl(soundRequest(0x0104), avail: 3)
  #expect(host.transitions.count == 3)

  // Enable TX at an independent ring and make the host answer definite
  // backpressure. Neither ring index advances; the device retains the decoded
  // head and the exact input bytes.
  try #require(put(22, 2, 2))
  try #require(put(32, 8, 4096) && put(40, 8, 4160) && put(48, 8, 4224))
  try #require(put(28, 2, 1))
  let frames = Array(repeating: UInt8(0x2a), count: 512)
  let output = le32(0) + frames
  host.put(4096, 5000, 8)
  host.put(4104, UInt64(output.count), 4)
  host.put(4108, 1, 2)
  host.put(4110, 1, 2)
  host.put(4112, 5500, 8)
  host.put(4120, 8, 4)
  host.put(4124, 2, 2)
  putBytes(host, 5000, output)
  host.put(4162, 1, 2)
  host.outputAnswer = .wait
  #expect(bridge.write(address: base + 4096 + 8, width: 2, value: 2))
  #expect(host.outputCalls == 1)
  #expect(host.outputBytes.isEmpty)

  // Even if the still-uncompleted driver-side memory is rewritten before the
  // machine stops, the retained input bytes are the state of the transfer.
  for index in 0..<output.count { host.bytes[5000 + index] = 0xff }
  let state = try #require(device.function.stoppedState())

  let restoredHost = SoundPort()
  restoredHost.bytes = host.bytes
  let restored = try #require(
    VirtioSound(queueSize: 4, vectors: 6, streams: soundStreams(), host: restoredHost))
  #expect(restored.function.restoreStoppedState(state))
  #expect(restored.function.stoppedState() == state)
  #expect(restoredHost.transitions.map { $0.1 } == [257, 258, 260])

  restoredHost.outputAnswer = .completed
  _ = restored.resume(queue: 2)
  #expect(restoredHost.outputBytes == [frames])
  #expect(vword(restoredHost.bytes, 5500, 4) == 0x8000)
}

@Test func virtioSoundStoppedStateRestoresRetainedInputAndEventQueuesExactly() throws {
  let base: UInt64 = 0xc000_0000
  let host = SoundPort()
  let device = try #require(VirtioSound(queueSize: 4, vectors: 6, streams: soundStreams(), host: host))
  let bridge = try #require(VirtioPCIBridge(aperture: .init(base: base, length: 1 << 20)))
  try #require(bridge.install(device.function, slot: 0))
  func put(_ at: UInt64, _ width: Int, _ value: UInt64) -> Bool {
    bridge.write(address: base + at, width: width, value: value)
  }
  func configure(_ queue: UInt64, descriptor: UInt64, driver: UInt64, used: UInt64) throws {
    try #require(put(22, 2, queue))
    try #require(put(32, 8, descriptor) && put(40, 8, driver) && put(48, 8, used))
    try #require(put(28, 2, 1))
  }
  try #require(bridge.configWrite(offset: 16, width: 4, value: base))
  try #require(bridge.configWrite(offset: 4, width: 2, value: 6))
  try #require(put(20, 1, 1) && put(20, 1, 3))
  try #require(put(8, 4, 0) && put(12, 4, 0))
  try #require(put(8, 4, 1) && put(12, 4, 1))
  try #require(put(20, 1, 11))
  try configure(0, descriptor: 1024, driver: 1088, used: 1152)
  try configure(1, descriptor: 2048, driver: 2112, used: 2176)
  try configure(3, descriptor: 6144, driver: 6208, used: 6272)
  try #require(put(20, 1, 15))

  func postControl(_ request: [UInt8], avail: UInt64) {
    host.put(1024, 2000, 8)
    host.put(1032, UInt64(request.count), 4)
    host.put(1036, 1, 2)
    host.put(1038, 1, 2)
    host.put(1040, 2100, 8)
    host.put(1048, 4, 4)
    host.put(1052, 2, 2)
    putBytes(host, 2000, request)
    host.put(1090, avail, 2)
    #expect(bridge.write(address: base + 4096, width: 2, value: 0))
    #expect(soundStatus(host.bytes, 2100) == 0x8000)
  }
  postControl(setParamsRequest(stream: 1), avail: 1)
  postControl(soundRequest(0x0102, stream: 1), avail: 2)

  // A permanent no-event wait and an input wait are both retained, but only
  // the input queue has guest byte input to snapshot.
  host.put(2048, 2300, 8)
  host.put(2056, 16, 4)
  host.put(2060, 2, 2)
  host.put(2062, 0, 2)
  host.put(2114, 1, 2)
  #expect(bridge.write(address: base + 4096 + 4, width: 2, value: 1))

  host.put(6144, 6500, 8)
  host.put(6152, 4, 4)
  host.put(6156, 1, 2)
  host.put(6158, 1, 2)
  host.put(6160, 7000, 8)
  host.put(6168, 520, 4)
  host.put(6172, 2, 2)
  host.put(6174, 0, 2)
  putBytes(host, 6500, le32(1))
  host.put(6210, 1, 2)
  #expect(bridge.write(address: base + 4096 + 12, width: 2, value: 3))
  #expect(host.inputStreams == [1])

  // The retained input is the bytes read when the chain first became the
  // device's retry, not whatever the still-uncompleted driver memory holds
  // when the machine stops.
  putBytes(host, 6500, le32(0))
  let state = try #require(device.function.stoppedState())

  let restoredHost = SoundPort()
  restoredHost.bytes = host.bytes
  let restored = try #require(
    VirtioSound(queueSize: 4, vectors: 6, streams: soundStreams(), host: restoredHost))
  #expect(restored.function.restoreStoppedState(state))
  #expect(restored.function.stoppedState() == state)
  #expect(restoredHost.transitions.map { $0.1 } == [257, 258])

  let frames = Array(repeating: UInt8(0x31), count: 512)
  restoredHost.inputAnswer = .frames(frames, final: false)
  _ = restored.resume(queue: 3)
  #expect(restoredHost.inputStreams == [1])
  #expect(Array(restoredHost.bytes[7000..<7512]) == frames)
  #expect(vword(restoredHost.bytes, 7512, 4) == 0x8000)
}

@Test func virtioSoundQueueResetCancelsRetainedOutputWithoutStreamReset() throws {
  let base: UInt64 = 0xc000_0000
  let host = SoundPort()
  let device = try #require(VirtioSound(queueSize: 4, vectors: 6, streams: soundStreams(), host: host))
  let bridge = try #require(VirtioPCIBridge(aperture: .init(base: base, length: 1 << 20)))
  try #require(bridge.install(device.function, slot: 0))
  func put(_ at: UInt64, _ width: Int, _ value: UInt64) -> Bool {
    bridge.write(address: base + at, width: width, value: value)
  }
  try #require(bridge.configWrite(offset: 16, width: 4, value: base))
  try #require(bridge.configWrite(offset: 4, width: 2, value: 6))
  try #require(put(20, 1, 1) && put(20, 1, 3))
  try #require(put(8, 4, 0) && put(12, 4, 0))
  try #require(put(8, 4, 1) && put(12, 4, 0x101))  // VERSION_1 and RING_RESET
  try #require(put(20, 1, 11))
  try #require(put(22, 2, 0) && put(32, 8, 1024) && put(40, 8, 1088) && put(48, 8, 1152))
  try #require(put(28, 2, 1))
  try #require(put(22, 2, 2) && put(32, 8, 4096) && put(40, 8, 4160) && put(48, 8, 4224))
  try #require(put(28, 2, 1) && put(20, 1, 15))

  func postControl(_ request: [UInt8], avail: UInt64) {
    host.put(1024, 2000, 8)
    host.put(1032, UInt64(request.count), 4)
    host.put(1036, 1, 2)
    host.put(1038, 1, 2)
    host.put(1040, 2100, 8)
    host.put(1048, 4, 4)
    host.put(1052, 2, 2)
    putBytes(host, 2000, request)
    host.put(1090, avail, 2)
    #expect(bridge.write(address: base + 4096, width: 2, value: 0))
    #expect(soundStatus(host.bytes, 2100) == 0x8000)
  }
  postControl(setParamsRequest(), avail: 1)
  postControl(soundRequest(0x0102), avail: 2)
  postControl(soundRequest(0x0104), avail: 3)

  let first = Array(repeating: UInt8(0x2a), count: 512)
  host.put(4096, 5000, 8)
  host.put(4104, UInt64(first.count + 4), 4)
  host.put(4108, 1, 2)
  host.put(4110, 1, 2)
  host.put(4112, 5500, 8)
  host.put(4120, 8, 4)
  host.put(4124, 2, 2)
  putBytes(host, 5000, le32(0) + first)
  host.put(4162, 1, 2)
  host.outputAnswer = .wait
  #expect(bridge.write(address: base + 4096 + 8, width: 2, value: 2))
  #expect(host.outputCalls == 1 && host.outputBytes.isEmpty)

  // Reset only TX. The unaccepted first message is cancelled, while stream
  // lifecycle state committed through the control queue survives.
  try #require(put(22, 2, 2))
  #expect(put(58, 2, 1))
  #expect(bridge.read(address: base + 28, width: 2) == 0)
  host.outputAnswer = .completed
  #expect(!device.resume(queue: 2))
  #expect(host.outputCalls == 1 && host.outputBytes.isEmpty)

  try #require(put(32, 8, 8192) && put(40, 8, 8256) && put(48, 8, 8320))
  try #require(put(28, 2, 1))
  let second = Array(repeating: UInt8(0x2b), count: 512)
  host.put(8192, 9000, 8)
  host.put(8200, UInt64(second.count + 4), 4)
  host.put(8204, 1, 2)
  host.put(8206, 1, 2)
  host.put(8208, 9500, 8)
  host.put(8216, 8, 4)
  host.put(8220, 2, 2)
  putBytes(host, 9000, le32(0) + second)
  host.put(8258, 1, 2)
  #expect(bridge.write(address: base + 4096 + 8, width: 2, value: 2))
  #expect(host.outputCalls == 2)
  #expect(host.outputBytes == [second])
  #expect(vword(host.bytes, 9500, 4) == 0x8000)
}

private func soundTimerNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

private func soundScaleBatchesAreConstant(_ times: [UInt64], floor: UInt64) -> Bool {
  // Timing noise can only add time. Compare post-warm-up batch minima so a
  // shared-host scheduling burst does not masquerade as algorithmic growth.
  let samples = times.dropFirst()
  guard samples.count >= 4 else { return false }
  let half = samples.count / 2
  guard let early = samples.prefix(half).min(), let late = samples.suffix(half).min()
  else { return false }
  return late <= max(early * 2, floor)
}

/// §1.3/workspace scale rule for §24.3 virtio-sound: consuming one fixed-size
/// output message costs proportionally to its own frame bytes, not to the
/// number of messages the device has already processed.
@Test func virtioSoundOutputCostDoesNotGrowWithProcessedMessages() {
  let host = SoundPort()
  var streams = soundStreams()
  prepareOutput(host, &streams)
  let request = le32(0) + Array(repeating: UInt8(0x2a), count: 512)
  putBytes(host, 300, request)
  let segments = [
    Segment(address: 300, length: UInt64(request.count), writable: false),
    Segment(address: 700, length: 8, writable: true),
  ]
  host.recordOutput = false
  var times: [UInt64] = []
  var completed = 0
  var start = soundTimerNanoseconds()
  for iteration in 0..<4_000 {
    if VirtioSound.transfer(queue: 2, segments: segments, streams: &streams, host: host)
      == .complete(8)
    { completed += 1 }
    if (iteration + 1) % 500 == 0 {
      let end = soundTimerNanoseconds()
      times.append(end - start)
      start = end
    }
  }
  #expect(completed == 4_000)
  print("virtio-sound output batch times (ns per 500): \(times)")
  #expect(soundScaleBatchesAreConstant(times, floor: 500_000))
}
