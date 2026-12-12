import Testing

@testable import TVMM

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

// §24.3 virtio-net "Multi-queue" (VM-049): the control virtqueue, the
// pairs a driver takes, where the device puts what it receives and what
// it lets through. Every test drives the device as a driver does, through
// the function's registers and split queues in guest memory.

let netStation: [UInt8] = [2, 0, 0x54, 0x45, 0x53, 1]
let netPeer: [UInt8] = [2, 0, 0x54, 0x45, 0x53, 0xfe]

/// A driver for one virtio-net function: negotiation, queue placement,
/// chains and kicks.
final class NetDriver {
  let host = NetPort()
  let device: VirtioNet
  let bridge: VirtioPCIBridge
  let base: UInt64 = 0xc000_0000
  let size: UInt64 = 16
  private var nextDescriptor: [Int: UInt64] = [:]
  private var posted: [Int: UInt64] = [:]
  private var data: UInt64 = 0x4000
  private(set) var headerBytes = 12

  /// Bits 0, 3, 5, 11, 12 and 16 are what a driver of the plain device takes.
  static let plain: UInt64 = 0x11829
  static let controlGuestOffloads: UInt64 = 1 << 2
  static let control: UInt64 = 1 << 17
  static let receiveModes: UInt64 = 1 << 18
  static let vlan: UInt64 = 1 << 19
  static let receiveExtra: UInt64 = 1 << 20
  static let guestAnnounce: UInt64 = 1 << 21
  static let multiqueue: UInt64 = 1 << 22
  static let stationAddress: UInt64 = 1 << 23
  static let hashReport: UInt64 = 1 << 57
  static let rss: UInt64 = 1 << 60
  static let everything =
    plain | controlGuestOffloads | control | receiveModes | vlan | receiveExtra | guestAnnounce
    | multiqueue | stationAddress

  var controlQueue: Int { device.pairCount * 2 }

