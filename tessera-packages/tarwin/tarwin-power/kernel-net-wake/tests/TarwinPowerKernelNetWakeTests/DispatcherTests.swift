import TarwinNet
import TarwinPowerKernel
import TarwinPowerKernelNetWake
import TarwinPowerNetWake
import Testing

@testable import TarwinPower

/// One kernel-matched interface beside the pinned kernel wake-source space,
/// binding table and dispatcher, arranged as a composition pins them.
private final class Machine {
  static let host: [UInt8] = [192, 0, 2, 2]
  static let peer: [UInt8] = [192, 0, 2, 1]
  static let device: UInt64 = 0x700

  let worker = NetWorker(capacity: 16, interface: 7, epoch: 1, entropy: { (0x1234_5678, nil) })
  let gate = UnsafeMutablePointer<WakeGate>.allocate(capacity: 1)
  let watch = UnsafeMutablePointer<PacketWakeWatch>.allocate(capacity: 1)
  let deviceBinding = UnsafeMutablePointer<PacketWakeDeviceBinding>.allocate(capacity: 1)

  private let sourceSlots: UnsafeMutableBufferPointer<WakeSourceSlot>
  private let ownerBuckets: UnsafeMutableBufferPointer<Int>
  private let deviceBuckets: UnsafeMutableBufferPointer<Int>
  private let scratch: UnsafeMutableBufferPointer<UInt64>
  private let sourceState = UnsafeMutablePointer<KernelWakeSourceState>.allocate(capacity: 1)
  let wakeSources = UnsafeMutablePointer<KernelWakeSourceSpace>.allocate(capacity: 1)

  private let bindingSlots: UnsafeMutableBufferPointer<PacketWakeBindingSlot>
  private let lookupBuckets: UnsafeMutableBufferPointer<Int>
  private let bindings = UnsafeMutablePointer<PacketWakeBindingSet>.allocate(capacity: 1)
  let dispatcher = UnsafeMutablePointer<KernelPacketWakeDispatcher>.allocate(capacity: 1)

  var kicks = 0
  var woke: [WakeEvent] = []
  var boardArmed: [UInt64] = []
  var boardRolledBack: [UInt64] = []
  var boardDisarmed: [UInt64] = []

  init(sources: Int = 8) {
    var buckets = 1
    while buckets < sources { buckets <<= 1 }
    sourceSlots = .allocate(capacity: sources)
    sourceSlots.initialize(repeating: WakeSourceSlot())
    ownerBuckets = .allocate(capacity: buckets)
    ownerBuckets.initialize(repeating: -1)
    deviceBuckets = .allocate(capacity: buckets)
    deviceBuckets.initialize(repeating: -1)
    scratch = .allocate(capacity: sources)
    scratch.initialize(repeating: 0)
    sourceState.initialize(
      to: KernelWakeSourceState(
        registry: WakeSourceRegistry(
          slots: sourceSlots, ownerBuckets: ownerBuckets, deviceBuckets: deviceBuckets)!,
        scratch: scratch))
    wakeSources.initialize(to: KernelWakeSourceSpace(state: sourceState))

    bindingSlots = .allocate(capacity: 2)
    bindingSlots.initialize(repeating: PacketWakeBindingSlot())
    lookupBuckets = .allocate(capacity: 2)
    lookupBuckets.initialize(repeating: -1)
    gate.initialize(to: WakeGate())
    watch.initialize(to: PacketWakeWatch())
    deviceBinding.initialize(to: PacketWakeDeviceBinding())
    bindings.initialize(
      to: PacketWakeBindingSet(
        slots: bindingSlots, buckets: lookupBuckets, gate: UnsafePointer(gate))!)
    let added = bindings.pointee.addDevice(
      Self.device, worker: worker, watch: watch, binding: deviceBinding)
    precondition(added, "the pinned binding table admits one test device")
    dispatcher.initialize(
      to: KernelPacketWakeDispatcher(
        space: UnsafePointer(wakeSources), bindings: bindings))
    worker.updateInterfaceAddresses([
      InterfaceAddress(family: .v4, bytes: Self.host, prefixLength: 24)!
    ])
  }

  deinit {
    dispatcher.deinitialize(count: 1)
    dispatcher.deallocate()
    bindings.deinitialize(count: 1)
    bindings.deallocate()
    wakeSources.deinitialize(count: 1)
    wakeSources.deallocate()
    sourceState.deinitialize(count: 1)
    sourceState.deallocate()
    deviceBinding.deinitialize(count: 1)
    deviceBinding.deallocate()
    watch.deinitialize(count: 1)
    watch.deallocate()
    gate.deinitialize(count: 1)
    gate.deallocate()
    bindingSlots.deallocate()
    lookupBuckets.deallocate()
    scratch.deallocate()
    deviceBuckets.deallocate()
    ownerBuckets.deallocate()
    sourceSlots.deallocate()
  }

