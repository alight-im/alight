import Testing

@testable import TVMM

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private final class VsockPort: QueueTestRAM, VsockHost {
  let ram = GuestAperture(base: 0, length: 4096)
  var rxPackets: [[UInt8]] = []
  var txPackets: [[UInt8]] = []
  var transmitAnswer: VsockIoAnswer = .completed
  var transmitAttempts = 0
  var events: [UInt32] = []
  var waiting: [(Int, Bool)] = []
  var pinCount = 0
  var resetCount = 0
  var master = false
  var line = false
  var pinned = false
  var recordTransmissions = true

  func pin(queue: Int, layout: SplitQueueLayout) -> Bool {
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
  func readByte(_ address: UInt64) -> UInt8 { bytes[Int(address)] }
  func writeByte(_ address: UInt64, _ value: UInt8) {
    #expect(pinned)
    bytes[Int(address)] = value
  }
  var messagesAccepted: [Bool] = []
  func guestAccepted(seqpacket: Bool) { messagesAccepted.append(seqpacket) }
  func receivePacket(maximumBytes: Int) -> VsockPacketAnswer {
    guard !rxPackets.isEmpty else { return .wait }
    return .packet(rxPackets.removeFirst())
  }
  func transmitPacket(_ packet: [UInt8]) -> VsockIoAnswer {
    transmitAttempts += 1
    if transmitAnswer == .completed && recordTransmissions { txPackets.append(packet) }
    return transmitAnswer
  }
  func receiveEvent() -> VsockEventAnswer {
    guard !events.isEmpty else { return .wait }
    return .event(events.removeFirst())
  }
  func schedule(queue: Int, waiting: Bool) {
    self.waiting.append((queue, waiting))
  }
  func inject(message: UInt64, data: UInt32) -> Bool { false }
  func setINTx(asserted: Bool) { line = asserted }
}

private func appendLE(_ value: UInt64, width: Int, to bytes: inout [UInt8]) {
  for index in 0..<width { bytes.append(UInt8(truncatingIfNeeded: value >> (index * 8))) }
}

private func vsockPacket(
  source: UInt64 = 2, destination: UInt64 = 3, sourcePort: UInt32 = 1000,
  destinationPort: UInt32 = 2000, type: UInt16 = 1, operation: UInt16 = 5,
  flags: UInt32 = 0, payload: [UInt8] = [0xaa, 0xbb, 0xcc]
) -> [UInt8] {
  var bytes: [UInt8] = []
  appendLE(source, width: 8, to: &bytes)
  appendLE(destination, width: 8, to: &bytes)
  appendLE(UInt64(sourcePort), width: 4, to: &bytes)
  appendLE(UInt64(destinationPort), width: 4, to: &bytes)
  appendLE(UInt64(payload.count), width: 4, to: &bytes)
  appendLE(UInt64(type), width: 2, to: &bytes)
  appendLE(UInt64(operation), width: 2, to: &bytes)
  appendLE(UInt64(flags), width: 4, to: &bytes)
  appendLE(65_536, width: 4, to: &bytes)
  appendLE(0, width: 4, to: &bytes)
  bytes.append(contentsOf: payload)
  return bytes
}

private func writeVsockBytes(_ host: VsockPort, _ address: UInt64, _ contents: [UInt8]) {
  for (index, byte) in contents.enumerated() { host.bytes[Int(address) + index] = byte }
}

@Test func virtioVsockPublishesGuestCidAndFeatureProfile() throws {
  let host = VsockPort()
  let cid: UInt64 = 0x0102_0304
  let device = try #require(
    VirtioVsock(queueSize: 8, vectors: 5, guestCid: cid, seqpacket: true, host: host))
  #expect(device.guestCid == cid)
  #expect(device.function.read(256, 8) == cid)
  #expect(
    device.function.common.transport.offered
      == ((1 << 32) | VirtioPCITransportFeature.standardRingFeatures | (1 << 1)))
  #expect(!device.function.write(256, 1, 9))
  let streamOnly = try #require(
    VirtioVsock(queueSize: 8, vectors: 5, guestCid: 3, seqpacket: false, host: host))
  #expect(
    streamOnly.function.common.transport.offered
      == ((1 << 32) | VirtioPCITransportFeature.standardRingFeatures))
  #expect(VirtioVsock(queueSize: 8, vectors: 5, guestCid: 2, seqpacket: true, host: host) == nil)
  #expect(
    VirtioVsock(queueSize: 8, vectors: 5, guestCid: 0xffff_ffff, seqpacket: true, host: host)
      == nil)
  #expect(
    VirtioVsock(queueSize: 8, vectors: 5, guestCid: 0x1_0000_0000, seqpacket: true, host: host)
      == nil)
  #expect(
    VirtioVsock(queueSize: 8, vectors: 5, guestCid: .max, seqpacket: true, host: host) == nil)
}

