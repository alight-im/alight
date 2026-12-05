import TarwinNet
import TarwinPowerNetWake
import Testing

@testable import TarwinPower

/// One kernel-matched network device in pinned test storage.
private final class WakeEndpoint {
  let device: UInt64
  let interface: UInt32
  let worker: NetWorker
  let watch: UnsafeMutablePointer<PacketWakeWatch>
  let binding: UnsafeMutablePointer<PacketWakeDeviceBinding>

  init(device: UInt64, interface: UInt32) {
    self.device = device
    self.interface = interface
    worker = NetWorker(capacity: 16, interface: interface, epoch: 1, entropy: { (0x1234_5678, nil) })
    watch = .allocate(capacity: 1)
    binding = .allocate(capacity: 1)
    watch.initialize(to: PacketWakeWatch())
    binding.initialize(to: PacketWakeDeviceBinding())
    worker.updateInterfaceAddresses([
      InterfaceAddress(family: .v4, bytes: [192, 0, 2, UInt8(interface)], prefixLength: 24)!
    ])
  }

  deinit {
    watch.deinitialize(count: 1)
    watch.deallocate()
    binding.deinitialize(count: 1)
    binding.deallocate()
  }

  func receive(_ packet: [UInt8], at now: UInt64) {
    #expect(worker.deliver(packet))
    worker.runPass(at: now)
  }
}

/// Several endpoints behind one wake-source registry and one binding set,
/// arranged as a kernel composition pins them.
private final class BindingMachine {
  static let peer: [UInt8] = [192, 0, 2, 1]

  let endpoints: [WakeEndpoint]
  let gate: UnsafeMutablePointer<WakeGate>
  private let sourceSlots: UnsafeMutableBufferPointer<WakeSourceSlot>
  private let ownerBuckets: UnsafeMutableBufferPointer<Int>
  private let deviceBuckets: UnsafeMutableBufferPointer<Int>
  private let bindingSlots: UnsafeMutableBufferPointer<PacketWakeBindingSlot>
  private let lookupBuckets: UnsafeMutableBufferPointer<Int>
  var registry: WakeSourceRegistry
  var set: PacketWakeBindingSet
  var kicks = 0
  var askedDevices: [UInt64] = []
  var woke: [WakeEvent] = []
  var boardArmed: [UInt64] = []
  var boardDisarmed: [UInt64] = []

  init?(
    endpointDevices: [UInt64], sources: Int = 16, bindingSlots slotCount: Int = 4,
    lookupBuckets bucketCount: Int = 4
  ) {
    var sourceBucketCount = 1
    while sourceBucketCount < sources { sourceBucketCount <<= 1 }
    sourceSlots = .allocate(capacity: sources)
    sourceSlots.initialize(repeating: WakeSourceSlot())
    ownerBuckets = .allocate(capacity: sourceBucketCount)
    ownerBuckets.initialize(repeating: -1)
    deviceBuckets = .allocate(capacity: sourceBucketCount)
    deviceBuckets.initialize(repeating: -1)
    gate = .allocate(capacity: 1)
    gate.initialize(to: WakeGate())
    guard
      let registry = WakeSourceRegistry(
        slots: sourceSlots, ownerBuckets: ownerBuckets, deviceBuckets: deviceBuckets)
    else {
      sourceSlots.deallocate()
      ownerBuckets.deallocate()
      deviceBuckets.deallocate()
      gate.deinitialize(count: 1)
      gate.deallocate()
      return nil
    }
    self.registry = registry

    bindingSlots = .allocate(capacity: slotCount)
    bindingSlots.initialize(repeating: PacketWakeBindingSlot())
    lookupBuckets = .allocate(capacity: bucketCount)
    lookupBuckets.initialize(repeating: -1)
    endpoints = endpointDevices.enumerated().map { index, device in
      WakeEndpoint(device: device, interface: UInt32(7 + index))
    }
    guard
      let made = PacketWakeBindingSet(
        slots: bindingSlots, buckets: lookupBuckets, gate: UnsafePointer(gate))
    else {
      sourceSlots.deallocate()
      ownerBuckets.deallocate()
      deviceBuckets.deallocate()
      bindingSlots.deallocate()
      lookupBuckets.deallocate()
      gate.deinitialize(count: 1)
      gate.deallocate()
      return nil
    }
    set = made
    for endpoint in endpoints {
      guard set.addDevice(
        endpoint.device, worker: endpoint.worker, watch: endpoint.watch,
        binding: endpoint.binding)
      else { return nil }
    }
  }

  deinit {
    gate.deinitialize(count: 1)
    gate.deallocate()
    sourceSlots.deallocate()
    ownerBuckets.deallocate()
    deviceBuckets.deallocate()
    bindingSlots.deallocate()
    lookupBuckets.deallocate()
  }

