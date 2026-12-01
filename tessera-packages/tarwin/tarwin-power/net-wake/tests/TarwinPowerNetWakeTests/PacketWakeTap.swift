import TarwinNet
import TarwinPowerNetWake
import Testing

@testable import TarwinPower

/// One interface's worker beside the wake-source registry, the sleep gate
/// and the device's watch, each in pinned storage as a kernel holds them.
private final class Machine {
  static let host: [UInt8] = [192, 0, 2, 2]
  static let peer: [UInt8] = [192, 0, 2, 1]
  static let device: UInt64 = 0x700

  let worker = NetWorker(capacity: 16, interface: 7, epoch: 1, entropy: { (0x1234_5678, nil) })
  let gate = UnsafeMutablePointer<WakeGate>.allocate(capacity: 1)
  let watch = UnsafeMutablePointer<PacketWakeWatch>.allocate(capacity: 1)
  private let slots: UnsafeMutableBufferPointer<WakeSourceSlot>
  private let owners: UnsafeMutableBufferPointer<Int>
  private let devices: UnsafeMutableBufferPointer<Int>
  var registry: WakeSourceRegistry
  var binding = PacketWakeDeviceBinding()
  var kicks = 0
  var asked = 0
  var woke: [WakeEvent] = []
  /// Packets that reached what follows the tap in the worker's chain.
  var passedOn = 0

  init?(sources: Int = 8) {
    var buckets = 1
    while buckets < sources { buckets <<= 1 }
    slots = .allocate(capacity: sources)
    slots.initialize(repeating: WakeSourceSlot())
    owners = .allocate(capacity: buckets)
    owners.initialize(repeating: -1)
    devices = .allocate(capacity: buckets)
    devices.initialize(repeating: -1)
    guard
      let made = WakeSourceRegistry(slots: slots, ownerBuckets: owners, deviceBuckets: devices)
    else {
      slots.deallocate()
      owners.deallocate()
      devices.deallocate()
      gate.deallocate()
      watch.deallocate()
      return nil
    }
    registry = made
    gate.initialize(to: WakeGate())
    watch.initialize(to: PacketWakeWatch())
    worker.updateInterfaceAddresses([
      InterfaceAddress(family: .v4, bytes: Self.host, prefixLength: 24)!
    ])
  }

  deinit {
    gate.deinitialize(count: 1)
    gate.deallocate()
    watch.deinitialize(count: 1)
    watch.deallocate()
    slots.deallocate()
    owners.deallocate()
    devices.deallocate()
  }

  /// A wake pattern for UDP datagrams to `port`: the destination port of an
  /// IPv4 packet without options.
  func wakeOnPort(_ port: UInt16, owner: UInt64, device: UInt64 = Machine.device) -> UInt64 {
    guard
      let pattern = WakePattern(
        offset: 22, data: [UInt8(port >> 8), UInt8(port & 0xff)], mask: [0xff, 0xff])
    else { return 0 }
    return registry.register(owner: owner, device: device, kind: .networkPattern, pattern: pattern)
  }

  /// A registration another device owns is not this interface's operation;
  /// a complete composition dispatches it to that device's own binding.
  func armBinding(_ source: WakeSource, _ token: UInt64) -> Bool {
    guard source.kind == .networkPattern, source.device == Self.device else { return true }
    return binding.arm(
      source, device: Self.device, token: token, worker: worker,
      watch: UnsafePointer(watch), gate: UnsafePointer(gate),
      kick: { [unowned self] in kicks += 1 },
      match: { [unowned self] sleep, count, byteAt in
        asked += 1
        return registry.matchPacket(
          device: Self.device, token: sleep, count: count, byteAt: byteAt)
      },
      woke: { [unowned self] in woke.append($0) })
  }

  func disarmBinding(_ source: WakeSource, _ token: UInt64) -> Bool {
    guard source.kind == .networkPattern, source.device == Self.device else { return true }
    return binding.disarm(
      source, device: Self.device, token: token, worker: worker,
      watch: UnsafePointer(watch))
  }

  /// Admit a sleep's gate and arm every registered source for it, the
  /// network patterns through the same binding a kernel composition uses.
  func sleep() -> UInt64? {
    guard let token = gate.pointee.arm() else { return nil }
    var scratch = [UInt64](repeating: 0, count: max(registry.count, 1))
    let armed = scratch.withUnsafeMutableBufferPointer { scratch in
      registry.armForSleep(
        token: token, scratch: scratch,
        arm: { [unowned self] source, token in armBinding(source, token) },
        disarm: { [unowned self] source, token in _ = disarmBinding(source, token) })
    }
    guard armed else { return nil }
    return token
  }

