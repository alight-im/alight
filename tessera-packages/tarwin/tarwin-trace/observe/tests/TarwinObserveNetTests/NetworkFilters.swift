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

/// The architecture of a test kernel. Its probe "image" is a Swift function
/// run on a real helper frame, so what it reads of the packet goes through
/// the packet helper exactly as a native image's reads would.
private final class Platform: KernelObserverPlatform, @unchecked Sendable {
  var instructions: UInt64 = 0
  var hits: [(image: UInt64, lanes: [UInt64])] = []
  /// The probe's code: the helper frame's packet reads in, a verdict out.
  var program: ((_ read: (UInt64, UInt64) -> UInt64, _ lanes: [UInt64]) -> ProbeVerdict) = {
    _, _ in .pass
  }

  func monotonicNanos() -> UInt64 { 1 }
  func retiredInstructions() -> UInt64 { instructions }

  func enterProbe(image: UInt64, context: borrowing ProbeContext, packet: ProbePacket) -> UInt64 {
    let lanes = context.withLanes { Array($0) }
    hits.append((image, lanes))
    instructions += 8
    guard
      var frame = ProbeHelperFrame(
        hook: context.hook, cpu: 0, maps: UnsafeBufferPointer(start: nil, count: 0),
        packet: packet)
    else { return ProbeNativeVerdict.failed }
    var verdict = ProbeVerdict.none
    withUnsafeMutablePointer(to: &frame) { frame in
      verdict = program({ frame.pointee.packetRead($0, $1) }, lanes)
    }
    if frame.faulted { return ProbeNativeVerdict.failed }
    return ProbeNativeVerdict.encode(verdict) ?? ProbeNativeVerdict.failed
  }
}

/// A booted observer in pinned storage beside one interface's worker.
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

  func register(_ hook: ProbeHook) -> UInt64? { observer.pointee.registerPoint(hook) }

  /// Arm `image` at a point the way a completed attach leaves it.
  func arm(_ identifier: UInt64, image: UInt64) -> Bool {
    guard let point = observer.pointee.point(identifier) else { return false }
    return point.pointee.claim(image: image)
      && point.pointee.arm(image: image, worstCaseCost: 1_000)
  }

  func disarm(_ identifier: UInt64, image: UInt64) -> Bool {
    observer.pointee.point(identifier)?.pointee.unpublishAndDrain(image: image) ?? false
  }

  func failures(_ identifier: UInt64) -> UInt64 {
    observer.pointee.point(identifier)?.pointee.failureCount ?? .max
  }

  func attachPacket(_ identifier: UInt64, _ direction: PacketFilterDirection) -> Bool {
    worker.attachPacketProbe(
      point: identifier, direction: direction, observer: UnsafePointer(observer), cpu: { 1 })
  }

  func attachEndpoint(_ identifier: UInt64, _ endpoint: UInt64) -> Bool {
    worker.attachEndpointProbe(
      point: identifier, endpoint: endpoint, observer: UnsafePointer(observer), cpu: { 1 })
  }

  /// Send one echo request out of the interface; true when it reached the
  /// driver.
  func pingReachesDriver(at now: UInt64) -> Bool {
    _ = worker.ping(source: Self.host, destination: Self.peer, at: now)
    return !worker.drainDriver().isEmpty
  }

  func bindDatagram(_ koid: UInt64, port: UInt16) -> Bool {
    worker.createEndpoint(koid: koid)
      && worker.bindDatagramEndpoint(
        koid, process: koid, local: [0, 0, 0, 0], port: port, packets: 8, bytes: 8192,
        entitlements: NetWorker.networkServer) == nil
  }

  func udp(to port: UInt16, _ payload: [UInt8]) -> [UInt8] {
    let route = UdpRoute(
      family: .v4, source: Self.peer, destination: Self.host, sourcePort: 40_000,
      destinationPort: port, hops: 64, mtu: 1500)
    guard case .packet(let packet) = udpOutput(route, payload) else { return [] }
    return packet
  }
}

