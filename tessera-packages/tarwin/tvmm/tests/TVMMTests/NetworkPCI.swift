import Testing

@testable import TVMM

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

final class NetPort: QueueTestRAM, NetHost {
  let ram = GuestAperture(base: 0, length: 65_536)

  override init() {
    super.init()
    bytes = Array(repeating: 0, count: 65_536)
  }

  var pinned = false
  var pinQueues: [Int] = []
  var master = false
  var transmitAnswer: NetIoAnswer = .completed
  var receiveAnswer: NetFrameAnswer = .wait
  var transmitCalls = 0
  var packets: [NetTxPacket] = []
  var receiveCalls = 0
  var waiting: [(Int, Bool)] = []
  var line = false

  func pin(queue: Int, layout: SplitQueueLayout) -> Bool {
    pinQueues.append(queue)
    return true
  }
  func reset() -> Bool { true }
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
  func writeByte(_ address: UInt64, _ value: UInt8) {
    #expect(pinned)
    bytes[Int(address)] = value
  }
  func writeBytes(_ address: UInt64, _ contents: ArraySlice<UInt8>) {
    #expect(pinned)
    bytes.replaceSubrange(Int(address)..<(Int(address) + contents.count), with: contents)
  }
  func transmit(_ packet: NetTxPacket) -> NetIoAnswer {
    #expect(pinned)
    transmitCalls += 1
    guard transmitAnswer == .completed else { return transmitAnswer }
    packets.append(packet)
    return .completed
  }
  /// Frames the link has for the guest, in order; `receiveAnswer` when
  /// there are none.
  var incoming: [[UInt8]] = []
  func receiveFrame(maximumBytes: Int) -> NetFrameAnswer {
    receiveCalls += 1
    if !incoming.isEmpty { return .frame(incoming.removeFirst()) }
    return receiveAnswer
  }
  /// Packets of a link that leaves work to the guest; they go before
  /// `incoming`. What the device said it takes each time it asked.
  var incomingPackets: [NetRxPacket] = []
  var offers: [NetRxOffer] = []
  func receivePacket(_ offer: NetRxOffer) -> NetPacketAnswer {
    offers.append(offer)
    if !incomingPackets.isEmpty { return .packet(incomingPackets.removeFirst()) }
    switch receiveFrame(maximumBytes: offer.frameBytes) {
    case .wait: return .wait
    case .frame(let frame): return .packet(NetRxPacket(frame: frame))
    }
  }
  func schedule(queue: Int, waiting: Bool) { self.waiting.append((queue, waiting)) }
  func inject(message: UInt64, data: UInt32) -> Bool { false }
  func setINTx(asserted: Bool) { line = asserted }
}

func netProfile(
  pairs: Int = 1, checksum: Bool = true, tso4: Bool = true, tso6: Bool = true,
  rss: Bool = false, hashReport: Bool = false
) -> VirtioNetProfile {
  VirtioNetProfile(
    mac: [2, 0, 0x54, 0x45, 0x53, 1], mtu: 1500, pairs: pairs, checksum: checksum,
    tso4: tso4, tso6: tso6, rss: rss, hashReport: hashReport)
}

private func writeNetBytes(_ host: NetPort, _ at: Int, _ bytes: [UInt8]) {
  for (index, byte) in bytes.enumerated() { host.bytes[at + index] = byte }
}

private func netHeader(
  flags: UInt8 = 0, gso: UInt8 = 0, headerLength: UInt64 = 0, segmentSize: UInt64 = 0,
  checksumStart: UInt64 = 0, checksumOffset: UInt64 = 0
) -> [UInt8] {
  var bytes = [UInt8](repeating: 0, count: 12)
  bytes[0] = flags
  bytes[1] = gso
  bytes[2] = UInt8(headerLength & 255)
  bytes[3] = UInt8(headerLength >> 8)
  bytes[4] = UInt8(segmentSize & 255)
  bytes[5] = UInt8(segmentSize >> 8)
  bytes[6] = UInt8(checksumStart & 255)
  bytes[7] = UInt8(checksumStart >> 8)
  bytes[8] = UInt8(checksumOffset & 255)
  bytes[9] = UInt8(checksumOffset >> 8)
  return bytes
}

