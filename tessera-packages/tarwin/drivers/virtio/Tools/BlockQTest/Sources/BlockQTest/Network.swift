import Darwin
import Foundation
import TarwinDevice
import TarwinIPC
import TarwinNet
import TarwinNetWire
import VirtioGuest
import VirtioNetService

func activeTestMAC(_ nic: DeviceTransport) throws -> [UInt8] {
  guard
    let config = NetConfiguration.snapshot(
      features: nic.features, configBytes: nic.configBytes,
      generation: nic.generation, read: nic.config), config.linkUp == true, config.mtu == 1500
  else { throw Failure("Missing stable NIC identity, carrier or configured MTU") }
  return config.mac
}

func netSubmit(
  _ q: QTest, _ queue: inout SplitQueue, _ memory: QueueMemory, _ id: UInt64, _ packet: NetPacket,
  _ receive: Bool, maximum: UInt32 = 1514
) throws {
  if queue.size == 0 { try q.require(queue.initialize(Int(memory.count)), "Bad net queue size") }
  try q.require(
    submitFrame(
      &queue, id, packet, receive, maximum,
      { addr, bytes in
        for (offset, byte) in bytes.enumerated() { q.write("b", addr + UInt64(offset), byte) }
      },
      { index, addr, length, flags, next in
        let slot = memory.descriptors + UInt64(index) * 16
        q.write("q", slot, addr)
        q.write("l", slot + 8, length)
        q.write("w", slot + 12, flags)
        q.write("w", slot + 14, next)
      },
      { i, head in q.write("w", memory.available + 4 + UInt64(i) * 2, head) },
      { idx in q.write("w", memory.available + 2, idx) }), "Frame was not submitted")
}
func queueCompleted(_ q: QTest, _ queue: inout SplitQueue, _ memory: QueueMemory) throws
  -> UsedBuffer
{
  let end = ContinuousClock.now + .seconds(3)
  while q.read("w", memory.used + 2) == UInt64(queue.consumed) && q.error == nil && .now < end {
    _ = q.send("clock_step 1000000")
    usleep(500)
  }
  guard
    case .completed(let entry) = queue.consume(
      { UInt16(q.read("w", memory.used + 2)) },
      { UInt32(q.read("l", memory.used + 4 + UInt64($0) * 8)) },
      { UInt32(q.read("l", memory.used + 8 + UInt64($0) * 8)) })
  else { throw q.error ?? Failure("Missing used entry at \(memory.used)") }
  return entry
}

