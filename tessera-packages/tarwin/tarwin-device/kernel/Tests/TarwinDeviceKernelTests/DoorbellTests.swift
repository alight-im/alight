import Foundation
import TarwinABI
import TarwinCallKernel
import TarwinDevice
import TarwinDeviceKernel
import TarwinKernelCalls
import TarwinObject
import TarwinSyscall
import XCTest

private func status(_ code: UInt32) -> UInt64 { syscallStatus(code, 5) }
private let page: UInt64 = 4096

/// A function with a four-page register block and a one-page block.
private func card(_ id: UInt16, group: UInt64) -> HardwareDevice {
  function(
    id, group: group,
    mmio: [
      MmioAperture(range: DeviceRange(base: base(id), length: 4 * page), frameBuffer: false),
      MmioAperture(
        range: DeviceRange(base: base(id) + 0x10_0000, length: page), frameBuffer: false),
    ])
}
private func base(_ id: UInt16) -> UInt64 { 0x4000_0000 + UInt64(id) * 0x100_0000 }

extension DeviceKernel {
  mutating func grant(_ range: UInt64, _ client: UInt64, _ offset: UInt64) -> UInt64 {
    call(TarwinCall.mmioRangeGrantDoorbell, [range, client, offset]).status
  }
}

/// Tarwin §22.3 `MmioRange.grantDoorbell` over the kernel's device space: a
/// driver gives a client one designated page, and the grant goes with the
/// driver's slot.
final class DoorbellTests: XCTestCase {
  private func host(doorbells: Int = 2) -> Host {
    let host = Host(slots: 4, doorbells: doorbells)
    XCTAssertTrue(host.plug([card(1, group: 7), card(2, group: 8)]))
    host.board.designated[host.node(1)] = [
      .init(aperture: 0, offset: page), .init(aperture: 0, offset: 2 * page),
      .init(aperture: 1, offset: 0),
    ]
    return host
  }

  /// A handle in `driver`'s table that names a client process and carries
  /// no authority over it.
  private func client(_ host: Host, _ driver: inout DeviceKernel) -> (name: UInt64, koid: UInt64) {
    let process = host.process(handles: 4)
    return (
      driver.install(process.pointee.header, rights: TarwinRights.transfer),
      process.pointee.koid
    )
  }

  func testADesignatedPageIsMappedIntoTheClient() {
    let host = host()
    var driver = DeviceKernel(host, host.process(handles: 32))
    let ranges = driver.ranges(driver.slot(host.node(1)))
    let first = client(host, &driver)
    let second = client(host, &driver)
    XCTAssertEqual(driver.grant(ranges[0], first.name, 2 * page), 0)
    XCTAssertEqual(driver.grant(ranges[1], second.name, 0), 0)
    let epoch = host.board.isolated[0].epoch
    XCTAssertEqual(
      host.board.bellMappings,
      [
        .init(group: 7, epoch: epoch, client: first.koid, physical: base(1) + 2 * page, bytes: page),
        .init(
          group: 7, epoch: epoch, client: second.koid, physical: base(1) + 0x10_0000, bytes: page),
      ])
  }

  func testOnlyADesignatedFreePageIsGranted() {
    let host = host()
    var driver = DeviceKernel(host, host.process(handles: 32))
    let slot = driver.slot(host.node(1))
    let ranges = driver.ranges(slot)
    let other = driver.ranges(driver.slot(host.node(2)))
    let first = client(host, &driver)
    // A page of the region the driver did not designate, an offset inside
    // a designated page, one past the region, and a device with none.
    XCTAssertEqual(driver.grant(ranges[0], first.name, 0), status(4))
    XCTAssertEqual(driver.grant(ranges[0], first.name, page + 8), status(4))
    XCTAssertEqual(driver.grant(ranges[0], first.name, 4 * page), status(4))
    XCTAssertEqual(driver.grant(ranges[1], first.name, page), status(4))
    XCTAssertEqual(driver.grant(other[0], first.name, page), status(4))
    // Names that are not a range, or not a process.
    XCTAssertEqual(driver.grant(slot, first.name, page), status(3))
    XCTAssertEqual(driver.grant(ranges[0], slot, page), status(3))
    XCTAssertEqual(driver.grant(0x7777, first.name, page), status(2))
    XCTAssertEqual(driver.grant(ranges[0], 0x7777, page), status(2))
    XCTAssertEqual(host.board.bellMappings, [])
    // A mapping the platform cannot enforce leaves the page free.
    host.board.refuseBells = true
    XCTAssertEqual(driver.grant(ranges[0], first.name, page), status(23))
    XCTAssertEqual(host.board.bellMappings, [])
    host.board.refuseBells = false
    XCTAssertEqual(driver.grant(ranges[0], first.name, page), 0)
    // A granted page has its client; the slot's records are bounded.
    let second = client(host, &driver)
    XCTAssertEqual(driver.grant(ranges[0], second.name, page), status(22))
    XCTAssertEqual(driver.grant(ranges[0], second.name, 2 * page), 0)
    XCTAssertEqual(driver.grant(ranges[1], second.name, 0), status(30))
    XCTAssertEqual(host.board.bellMappings.count, 2)
  }

  func testASpaceWithoutDoorbellStorageGrantsNone() {
    let host = Host(slots: 4)
    XCTAssertTrue(host.plug([card(1, group: 7)]))
    host.board.designated[host.node(1)] = [.init(aperture: 0, offset: page)]
    var driver = DeviceKernel(host, host.process(handles: 32))
    let ranges = driver.ranges(driver.slot(host.node(1)))
    let first = client(host, &driver)
    XCTAssertEqual(driver.grant(ranges[0], first.name, page), status(10))
    XCTAssertEqual(host.board.bellMappings, [])
  }