@Test func virtioVsockWireValidationPreventsSpoofingAndMalformedOperations() {
  let tx = vsockPacket(source: 3, destination: 2)
  #expect(
    VirtioVsock.validPacket(tx, guestCid: 3, transmittedByGuest: true, seqpacketAccepted: false))
  #expect(
    !VirtioVsock.validPacket(
      vsockPacket(source: 2, destination: 2), guestCid: 3, transmittedByGuest: true,
      seqpacketAccepted: false))
  #expect(
    !VirtioVsock.validPacket(tx, guestCid: 3, transmittedByGuest: false, seqpacketAccepted: false))
  #expect(
    !VirtioVsock.validPacket(
      vsockPacket(source: 0x1_0000_0003, destination: 2), guestCid: 3,
      transmittedByGuest: true, seqpacketAccepted: false))
  #expect(
    !VirtioVsock.validPacket(
      vsockPacket(source: 3, destination: 0xffff_ffff), guestCid: 3,
      transmittedByGuest: true, seqpacketAccepted: false))
  #expect(
    VirtioVsock.validPacket(
      vsockPacket(source: 2, destination: 3), guestCid: 3, transmittedByGuest: false,
      seqpacketAccepted: false))

  var badLength = tx
  badLength[24] = badLength[24] &+ 1
  #expect(
    !VirtioVsock.validPacket(
      badLength, guestCid: 3, transmittedByGuest: true, seqpacketAccepted: false))
  #expect(
    !VirtioVsock.validPacket(
      vsockPacket(source: 3, destination: 2, operation: 0), guestCid: 3,
      transmittedByGuest: true, seqpacketAccepted: false))
  #expect(
    !VirtioVsock.validPacket(
      vsockPacket(source: 3, destination: 2, flags: 1), guestCid: 3,
      transmittedByGuest: true, seqpacketAccepted: false))
  #expect(
    VirtioVsock.validPacket(
      vsockPacket(source: 3, destination: 2, operation: 4, flags: 3, payload: []), guestCid: 3,
      transmittedByGuest: true, seqpacketAccepted: false))
  #expect(
    !VirtioVsock.validPacket(
      vsockPacket(source: 3, destination: 2, operation: 4, flags: 4, payload: []), guestCid: 3,
      transmittedByGuest: true, seqpacketAccepted: false))

  let seqpacket = vsockPacket(source: 3, destination: 2, type: 2, flags: 3)
  #expect(
    !VirtioVsock.validPacket(
      seqpacket, guestCid: 3, transmittedByGuest: true, seqpacketAccepted: false))
  #expect(
    VirtioVsock.validPacket(
      seqpacket, guestCid: 3, transmittedByGuest: true, seqpacketAccepted: true))
}

@Test func virtioVsockTransmitUsesAtomicHostOwnershipAndExactPacketBytes() {
  let host = VsockPort()
  let packet = vsockPacket(source: 3, destination: 2, payload: Array(0..<32))
  writeVsockBytes(host, 1024, packet)
  let segments = [
    Segment(address: 1024, length: 20, writable: false),
    Segment(address: 1044, length: UInt64(packet.count - 20), writable: false),
  ]
  host.transmitAnswer = .wait
  #expect(
    VirtioVsock.transfer(
      segments: segments, queue: 1, host: host, guestCid: 3, seqpacketAccepted: false)
      == .waitForHost)
  #expect(host.transmitAttempts == 1 && host.txPackets.isEmpty)

  let mutated = vsockPacket(source: 3, destination: 2, payload: Array(repeating: 0x55, count: 32))
  writeVsockBytes(host, 1024, mutated)
  host.transmitAnswer = .completed
  #expect(
    VirtioVsock.transfer(
      segments: segments, queue: 1, host: host, guestCid: 3, seqpacketAccepted: false,
      packetOverride: packet)
      == .complete(0))
  #expect(host.transmitAttempts == 2 && host.txPackets == [packet])
}