/// Both modern NICs attach to the same isolated layer-two fixture.
func testNetwork(_ q: QTest, _ machine: Machine, paddedIPv6: Bool = false) throws {
  func ring(_ index: Int) -> QueueMemory {
    let base = machine.ram + 0x200000 + UInt64(index) * 0x10000
    return QueueMemory(count: 8, descriptors: base, available: base + 4096, used: base + 8192)
  }
  let left = try transport(
    q, machine, type: 1, instance: 0, supported: NetConfiguration.deviceBits,
    queues: [ring(0), ring(1)])
  let right = try transport(
    q, machine, type: 1, instance: 1, supported: NetConfiguration.deviceBits,
    queues: [ring(2), ring(3)])
  let macLeft = try activeTestMAC(left)
  let macRight = try activeTestMAC(right)
  try q.require(macLeft != macRight, "Missing independent MACs")
  let receiveSegmentation = NetReceiveSegmentationCapabilities(features: right.features)
  let rxMaximum: UInt32 = receiveSegmentation.receivesLargeFrames ? 65_550 : 1_514

  let payload = (0..<127).map { UInt8($0) }
  let prefix: [UInt8] = [0x20, 1, 0x0d, 0xb8] + Array(repeating: 0, count: 11)
  let route = UdpRoute(
    family: paddedIPv6 ? .v6 : .v4, source: paddedIPv6 ? prefix + [1] : [192, 0, 2, 1],
    destination: paddedIPv6 ? prefix + [2] : [192, 0, 2, 2], sourcePort: 10001,
    destinationPort: 10002, hops: 64, mtu: 1500)
  var ip = try sendDatagram(route: route, payload: payload)
  if paddedIPv6 {
    // The fixture adds options to the transmitted frame, not to the receive buffer.
    ip.insert(contentsOf: [60, 0, 1, 4, 0, 0, 0, 0, 17, 0, 0, 0, 1, 2, 0, 0], at: 40)
    let n = UInt16(ip.count - 40)
    ip[4] = UInt8(n >> 8)
    ip[5] = UInt8(truncatingIfNeeded: n)
    ip[6] = 0
  }
  let etherType: [UInt8] = paddedIPv6 ? [0x86, 0xdd] : [0x08, 0x00]
  let frame = macRight + macLeft + etherType + ip
  let hex = "0x" + frame.map { String(format: "%02x", $0) }.joined()
  let base = machine.ram + 0x300000
  let rxFrame = base + 4096
  // Large-receive postings need the virtio maximum when guest TSO is
  // negotiated; keep the transmit frame beyond that whole posting.
  let txFrame = base + 0x12000
  let count = UInt32(frame.count)
  let txChannel = try NetworkChannel()
  let rxChannel = try NetworkChannel()
  let rxSlots = UnsafeMutableBufferPointer<RxSlot>.allocate(capacity: 1)
  let txSlots = UnsafeMutableBufferPointer<TxSlot>.allocate(capacity: 1)
  let flows = UnsafeMutableBufferPointer<TxFlow>.allocate(capacity: 1)
  rxSlots.initialize(repeating: RxSlot())
  txSlots.initialize(repeating: TxSlot())
  flows.initialize(repeating: TxFlow())
  defer {
    rxSlots.deinitialize()
    rxSlots.deallocate()
    txSlots.deinitialize()
    txSlots.deallocate()
    flows.deinitialize()
    flows.deallocate()
  }
  var inbound = InterfaceRxQueue(queue: 0, maximum: rxMaximum, slots: rxSlots)!
  var outbound = InterfaceTxQueue(packets: txSlots, flows: flows)
  var endpoint = UdpEndpoint(
    process: 91, family: route.family, port: route.destinationPort, limit: 1)
  endpoint.local = route.destination
  endpoint.peer = route.source
  endpoint.peerPort = route.sourcePort
  endpoint.interfaceId = 3
  let dst = RegisteredReceive(process: 91, key: 23, memory: 92, offset: 0, length: 256)
  try q.require(
    endpoint.post(dst) { $0 == 91 && $1 == 92 && $2 == 0 && $3 == 256 },
    "Client receive pin rejected")
  _ = q.send("memset \(rxFrame) \(rxMaximum) 0xac")
  var record = RingRecord()
  guard case .transferred = inbound.post(pin: 71, iova: rxFrame, ring: &rxChannel.requests),
    case .transferred = rxChannel.service.pop(into: &record),
    let read = prepareNetFrame(
      record, epoch: inbound.epoch, queue: 0, direction: .receive, maximum: rxMaximum, header: base,
      receiveChecksum: right.features & virtioNetGuestChecksumFeature != 0,
      receiveSegmentation: receiveSegmentation,
      grant: { $0 == rxFrame && $1 == rxMaximum && $2 })
  else { throw Failure("Receive credit did not reach driver") }
  var rx = SplitQueue()
  var tx = SplitQueue()
  try netSubmit(q, &rx, ring(2), read.request.id, read.packet, true, maximum: rxMaximum)
  right.notify(0)
  _ = q.send("write \(txFrame) \(count) \(hex)")
  let packet = TxPacket(
    process: 81, flow: 82, memory: 83, offset: 0, bytes: count, notBefore: 100, background: false)
  let key = outbound.enqueue(
    packet, allowed: { $0 == 81 && $1 == 82 },
    pin: { p, m, o, n in p == 81 && m == 83 && o == 0 && n == count ? 84 : 0 })
  let map: (UInt64, UInt64, UInt64, UInt32) -> UInt64? = { e, k, p, n in
    e == 1 && k == key && p == 84 && n == count ? txFrame : nil
  }
  guard key != 0,
    outbound.publish(queue: 1, now: 99, congested: false, iova: map, ring: &txChannel.requests)
      == nil,
    case .transferred = outbound.publish(
      queue: 1, now: 100, congested: false, iova: map, ring: &txChannel.requests),
    case .transferred = txChannel.service.pop(into: &record),
    let write = prepareNetFrame(
      record, epoch: outbound.epoch, queue: 1, direction: .transmit, maximum: 1514,
      header: base + 8192, transmitChecksum: left.features & virtioNetChecksumFeature != 0,
      transmitSegmentation: NetSegmentationCapabilities(features: left.features),
      read: { address, bytes in
        address == txFrame ? (0..<Int(bytes)).map { UInt8(q.read("b", address + UInt64($0))) } : nil
      },
      grant: { $0 == txFrame && $1 == count && !$2 })
  else { throw Failure("Paced transmit did not reach driver") }
  try netSubmit(q, &tx, ring(1), write.request.id, write.packet, false)
  left.notify(1)
  let sent = try queueCompleted(q, &tx, ring(1))
  let received = try queueCompleted(q, &rx, ring(2))
  guard let txDone = write.complete(cookie: sent.cookie, written: sent.written, flags: 0, gso: 0),
    case .transferred = txChannel.replies.push(txDone.record()),
    case .transferred = txChannel.client.pop(into: &record)
  else { throw Failure("Invalid TX completion") }
  var sentToClient = false
  try q.require(
    outbound.finish(
      queue: 1, record: record, retireMapping: { $0 == 84 },
      done: { sentToClient = $0 == key && $1 == 84 && $2 == .transmitted }) && sentToClient,
    "TX pin did not retire")
  let headerBytes = (0..<12).map { UInt8(q.read("b", base + UInt64($0))) }
  guard let deviceHeader = NetReceiveHeader(bytes: headerBytes) else {
    throw Failure("RX completion had a malformed virtio header")
  }
  guard
    let rxDone = read.complete(
      cookie: received.cookie, written: received.written, receiveHeader: deviceHeader,
      receiveFrameByteAt: { offset in UInt8(q.read("b", rxFrame + UInt64(offset))) })
  else {
    let actual = (0..<min(Int(received.written), 96)).map {
      String(format: "%02x", UInt8(q.read("b", rxFrame + UInt64($0))))
    }.joined()
    throw Failure(
      "RX completion evidence mismatched: cookie \(received.cookie) written \(received.written) "
        + "header \(headerBytes.map { String(format: "%02x", $0) }.joined()) frame \(actual)")
  }
  guard rxDone.bytes == count else {
    throw Failure("RX completion byte count \(rxDone.bytes), expected \(count)")
  }
  guard case .transferred = rxChannel.replies.push(rxDone.record()),
    case .transferred = rxChannel.client.pop(into: &record),
    let id = inbound.receive(record)
  else { throw Failure("RX completion never crossed its A.4 reply ring") }
  var copied: [UInt8] = []
  var receivedIp: [UInt8] = []
  var done = false
  let ok = inbound.deliver(id: id, sync: { $0 == 71 }) { pin, _, n, _, _ in
    guard pin == 71, n == count else { return }
    let bytes = (0..<Int(n)).map { UInt8(q.read("b", rxFrame + UInt64($0))) }
    guard bytes.prefix(14).elementsEqual(frame.prefix(14)) else { return }
    receivedIp = Array(bytes.dropFirst(14))
    let delivered = endpoint.deliver(
      receivedIp, 3, { p, iface, _ in p == 91 && iface == 3 },
      { r, b, off, len in
        guard r == dst else { return false }
        copied = Array(b[off..<off + len])
        return true
      }, { r, len, success in done = r == dst && success && len == UInt32(payload.count) })
    done = done && delivered == .delivered(UInt32(payload.count))
  }
  try q.require(
    ok && done && copied == payload && q.read("b", rxFrame + UInt64(count)) == 0xac,
    "UDP payload, completion or sentinel mismatch")
  try checkDatagramEndpoint(receivedIp, route: route, expected: payload)
  left.acknowledge()
  right.acknowledge()
}
/// A frame-preserving, totally isolated Ethernet backend. QEMU's tap-fd
/// backend does not inspect that these are datagram socket pairs rather
/// than a kernel tap: every fd is one backend queue. The fixture owns the
/// other end of each pair and moves frames between the first NIC and its
/// one-pair peer whenever QTest is already waiting on the model. With two
/// pairs on the first NIC, injection alternates its receive lanes.
final class NetSocketBridge {
  private(set) var qemuFdSets: [[Int32]] = []
  private var qemuOwned: [Int32] = []
  private var hostMulti: [Int32] = []
  private var hostReference: Int32 = -1
  private var nextInjectedLane = 0

