import Testing

@testable import TVMM

private final class Port: QueueTestRAM, ConsoleHost {
  let ram = GuestAperture(base: 0, length: 4096)
  var input = [UInt8](), output = [UInt8]()
  var writable = false, pinned = false, line = false
  var waits = [Int](), pins = 0, pinFailures = 0
  func pin(queue: Int, layout: SplitQueueLayout) -> Bool {
    guard pinFailures == 0 else {
      pinFailures -= 1
      return false
    }
    return true
  }
  func reset() -> Bool {
    waits.removeAll()
    return true
  }
  func setBusMaster(_ enabled: Bool) -> Bool { true }
  func withPinnedPayload(_ spans: [Segment], _ body: () -> QueueTransfer) -> QueueTransfer {
    pins += 1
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
  func receive(_ capacity: Int) -> [UInt8] {
    let portion = Array(input.prefix(capacity))
    input.removeFirst(portion.count)
    return portion
  }
  func transmit(_ bytes: [UInt8]) -> Bool {
    guard writable else { return false }
    output += bytes
    return true
  }
  func schedule(queue: Int, waitingForPort: Bool) {
    if waitingForPort { waits.append(queue) }
  }
  func inject(message: UInt64, data: UInt32) -> Bool { false }
  func setINTx(asserted: Bool) { line = asserted }
}

@Test func consoleRejectsOversizeWrappedOrMixedChainsBeforePinning() {
  let host = Port()
  for spans in [
    [Segment(address: 0, length: DeviceIoLimit.bytes + 1, writable: true)],
    [Segment(address: .max, length: 2, writable: true)],
    [
      Segment(address: 0, length: 1, writable: true),
      Segment(address: 1, length: 1, writable: false),
    ],
  ] {
    #expect(VirtioConsole.transfer(queue: 0, segments: spans, host: host) == .invalid)
  }
  #expect(host.pins == 0)
}

@Test func guestConsoleRetainsPostedBuffersUntilTheHostIsReady() throws {
  let host = Port()
  let device = try #require(VirtioConsole(queueSize: 4, vectors: 2, host: host))
  let base: UInt64 = 0xc000_0000
  let bridge = try #require(VirtioPCIBridge(aperture: .init(base: base, length: 1 << 20)))
  try #require(bridge.install(device.function, slot: 0))
  #expect(bridge.configRead(offset: 0, width: 4) == 0x1043_1af4)
  func put(_ at: UInt64, _ width: Int, _ value: UInt64) -> Bool {
    bridge.write(address: base + at, width: width, value: value)
  }
  try #require(bridge.configWrite(offset: 16, width: 4, value: base))
  try #require(bridge.configWrite(offset: 4, width: 2, value: 6))
  try #require(put(20, 1, 1) && put(20, 1, 3) && put(8, 4, 1) && put(12, 4, 1) && put(20, 1, 11))
  for q in UInt64(0)...1 {
    let d = q * 256
    try #require(put(22, 2, q) && put(32, 8, d) && put(40, 8, d + 64))
    try #require(put(48, 8, d + 128) && put(28, 2, 1))
    host.put(d, 1024 + q * 16, 8)
    host.put(d + 8, 4, 4)
    host.put(d + 12, q == 0 ? 2 : 0, 2)
    host.put(d + 66, 1, 2)
  }
  try #require(put(20, 1, 15))
  host.bytes.replaceSubrange(1040..<1044, with: [72, 105, 13, 10])
  #expect(put(4096, 2, 0) && put(4100, 2, 1))
  #expect(host.waits == [0, 1] && !host.line && host.writes.isEmpty)
  #expect(device.function.stoppedState() != nil)
  // The TX head is still uncompleted and driver-owned. Even though the driver
  // may overwrite it, the retry must be the output the device first copied.
  host.bytes.replaceSubrange(1040..<1044, with: [120, 121, 122, 123])
  host.input = [65, 66]
  host.writable = true
  try #require(bridge.configWrite(offset: 4, width: 2, value: 2))
  device.resume(queue: 0)
  #expect(host.input.count == 2 && host.writes.isEmpty)
  try #require(bridge.configWrite(offset: 4, width: 2, value: 6))
  for queue in 0...1 {
    device.resume(queue: queue)
    device.resume(queue: queue)
  }
  #expect(host.line && bridge.read(address: base + 64, width: 1) == 1 && !host.line)
  #expect(host.bytes[1024..<1028] == [65, 66, 0, 0] && host.output == [72, 105, 13, 10])
  #expect(host.load16Acquire(130) == 1 && vword(host.bytes, 136, 4) == 2)
  #expect(host.load16Acquire(386) == 1 && vword(host.bytes, 392, 4) == 0)
  #expect(device.function.stoppedState() != nil)
  // New RX head is readable, not writable. Reject without consuming host input.
  host.input = [67]
  host.put(12, 0, 2)
  host.put(66, 2, 2)
  #expect(!put(4096, 2, 0) && host.input == [67] && host.load16Acquire(130) == 1)
  try #require(put(20, 1, 0))
  device.resume(queue: 0)
  #expect(host.input == [67] && host.waits.isEmpty)
}

@Test func guestConsoleStoppedStateRestoresRetainedInputAndOutputExactly() throws {
  let host = Port()
  let device = try #require(VirtioConsole(queueSize: 4, vectors: 2, host: host))
  let base: UInt64 = 0xc000_0000
  let bridge = try #require(VirtioPCIBridge(aperture: .init(base: base, length: 1 << 20)))
  try #require(bridge.install(device.function, slot: 0))
  func put(_ at: UInt64, _ width: Int, _ value: UInt64) -> Bool {
    bridge.write(address: base + at, width: width, value: value)
  }
  try #require(bridge.configWrite(offset: 16, width: 4, value: base))
  try #require(bridge.configWrite(offset: 4, width: 2, value: 6))
  try #require(put(20, 1, 1) && put(20, 1, 3) && put(8, 4, 1) && put(12, 4, 1) && put(20, 1, 11))
  for q in UInt64(0)...1 {
    let d = q * 256
    try #require(put(22, 2, q) && put(32, 8, d) && put(40, 8, d + 64))
    try #require(put(48, 8, d + 128) && put(28, 2, 1))
    host.put(d, 1024 + q * 16, 8)
    host.put(d + 8, 4, 4)
    host.put(d + 12, q == 0 ? 2 : 0, 2)
    host.put(d + 66, 1, 2)
  }
  try #require(put(20, 1, 15))
  host.bytes.replaceSubrange(1040..<1044, with: [72, 105, 13, 10])
  #expect(put(4096, 2, 0) && put(4100, 2, 1))
  #expect(host.waits == [0, 1])

  // Both retained heads are still driver-owned. The stopped state carries
  // their decoded chains, and the TX bytes as first copied, rather than
  // trusting whatever the uncompleted driver wrote over that memory.
  host.bytes.replaceSubrange(1040..<1044, with: [120, 121, 122, 123])
  #expect(device.resize(columns: 132, rows: 43))
  let state = try #require(device.function.stoppedState())

  let restoredHost = Port()
  restoredHost.bytes = host.bytes
  let restored = try #require(VirtioConsole(queueSize: 4, vectors: 2, host: restoredHost))
  #expect(restored.function.restoreStoppedState(state))
  #expect(restored.function.stoppedState() == state)
  #expect(restored.columns == 132 && restored.rows == 43)

  let refusedHost = Port()
  refusedHost.bytes = host.bytes
  refusedHost.pinFailures = 1
  let refused = try #require(VirtioConsole(queueSize: 4, vectors: 2, host: refusedHost))
  let initialColumns = refused.columns, initialRows = refused.rows
  #expect(!refused.function.restoreStoppedState(state))
  #expect(refused.columns == initialColumns && refused.rows == initialRows)

  restoredHost.input = [65, 66]
  restoredHost.writable = true
  #expect(restored.resume(queue: 0))
  #expect(restored.resume(queue: 1))
  #expect(restoredHost.bytes[1024..<1026] == [65, 66])
  #expect(restoredHost.output == [72, 105, 13, 10])
  #expect(restoredHost.load16Acquire(130) == 1 && vword(restoredHost.bytes, 136, 4) == 2)
  #expect(restoredHost.load16Acquire(386) == 1 && vword(restoredHost.bytes, 392, 4) == 0)
}

@Test func guestConsoleQueueResetCancelsRetainedOutputAndPermitsReenable() throws {
  let host = Port()
  let device = try #require(VirtioConsole(queueSize: 4, vectors: 2, host: host))
  let base: UInt64 = 0xc000_0000
  let bridge = try #require(VirtioPCIBridge(aperture: .init(base: base, length: 1 << 20)))
  try #require(bridge.install(device.function, slot: 0))
  func put(_ at: UInt64, _ width: Int, _ value: UInt64) -> Bool {
    bridge.write(address: base + at, width: width, value: value)
  }
  try #require(bridge.configWrite(offset: 16, width: 4, value: base))
  try #require(bridge.configWrite(offset: 4, width: 2, value: 6))
  // VERSION_1 and VIRTIO_F_RING_RESET.
  try #require(put(20, 1, 1) && put(20, 1, 3) && put(8, 4, 1) && put(12, 4, 0x101) && put(20, 1, 11))
  for q in UInt64(0)...1 {
    let d = q * 256
    try #require(put(22, 2, q) && put(32, 8, d) && put(40, 8, d + 64))
    try #require(put(48, 8, d + 128) && put(28, 2, 1))
    host.put(d, 1024 + q * 16, 8)
    host.put(d + 8, 4, 4)
    host.put(d + 12, q == 0 ? 2 : 0, 2)
    host.put(d + 66, 1, 2)
  }
  try #require(put(20, 1, 15))
  host.bytes.replaceSubrange(1040..<1044, with: [72, 105, 13, 10])

  // The transmit chain waits on an unwritable port; neither ring moves.
  #expect(put(4100, 2, 1))
  #expect(host.waits == [1] && host.output.isEmpty)
  #expect(host.load16Acquire(386) == 0)

  // Resetting the transmit queue completes synchronously, disables only that
  // queue and cancels the retained output. Port readiness afterwards cannot
  // complete the old epoch's bytes or publish used state.
  try #require(put(22, 2, 1))
  #expect(put(58, 2, 1))
  #expect(bridge.read(address: base + 28, width: 2) == 0)
  #expect(bridge.read(address: base + 58, width: 2) == 0)
  host.writable = true
  #expect(!device.resume(queue: 1))
  #expect(host.output.isEmpty)
  #expect(host.load16Acquire(386) == 0)

  // The driver configures the new epoch as during initial discovery, posts
  // the output again and the first fresh kick transmits it exactly once.
  try #require(put(24, 2, 4))
  try #require(put(32, 8, 256) && put(40, 8, 320) && put(48, 8, 384))
  try #require(put(28, 2, 1))
  #expect(put(4100, 2, 1))
  #expect(host.output == [72, 105, 13, 10])
  #expect(host.load16Acquire(386) == 1 && vword(host.bytes, 392, 4) == 0)
}

@Test func guestConsolePublishesSizeAndEmergencyWriteBeforeDriverAcknowledgement() throws {
  let host = Port()
  let device = try #require(
    VirtioConsole(queueSize: 4, vectors: 2, host: host, columns: 100, rows: 40))
  let base: UInt64 = 0xc000_0000
  let bridge = try #require(VirtioPCIBridge(aperture: .init(base: base, length: 1 << 20)))
  try #require(bridge.install(device.function, slot: 0))
  try #require(bridge.configWrite(offset: 16, width: 4, value: base))
  try #require(bridge.configWrite(offset: 4, width: 2, value: 6))