  /// A wake pattern for UDP datagrams to `port`: the destination port of an
  /// IPv4 packet without options.
  func wakeOnPort(_ port: UInt16, owner: UInt64, device: UInt64 = Machine.device) -> UInt64 {
    guard
      let pattern = WakePattern(
        offset: 22, data: [UInt8(port >> 8), UInt8(port & 0xff)], mask: [0xff, 0xff])
    else { return 0 }
    return wakeSources.pointee.register(
      owner: owner, device: device, kind: .networkPattern, pattern: pattern)
  }

  func interrupt(owner: UInt64, device: UInt64 = Machine.device) -> UInt64 {
    wakeSources.pointee.register(owner: owner, device: device, kind: .interrupt, pattern: nil)
  }

  func arm(_ token: UInt64, boardSucceeds: Bool = true) -> Bool {
    dispatcher.pointee.armForSleep(
      token: token,
      kick: { [unowned self] in kicks += 1 },
      woke: { [unowned self] in woke.append($0) },
      armOther: { [unowned self] source, _ in
        boardArmed.append(source.id)
        return boardSucceeds
      },
      disarmOther: { [unowned self] source, _ in
        boardRolledBack.append(source.id)
      })
  }

  func resume(_ token: UInt64) -> Bool {
    dispatcher.pointee.disarmForSleep(token: token) { [unowned self] source, _ in
      boardDisarmed.append(source.id)
      return true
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

  func armed(_ token: UInt64) -> Bool { gate.pointee.armed(token) }
  func cause(_ token: UInt64) -> WakeCause? { gate.pointee.cause(token) }
}

@Test func dispatcherArmsWorkerTapMatchesExactlyAndDisarmsThroughTheKernelSpace() throws {
  let machine = Machine()
  let pattern = machine.wakeOnPort(5000, owner: 41)
  let interrupt = machine.interrupt(owner: 42)
  #expect(pattern != 0 && interrupt != 0)
  let admitted = machine.gate.pointee.arm()
  let token = try #require(admitted)

  #expect(machine.arm(token))
  #expect(machine.boardArmed == [interrupt])
  #expect(machine.worker.packetFilterCount(.ingress) == 1)
  #expect(machine.deviceBinding.pointee.armedPatternCount == 1)

  machine.receive(machine.udp(to: 6000), at: 1)
  #expect(machine.armed(token))
  #expect(machine.kicks == 0 && machine.woke.isEmpty)

  machine.receive(machine.udp(to: 5000), at: 2)
  #expect(machine.cause(token) == .networkPattern)
  #expect(machine.kicks == 1)
  #expect(
    machine.woke == [
      WakeEvent(source: pattern, owner: 41, device: Machine.device, cause: .networkPattern)
    ])

  #expect(machine.resume(token))
  #expect(machine.boardDisarmed == [interrupt])
  #expect(machine.worker.packetFilterCount(.ingress) == 0)
  #expect(machine.deviceBinding.pointee.armedPatternCount == 0)
  #expect(machine.watch.pointee.watching == 0)
}

@Test func armingRefusalRollsWorkerTapsBackWithTheRegistriesPinnedScratch() throws {
  let machine = Machine()
  let first = machine.wakeOnPort(5000, owner: 41)
  let second = machine.wakeOnPort(7000, owner: 42)
  let interrupt = machine.interrupt(owner: 43)
  #expect(first != 0 && second != 0 && interrupt != 0)
  let admitted = machine.gate.pointee.arm()
  let token = try #require(admitted)

  #expect(!machine.arm(token, boardSucceeds: false))
  #expect(machine.boardArmed == [interrupt])
  #expect(machine.boardRolledBack.isEmpty, "the refused board source itself never armed")
  #expect(machine.worker.packetFilterCount(.ingress) == 0)
  #expect(machine.deviceBinding.pointee.armedPatternCount == 0)
  #expect(machine.deviceBinding.pointee.attachedSleep == 0)
  #expect(machine.watch.pointee.watching == 0)
  #expect(!machine.wakeSources.pointee.withRegistry { $0.isArmed(id: first) })
  #expect(!machine.wakeSources.pointee.withRegistry { $0.isArmed(id: second) })
}

@Test func onlyArmedSourcesReachTheWholeSleepDispatcher() throws {
  let machine = Machine()
  let packet = machine.wakeOnPort(5000, owner: 41)
  let interrupt = machine.interrupt(owner: 42)
  #expect(packet != 0 && interrupt != 0)
  #expect(machine.wakeSources.pointee.setEnabled(owner: 41, id: packet, enabled: false) == .done)
  #expect(machine.wakeSources.pointee.setEnabled(owner: 42, id: interrupt, enabled: false) == .done)
  let admitted = machine.gate.pointee.arm()
  let token = try #require(admitted)

  #expect(machine.arm(token))
  #expect(machine.boardArmed.isEmpty)
  #expect(machine.worker.packetFilterCount(.ingress) == 0)
  machine.receive(machine.udp(to: 5000), at: 1)
  #expect(machine.armed(token))
  #expect(machine.kicks == 0 && machine.woke.isEmpty)
  #expect(machine.resume(token))
}
