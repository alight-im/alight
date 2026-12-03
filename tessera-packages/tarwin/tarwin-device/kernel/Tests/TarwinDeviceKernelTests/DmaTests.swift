import Foundation
import TarwinABI
import TarwinDevice
import TarwinDeviceKernel
import TarwinObject
import TarwinSyscall
import XCTest

private func status(_ code: UInt32) -> UInt64 { syscallStatus(code, 5) }

private let deviceRead: UInt64 = 1
private let deviceWrite: UInt64 = 2

extension DeviceKernel {
  /// The slot's domain handle.
  mutating func domain(of slot: UInt64, file: StaticString = #filePath, line: UInt = #line)
    -> UInt64
  {
    let made = call(TarwinCall.deviceSlotIommuDomain, [slot])
    XCTAssertEqual(made.status, 0, file: file, line: line)
    return made.first
  }

  /// A Memory object of `bytes` bytes this process may read and write.
  mutating func memory(bytes: UInt64) -> UInt64 {
    install(host.memory(bytes: bytes), rights: TarwinRights.read | TarwinRights.write)
  }

  mutating func map(
    _ domain: UInt64, _ memory: UInt64, offset: UInt64 = 0, bytes: UInt64,
    access: UInt64 = deviceRead
  ) -> CallResult {
    call(TarwinCall.dmaBufferCreate, [domain, memory, offset, bytes, access])
  }
}

/// Tarwin §19.4 and the §34 Devices row "DMA isolation (devices cannot
/// reach unmapped memory)": a device reaches exactly the pages its driver
/// mapped, for as long as they are mapped.
final class DmaTests: XCTestCase {
  private func host(slots: Int = 4, mappings: Int = 8, buffers: Int = 16) -> Host {
    let host = Host(slots: slots, mappings: mappings, buffers: buffers)
    XCTAssertTrue(host.plug([function(1, group: 7), function(2, group: 8)]))
    return host
  }

  func testADeviceReachesExactlyThePagesItsDriverMapped() {
    let host = host()
    var driver = DeviceKernel(host, host.process(handles: 32))
    let domain = driver.domain(of: driver.slot(host.node(1)))
    _ = driver.slot(host.node(2))
    let memory = driver.memory(bytes: 16 * 4096)
    // Nothing is mapped: the device reaches nothing, anywhere.
    XCTAssertTrue(host.board.translations.isEmpty)

    let made = driver.map(domain, memory, offset: 4096, bytes: 2 * 4096)
    XCTAssertEqual(made.status, 0)
    let address = made.second
    let aperture = host.board.aperture
    XCTAssertEqual(address % 4096, 0)
    XCTAssertTrue(aperture.contains(DeviceRange(base: address, length: 2 * 4096)))
    // The whole span, and nothing beside it.
    XCTAssertTrue(host.board.reaches(group: 7, address))
    XCTAssertTrue(host.board.reaches(group: 7, address + 2 * 4096 - 1))
    XCTAssertFalse(host.board.reaches(group: 7, address - 1))
    XCTAssertFalse(host.board.reaches(group: 7, address + 2 * 4096))
    // Read access to the device only, as asked.
    XCTAssertFalse(host.board.reaches(group: 7, address, write: true))
    // Another group's device does not reach it.
    XCTAssertFalse(host.board.reaches(group: 8, address))
    // Exactly the span asked for is pinned.
    XCTAssertEqual(host.board.pins.count, 1)
    XCTAssertEqual(host.board.pins.values.first?.offset, 4096)
    XCTAssertEqual(host.board.pins.values.first?.bytes, 2 * 4096)
    XCTAssertEqual(host.board.dmaRecords, ["map-7"])

    // A second mapping never overlaps the first.
    let other = driver.map(domain, memory, bytes: 4 * 4096, access: deviceWrite)
    XCTAssertEqual(other.status, 0)
    XCTAssertFalse(
      DeviceRange(base: address, length: 2 * 4096).overlaps(
        DeviceRange(base: other.second, length: 4 * 4096)))
    XCTAssertTrue(host.board.reaches(group: 7, other.second, write: true))
    XCTAssertFalse(host.board.reaches(group: 7, other.second))
  }