  // virtio_console_config is little endian: cols, rows, max_nr_ports and
  // the read-as-zero emerg_wr field. Geometry is visible independently of
  // feature negotiation; the feature bits control what the driver may rely on.
  #expect(bridge.read(address: base + 256, width: 2) == 100)
  #expect(bridge.read(address: base + 258, width: 2) == 40)
  #expect(bridge.read(address: base + 260, width: 4) == 1)
  #expect(bridge.read(address: base + 264, width: 4) == 0)
  #expect(device.columns == 100 && device.rows == 40)

  // Emergency output is not virtqueue output and does not wait for ACK or
  // FEATURES_OK. The port's atomic refusal rejects the configuration write
  // without emitting part of a byte; once it can accept, both a byte write
  // and the register-width write covering low emerg_wr emit exactly that byte.
  #expect(!bridge.write(address: base + 264, width: 1, value: 33))
  #expect(host.output.isEmpty)
  host.writable = true
  #expect(bridge.write(address: base + 264, width: 1, value: 33))
  #expect(bridge.write(address: base + 264, width: 4, value: 66))
  #expect(host.output == [33, 66])
  #expect(!bridge.write(address: base + 256, width: 2, value: 20))
  #expect(!bridge.write(address: base + 265, width: 1, value: 1))
  #expect(host.output == [33, 66])