  func testGrantsAreRemovedWithTheDriversSlotBeforeTheDeviceIsReset() {
    let host = host()
    var driver = DeviceKernel(host, host.process(handles: 32))
    let node = host.node(1)
    let slot = driver.slot(node)
    let ranges = driver.ranges(slot)
    let first = client(host, &driver)
    XCTAssertEqual(driver.grant(ranges[0], first.name, page), 0)
    XCTAssertEqual(driver.grant(ranges[1], first.name, 0), 0)
    driver.close(slot)
    host.settleAll()
    XCTAssertEqual(host.board.bellMappings, [])
    let steps = host.board.teardown
    let unmapped = steps.lastIndex(of: "bell-7")
    let reset = steps.firstIndex(of: "reset-7")
    XCTAssertNotNil(unmapped)
    XCTAssertNotNil(reset)
    if let unmapped, let reset { XCTAssertLessThan(unmapped, reset) }
    // The range outlives the lease only to say so.
    XCTAssertEqual(driver.grant(ranges[0], first.name, 2 * page), status(70))
    // The next driver finds every page free.
    for range in ranges { driver.close(range) }
    host.settleAll()
    let again = driver.ranges(driver.slot(node))
    XCTAssertEqual(driver.grant(again[0], first.name, page), 0)
    XCTAssertEqual(host.board.bellMappings.count, 1)
    XCTAssertGreaterThan(host.board.bellMappings[0].epoch, host.board.isolated[0].epoch)
  }

  func testAGroupWhoseDoorbellIsStillMappedIsNotResetOrReassigned() {
    let host = host()
    var driver = DeviceKernel(host, host.process(handles: 32))
    let node = host.node(1)
    let slot = driver.slot(node)
    let ranges = driver.ranges(slot)
    let first = client(host, &driver)
    XCTAssertEqual(driver.grant(ranges[0], first.name, page), 0)
    XCTAssertEqual(driver.grant(ranges[0], first.name, 2 * page), 0)
    host.board.stuck = ["bell-7"]
    driver.close(slot)
    for range in ranges { driver.close(range) }
    host.settleAll()
    XCTAssertEqual(host.board.bellMappings.count, 2)
    XCTAssertFalse(host.board.teardown.contains("reset-7"))
    XCTAssertEqual(
      driver.devices.createSlot(root: driver.root, node: node, driver: driver.me).status,
      status(22))
    host.board.stuck = []
    host.settleAll()
    XCTAssertEqual(host.board.bellMappings, [])
    XCTAssertTrue(host.board.teardown.contains("reset-7"))
    let again = driver.ranges(driver.slot(node))
    XCTAssertEqual(driver.grant(again[0], first.name, page), 0)
  }

  func testGrantsOfADepartedDeviceAreRemovedWhenItsSlotIsRevoked() {
    let host = host()
    var driver = DeviceKernel(host, host.process(handles: 32))
    let slot = driver.slot(host.node(1))
    let ranges = driver.ranges(slot)
    let first = client(host, &driver)
    XCTAssertEqual(driver.grant(ranges[0], first.name, page), 0)
    XCTAssertTrue(host.plug([card(2, group: 8)], reason: .surprise))
    // Nothing more is granted on a device that has gone.
    XCTAssertEqual(driver.grant(ranges[0], first.name, 2 * page), status(70))
    driver.close(slot)
    host.settleAll()
    XCTAssertEqual(host.board.bellMappings, [])
  }

  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  /// Nanoseconds for a doorbell's whole life (a slot made, its page
  /// granted, the slot closed and torn down) while `population` other
  /// slots each hold a grant: the fastest of equal batches.
  private func measure(population: Int) -> Double {
    let host = Host(slots: population + 8, devices: population + 8, doorbells: 2)
    XCTAssertTrue(host.plug((1...population + 1).map { card(UInt16($0), group: UInt64($0)) }))
    var driver = DeviceKernel(host, host.process(handles: population * 4 + 64))
    let first = client(host, &driver)
    for id in 1...population + 1 {
      host.board.designated[host.node(UInt16(id))] = [.init(aperture: 0, offset: page)]
    }
    for id in 1...population {
      let ranges = driver.ranges(driver.slot(host.node(UInt16(id))))
      XCTAssertEqual(driver.grant(ranges[0], first.name, page), 0)
    }
    let node = host.node(UInt16(population + 1))
    var best = UInt64.max
    for _ in 0..<10 {
      let start = Self.nanoseconds()
      for _ in 0..<100 {
        let slot = driver.slot(node)
        let ranges = driver.ranges(slot)
        guard driver.grant(ranges[0], first.name, page) == 0 else {
          XCTFail("the grant failed")
          return .infinity
        }
        driver.close(slot)
        for range in ranges { driver.close(range) }
        host.settleAll()
      }
      best = min(best, Self.nanoseconds() - start)
      host.board.note { $0.teardown.removeAll(keepingCapacity: true) }
    }
    XCTAssertEqual(host.board.bellMappings.count, population)
    return Double(best) / 100
  }

  func testADoorbellsLifeCostsTheSameHoweverManySlotsHoldGrants() {
    _ = measure(population: 16)
    let small = measure(population: 16)
    let large = measure(population: 2_000)
    print("MmioRange.grantDoorbell life: \(small) ns at 16 slots, \(large) ns at 2000")
    XCTAssertLessThan(large, small * 4)
  }
}