  init(pairs: Int, profile: VirtioNetProfile? = nil) throws {
    device = try #require(
      VirtioNet(
        queueSize: 16, vectors: 8, profile: profile ?? netProfile(pairs: pairs), host: host))
    bridge = try #require(VirtioPCIBridge(aperture: .init(base: base, length: 1 << 20)))
    try #require(bridge.install(device.function, slot: 0))
    try #require(bridge.configWrite(offset: 16, width: 4, value: base))
    try #require(bridge.configWrite(offset: 4, width: 2, value: 6))
  }

  func register(_ at: UInt64, _ width: Int, _ value: UInt64) -> Bool {
    bridge.write(address: base + at, width: width, value: value)
  }

  private func queueBase(_ queue: Int) -> UInt64 { 0x1000 + UInt64(queue) * 0x200 }

  /// Negotiate, place every queue the features give and start the device.
  func start(features wanted: UInt64 = NetDriver.everything) throws {
    // A device of one pair does not offer multi-queue.
    let features = device.pairCount > 1 ? wanted : wanted & ~Self.multiqueue
    try #require(register(20, 1, 1) && register(20, 1, 3))
    try #require(register(8, 4, 0) && register(12, 4, features & 0xffff_ffff))
    try #require(register(8, 4, 1) && register(12, 4, (features >> 32) | 1))
    try #require(register(20, 1, 11))
    headerBytes = features & Self.hashReport != 0 ? 20 : 12
    var queues = features & (Self.multiqueue | Self.rss) != 0 ? Array(0..<controlQueue) : [0, 1]
    if features & Self.control != 0 { queues.append(controlQueue) }
    for queue in queues {
      let at = queueBase(queue)
      try #require(register(22, 2, UInt64(queue)))
      try #require(register(32, 8, at) && register(40, 8, at + 0x100) && register(48, 8, at + 0x140))
      try #require(register(28, 2, 1))
    }
    try #require(register(20, 1, 15))
  }

  /// Guest memory for a buffer.
  func allocate(_ count: Int) -> UInt64 {
    defer { data += UInt64(count + 15) & ~15 }
    return data
  }

  /// Make one chain available on a queue; the first descriptor's index.
  @discardableResult
  func post(_ queue: Int, _ spans: [(address: UInt64, length: Int, writable: Bool)]) -> UInt64 {
    let at = queueBase(queue)
    let head = nextDescriptor[queue, default: 0] % size
    for (index, span) in spans.enumerated() {
      let slot = (head + UInt64(index)) % size
      let last = index + 1 == spans.count
      host.put(at + slot * 16, span.address, 8)
      host.put(at + slot * 16 + 8, UInt64(span.length), 4)
      host.put(at + slot * 16 + 12, (last ? 0 : 1) | (span.writable ? 2 : 0), 2)
      host.put(at + slot * 16 + 14, last ? 0 : (slot + 1) % size, 2)
    }
    nextDescriptor[queue] = head + UInt64(spans.count)
    let count = posted[queue, default: 0]
    host.put(at + 0x100 + 4 + (count % size) * 2, head, 2)
    posted[queue] = count + 1
    host.put(at + 0x100 + 2, (count + 1) & 0xffff, 2)
    return head
  }

  @discardableResult func kick(_ queue: Int) -> Bool {
    register(4096 + UInt64(queue) * 4, 2, UInt64(queue))
  }

  /// How many chains the device has given back on a queue.
  func used(_ queue: Int) -> Int { Int(host.load16Acquire(queueBase(queue) + 0x140 + 2)) }
  /// The length the device wrote for the `index`th chain it gave back.
  func usedLength(_ queue: Int, _ index: Int) -> Int {
    Int(vword(host.bytes, Int(queueBase(queue)) + 0x140 + 4 + (index % Int(size)) * 8 + 4, 4))
  }

  /// A receive buffer for one frame of the device's MTU.
  @discardableResult func postReceive(_ pair: Int, kick kicked: Bool = true) -> UInt64 {
    let buffer = allocate(1600)
    post(pair * 2, [(buffer, 1600, true)])
    if kicked { kick(pair * 2) }
    return buffer
  }

  /// Send one frame on a pair's transmit queue.
  func send(_ frame: [UInt8], pair: Int) throws {
    let bytes = [UInt8](repeating: 0, count: headerBytes) + frame
    let buffer = allocate(bytes.count)
    for (index, byte) in bytes.enumerated() { host.bytes[Int(buffer) + index] = byte }
    let before = used(pair * 2 + 1)
    post(pair * 2 + 1, [(buffer, bytes.count, false)])
    try #require(kick(pair * 2 + 1))
    try #require(used(pair * 2 + 1) == before + 1)
  }

  /// Run one command; the byte the device answered, nil if it gave none.
  func command(_ kind: UInt8, _ code: UInt8, _ payload: [UInt8]) -> UInt8? {
    let bytes = [kind, code] + payload
    let buffer = allocate(bytes.count)
    for (index, byte) in bytes.enumerated() { host.bytes[Int(buffer) + index] = byte }
    let answer = allocate(1)
    host.bytes[Int(answer)] = 0xee
    let before = used(controlQueue)
    var chain: [(address: UInt64, length: Int, writable: Bool)] = [(buffer, 2, false)]
    if !payload.isEmpty { chain.append((buffer + 2, payload.count, false)) }
    chain.append((answer, 1, true))
    post(controlQueue, chain)
    guard kick(controlQueue), used(controlQueue) == before + 1 else { return nil }
    return host.bytes[Int(answer)]
  }

  /// The frame the device wrote into a receive buffer.
  func frame(at buffer: UInt64, length: Int) -> [UInt8] {
    Array(host.bytes[(Int(buffer) + headerBytes)..<(Int(buffer) + length)])
  }

  /// The little-endian hash evidence of an extended receive header.
  func hashEvidence(at buffer: UInt64) -> (value: UInt32, report: UInt16, padding: UInt16) {
    let at = Int(buffer)
    let value = UInt32(vword(host.bytes, at + 12, 4))
    let report = UInt16(vword(host.bytes, at + 16, 2))
    let padding = UInt16(vword(host.bytes, at + 18, 2))
    return (value, report, padding)
  }
}

