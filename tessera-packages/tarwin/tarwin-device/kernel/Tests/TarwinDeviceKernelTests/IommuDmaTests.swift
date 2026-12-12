import Foundation
import TarwinABI
import TarwinDevice
import TarwinDeviceKernel
import TarwinObject
import TarwinSyscall
import XCTest

private let deviceRead: UInt64 = 1
private let deviceWrite: UInt64 = 2

/// Tarwin §19.4 rule 1 and the §34 Devices row "DMA isolation (devices
/// cannot reach unmapped memory)" with a translation unit behind the
/// groups: the device calls drive the kernel's own unit driver, and what a
/// device reaches is read from the walk of the unit's emulated hardware.
final class IommuDmaTests: XCTestCase {
  /// Group 7 is a function and its alias; group 8 one function.
  private func host(
    mappings: Int = 8, buffers: Int = 16, caches: Bool = false,
    _ change: (IommuModel) -> Void = { _ in }
  ) -> (Host, BoardIommu) {
    let host = Host(slots: 4, mappings: mappings, buffers: buffers)
    let iommu = BoardIommu(groups: 4, change)
    iommu.requesters = [7: [0x108, 0x109], 8: [0x110]]
    iommu.offerCaches = caches
    host.board.iommu = iommu
    XCTAssertTrue(host.plug([function(1, group: 7), function(2, group: 8)]))
    return (host, iommu)
  }

  private func memory(_ driver: inout DeviceKernel, pages: UInt64) -> (name: UInt64, koid: UInt64) {
    let header = driver.host.memory(bytes: pages * 4096)
    return (driver.install(header, rights: TarwinRights.read | TarwinRights.write), header.pointee.koid)
  }

  func testADeviceReachesExactlyThePagesItsDriverMapped() {
    let (host, iommu) = host()
    var driver = DeviceKernel(host, host.process(handles: 32))
    let (memory, koid) = memory(&driver, pages: 16)
    // Before a driver holds the group its devices reach nothing.
    XCTAssertNil(iommu.reach(0x108, 0x10_0000))
    let domain = driver.domain(of: driver.slot(host.node(1)))
    let neighbour = driver.domain(of: driver.slot(host.node(2)))

    let made = driver.map(domain, memory, offset: 4096, bytes: 2 * 4096)
    XCTAssertEqual(made.status, 0)
    let address = made.second
    // Each page of the span translates to the page of the Memory behind it,
    // for the function and for its alias, and nothing beside the span does.
    for requester: UInt32 in [0x108, 0x109] {
      XCTAssertEqual(iommu.reach(requester, address), Board.frame(memory: koid, page: 1))
      XCTAssertEqual(iommu.reach(requester, address + 4096), Board.frame(memory: koid, page: 2))
      XCTAssertNil(iommu.reach(requester, address + 2 * 4096))
      XCTAssertNil(iommu.reach(requester, address - 4096))
      // Read access to the device only, as asked.
      XCTAssertNil(iommu.reach(requester, address, write: true))
    }
    // Another group's device does not reach it, at that address or any.
    XCTAssertNil(iommu.reach(0x110, address))
    XCTAssertEqual(host.board.pins.count, 1)

    let written = driver.map(domain, memory, offset: 8 * 4096, bytes: 4096, access: deviceWrite)
    XCTAssertEqual(written.status, 0)
    XCTAssertEqual(
      iommu.reach(0x108, written.second, write: true), Board.frame(memory: koid, page: 8))

    // The same address in the neighbour's domain is the neighbour's own.
    let other = driver.map(neighbour, memory, offset: 12 * 4096, bytes: 4096)
    XCTAssertEqual(other.status, 0)
    XCTAssertEqual(iommu.reach(0x110, other.second), Board.frame(memory: koid, page: 12))
    XCTAssertNotEqual(iommu.reach(0x108, other.second), Board.frame(memory: koid, page: 12))
  }