  func begin(_ token: UInt64) -> Bool {
    worker.beginPacketWake(
      sleep: token, watch: UnsafePointer(watch), gate: UnsafePointer(gate),
      kick: { [unowned self] in kicks += 1 },
      match: { [unowned self] sleep, count, byteAt in
        asked += 1
        return registry.matchPacket(
          device: Self.device, token: sleep, count: count, byteAt: byteAt)
      },
      woke: { [unowned self] in woke.append($0) })
  }

  // The gate and the watch are not copyable, which `#expect` cannot take.
  func armed(_ token: UInt64) -> Bool { gate.pointee.armed(token) }
  func sourceArmed(_ id: UInt64) -> Bool { registry.isArmed(id: id) }
  func source(_ id: UInt64) -> WakeSource? { registry.source(id: id) }
  func cause(_ token: UInt64) -> WakeCause? { gate.pointee.cause(token) }
  var watching: UInt64 { watch.pointee.watching }
  var counts: (matched: UInt64, passed: UInt64) { watch.pointee.counts }
  func openWatch(_ token: UInt64) -> Bool { watch.pointee.open(token: token) }
  func closeWatch(_ token: UInt64) -> Bool { watch.pointee.close(token: token) }
  func end(_ token: UInt64) -> Bool {
    worker.endPacketWake(sleep: token, watch: UnsafePointer(watch))
  }

  func resume(_ token: UInt64) -> Bool {
    registry.disarmForSleep(token: token) { [unowned self] source, token in
      disarmBinding(source, token)
    }
  }

  /// Count what the worker's chain hands on after the filters before it.
  func countBehind(token: UInt64) -> Bool {
    worker.attachPacketFilter(hookToken: token, direction: .ingress) { [unowned self] _ in
      passedOn += 1
      return .pass
    }
  }

  func udp(to port: UInt16, _ payload: [UInt8] = [1, 2, 3]) -> [UInt8] {
    let route = UdpRoute(
      family: .v4, source: Self.peer, destination: Self.host, sourcePort: 40_000,
      destinationPort: port, hops: 64, mtu: 1500)
    guard case .packet(let packet) = udpOutput(route, payload) else { return [] }
    return packet
  }

  func receive(_ packet: [UInt8], at now: UInt64) {
    #expect(worker.deliver(packet))
    worker.runPass(at: now)
  }
}

@Test func aMatchingPacketWakesTheSleepOnceAndStillReachesTheStack() throws {
  let machine = try #require(Machine())
  let source = machine.wakeOnPort(5000, owner: 41)
  #expect(source != 0)

  // Running: the interface has no handler and nothing is matched.
  machine.receive(machine.udp(to: 5000), at: 1)
  #expect(machine.worker.packetFilterCount(.ingress) == 0)
  #expect(machine.asked == 0)

  let token = try #require(machine.sleep())
  #expect(machine.countBehind(token: 99))
  // A packet no pattern names leaves the machine asleep and goes on.
  machine.receive(machine.udp(to: 6000), at: 2)
  #expect(machine.armed(token))
  #expect(machine.woke.isEmpty && machine.kicks == 0)
  #expect(machine.passedOn == 1)

  machine.receive(machine.udp(to: 5000), at: 3)
  #expect(machine.cause(token) == .networkPattern)
  #expect(
    machine.woke
      == [WakeEvent(source: source, owner: 41, device: Machine.device, cause: .networkPattern)])
  #expect(machine.kicks == 1)
  #expect(machine.passedOn == 2, "the packet that woke the machine is not consumed")

  // The sleep has its wake: later packets are delivered and not matched.
  let asked = machine.asked
  machine.receive(machine.udp(to: 5000), at: 4)
  #expect(machine.asked == asked && machine.kicks == 1 && machine.woke.count == 1)
  #expect(machine.passedOn == 3)
  #expect(machine.counts.matched == 1)
  #expect(machine.counts.passed == 1)

  // Resumed: the tap is gone and the watch is closed.
  #expect(machine.resume(token))
  #expect(machine.worker.detachPacketFilter(hookToken: 99))
  #expect(machine.worker.packetFilterCount(.ingress) == 0)
  #expect(machine.watching == 0)
}