/// An untagged IPv4 TCP or UDP frame in the exact header shape the
/// transmit parser accepts. Checksums and length values are not the
/// parser's evidence for segmentation, so zeroes are sufficient here.
private func ipv4TransmitFrame(transport: UInt8, payloadBytes: Int = 100) -> [UInt8] {
  let transportBytes = transport == 6 ? 20 : 8
  var frame = [UInt8](repeating: 0, count: 14 + 20 + transportBytes + payloadBytes)
  frame[12] = 0x08
  frame[14] = 0x45
  frame[23] = transport
  let total = 20 + transportBytes + payloadBytes
  frame[16] = UInt8(total >> 8)
  frame[17] = UInt8(truncatingIfNeeded: total)
  if transport == 6 { frame[34 + 12] = 0x50 }
  for index in 0..<payloadBytes {
    frame[14 + 20 + transportBytes + index] = UInt8(truncatingIfNeeded: index)
  }
  return frame
}

@Test func virtioNetAutomaticSteeringReselectsAnotherQueueWhenTheDestinationIsReset() {
  var steering = NetSteering()
  let frame = ipv4TransmitFrame(transport: 6)
  #expect(steering.pair(for: frame, active: 2, usable: { _ in true }) == 0)

  steering.sent(frame, pair: 1)
  #expect(steering.pair(for: frame, active: 2, usable: { _ in true }) == 1)
  // With receive pair one being reset, pair zero is the only other active
  // queue. With every active queue being reset, the packet has no destination.
  #expect(steering.pair(for: frame, active: 2, usable: { $0 == 0 }) == 0)
  #expect(steering.pair(for: frame, active: 2, usable: { _ in false }) == nil)

  // Non-flow frames have no flow-order constraint, but reselection is still
  // deterministic for one frame and excludes the reset destination.
  var arp = [UInt8](repeating: 0, count: 60)
  arp[12] = 0x08
  arp[13] = 0x06
  arp[59] = 1
  let reselected = steering.pair(for: arp, active: 4, usable: { $0 != 0 })
  #expect(reselected != nil && reselected != 0 && reselected! < 4)
  #expect(steering.pair(for: arp, active: 4, usable: { $0 != 0 }) == reselected)
}

@Test func virtioNetTransmitCompletesChecksumAndRetriesAtomically() throws {
  let host = NetPort()
  var command = netHeader(flags: 1, checksumStart: 0, checksumOffset: 0)
  command.append(contentsOf: (0..<16).map(UInt8.init))
  writeNetBytes(host, 1024, command)
  let chain = [Segment(address: 1024, length: UInt64(command.count), writable: false)]

  host.transmitAnswer = .wait
  #expect(
    VirtioNet.transfer(
      segments: chain, host: host, profile: netProfile(), acceptedFeatures: 1)
      == .waitForHost)
  #expect(host.transmitCalls == 1 && host.packets.isEmpty)

  host.transmitAnswer = .completed
  #expect(
    VirtioNet.transfer(
      segments: chain, host: host, profile: netProfile(), acceptedFeatures: 1)
      == .complete(0))
  try #require(host.packets.count == 1)
  let packet = host.packets[0]
  #expect(packet.frame.count == 16)
  #expect(packet.frame[0] == 199 && packet.frame[1] == 191)
  #expect(packet.checksumStart == .max && packet.gsoType == 0)

  // NEEDS_CSUM is driver-visible only after the checksum feature negotiation.
  #expect(
    VirtioNet.transfer(
      segments: chain, host: host, profile: netProfile(), acceptedFeatures: 0)
      == .invalid)
}

@Test func virtioNetTransmitRejectsTheReceiveOnlyNumBuffersField() throws {
  let host = NetPort()
  var command = netHeader()
  command.append(contentsOf: Array(repeating: 0, count: 14))
  command[10] = 1
  writeNetBytes(host, 1024, command)
  let chain = [Segment(address: 1024, length: UInt64(command.count), writable: false)]
  #expect(
    VirtioNet.transfer(segments: chain, host: host, profile: netProfile(), acceptedFeatures: 0)
      == .invalid)

  command[10] = 0
  writeNetBytes(host, 1024, command)
  #expect(
    VirtioNet.transfer(segments: chain, host: host, profile: netProfile(), acceptedFeatures: 0)
      == .complete(0))

  // Undefined transmit flag bits are ignored for future extension; the two
  // receive-only meanings already assigned are malformed transmit input.
  command[0] = 0x80
  writeNetBytes(host, 1024, command)
  #expect(
    VirtioNet.transfer(segments: chain, host: host, profile: netProfile(), acceptedFeatures: 0)
      == .complete(0))
  command[0] = 2
  writeNetBytes(host, 1024, command)
  #expect(
    VirtioNet.transfer(segments: chain, host: host, profile: netProfile(), acceptedFeatures: 0)
      == .invalid)
}