  func testAMappingStaysPinnedUntilTheUnitForgotIt() {
    let (host, iommu) = host()
    var driver = DeviceKernel(host, host.process(handles: 32))
    let (memory, koid) = memory(&driver, pages: 4)
    let domain = driver.domain(of: driver.slot(host.node(1)))
    let kept = driver.map(domain, memory, bytes: 4096)
    let made = driver.map(domain, memory, offset: 4096, bytes: 2 * 4096)
    XCTAssertEqual(made.status, 0)
    // The unit stops consuming commands: no invalidation completes.
    iommu.model.stuck = true
    driver.close(made.first)
    host.settleAll()
    // The pages left the tables at once, but the unit may still hold their
    // translations: they stay pinned and the address is not reused.
    XCTAssertNil(iommu.reach(0x108, made.second))
    XCTAssertEqual(host.board.pins.count, 2)
    XCTAssertEqual(host.devices.pointee.pendingCount, 1)
    XCTAssertFalse(host.board.teardown.contains("unpin"))
    for _ in 0..<4 {
      let next = driver.map(domain, memory, offset: 3 * 4096, bytes: 4096)
      XCTAssertEqual(next.status, 0)
      XCTAssertFalse(
        DeviceRange(base: next.second, length: 4096).overlaps(
          DeviceRange(base: made.second, length: 2 * 4096)))
      driver.close(next.first)
    }
    iommu.model.stuck = false
    host.settleAll()
    XCTAssertEqual(host.devices.pointee.pendingCount, 0)
    XCTAssertEqual(host.board.pins.count, 1)
    XCTAssertNil(iommu.reach(0x108, made.second))
    XCTAssertNil(iommu.reach(0x108, made.second + 4096))
    // The other mapping was never disturbed.
    XCTAssertEqual(iommu.reach(0x108, kept.second), Board.frame(memory: koid, page: 0))
  }

  func testADeviceCacheIsInvalidatedBeforeThePinIsReleased() {
    let (host, iommu) = host(caches: true)
    var driver = DeviceKernel(host, host.process(handles: 32))
    let (memory, _) = memory(&driver, pages: 4)
    let domain = driver.domain(of: driver.slot(host.node(1)))
    let made = driver.map(domain, memory, bytes: 4096)
    XCTAssertEqual(made.status, 0)
    // The device does not answer the invalidation of its translation cache.
    iommu.model.deviceAnswers = false
    let commandsBefore = iommu.model.order.count
    driver.close(made.first)
    host.settleAll()
    let commands = iommu.model.order[commandsBefore...].filter { $0.hasPrefix("c") }
    XCTAssertEqual(
      Array(commands.prefix(3)), ["c1", "c2", "c4"],
      "the unit drain and its fence complete before the device cache is invalidated")
    XCTAssertEqual(host.board.pins.count, 1, "unpinned under a device that may hold the translation")
    XCTAssertEqual(host.devices.pointee.pendingCount, 1)
    iommu.model.deviceAnswers = true
    host.settleAll()
    XCTAssertTrue(host.board.pins.isEmpty)
    XCTAssertEqual(host.devices.pointee.pendingCount, 0)
  }

  func testAMappingThatCannotBeCompletedLeavesNothingReachable() {
    let (host, iommu) = host()
    var driver = DeviceKernel(host, host.process(handles: 32))
    let (memory, koid) = memory(&driver, pages: 4)
    let slot = driver.slot(host.node(1))
    let domain = driver.domain(of: slot)
    func leaves() -> Int {
      iommu.model.words.values.filter { $0 & 1 == 1 && $0 & 0xe != 0 }.count
    }
    let before = leaves()
    // The third page of the pin cannot be resolved.
    host.board.stuck = ["frame-2"]
    let failed = driver.map(domain, memory, bytes: 4 * 4096)
    XCTAssertNotEqual(failed.status, 0)
    host.board.stuck = []
    // The pages installed before the failure were taken out again: the
    // device reaches none of a mapping its driver was refused.
    let epoch = host.board.isolated.last!.epoch
    XCTAssertEqual(iommu.domains.pages(group: 7, epoch: epoch), 0)
    // No valid leaf entry was left anywhere in the unit's structures.
    XCTAssertEqual(leaves(), before)
    // The domain serves the next mappings in full.
    for _ in 0..<8 {
      let made = driver.map(domain, memory, bytes: 4 * 4096)
      XCTAssertEqual(made.status, 0)
      XCTAssertEqual(iommu.reach(0x108, made.second + 3 * 4096), Board.frame(memory: koid, page: 3))
      driver.close(made.first)
      host.settleAll()
    }
    // What the failed mapping still holds goes with the slot.
    driver.close(slot)
    host.settleAll()
    XCTAssertTrue(host.board.pins.isEmpty)
    XCTAssertEqual(host.devices.pointee.pendingCount, 0)
  }