@Test func virtioVsockReceiveAndEventQueuesValidateBeforePublication() {
  let host = VsockPort()
  let packet = vsockPacket(source: 2, destination: 3, payload: [1, 2, 3, 4])
  host.rxPackets = [packet]
  let writable = [
    Segment(address: 1024, length: 19, writable: true),
    Segment(address: 1200, length: UInt64(packet.count - 19), writable: true),
  ]
  #expect(
    VirtioVsock.transfer(
      segments: writable, queue: 0, host: host, guestCid: 3, seqpacketAccepted: false)
      == .complete(UInt64(packet.count)))
  for (index, byte) in packet[..<19].enumerated() { #expect(host.bytes[1024 + index] == byte) }
  for (index, byte) in packet[19...].enumerated() { #expect(host.bytes[1200 + index] == byte) }

  host.rxPackets = [vsockPacket(source: 3, destination: 3)]
  #expect(
    VirtioVsock.transfer(
      segments: writable, queue: 0, host: host, guestCid: 3, seqpacketAccepted: false)
      == .invalid)

  host.events = [VirtioVsock.transportResetEvent]
  #expect(
    VirtioVsock.transfer(
      segments: [Segment(address: 1300, length: 4, writable: true)], queue: 2, host: host,
      guestCid: 3, seqpacketAccepted: false)
      == .complete(4))
  #expect(Array(host.bytes[1300...1303]) == [0, 0, 0, 0])
  host.events = [1]
  #expect(
    VirtioVsock.transfer(
      segments: [Segment(address: 1300, length: 4, writable: true)], queue: 2, host: host,
      guestCid: 3, seqpacketAccepted: false)
      == .invalid)
}

@Test func virtioVsockPciRetriesRetainedHeadsWithTheirExactBytes() throws {
  let host = VsockPort()
  let device = try #require(
    VirtioVsock(queueSize: 4, vectors: 5, guestCid: 3, seqpacket: true, host: host))
  let base: UInt64 = 0xc000_0000
  let bridge = try #require(VirtioPCIBridge(aperture: .init(base: base, length: 1 << 20)))
  try #require(bridge.install(device.function, slot: 0))
  func put(_ at: UInt64, _ width: Int, _ value: UInt64) -> Bool {
    bridge.write(address: base + at, width: width, value: value)
  }
  try #require(bridge.configWrite(offset: 16, width: 4, value: base))
  try #require(bridge.configWrite(offset: 4, width: 2, value: 6))
  try #require(
    put(20, 1, 1) && put(20, 1, 3) && put(8, 4, 0) && put(12, 4, 2) && put(8, 4, 1)
      && put(12, 4, 1))
  try #require(put(20, 1, 11))
  try #require(put(22, 2, 0) && put(32, 8, 0) && put(40, 8, 128) && put(48, 8, 256))
  try #require(put(28, 2, 1))
  try #require(put(22, 2, 1) && put(32, 8, 512) && put(40, 8, 640) && put(48, 8, 768))
  try #require(put(28, 2, 1))
  try #require(put(22, 2, 2) && put(32, 8, 1024) && put(40, 8, 1152) && put(48, 8, 1280))
  try #require(put(28, 2, 1) && put(20, 1, 15))
  #expect(host.pinCount == 3)
  // The switch behind the device heard what the guest accepted, once.
  #expect(host.messagesAccepted == [true])

  // One writable RX descriptor at guest byte 2048, one available head.
  host.put(0, 2048, 8)
  host.put(8, 96, 4)
  host.put(12, 2, 2)
  host.put(130, 1, 2)
  #expect(put(4096, 2, 0))
  #expect(host.waiting.count == 1 && host.waiting[0].0 == 0 && host.waiting[0].1)
  #expect(host.load16Acquire(258) == 0)

  // Host readiness, not a second guest kick, retries the same head.
  let packet = vsockPacket(source: 2, destination: 3, payload: [9, 8, 7])
  host.rxPackets = [packet]
  #expect(device.resume(queue: 0))
  #expect(host.load16Acquire(258) == 1)
  #expect(vword(host.bytes, 260, 4) == 0)
  #expect(vword(host.bytes, 264, 4) == UInt64(packet.count))
  #expect(Array(host.bytes[2048..<(2048 + packet.count)]) == packet)
  #expect(host.line)

  // One readable TX descriptor at guest byte 3000. The switch's first refusal
  // consumes nothing, even though the still-uncompleted driver memory may then
  // be overwritten and its descriptor rewritten.
  let txPacket = vsockPacket(source: 3, destination: 2, payload: Array(0..<32))
  writeVsockBytes(host, 3000, txPacket)
  host.put(512, 3000, 8)
  host.put(520, UInt64(txPacket.count), 4)
  host.put(524, 0, 2)
  host.put(642, 1, 2)
  host.transmitAnswer = .wait
  #expect(put(4100, 2, 1))
  #expect(host.transmitAttempts == 1 && host.txPackets.isEmpty)
  #expect(host.waiting.last?.0 == 1 && host.waiting.last?.1 == true)
  #expect(host.load16Acquire(770) == 0)

  let mutated = vsockPacket(source: 3, destination: 2, payload: Array(repeating: 0x55, count: 32))
  writeVsockBytes(host, 3000, mutated)
  writeVsockBytes(host, 3500, mutated)
  host.put(512, 3500, 8)
  host.put(520, UInt64(mutated.count), 4)
  host.transmitAnswer = .completed
  #expect(device.resume(queue: 1))
  #expect(host.transmitAttempts == 2 && host.txPackets == [txPacket])
  #expect(host.load16Acquire(770) == 1)
  #expect(vword(host.bytes, 772, 4) == 0 && vword(host.bytes, 776, 4) == 0)
}

