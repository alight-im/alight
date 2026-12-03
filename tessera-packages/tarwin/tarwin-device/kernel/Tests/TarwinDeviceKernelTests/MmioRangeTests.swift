import Foundation
import TarwinABI
import TarwinDevice
import TarwinDeviceKernel
import TarwinObject
import TarwinSyscall
import XCTest

private func status(_ code: UInt32) -> UInt64 { syscallStatus(code, 5) }

private let page: UInt64 = 4096

/// A function with a register block, a second block and a frame buffer.
private func card(_ id: UInt16, group: UInt64) -> HardwareDevice {
  let base = 0x4000_0000 + UInt64(id) * 0x100_0000
  return function(
    id, group: group,
    mmio: [
      MmioAperture(range: DeviceRange(base: base, length: 4 * page), frameBuffer: false),
      MmioAperture(range: DeviceRange(base: base + 0x10_0000, length: page), frameBuffer: false),
      MmioAperture(range: DeviceRange(base: base + 0x80_0000, length: 16 * page), frameBuffer: true),
    ])
}

extension DeviceKernel {
  /// The slot's range handles, through the caller's array at `Host.userBase`.
  mutating func ranges(
    _ slot: UInt64, capacity: UInt64 = 16, file: StaticString = #filePath, line: UInt = #line
  ) -> [UInt64] {
    let result = call(TarwinCall.deviceSlotMmioRanges, [slot, Host.userBase, capacity])
    XCTAssertEqual(result.status, 0, file: file, line: line)
    return (0..<Int(result.second)).map { host.words[$0] }
  }
  mutating func map(_ range: UInt64, _ offset: UInt64, _ bytes: UInt64, cache: UInt64 = 0)
    -> CallResult
  {
    call(TarwinCall.mmioRangeMap, [range, offset, bytes, cache])
  }
}

/// `DeviceSlot.mmioRanges` and `MmioRange.map` over the kernel's slot
/// objects (Tarwin §19.2, §19.3).
final class MmioRangeTests: XCTestCase {
  func testASlotListsItsRegisterRegionsAndMapsThemIntoItsDriver() {
    let host = Host(slots: 4)
    XCTAssertTrue(host.plug([card(1, group: 7), function(2, group: 8)]))
    var driver = DeviceKernel(host, host.process(handles: 32))
    let slot = driver.slot(host.node(1))
    let bare = driver.slot(host.node(2))

    // A count query writes nothing and installs nothing.
    let count = driver.call(TarwinCall.deviceSlotMmioRanges, [slot, 0, 0])
    XCTAssertEqual(count.status, 0)
    XCTAssertEqual(count.first, 3)
    XCTAssertEqual(count.second, 0)
    XCTAssertEqual(driver.call(TarwinCall.deviceSlotMmioRanges, [bare, 0, 0]).first, 0)

    let names = driver.ranges(slot)
    XCTAssertEqual(names.count, 3)
    XCTAssertEqual(Set(names).count, 3)

    let base = 0x4000_0000 + UInt64(0x100_0000)
    let first = driver.map(names[0], page, 2 * page)
    XCTAssertEqual(first.status, 0)
    let frame = driver.map(names[2], 0, 16 * page, cache: 1)
    XCTAssertEqual(frame.status, 0)
    XCTAssertNotEqual(first.first, frame.first)
    let me = driver.process.pointee.header.pointee.koid
    XCTAssertEqual(
      host.board.mappings.map { [$0.process, $0.base, $0.bytes, $0.frameBuffer ? 1 : 0, $0.address] },
      [
        [me, base + page, 2 * page, 0, first.first],
        [me, base + 0x80_0000, 16 * page, 1, frame.first],
      ])
    XCTAssertEqual(Set(host.board.mappings.map(\.group)), [7])
  }

