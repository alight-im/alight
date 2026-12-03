import TarwinNet
import TarwinObserve
import TarwinObserveNet
import TarwinProbe
import TarwinTrace
import Testing

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private final class Platform: KernelObserverPlatform, @unchecked Sendable {
  var clock: UInt64 = 0
  var verdict: ProbeVerdict = .pass
  func monotonicNanos() -> UInt64 {
    clock += 1
    return clock
  }
  func retiredInstructions() -> UInt64 { 0 }
  func enterProbe(image: UInt64, context: borrowing ProbeContext, packet: ProbePacket) -> UInt64 {
    ProbeNativeVerdict.encode(verdict) ?? ProbeNativeVerdict.failed
  }
}

private final class Kernel {
  let platform = Platform()
  let traceStorage: UnsafeMutableRawBufferPointer
  let hookStorage: UnsafeMutableRawBufferPointer
  let observer = UnsafeMutablePointer<KernelObserver<Platform>>.allocate(capacity: 1)
  let worker = NetWorker(capacity: 16, interface: 7, epoch: 1, entropy: { (0x1234_5678, nil) })
  static let host: [UInt8] = [192, 0, 2, 2]
  static let peer: [UInt8] = [192, 0, 2, 1]

  init?(additionalPoints: UInt64 = 8) {
    guard let traceBytes = KernelTraceRings.storageBytes(cpus: 2, capacity: 64),
      let hookBytes = KernelObserver<Platform>.hookStorageBytes(additionalPoints: additionalPoints)
    else { return nil }
    traceStorage = .allocate(byteCount: Int(traceBytes), alignment: 4096)
    hookStorage = .allocate(
      byteCount: Int(hookBytes), alignment: MemoryLayout<ProbeHookPoint>.alignment)
    guard
      let made = KernelObserver(
        platform: platform, cpus: 2, ringCapacity: 64, traceStorage: traceStorage,
        hookStorage: hookStorage)
    else {
      traceStorage.deallocate()
      hookStorage.deallocate()
      observer.deallocate()
      return nil
    }
    observer.initialize(to: made)
    _ = observer.pointee.trace.gate.set(.network, enabled: true)
    worker.updateInterfaceAddresses([
      InterfaceAddress(family: .v4, bytes: Self.host, prefixLength: 24)!
    ])
  }

  deinit {
    observer.deinitialize(count: 1)
    observer.deallocate()
    traceStorage.deallocate()
    hookStorage.deallocate()
  }

  func trace(_ direction: PacketFilterDirection) -> Bool {
    worker.attachNetworkTrace(direction: direction, observer: UnsafePointer(observer), cpu: { 1 })
  }

  /// Attach and arm a packet probe answering `platform.verdict`.
  func filter(_ direction: PacketFilterDirection, image: UInt64) -> UInt64? {
    guard let identifier = observer.pointee.registerPoint(.packet),
      let point = observer.pointee.point(identifier),
      worker.attachPacketProbe(
        point: identifier, direction: direction, observer: UnsafePointer(observer), cpu: { 1 }),
      point.pointee.claim(image: image), point.pointee.arm(image: image, worstCaseCost: 1_000)
    else { return nil }
    return identifier
  }

  /// Send one echo request; the bytes the driver was handed.
  func ping(at now: UInt64) -> [NetEgress] {
    _ = worker.ping(source: Self.host, destination: Self.peer, at: now)
    return worker.drainDriver()
  }

  func datagram(_ payload: [UInt8]) -> [UInt8] {
    let route = UdpRoute(
      family: .v4, source: Self.peer, destination: Self.host, sourcePort: 40_000,
      destinationPort: 5000, hops: 64, mtu: 1500)
    guard case .packet(let packet) = udpOutput(route, payload) else { return [] }
    return packet
  }

  func events() -> [KernelEvent] {
    guard let region = observer.pointee.trace.ringRegion(cpu: 1),
      let view = KernelTraceRingView(mapping: region)
    else { return [] }
    var found: [KernelEvent] = []
    let head = view.head()
    var tail = head > view.capacity ? head - view.capacity : 0
    while tail < head {
      let slot = tail & (view.capacity - 1)
      if let record = parseKernelTraceRecord({ view.copyByte(slot, $0) ?? 0xFF }),
        let event = KernelEvent(record)
      {
        found.append(event)
      }
      tail += 1
    }
    return found
  }
}