@Test func anArmedPacketProbeDecidesEgressFromThePacketItReads() throws {
  let kernel = try #require(Kernel())
  let identifier = try #require(kernel.register(.packet))
  #expect(kernel.attachPacket(identifier, .egress))
  // Attached but with no probe armed, the packet passes and nothing runs.
  #expect(kernel.pingReachesDriver(at: 1))
  #expect(kernel.platform.hits.isEmpty)

  // The probe drops ICMP: IPv4's protocol byte is at offset 9.
  kernel.platform.program = { read, _ in read(9, 1) == 1 ? .drop : .pass }
  #expect(kernel.arm(identifier, image: 0xA1))
  #expect(!kernel.pingReachesDriver(at: 2))
  let hit = try #require(kernel.platform.hits.last)
  #expect(hit.image == 0xA1)
  // Interface, direction and protocol lanes are the worker's facts.
  #expect(hit.lanes[0] == 7 && hit.lanes[1] == ProbePacketDirection.egress.rawValue)
  #expect(hit.lanes[3] == 1)
  #expect(kernel.failures(identifier) == 0)

  // A probe that reads outside the packet gets zero, not a fault.
  kernel.platform.program = { read, lanes in read(lanes[2], 4) == 0 ? .pass : .drop }
  #expect(kernel.pingReachesDriver(at: 3))
  #expect(kernel.failures(identifier) == 0)

  // Detached from the worker, then drained: the interface is unfiltered.
  kernel.platform.program = { _, _ in .drop }
  #expect(kernel.worker.detachPacketFilter(hookToken: identifier))
  #expect(kernel.disarm(identifier, image: 0xA1))
  let before = kernel.platform.hits.count
  #expect(kernel.pingReachesDriver(at: 4))
  #expect(kernel.platform.hits.count == before)
}

@Test func aPacketProbeIsAttachedOnlyAtARegisteredPacketPointAndOnce() throws {
  let kernel = try #require(Kernel())
  let packet = try #require(kernel.register(.packet))
  let endpoint = try #require(kernel.register(.endpoint))
  #expect(kernel.bindDatagram(21, port: 5000))
  // No such point, the wrong hook family, a point already attached.
  #expect(!kernel.attachPacket(0, .egress))
  #expect(!kernel.attachPacket(1 << 40, .egress))
  #expect(!kernel.attachPacket(endpoint, .egress))
  #expect(!kernel.attachPacket(kernel.observer.pointee.hooks.scheduler, .ingress))
  #expect(!kernel.attachEndpoint(packet, 21))
  #expect(!kernel.attachEndpoint(endpoint, 99))
  #expect(kernel.worker.packetFilterCount(.egress) == 0)
  #expect(kernel.worker.endpointFilterCount(21) == 0)
  #expect(kernel.attachPacket(packet, .egress))
  #expect(!kernel.attachPacket(packet, .ingress))
  #expect(kernel.attachEndpoint(endpoint, 21))
  #expect(!kernel.attachEndpoint(endpoint, 21))
  #expect(kernel.worker.packetFilterCount(.egress) == 1)
  #expect(kernel.worker.packetFilterCount(.ingress) == 0)
  #expect(kernel.worker.endpointFilterCount(21) == 1)
}

@Test func redirectReachesOnlyALiveTunnelEndpointAndAFailedProbeDrops() throws {
  let kernel = try #require(Kernel())
  let identifier = try #require(kernel.register(.packet))
  #expect(kernel.worker.createEndpoint(koid: 9))
  #expect(
    kernel.worker.activateTunnelEndpoint(koid: 9, entitlements: NetWorker.networkVpn) == nil)
  #expect(kernel.bindDatagram(21, port: 5000))
  #expect(kernel.attachPacket(identifier, .egress))
  #expect(kernel.arm(identifier, image: 0xB1))

  kernel.platform.program = { _, _ in .redirect(9) }
  #expect(!kernel.pingReachesDriver(at: 1))
  #expect(kernel.worker.tunnelSnapshot(9)?.queuedPackets == 1)
  #expect(kernel.failures(identifier) == 0)

  // A datagram endpoint cannot take a redirected packet, and nothing can be
  // redirected to no endpoint: the hit fails and the packet is dropped.
  kernel.platform.program = { _, _ in .redirect(21) }
  #expect(!kernel.pingReachesDriver(at: 2))
  kernel.platform.program = { _, _ in .redirect(1234) }
  #expect(!kernel.pingReachesDriver(at: 3))
  #expect(kernel.worker.tunnelSnapshot(9)?.queuedPackets == 1)
  #expect(kernel.failures(identifier) == 2)

  // A probe with no packet verdict fails closed too.
  kernel.platform.program = { _, _ in .none }
  #expect(!kernel.pingReachesDriver(at: 4))
  #expect(kernel.failures(identifier) == 3)
}

