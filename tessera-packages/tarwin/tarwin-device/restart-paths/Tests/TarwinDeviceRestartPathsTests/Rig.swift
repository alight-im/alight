import TarwinBlock
import TarwinBlockWire
import TarwinDevice
import TarwinDeviceKernel
import TarwinDeviceRestartPaths
import TarwinIPC
import TarwinIoCompletion
import TarwinNet
import TarwinNetWire
import XCTest

/// Storage that lives as long as the rig: the kernel's pinned slabs.
final class Arena {
  private var frees: [() -> Void] = []
  func slab<T: ~Copyable>(_ type: T.Type, _ count: Int, _ make: () -> T) -> UnsafeMutableBufferPointer<T> {
    let buffer = UnsafeMutableBufferPointer<T>.allocate(capacity: count)
    for i in 0..<count { buffer.baseAddress!.advanced(by: i).initialize(to: make()) }
    frees.append { buffer.deallocate() }
    return buffer
  }
  func raw(_ count: Int) -> UnsafeMutableBufferPointer<Int> {
    let buffer = UnsafeMutableBufferPointer<Int>.allocate(capacity: count)
    frees.append { buffer.deallocate() }
    return buffer
  }
  func ring(producer: Bool) -> RingEndpoint {
    let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096 + 8192, alignment: 4096)
    frees.append { memory.deallocate() }
    return IoRingMapping(initializing: memory, count: 64, stride: 64)!.endpoint(
      completion: false, producer: producer)!
  }
  func one<T: ~Copyable>(_ value: consuming T) -> UnsafeMutablePointer<T> {
    let pointer = UnsafeMutablePointer<T>.allocate(capacity: 1)
    pointer.initialize(to: value)
    frees.append { pointer.deallocate() }
    return pointer
  }
  deinit { for free in frees { free() } }
}

/// The block layer, network stack and stream subsystem of a test machine:
/// real queues, found by the name their path was attached with.
final class Machine: DeviceDataPathMachine {
  var clock: UInt64 = 0
  var block: [UInt64: UnsafeMutablePointer<PortBlockQueue>] = [:]
  var interfaces: [UInt64: UnsafeMutablePointer<InterfaceRegistration>] = [:]
  var transmit: [UInt64: UnsafeMutablePointer<InterfaceTxQueue>] = [:]
  var receive: [UInt64: [UnsafeMutablePointer<InterfaceRxQueue>]] = [:]
  /// What the replacement driver instance has attached so far.
  var attached: Set<UInt64> = []
  var gapReady = true
  var events: [String] = []
  var retired: [(key: UInt64, pin: UInt64, result: TxDisposition)] = []
  var reclaimed: [UInt64] = []
  var diagnostics: [DeviceDiagnostic] = []
  var reports: [(group: UInt64, epoch: UInt64, report: DeviceRestartReport)] = []

  func now() -> UInt64 { clock }
  func withBlockQueue(_ name: UInt64, _ body: (inout PortBlockQueue) -> Bool) -> Bool {
    guard let queue = block[name] else { return false }
    return body(&queue.pointee)
  }
  func blockAttached(_ name: UInt64) -> Bool { attached.contains(name) }
  func blockResumed(_ name: UInt64) { events.append("block-resumed-\(name)") }
  func blockEnded(_ name: UInt64) { events.append("block-ended-\(name)") }
  func withInterface(_ name: UInt64, _ body: (inout InterfaceRegistration) -> Bool) -> Bool {
    guard let interface = interfaces[name] else { return false }
    return body(&interface.pointee)
  }
  func withTransmitQueue(
    _ name: UInt64,
    _ body: (inout InterfaceTxQueue, (UInt64, UInt64, TxDisposition) -> Void) -> Bool
  ) -> Bool {
    guard let queue = transmit[name] else { return false }
    return body(&queue.pointee) { self.retired.append(($0, $1, $2)) }
  }
  func withReceiveQueue(
    _ name: UInt64, queue: UInt32, _ body: (inout InterfaceRxQueue, (UInt64) -> Void) -> Bool
  ) -> Bool {
    guard let queues = receive[name], Int(queue) < queues.count else { return false }
    return body(&queues[Int(queue)].pointee) { self.reclaimed.append($0) }
  }
  func networkAttached(_ name: UInt64) -> Bool { attached.contains(name) }
  func networkResumed(_ name: UInt64) { events.append("net-resumed-\(name)") }
  func networkEnded(_ name: UInt64) { events.append("net-ended-\(name)") }
  func streamEnded(_ name: UInt64, kind: DeviceDataPathKind) {
    events.append("stream-ended-\(name)-\(kind)")
  }
  func signalStreamGap(group: UInt64) -> Bool {
    events.append("gap-\(group)")
    return gapReady
  }
  func report(_ diagnostic: DeviceDiagnostic) { diagnostics.append(diagnostic) }
  func resumed(group: UInt64, epoch: UInt64, report: DeviceRestartReport) {
    reports.append((group, epoch, report))
  }
}

