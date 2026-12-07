import Foundation
import TarwinABI
import TarwinCallKernel
import TarwinDevice
import TarwinDeviceKernel
import TarwinKernelCalls
import TarwinObject
import TarwinObjectCalls
import TarwinSyscall
import XCTest

typealias Context = KernelCallContext<Host.Machine>
typealias Devices = KernelDeviceContext<Host.Machine>

private func status(_ code: UInt32) -> UInt64 { syscallStatus(code, 5) }

/// One process's view of the kernel: the device slot providers registered
/// over the kernel device context, and the handle calls beside them.
struct DeviceKernel {
  let host: Host
  let process: UnsafeMutablePointer<ProcessCallState>
  var devices: Devices
  var deviceRoot: DeviceRootCalls<Devices>
  var config: DeviceConfigCalls<Devices>
  var power: DevicePowerCall<Devices>
  var reset: DeviceResetCall<Devices>
  var mmio: MmioCalls<Devices>
  var domain: SlotDomainCall<Devices>
  var dma: DmaCreateCall<Devices>
  var interrupts: InterruptsCalls<Devices>
  var complete: InterruptCompleteCall<Devices>
  var firmware: FirmwareCalls<Devices>
  var doorbell: DoorbellGrantCall<Devices>
  var handles: HandleCalls<Context>
  /// The process's names for the DeviceRoot resource, for another resource
  /// and for itself.
  var root: UInt64 = 0
  var other: UInt64 = 0
  var me: UInt64 = 0

  init(_ host: Host, _ process: UnsafeMutablePointer<ProcessCallState>, thread: Int = 0) {
    self.host = host
    self.process = process
    let context = host.context(process, thread: thread)
    devices = Devices(calls: context, devices: UnsafePointer(host.devices))
    deviceRoot = DeviceRootCalls(devices)
    config = DeviceConfigCalls(devices)
    power = DevicePowerCall(devices)
    reset = DeviceResetCall(devices)
    mmio = MmioCalls(devices)
    domain = SlotDomainCall(devices)
    dma = DmaCreateCall(devices)
    interrupts = InterruptsCalls(devices)
    complete = InterruptCompleteCall(devices)
    firmware = FirmwareCalls(devices)
    doorbell = DoorbellGrantCall(devices)
    handles = HandleCalls(context: context)
    root = install(UnsafePointer(host.deviceRoot), rights: ResourceDirectory.maximumRights)
    other = install(UnsafePointer(host.otherResource), rights: ResourceDirectory.maximumRights)
    me = install(process.pointee.header, rights: TarwinRights.manage | TarwinRights.inspect)
  }

  /// What the launcher does when it hands a process its first handles.
  mutating func install(_ header: UnsafePointer<ObjectHeader>, rights: UInt64) -> UInt64 {
    devices.calls.withWriter { table, _ in
      guard case .installed(let name) = table.install(header, rights: rights) else { return 0 }
      return name
    }
  }

  mutating func call(_ number: UInt64, _ arguments: [UInt64]) -> CallResult {
    switch number {
    case TarwinCall.deviceRootCreateSlot, TarwinCall.deviceRootChange,
      TarwinCall.deviceRootSnapshotNode, TarwinCall.deviceRootChangeEvent:
      return deviceRoot.call(number, arguments)
    case TarwinCall.deviceSlotConfigRead, TarwinCall.deviceSlotConfigWrite:
      return config.call(number, arguments)
    case TarwinCall.deviceSlotSetPowerState: return power.call(number, arguments)
    case TarwinCall.deviceSlotReset: return reset.call(number, arguments)
    case TarwinCall.deviceSlotMmioRanges, TarwinCall.mmioRangeMap:
      return mmio.call(number, arguments)
    case TarwinCall.deviceSlotIommuDomain: return domain.call(number, arguments)
    case TarwinCall.dmaBufferCreate: return dma.call(number, arguments)
    case TarwinCall.deviceSlotInterrupts, TarwinCall.deviceSlotAllocateVectors:
      return interrupts.call(number, arguments)
    case TarwinCall.interruptComplete: return complete.call(number, arguments)
    case TarwinCall.deviceSlotFirmwareCall: return firmware.call(number, arguments)
    case TarwinCall.mmioRangeGrantDoorbell: return doorbell.call(number, arguments)
    default: return handles.call(number, arguments)
    }
  }

  /// A slot of `node` for this process itself.
  mutating func slot(_ node: UInt64, file: StaticString = #filePath, line: UInt = #line) -> UInt64 {
    let made = devices.createSlot(root: root, node: node, driver: me)
    XCTAssertEqual(made.status, 0, file: file, line: line)
    return made.first
  }

  mutating func close(_ name: UInt64, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(call(TarwinCall.handleClose, [name]).status, 0, file: file, line: line)
  }

  mutating func read(_ slot: UInt64, _ offset: UInt64) -> CallResult {
    call(TarwinCall.deviceSlotConfigRead, [slot, offset, 4])
  }
  mutating func write(_ slot: UInt64, _ offset: UInt64, _ value: UInt64, width: UInt64 = 4)
    -> CallResult
  {
    call(TarwinCall.deviceSlotConfigWrite, [slot, offset, width, value])
  }
}