  func testTheEndOfALeaseBlocksTheGroupAndTheNextLeaseStartsEmpty() {
    let (host, iommu) = host()
    var driver = DeviceKernel(host, host.process(handles: 32))
    let (memory, koid) = memory(&driver, pages: 4)
    let node = host.node(1)
    let slot = driver.slot(node)
    let domain = driver.domain(of: slot)
    let first = driver.map(domain, memory, bytes: 4096)
    let second = driver.map(domain, memory, offset: 4096, bytes: 2 * 4096, access: deviceWrite)
    XCTAssertEqual(second.status, 0)
    let epoch = host.board.isolated.last!.epoch
    XCTAssertTrue(iommu.domains.isAttached(group: 7, epoch: epoch))
    // The unit does not complete the detachment of the group's requesters.
    driver.close(slot)
    iommu.model.stuck = true
    host.settleAll()
    host.settleAll()
    iommu.model.stuck = false
    host.settleAll()
    // The devices were reset once, however often the detachment was tried.
    XCTAssertEqual(host.board.teardown.filter { $0 == "reset-7" }.count, 1)
    XCTAssertTrue(host.board.pins.isEmpty)
    XCTAssertEqual(host.devices.pointee.pendingCount, 0)
    XCTAssertFalse(iommu.domains.isAttached(group: 7, epoch: epoch))
    for requester: UInt32 in [0x108, 0x109] {
      XCTAssertNil(iommu.reach(requester, first.second))
      XCTAssertNil(iommu.reach(requester, second.second, write: true))
    }
    // The next lease: an empty domain of its own, in a new epoch.
    let again = driver.domain(of: driver.slot(node))
    let next = host.board.isolated.last!.epoch
    XCTAssertGreaterThan(next, epoch)
    XCTAssertEqual(iommu.domains.pages(group: 7, epoch: next), 0)
    XCTAssertNil(iommu.reach(0x108, first.second))
    let made = driver.map(again, memory, offset: 3 * 4096, bytes: 4096)
    XCTAssertEqual(made.status, 0)
    XCTAssertEqual(iommu.reach(0x109, made.second), Board.frame(memory: koid, page: 3))
  }

  func testADriverThatDiesLeavesItsDevicesBlocked() {
    let (host, iommu) = host()
    var manager = DeviceKernel(host, host.process(handles: 32))
    let process = host.process(handles: 32)
    var driver = DeviceKernel(host, process)
    let (memory, koid) = memory(&driver, pages: 8)
    let domain = driver.domain(of: driver.slot(host.node(1)))
    var addresses: [UInt64] = []
    for page in 0..<5 {
      let made = driver.map(domain, memory, offset: UInt64(page) * 4096, bytes: 4096)
      XCTAssertEqual(made.status, 0)
      addresses.append(made.second)
    }
    XCTAssertEqual(iommu.reach(0x108, addresses[4]), Board.frame(memory: koid, page: 4))
    XCTAssertTrue(
      host.tasks.pointee.terminate(
        process, cause: TaskExit(.crashed, code: 1), machine: driver.devices.calls.machine))
    host.settleAll()
    host.settleAll()
    for address in addresses { XCTAssertNil(iommu.reach(0x108, address)) }
    XCTAssertTrue(host.board.pins.isEmpty)
    XCTAssertEqual(host.devices.pointee.slotCount, 0)
    // The restarted driver gets the device and a whole domain.
    let again = manager.domain(of: manager.slot(host.node(1)))
    let (fresh, _) = self.memory(&manager, pages: 1)
    for _ in 0..<8 { XCTAssertEqual(manager.map(again, fresh, bytes: 4096).status, 0) }
  }