@Test func aPacketShorterThanThePatternOrOfAnotherDeviceDoesNotWake() throws {
  let machine = try #require(Machine())
  // Only another device holds a pattern this packet would match.
  #expect(machine.wakeOnPort(5000, owner: 41, device: 0x900) != 0)
  #expect(machine.wakeOnPort(7000, owner: 41) != 0)
  let token = try #require(machine.sleep())
  machine.receive(machine.udp(to: 5000), at: 1)
  // Cut inside the destination port: the worker still offers the unit.
  machine.receive(Array(machine.udp(to: 7000)[..<23]), at: 2)
  #expect(machine.asked == 2)
  #expect(machine.armed(token))
  #expect(machine.woke.isEmpty)
  machine.receive(machine.udp(to: 7000), at: 3)
  #expect(machine.cause(token) == .networkPattern)
}

@Test func aPacketAnEarlierFilterDropsWakesNothing() throws {
  let machine = try #require(Machine())
  #expect(machine.wakeOnPort(5000, owner: 41) != 0)
  // The interface's own filter: datagrams with a first payload byte of 0xEE
  // (after the 20-byte IPv4 and 8-byte UDP headers) are refused.
  #expect(
    machine.worker.attachPacketFilter(hookToken: 5, direction: .ingress) {
      $0.read(at: 28, width: 1) == 0xEE ? .drop : .pass
    })
  let token = try #require(machine.sleep())
  machine.receive(machine.udp(to: 5000, [0xEE]), at: 1)
  #expect(machine.asked == 0)
  #expect(machine.armed(token))
  machine.receive(machine.udp(to: 5000, [0x01]), at: 2)
  #expect(machine.cause(token) == .networkPattern)
}

@Test func aWakeThatCameFirstIsNotReplacedByAPacket() throws {
  let machine = try #require(Machine())
  #expect(machine.wakeOnPort(5000, owner: 41) != 0)
  let token = try #require(machine.sleep())
  let signalled = machine.gate.pointee.signal(token, cause: .timer) {}
  #expect(signalled)
  machine.receive(machine.udp(to: 5000), at: 1)
  #expect(machine.cause(token) == .timer)
  #expect(machine.asked == 0 && machine.kicks == 0 && machine.woke.isEmpty)
}

@Test func everyPatternOfOneDeviceSharesOneTapForTheSleep() throws {
  let machine = try #require(Machine())
  #expect(machine.wakeOnPort(5000, owner: 41) != 0)
  #expect(machine.wakeOnPort(7000, owner: 42) != 0)

  let token = try #require(machine.sleep())
  #expect(machine.worker.packetFilterCount(.ingress) == 1)
  #expect(machine.watching == token)
  #expect(machine.binding.armedPatternCount == 2)
  #expect(machine.binding.attachedSleep == token)

  machine.receive(machine.udp(to: 7000), at: 1)
  #expect(machine.cause(token) == .networkPattern)
  #expect(machine.woke.map(\.owner) == [42])
  #expect(machine.resume(token))
  #expect(machine.worker.packetFilterCount(.ingress) == 0)
  #expect(machine.watching == 0)
  #expect(machine.binding.armedPatternCount == 0)
  #expect(machine.binding.attachedSleep == 0)
}

@Test func foreignOrInconsistentPatternsNeverChangeTheDevicesAttachment() throws {
  let machine = try #require(Machine())
  let id = machine.wakeOnPort(5000, owner: 41)
  #expect(id != 0)
  let source = try #require(machine.source(id))
  let token = try #require(machine.sleep())
  let foreign = WakeSource(
    id: id, owner: 41, device: 0x900, kind: .networkPattern, pattern: source.pattern,
    enabled: true)
  let filterCount = machine.worker.packetFilterCount(.ingress)

  let foreignArmed = machine.binding.arm(
    foreign, device: Machine.device, token: token, worker: machine.worker,
    watch: UnsafePointer(machine.watch), gate: UnsafePointer(machine.gate),
    kick: {}, match: { _, _, _ in nil })
  let nextSleepArmed = machine.binding.arm(
    source, device: Machine.device, token: token + 1, worker: machine.worker,
    watch: UnsafePointer(machine.watch), gate: UnsafePointer(machine.gate),
    kick: {}, match: { _, _, _ in nil })
  let nextSleepDisarmed = machine.binding.disarm(
    source, device: Machine.device, token: token + 1, worker: machine.worker,
    watch: UnsafePointer(machine.watch))
  #expect(!foreignArmed && !nextSleepArmed && !nextSleepDisarmed)
  #expect(machine.binding.armedPatternCount == 1)
  #expect(machine.binding.attachedSleep == token)
  #expect(machine.worker.packetFilterCount(.ingress) == filterCount)
  #expect(machine.watching == token)
  #expect(machine.resume(token))
}