private func vsockTimerNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

private func vsockScaleBatchesAreConstant(_ times: [UInt64], floor: UInt64) -> Bool {
  // Timing noise can only add time. Compare post-warm-up batch minima so a
  // shared-host scheduling burst does not masquerade as algorithmic growth.
  let samples = times.dropFirst()
  guard samples.count >= 4 else { return false }
  let half = samples.count / 2
  guard let early = samples.prefix(half).min(), let late = samples.suffix(half).min()
  else { return false }
  return late <= max(early * 2, floor)
}

/// §1.3/workspace scale rule for §24.3 virtio-vsock: validation and transport
/// of one bounded packet costs proportionally to that packet, not to the
/// number of packets the device has already transported.
@Test func virtioVsockTransportCostDoesNotGrowWithProcessedPackets() {
  let host = VsockPort()
  host.recordTransmissions = false
  let packet = vsockPacket(source: 3, destination: 2, payload: Array(repeating: 42, count: 256))
  writeVsockBytes(host, 1024, packet)
  let segments = [Segment(address: 1024, length: UInt64(packet.count), writable: false)]
  var times: [UInt64] = []
  var completed = 0
  var start = vsockTimerNanoseconds()
  for iteration in 0..<6_000 {
    if VirtioVsock.transfer(
      segments: segments, queue: 1, host: host, guestCid: 3, seqpacketAccepted: false)
      == .complete(0)
    { completed += 1 }
    if (iteration + 1) % 500 == 0 {
      let end = vsockTimerNanoseconds()
      times.append(end - start)
      start = end
    }
  }
  #expect(completed == 6_000)
  print("virtio-vsock transport batch times (ns per 500): \(times)")
  #expect(vsockScaleBatchesAreConstant(times, floor: 500_000))
}