  // The driver can negotiate SIZE and EMERG_WRITE beside VERSION_1.
  func put(_ at: UInt64, _ width: Int, _ value: UInt64) -> Bool {
    bridge.write(address: base + at, width: width, value: value)
  }
  let offered = try #require(bridge.read(address: base + 4, width: 4))
  #expect(offered & 0x5 == 0x5)
  try #require(put(20, 1, 1) && put(20, 1, 3))
  try #require(put(8, 4, 0) && put(12, 4, 0x5))
  try #require(put(8, 4, 1) && put(12, 4, 1))
  #expect(put(20, 1, 11))
  #expect(device.function.common.transport.accepted & 0x5 == 0x5)
}

@Test func guestConsoleResizeInterruptsAndTravelsThroughStoppedState() throws {
  let host = Port()
  let device = try #require(VirtioConsole(queueSize: 4, vectors: 2, host: host))
  let base: UInt64 = 0xc000_0000
  let bridge = try #require(VirtioPCIBridge(aperture: .init(base: base, length: 1 << 20)))
  try #require(bridge.install(device.function, slot: 0))
  func put(_ at: UInt64, _ width: Int, _ value: UInt64) -> Bool {
    bridge.write(address: base + at, width: width, value: value)
  }
  try #require(bridge.configWrite(offset: 16, width: 4, value: base))
  try #require(bridge.configWrite(offset: 4, width: 2, value: 6))
  try #require(put(20, 1, 1) && put(20, 1, 3) && put(8, 4, 1) && put(12, 4, 1))
  try #require(put(20, 1, 11) && put(20, 1, 15))

  let generation = try #require(bridge.read(address: base + 21, width: 1))
  #expect(device.resize(columns: 132, rows: 43))
  #expect(device.columns == 132 && device.rows == 43)
  #expect(bridge.read(address: base + 256, width: 2) == 132)
  #expect(bridge.read(address: base + 258, width: 2) == 43)
  let changedGeneration = try #require(bridge.read(address: base + 21, width: 1))
  #expect(changedGeneration == generation &+ 1)
  #expect(device.resize(columns: 132, rows: 43))
  #expect(bridge.read(address: base + 21, width: 1) == changedGeneration)
  #expect(host.line)
  #expect(bridge.read(address: base + 64, width: 1) == 2)
  #expect(!host.line)

  let state = try #require(device.function.stoppedState())
  let restoredHost = Port()
  let restored = try #require(VirtioConsole(queueSize: 4, vectors: 2, host: restoredHost))
  #expect(restored.function.restoreStoppedState(state))
  #expect(restored.columns == 132 && restored.rows == 43)
  #expect(restored.function.stoppedState() == state)

  // Device reset drains the queues but cannot discard host input: a terminal
  // that is still 132x43 remains the size the reinitialized device publishes.
  #expect(put(20, 1, 0))
  #expect(device.columns == 132 && device.rows == 43)
}