@Test func virtioNetTransmitPassesTsoExactlyWithoutSegmentingInTheDevice() throws {
  let host = NetPort()
  let frame = ipv4TransmitFrame(transport: 6)
  var command = netHeader(
    flags: 1, gso: 1, headerLength: 40, segmentSize: 1200,
    checksumStart: 34, checksumOffset: 16)
  command.append(contentsOf: frame)
  writeNetBytes(host, 1024, command)
  let chain = [Segment(address: 1024, length: UInt64(command.count), writable: false)]

  #expect(
    VirtioNet.transfer(
      segments: chain, host: host, profile: netProfile(), acceptedFeatures: 1)
      == .invalid)
  #expect(
    VirtioNet.transfer(
      segments: chain, host: host, profile: netProfile(),
      acceptedFeatures: (1 << 0) | (1 << 11)) == .complete(0))
  try #require(host.packets.count == 1)
  let packet = host.packets[0]
  #expect(packet.gsoType == 1)
  // The supplied hdr_len of 40 is only a hint without GUEST_HDRLEN. The
  // device parses Ethernet/IPv4/TCP itself and publishes the exact 54 bytes.
  #expect(packet.headerLength == 54 && packet.segmentSize == 1200)
  #expect(packet.checksumStart == 34 && packet.checksumOffset == 16)
  #expect(packet.frame == frame)

  // With GUEST_HDRLEN the hint is contractual: the wrong 40 is malformed,
  // while the parsed 54 is accepted byte-for-byte.
  let guestHeaderLength = UInt64(1) << 59
  writeNetBytes(host, 1024, command)
  #expect(
    VirtioNet.transfer(
      segments: chain, host: host, profile: netProfile(),
      acceptedFeatures: (1 << 0) | (1 << 11) | guestHeaderLength) == .invalid)
  var exactCommand = command
  exactCommand[2] = 54
  writeNetBytes(host, 1024, exactCommand)
  #expect(
    VirtioNet.transfer(
      segments: chain, host: host, profile: netProfile(),
      acceptedFeatures: (1 << 0) | (1 << 11) | guestHeaderLength) == .complete(0))
  #expect(host.packets.last?.headerLength == 54)

  var ecn = command
  ecn[1] = 0x81
  writeNetBytes(host, 1024, ecn)
  #expect(
    VirtioNet.transfer(
      segments: chain, host: host, profile: netProfile(),
      acceptedFeatures: (1 << 0) | (1 << 11)) == .invalid)
  #expect(
    VirtioNet.transfer(
      segments: chain, host: host, profile: netProfile(),
      acceptedFeatures: (1 << 0) | (1 << 11) | (1 << 13)) == .complete(0))
  try #require(host.packets.count == 3)
  #expect(host.packets[2].gsoType == 0x81)
}

@Test func virtioNetTransmitPassesUdpSegmentationExactlyAndRejectsTcpEcnOnIt() throws {
  let host = NetPort()
  let frame = ipv4TransmitFrame(transport: 17)
  var command = netHeader(
    flags: 1, gso: 5, headerLength: 42, segmentSize: 1200,
    checksumStart: 34, checksumOffset: 6)
  command.append(contentsOf: frame)
  writeNetBytes(host, 1024, command)
  let chain = [Segment(address: 1024, length: UInt64(command.count), writable: false)]
  let checksum: UInt64 = 1
  let uso: UInt64 = 1 << 56

  // UDP segmentation is authorized by HOST_USO plus CSUM alone. The
  // device does not invent a family split for transmit because virtio
  // specifies one host bit covering both IPv4 and IPv6.
  #expect(
    VirtioNet.transfer(
      segments: chain, host: host, profile: netProfile(), acceptedFeatures: checksum)
      == .invalid)
  #expect(
    VirtioNet.transfer(
      segments: chain, host: host, profile: netProfile(), acceptedFeatures: checksum | uso)
      == .complete(0))
  try #require(host.packets.count == 1)
  let packet = host.packets[0]
  #expect(packet.gsoType == 5)
  #expect(packet.headerLength == 42 && packet.segmentSize == 1200)
  #expect(packet.checksumStart == 34 && packet.checksumOffset == 6)
  #expect(packet.frame == frame)

  // The high GSO bit is TCP ECN, not a UDP variant. UDP_L4 carrying it is
  // invalid even when HOST_ECN was negotiated.
  command[1] = 0x85
  writeNetBytes(host, 1024, command)
  #expect(
    VirtioNet.transfer(
      segments: chain, host: host, profile: netProfile(),
      acceptedFeatures: checksum | uso | (1 << 13)) == .invalid)
}