/// An IPv4 UDP frame of one flow.
private func datagram(
  to destination: [UInt8], from source: [UInt8], sourceAddress: [UInt8],
  destinationAddress: [UInt8], sourcePort: UInt16, destinationPort: UInt16, mark: UInt8 = 0
) -> [UInt8] {
  var frame = destination + source + [0x08, 0x00]
  frame += [0x45, 0, 0, 36, 0, 0, 0, 0, 64, 17, 0, 0] + sourceAddress + destinationAddress
  frame += [UInt8(sourcePort >> 8), UInt8(sourcePort & 255)]
  frame += [UInt8(destinationPort >> 8), UInt8(destinationPort & 255), 0, 16, 0, 0]
  frame += [UInt8](repeating: mark, count: 8)
  return frame
}

private let guestAddress: [UInt8] = [10, 0, 2, 15]
private let routerAddress: [UInt8] = [10, 0, 2, 2]

private func outbound(port: UInt16) -> [UInt8] {
  datagram(
    to: netPeer, from: netStation, sourceAddress: guestAddress, destinationAddress: routerAddress,
    sourcePort: port, destinationPort: 53)
}
private func inbound(port: UInt16, to destination: [UInt8] = netStation, mark: UInt8 = 0) -> [UInt8] {
  datagram(
    to: destination, from: netPeer, sourceAddress: routerAddress, destinationAddress: guestAddress,
    sourcePort: 53, destinationPort: port, mark: mark)
}

/// Add one outer VLAN tag to an Ethernet frame.
private func tagged(_ frame: [UInt8], vlan: UInt16, type: UInt16 = 0x8100) -> [UInt8] {
  Array(frame[0..<12]) + [
    UInt8(type >> 8), UInt8(type & 255), UInt8(vlan >> 8), UInt8(vlan & 255),
  ] + frame[12...]
}

@Test func virtioNetDriverChoosesItsPairsThroughTheControlQueue() throws {
  let driver = try NetDriver(pairs: 3)
  try driver.start()
  #expect(driver.device.activePairs == 1)

  #expect(driver.command(4, 0, [2, 0]) == 0)
  #expect(driver.device.activePairs == 2)
  // None, more than the device has, and a command that is not whole:
  // each is refused and leaves what was set.
  #expect(driver.command(4, 0, [0, 0]) == 1)
  #expect(driver.command(4, 0, [4, 0]) == 1)
  #expect(driver.command(4, 0, [3]) == 1)
  #expect(driver.command(4, 0, [3, 0, 0]) == 1)
  #expect(driver.command(4, 1, [3, 0]) == 1)
  #expect(driver.command(9, 0, []) == 1)
  #expect(driver.device.activePairs == 2)
  #expect(driver.command(4, 0, [3, 0]) == 0)
  #expect(driver.device.activePairs == 3)

  // A reset is a new driver's start: one pair again.
  try #require(driver.register(20, 1, 0))
  #expect(driver.device.activePairs == 1)
}

@Test func virtioNetControlCommandsNeedTheirNegotiatedFeatures() throws {
  // A driver that took the control queue and nothing it carries.
  let driver = try NetDriver(pairs: 2)
  try driver.start(features: NetDriver.plain | NetDriver.control)
  #expect(driver.command(4, 0, [1, 0]) == 1)
  #expect(driver.command(0, 0, [1]) == 1)
  #expect(driver.command(1, 0, [0, 0, 0, 0, 0, 0, 0, 0]) == 1)
  #expect(driver.command(1, 1, [2, 9, 9, 9, 9, 9]) == 1)
  #expect(driver.command(2, 0, [1, 0]) == 1)
  #expect(driver.command(3, 0, []) == 1)
  #expect(driver.command(5, 0, [UInt8](repeating: 0, count: 8)) == 1)
  #expect(driver.device.mac == netStation && driver.device.activePairs == 1)
  // CTRL_GUEST_OFFLOADS and HASH_REPORT are control-queue commands or
  // parameters: neither may be negotiated without the control queue.
  #expect(!driver.device.validateFeatures(NetDriver.plain | NetDriver.controlGuestOffloads))
  #expect(!driver.device.validateFeatures(NetDriver.plain | NetDriver.hashReport))
  #expect(
    driver.device.validateFeatures(
      NetDriver.plain | NetDriver.control | NetDriver.controlGuestOffloads))

  // A driver that did not take the control queue has no such queue, and
  // without it no pair but the first.
  let plain = try NetDriver(pairs: 2)
  try #require(plain.register(20, 1, 1) && plain.register(20, 1, 3))
  try #require(plain.register(8, 4, 0) && plain.register(12, 4, NetDriver.plain | NetDriver.multiqueue))
  try #require(plain.register(8, 4, 1) && plain.register(12, 4, 1))
  // Multi-queue depends on the control queue; FEATURES_OK refuses the
  // combination. Queue configuration is not open in that pre-FEATURES_OK
  // state at all, so neither additional nor control queues can be enabled.
  #expect(!plain.register(20, 1, 11))
  for queue in [2, 4] {
    try #require(plain.register(22, 2, UInt64(queue)))
    #expect(!plain.register(32, 8, 0x1000))
    #expect(!plain.register(40, 8, 0x1100))
    #expect(!plain.register(48, 8, 0x1140))
    #expect(!plain.register(28, 2, 1))
  }
}