  func testMappingsLandAtDifferentAddresses() {
    let host = host(mappings: 32, buffers: 32)
    var driver = DeviceKernel(host, host.process(handles: 64))
    let domain = driver.domain(of: driver.slot(host.node(1)))
    let memory = driver.memory(bytes: 4096)
    var seen: Set<UInt64> = []
    var ascending = true
    var last: UInt64 = 0
    for _ in 0..<24 {
      let made = driver.map(domain, memory, bytes: 4096)
      XCTAssertEqual(made.status, 0)
      seen.insert(made.second)
      if made.second < last { ascending = false }
      last = made.second
    }
    XCTAssertEqual(seen.count, 24)
    // Not handed out in order from one end: a driver cannot predict them.
    XCTAssertFalse(ascending)
  }

  func testOnlyTheSlotsDriverGetsItsDomain() {
    let host = host()
    var driver = DeviceKernel(host, host.process(handles: 32))
    var stranger = DeviceKernel(host, host.process(handles: 32))
    let slot = driver.slot(host.node(1))
    let domain = driver.domain(of: slot)
    // Asking again names the same domain object.
    let again = driver.domain(of: slot)
    XCTAssertNotEqual(domain, again)
    let memory = driver.memory(bytes: 4096)
    XCTAssertEqual(driver.map(again, memory, bytes: 4096).status, 0)
    XCTAssertEqual(host.board.translations.count, 1)

    XCTAssertEqual(driver.call(TarwinCall.deviceSlotIommuDomain, [0x7777]).status, status(2))
    XCTAssertEqual(driver.call(TarwinCall.deviceSlotIommuDomain, [driver.root]).status, status(3))
    XCTAssertEqual(driver.call(TarwinCall.deviceSlotIommuDomain, [domain]).status, status(3))
    // A slot handle that reached another process gives it no domain, and
    // neither does a domain handle let it map.
    let leakedSlot = stranger.install(
      host.devices.pointee.header(of: 0), rights: KernelDeviceSpace.slotRights)
    XCTAssertEqual(
      stranger.call(TarwinCall.deviceSlotIommuDomain, [leakedSlot]).status, status(4))
    XCTAssertEqual(host.board.translations.count, 1)
  }

  func testARequestThatCannotBeHonouredMapsNothing() {
    let host = host()
    var driver = DeviceKernel(host, host.process(handles: 32))
    let slot = driver.slot(host.node(1))
    let domain = driver.domain(of: slot)
    let memory = driver.memory(bytes: 4 * 4096)
    let readOnly = driver.install(host.memory(bytes: 4096), rights: TarwinRights.read)
    XCTAssertEqual(driver.map(domain, memory, offset: 12, bytes: 4096).status, status(1))
    XCTAssertEqual(driver.map(domain, memory, bytes: 100).status, status(1))
    XCTAssertEqual(driver.map(domain, memory, bytes: 0).status, status(1))
    XCTAssertEqual(driver.map(domain, memory, bytes: 4096, access: 9).status, status(1))
    XCTAssertEqual(driver.map(domain, memory, offset: 4 * 4096, bytes: 4096).status, status(6))
    XCTAssertEqual(driver.map(domain, memory, offset: 4096, bytes: 4 * 4096).status, status(6))
    XCTAssertEqual(driver.map(0x7777, memory, bytes: 4096).status, status(2))
    XCTAssertEqual(driver.map(slot, memory, bytes: 4096).status, status(3))
    XCTAssertEqual(driver.map(domain, domain, bytes: 4096).status, status(3))
    // A device may not write into Memory its driver may only read.
    XCTAssertEqual(
      driver.map(domain, readOnly, bytes: 4096, access: deviceWrite).status, status(4))
    // Memory that cannot be pinned is never mapped.
    host.board.refusePin = true
    XCTAssertNotEqual(driver.map(domain, memory, bytes: 4096).status, 0)
    host.board.refusePin = false
    XCTAssertTrue(host.board.translations.isEmpty)
    XCTAssertTrue(host.board.pins.isEmpty)
    host.settleAll()
    // Nothing a refusal took is kept: the whole pool is still there.
    for _ in 0..<8 { XCTAssertEqual(driver.map(domain, memory, bytes: 4096).status, 0) }
  }