  /// A wake pattern for UDP datagrams to `port`: the destination port of an
  /// IPv4 packet without options.
  func wakeOnPort(_ port: UInt16, owner: UInt64, device: UInt64) -> UInt64 {
    guard
      let pattern = WakePattern(
        offset: 22, data: [UInt8(port >> 8), UInt8(port & 0xff)], mask: [0xff, 0xff])
    else { return 0 }
    return registry.register(owner: owner, device: device, kind: .networkPattern, pattern: pattern)
  }

  func armBinding(_ source: WakeSource, _ token: UInt64) -> Bool {
    guard set.handles(source) else { return true }
    return set.arm(
      source, token: token,
      kick: { [unowned self] in kicks += 1 },
      match: { [unowned self] device, sleep, count, byteAt in
        askedDevices.append(device)
        return registry.matchPacket(device: device, token: sleep, count: count, byteAt: byteAt)
      },
      woke: { [unowned self] in woke.append($0) })
  }

  func disarmBinding(_ source: WakeSource, _ token: UInt64) -> Bool {
    guard set.handles(source) else { return true }
    return set.disarm(source, token: token)
  }

  /// Admit a sleep's gate and arm every registered source for it through
  /// the binding set's registry dispatch, as a kernel composition does.
  func sleep() -> UInt64? {
    guard let token = gate.pointee.arm() else { return nil }
    var scratch = [UInt64](repeating: 0, count: max(registry.count, 1))
    let armed = scratch.withUnsafeMutableBufferPointer { scratch in
      set.armForSleep(
        registry: &registry, token: token, scratch: scratch,
        kick: { [unowned self] in kicks += 1 },
        match: { [unowned self] device, sleep, count, byteAt in
          askedDevices.append(device)
          return registry.matchPacket(device: device, token: sleep, count: count, byteAt: byteAt)
        },
        woke: { [unowned self] in woke.append($0) },
        armOther: { [unowned self] source, _ in
          boardArmed.append(source.id)
          return true
        },
        disarmOther: { [unowned self] source, _ in
          boardDisarmed.append(source.id)
        })
    }
    guard armed else { return nil }
    return token
  }

  func resume(_ token: UInt64) -> Bool {
    set.disarmForSleep(registry: &registry, token: token) { [unowned self] source, _ in
      boardDisarmed.append(source.id)
      return true
    }
  }

  // Noncopyable table and registry values cannot be passed through Swift
  // Testing's macros, so the fixture exposes copyable operations instead.
  func source(id: UInt64) -> WakeSource? { registry.source(id: id) }
  func handlesTable(_ source: WakeSource) -> Bool { set.handles(source) }
  func tableCount() -> Int { set.count }
  func hasTableDevice(_ device: UInt64) -> Bool { set.hasDevice(device) }
  func removeTableDevice(_ device: UInt64) -> Bool { set.removeDevice(device) }
  func addTableDevice(_ device: UInt64, endpoint: Int) -> Bool {
    set.addDevice(
      device, worker: endpoints[endpoint].worker, watch: endpoints[endpoint].watch,
      binding: endpoints[endpoint].binding)
  }
  func armTableWithoutWake(_ source: WakeSource, token: UInt64) -> Bool {
    set.arm(source, token: token, kick: {}, match: { _, _, _, _ in nil })
  }

  func receive(_ packet: [UInt8], endpoint: Int, at now: UInt64) {
    endpoints[endpoint].receive(packet, at: now)
  }

  func udp(to port: UInt16, destination interface: UInt32, _ payload: [UInt8] = [1, 2, 3]) -> [UInt8] {
    let route = UdpRoute(
      family: .v4, source: Self.peer, destination: [192, 0, 2, UInt8(interface)],
      sourcePort: 40_000, destinationPort: port, hops: 64, mtu: 1500)
    guard case .packet(let packet) = udpOutput(route, payload) else { return [] }
    return packet
  }

  func armed(_ token: UInt64) -> Bool { gate.pointee.armed(token) }
  func cause(_ token: UInt64) -> WakeCause? { gate.pointee.cause(token) }
}