extension Host {
  /// Commit an inventory: the kernel's enumeration, not a call.
  func plug(_ inventory: [HardwareDevice], reason: Unplug = .orderly) -> Bool {
    devices.pointee.reconcile { registry in
      var teardown = BoardTeardown(board: board)
      return inventory.withUnsafeBufferPointer { devices in
        registry.stage(devices, replaced: UnsafeBufferPointer(start: nil, count: 0), reason: reason)
      } && registry.commit(&teardown)
    }
  }

  /// Commit an inventory on a machine with transparent driver restart.
  func replug(_ inventory: [HardwareDevice], reason: Unplug = .orderly) -> Bool {
    let staged = devices.pointee.reconcile { registry in
      inventory.withUnsafeBufferPointer { devices in
        registry.stage(devices, replaced: UnsafeBufferPointer(start: nil, count: 0), reason: reason)
      }
    }
    var dma = HostDma(board: board)
    var doorbells = BoardDoorbells(board: board)
    return staged
      && devices.pointee.commit(
        restarts: UnsafePointer(restarts), teardown: BoardTeardown(board: board),
        hardware: BoardRestart(board: board), dma: &dma, doorbells: &doorbells)
  }

  /// The restart table's deferred work.
  func pollRestarts() {
    var hardware = BoardRestart(board: board)
    restarts.pointee.poll(limit: 1 << 20, hardware: &hardware)
  }

  /// The node identifier the registry gave the function with requester `id`.
  func node(_ id: UInt16, file: StaticString = #filePath, line: UInt = #line) -> UInt64 {
    let found = devices.pointee.reconcile { registry -> UInt64? in
      guard case .snapshot(_, let count) = registry.change(deviceRoot: true, after: nil) else {
        return nil
      }
      for index in 0..<count {
        if let node = registry.snapshotNode(at: index),
          node.device.location == .pci(segment: 0, requester: id)
        {
          return node.id
        }
      }
      return nil
    }
    XCTAssertNotNil(found, file: file, line: line)
    return found ?? 0
  }

  func settleAll() {
    var teardown = teardown()
    var dma = HostDma(board: board)
    var doorbells = BoardDoorbells(board: board)
    devices.pointee.settle(
      limit: 1 << 20, cpu: 0, teardown: &teardown, dma: &dma, doorbells: &doorbells,
      signal: { _ in }, dispose: { _ in XCTFail("a client's last reference was a doorbell's") })
  }
}