@Test func armingRollbackUntapsOnlyAfterEverySharedPatternIsRolledBack() throws {
  let machine = try #require(Machine())
  #expect(machine.wakeOnPort(5000, owner: 41) != 0)
  #expect(machine.wakeOnPort(7000, owner: 42) != 0)
  let interrupt = machine.registry.register(
    owner: 43, device: Machine.device, kind: .interrupt, pattern: nil)
  #expect(interrupt != 0)
  guard let token = machine.gate.pointee.arm() else {
    #expect(Bool(false), "the test gate admits a sleep")
    return
  }
  var scratch = [UInt64](repeating: 0, count: machine.registry.count)
  var filtersAfterRollback: [Int] = []
  let armed = scratch.withUnsafeMutableBufferPointer { scratch in
    machine.registry.armForSleep(
      token: token, scratch: scratch,
      arm: { source, token in
        if source.id == interrupt { return false }
        return machine.armBinding(source, token)
      },
      disarm: { source, token in
        _ = machine.disarmBinding(source, token)
        filtersAfterRollback.append(machine.worker.packetFilterCount(.ingress))
      })
  }

  #expect(!armed)
  #expect(filtersAfterRollback == [1, 0])
  #expect(machine.worker.packetFilterCount(.ingress) == 0)
  #expect(machine.watching == 0)
  #expect(machine.binding.armedPatternCount == 0)
  #expect(machine.binding.attachedSleep == 0)
  #expect(!machine.sourceArmed(interrupt))
}

@Test func oneSleepIsTappedAtATimeAndARefusalLeavesNothingBehind() throws {
  let machine = try #require(Machine())
  #expect(machine.wakeOnPort(5000, owner: 41) != 0)
  #expect(!machine.begin(0))
  #expect(machine.worker.packetFilterCount(.ingress) == 0)

  let token = try #require(machine.sleep())
  #expect(!machine.begin(token), "already tapped")
  #expect(!machine.begin(token + 9))
  #expect(machine.watching == token)
  #expect(!machine.end(token + 9))
  #expect(machine.worker.packetFilterCount(.ingress) == 1)
  #expect(machine.resume(token))
  #expect(!machine.end(token))

  // A watch left open for another sleep refuses the tap and detaches it.
  #expect(machine.openWatch(9))
  #expect(!machine.begin(18))
  #expect(machine.worker.packetFilterCount(.ingress) == 0)
  #expect(machine.closeWatch(9))

  // A worker with no room for another filter refuses, and the watch stays
  // closed: the device's patterns are not armed.
  var filler: UInt64 = 1
  while machine.worker.attachPacketFilter(hookToken: filler, direction: .ingress, handler: { _ in
    .pass
  }) {
    filler += 1
  }
  let full = machine.worker.packetFilterCount(.ingress)
  #expect(!machine.begin(18))
  #expect(machine.worker.packetFilterCount(.ingress) == full)
  #expect(machine.watching == 0)
  // With room again the same sleep is tapped.
  #expect(machine.worker.detachPacketFilter(hookToken: 1))
  #expect(machine.begin(18))
  #expect(machine.watching == 18)
}

private func nanoseconds(_ body: () -> Void) -> UInt64 {
  let clock = ContinuousClock()
  let began = clock.now
  body()
  let spent = clock.now - began
  return UInt64(spent.components.seconds) * 1_000_000_000
    + UInt64(spent.components.attoseconds / 1_000_000_000)
}

// What a sleeping interface pays per received packet reads its own device's
// patterns: it must not follow how many patterns other devices registered.
@Test func aTappedPacketCostsTheSameHoweverManyDevicesHoldPatterns() throws {
  func cost(devices: Int) throws -> UInt64 {
    let machine = try #require(Machine(sources: devices + 1))
    for other in 1...devices {
      #expect(machine.wakeOnPort(5000, owner: UInt64(other), device: UInt64(other) << 12) != 0)
    }
    #expect(machine.wakeOnPort(7000, owner: 41) != 0)
    let token = try #require(machine.sleep())
    let packet = machine.udp(to: 6000)
    var best = UInt64.max
    for _ in 0..<7 {
      best = min(
        best,
        nanoseconds {
          for round in 0..<2_000 {
            _ = machine.worker.deliver(packet)
            machine.worker.runPass(at: UInt64(round) + 1)
          }
        })
    }
    #expect(machine.asked == 14_000)
    #expect(machine.armed(token))
    return best
  }
  let small = try cost(devices: 16)
  let large = try cost(devices: 4_096)
  print(
    "packet wake tap: 16 devices \(small / 2_000) ns/packet, 4096 devices \(large / 2_000) ns/packet"
  )
  #expect(large < small * 4 + 2_000_000, "a tapped packet reads one device's chain")
}