@Test func virtioNetNegotiationRejectsFeatureSetsMissingTheirDependencies() throws {
  let host = NetPort()
  let profile = VirtioNetProfile(
    mac: [2, 0, 0x54, 0x45, 0x53, 1], mtu: 1500, pairs: 1, checksum: true,
    tso4: true, tso6: true, receiveChecksum: true, receiveTso4: true,
    receiveTso6: true, receiveEcn: true, receiveUso4: true, receiveUso6: true,
    hostUso: true, hostEcn: true)
  let device = try #require(VirtioNet(queueSize: 4, vectors: 8, profile: profile, host: host))
  // USO follows virtio's split dependency shape: transmit HOST_USO depends
  // on host checksum offload; receive GUEST_USO4/6 depends on GUEST_CSUM.
  #expect(!device.validateFeatures(1 << 56))
  #expect(device.validateFeatures(1 | (1 << 56)))
  #expect(!device.validateFeatures(1 << 54) && !device.validateFeatures(1 << 55))
  #expect(device.validateFeatures(2 | (1 << 54)) && device.validateFeatures(2 | (1 << 55)))
  // Exact transmit header length has no virtio feature dependency of its
  // own, although it only changes behavior once segmentation is negotiated.
  #expect(device.validateFeatures(UInt64(1) << 59))
  #expect(device.validateFeatures(1 | (1 << 11) | (UInt64(1) << 59)))
  #expect(device.validateFeatures(1 | (1 << 56) | (UInt64(1) << 59)))
  let base: UInt64 = 0xc000_0000
  let bridge = try #require(VirtioPCIBridge(aperture: .init(base: base, length: 1 << 20)))
  try #require(bridge.install(device.function, slot: 0))
  func put(_ at: UInt64, _ width: Int, _ value: UInt64) -> Bool {
    bridge.write(address: base + at, width: width, value: value)
  }
  try #require(bridge.configWrite(offset: 16, width: 4, value: base))
  try #require(bridge.configWrite(offset: 4, width: 2, value: 6))
  try #require(put(20, 1, 1) && put(20, 1, 3))
  try #require(put(8, 4, 0))

  // Guest TSO6 without the guest checksum bit cannot be honored.
  try #require(put(12, 4, 1 << 8))
  try #require(put(8, 4, 1) && put(12, 4, 1))
  #expect(!put(20, 1, 11))

  // Host ECN without either host TSO family cannot be honored either.
  try #require(put(8, 4, 0) && put(12, 4, 1 << 13))
  #expect(!put(20, 1, 11))

  // VLAN filtering and guest announcements are control-queue commands, so
  // their feature bits cannot stand without the control queue itself.
  try #require(put(8, 4, 0) && put(12, 4, (1 << 19) | (1 << 21)))
  #expect(!put(20, 1, 11))

  // The exact dependencies together negotiate.
  try #require(
    put(8, 4, 0)
      && put(12, 4, (1 << 0) | (1 << 11) | (1 << 13) | (1 << 1) | (1 << 8) | (1 << 9)))
  #expect(put(20, 1, 11))
  #expect(device.function.common.transport.accepted & (1 << 13) != 0)
}