/// The composition's own group teardown: it records the steps it was asked.
struct Fence: GroupTeardown {
  let machine: Machine
  mutating func maskInterrupts(group: UInt64) -> Bool { note("mask", group) }
  mutating func revokeMaps(group: UInt64) -> Bool { note("maps", group) }
  mutating func retireDma(group: UInt64) -> Bool { note("dma", group) }
  mutating func reset(group: UInt64) -> Bool { note("reset", group) }
  private func note(_ step: String, _ group: UInt64) -> Bool {
    machine.events.append("\(step)-\(group)")
    return true
  }
}

struct Ports: IoPorts, ~Copyable {
  var port: CompletionPort
  mutating func retainPort(_ k: UInt64) -> Bool { k == 7 }
  mutating func withLockedPort(_ k: UInt64, _ visit: (inout CompletionPort) -> Void) {
    precondition(k == 7)
    visit(&port)
  }
  mutating func releasePort(_ k: UInt64) {}
  mutating func wakePort(_ k: UInt64, count: Int) {}
}

/// The restart table, the path table and a machine of real queues.
final class Rig {
  let arena = Arena()
  let machine = Machine()
  let restarts: UnsafeMutablePointer<KernelDeviceRestarts>
  let paths: UnsafeMutablePointer<DeviceDataPaths>
  var hardware: DeviceDataPathHardware<Machine>

  init(groups: Int = 8, paths count: Int = 16) {
    var buckets = 1
    while buckets < max(groups, count) * 2 { buckets *= 2 }
    restarts = arena.one(
      KernelDeviceRestarts(
        records: arena.slab(DeviceRestartRecord.self, groups) { DeviceRestartRecord() },
        groupIndex: arena.raw(buckets), nodeIndex: arena.raw(buckets))!)
    paths = arena.one(
      DeviceDataPaths(
        records: arena.slab(DeviceDataPathRecord.self, count) { DeviceDataPathRecord() },
        groupIndex: arena.raw(buckets))!)
    hardware = DeviceDataPathHardware(paths: UnsafePointer(paths), machine: machine)
  }

  func lease(_ group: UInt64, _ epoch: UInt64) -> GroupLease {
    GroupLease(node: group + 100, group: group, process: epoch, epoch: epoch)
  }

  /// A driver instance takes the device of `group`.
  func admit(_ group: UInt64, epoch: UInt64) -> RestartAdmission {
    restarts.pointee.admit(
      lease(group, epoch), koid: 1_000 + epoch,
      budget: paths.pointee.budget(of: group) ?? .other(100), hardware: &hardware)
  }

  /// The driver instance of `group` lost its lease: the whole teardown, in
  /// the registry's order.
  func tearDown(_ group: UInt64) {
    var teardown = RestartTeardown(
      restarts: UnsafePointer(restarts), inner: Fence(machine: machine), hardware: hardware)
    XCTAssertTrue(teardown.maskInterrupts(group: group))
    XCTAssertTrue(teardown.revokeMaps(group: group))
    XCTAssertTrue(teardown.retireDma(group: group))
    XCTAssertTrue(teardown.reset(group: group))
  }

  func poll() { restarts.pointee.poll(limit: 16, hardware: &hardware) }

  // MARK: Queues

  func blockQueue(_ name: UInt64, group: UInt64, depth: Int = 8) -> DeviceDataPath {
    let limits = BlockLimits(
      capacity: 1 << 20, blockBytes: 512, maxVectors: 4, flush: true, fua: false,
      discard: false, zero: false, readOnly: false)!
    machine.block[name] = arena.one(
      PortBlockQueue(
        limits: limits, queueCount: 1, depth: UInt32(depth),
        slots: arena.slab(BlockPortSlot.self, depth) { BlockPortSlot() })!)
    return paths.pointee.attachBlock(group: group, name: name)!
  }

  func ports(_ capacity: Int = 16) -> Ports {
    Ports(port: CompletionPort(storage: arena.slab(PortSlot.self, capacity) { PortSlot() })!)
  }

  func interface(_ name: UInt64, group: UInt64, receiveQueues: Int = 2) -> DeviceDataPath {
    machine.interfaces[name] = arena.one(
      InterfaceRegistration(
        index: UInt32(name), kind: .hardware, hardwareAddress: LinkAddress(0x02_00_00_00_00_01),
        mtuRange: 68...1500, queueCount: UInt32(receiveQueues))!)
    machine.transmit[name] = arena.one(
      InterfaceTxQueue(
        packets: arena.slab(TxSlot.self, 16) { TxSlot() },
        flows: arena.slab(TxFlow.self, 16) { TxFlow() }))
    machine.receive[name] = (0..<receiveQueues).map {
      arena.one(
        InterfaceRxQueue(
          queue: UInt32($0), maximum: 1514, slots: arena.slab(RxSlot.self, 8) { RxSlot() })!)
    }
    return paths.pointee.attachNetwork(
      group: group, name: name, receiveQueues: UInt32(receiveQueues))!
  }
}