@Test func aMarkVerdictTravelsWithThePacket() throws {
  let kernel = try #require(Kernel())
  let identifier = try #require(kernel.register(.packet))
  #expect(kernel.attachPacket(identifier, .egress))
  #expect(kernel.arm(identifier, image: 0xC1))
  kernel.platform.program = { _, _ in .mark(0x77) }
  _ = kernel.worker.ping(source: Kernel.host, destination: Kernel.peer, at: 1)
  let sent = kernel.worker.drainDriver()
  #expect(sent.count == 1)
  #expect(sent.first?.packetMark == 0x77)
}

@Test func anArmedEndpointProbeAdmitsPacketsToItsEndpointOnly() throws {
  let kernel = try #require(Kernel())
  let identifier = try #require(kernel.register(.endpoint))
  #expect(kernel.bindDatagram(21, port: 5000))
  #expect(kernel.bindDatagram(22, port: 5001))
  #expect(kernel.attachEndpoint(identifier, 21))
  #expect(kernel.arm(identifier, image: 0xD1))
  // Deliver only datagrams whose first payload byte (after the 20-byte IPv4
  // and 8-byte UDP headers) is 0x50.
  kernel.platform.program = { read, _ in read(28, 1) == 0x50 ? .pass : .drop }
  #expect(kernel.worker.deliver(kernel.udp(to: 5000, [0x50, 1])))
  #expect(kernel.worker.deliver(kernel.udp(to: 5000, [0x51, 2])))
  #expect(kernel.worker.deliver(kernel.udp(to: 5001, [0x51, 3])))
  kernel.worker.runPass(at: 1)
  // Two packets were for endpoint 21 and one of them was refused; the
  // packet for endpoint 22 never met the probe.
  #expect(kernel.platform.hits.count == 2)
  #expect(kernel.platform.hits.allSatisfy { $0.image == 0xD1 && $0.lanes[0] == 21 })
  #expect(kernel.worker.endpointFilterDrops == 1)
  #expect(kernel.failures(identifier) == 0)

  // A probe that fails does not deliver.
  kernel.platform.program = { _, _ in .mark(1) }
  #expect(kernel.worker.deliver(kernel.udp(to: 5000, [0x50, 4])))
  kernel.worker.runPass(at: 2)
  #expect(kernel.worker.endpointFilterDrops == 2)
  #expect(kernel.failures(identifier) == 1)
}

private func cpuNanoseconds() -> UInt64 {
  var ts = timespec()
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts)
  return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
}

// What a filtered interface pays per packet for its probe must not depend on
// how many hook points the kernel has registered.
@Test func filteredPacketCostIsFlatInTheNumberOfHookPoints() throws {
  func cost(points: UInt64) throws -> Double {
    let kernel = try #require(Kernel(additionalPoints: points))
    var identifier: UInt64 = 0
    for _ in 0..<points { identifier = try #require(kernel.register(.packet)) }
    #expect(kernel.attachPacket(identifier, .egress))
    #expect(kernel.arm(identifier, image: 5))
    kernel.platform.program = { read, _ in read(9, 1) == 1 ? .pass : .drop }
    var best = UInt64.max
    var now: UInt64 = 0
    for _ in 0..<6 {
      kernel.platform.hits.removeAll(keepingCapacity: true)
      let start = cpuNanoseconds()
      for _ in 0..<500 {
        now += 1_000_000_000
        _ = kernel.worker.ping(source: Kernel.host, destination: Kernel.peer, at: now)
        _ = kernel.worker.drainDriver()
      }
      best = min(best, cpuNanoseconds() - start)
      #expect(kernel.platform.hits.count == 500)
    }
    #expect(kernel.failures(identifier) == 0)
    return Double(best) / 500
  }
  let small = try cost(points: 1)
  let large = try cost(points: 65_536)
  #expect(
    large <= small * 8 + 2_000, "per packet: \(small) ns with 1 point, \(large) ns with 65,536")
}