@Test func virtioNetQueueRetriesTheRetainedTransmitPacketExactly() throws {
  let host = NetPort()
  let device = try #require(
    VirtioNet(queueSize: 4, vectors: 8, profile: netProfile(), host: host))
  let base: UInt64 = 0xc000_0000
  let bridge = try #require(VirtioPCIBridge(aperture: .init(base: base, length: 1 << 20)))
  try #require(bridge.install(device.function, slot: 0))
  func put(_ at: UInt64, _ width: Int, _ value: UInt64) -> Bool {
    bridge.write(address: base + at, width: width, value: value)
  }
  try #require(bridge.configWrite(offset: 16, width: 4, value: base))
  try #require(bridge.configWrite(offset: 4, width: 2, value: 6))
  try #require(put(20, 1, 1) && put(20, 1, 3))
  try #require(put(8, 4, 0) && put(12, 4, 0x11829))
  try #require(put(8, 4, 1) && put(12, 4, 1))
  try #require(put(20, 1, 11))

  // Transmit queue 1: descriptor table, available ring and used ring.
  try #require(put(22, 2, 1))
  try #require(put(32, 8, 256) && put(40, 8, 320) && put(48, 8, 384))
  try #require(put(28, 2, 1))
  try #require(put(20, 1, 15))
  #expect(host.pinQueues == [1])

  var command = netHeader()
  command.append(contentsOf: Array(repeating: 0x99, count: 60))
  writeNetBytes(host, 1024, command)
  host.put(256, 1024, 8)
  host.put(264, UInt64(command.count), 4)
  host.put(268, 0, 2)
  host.put(270, 0, 2)
  host.put(322, 1, 2)
  host.put(324, 0, 2)

  host.transmitAnswer = .wait
  #expect(put(4100, 2, 1))
  #expect(host.waiting.count == 1 && host.waiting[0].0 == 1 && host.waiting[0].1)
  #expect(host.transmitCalls == 1 && host.packets.isEmpty)
  #expect(host.load16Acquire(386) == 0)

  // The descriptor head is still uncompleted, so the driver may overwrite
  // both the frame bytes and the descriptor table. Definite pre-transfer
  // backpressure means the link already refused the first validated packet;
  // the retry must be that packet, not a reinterpretation of mutated memory.
  var mutated = netHeader()
  mutated.append(contentsOf: Array(repeating: 0x55, count: 60))
  writeNetBytes(host, 1024, mutated)
  writeNetBytes(host, 2048, mutated)
  host.put(256, 2048, 8)
  host.transmitAnswer = .completed
  #expect(device.resume(queue: 1))
  try #require(host.packets.count == 1)
  #expect(host.packets[0].frame.count == 60)
  #expect(host.packets[0].frame.allSatisfy { $0 == 0x99 })
  #expect(host.load16Acquire(386) == 1 && vword(host.bytes, 388, 4) == 0)
  #expect(vword(host.bytes, 392, 4) == 0)
}

@Test func virtioNetPublishesMacStatusMtuAndMultiqueueConfiguration() throws {
  let host = NetPort()
  let device = try #require(
    VirtioNet(queueSize: 8, vectors: 8, profile: netProfile(pairs: 3), host: host))
  #expect(device.pairCount == 3)
  #expect(device.function.read(256, 1) == 2)
  #expect(device.function.read(257, 1) == 0)
  #expect(device.function.read(258, 1) == 0x54)
  #expect(device.function.read(261, 1) == 1)
  #expect(device.function.read(256 + 6, 2) == 1)
  #expect(device.function.read(256 + 8, 2) == 3)
  #expect(device.function.read(256 + 10, 2) == 1500)
  #expect(!device.function.write(256, 1, 9))
  #expect(VirtioNet(queueSize: 8, vectors: 8, profile: netProfile(checksum: false), host: host) == nil)
}

@Test func virtioNetAdditionalPairsRequireNegotiatedMultiqueue() throws {
  let host = NetPort()
  let device = try #require(
    VirtioNet(queueSize: 4, vectors: 8, profile: netProfile(pairs: 2), host: host))
  let base: UInt64 = 0xc000_0000
  let bridge = try #require(VirtioPCIBridge(aperture: .init(base: base, length: 1 << 20)))
  try #require(bridge.install(device.function, slot: 0))
  func put(_ at: UInt64, _ width: Int, _ value: UInt64) -> Bool {
    bridge.write(address: base + at, width: width, value: value)
  }
  try #require(bridge.configWrite(offset: 16, width: 4, value: base))
  try #require(bridge.configWrite(offset: 4, width: 2, value: 6))
  try #require(put(20, 1, 1) && put(20, 1, 3))
  // CSUM, MTU, MAC, HOST_TSO4/6 and STATUS, but deliberately not MQ (bit 22).
  try #require(put(8, 4, 0) && put(12, 4, 0x11829))
  try #require(put(8, 4, 1) && put(12, 4, 1))
  try #require(put(20, 1, 11))
  try #require(put(22, 2, 2))
  try #require(put(32, 8, 256) && put(40, 8, 320) && put(48, 8, 384))
  #expect(!put(28, 2, 1))
  #expect(host.pinQueues.isEmpty)
}