@Test func patternsAcrossDevicesShareOneFixedBindingTable() throws {
  let firstDevice: UInt64 = 0x700
  let secondDevice: UInt64 = 0x900
  let machine = try #require(BindingMachine(endpointDevices: [firstDevice, secondDevice]))
  let firstSource = machine.wakeOnPort(5000, owner: 41, device: firstDevice)
  let secondSource = machine.wakeOnPort(5000, owner: 42, device: secondDevice)
  #expect(firstSource != 0 && secondSource != 0)

  let token = try #require(machine.sleep())
  #expect(machine.tableCount() == 2)
  #expect(machine.endpoints[0].worker.packetFilterCount(.ingress) == 1)
  #expect(machine.endpoints[1].worker.packetFilterCount(.ingress) == 1)
  #expect(machine.endpoints[0].binding.pointee.armedPatternCount == 1)
  #expect(machine.endpoints[1].binding.pointee.armedPatternCount == 1)
  #expect(machine.endpoints[0].binding.pointee.attachedSleep == token)
  #expect(machine.endpoints[1].binding.pointee.attachedSleep == token)

  machine.receive(
    machine.udp(to: 5000, destination: machine.endpoints[1].interface), endpoint: 1, at: 1)
  #expect(machine.cause(token) == .networkPattern)
  #expect(machine.askedDevices == [secondDevice])
  #expect(
    machine.woke
      == [WakeEvent(source: secondSource, owner: 42, device: secondDevice, cause: .networkPattern)])
  #expect(machine.kicks == 1)

  #expect(machine.resume(token))
  #expect(machine.endpoints[0].worker.packetFilterCount(.ingress) == 0)
  #expect(machine.endpoints[1].worker.packetFilterCount(.ingress) == 0)
  #expect(machine.endpoints[0].binding.pointee.armedPatternCount == 0)
  #expect(machine.endpoints[1].binding.pointee.armedPatternCount == 0)
  #expect(machine.endpoints[0].watch.pointee.watching == 0)
  #expect(machine.endpoints[1].watch.pointee.watching == 0)
}

@Test func severalPatternsOfEachDeviceStillShareThatDevicesTap() throws {
  let firstDevice: UInt64 = 0x700
  let secondDevice: UInt64 = 0x900
  let machine = try #require(BindingMachine(endpointDevices: [firstDevice, secondDevice]))
  #expect(machine.wakeOnPort(5000, owner: 41, device: firstDevice) != 0)
  #expect(machine.wakeOnPort(7000, owner: 42, device: firstDevice) != 0)
  #expect(machine.wakeOnPort(9000, owner: 43, device: secondDevice) != 0)

  let token = try #require(machine.sleep())
  #expect(machine.endpoints[0].worker.packetFilterCount(.ingress) == 1)
  #expect(machine.endpoints[1].worker.packetFilterCount(.ingress) == 1)
  #expect(machine.endpoints[0].binding.pointee.armedPatternCount == 2)
  #expect(machine.endpoints[1].binding.pointee.armedPatternCount == 1)

  machine.receive(
    machine.udp(to: 7000, destination: machine.endpoints[0].interface), endpoint: 0, at: 1)
  #expect(machine.cause(token) == .networkPattern)
  #expect(machine.askedDevices == [firstDevice])
  #expect(machine.resume(token))
  #expect(machine.endpoints[0].binding.pointee.armedPatternCount == 0)
  #expect(machine.endpoints[1].binding.pointee.armedPatternCount == 0)
  #expect(machine.endpoints[0].worker.packetFilterCount(.ingress) == 0)
  #expect(machine.endpoints[1].worker.packetFilterCount(.ingress) == 0)
}

@Test func bindingSetRefusesUnknownOrDuplicateDevicesWithoutChangingThem() throws {
  let device: UInt64 = 0x700
  let machine = try #require(BindingMachine(endpointDevices: [device]))
  #expect(!machine.addTableDevice(device, endpoint: 0))
  #expect(!machine.addTableDevice(0, endpoint: 0))
  #expect(machine.tableCount() == 1)
  let full = try #require(BindingMachine(
    endpointDevices: [device], bindingSlots: 1, lookupBuckets: 1))
  #expect(!full.addTableDevice(0x900, endpoint: 0))
  #expect(full.tableCount() == 1)

  let unknown = machine.wakeOnPort(5000, owner: 41, device: 0xdeaf)
  #expect(unknown != 0)
  let source = try #require(machine.source(id: unknown))
  #expect(!machine.handlesTable(source))
  #expect(!machine.armTableWithoutWake(source, token: 99))
  #expect(machine.endpoints[0].worker.packetFilterCount(.ingress) == 0)
  #expect(machine.endpoints[0].binding.pointee.armedPatternCount == 0)

  #expect(machine.removeTableDevice(device))
  #expect(machine.tableCount() == 0)
  #expect(!machine.hasTableDevice(device))
  #expect(machine.addTableDevice(device, endpoint: 0))
  #expect(machine.tableCount() == 1)
}

@Test func aDeviceCannotLeaveTheTableWhileASleepNeedsItsTap() throws {
  let device: UInt64 = 0x700
  let machine = try #require(BindingMachine(endpointDevices: [device]))
  #expect(machine.wakeOnPort(5000, owner: 41, device: device) != 0)
  let token = try #require(machine.sleep())
  #expect(!machine.removeTableDevice(device))
  #expect(machine.endpoints[0].worker.packetFilterCount(.ingress) == 1)
  #expect(machine.resume(token))
  #expect(machine.removeTableDevice(device))
}