@Test func virtioVsockTellsItsHostWhichKindsOfConnectionTheGuestAccepted() throws {
  let host = VsockPort()
  let device = try #require(
    VirtioVsock(queueSize: 4, vectors: 5, guestCid: 3, seqpacket: true, host: host))
  let base: UInt64 = 0xc000_0000
  let bridge = try #require(VirtioPCIBridge(aperture: .init(base: base, length: 1 << 20)))
  try #require(bridge.install(device.function, slot: 0))
  func put(_ at: UInt64, _ width: Int, _ value: UInt64) -> Bool {
    bridge.write(address: base + at, width: width, value: value)
  }
  try #require(bridge.configWrite(offset: 16, width: 4, value: base))
  try #require(bridge.configWrite(offset: 4, width: 2, value: 6))
  // A driver that takes streams of bytes only: the host hears of nothing.
  try #require(
    put(20, 1, 1) && put(20, 1, 3) && put(8, 4, 0) && put(12, 4, 0) && put(8, 4, 1)
      && put(12, 4, 1) && put(20, 1, 11))
  #expect(host.messagesAccepted.isEmpty)
  // After a reset another driver accepts messages, and a reset ends that.
  try #require(put(20, 1, 0))
  try #require(
    put(20, 1, 1) && put(20, 1, 3) && put(8, 4, 0) && put(12, 4, 2) && put(8, 4, 1)
      && put(12, 4, 1) && put(20, 1, 11))
  #expect(host.messagesAccepted == [true])
  try #require(put(20, 1, 0))
  #expect(host.messagesAccepted == [true, false])
}

@Test func virtioVsockQueueResetCancelsRetainedTransmitAndPermitsReenable() throws {
  let host = VsockPort()
  let device = try #require(
    VirtioVsock(queueSize: 4, vectors: 5, guestCid: 3, seqpacket: true, host: host))
  let base: UInt64 = 0xc000_0000
  let bridge = try #require(VirtioPCIBridge(aperture: .init(base: base, length: 1 << 20)))
  try #require(bridge.install(device.function, slot: 0))
  func put(_ at: UInt64, _ width: Int, _ value: UInt64) -> Bool {
    bridge.write(address: base + at, width: width, value: value)
  }
  try #require(bridge.configWrite(offset: 16, width: 4, value: base))
  try #require(bridge.configWrite(offset: 4, width: 2, value: 6))
  // Seqpacket, VERSION_1 and VIRTIO_F_RING_RESET.
  try #require(
    put(20, 1, 1) && put(20, 1, 3) && put(8, 4, 0) && put(12, 4, 2) && put(8, 4, 1)
      && put(12, 4, 0x101))
  try #require(put(20, 1, 11))
  try #require(put(22, 2, 0) && put(32, 8, 0) && put(40, 8, 128) && put(48, 8, 256))
  try #require(put(28, 2, 1))
  try #require(put(22, 2, 1) && put(32, 8, 512) && put(40, 8, 640) && put(48, 8, 768))
  try #require(put(28, 2, 1))
  try #require(put(22, 2, 2) && put(32, 8, 1024) && put(40, 8, 1152) && put(48, 8, 1280))
  try #require(put(28, 2, 1) && put(20, 1, 15))

  // One readable TX descriptor at guest byte 3000 waits on switch backpressure.
  let txPacket = vsockPacket(source: 3, destination: 2, payload: Array(0..<32))
  writeVsockBytes(host, 3000, txPacket)
  host.put(512, 3000, 8)
  host.put(520, UInt64(txPacket.count), 4)
  host.put(524, 0, 2)
  host.put(642, 1, 2)
  host.transmitAnswer = .wait
  #expect(put(4100, 2, 1))
  #expect(host.transmitAttempts == 1 && host.txPackets.isEmpty)
  #expect(host.load16Acquire(770) == 0)

  // Resetting the transmit queue completes synchronously, disables only that
  // queue and cancels the retained packet. Switch readiness afterwards cannot
  // complete the old epoch's bytes or publish used state.
  try #require(put(22, 2, 1))
  #expect(put(58, 2, 1))
  #expect(bridge.read(address: base + 28, width: 2) == 0)
  #expect(bridge.read(address: base + 58, width: 2) == 0)
  host.transmitAnswer = .completed
  #expect(!device.resume(queue: 1))
  #expect(host.transmitAttempts == 1 && host.txPackets.isEmpty)
  #expect(host.load16Acquire(770) == 0)

  // The driver configures the new epoch as during initial discovery, posts
  // the packet again and the first fresh kick transmits it exactly once.
  try #require(put(24, 2, 4))
  try #require(put(32, 8, 512) && put(40, 8, 640) && put(48, 8, 768))
  try #require(put(28, 2, 1))
  #expect(put(4100, 2, 1))
  #expect(host.transmitAttempts == 2 && host.txPackets == [txPacket])
  #expect(host.load16Acquire(770) == 1)
  #expect(vword(host.bytes, 772, 4) == 0 && vword(host.bytes, 776, 4) == 0)
}