  func testAMappingStaysInsideItsRegionOnPageBoundaries() {
    let host = Host(slots: 4)
    XCTAssertTrue(host.plug([card(1, group: 7)]))
    var driver = DeviceKernel(host, host.process(handles: 32))
    let slot = driver.slot(host.node(1))
    let names = driver.ranges(slot)
    for (offset, bytes) in [
      (0, 0), (1, page), (0, page + 1), (4 * page, page), (3 * page, 2 * page),
      (0, 5 * page), (UInt64.max & ~(page - 1), page), (page, UInt64.max & ~(page - 1)),
    ] as [(UInt64, UInt64)] {
      XCTAssertEqual(driver.map(names[0], offset, bytes).status, status(1), "\(offset) \(bytes)")
    }
    XCTAssertEqual(driver.map(names[0], 0, page, cache: 2).status, status(1))
    // Write-combining is for a frame buffer only.
    XCTAssertEqual(driver.map(names[0], 0, page, cache: 1).status, status(4))
    XCTAssertEqual(driver.map(names[2], 0, page, cache: 0).status, 0)
    // A slot is not a range, and a closed name is no name.
    XCTAssertEqual(driver.map(slot, 0, page).status, status(3))
    driver.close(names[1])
    XCTAssertEqual(driver.map(names[1], 0, page).status, status(2))
    XCTAssertEqual(host.board.mapCalls, 1)
    // What the address space refuses is the call's answer.
    host.board.note { $0.mapRefusal = .outOfMemory }
    XCTAssertEqual(driver.map(names[0], 0, page).status, status(30))
    host.board.note { $0.mapRefusal = .unsupported }
    XCTAssertEqual(driver.map(names[0], 0, page).status, status(10))
    XCTAssertEqual(host.board.mappings.count, 1)
  }

  func testASpaceWithoutRangeStorageListsNoRegions() {
    let host = Host(slots: 4, registerRanges: false)
    XCTAssertTrue(host.plug([card(1, group: 7)]))
    var driver = DeviceKernel(host, host.process(handles: 8))
    let slot = driver.slot(host.node(1))
    let listed = driver.call(TarwinCall.deviceSlotMmioRanges, [slot, Host.userBase, 3])
    XCTAssertEqual(listed.status, 0)
    XCTAssertEqual(listed.first, 0)
    XCTAssertEqual(listed.second, 0)
    XCTAssertTrue(host.board.mappings.isEmpty)
    // The slot still works and is torn down whole.
    XCTAssertEqual(driver.read(slot, 0).status, 0)
    driver.close(slot)
    host.settleAll()
    XCTAssertEqual(host.board.teardown.last, "reset-7")
    XCTAssertEqual(host.devices.pointee.pendingCount, 0)
  }

  func testTheListingIsAllOrNothing() {
    let host = Host(slots: 4)
    XCTAssertTrue(host.plug([card(1, group: 7)]))
    var driver = DeviceKernel(host, host.process(handles: 8))
    let slot = driver.slot(host.node(1))
    func free(_ driver: inout DeviceKernel) -> Int {
      driver.devices.calls.withWriter { table, _ in table.freeCount }
    }
    let before = free(&driver)
    // A short array takes the first regions and reports them all.
    let short = driver.call(TarwinCall.deviceSlotMmioRanges, [slot, Host.userBase, 2])
    XCTAssertEqual(short.first, 3)
    XCTAssertEqual(short.second, 2)
    XCTAssertEqual(free(&driver), before - 2)
    driver.close(host.words[0])
    driver.close(host.words[1])
    // An array the caller cannot be written through leaves no handle behind.
    let outside = Host.userBase + UInt64(host.wordCount * 8)
    for (output, capacity) in [(outside, 3), (Host.userBase + 4, 3), (0, 3), (Host.userBase, 0),
      (Host.userBase, 17)] as [(UInt64, UInt64)]
    {
      XCTAssertEqual(
        driver.call(TarwinCall.deviceSlotMmioRanges, [slot, output, capacity]).status, status(1))
    }
    XCTAssertEqual(free(&driver), before)
    // Nor does a table without room for every requested handle.
    while free(&driver) > 2 {
      XCTAssertNotEqual(
        driver.install(UnsafePointer(host.otherResource), rights: ResourceDirectory.maximumRights),
        0)
    }
    XCTAssertEqual(
      driver.call(TarwinCall.deviceSlotMmioRanges, [slot, Host.userBase, 3]).status, status(33))
    XCTAssertEqual(free(&driver), 2)
    XCTAssertEqual(driver.ranges(slot, capacity: 2).count, 2)
  }