  func testAGroupWhoseRequestersCannotBeAttachedIsNotLeased() {
    let (host, iommu) = host()
    var driver = DeviceKernel(host, host.process(handles: 32))
    // The inventory names no requester for group 8, and more for group 7
    // than the unit's records hold: neither can be isolated.
    iommu.requesters = [7: [0x108, 0x109, 0x10a]]
    for id: UInt16 in [1, 2] {
      let made = driver.devices.createSlot(root: driver.root, node: host.node(id), driver: driver.me)
      XCTAssertNotEqual(made.status, 0)
    }
    XCTAssertEqual(host.devices.pointee.slotCount, 0)
    for requester: UInt32 in [0x108, 0x109, 0x10a, 0x110] {
      XCTAssertNil(iommu.reach(requester, 0x10_0000))
    }
    // A requester another group holds cannot be attached a second time;
    // the requesters attached before it are detached again.
    iommu.requesters = [7: [0x108], 8: [0x111, 0x108]]
    _ = driver.slot(host.node(1))
    let refused = driver.devices.createSlot(root: driver.root, node: host.node(2), driver: driver.me)
    XCTAssertNotEqual(refused.status, 0)
    iommu.requesters[8] = [0x111]
    let domain = driver.domain(of: driver.slot(host.node(2)))
    let (memory, koid) = memory(&driver, pages: 1)
    let made = driver.map(domain, memory, bytes: 4096)
    XCTAssertEqual(iommu.reach(0x111, made.second), Board.frame(memory: koid, page: 0))
  }

