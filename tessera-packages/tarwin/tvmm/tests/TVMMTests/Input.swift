import Testing

@testable import TVMM

private func bitmap(_ nonzero: [Int: UInt8] = [:]) -> [UInt8] {
  var result = [UInt8](repeating: 0, count: 128)
  for (index, value) in nonzero { result[index] = value }
  return result
}

private func inputDescription(name: String = "Tessera Keyboard") -> VirtioInputDescription {
  var keys = bitmap()
  keys[3] = 0x40  // code 30
  return VirtioInputDescription(
    name: Array(name.utf8), serial: Array("keyboard-0".utf8),
    ids: VirtioInputIDs(bustype: 0x19, vendor: 0x1af4, product: 18, version: 1),
    properties: bitmap([0: 1]), eventBits: [1: keys],
    absoluteAxes: [0: VirtioInputAbsInfo(minimum: 1, maximum: 2, fuzz: 3, flat: 4, resolution: 5)]
  )!
}

private final class InputPort: QueueTestRAM, InputHost {
  let ram = GuestAperture(base: 0, length: 4096)
  var inputEvents: [VirtioInputEvent] = []
  var drainLimits: [Int] = []
  var acceptStatusResult = true
  var acceptedStatus: [[VirtioInputEvent]] = []
  var statusCalls = 0
  var schedules: [(Int, Bool)] = []
  var pins: [Int] = []
  var pinned = false
  var line = false
  var master = false

  func pin(queue: Int, layout: SplitQueueLayout) -> Bool {
    pins.append(queue)
    return true
  }
  func reset() -> Bool {
    schedules.removeAll()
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
  func drainInputEvents(limit: Int) -> [VirtioInputEvent] {
    drainLimits.append(limit)
    let result = Array(inputEvents.prefix(limit))
    inputEvents.removeFirst(result.count)
    return result
  }
  func acceptStatus(_ events: [VirtioInputEvent]) -> Bool {
    statusCalls += 1
    guard acceptStatusResult else { return false }
    acceptedStatus.append(events)
    return true
  }
  func schedule(queue: Int, waiting: Bool) { schedules.append((queue, waiting)) }
  func inject(message: UInt64, data: UInt32) -> Bool { false }
  func setINTx(asserted: Bool) { line = asserted }
}

@Test func inputConfigurationSelectsExactUnionData() {
  var config = VirtioInputConfiguration(description: inputDescription())
  #expect(config.read(offset: 2, width: 1) == 0)
  let writeReserved = config.write(offset: 2, width: 1, value: 0)
  let writeName = config.write(offset: 0, width: 2, value: 1)
  #expect(writeReserved == false)
  #expect(writeName)
  #expect(config.read(offset: 0, width: 2) == 1)
  #expect(config.read(offset: 2, width: 1) == UInt64("Tessera Keyboard".count))

  // Exact little-endian name prefix.
  let expectedName = Array("Tessera ".utf8)
  let nameValue = config.read(offset: 8, width: 8)!
  for index in 0..<8 {
    #expect(UInt8(truncatingIfNeeded: nameValue >> (index * 8)) == expectedName[index])
  }

  // Unsupported combinations have zero size and zero union data.
  let writeBadSubsel = config.write(offset: 1, width: 1, value: 7)
  #expect(writeBadSubsel)
  #expect(config.read(offset: 2, width: 1) == 0 && config.read(offset: 8, width: 8) == 0)

  // Device IDs are four little-endian u16 values in one 8-byte union word.
  let writeIds = config.write(offset: 0, width: 1, value: 3)
  let writeIdsSubsel = config.write(offset: 1, width: 1, value: 0)
  #expect(writeIds && writeIdsSubsel)
  #expect(config.read(offset: 2, width: 1) == 8)
  #expect(config.read(offset: 8, width: 8) == 0x0001_0012_1af4_0019)

  // Event bitmap size trims trailing zero bytes but preserves interior zeroes.
  let writeEventBits = config.write(offset: 0, width: 2, value: 0x0111)
  #expect(writeEventBits)
  #expect(config.read(offset: 2, width: 1) == 4 && config.read(offset: 11, width: 1) == 0x40)

  // Absolute-axis information is five little-endian u32 values.
  let writeAbs = config.write(offset: 0, width: 2, value: 0x0012)
  #expect(writeAbs)
  #expect(config.read(offset: 2, width: 1) == 20)
  #expect(config.read(offset: 8, width: 8) == 0x0000_0002_0000_0001)
  #expect(config.read(offset: 16, width: 8) == 0x0000_0004_0000_0003)
  #expect(config.read(offset: 24, width: 4) == 5)

  config.reset()
  #expect(config.read(offset: 0, width: 2) == 0 && config.read(offset: 2, width: 1) == 0)
}

@Test func inputEventAndStatusTransfersAreDirectionChecked() {
  let host = InputPort()
  let first = VirtioInputEvent(type: 1, code: 30, value: 1)
  let second = VirtioInputEvent(type: 0, code: 0, value: 0)
  host.inputEvents = [first, second]
  let writable = [Segment(address: 100, length: 16, writable: true)]
  #expect(VirtioInput.eventTransfer(segments: writable, host: host) == .complete(16))
  #expect(host.drainLimits == [2] && host.inputEvents.isEmpty)
  #expect(Array(host.bytes[100..<108]) == first.bytes && Array(host.bytes[108..<116]) == second.bytes)
  #expect(VirtioInput.eventTransfer(segments: writable, host: host) == .waitForHost)
  #expect(VirtioInput.eventTransfer(segments: [Segment(address: 100, length: 4, writable: true)], host: host) == .complete(0))
  #expect(host.drainLimits == [2, 2])
  #expect(
    VirtioInput.eventTransfer(segments: [Segment(address: 100, length: 8, writable: false)], host: host)
      == .invalid)