  func testOnlyTheSlotsDriverUsesItsRegions() {
    let host = Host(slots: 4)
    XCTAssertTrue(host.plug([card(1, group: 7)]))
    var driver = DeviceKernel(host, host.process(handles: 32))
    var other = DeviceKernel(host, host.process(handles: 32))
    let slot = driver.slot(host.node(1))
    let names = driver.ranges(slot)
    // Another process that came to hold the objects still gets nothing.
    let (slotHeader, rangeHeader) = driver.devices.calls.withRead { reader, _ in
      (header(reader, slot, TarwinKind.deviceSlot), header(reader, names[0], TarwinKind.mmioRange))
    }
    let theirSlot = other.install(slotHeader, rights: KernelDeviceSpace.slotRights)
    let theirRange = other.install(rangeHeader, rights: mmioRangeDriverRights)
    XCTAssertEqual(
      other.call(TarwinCall.deviceSlotMmioRanges, [theirSlot, Host.userBase, 16]).status, status(4))
    XCTAssertEqual(other.map(theirRange, 0, page).status, status(4))
    // A handle without the Map right maps nothing.
    let weak = driver.install(rangeHeader, rights: TarwinRights.manage)
    XCTAssertEqual(driver.map(weak, 0, page).status, status(4))
    XCTAssertEqual(host.board.mapCalls, 0)
    XCTAssertEqual(driver.map(names[0], 0, page).status, 0)
  }

  func testRevocationRemovesTheMappingsAndKillsTheRanges() {
    let host = Host(slots: 2)
    XCTAssertTrue(host.plug((1...3).map { card(UInt16($0), group: UInt64($0)) }))
    var driver = DeviceKernel(host, host.process(handles: 32))
    let node = host.node(1)
    let slot = driver.slot(node)
    let names = driver.ranges(slot)
    XCTAssertEqual(driver.map(names[0], 0, page).status, 0)
    XCTAssertEqual(driver.map(names[2], 0, page, cache: 1).status, 0)
    driver.close(slot)
    host.settleAll()
    XCTAssertEqual(host.board.teardown, ["mask-1", "maps-1", "dma-1", "reset-1"])
    XCTAssertTrue(host.board.mappings.isEmpty)
    // The handles outlive the slot and name nothing usable.
    let calls = host.board.mapCalls
    XCTAssertEqual(driver.map(names[0], 0, page).status, status(70))
    XCTAssertEqual(host.board.mapCalls, calls)

    // The same device assigned again is a new slot with new ranges; the
    // stale handles stay dead, and the storage they pin is not reused.
    let again = driver.slot(node)
    let fresh = driver.ranges(again)
    XCTAssertEqual(driver.map(names[0], 0, page).status, status(70))
    XCTAssertEqual(driver.map(fresh[0], 0, page).status, 0)
    XCTAssertEqual(host.board.mappings.count, 1)
    XCTAssertEqual(
      driver.devices.createSlot(root: driver.root, node: host.node(2), driver: driver.me).status,
      status(30))
    XCTAssertEqual(driver.map(names[1], 0, page).status, status(70))
    // Closing the last stale handle gives the storage back.
    for name in names { driver.close(name) }
    let third = driver.slot(host.node(2))
    XCTAssertEqual(driver.ranges(third).count, 3)
    XCTAssertEqual(driver.map(fresh[1], 0, page).status, 0)
    XCTAssertEqual(host.devices.pointee.slotCount, 2)
  }