@Test func registryDispatchRoutesBindingsAndBoardSourcesToTheirOwners() throws {
  let device: UInt64 = 0x700
  let machine = try #require(BindingMachine(endpointDevices: [device]))
  #expect(machine.wakeOnPort(5000, owner: 41, device: device) != 0)
  let interrupt = machine.registry.register(
    owner: 42, device: device, kind: .interrupt, pattern: nil)
  let timer = machine.registry.register(owner: 43, device: 0, kind: .timer, pattern: nil)
  #expect(interrupt != 0 && timer != 0)

  let token = try #require(machine.sleep())
  #expect(machine.boardArmed == [interrupt, timer])
  #expect(machine.endpoints[0].worker.packetFilterCount(.ingress) == 1)
  #expect(machine.endpoints[0].binding.pointee.armedPatternCount == 1)

  #expect(machine.resume(token))
  #expect(machine.boardDisarmed == [interrupt, timer])
  #expect(machine.endpoints[0].worker.packetFilterCount(.ingress) == 0)
  #expect(machine.endpoints[0].binding.pointee.armedPatternCount == 0)
}

@Test func rollbackUntapsEachDeviceOnlyAfterItsLastSharedPattern() throws {
  let firstDevice: UInt64 = 0x700
  let secondDevice: UInt64 = 0x900
  let machine = try #require(BindingMachine(endpointDevices: [firstDevice, secondDevice]))
  #expect(machine.wakeOnPort(5000, owner: 41, device: firstDevice) != 0)
  #expect(machine.wakeOnPort(7000, owner: 42, device: firstDevice) != 0)
  #expect(machine.wakeOnPort(9000, owner: 43, device: secondDevice) != 0)
  let interrupt = machine.registry.register(
    owner: 44, device: firstDevice, kind: .interrupt, pattern: nil)
  #expect(interrupt != 0)
  guard let token = machine.gate.pointee.arm() else {
    #expect(Bool(false), "the test gate admits a sleep")
    return
  }

  var scratch = [UInt64](repeating: 0, count: machine.registry.count)
  var filterCounts: [[Int]] = []
  let armed = scratch.withUnsafeMutableBufferPointer { scratch in
    machine.registry.armForSleep(
      token: token, scratch: scratch,
      arm: { source, token in
        if source.id == interrupt { return false }
        return machine.armBinding(source, token)
      },
      disarm: { source, token in
        _ = machine.disarmBinding(source, token)
        filterCounts.append([
          machine.endpoints[0].worker.packetFilterCount(.ingress),
          machine.endpoints[1].worker.packetFilterCount(.ingress),
        ])
      })
  }

  #expect(!armed)
  #expect(filterCounts == [[1, 0], [1, 0], [0, 0]])
  #expect(machine.endpoints[0].binding.pointee.armedPatternCount == 0)
  #expect(machine.endpoints[1].binding.pointee.armedPatternCount == 0)
  #expect(machine.endpoints[0].watch.pointee.watching == 0)
  #expect(machine.endpoints[1].watch.pointee.watching == 0)
}

private func nanoseconds(_ body: () -> Void) -> UInt64 {
  let clock = ContinuousClock()
  let began = clock.now
  body()
  let spent = clock.now - began
  return UInt64(spent.components.seconds) * 1_000_000_000
    + UInt64(spent.components.attoseconds / 1_000_000_000)
}

// What dispatch pays to find a device follows that device's hash chain, not
// how many unrelated interfaces the machine has.
@Test func bindingLookupCostsTheSameHoweverManyDevicesAreRegistered() throws {
  func cost(devices: Int) throws -> UInt64 {
    let capacity = devices + 1
    var buckets = 1
    while buckets < capacity { buckets <<= 1 }
    let machine = try #require(BindingMachine(
      endpointDevices: [0x700], sources: 8, bindingSlots: capacity, lookupBuckets: buckets))
    for index in 1...devices {
      #expect(machine.addTableDevice(UInt64(index) << 12, endpoint: 0))
    }
    let probe = UInt64(devices) << 12
    var best = UInt64.max
    for _ in 0..<7 {
      best = min(
        best,
        nanoseconds {
          var found = 0
          for _ in 0..<2_000 {
            if machine.hasTableDevice(probe) { found += 1 }
          }
          #expect(found == 2_000)
        })
    }
    return best
  }
  let small = try cost(devices: 16)
  let large = try cost(devices: 4_096)
  print(
    "packet wake binding lookup: 16 devices \(small / 2_000) ns/lookup, 4096 devices \(large / 2_000) ns/lookup"
  )
  #expect(large < small * 4 + 500_000, "lookup follows one hash chain")
}