@Test func virtioNetReceiveRetriesAPostedBufferWithoutASecondKick() throws {
  let host = NetPort()
  let device = try #require(
    VirtioNet(queueSize: 4, vectors: 8, profile: netProfile(), host: host))
  let base: UInt64 = 0xc000_0000
  let bridge = try #require(VirtioPCIBridge(aperture: .init(base: base, length: 1 << 20)))
  try #require(bridge.install(device.function, slot: 0))
  func put(_ at: UInt64, _ width: Int, _ value: UInt64) -> Bool {
    bridge.write(address: base + at, width: width, value: value)
  }
  try #require(bridge.configWrite(offset: 16, width: 4, value: base))
  try #require(bridge.configWrite(offset: 4, width: 2, value: 6))
  try #require(put(20, 1, 1) && put(20, 1, 3))
  try #require(put(8, 4, 0) && put(12, 4, 0x11829))
  try #require(put(8, 4, 1) && put(12, 4, 1))
  try #require(put(20, 1, 11))
  try #require(put(22, 2, 0))
  try #require(put(32, 8, 0) && put(40, 8, 64) && put(48, 8, 128))
  try #require(put(28, 2, 1))
  try #require(put(20, 1, 15))
  #expect(host.pinQueues == [0])

  // One writable RX buffer at guest address 1024.
  host.put(0, 1024, 8)
  host.put(8, 100, 4)
  host.put(12, 2, 2)
  host.put(14, 0, 2)
  host.put(66, 1, 1)
  host.receiveAnswer = .wait
  #expect(put(4096, 2, 0))
  #expect(host.waiting.count == 1 && host.waiting[0].0 == 0 && host.waiting[0].1)
  #expect(host.load16Acquire(130) == 0)

  host.incoming = [Array(repeating: 0x66, count: 60)]
  device.linkReady()
  #expect(host.load16Acquire(130) == 1 && vword(host.bytes, 136, 4) == 72)
  #expect(host.bytes[1024 + 10] == 1 && host.bytes[1024 + 12] == 0x66)
  #expect(host.bytes[1024 + 71] == 0x66)
}

private func netTimerNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

private func networkScaleBatchesAreConstant(_ times: [UInt64], floor: UInt64) -> Bool {
  // Timing noise can only add time. Compare post-warm-up batch minima so a
  // shared-host scheduling burst does not masquerade as algorithmic growth.
  let samples = times.dropFirst()
  guard samples.count >= 4 else { return false }
  let half = samples.count / 2
  guard let early = samples.prefix(half).min(), let late = samples.suffix(half).min()
  else { return false }
  return late <= max(early * 2, floor)
}

/// §1.3/workspace scale rule for §24.3 virtio-net: a fixed-size TX packet
/// costs proportionally to its own bytes, not to the number of packets the
/// device has already processed.
@Test func virtioNetTransmitCostDoesNotGrowWithProcessedPackets() {
  let host = NetPort()
  var command = netHeader()
  command.append(contentsOf: Array(repeating: 33, count: 512))
  writeNetBytes(host, 1024, command)
  let chain = [Segment(address: 1024, length: UInt64(command.count), writable: false)]
  var times: [UInt64] = []
  var completed = 0
  var start = netTimerNanoseconds()
  for iteration in 0..<6_000 {
    if VirtioNet.transfer(
      segments: chain, host: host, profile: netProfile(), acceptedFeatures: 0)
      == .complete(0)
    { completed += 1 }
    if (iteration + 1) % 500 == 0 {
      let end = netTimerNanoseconds()
      times.append(end - start)
      start = end
    }
  }
  #expect(completed == 6_000)
  print("virtio-net transmit batch times (ns per 500): \(times)")
  #expect(networkScaleBatchesAreConstant(times, floor: 500_000))
}