  init(pairs: Int) throws {
    guard (1...2).contains(pairs) else { throw Failure("The network fixture uses one or two pairs") }
    func socketPair() throws -> (qemu: Int32, host: Int32) {
      var fds: [Int32] = [0, 0]
      guard socketpair(AF_UNIX, SOCK_DGRAM, 0, &fds) == 0 else {
        throw Failure("Could not create an isolated network socket pair")
      }
      // The custom posix_spawn launch explicitly retains the model end under
      // CLOEXEC_DEFAULT; the host end is never inherited intentionally.
      _ = fcntl(fds[0], F_SETFD, 0)
      _ = fcntl(fds[1], F_SETFD, 1)
      return (fds[0], fds[1])
    }
    do {
      var multiQemu: [Int32] = []
      for _ in 0..<pairs {
        let pair = try socketPair()
        multiQemu.append(pair.qemu)
        qemuOwned.append(pair.qemu)
        hostMulti.append(pair.host)
      }
      let reference = try socketPair()
      qemuOwned.append(reference.qemu)
      hostReference = reference.host
      qemuFdSets = [multiQemu, [reference.qemu]]
    } catch {
      for fd in qemuOwned + hostMulti + [hostReference] where fd >= 0 { close(fd) }
      throw error
    }
  }

  /// QEMU has inherited its side once the explicit spawn returned; keeping the
  /// parent's copy open would only make lifecycle evidence harder to read.
  func closeQemuEnds() {
    for fd in qemuOwned { close(fd) }
    qemuOwned.removeAll()
    qemuFdSets = [[], []]
  }