  for (index, byte) in (first.bytes + second.bytes).enumerated() {
    host.bytes[200 + index] = byte
  }
  host.acceptStatusResult = false
  let readable = [Segment(address: 200, length: 16, writable: false)]
  #expect(VirtioInput.statusTransfer(segments: readable, host: host) == .waitForHost)
  #expect(host.statusCalls == 1 && host.acceptedStatus.isEmpty)
  host.acceptStatusResult = true
  #expect(VirtioInput.statusTransfer(segments: readable, host: host) == .complete(0))
  #expect(host.acceptedStatus == [[first, second]])
  #expect(
    VirtioInput.statusTransfer(segments: [Segment(address: 200, length: 9, writable: false)], host: host)
      == .invalid)
  #expect(
    VirtioInput.statusTransfer(segments: [Segment(address: 200, length: 8, writable: true)], host: host)
      == .invalid)
}

@Test func virtioInputQueuesRetainHeadsUntilHostReadiness() throws {
  let host = InputPort()
  let device = try #require(VirtioInput(queueSize: 4, vectors: 3, description: inputDescription(), host: host))
  let base: UInt64 = 0xc000_0000
  let bridge = try #require(VirtioPCIBridge(aperture: .init(base: base, length: 1 << 20)))
  try #require(bridge.install(device.function, slot: 0))
  #expect(bridge.configRead(offset: 0, width: 4) == 0x1052_1af4)
  func put(_ at: UInt64, _ width: Int, _ value: UInt64) -> Bool {
    bridge.write(address: base + at, width: width, value: value)
  }
  try #require(bridge.configWrite(offset: 16, width: 4, value: base))
  try #require(bridge.configWrite(offset: 4, width: 2, value: 6))
  // The PCI device-specific capability reaches the same serialized union:
  // select EV_BITS/type 1, read the trimmed bitmap size and code-30 bit.
  #expect(put(256, 2, 0x0111))
  #expect(bridge.read(address: base + 258, width: 1) == 4)
  #expect(bridge.read(address: base + 267, width: 1) == 0x40)
  #expect(!put(258, 1, 0))
  try #require(put(20, 1, 1) && put(20, 1, 3) && put(8, 4, 1) && put(12, 4, 1))
  try #require(put(20, 1, 11))
  // Queue 0: eventq tables at 0/64/128. Queue 1: statusq tables at 256/320/384.
  try #require(put(22, 2, 0) && put(32, 8, 0) && put(40, 8, 64) && put(48, 8, 128))
  try #require(put(28, 2, 1))
  try #require(put(22, 2, 1) && put(32, 8, 256) && put(40, 8, 320) && put(48, 8, 384))
  try #require(put(28, 2, 1) && put(20, 1, 15))
  #expect(host.pins == [0, 1])

  // A 16-byte device-writable event buffer is posted but no input is ready.
  host.put(0, 1024, 8)
  host.put(8, 16, 4)
  host.put(12, 2, 2)
  host.put(66, 1, 2)
  #expect(put(4096, 2, 0))
  #expect(host.drainLimits == [2] && host.schedules.count == 1 && host.schedules[0].0 == 0 && host.schedules[0].1)
  #expect(host.load16Acquire(130) == 0)

  // Input arrival retries the retained head without a second guest kick.
  let key = VirtioInputEvent(type: 1, code: 30, value: 1)
  let sync = VirtioInputEvent(type: 0, code: 0, value: 0)
  host.inputEvents = [key, sync]
  #expect(device.resume(queue: 0))
  #expect(Array(host.bytes[1024..<1032]) == key.bytes && Array(host.bytes[1032..<1040]) == sync.bytes)
  #expect(host.load16Acquire(130) == 1 && vword(host.bytes, 136, 4) == 16)

  // A 16-byte driver-written status buffer is held when the input router has no credit.
  for (index, byte) in (key.bytes + sync.bytes).enumerated() {
    host.bytes[1152 + index] = byte
  }
  host.put(256, 1152, 8)
  host.put(264, 16, 4)
  host.put(276, 0, 2)
  host.put(322, 1, 2)
  host.acceptStatusResult = false
  #expect(put(4100, 2, 1))
  #expect(host.statusCalls == 1 && host.acceptedStatus.isEmpty)
  #expect(host.schedules.last?.0 == 1 && host.schedules.last?.1 == true)
  #expect(host.load16Acquire(386) == 0)
  #expect(device.function.stoppedState() != nil)

  // New status credit retries the same head and the exact bytes validated
  // before backpressure. The chain is still driver-owned, so writes racing
  // that ownership must not become a different command.
  for index in 1152..<1168 { host.bytes[index] = 0xff }
  host.acceptStatusResult = true
  #expect(device.resume(queue: 1))
  #expect(host.acceptedStatus == [[key, sync]])
  #expect(host.load16Acquire(386) == 1 && vword(host.bytes, 392, 4) == 0)
}