@Test func virtioNetReceiveExtraCommandsNeedTheirOwnFeature() throws {
  let driver = try NetDriver(pairs: 1)
  try driver.start(features: NetDriver.plain | NetDriver.control | NetDriver.receiveModes)
  // PROMISC and ALLMULTI are the base CTRL_RX set.
  #expect(driver.command(0, 0, [1]) == 0)
  #expect(driver.command(0, 1, [1]) == 0)
  // The four extended modes are not made available by CTRL_RX alone.
  for command in UInt8(2)...UInt8(5) { #expect(driver.command(0, command, [1]) == 1) }

  let extra = try NetDriver(pairs: 1)
  try extra.start(features: NetDriver.everything)
  for command in UInt8(2)...UInt8(5) { #expect(extra.command(0, command, [1]) == 0) }
}

@Test func virtioNetControlChainWithoutAnAnswerByteStopsTheQueue() throws {
  let driver = try NetDriver(pairs: 2)
  try driver.start()
  let buffer = driver.allocate(4)
  driver.host.bytes[Int(buffer)] = 4
  driver.host.bytes[Int(buffer) + 2] = 2
  driver.post(driver.controlQueue, [(buffer, 4, false)])
  #expect(!driver.kick(driver.controlQueue))
  #expect(driver.used(driver.controlQueue) == 0)
  #expect(driver.device.activePairs == 1)
}

@Test func virtioNetReceivesAFlowOnThePairItWasSentOn() throws {
  let driver = try NetDriver(pairs: 3)
  try driver.start()
  #expect(driver.command(4, 0, [3, 0]) == 0)
  var buffers: [[UInt64]] = [[], [], []]
  for pair in 0..<3 {
    for _ in 0..<3 { buffers[pair].append(driver.postReceive(pair)) }
  }

  try driver.send(outbound(port: 4000), pair: 2)
  try driver.send(outbound(port: 5000), pair: 1)
  #expect(driver.host.packets.count == 2)

  // The answers to both flows and a frame of a flow the guest never sent on.
  driver.host.incoming = [
    inbound(port: 4000, mark: 1), inbound(port: 5000, mark: 2), inbound(port: 6000, mark: 3),
    inbound(port: 4000, mark: 4),
  ]
  driver.device.linkReady()
  #expect(driver.used(0) == 1 && driver.used(2) == 1 && driver.used(4) == 2)
  #expect(driver.frame(at: buffers[2][0], length: driver.usedLength(4, 0)) == inbound(port: 4000, mark: 1))
  #expect(driver.frame(at: buffers[2][1], length: driver.usedLength(4, 1)) == inbound(port: 4000, mark: 4))
  #expect(driver.frame(at: buffers[1][0], length: driver.usedLength(2, 0)) == inbound(port: 5000, mark: 2))
  #expect(driver.frame(at: buffers[0][0], length: driver.usedLength(0, 0)) == inbound(port: 6000, mark: 3))
  #expect(driver.device.receivedFrames == [1, 1, 2])

  // The flow moves with the guest's sender.
  try driver.send(outbound(port: 4000), pair: 1)
  driver.host.incoming = [inbound(port: 4000, mark: 5)]
  driver.device.linkReady()
  #expect(driver.used(2) == 2 && driver.used(4) == 2)

  // With fewer pairs in use, nothing is put on a queue past them.
  #expect(driver.command(4, 0, [1, 0]) == 0)
  driver.host.incoming = [inbound(port: 4000, mark: 6), inbound(port: 5000, mark: 7)]
  driver.device.linkReady()
  #expect(driver.used(0) == 3 && driver.used(2) == 2 && driver.used(4) == 2)
}

@Test func virtioNetQueueResetReselectsAHeldFlowAndPermitsReceiveReenable() throws {
  let driver = try NetDriver(pairs: 2)
  try driver.start(features: NetDriver.everything | VirtioPCITransportFeature.ringReset)
  #expect(driver.command(4, 0, [2, 0]) == 0)
  try driver.send(outbound(port: 4000), pair: 1)

  // The reply's steered receive queue has no buffers, so the frame is held
  // before any ring state for it exists. Pair zero does have a buffer.
  let fallback = driver.postReceive(0)
  driver.host.incoming = [inbound(port: 4000, mark: 7)]
  driver.device.linkReady()
  #expect(driver.used(0) == 0 && driver.used(2) == 0)

  // Resetting the destination receive queue makes automatic steering select
  // another active queue rather than dropping the frame. The frame had not
  // been committed to the old ring epoch and is delivered exactly once.
  try #require(driver.register(22, 2, 2))
  #expect(driver.register(58, 2, 1))
  #expect(driver.bridge.read(address: driver.base + 28, width: 2) == 0)
  driver.device.linkReady()
  #expect(driver.used(0) == 1 && driver.used(2) == 0)
  #expect(driver.frame(at: fallback, length: driver.usedLength(0, 0)) == inbound(port: 4000, mark: 7))

  // Re-enabling queue two is ordinary initial queue configuration. Once its
  // pump exists again, the flow's steering entry still selects pair one.
  let at = UInt64(0x1000 + 2 * 0x200)
  #expect(driver.register(32, 8, at) && driver.register(40, 8, at + 0x100))
  #expect(driver.register(48, 8, at + 0x140) && driver.register(28, 2, 1))
  let restored = driver.postReceive(1)
  driver.host.incoming = [inbound(port: 4000, mark: 8)]
  driver.device.linkReady()
  #expect(driver.used(2) == 1)
  #expect(driver.frame(at: restored, length: driver.usedLength(2, 0)) == inbound(port: 4000, mark: 8))
}

@Test func virtioNetHoldsAFrameForItsQueueAndKeepsOrderAcrossQueues() throws {
  let driver = try NetDriver(pairs: 2)
  try driver.start()
  #expect(driver.command(4, 0, [2, 0]) == 0)
  try driver.send(outbound(port: 4000), pair: 1)
  let first = driver.postReceive(0)

  // The second pair has no buffer: its frame waits, and so does the one
  // behind it, though that one's queue has room.
  driver.host.incoming = [inbound(port: 4000, mark: 1), inbound(port: 7000, mark: 2)]
  driver.device.linkReady()
  #expect(driver.used(0) == 0 && driver.used(2) == 0)
  #expect(driver.host.incoming.count == 1)

  // A buffer on the second pair moves both, with no kick on the first.
  let second = driver.postReceive(1)
  #expect(driver.used(2) == 1 && driver.used(0) == 1)
  #expect(driver.frame(at: second, length: driver.usedLength(2, 0)) == inbound(port: 4000, mark: 1))
  #expect(driver.frame(at: first, length: driver.usedLength(0, 0)) == inbound(port: 7000, mark: 2))
  #expect(driver.host.incoming.isEmpty)
}

@Test func virtioNetBufferTooSmallForAFrameLosesTheFrameNotTheQueue() throws {
  let driver = try NetDriver(pairs: 1)
  try driver.start()
  let small = driver.allocate(64)
  driver.post(0, [(small, 64, true)])
  let large = driver.allocate(1600)
  driver.post(0, [(large, 1600, true)])
  var long = inbound(port: 1)
  long += [UInt8](repeating: 9, count: 400)
  driver.host.incoming = [long, inbound(port: 2, mark: 7)]
  #expect(driver.kick(0))
  #expect(driver.used(0) == 1)
  #expect(driver.frame(at: small, length: driver.usedLength(0, 0)) == inbound(port: 2, mark: 7))
  // The queue still works.
  driver.host.incoming = [inbound(port: 3, mark: 8)]
  driver.device.linkReady()
  #expect(driver.used(0) == 2)
}

@Test func virtioNetPassesOnlyWhatTheDriverAskedFor() throws {
  let driver = try NetDriver(pairs: 1)
  try driver.start()
  let other: [UInt8] = [2, 0, 0x54, 0x45, 0x53, 9]
  let group: [UInt8] = [0x01, 0x00, 0x5e, 0, 0, 0xfb]
  let everyone = [UInt8](repeating: 0xff, count: 6)
  var received = 0

  /// Whether a frame to `destination` reaches the guest. A buffer no
  /// frame was put in stays posted for the next.
  var spare = false
  func reaches(_ destination: [UInt8]) -> Bool {
    if !spare { driver.postReceive(0) }
    driver.host.incoming = [inbound(port: 1, to: destination)]
    driver.device.linkReady()
    let got = driver.used(0) == received + 1
    if got { received += 1 }
    spare = !got
    return got
  }

  #expect(reaches(netStation) && reaches(everyone))
  #expect(!reaches(other) && !reaches(group))

  // The address tables: unicast, then multicast.
  #expect(driver.command(1, 0, [1, 0, 0, 0] + other + [1, 0, 0, 0] + group) == 0)
  #expect(reaches(other) && reaches(group) && reaches(netStation))
  // A table that does not hold what it counts changes nothing.
  #expect(driver.command(1, 0, [2, 0, 0, 0] + other + [0, 0, 0, 0]) == 1)
  #expect(driver.command(1, 0, [0, 0, 0, 0]) == 1)
  #expect(reaches(other))
  #expect(driver.command(1, 0, [0, 0, 0, 0, 0, 0, 0, 0]) == 0)
  #expect(!reaches(other) && !reaches(group))

  // The modes.
  #expect(driver.command(0, 1, [1]) == 0)
  #expect(reaches(group) && !reaches(other))
  #expect(driver.command(0, 3, [1]) == 0)
  #expect(!reaches(group))
  #expect(driver.command(0, 1, [0]) == 0 && driver.command(0, 3, [0]) == 0)
  #expect(driver.command(0, 2, [1]) == 0)
  #expect(reaches(other))
  #expect(driver.command(0, 2, [0]) == 0)
  #expect(driver.command(0, 5, [1]) == 0)
  #expect(!reaches(everyone))
  #expect(driver.command(0, 5, [0]) == 0)
  #expect(driver.command(0, 4, [1]) == 0)
  #expect(!reaches(netStation) && reaches(everyone))
  #expect(driver.command(0, 4, [0]) == 0)
  #expect(driver.command(0, 0, [1]) == 0)
  #expect(reaches(other) && reaches(group))
  #expect(driver.command(0, 0, [0]) == 0)
  #expect(driver.command(0, 0, [2]) == 1 && driver.command(0, 0, []) == 1)
  #expect(!reaches(other))

  // A table longer than the device keeps lets every such address through
  // rather than dropping what the driver asked for.
  var long: [UInt8] = [0x2c, 0x01, 0, 0]
  for index in 0..<300 { long += [2, 1, 0, 0, UInt8(index >> 8), UInt8(index & 255)] }
  #expect(driver.command(1, 0, long + [0, 0, 0, 0]) == 0)
  #expect(reaches(other) && !reaches(group))
}

@Test func virtioNetTakesANewStationAddressFromTheDriver() throws {
  let driver = try NetDriver(pairs: 1)
  try driver.start()
  let renamed: [UInt8] = [2, 0x11, 0x22, 0x33, 0x44, 0x55]
  // A group address is no station's.
  #expect(driver.command(1, 1, [3, 0x11, 0x22, 0x33, 0x44, 0x55]) == 1)
  #expect(driver.command(1, 1, Array(renamed.prefix(5))) == 1)
  #expect(driver.device.mac == netStation)
  #expect(driver.command(1, 1, renamed) == 0)
  #expect(driver.device.mac == renamed)
  for index in 0..<6 {
    #expect(driver.device.function.read(256 + index, 1) == UInt64(renamed[index]))
  }
  // Frames for the new address arrive; those for the old no longer do.
  let buffer = driver.postReceive(0)
  driver.host.incoming = [inbound(port: 1, to: netStation), inbound(port: 2, to: renamed)]
  driver.device.linkReady()
  #expect(driver.used(0) == 1)
  #expect(driver.frame(at: buffer, length: driver.usedLength(0, 0)) == inbound(port: 2, to: renamed))
}

@Test func virtioNetFiltersExactlyTheDriverAdmittedVlans() throws {
  let driver = try NetDriver(pairs: 1)
  try driver.start()
  var received = 0
  var spare = false
  func reaches(_ frame: [UInt8]) -> Bool {
    if !spare { driver.postReceive(0) }
    driver.host.incoming = [frame]
    driver.device.linkReady()
    let got = driver.used(0) == received + 1
    if got { received += 1 }
    spare = !got
    return got
  }

  let plainFrame = inbound(port: 1)
  let admitted = tagged(inbound(port: 2), vlan: 0x123)
  let other = tagged(inbound(port: 3), vlan: 0x124)
  #expect(reaches(plainFrame))
  // Negotiating CTRL_VLAN starts with an empty table: tagged traffic is
  // dropped while untagged traffic is outside the filter.
  #expect(!reaches(admitted) && !reaches(other))
  #expect(driver.command(2, 0, [0x23, 0x01]) == 0)
  #expect(reaches(admitted) && reaches(plainFrame) && !reaches(other))
  // Only the low twelve TCI bits are the identifier; malformed widths and
  // non-VLAN values change nothing.
  #expect(driver.command(2, 0, [0x24]) == 1)
  #expect(driver.command(2, 0, [0, 0x10]) == 1)
  #expect(reaches(admitted))
  #expect(driver.command(2, 1, [0x23, 0x01]) == 0)
  #expect(!reaches(admitted))
  // An 802.1ad outer tag is filtered by the same rule.
  #expect(!reaches(tagged(inbound(port: 4), vlan: 0x123, type: 0x88a8)))
  #expect(driver.command(2, 0, [0x23, 0x01]) == 0)
  #expect(reaches(tagged(inbound(port: 4), vlan: 0x123, type: 0x88a8)))
}

@Test func virtioNetWithoutVlanFilterFeaturePassesTaggedFrames() throws {
  let driver = try NetDriver(pairs: 1)
  try driver.start(features: NetDriver.plain)
  let buffer = driver.postReceive(0)
  let frame = tagged(inbound(port: 9), vlan: 0xfff)
  driver.host.incoming = [frame]
  driver.device.linkReady()
  #expect(driver.used(0) == 1)
  #expect(driver.frame(at: buffer, length: driver.usedLength(0, 0)) == frame)
}

@Test func virtioNetGuestAnnouncementIsStatusUntilAcknowledged() throws {
  let driver = try NetDriver(pairs: 1)
  try driver.start()
  #expect(!driver.device.guestAnnouncementPending)
  #expect(driver.device.requestGuestAnnouncement())
  #expect(driver.device.guestAnnouncementPending)
  let raised = try #require(driver.device.function.read(256 + 6, 1))
  #expect(raised & 2 == 2)
  // The acknowledgement has no payload. A payload or wrong command is an
  // error and cannot accidentally clear the request.
  #expect(driver.command(3, 0, [0]) == 1)
  #expect(driver.device.guestAnnouncementPending)
  #expect(driver.command(3, 1, []) == 1)
  #expect(driver.device.guestAnnouncementPending)
  #expect(driver.command(3, 0, []) == 0)
  #expect(!driver.device.guestAnnouncementPending)
  let cleared = try #require(driver.device.function.read(256 + 6, 1))
  #expect(cleared & 2 == 0)

  let plain = try NetDriver(pairs: 1)
  try plain.start(features: NetDriver.plain | NetDriver.control)
  #expect(!plain.device.requestGuestAnnouncement())
}

@Test func virtioNetStoppedStateCarriesWhatTheDriverSet() throws {
  let driver = try NetDriver(pairs: 2)
  try driver.start()
  let renamed: [UInt8] = [2, 0x11, 0x22, 0x33, 0x44, 0x55]
  let group: [UInt8] = [0x01, 0x00, 0x5e, 0, 0, 0xfb]
  #expect(driver.command(4, 0, [2, 0]) == 0)
  #expect(driver.command(1, 1, renamed) == 0)
  #expect(driver.command(1, 0, [0, 0, 0, 0, 1, 0, 0, 0] + group) == 0)
  #expect(driver.command(0, 5, [1]) == 0)
  #expect(driver.command(2, 0, [0x23, 0x01]) == 0)
  #expect(driver.device.requestGuestAnnouncement())
  // A buffer the device has not looked at yet.
  let buffer = driver.postReceive(0, kick: false)
  let record = try #require(driver.device.function.stoppedState())

  // The same guest memory behind a function no guest has touched.
  let host = NetPort()
  host.bytes = driver.host.bytes
  let device = try #require(
    VirtioNet(queueSize: 16, vectors: 8, profile: netProfile(pairs: 2), host: host))
  try #require(device.function.restoreStoppedState(record))
  #expect(device.activePairs == 2 && device.mac == renamed)
  #expect(device.guestAnnouncementPending)
  #expect(host.pinQueues.sorted() == [0, 1, 2, 3, 4])

  // It filters as the first did, including the admitted VLAN, into the
  // buffer posted before.
  let admittedGroup = tagged(inbound(port: 3, to: group), vlan: 0x123)
  host.incoming = [
    inbound(port: 1, to: netStation), inbound(port: 2, to: [UInt8](repeating: 0xff, count: 6)),
    admittedGroup,
  ]
  device.linkReady()
  #expect(device.receivedFrames == [1, 0])
  #expect(host.incoming.isEmpty)
  #expect(
    Array(host.bytes[(Int(buffer) + 12)..<(Int(buffer) + 12 + admittedGroup.count)])
      == admittedGroup)

  // A record cut short, or one for a device of another shape, is refused.
  let other = try #require(
    VirtioNet(queueSize: 16, vectors: 8, profile: netProfile(pairs: 2), host: NetPort()))
  #expect(!other.function.restoreStoppedState(Array(record.dropLast())))
  let single = try #require(
    VirtioNet(queueSize: 16, vectors: 8, profile: netProfile(pairs: 1), host: NetPort()))
  #expect(!single.function.restoreStoppedState(record))
}