  func testClosingTheBufferUnmapsBeforeItUnpins() {
    let host = host()
    var driver = DeviceKernel(host, host.process(handles: 32))
    let domain = driver.domain(of: driver.slot(host.node(1)))
    let memory = driver.memory(bytes: 4 * 4096)
    let kept = driver.map(domain, memory, bytes: 4096)
    let made = driver.map(domain, memory, offset: 4096, bytes: 4096)
    XCTAssertEqual(made.status, 0)
    // The devices' translation caches do not answer yet.
    host.board.stuck = ["atc-7"]
    driver.close(made.first)
    host.settleAll()
    XCTAssertEqual(host.board.teardown, ["detach-7", "iotlb-7", "atc-7"])
    XCTAssertEqual(host.board.dmaRecords.filter { $0 == "unmap-7" }.count, 0)
    // A device may still hold the translation, so the pages stay pinned
    // and the address is not handed out again.
    XCTAssertTrue(host.board.reaches(group: 7, made.second))
    XCTAssertEqual(host.board.pins.count, 2)
    XCTAssertEqual(host.devices.pointee.pendingCount, 1)
    for _ in 0..<6 {
      XCTAssertNotEqual(driver.map(domain, memory, bytes: 4096).second, made.second)
    }
    host.board.stuck = []
    host.settleAll()
    // Resumed at the unfinished step: no finished step ran again.
    XCTAssertEqual(
      host.board.teardown.filter { $0 != "atc-7" }, ["detach-7", "iotlb-7", "drain-7", "unpin"])
    XCTAssertEqual(host.board.teardown.suffix(3), ["atc-7", "drain-7", "unpin"])
    XCTAssertFalse(host.board.reaches(group: 7, made.second))
    XCTAssertEqual(host.board.pins.count, 7)
    XCTAssertEqual(host.devices.pointee.pendingCount, 0)
    XCTAssertEqual(host.board.dmaRecords.filter { $0 == "unmap-7" }.count, 1)
    // The other mapping was never disturbed.
    XCTAssertTrue(host.board.reaches(group: 7, kept.second))
    XCTAssertNotEqual(driver.call(TarwinCall.handleClose, [made.first]).status, 0)
  }

  func testRevokingTheSlotRetiresEveryMappingBeforeTheReset() {
    let host = host()
    var driver = DeviceKernel(host, host.process(handles: 32))
    let node = host.node(1)
    let slot = driver.slot(node)
    let domain = driver.domain(of: slot)
    let memory = driver.memory(bytes: 4 * 4096)
    let first = driver.map(domain, memory, bytes: 4096)
    let second = driver.map(domain, memory, offset: 4096, bytes: 2 * 4096, access: deviceWrite)
    XCTAssertEqual(second.status, 0)
    // The group's devices have requests in flight.
    host.board.stuck = ["dma-7"]
    driver.close(slot)
    host.settleAll()
    XCTAssertEqual(host.board.teardown, ["mask-7", "maps-7", "dma-7"])
    // Nothing was unmapped under a device that may still be using it, and
    // the sealed domain takes no new mapping.
    XCTAssertEqual(host.board.pins.count, 2)
    XCTAssertEqual(driver.map(domain, memory, bytes: 4096).status, status(70))
    XCTAssertEqual(host.board.translations.count, 2)
    host.board.stuck = []
    host.settleAll()
    let steps = ["detach-7", "iotlb-7", "atc-7", "drain-7", "unpin"]
    XCTAssertEqual(
      host.board.teardown.filter { $0 != "dma-7" },
      ["mask-7", "maps-7"] + steps + steps + ["reset-7"])
    let finished = host.board.teardown
    XCTAssertTrue(host.board.translations.isEmpty)
    XCTAssertTrue(host.board.cached.isEmpty)
    XCTAssertTrue(host.board.pins.isEmpty)
    XCTAssertFalse(host.board.reaches(group: 7, first.second))
    // The handles the driver still holds are dead and close cleanly.
    XCTAssertEqual(driver.map(domain, memory, bytes: 4096).status, status(70))
    driver.close(first.first)
    driver.close(second.first)
    driver.close(domain)
    host.settleAll()
    XCTAssertEqual(host.board.teardown, finished)
    XCTAssertEqual(host.devices.pointee.pendingCount, 0)
    // The group is assigned afresh with an empty domain of its own.
    let again = driver.domain(of: driver.slot(node))
    XCTAssertEqual(driver.map(again, memory, bytes: 4096).status, 0)
    XCTAssertEqual(host.board.translations.count, 1)
    XCTAssertEqual(host.board.translations.first?.epoch, host.board.isolated.last?.epoch)
  }