  /// The group index against a plain set, through many arrivals and
  /// departures: a group is found whatever else came and went.
  func testGroupsAreFoundWhateverElseIsAttached() {
    let iommu = BoardIommu(groups: 64, requestersPerGroup: 1)
    var unit = iommu.unit
    var attached: [UInt64: UInt64] = [:]
    // The groups that hold a record: attached, or detached and not gone.
    var known: Set<UInt64> = []
    var state: UInt64 = 0x1234_5678
    func random() -> UInt64 {
      state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return state >> 33
    }
    for round in 0..<4_000 {
      // Few distinct homes, so probe runs form and are closed again.
      let group = random() % 96 * 0x1_0000_0000 + 5
      let requester = UInt32(group >> 32) + 0x100
      if let epoch = attached[group] {
        XCTAssertTrue(iommu.domains.isAttached(group: group, epoch: epoch))
        XCTAssertFalse(iommu.domains.isAttached(group: group, epoch: epoch + 1))
        XCTAssertFalse(iommu.domains.forget(group: group), "forgot an attached group")
        XCTAssertTrue(iommu.domains.detach(group: group, unit: &unit))
        XCTAssertNil(iommu.reach(requester, 0x1000))
        attached[group] = nil
        // Some groups leave the machine, so their records serve others.
        if random() % 2 == 0 {
          XCTAssertTrue(iommu.domains.forget(group: group))
          known.remove(group)
        }
      } else {
        let epoch = UInt64(round + 1)
        let made = [requester].withUnsafeBufferPointer {
          iommu.domains.attach(
            group: group, epoch: epoch, requesters: $0, deviceCaches: false, unit: &unit)
        }
        // Refused exactly when every record belongs to another group.
        XCTAssertEqual(made, known.contains(group) || known.count < 64)
        if !made {
          for other in known where attached[other] == nil {
            XCTAssertTrue(iommu.domains.forget(group: other))
            known.remove(other)
          }
          continue
        }
        known.insert(group)
        attached[group] = epoch
        let frame = 0x4000_0000 + group >> 20
        XCTAssertTrue(
          iommu.domains.map(
            group: group, epoch: epoch, address: 0x1000, bytes: 4096, access: .deviceRead,
            memoryReadable: true, unit: &unit) { _ in frame })
        XCTAssertEqual(iommu.reach(requester, 0x1000), frame, "a group reached another's page")
        XCTAssertFalse(iommu.domains.detach(group: group, unit: &unit), "detached with a page")
        XCTAssertTrue(
          iommu.domains.detachPages(
            group: group, epoch: epoch, base: 0x1000, bytes: 4096, unit: &unit))
        XCTAssertFalse(
          iommu.domains.drained(group: group, epoch: epoch, base: 0x1000, bytes: 4096, unit: &unit))
        XCTAssertTrue(
          iommu.domains.invalidatePages(
            group: group, epoch: epoch, base: 0x1000, bytes: 4096, unit: &unit))
        XCTAssertFalse(
          iommu.domains.drained(group: group, epoch: epoch, base: 0x1000, bytes: 4096, unit: &unit),
          "the unit drain alone leaves the marker while device caches owe")
        XCTAssertTrue(
          iommu.domains.invalidateDeviceCaches(
            group: group, epoch: epoch, base: 0x1000, bytes: 4096, unit: &unit))
        XCTAssertTrue(
          iommu.domains.drained(group: group, epoch: epoch, base: 0x1000, bytes: 4096, unit: &unit))
      }
    }
    XCTAssertFalse(attached.isEmpty)
    XCTAssertGreaterThan(known.count, attached.count)
  }

  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  /// Nanoseconds for one page mapped and retired in full, and for one
  /// attach + detach of a group, while `population` other groups are
  /// attached with a page each: the fastest of equal batches.
  private func measure(population: Int) -> (page: Double, lease: Double) {
    let iommu = BoardIommu(groups: population + 2, requestersPerGroup: 1)
    var unit = iommu.unit
    for group in 1...population + 1 {
      let made = [UInt32(group)].withUnsafeBufferPointer {
        iommu.domains.attach(
          group: UInt64(group), epoch: 1, requesters: $0, deviceCaches: false, unit: &unit)
      }
      XCTAssertTrue(made)
      XCTAssertTrue(
        iommu.domains.map(
          group: UInt64(group), epoch: 1, address: 0x2000, bytes: 4096, access: .both,
          memoryReadable: true, unit: &unit) { _ in 0x5000_0000 })
    }
    let standing = UInt64(population + 1)
    let cycled = UInt64(population + 2)
    let batches = 10
    let rounds = 200
    var page = UInt64.max
    var lease = UInt64.max
    for _ in 0..<batches {
      var start = Self.nanoseconds()
      for _ in 0..<rounds {
        guard
          iommu.domains.map(
            group: standing, epoch: 1, address: 0x8000, bytes: 4096, access: .both,
            memoryReadable: true, unit: &unit, frame: { _ in 0x6000_0000 }),
          iommu.domains.detachPages(
            group: standing, epoch: 1, base: 0x8000, bytes: 4096, unit: &unit),
          iommu.domains.invalidatePages(
            group: standing, epoch: 1, base: 0x8000, bytes: 4096, unit: &unit),
          iommu.domains.invalidateDeviceCaches(
            group: standing, epoch: 1, base: 0x8000, bytes: 4096, unit: &unit),
          iommu.domains.drained(group: standing, epoch: 1, base: 0x8000, bytes: 4096, unit: &unit)
        else {
          XCTFail("the page's life failed")
          return (.infinity, .infinity)
        }
      }
      page = min(page, Self.nanoseconds() - start)
      start = Self.nanoseconds()
      for round in 0..<rounds {
        let made = [UInt32(cycled)].withUnsafeBufferPointer {
          iommu.domains.attach(
            group: cycled, epoch: UInt64(round + 2), requesters: $0, deviceCaches: false,
            unit: &unit)
        }
        guard made, iommu.domains.detach(group: cycled, unit: &unit),
          iommu.domains.forget(group: cycled)
        else {
          XCTFail("the lease failed")
          return (.infinity, .infinity)
        }
      }
      lease = min(lease, Self.nanoseconds() - start)
      // Keep what the model remembers from growing with the run.
      iommu.model.order.removeAll(keepingCapacity: true)
    }
    return (Double(page) / Double(rounds), Double(lease) / Double(rounds))
  }

  /// Tarwin §19.4 rule 1 at scale: a mapping and a lease cost the same
  /// however many other groups the unit translates for.
  func testAMappingCostsTheSameHoweverManyGroupsAreAttached() {
    _ = measure(population: 16)
    let small = measure(population: 16)
    let large = measure(population: 4_000)
    print("IommuDomains map+retire of a page: \(small.page) ns at 16 groups, \(large.page) ns at 4000")
    print("IommuDomains attach+detach+forget: \(small.lease) ns at 16 groups, \(large.lease) ns at 4000")
    XCTAssertLessThan(large.page, small.page * 4)
    XCTAssertLessThan(large.lease, small.lease * 4)
  }
}