@Test func virtioInputStoppedStateRestoresRetainedEventAndStatusExactly() throws {
  let host = InputPort()
  let device = try #require(VirtioInput(queueSize: 4, vectors: 3, description: inputDescription(), host: host))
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
  try #require(put(28, 2, 1))
  try #require(put(22, 2, 1) && put(32, 8, 256) && put(40, 8, 320) && put(48, 8, 384))
  try #require(put(28, 2, 1) && put(20, 1, 15))

  // Post one event buffer with no input ready and one status command while
  // the input router has no credit. Both heads remain driver-owned.
  let key = VirtioInputEvent(type: 1, code: 30, value: 1)
  let sync = VirtioInputEvent(type: 0, code: 0, value: 0)
  host.put(0, 1024, 8)
  host.put(8, 16, 4)
  host.put(12, 2, 2)
  host.put(66, 1, 2)
  for (index, byte) in (key.bytes + sync.bytes).enumerated() {
    host.bytes[1152 + index] = byte
  }
  host.put(256, 1152, 8)
  host.put(264, 16, 4)
  host.put(276, 0, 2)
  host.put(322, 1, 2)
  host.acceptStatusResult = false
  #expect(put(4096, 2, 0) && put(4100, 2, 1))
  #expect(host.load16Acquire(130) == 0 && host.load16Acquire(386) == 0)

  // The stopped state carries both decoded chains and the exact status bytes
  // validated before backpressure, not the overwritten driver memory.
  for index in 1152..<1168 { host.bytes[index] = 0xff }
  let state = try #require(device.function.stoppedState())

  let restoredHost = InputPort()
  restoredHost.bytes = host.bytes
  let restored = try #require(
    VirtioInput(queueSize: 4, vectors: 3, description: inputDescription(), host: restoredHost))
  #expect(restored.function.restoreStoppedState(state))
  #expect(restored.function.stoppedState() == state)

  restoredHost.inputEvents = [key, sync]
  restoredHost.acceptStatusResult = true
  #expect(restored.resume(queue: 0))
  #expect(restored.resume(queue: 1))
  #expect(Array(restoredHost.bytes[1024..<1032]) == key.bytes)
  #expect(Array(restoredHost.bytes[1032..<1040]) == sync.bytes)
  #expect(restoredHost.acceptedStatus == [[key, sync]])
  #expect(restoredHost.load16Acquire(130) == 1 && vword(restoredHost.bytes, 136, 4) == 16)
  #expect(restoredHost.load16Acquire(386) == 1 && vword(restoredHost.bytes, 392, 4) == 0)
}
