import Foundation
import TarwinABI
import TarwinDevice
import TarwinObject
import TarwinSyscall
import XCTest

/// A slot operation resolves a name, finds the slot object and its registry
/// node, and reaches the device; creating and closing a slot assigns and
/// revokes a group. None of it may cost more when thousands of other devices
/// are enumerated and assigned (Tarwin §19.1, §19.2: nothing walks the
/// device population).
final class DeviceSpaceBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  /// Nanoseconds for one configuration read through a slot, and for one
  /// create + write + close (assignment, isolation, an access, the whole
  /// teardown), while `population` other devices are assigned: the fastest
  /// of equal batches, so a preemption on the shared host does not count.
  private func measure(population: Int) -> (read: Double, life: Double) {
    let host = Host(slots: population + 8, devices: population + 8)
    XCTAssertTrue(
      host.plug((1...population + 2).map { function(UInt16($0), group: UInt64($0)) }))
    var driver = DeviceKernel(host, host.process(handles: population + 16))
    for id in 1...population { _ = driver.slot(host.node(UInt16(id))) }
    let standing = driver.slot(host.node(UInt16(population + 1)))
    let cycled = host.node(UInt16(population + 2))
    XCTAssertEqual(host.devices.pointee.slotCount, population + 1)
    let batches = 20
    let rounds = 1_000
    var read = UInt64.max
    var life = UInt64.max
    for _ in 0..<batches {
      var start = Self.nanoseconds()
      for _ in 0..<rounds {
        guard driver.read(standing, 0).status == 0 else {
          XCTFail("the read failed")
          return (.infinity, .infinity)
        }
      }
      read = min(read, Self.nanoseconds() - start)
      start = Self.nanoseconds()
      for round in 0..<rounds {
        let made = driver.devices.createSlot(root: driver.root, node: cycled, driver: driver.me)
        guard made.status == 0, driver.write(made.first, 0x40, UInt64(round)).status == 0,
          driver.call(TarwinCall.handleClose, [made.first]).status == 0
        else {
          XCTFail("the slot's life failed")
          return (.infinity, .infinity)
        }
      }
      life = min(life, Self.nanoseconds() - start)
      // Keep what the test's hardware remembers from growing with the run.
      host.board.note {
        $0.teardown.removeAll(keepingCapacity: true)
        $0.isolated.removeAll(keepingCapacity: true)
        $0.recorded.removeAll(keepingCapacity: true)
      }
    }
    return (Double(read) / Double(rounds), Double(life) / Double(rounds))
  }

  func testASlotCostsTheSameHoweverManyDevicesAreAssigned() {
    _ = measure(population: 16)
    let small = measure(population: 16)
    let large = measure(population: 4_000)
    print("KernelDeviceSpace config read: \(small.read) ns at 16 slots, \(large.read) ns at 4000")
    print(
      "KernelDeviceSpace create+write+close: \(small.life) ns at 16 slots, \(large.life) ns at 4000"
    )
    XCTAssertLessThan(large.read, small.read * 4)
    XCTAssertLessThan(large.life, small.life * 4)
  }

  /// Nanoseconds for one DeviceRoot change summary and one snapshot-node
  /// record read while the registry holds `population` devices. Both answer
  /// through the registry's indexes and fixed records; neither may walk the
  /// population (Tarwin §19.1).
  private func measureRegistry(population: Int) -> (change: Double, node: Double) {
    let host = Host(slots: 2, devices: population + 8, userWords: 96)
    XCTAssertTrue(host.plug((1...population).map { function(UInt16($0), group: UInt64($0)) }))
    var manager = DeviceKernel(host, host.process(handles: 8))
    let first = manager.call(TarwinCall.deviceRootChange, [manager.root, DeviceRootRecord.snapshot])
    XCTAssertEqual(first.status, 0)
    XCTAssertEqual(first.detail, DeviceRootChangeQuery.snapshot)
    XCTAssertEqual(first.second, UInt64(population))
    let index = UInt64(population / 2)
    let batches = 12
    let rounds = 2_000
    var change = UInt64.max
    var node = UInt64.max
    for _ in 0..<batches {
      var start = Self.nanoseconds()
      for _ in 0..<rounds {
        guard manager.call(TarwinCall.deviceRootChange, [manager.root, first.first]).status == 0
        else {
          XCTFail("the change summary failed")
          return (.infinity, .infinity)
        }
      }
      change = min(change, Self.nanoseconds() - start)
      start = Self.nanoseconds()
      for _ in 0..<rounds {
        guard
          manager.call(
            TarwinCall.deviceRootSnapshotNode, [manager.root, first.first, index, Host.userBase]
          ).status == 0
        else {
          XCTFail("the node read failed")
          return (.infinity, .infinity)
        }
      }
      node = min(node, Self.nanoseconds() - start)
    }
    return (Double(change) / Double(rounds), Double(node) / Double(rounds))
  }

  func testARegistryReadCostsTheSameHoweverManyDevicesAreEnumerated() {
    _ = measureRegistry(population: 16)
    let small = measureRegistry(population: 16)
    let large = measureRegistry(population: 4_000)
    print(
      "KernelDeviceSpace DeviceRoot.change: \(small.change) ns at 16 devices, \(large.change) ns at 4000"
    )
    print(
      "KernelDeviceSpace DeviceRoot.snapshotNode: \(small.node) ns at 16 devices, \(large.node) ns at 4000"
    )
    XCTAssertLessThan(large.change, small.change * 4)
    XCTAssertLessThan(large.node, small.node * 4)
  }

  /// Nanoseconds for one whole transparent restart (Tarwin §19.6): the
  /// lease ends, the data paths keep their requests, the group is torn down,
  /// the replacement's lease replays them; and for one failure declaration,
  /// while `population` other groups are tracked by the restart table.
  private func measureRestart(population: Int) -> (restart: Double, declare: Double) {
    let host = Host(slots: population + 8, devices: population + 8)
    host.restartBudget = .storage
    XCTAssertTrue(
      host.plug((1...population + 1).map { function(UInt16($0), group: UInt64($0)) }))
    var driver = DeviceKernel(host, host.process(handles: population + 16))
    for id in 1...population { _ = driver.slot(host.node(UInt16(id))) }
    let cycled = host.node(UInt16(population + 1))
    let group = UInt64(population + 1)
    var slot = driver.slot(cycled)
    XCTAssertEqual(host.restarts.pointee.trackedCount, population + 1)
    let batches = 20
    let rounds = 500
    var restart = UInt64.max
    var declare = UInt64.max
    for _ in 0..<batches {
      var start = Self.nanoseconds()
      for _ in 0..<rounds {
        guard driver.call(TarwinCall.handleClose, [slot]).status == 0 else {
          XCTFail("the close failed")
          return (.infinity, .infinity)
        }
        let made = driver.devices.createSlot(root: driver.root, node: cycled, driver: driver.me)
        guard made.status == 0 else {
          XCTFail("the replacement was refused")
          return (.infinity, .infinity)
        }
        slot = made.first
      }
      restart = min(restart, Self.nanoseconds() - start)
      guard host.board.restartReports.count == rounds else {
        XCTFail("a restart did not replay")
        return (.infinity, .infinity)
      }
      start = Self.nanoseconds()
      for _ in 0..<rounds {
        guard host.restarts.pointee.fail(group: group, failure: .terminated) != 0 else {
          XCTFail("the group is not tracked")
          return (.infinity, .infinity)
        }
      }
      declare = min(declare, Self.nanoseconds() - start)
      host.board.note {
        $0.teardown.removeAll(keepingCapacity: true)
        $0.isolated.removeAll(keepingCapacity: true)
        $0.recorded.removeAll(keepingCapacity: true)
        $0.diagnostics.removeAll(keepingCapacity: true)
        $0.restartReports.removeAll(keepingCapacity: true)
        $0.admissions.removeAll(keepingCapacity: true)
      }
    }
    return (Double(restart) / Double(rounds), Double(declare) / Double(rounds))
  }

  func testARestartCostsTheSameHoweverManyGroupsAreTracked() {
    _ = measureRestart(population: 16)
    let small = measureRestart(population: 16)
    let large = measureRestart(population: 4_000)
    print(
      "KernelDeviceRestarts restart: \(small.restart) ns at 16 groups, \(large.restart) ns at 4000"
    )
    print(
      "KernelDeviceRestarts declare: \(small.declare) ns at 16 groups, \(large.declare) ns at 4000"
    )
    XCTAssertLessThan(large.restart, small.restart * 4)
    XCTAssertLessThan(large.declare, small.declare * 4)
  }

  /// Nanoseconds for one `MmioRange.map`, and for one listing of a slot's
  /// three ranges with the handles closed again, while `population` other
  /// devices with register regions are assigned.
  private func measureRanges(population: Int) -> (map: Double, list: Double) {
    func card(_ id: Int) -> HardwareDevice {
      let base = 0x4000_0000 + UInt64(id) * 0x100_0000
      return function(
        UInt16(id), group: UInt64(id),
        mmio: (0..<3).map {
          MmioAperture(
            range: DeviceRange(base: base + UInt64($0) * 0x10_0000, length: 0x4000),
            frameBuffer: false)
        })
    }
    let host = Host(slots: population + 8, devices: population + 8)
    XCTAssertTrue(host.plug((1...population + 1).map(card)))
    var driver = DeviceKernel(host, host.process(handles: population + 32))
    for id in 1...population { _ = driver.slot(host.node(UInt16(id))) }
    let standing = driver.slot(host.node(UInt16(population + 1)))
    let listed = driver.call(TarwinCall.deviceSlotMmioRanges, [standing, Host.userBase, 16])
    XCTAssertEqual(listed.second, 3)
    let range = host.words[1]
    let batches = 20
    let rounds = 1_000
    var map = UInt64.max
    var list = UInt64.max
    for _ in 0..<batches {
      var start = Self.nanoseconds()
      for _ in 0..<rounds {
        guard driver.call(TarwinCall.mmioRangeMap, [range, 0x1000, 0x2000, 0]).status == 0 else {
          XCTFail("the mapping failed")
          return (.infinity, .infinity)
        }
      }
      map = min(map, Self.nanoseconds() - start)
      host.board.note { $0.mappings.removeAll(keepingCapacity: true) }
      start = Self.nanoseconds()
      for _ in 0..<rounds {
        let made = driver.call(
          TarwinCall.deviceSlotMmioRanges, [standing, Host.userBase + 64, 16])
        guard made.status == 0, made.second == 3,
          (0..<3).allSatisfy({
            driver.call(TarwinCall.handleClose, [host.words[8 + $0]]).status == 0
          })
        else {
          XCTFail("the listing failed")
          return (.infinity, .infinity)
        }
      }
      list = min(list, Self.nanoseconds() - start)
    }
    return (Double(map) / Double(rounds), Double(list) / Double(rounds))
  }

  func testARangeCostsTheSameHoweverManyDevicesAreAssigned() {
    _ = measureRanges(population: 16)
    let small = measureRanges(population: 16)
    let large = measureRanges(population: 4_000)
    print("KernelDeviceSpace MmioRange.map: \(small.map) ns at 16 slots, \(large.map) ns at 4000")
    print(
      "KernelDeviceSpace mmioRanges+close: \(small.list) ns at 16 slots, \(large.list) ns at 4000")
    XCTAssertLessThan(large.map, small.map * 4)
    XCTAssertLessThan(large.list, small.list * 4)
  }

  /// Nanoseconds for one `DmaBuffer.create` with its close (pin, map, the
  /// whole retirement), while `population` other devices are assigned and
  /// each holds mappings of its own.
  private func measureDma(population: Int) -> Double {
    let host = Host(
      slots: population + 8, devices: population + 8, mappings: 4, buffers: population * 2 + 8)
    XCTAssertTrue(
      host.plug((1...population + 1).map { function(UInt16($0), group: UInt64($0)) }))
    var driver = DeviceKernel(host, host.process(handles: population * 4 + 32))
    let memory = driver.install(
      host.memory(bytes: 16 * 4096), rights: TarwinRights.read | TarwinRights.write)
    for id in 1...population {
      let slot = driver.slot(host.node(UInt16(id)))
      let domain = driver.call(TarwinCall.deviceSlotIommuDomain, [slot]).first
      for _ in 0..<2 {
        XCTAssertEqual(
          driver.call(TarwinCall.dmaBufferCreate, [domain, memory, 0, 4096, 1]).status, 0)
      }
    }
    let slot = driver.slot(host.node(UInt16(population + 1)))
    let domain = driver.call(TarwinCall.deviceSlotIommuDomain, [slot]).first
    let batches = 20
    let rounds = 1_000
    var best = UInt64.max
    for _ in 0..<batches {
      let start = Self.nanoseconds()
      for _ in 0..<rounds {
        let made = driver.call(TarwinCall.dmaBufferCreate, [domain, memory, 4096, 8192, 3])
        guard made.status == 0, driver.call(TarwinCall.handleClose, [made.first]).status == 0
        else {
          XCTFail("the mapping's life failed")
          return .infinity
        }
      }
      best = min(best, Self.nanoseconds() - start)
      host.board.note {
        $0.teardown.removeAll(keepingCapacity: true)
        $0.dmaRecords.removeAll(keepingCapacity: true)
      }
    }
    return Double(best) / Double(rounds)
  }

  func testAMappingCostsTheSameHoweverManyDevicesHoldMappings() {
    _ = measureDma(population: 16)
    let small = measureDma(population: 16)
    let large = measureDma(population: 2_000)
    print("KernelDeviceSpace DMA create+close: \(small) ns at 16 slots, \(large) ns at 2000")
    XCTAssertLessThan(large, small * 4)
  }
}