  func testADriverThatDiesLeavesNothingMapped() {
    let host = host()
    var manager = DeviceKernel(host, host.process(handles: 32))
    let process = host.process(handles: 32)
    var driver = DeviceKernel(host, process)
    let domain = driver.domain(of: driver.slot(host.node(1)))
    let memory = driver.memory(bytes: 8 * 4096)
    for page in 0..<5 {
      XCTAssertEqual(driver.map(domain, memory, offset: UInt64(page) * 4096, bytes: 4096).status, 0)
    }
    XCTAssertTrue(
      host.tasks.pointee.terminate(
        process, cause: TaskExit(.crashed, code: 1), machine: driver.devices.calls.machine))
    host.settleAll()
    host.settleAll()
    XCTAssertTrue(host.board.translations.isEmpty)
    XCTAssertTrue(host.board.cached.isEmpty)
    XCTAssertTrue(host.board.pins.isEmpty)
    XCTAssertEqual(host.board.teardown.last, "reset-7")
    XCTAssertEqual(host.devices.pointee.pendingCount, 0)
    XCTAssertEqual(host.devices.pointee.slotCount, 0)
    // Everything went back: the restarted driver gets the device and a
    // full pool.
    let again = manager.domain(of: manager.slot(host.node(1)))
    let fresh = manager.memory(bytes: 4096)
    for _ in 0..<8 { XCTAssertEqual(manager.map(again, fresh, bytes: 4096).status, 0) }
  }

  func testADeviceThatLeftTheMachineKeepsNoPin() {
    let host = host()
    var driver = DeviceKernel(host, host.process(handles: 32))
    let slot = driver.slot(host.node(1))
    let domain = driver.domain(of: slot)
    let memory = driver.memory(bytes: 4096)
    let made = driver.map(domain, memory, bytes: 4096)
    XCTAssertEqual(made.status, 0)
    XCTAssertTrue(host.plug([function(2, group: 8)], reason: .surprise))
    XCTAssertEqual(driver.map(domain, memory, bytes: 4096).status, status(70))
    XCTAssertEqual(driver.call(TarwinCall.deviceSlotIommuDomain, [slot]).status, status(70))
    driver.close(slot)
    host.settleAll()
    XCTAssertTrue(host.board.translations.isEmpty)
    XCTAssertTrue(host.board.pins.isEmpty)
    driver.close(made.first)
    host.settleAll()
    XCTAssertEqual(host.devices.pointee.pendingCount, 0)
  }

  func testTheBufferPoolAndADomainAreBoundedAndReused() {
    let host = host(mappings: 2, buffers: 3)
    var driver = DeviceKernel(host, host.process(handles: 32))
    let a = driver.domain(of: driver.slot(host.node(1)))
    let b = driver.domain(of: driver.slot(host.node(2)))
    let memory = driver.memory(bytes: 4096)
    let first = driver.map(a, memory, bytes: 4096)
    XCTAssertEqual(driver.map(a, memory, bytes: 4096).status, 0)
    // The domain is full.
    XCTAssertEqual(driver.map(a, memory, bytes: 4096).status, status(31))
    XCTAssertEqual(driver.map(b, memory, bytes: 4096).status, 0)
    // The machine's buffers are all in use.
    XCTAssertEqual(driver.map(b, memory, bytes: 4096).status, status(30))
    XCTAssertEqual(host.board.pins.count, 3)
    driver.close(first.first)
    // The call settles the close and waits out the read epoch itself.
    XCTAssertEqual(driver.map(b, memory, bytes: 4096).status, 0)
    XCTAssertEqual(driver.map(a, memory, bytes: 4096).status, status(30))
    XCTAssertEqual(host.board.pins.count, 3)
  }