  func testAnUnpluggedDeviceMapsNothing() {
    let host = Host(slots: 4)
    XCTAssertTrue(host.plug([card(1, group: 7), card(2, group: 8)]))
    var driver = DeviceKernel(host, host.process(handles: 32))
    let gone = driver.slot(host.node(1))
    let kept = driver.slot(host.node(2))
    let lost = driver.ranges(gone)
    let live = driver.ranges(kept)
    XCTAssertEqual(driver.map(lost[0], 0, page).status, 0)
    XCTAssertEqual(driver.map(live[0], 0, page).status, 0)
    XCTAssertTrue(host.plug([card(2, group: 8)], reason: .surprise))
    XCTAssertEqual(host.board.mappings.map(\.group), [8])
    let calls = host.board.mapCalls
    XCTAssertEqual(driver.map(lost[0], 0, page).status, status(70))
    XCTAssertEqual(
      driver.call(TarwinCall.deviceSlotMmioRanges, [gone, Host.userBase, 16]).status, status(70))
    XCTAssertEqual(host.board.mapCalls, calls)
    XCTAssertEqual(driver.map(live[1], 0, page).status, 0)
  }

  func testADriverThatDiesTakesItsRangesWithIt() {
    let host = Host(slots: 1)
    XCTAssertTrue(host.plug([card(1, group: 7)]))
    var manager = DeviceKernel(host, host.process(handles: 16))
    let process = host.process(handles: 32)
    var driver = DeviceKernel(host, process)
    let node = host.node(1)
    let names = driver.ranges(driver.slot(node))
    XCTAssertEqual(driver.map(names[0], 0, page).status, 0)
    XCTAssertTrue(
      host.tasks.pointee.terminate(
        process, cause: TaskExit(.crashed, code: 1), machine: driver.devices.calls.machine))
    host.settleAll()
    XCTAssertTrue(host.board.mappings.isEmpty)
    XCTAssertEqual(host.devices.pointee.slotCount, 0)
    // Its one pooled slot, ranges and all, serves the restarted driver.
    let slot = manager.slot(node)
    XCTAssertEqual(manager.ranges(slot).count, 3)
  }

  func testDriversMapWhileTheirSlotsComeAndGo() {
    let threads = 4
    let rounds = 200
    let host = Host(slots: threads * 2, threads: threads, cpus: threads)
    XCTAssertTrue(host.plug((1...threads).map { card(UInt16($0), group: UInt64($0)) }))
    let nodes = (1...threads).map { host.node(UInt16($0)) }
    let processes = (0..<threads).map { _ in host.process(handles: 32) }
    let running = (0..<threads).map { thread in
      Running { () -> Int in
        var driver = DeviceKernel(host, processes[thread], thread: thread)
        let output = Host.userBase + UInt64(thread * 16 * 8)
        var wrong = 0
        for _ in 0..<rounds {
          var made = driver.devices.createSlot(
            root: driver.root, node: nodes[thread], driver: driver.me)
          while made.status != 0 {
            host.devices.pointee.reclaim()
            made = driver.devices.createSlot(
              root: driver.root, node: nodes[thread], driver: driver.me)
          }
          let listed = driver.call(TarwinCall.deviceSlotMmioRanges, [made.first, output, 16])
          let names = (0..<Int(listed.second)).map { host.words[thread * 16 + $0] }
          if listed.status != 0 || names.count != 3 { wrong += 1 }
          if let name = names.first, driver.map(name, 0, page).status != 0 { wrong += 1 }
          if driver.call(TarwinCall.handleClose, [made.first]).status != 0 { wrong += 1 }
          // A mapping that still got in ahead of the revocation is removed
          // by it; one that came after is refused.
          if let name = names.last {
            let late = driver.map(name, 0, page).status
            if late != 0 && late != status(70) { wrong += 1 }
          }
          for name in names where driver.call(TarwinCall.handleClose, [name]).status != 0 {
            wrong += 1
          }
        }
        return wrong
      }
    }
    for thread in running { XCTAssertEqual(thread.result(), 0) }
    host.settleAll()
    XCTAssertTrue(host.board.mappings.isEmpty)
    XCTAssertEqual(host.devices.pointee.slotCount, 0)
  }
}

/// The object a name stands for, as a launcher that hands it on would find it.
private func header(_ reader: HandleReadView, _ name: UInt64, _ kind: UInt32)
  -> UnsafePointer<ObjectHeader>
{
  guard case .found(let pin) = reader.pinWithinEpoch(name, kind: kind, need: 0) else {
    preconditionFailure("the name is not in the table")
  }
  let header = pin.header
  pin.drop { _ in preconditionFailure("the table holds the object") }
  return header
}