@Test func guestConsoleAcceptsPreResizeStoppedStateFormat() throws {
  let host = Port()
  let donor = try #require(
    VirtioConsole(queueSize: 4, vectors: 2, host: host, columns: 99, rows: 31))

  // Before geometry travelled in the model payload, an extended console
  // record was only a counted fixed queue record and the waiting mask. Such
  // a record necessarily belongs to a device whose size was still the size
  // it was constructed with, so restoration is exact only against the same
  // construction.
  var positions = StateWriter()
  positions.bytes += encodeQueues([nil, nil], master: false)
  var model = StateWriter()
  model.put(counted: positions.bytes)
  model.put(UInt64(0), 1)
  var record = StateWriter()
  record.put(UInt64(1), 1)
  donor.function.encodeTransport(into: &record)
  record.put(counted: model.bytes)

  let restoredHost = Port()
  let restored = try #require(
    VirtioConsole(queueSize: 4, vectors: 2, host: restoredHost, columns: 99, rows: 31))
  #expect(restored.function.restoreStoppedState(record.bytes))
  #expect(restored.columns == 99 && restored.rows == 31)

  var malformedModel = StateWriter()
  malformedModel.put(counted: positions.bytes + [0])
  malformedModel.put(UInt64(0), 1)
  var malformed = StateWriter()
  malformed.put(UInt64(1), 1)
  donor.function.encodeTransport(into: &malformed)
  malformed.put(counted: malformedModel.bytes)
  #expect(!restored.function.restoreStoppedState(malformed.bytes))
}