  func testAMachineWithoutDmaGivesNoDomain() {
    let host = host()
    host.board.withoutDma = [7]
    var driver = DeviceKernel(host, host.process(handles: 32))
    let slot = driver.slot(host.node(1))
    XCTAssertNotEqual(driver.call(TarwinCall.deviceSlotIommuDomain, [slot]).status, 0)
    XCTAssertEqual(driver.read(slot, 0).status, 0)
    driver.close(slot)
    host.settleAll()
    XCTAssertEqual(host.board.teardown, ["mask-7", "maps-7", "dma-7", "reset-7"])
    // A space built without DMA storage: the same.
    let plain = Host(slots: 4)
    XCTAssertTrue(plain.plug([function(1, group: 7)]))
    var other = DeviceKernel(plain, plain.process(handles: 32))
    let bare = other.slot(plain.node(1))
    XCTAssertNotEqual(other.call(TarwinCall.deviceSlotIommuDomain, [bare]).status, 0)
  }

  func testDriversMapAndCloseWhileSlotsComeAndGo() {
    let threads = 4
    let host = Host(slots: 8, threads: 8, mappings: 4, buffers: 32)
    XCTAssertTrue(host.plug((1...threads).map { function(UInt16($0), group: UInt64($0)) }))
    let nodes = (1...threads).map { host.node(UInt16($0)) }
    let runs = (0..<threads).map { index in
      Running { () -> Int in
        var driver = DeviceKernel(host, host.process(handles: 64), thread: index)
        let memory = driver.memory(bytes: 4 * 4096)
        var failures = 0
        for round in 0..<300 {
          let made = driver.devices.createSlot(root: driver.root, node: nodes[index], driver: driver.me)
          guard made.status == 0 else {
            // The group's last teardown may still be running elsewhere,
            // or its storage waiting for readers to leave.
            if made.status != status(22), made.status != status(30) { failures += 1 }
            continue
          }
          let domain = driver.call(TarwinCall.deviceSlotIommuDomain, [made.first])
          guard domain.status == 0 else {
            failures += 1
            continue
          }
          var names: [UInt64] = []
          for page in 0..<3 {
            let mapped = driver.map(domain.first, memory, offset: UInt64(page) * 4096, bytes: 4096)
            if mapped.status == 0 {
              names.append(mapped.first)
              if !host.board.reaches(group: UInt64(index + 1), mapped.second) { failures += 1 }
            } else if mapped.status != status(30) {
              failures += 1
            }
          }
          // Close in either order: buffers first, or the slot under them.
          if round % 2 == 0 { _ = driver.call(TarwinCall.handleClose, [made.first]) }
          for name in names { _ = driver.call(TarwinCall.handleClose, [name]) }
          if round % 2 == 1 { _ = driver.call(TarwinCall.handleClose, [made.first]) }
          _ = driver.call(TarwinCall.handleClose, [domain.first])
        }
        return failures
      }
    }
    for run in runs { XCTAssertEqual(run.result(), 0) }
    waitUntil {
      host.settleAll()
      host.devices.pointee.reclaim()
      return host.devices.pointee.pendingCount == 0 && host.devices.pointee.retiredCount == 0
    }
    XCTAssertTrue(host.board.translations.isEmpty)
    XCTAssertTrue(host.board.cached.isEmpty)
    XCTAssertTrue(host.board.pins.isEmpty)
    XCTAssertEqual(host.devices.pointee.slotCount, 0)
  }
}