@Test func aTappedInterfaceRecordsEachPacketThatLeavesAndArrives() throws {
  let kernel = try #require(Kernel())
  // Untapped: packets flow, nothing is recorded, the worker has no handler.
  #expect(kernel.ping(at: 1).count == 1)
  #expect(kernel.events().isEmpty)
  #expect(kernel.worker.packetFilterCount(.egress) == 0)

  #expect(kernel.trace(.egress))
  #expect(!kernel.trace(.egress))
  let sent = try #require(kernel.ping(at: 2).first)
  #expect(
    kernel.events() == [
      .network(
        interface: 7, direction: .egress, transportProtocol: 1,
        byteCount: UInt64(sent.bytes.count))
    ])

  // Ingress is tapped separately. The datagram has a receiver, so the stack
  // answers nothing.
  #expect(kernel.worker.createEndpoint(koid: 21))
  #expect(
    kernel.worker.bindDatagramEndpoint(
      21, process: 21, local: [0, 0, 0, 0], port: 5000, packets: 8, bytes: 8192,
      entitlements: NetWorker.networkServer) == nil)
  let arriving = kernel.datagram([1, 2, 3])
  #expect(kernel.worker.deliver(arriving))
  kernel.worker.runPass(at: 3)
  #expect(kernel.events().count == 1)
  #expect(kernel.trace(.ingress))
  #expect(kernel.worker.deliver(arriving))
  kernel.worker.runPass(at: 4)
  #expect(
    kernel.events().last
      == .network(
        interface: 7, direction: .ingress, transportProtocol: 17,
        byteCount: UInt64(arriving.count)))
  #expect(kernel.events().count == 2)

  // Detached, the interface is untraced and unfiltered again.
  #expect(kernel.worker.detachNetworkTrace(direction: .egress))
  #expect(!kernel.worker.detachNetworkTrace(direction: .egress))
  #expect(kernel.worker.detachNetworkTrace(direction: .ingress))
  #expect(kernel.ping(at: 5).count == 1)
  #expect(kernel.events().count == 2)
  #expect(kernel.worker.packetFilterCount(.egress) == 0)
  #expect(kernel.worker.packetFilterCount(.ingress) == 0)
}

@Test func onlyPacketsThatPassedTheFiltersAreRecordedWhateverTheAttachOrder() throws {
  for tapFirst in [true, false] {
    let kernel = try #require(Kernel())
    if tapFirst { #expect(kernel.trace(.egress)) }
    _ = try #require(kernel.filter(.egress, image: 0xA1))
    if !tapFirst { #expect(kernel.trace(.egress)) }

    kernel.platform.verdict = .drop
    #expect(kernel.ping(at: 1).isEmpty)
    #expect(kernel.events().isEmpty)

    kernel.platform.verdict = .pass
    #expect(kernel.ping(at: 2).count == 1)
    #expect(kernel.events().count == 1)

    // A marked packet leaves too, and is recorded once.
    kernel.platform.verdict = .mark(0x77)
    #expect(kernel.ping(at: 3).first?.packetMark == 0x77)
    #expect(kernel.events().count == 2)

    // A second filter attached later still runs before the tap.
    _ = try #require(kernel.filter(.egress, image: 0xA2))
    kernel.platform.verdict = .drop
    #expect(kernel.ping(at: 4).isEmpty)
    #expect(kernel.events().count == 2)
    kernel.platform.verdict = .pass
    #expect(kernel.ping(at: 5).count == 1)
    #expect(kernel.events().count == 3)
    #expect(kernel.worker.packetFilterCount(.egress) == 3)
  }
}

private func cpuNanoseconds() -> UInt64 {
  var ts = timespec()
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts)
  return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
}

// What tracing costs a packet must not grow with the number of packets
// already traced (the ring wraps) nor with the number of hook points.
@Test func tracedPacketCostIsFlatInHistoryAndHookPoints() throws {
  func cost(points: UInt64, history: Int) throws -> Double {
    let kernel = try #require(Kernel(additionalPoints: points))
    var registered: UInt64 = 0
    for _ in 0..<points where kernel.observer.pointee.registerPoint(.packet) != nil {
      registered += 1
    }
    #expect(registered == points)
    #expect(kernel.trace(.egress))
    var now: UInt64 = 0
    func send(_ count: Int) {
      for _ in 0..<count {
        now += 1_000_000_000
        _ = kernel.worker.ping(source: Kernel.host, destination: Kernel.peer, at: now)
        _ = kernel.worker.drainDriver()
      }
    }
    send(history)
    var best = UInt64.max
    for _ in 0..<6 {
      let start = cpuNanoseconds()
      send(500)
      best = min(best, cpuNanoseconds() - start)
    }
    #expect(kernel.events().count == 64)
    return Double(best) / 500
  }
  let small = try cost(points: 1, history: 0)
  let large = try cost(points: 65_536, history: 200_000)
  #expect(
    large <= small * 8 + 2_000,
    "per packet: \(small) ns fresh, \(large) ns after 200,000 packets and 65,536 points")
}