private func controlTimerNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

/// §1.3/workspace scale rule for §24.3 virtio-net multi-queue: steering a
/// frame and passing it through the receive and VLAN filters cost the same
/// however many flows the guest has sent on and however full the tables.
@Test func virtioNetSteeringAndFilterCostDoNotGrowWithFlows() {
  var steering = NetSteering()
  var filter = NetReceiveFilter()
  for index in 0..<NetReceiveFilter.tableLimit {
    filter.unicast.insert(0x0200_0000_0000 | UInt64(index))
  }
  for identifier in 0...0xfff { filter.vlans.insert(UInt16(identifier)) }
  var times: [UInt64] = []
  var accepted = 0
  var steered = 0
  var start = controlTimerNanoseconds()
  for flow in 0..<120_000 {
    let port = UInt16(truncatingIfNeeded: flow)
    let address: [UInt8] = [10, UInt8(flow >> 16), 2, 15]
    let sent = datagram(
      to: netPeer, from: netStation, sourceAddress: address, destinationAddress: routerAddress,
      sourcePort: port, destinationPort: 53)
    let answer = tagged(
      datagram(
        to: netStation, from: netPeer, sourceAddress: routerAddress, destinationAddress: address,
        sourcePort: 53, destinationPort: port), vlan: UInt16(flow & 0xfff))
    steering.sent(sent, pair: 1 + flow % 7)
    if steering.pair(for: answer, active: 8) == 1 + flow % 7 { steered += 1 }
    if filter.vlanAccepts(answer, filtering: true), filter.accepts(answer, station: netStation) {
      accepted += 1
    }
    if (flow + 1) % 10_000 == 0 {
      let end = controlTimerNanoseconds()
      times.append(end - start)
      start = end
    }
  }
  #expect(steered == 120_000 && accepted == 120_000)
  print("virtio-net steering and filter batch times (ns per 10000 flows): \(times)")
  let samples = times.dropFirst()
  let half = samples.count / 2
  let early = samples.prefix(half).min() ?? 0
  let late = samples.suffix(half).min() ?? .max
  #expect(late <= max(early * 2, 2_000_000))
}