final class DeviceSpaceTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  /// Nanoseconds per exact group withdrawal while that many leased slots
  /// exist. Setup is outside the measurement; the measured operation must
  /// use the group index rather than scan the slot pool.
  private func measureWithdrawals(population: Int) -> Double {
    var best = UInt64.max
    for _ in 0..<3 {
      // Every round uses a fresh population, so the timed work really queues
      // one object per lookup instead of measuring already queued no-ops.
      let host = Host(slots: population + 1, devices: population + 1)
      XCTAssertTrue(host.plug((1...population).map { function(UInt16($0), group: UInt64($0)) }))
      var driver = DeviceKernel(host, host.process(handles: population + 16))
      for id in 1...population { _ = driver.slot(host.node(UInt16(id))) }
      let start = Self.nanoseconds()
      for group in 1...population { host.devices.pointee.withdrawGroup(UInt64(group)) }
      best = min(best, Self.nanoseconds() - start)
      XCTAssertEqual(host.devices.pointee.pendingCount, population)
    }
    return Double(best) / Double(population)
  }

  func testGroupWithdrawalIsFlatInTheSlotPopulation() {
    let small = measureWithdrawals(population: 16)
    let large = measureWithdrawals(population: 2_000)
    print("hot-plug group withdrawal: \(small) ns at 16 slots, \(large) ns at 2000")
    XCTAssertLessThan(large, small * 4)
  }

  /// A hot-plug publication freezes slot admission before the platform
  /// inventory is sampled, and the committed removal changes the registry.
  func testHotplugPublicationFreezesEnumerationThenCommitsRemoval() {
    let host = Host(slots: 2)
    XCTAssertTrue(host.plug([function(1, group: 7)]))
    let empty: [HardwareDevice] = []
    var observedFrozen = false
    var result: DeviceHotplugPublication?
    empty.withUnsafeBufferPointer { devices in
      let replaced = UnsafeBufferPointer<DeviceLocation>(start: nil, count: 0)
      result = host.devices.pointee.publishHotplug(
        restarts: UnsafePointer(host.restarts), teardown: BoardTeardown(board: host.board),
        hardware: BoardRestart(board: host.board)
      ) { registry in
        if case .transitioning = registry.change(deviceRoot: true, after: nil) {
          observedFrozen = true
        }
        return DeviceHotplugInventory(
          devices: devices, replaced: replaced, removalReason: .surprise)
      }
    }
    XCTAssertEqual(result, .committed)
    XCTAssertTrue(observedFrozen)
    XCTAssertNil(host.devices.pointee.reconcile { registry in registry.snapshotNode(at: 0) })
  }

  /// A hot-plug commit is the lease's revocation boundary, not a hint the
  /// driver may close later: the group's doorbell and DMA mappings are
  /// retired inside that commit and the still-open slot object is queued as
  /// withdrawn. Settling then drops the space's references without waiting
  /// for the uncooperative driver to close its handle.
  func testHotplugCommitRetiresObjectMappingsAndWithdrawsAnOpenSlot() {
    let page: UInt64 = 4096
    let base: UInt64 = 0x4000_0000
    let card = function(
      1, group: 7,
      mmio: [MmioAperture(range: DeviceRange(base: base, length: 4 * page), frameBuffer: false)])
    let neighbour = function(2, group: 8)
    let host = Host(slots: 4, mappings: 4, buffers: 4, interrupts: 2, doorbells: 2)
    XCTAssertTrue(host.plug([card, neighbour]))
    let node = host.node(1)
    host.board.designated[node] = [.init(aperture: 0, offset: page)]

    var driver = DeviceKernel(host, host.process(handles: 32))
    let slot = driver.slot(node)
    let neighbourSlot = driver.slot(host.node(2))
    let ranges = driver.ranges(slot)
    let clientProcess = host.process(handles: 4)
    let client = driver.install(clientProcess.pointee.header, rights: TarwinRights.transfer)
    XCTAssertEqual(driver.grant(ranges[0], client, page), 0)
    let domain = driver.domain(of: slot)
    let memory = driver.memory(bytes: 2 * page)
    let mapping = driver.map(domain, memory, bytes: page)
    XCTAssertEqual(mapping.status, 0)
    XCTAssertEqual(host.board.bellMappings.count, 1)
    XCTAssertEqual(host.board.pins.count, 1)
    XCTAssertTrue(host.board.reaches(group: 7, mapping.second))

    let remaining = [neighbour]
    var publication: DeviceHotplugPublication?
    remaining.withUnsafeBufferPointer { devices in
      let replaced = UnsafeBufferPointer<DeviceLocation>(start: nil, count: 0)
      var dma = HostDma(board: host.board)
      var doorbells = BoardDoorbells(board: host.board)
      publication = host.devices.pointee.publishHotplug(
        restarts: UnsafePointer(host.restarts), teardown: BoardTeardown(board: host.board),
        hardware: BoardRestart(board: host.board), dma: &dma, doorbells: &doorbells
      ) { _ in
        DeviceHotplugInventory(devices: devices, replaced: replaced, removalReason: .surprise)
      }
    }
    XCTAssertEqual(publication, .committed)
    // The hardware-visible state is gone synchronously, before the driver
    // closes anything and before the lifecycle settler runs.
    XCTAssertEqual(host.board.bellMappings, [])
    XCTAssertFalse(host.board.reaches(group: 7, mapping.second))
    XCTAssertEqual(host.board.pins.count, 0)
    XCTAssertTrue(host.board.teardown.contains("bell-7"))
    XCTAssertEqual(driver.read(slot, 0).status, status(70))
    XCTAssertEqual(host.devices.pointee.pendingCount, 1)

    // The queued withdrawal is exact even though the handle stays open.
    host.settleAll()
    XCTAssertEqual(host.devices.pointee.pendingCount, 0)
    XCTAssertEqual(driver.read(slot, 0).status, status(70))
    // Exact withdrawal is not a pool-wide invalidation: the unaffected
    // neighbour's still-open slot keeps working.
    XCTAssertEqual(driver.read(neighbourSlot, 0).status, 0)
  }

  /// A doorbell unmap that cannot finish keeps the hot-plug transaction
  /// quarantined; retrying the same commit resumes exactly there and only
  /// then withdraws the open slot object.
  func testHotplugCommitRetriesAnUnfinishedDoorbellUnmapBeforeWithdrawal() {
    let page: UInt64 = 4096
    let card = function(
      1, group: 7,
      mmio: [MmioAperture(range: DeviceRange(base: 0x4000_0000, length: 4 * page), frameBuffer: false)])
    let host = Host(slots: 2, doorbells: 1)
    XCTAssertTrue(host.plug([card]))
    let node = host.node(1)
    host.board.designated[node] = [.init(aperture: 0, offset: page)]
    var driver = DeviceKernel(host, host.process(handles: 16))
    let slot = driver.slot(node)
    let ranges = driver.ranges(slot)
    let clientProcess = host.process(handles: 4)
    let client = driver.install(clientProcess.pointee.header, rights: TarwinRights.transfer)
    XCTAssertEqual(driver.grant(ranges[0], client, page), 0)

    host.board.stuck = ["bell-7"]
    let empty: [HardwareDevice] = []
    var publication: DeviceHotplugPublication?
    empty.withUnsafeBufferPointer { devices in
      let replaced = UnsafeBufferPointer<DeviceLocation>(start: nil, count: 0)
      var dma = HostDma(board: host.board)
      var doorbells = BoardDoorbells(board: host.board)
      publication = host.devices.pointee.publishHotplug(
        restarts: UnsafePointer(host.restarts), teardown: BoardTeardown(board: host.board),
        hardware: BoardRestart(board: host.board), dma: &dma, doorbells: &doorbells
      ) { _ in
        DeviceHotplugInventory(devices: devices, replaced: replaced, removalReason: .surprise)
      }
    }
    XCTAssertEqual(publication, .commitPending)
    XCTAssertEqual(host.board.bellMappings.count, 1)
    XCTAssertEqual(host.devices.pointee.pendingCount, 0)

    host.board.stuck = []
    var dma = HostDma(board: host.board)
    var doorbells = BoardDoorbells(board: host.board)
    XCTAssertTrue(
      host.devices.pointee.commit(
        restarts: UnsafePointer(host.restarts), teardown: BoardTeardown(board: host.board),
        hardware: BoardRestart(board: host.board), dma: &dma, doorbells: &doorbells))
    XCTAssertEqual(host.board.bellMappings, [])
    XCTAssertEqual(host.devices.pointee.pendingCount, 1)
    host.settleAll()
    XCTAssertEqual(host.devices.pointee.pendingCount, 0)
  }

  /// When enumeration cannot produce trustworthy evidence the machine stays
  /// fenced, but a later complete inventory is still the same reconciliation
  /// path and thaws admission when it commits.
  func testRefusedHotplugInventoryKeepsAdmissionFrozenUntilRepair() {
    let host = Host(slots: 2)
    XCTAssertTrue(host.plug([function(1, group: 7)]))
    let node = host.node(1)
    var driver = DeviceKernel(host, host.process(handles: 16))
    let refused = host.devices.pointee.publishHotplug(
      restarts: UnsafePointer(host.restarts), teardown: BoardTeardown(board: host.board),
      hardware: BoardRestart(board: host.board)
    ) { _ in nil }
    XCTAssertEqual(refused, .inventoryRefused)
    XCTAssertNotEqual(driver.devices.createSlot(root: driver.root, node: node, driver: driver.me).status, 0)

    let same = [function(1, group: 7)]
    var repaired: DeviceHotplugPublication?
    same.withUnsafeBufferPointer { devices in
      let replaced = UnsafeBufferPointer<DeviceLocation>(start: nil, count: 0)
      repaired = host.devices.pointee.publishHotplug(
        restarts: UnsafePointer(host.restarts), teardown: BoardTeardown(board: host.board),
        hardware: BoardRestart(board: host.board)
      ) { _ in
        DeviceHotplugInventory(
          devices: devices, replaced: replaced, removalReason: .orderly)
      }
    }
    XCTAssertEqual(repaired, .committed)
    XCTAssertEqual(driver.devices.createSlot(root: driver.root, node: node, driver: driver.me).status, 0)
  }

  /// Section 19.2's filter as the kernel classifies it from the function: a
  /// driver brings its device up through its slot, and cannot move a BAR,
  /// turn off ACS or the IOMMU's control, or start a reset behind
  /// `DeviceSlot.reset`.
  func testADriverBringsItsFunctionUpThroughTheClassifiedFilter() {
    let host = Host(slots: 4)
    XCTAssertTrue(host.plug([function(1, group: 7)]))
    var driver = DeviceKernel(host, host.process(handles: 16))
    let node = host.node(1)
    host.board.classified.insert(node)
    host.board.registers[node] = [
      0x00: 0x1041_1af4, 0x04: 0x0010_0000, 0x10: 0xfe00_0004, 0x34: 0x40,
      0x40: 0x0002_5010,  // PCI Express, then a vendor capability at 0x50
      0x50: 0x0010_0009,  // 16 bytes
      0x100: 0x1101_000d, 0x110: 0x0001_000f,
    ]
    let slot = driver.slot(node)
    XCTAssertEqual(driver.write(slot, 0x04, 0x0006, width: 2).status, 0)
    XCTAssertEqual(host.board.registers[node]?[0x04], 0x0010_0006)
    XCTAssertEqual(driver.write(slot, 0x54, 0x1234_5678).status, 0)
    XCTAssertEqual(driver.read(slot, 0x54).first, 0x1234_5678)
    let writes = host.board.configWrites
    XCTAssertEqual(driver.write(slot, 0x10, 0xd000_0004).status, status(4))
    XCTAssertEqual(driver.write(slot, 0x48, 0x8000, width: 2).status, status(4))
    XCTAssertEqual(driver.write(slot, 0x104, 0).status, status(4))
    XCTAssertEqual(driver.write(slot, 0x116, 0, width: 2).status, status(4))
    XCTAssertEqual(host.board.configWrites, writes)
    XCTAssertEqual(host.board.registers[node]?[0x10], 0xfe00_0004)
  }

  func testASlotReachesItsDeviceAndOnlyItsDevice() {
    let host = Host(slots: 4)
    XCTAssertTrue(host.plug([function(1, group: 7), function(2, group: 8)]))
    var driver = DeviceKernel(host, host.process(handles: 16))
    let (a, b) = (host.node(1), host.node(2))
    host.board.registers[a] = [0: 0x1af4_1000, 0x40: 5]
    host.board.registers[b] = [0: 0x8086_0001]
    let slot = driver.slot(a)
    XCTAssertEqual(host.devices.pointee.slotCount, 1)

    XCTAssertEqual(driver.read(slot, 0).first, 0x1af4_1000)
    XCTAssertEqual(driver.write(slot, 0x40, 9).status, 0)
    XCTAssertEqual(host.board.registers[a]?[0x40], 9)
    XCTAssertEqual(driver.read(slot, 0x40).first, 9)
    XCTAssertNil(host.board.registers[b]?[0x40])
    // The standard header is not the driver's to write.
    XCTAssertEqual(driver.write(slot, 4, 6).status, status(4))
    XCTAssertEqual(host.board.configWrites, 1)
    // Every access that reached the device was offered to the recorder,
    // under the slot's own lease.
    XCTAssertEqual(host.board.recorded.count, 3)
    XCTAssertTrue(host.board.recorded.allSatisfy { $0.node == a && $0.group == 7 })
    XCTAssertEqual(host.board.isolated.map(\.group), [7])
  }

  func testDeviceRootCreateSlotCallUsesTheKernelAuthorityPath() {
    let host = Host(slots: 2)
    XCTAssertTrue(host.plug([function(1, group: 7)]))
    var manager = DeviceKernel(host, host.process(handles: 16))
    let node = host.node(1)
    XCTAssertEqual(manager.deviceRoot.argumentCount(for: TarwinCall.deviceRootCreateSlot), 3)
    let made = manager.call(TarwinCall.deviceRootCreateSlot, [manager.root, node, manager.me])
    XCTAssertEqual(made.status, 0)
    XCTAssertNotEqual(made.first, 0)
    XCTAssertEqual(manager.read(made.first, 0).status, 0)
    XCTAssertEqual(host.board.isolated.map(\.group), [7])
    XCTAssertEqual(
      manager.call(TarwinCall.deviceRootCreateSlot, [manager.other, node, manager.me]).status,
      status(4))
  }

  func testDeviceRootChangeReadsASnapshotRecordThroughTheKernelAuthorityPath() {
    let aperture = MmioAperture(
      range: DeviceRange(base: 0xfe00_0000, length: 0x2000), frameBuffer: true)
    let host = Host(slots: 2, userWords: 96)
    XCTAssertTrue(host.plug([function(1, group: 7, mmio: [aperture], wired: 3, revision: 0x42)]))
    var manager = DeviceKernel(host, host.process(handles: 16))
    let node = host.node(1)
    XCTAssertEqual(manager.deviceRoot.argumentCount(for: TarwinCall.deviceRootChange), 2)
    XCTAssertEqual(manager.deviceRoot.argumentCount(for: TarwinCall.deviceRootSnapshotNode), 4)
    XCTAssertEqual(manager.deviceRoot.argumentCount(for: TarwinCall.deviceRootChangeEvent), 4)

    let change = manager.call(
      TarwinCall.deviceRootChange, [manager.root, DeviceRootRecord.snapshot])
    XCTAssertEqual(change.status, 0)
    XCTAssertEqual(change.detail, DeviceRootChangeQuery.snapshot)
    XCTAssertEqual(change.first, 1)
    XCTAssertEqual(change.second, 1)

    let output = Host.userBase
    let made = manager.call(
      TarwinCall.deviceRootSnapshotNode, [manager.root, change.first, 0, output])
    XCTAssertEqual(made.status, 0)
    XCTAssertEqual(host.words[0], DeviceRootRecord.version)
    XCTAssertEqual(host.words[1], node)
    XCTAssertEqual(host.words[2], 0)
    XCTAssertEqual(host.words[3], DeviceRootRecord.locationPci)
    XCTAssertEqual(host.words[4], 0)
    XCTAssertEqual(host.words[5], 1)
    XCTAssertEqual(host.words[6], 1)
    XCTAssertEqual(host.words[7], 1)
    XCTAssertEqual(host.words[8], 1)
    XCTAssertEqual(host.words[10], 7)
    XCTAssertEqual(host.words[11], 1)
    XCTAssertEqual(host.words[12], 3)
    XCTAssertEqual(host.words[13], 0b1001)
    XCTAssertEqual(host.words[14], 0)
    XCTAssertEqual(host.words[15], 0x42)
    XCTAssertEqual(host.words[16], 0xfe00_0000)
    XCTAssertEqual(host.words[17], 0x2000)
    XCTAssertEqual(host.words[18], DeviceRootRecord.apertureFrameBuffer)
    XCTAssertEqual(host.words[19], 0)

    let unchanged = manager.call(TarwinCall.deviceRootChange, [manager.root, change.first])
    XCTAssertEqual(unchanged.status, 0)
    XCTAssertEqual(unchanged.detail, DeviceRootChangeQuery.unchanged)
    XCTAssertEqual(unchanged.first, change.first)
    XCTAssertEqual(unchanged.second, 0)
    XCTAssertEqual(
      manager.call(TarwinCall.deviceRootChange, [manager.other, DeviceRootRecord.snapshot]).status,
      status(4))
    XCTAssertEqual(
      manager.call(
        TarwinCall.deviceRootSnapshotNode, [manager.other, change.first, 0, output]
      ).status, status(4))
    XCTAssertEqual(
      manager.call(
        TarwinCall.deviceRootSnapshotNode, [manager.root, change.first, 1, output]
      ).status, status(6))
    XCTAssertEqual(
      manager.call(
        TarwinCall.deviceRootSnapshotNode, [manager.root, change.first, 0, output + 1]
      ).status, status(1))
  }

  func testDeviceRootChangeEventRecordsAreExactForTheirRevision() {
    let host = Host(slots: 2, userWords: 96)
    let first = function(1, group: 7)
    XCTAssertTrue(host.plug([first]))
    var manager = DeviceKernel(host, host.process(handles: 16))
    let removed = host.node(1)

    XCTAssertTrue(host.plug([first, function(2, group: 8)]))
    let added = host.node(2)
    let delta = manager.call(TarwinCall.deviceRootChange, [manager.root, 1])
    XCTAssertEqual(delta.status, 0)
    XCTAssertEqual(delta.detail, DeviceRootChangeQuery.changes)
    XCTAssertEqual(delta.first, 2)
    XCTAssertEqual(delta.second, 1)
    let output = Host.userBase
    XCTAssertEqual(
      manager.call(TarwinCall.deviceRootChangeEvent, [manager.root, delta.first, 0, output]).status,
      0)
    XCTAssertEqual(host.words[0], DeviceRootRecord.eventAddition)
    XCTAssertEqual(host.words[1], 0)
    XCTAssertEqual(host.words[2], DeviceRootRecord.version)
    XCTAssertEqual(host.words[3], added)
    XCTAssertEqual(host.words[7], 2)
    XCTAssertEqual(host.words[9], 2)
    XCTAssertEqual(host.words[12], 8)

    // A record read never mixes revisions: once the registry moves, the
    // manager restarts from `change` instead of receiving a mixed tree.
    XCTAssertEqual(
      manager.call(TarwinCall.deviceRootSnapshotNode, [manager.root, 1, 0, output]).status,
      status(23))

    XCTAssertTrue(host.plug([function(2, group: 8)], reason: .surprise))
    let removal = manager.call(TarwinCall.deviceRootChange, [manager.root, 2])
    XCTAssertEqual(removal.status, 0)
    XCTAssertEqual(removal.detail, DeviceRootChangeQuery.changes)
    XCTAssertEqual(removal.first, 3)
    XCTAssertEqual(removal.second, 1)
    for index in 0..<66 { host.words[index] = 0 }
    XCTAssertEqual(
      manager.call(TarwinCall.deviceRootChangeEvent, [manager.root, removal.first, 0, output])
        .status,
      0)
    XCTAssertEqual(host.words[0], DeviceRootRecord.eventSurpriseRemoval)
    XCTAssertEqual(host.words[1], removed)
    XCTAssertEqual(host.words[2], 0)
    XCTAssertEqual(
      manager.call(TarwinCall.deviceRootChangeEvent, [manager.root, removal.first, 1, output])
        .status,
      status(6))
  }

  func testOnlyDeviceRootCreatesSlotsAndOnlyOnAssignableNodes() {
    let host = Host(slots: 4)
    XCTAssertTrue(host.plug([function(1, group: 7), function(2, group: nil)]))
    var manager = DeviceKernel(host, host.process(handles: 16))
    let node = host.node(1)
    // Another resource, a handle of another kind and a dead name carry no
    // device authority.
    XCTAssertEqual(
      manager.devices.createSlot(root: manager.other, node: node, driver: manager.me).status,
      status(4))
    XCTAssertEqual(
      manager.devices.createSlot(root: manager.me, node: node, driver: manager.me).status,
      status(3))
    XCTAssertEqual(
      manager.devices.createSlot(root: 0x7777, node: node, driver: manager.me).status, status(2))
    XCTAssertEqual(
      manager.devices.createSlot(root: manager.root, node: node, driver: manager.root).status,
      status(3))
    XCTAssertTrue(host.board.isolated.isEmpty)
    // A device outside every IOMMU group and an unknown node are refused.
    // The coverage refusal is the TARWIN-D0001 diagnostic, raised exactly
    // once for the refused creation with the node as its identity; the
    // authority, type and unknown-node refusals above raise none.
    XCTAssertEqual(
      manager.devices.createSlot(root: manager.root, node: host.node(2), driver: manager.me).status,
      status(10))
    XCTAssertEqual(
      host.board.diagnostics,
      [DeviceDiagnostic(code: .deviceWithoutIommuCoverage, group: 0, epoch: 0, node: host.node(2))])
    XCTAssertEqual(
      manager.devices.createSlot(root: manager.root, node: 9_999, driver: manager.me).status,
      status(20))
    XCTAssertEqual(host.board.diagnostics.count, 1)
    // Isolation that fails assigns nothing.
    host.board.refuseIsolation = true
    XCTAssertEqual(
      manager.devices.createSlot(root: manager.root, node: node, driver: manager.me).status,
      status(22))
    host.board.refuseIsolation = false
    XCTAssertEqual(host.devices.pointee.slotCount, 0)
    let slot = manager.slot(node)
    // One group has one driver.
    XCTAssertEqual(
      manager.devices.createSlot(root: manager.root, node: node, driver: manager.me).status,
      status(22))
    XCTAssertEqual(manager.read(slot, 0).status, 0)
    XCTAssertEqual(host.devices.pointee.slotCount, 1)
  }

  func testASlotAnswersOnlyTheProcessItWasCreatedFor() {
    let host = Host(slots: 4)
    XCTAssertTrue(host.plug([function(1, group: 7)]))
    var manager = DeviceKernel(host, host.process(handles: 16))
    let driverProcess = host.process(handles: 16)
    var driver = DeviceKernel(host, driverProcess)
    let node = host.node(1)
    let theirs = manager.install(
      driverProcess.pointee.header, rights: TarwinRights.manage | TarwinRights.inspect)
    let made = manager.devices.createSlot(root: manager.root, node: node, driver: theirs)
    XCTAssertEqual(made.status, 0)
    // The manager holds the handle but is not the driver.
    XCTAssertEqual(manager.read(made.first, 0).status, status(4))
    XCTAssertEqual(manager.call(TarwinCall.deviceSlotReset, [made.first, 1]).status, status(4))
    XCTAssertEqual(host.board.configReads, 0)
    XCTAssertEqual(host.board.resetsStarted[node], nil)
    // The slot handle cannot be duplicated: the lease has one holder.
    XCTAssertNotEqual(
      manager.call(TarwinCall.handleDuplicate, [made.first, TarwinRights.same]).status, 0)
    // The name means nothing in the driver's own table.
    XCTAssertEqual(driver.read(made.first, 0).status, status(2))
  }

  func testClosingTheSlotRevokesTheGroupInOrderAndFreesIt() {
    let host = Host(slots: 4)
    XCTAssertTrue(host.plug([function(1, group: 7)]))
    var driver = DeviceKernel(host, host.process(handles: 16))
    let node = host.node(1)
    let slot = driver.slot(node)
    host.board.stuck = ["dma-7"]
    driver.close(slot)
    host.settleAll()
    // In-flight DMA keeps the group quarantined: nobody else gets it.
    XCTAssertEqual(host.board.teardown.prefix(3), ["mask-7", "maps-7", "dma-7"])
    XCTAssertFalse(host.board.teardown.contains("reset-7"))
    XCTAssertEqual(
      driver.devices.createSlot(root: driver.root, node: node, driver: driver.me).status,
      status(22))
    XCTAssertEqual(host.devices.pointee.pendingCount, 1)
    host.board.stuck = []
    // The next device call finishes the teardown, then grants the group
    // afresh, in a new epoch.
    let again = driver.slot(node)
    XCTAssertEqual(host.board.teardown.last, "reset-7")
    XCTAssertEqual(host.board.teardown.filter { $0 == "mask-7" }.count, 1)
    XCTAssertEqual(host.board.teardown.filter { $0 == "reset-7" }.count, 1)
    XCTAssertEqual(host.devices.pointee.pendingCount, 0)
    XCTAssertEqual(host.board.isolated.count, 2)
    XCTAssertGreaterThan(host.board.isolated[1].epoch, host.board.isolated[0].epoch)
    XCTAssertEqual(driver.read(again, 0).status, 0)
    // The closed name is dead.
    XCTAssertEqual(driver.read(slot, 0).status, status(2))
    XCTAssertEqual(host.devices.pointee.slotCount, 1)
  }

  func testADriverThatDiesLosesItsDevice() {
    let host = Host(slots: 4)
    XCTAssertTrue(host.plug([function(1, group: 7)]))
    var manager = DeviceKernel(host, host.process(handles: 16))
    let driverProcess = host.process(handles: 16)
    var driver = DeviceKernel(host, driverProcess)
    let node = host.node(1)
    _ = driver.slot(node)
    XCTAssertTrue(
      host.tasks.pointee.terminate(
        driverProcess, cause: TaskExit(.crashed, code: 1), machine: driver.devices.calls.machine))
    host.settleAll()
    XCTAssertEqual(host.board.teardown, ["mask-7", "maps-7", "dma-7", "reset-7"])
    XCTAssertEqual(host.devices.pointee.slotCount, 0)
    // The restarted driver's manager can assign the group again.
    XCTAssertEqual(manager.slot(node) != 0, true)
  }

  func testPowerAndResetAreSerializedPerSlot() {
    let host = Host(slots: 4)
    XCTAssertTrue(host.plug([function(1, group: 7)]))
    var driver = DeviceKernel(host, host.process(handles: 16))
    let node = host.node(1)
    let slot = driver.slot(node)
    XCTAssertEqual(driver.call(TarwinCall.deviceSlotSetPowerState, [slot, 3]).status, 0)
    XCTAssertEqual(host.board.power[node], .d3hot)
    // A state the device does not report is refused before the bus.
    let writes = host.board.powerWrites
    XCTAssertNotEqual(driver.call(TarwinCall.deviceSlotSetPowerState, [slot, 1]).status, 0)
    XCTAssertEqual(host.board.powerWrites, writes)
    XCTAssertEqual(driver.call(TarwinCall.deviceSlotSetPowerState, [slot, 0]).status, 0)
    XCTAssertEqual(host.board.power[node], .d0)
    // A reset that has not finished stays the slot's one reset across
    // calls: retrying polls it, another kind waits.
    host.board.resetPolls[node] = 2
    XCTAssertEqual(driver.call(TarwinCall.deviceSlotReset, [slot, 1]).status, status(24))
    XCTAssertEqual(driver.call(TarwinCall.deviceSlotReset, [slot, 2]).status, status(22))
    XCTAssertEqual(driver.call(TarwinCall.deviceSlotReset, [slot, 1]).status, status(24))
    XCTAssertEqual(driver.call(TarwinCall.deviceSlotReset, [slot, 1]).status, 0)
    XCTAssertEqual(host.board.resetsStarted[node], 1)

    // The two operations also exclude each other across asynchronous
    // completion. A reset in flight keeps a power transition off the bus.
    host.board.resetPolls[node] = 1
    XCTAssertEqual(driver.call(TarwinCall.deviceSlotReset, [slot, 1]).status, status(24))
    let powerWrites = host.board.powerWrites
    XCTAssertEqual(driver.call(TarwinCall.deviceSlotSetPowerState, [slot, 3]).status, status(22))
    XCTAssertEqual(host.board.powerWrites, powerWrites)
    XCTAssertEqual(driver.call(TarwinCall.deviceSlotReset, [slot, 1]).status, 0)

    // A power transition in flight blocks a reset even before its first
    // completed write: the power-domain phase belongs to the same operation.
    host.board.powerPolls[node] = 1
    XCTAssertEqual(driver.call(TarwinCall.deviceSlotSetPowerState, [slot, 3]).status, status(24))
    let resets = host.board.resetsStarted[node] ?? 0
    XCTAssertEqual(driver.call(TarwinCall.deviceSlotReset, [slot, 1]).status, status(22))
    XCTAssertEqual(host.board.resetsStarted[node], resets)
    XCTAssertEqual(driver.call(TarwinCall.deviceSlotSetPowerState, [slot, 3]).status, 0)
    XCTAssertEqual(driver.call(TarwinCall.deviceSlotReset, [slot, 1]).status, 0)
  }

  func testADeviceThatLeftTheMachineFaultsWithoutTouchingHardware() {
    let host = Host(slots: 4)
    XCTAssertTrue(host.plug([function(1, group: 7), function(2, group: 8)]))
    var driver = DeviceKernel(host, host.process(handles: 16))
    let gone = driver.slot(host.node(1))
    let kept = driver.slot(host.node(2))
    XCTAssertTrue(host.plug([function(2, group: 8)], reason: .surprise))
    // Hot-unplug fenced the group itself: interrupts, mappings, then DMA.
    let fenced = host.board.teardown
    XCTAssertEqual(fenced.prefix(3), ["mask-7", "maps-7", "dma-7"])
    XCTAssertFalse(fenced.contains("mask-8"))
    let reads = host.board.configReads
    XCTAssertEqual(driver.read(gone, 0).status, status(70))
    XCTAssertEqual(driver.call(TarwinCall.deviceSlotReset, [gone, 1]).status, status(70))
    XCTAssertEqual(driver.call(TarwinCall.deviceSlotSetPowerState, [gone, 3]).status, status(70))
    XCTAssertEqual(host.board.configReads, reads)
    XCTAssertEqual(driver.read(kept, 0).status, 0)
    // Closing the dead slot has nothing left to tear down.
    driver.close(gone)
    host.settleAll()
    XCTAssertEqual(host.board.teardown, fenced)
    XCTAssertEqual(host.devices.pointee.slotCount, 1)
    XCTAssertEqual(host.devices.pointee.pendingCount, 0)
  }

  func testThePoolIsReusedOnlyAfterReadersLeave() {
    let host = Host(slots: 2)
    XCTAssertTrue(host.plug((1...4).map { function(UInt16($0), group: UInt64($0)) }))
    var driver = DeviceKernel(host, host.process(handles: 16))
    let first = driver.slot(host.node(1))
    let second = driver.slot(host.node(2))
    XCTAssertEqual(
      driver.devices.createSlot(root: driver.root, node: host.node(3), driver: driver.me).status,
      status(30))
    driver.close(first)
    // The creation settles the close and waits out the read epoch itself.
    let third = driver.slot(host.node(3))
    XCTAssertEqual(driver.read(third, 0).status, 0)
    XCTAssertEqual(driver.read(second, 0).status, 0)
    XCTAssertEqual(host.devices.pointee.slotCount, 2)
    XCTAssertEqual(host.devices.pointee.retiredCount, 0)
  }

  func testDriversOnManyThreadsKeepTheirOwnDevices() {
    let threads = 6
    let rounds = 300
    let host = Host(slots: threads * 2, threads: threads, cpus: threads)
    XCTAssertTrue(host.plug((1...threads).map { function(UInt16($0), group: UInt64($0)) }))
    let nodes = (1...threads).map { host.node(UInt16($0)) }
    let processes = (0..<threads).map { _ in host.process(handles: 16) }
    let running = (0..<threads).map { thread in
      Running { () -> Int in
        var driver = DeviceKernel(host, processes[thread], thread: thread)
        var wrong = 0
        for round in 0..<rounds {
          var made = driver.devices.createSlot(
            root: driver.root, node: nodes[thread], driver: driver.me)
          // The previous round's teardown or the pool's grace period may be
          // another thread's to finish.
          while made.status != 0 {
            host.devices.pointee.reclaim()
            made = driver.devices.createSlot(
              root: driver.root, node: nodes[thread], driver: driver.me)
          }
          let value = UInt64(thread << 16 | round)
          if driver.write(made.first, 0x40, value).status != 0 { wrong += 1 }
          if driver.read(made.first, 0x40).first != value { wrong += 1 }
          if driver.call(TarwinCall.handleClose, [made.first]).status != 0 { wrong += 1 }
        }
        return wrong
      }
    }
    for thread in running { XCTAssertEqual(thread.result(), 0) }
    host.settleAll()
    XCTAssertEqual(host.devices.pointee.slotCount, 0)
    XCTAssertEqual(host.board.isolated.count, threads * rounds)
    for group in 1...threads {
      XCTAssertEqual(host.board.teardown.filter { $0 == "reset-\(group)" }.count, rounds)
    }
  }
}