  private func forward(from source: Int32, to target: Int32) {
    var bytes = [UInt8](repeating: 0, count: 65_536)
    let count = recv(source, &bytes, bytes.count, 0)
    guard count > 0 else { return }
    let sent = bytes.withUnsafeBytes { send(target, $0.baseAddress!, count, 0) }
    if sent != count {
      // A datagram socket either carries the frame whole or not at all.
      // QTest's bounded waits surface a dropped frame as fixture failure.
      return
    }
  }

  /// Move every immediately available frame once. The first direction is
  /// one of the multi-queue NIC's transmit queues to the peer NIC; the
  /// reverse direction alternates the multi-queue receive lane into which
  /// the peer frame is injected.
  func pump() {
    let all = hostMulti + [hostReference]
    guard hostReference >= 0 else { return }
    var descriptors = all.map {
      pollfd(fd: $0, events: Int16(POLLIN), revents: 0)
    }
    guard poll(&descriptors, UInt32(descriptors.count), 0) > 0 else { return }
    for lane in hostMulti.indices where descriptors[lane].revents & Int16(POLLIN) != 0 {
      forward(from: hostMulti[lane], to: hostReference)
    }
    if descriptors[hostMulti.count].revents & Int16(POLLIN) != 0 {
      let lane = nextInjectedLane
      nextInjectedLane = (nextInjectedLane + 1) % hostMulti.count
      forward(from: hostReference, to: hostMulti[lane])
    }
  }

  deinit {
    for fd in qemuOwned + hostMulti + [hostReference] where fd >= 0 { close(fd) }
  }
}

private final class NetworkChannel {
  let memory: UnsafeMutableRawBufferPointer
  var requests: RingEndpoint, service: RingEndpoint, replies: RingEndpoint, client: RingEndpoint
  init() throws {
    let buf = UnsafeMutableRawBufferPointer.allocate(byteCount: 12288, alignment: 4096)
    guard let m = IoRingMapping(initializing: buf, count: 64, stride: 64),
      let a = m.endpoint(completion: false, producer: true),
      let b = m.endpoint(completion: false, producer: false),
      let c = m.endpoint(completion: true, producer: true),
      let d = m.endpoint(completion: true, producer: false)
    else {
      buf.deallocate()
      throw Failure("Invalid network A.4 mapping")
    }
    memory = buf
    requests = a
    service = b
    replies = c
    client = d
  }
  deinit { memory.deallocate() }
}
