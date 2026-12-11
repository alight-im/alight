import Foundation
import TarwinABI
import TarwinCallKernel
import TarwinDevice
import TarwinDeviceKernel
import TarwinGPU
import TarwinGPUKernel
import TarwinKernelCalls
import TarwinObject
import TarwinObjectCalls
import TarwinSyscall
import XCTest

typealias DeviceMemory = KernelGpuMemoryContext<Host.Machine>

/// A GPU with device-local memory: a register aperture of four pages and a
/// memory aperture (a resizable BAR) of `pages` pages.
func gpuWithMemory(_ id: UInt16, group: UInt64, pages: UInt64 = 64) -> HardwareDevice {
  let base = 0x40_0000_0000 + UInt64(id) * 0x1_0000_0000
  return function(
    id, group: group,
    mmio: [
      MmioAperture(range: DeviceRange(base: base, length: 4 * registerPage), frameBuffer: false),
      MmioAperture(
        range: DeviceRange(base: base + 0x1000_0000, length: pages * registerPage),
        frameBuffer: true),
    ])
}

extension Board {
  var memoryMappings: [BoardMemoryMap] { note { Array($0.memoryMaps.values) } }
}

extension Host {
  /// The GPU memory in a process's footprint, from the kernel's ledger.
  func charged(_ process: UnsafePointer<ObjectHeader>) -> UInt64 {
    footprints.pointee.gpuBytes(of: process)
  }
}

/// One driver thread's view of the kernel: the device memory operations
/// over the kernel context, beside the device and handle calls.
struct MemoryKernel {
  var base: DoorbellKernel
  var memory: DeviceMemoryCalls<DeviceMemory>
  var host: Host { base.host }

  init(_ host: Host, _ process: UnsafeMutablePointer<ProcessCallState>) {
    base = DoorbellKernel(host, process)
    memory = DeviceMemoryCalls(
      DeviceMemory(
        calls: host.context(process, thread: 0), space: UnsafePointer(host.deviceMemory)))
  }
  mutating func describe(_ range: UInt64, _ client: UInt64, _ offset: UInt64, _ bytes: UInt64)
    -> CallResult
  {
    memory.call(TarwinCall.mmioRangeDescribeMemory, [range, client, offset, bytes])
  }
  /// Describe and expect success; the memory's name.
  mutating func described(
    _ range: UInt64, _ client: UInt64, _ offset: UInt64, _ bytes: UInt64,
    file: StaticString = #filePath, line: UInt = #line
  ) -> UInt64 {
    let made = describe(range, client, offset, bytes)
    XCTAssertEqual(made.status, 0, file: file, line: line)
    return made.first
  }
  mutating func map(_ range: UInt64, _ name: UInt64, _ client: UInt64, writable: Bool = true)
    -> CallResult
  {
    memory.call(TarwinCall.mmioRangeMapMemory, [range, name, client, writable ? 1 : 0])
  }
  mutating func unmap(_ range: UInt64, _ mapping: UInt64) -> UInt64 {
    memory.call(TarwinCall.mmioRangeUnmapMemory, [range, mapping]).status
  }
  mutating func release(_ range: UInt64, _ name: UInt64) -> UInt64 {
    memory.call(TarwinCall.mmioRangeReleaseMemory, [range, name]).status
  }
}

/// Device-local memory over the kernel's call context, device slots and
/// device memory space (Tarwin §22.1 rules 1 and 2).
final class DeviceMemorySpaceTests: XCTestCase {
  private func rig(slots: Int = 4, records: Int = 16, processes: Int = 8) -> (
    Host, MemoryKernel, slot: UInt64, ranges: [UInt64]
  ) {
    let host = Host(slots: slots, processes: processes, deviceMemory: records)
    XCTAssertTrue(host.plug([gpuWithMemory(1, group: 7), gpuWithMemory(2, group: 8)]))
    var driver = MemoryKernel(host, host.process(handles: 64))
    let slot = driver.base.slot(host.node(1))
    let ranges = driver.base.ranges(slot)
    XCTAssertEqual(ranges.count, 2)
    return (host, driver, slot, ranges)
  }

  func testDescribedMemoryIsChargedToTheClientAndMappedIntoIt() {
    var (host, driver, _, ranges) = rig()
    let client = driver.base.client()
    let name = driver.described(ranges[1], client.name, 4 * registerPage, 8 * registerPage)
    XCTAssertEqual(host.charged(client.header), 8 * registerPage)
    XCTAssertEqual(host.deviceMemory.pointee.memoryCount, 1)
    XCTAssertEqual(host.board.memoryMappings, [])

    let mapped = driver.map(ranges[1], name, client.name)
    XCTAssertEqual(mapped.status, 0)
    let maps = host.board.memoryMappings
    XCTAssertEqual(maps.count, 1)
    // The client has those bytes of the device's own aperture, at the
    // address the call answered.
    let aperture = gpuWithMemory(1, group: 7).mmio[1].range
    XCTAssertEqual(maps.first?.mapping.physical, aperture.base + 4 * registerPage)
    XCTAssertEqual(maps.first?.mapping.bytes, 8 * registerPage)
    XCTAssertEqual(maps.first?.mapping.process, client.koid)
    XCTAssertEqual(maps.first?.mapping.group, 7)
    XCTAssertEqual(maps.first?.mapping.writable, true)
    XCTAssertEqual(maps.first?.address, mapped.first)
    XCTAssertEqual(host.deviceMemory.pointee.mappingCount, 1)
    // Mapping charges nothing more.
    XCTAssertEqual(host.charged(client.header), 8 * registerPage)
  }

  func testAReadOnlyMappingIsAskedOfTheAddressSpace() {
    var (host, driver, _, ranges) = rig()
    let client = driver.base.client()
    let name = driver.described(ranges[1], client.name, 0, registerPage)
    XCTAssertEqual(driver.map(ranges[1], name, client.name, writable: false).status, 0)
    XCTAssertEqual(host.board.memoryMappings.first?.mapping.writable, false)
  }

  func testUnmappingAndReleasingEndTheMappingAndTheCharge() {
    var (host, driver, _, ranges) = rig()
    let client = driver.base.client()
    let name = driver.described(ranges[1], client.name, 0, 2 * registerPage)
    let mapped = driver.map(ranges[1], name, client.name)
    // Mapped memory is not released under its client.
    XCTAssertEqual(driver.release(ranges[1], name), status(22))
    XCTAssertEqual(host.charged(client.header), 2 * registerPage)
    XCTAssertEqual(driver.unmap(ranges[1], mapped.second), 0)
    XCTAssertEqual(host.board.memoryMappings, [])
    XCTAssertEqual(driver.unmap(ranges[1], mapped.second), status(1))
    XCTAssertEqual(driver.release(ranges[1], name), 0)
    XCTAssertEqual(host.charged(client.header), 0)
    XCTAssertEqual(host.deviceMemory.pointee.memoryCount, 0)
    // The name is dead, also once its record serves other memory.
    XCTAssertEqual(driver.release(ranges[1], name), status(1))
    let again = driver.described(ranges[1], client.name, 0, 2 * registerPage)
    XCTAssertNotEqual(again, name)
    XCTAssertEqual(driver.map(ranges[1], name, client.name).status, status(1))
    XCTAssertEqual(driver.map(ranges[1], again, client.name).status, 0)
  }

  func testAByteOfDeviceMemoryIsDescribedOnce() {
    var (host, driver, _, ranges) = rig()
    let first = driver.base.client()
    let second = driver.base.client()
    let page = registerPage
    let name = driver.described(ranges[1], first.name, 8 * page, 8 * page)
    for (offset, bytes) in [(8, 8), (0, 9), (15, 1), (15, 4), (10, 2), (0, 64)] as [(UInt64, UInt64)] {
      XCTAssertEqual(
        driver.describe(ranges[1], second.name, offset * page, bytes * page).status, status(22),
        "\(offset)+\(bytes)")
    }
    XCTAssertEqual(host.charged(second.header), 0)
    // Its neighbours on both sides are free.
    _ = driver.described(ranges[1], second.name, 0, 8 * page)
    _ = driver.described(ranges[1], second.name, 16 * page, 48 * page)
    XCTAssertEqual(host.charged(second.header), 56 * page)
    XCTAssertEqual(driver.release(ranges[1], name), 0)
    _ = driver.described(ranges[1], second.name, 8 * page, 8 * page)
    XCTAssertEqual(host.charged(second.header), 64 * page)
    XCTAssertEqual(host.charged(first.header), 0)
  }

  func testManyMemoriesDescribedInAnyOrderNeverOverlap() {
    let pages: UInt64 = 512
    let host = Host(slots: 4, processes: 8, deviceMemory: Int(pages) + 8)
    XCTAssertTrue(host.plug([gpuWithMemory(1, group: 7, pages: pages)]))
    var driver = MemoryKernel(host, host.process(handles: 64))
    let range = driver.base.ranges(driver.base.slot(host.node(1)))[1]
    let client = driver.base.client()
    // A fixed scatter of the pages: 211 is coprime to 512.
    var names: [UInt64: UInt64] = [:]
    for step in 0..<pages {
      let page = step * 211 % pages
      names[page] = driver.described(range, client.name, page * registerPage, registerPage)
    }
    XCTAssertEqual(host.deviceMemory.pointee.memoryCount, Int(pages))
    for page in stride(from: 0, to: pages, by: 7) {
      XCTAssertEqual(
        driver.describe(range, client.name, page * registerPage, registerPage).status, status(22))
    }
    // Every other page is released; exactly those can be described again.
    for page in stride(from: 0, to: pages, by: 2) {
      XCTAssertEqual(driver.release(range, names[page]!), 0)
    }
    for page in 0..<pages {
      XCTAssertEqual(
        driver.describe(range, client.name, page * registerPage, registerPage).status,
        page % 2 == 0 ? 0 : status(22), "page \(page)")
    }
    XCTAssertEqual(host.charged(client.header), pages * registerPage)
  }

  func testOnlyWholePagesOfAMemoryApertureAreDescribed() {
    var (host, driver, _, ranges) = rig()
    let client = driver.base.client()
    let page = registerPage
    // Registers are not device-local memory.
    XCTAssertEqual(driver.describe(ranges[0], client.name, 0, page).status, status(4))
    XCTAssertEqual(driver.describe(ranges[1], client.name, 0, 0).status, status(1))
    XCTAssertEqual(driver.describe(ranges[1], client.name, 8, page).status, status(1))
    XCTAssertEqual(driver.describe(ranges[1], client.name, 0, page + 8).status, status(1))
    XCTAssertEqual(driver.describe(ranges[1], client.name, 64 * page, page).status, status(1))
    XCTAssertEqual(driver.describe(ranges[1], client.name, 63 * page, 2 * page).status, status(1))
    XCTAssertEqual(
      driver.describe(ranges[1], client.name, page, UInt64.max - page + 1).status, status(1))
    XCTAssertEqual(host.deviceMemory.pointee.memoryCount, 0)
    XCTAssertEqual(host.charged(client.header), 0)
    XCTAssertEqual(driver.describe(ranges[1], client.name, 63 * page, page).status, 0)
  }

  func testTheNamesAreCheckedForTypeBeforeRights() {
    var (host, driver, slot, ranges) = rig()
    let client = driver.base.client()
    let page = registerPage
    XCTAssertEqual(driver.describe(0xdead_0000, client.name, 0, page).status, status(2))
    XCTAssertEqual(driver.describe(ranges[1], 0xdead_0000, 0, page).status, status(2))
    XCTAssertEqual(driver.describe(slot, client.name, 0, page).status, status(3))
    XCTAssertEqual(driver.describe(ranges[1], slot, 0, page).status, status(3))
    var header: UnsafePointer<ObjectHeader>? = nil
    _ = driver.base.devices.calls.withObject(named: ranges[1], need: 0) { header = $0 }
    let weak = driver.base.install(header!, rights: TarwinRights.map)
    XCTAssertEqual(driver.describe(weak, client.name, 0, page).status, status(4))
    XCTAssertEqual(host.charged(client.header), 0)
    // The process handle only names the client: it carries neither Manage
    // nor Inspect, and neither is asked of it.
    let name = driver.described(ranges[1], client.name, 0, page)
    XCTAssertEqual(driver.map(weak, name, client.name).status, status(4))
    XCTAssertEqual(driver.map(ranges[1], name, slot).status, status(3))
    XCTAssertEqual(driver.release(weak, name), status(4))
    XCTAssertEqual(driver.map(ranges[1], name, client.name).status, 0)
  }

  func testAFootprintLimitRefusesTheMemoryAndLeavesNothing() {
    var (host, driver, _, ranges) = rig()
    let client = driver.base.client()
    // The memory package's term leaves the client's job room for exactly
    // four pages: the driver and client processes' fixed backing and member
    // slots consume the same ceiling (Tarwin §13.13), so what the term may
    // not name is the room they take beside it.
    let fixed = fixedJobCharge(handles: 64) + fixedJobCharge(handles: 4)
    XCTAssertTrue(
      host.setMemoryBytes(of: client.header, to: .max - 4 * registerPage - fixed))
    _ = driver.described(ranges[1], client.name, 0, 3 * registerPage)
    XCTAssertEqual(
      driver.describe(ranges[1], client.name, 8 * registerPage, 2 * registerPage).status,
      status(30))
    XCTAssertEqual(host.charged(client.header), 3 * registerPage)
    XCTAssertEqual(host.deviceMemory.pointee.memoryCount, 1)
    // The refused span was not kept: it is described once it fits.
    _ = driver.described(ranges[1], client.name, 8 * registerPage, registerPage)
    host.board.note { $0.memoryChargeRefusal = .clientExiting }
    XCTAssertEqual(
      driver.describe(ranges[1], client.name, 16 * registerPage, registerPage).status, status(1))
    XCTAssertEqual(host.deviceMemory.pointee.memoryCount, 2)
  }

  func testARefusedMappingLeavesNoMapping() {
    var (host, driver, _, ranges) = rig()
    let client = driver.base.client()
    let name = driver.described(ranges[1], client.name, 0, registerPage)
    for (refusal, code) in [(.outOfMemory, 30), (.unsupported, 10), (.clientExiting, 1)]
      as [(DeviceMemoryMapOutcome, UInt32)]
    {
      host.board.note { $0.memoryMapRefusal = refusal }
      XCTAssertEqual(driver.map(ranges[1], name, client.name).status, status(code))
    }
    XCTAssertEqual(host.deviceMemory.pointee.mappingCount, 0)
    host.board.note { $0.memoryMapRefusal = nil }
    // Nothing of the refusals holds the memory.
    XCTAssertEqual(driver.release(ranges[1], name), 0)
  }

  func testAFullPoolRefusesAndServesAgainAfterARelease() {
    var (host, driver, _, ranges) = rig(records: 3)
    let client = driver.base.client()
    let first = driver.described(ranges[1], client.name, 0, registerPage)
    let second = driver.described(ranges[1], client.name, registerPage, registerPage)
    XCTAssertEqual(driver.map(ranges[1], first, client.name).status, 0)
    XCTAssertEqual(driver.map(ranges[1], second, client.name).status, status(30))
    XCTAssertEqual(
      driver.describe(ranges[1], client.name, 2 * registerPage, registerPage).status, status(30))
    XCTAssertEqual(host.charged(client.header), 2 * registerPage)
    XCTAssertEqual(driver.release(ranges[1], second), 0)
    _ = driver.described(ranges[1], client.name, 2 * registerPage, registerPage)
  }

  func testMemoryIsSharedIntoAnotherProcessWithoutASecondCharge() {
    var (host, driver, _, ranges) = rig()
    let owner = driver.base.client()
    let viewer = driver.base.client()
    let name = driver.described(ranges[1], owner.name, 0, 4 * registerPage)
    XCTAssertEqual(driver.map(ranges[1], name, owner.name).status, 0)
    XCTAssertEqual(driver.map(ranges[1], name, viewer.name, writable: false).status, 0)
    XCTAssertEqual(Set(host.board.memoryMappings.map(\.mapping.process)), [owner.koid, viewer.koid])
    XCTAssertEqual(host.charged(owner.header), 4 * registerPage)
    XCTAssertEqual(host.charged(viewer.header), 0)
  }

  func testTheMemoryIsRevokedWithTheDriversSlot() {
    var (host, driver, slot, ranges) = rig()
    let other = driver.base.slot(host.node(2))
    let otherRanges = driver.base.ranges(other)
    let client = driver.base.client()
    let name = driver.described(ranges[1], client.name, 0, 2 * registerPage)
    _ = driver.described(ranges[1], client.name, 4 * registerPage, registerPage)
    let kept = driver.described(otherRanges[1], client.name, 0, 8 * registerPage)
    XCTAssertEqual(driver.map(ranges[1], name, client.name).status, 0)
    XCTAssertEqual(driver.map(otherRanges[1], kept, client.name).status, 0)
    driver.base.close(slot)
    host.settleAll()
    // Only the other slot's memory is still mapped and charged, and the
    // revoked slot's was unmapped before the group's mappings were reported
    // revoked.
    XCTAssertEqual(host.board.memoryMappings.map(\.mapping.group), [8])
    XCTAssertEqual(host.charged(client.header), 8 * registerPage)
    XCTAssertEqual(host.deviceMemory.pointee.memoryCount, 1)
    XCTAssertEqual(host.deviceMemory.pointee.mappingCount, 1)
    XCTAssertTrue(host.board.note { $0.teardown.contains("maps-7") })
    // The revoked slot's range describes and maps nothing more.
    XCTAssertEqual(driver.describe(ranges[1], client.name, 0, registerPage).status, status(70))
    XCTAssertEqual(driver.map(ranges[1], name, client.name).status, status(70))
    XCTAssertEqual(driver.release(ranges[1], name), status(70))
    XCTAssertEqual(driver.map(otherRanges[1], kept, client.name).status, 0)
  }

  func testSurpriseRemovalRevokesTheDevicesMemory() {
    var (host, driver, _, ranges) = rig()
    let client = driver.base.client()
    let name = driver.described(ranges[1], client.name, 0, registerPage)
    XCTAssertEqual(driver.map(ranges[1], name, client.name).status, 0)
    XCTAssertTrue(host.plug([gpuWithMemory(2, group: 8)], reason: .surprise))
    XCTAssertEqual(host.board.memoryMappings, [])
    XCTAssertEqual(host.charged(client.header), 0)
    XCTAssertEqual(driver.map(ranges[1], name, client.name).status, status(70))
  }

  func testTheSlotIsNotTornDownWhileItsMemoryIsStillMapped() {
    var (host, driver, slot, ranges) = rig()
    let client = driver.base.client()
    let name = driver.described(ranges[1], client.name, 0, registerPage)
    XCTAssertEqual(driver.map(ranges[1], name, client.name).status, 0)
    host.board.note { $0.memoryUnmapsPending = true }
    driver.base.close(slot)
    host.settleAll()
    // The unmapping has not reached every CPU: the teardown stops before
    // the group's mappings count as revoked, and the device is not reset.
    XCTAssertEqual(host.board.memoryMappings.count, 1)
    XCTAssertEqual(host.charged(client.header), registerPage)
    XCTAssertFalse(host.board.note { $0.teardown.contains("maps-7") })
    XCTAssertFalse(host.board.note { $0.teardown.contains("reset-7") })
    host.board.note { $0.memoryUnmapsPending = false }
    host.settleAll()
    XCTAssertEqual(host.board.memoryMappings, [])
    XCTAssertEqual(host.charged(client.header), 0)
    XCTAssertEqual(host.deviceMemory.pointee.memoryCount, 0)
    XCTAssertTrue(host.board.note { $0.teardown.contains("reset-7") })
  }

  func testASlotGrantedAgainDescribesItsMemoryAfresh() {
    var (host, driver, slot, ranges) = rig()
    let client = driver.base.client()
    let name = driver.described(ranges[1], client.name, 0, registerPage)
    driver.base.close(slot)
    host.settleAll()
    let fresh = driver.base.ranges(driver.base.slot(host.node(1)))
    // The old lease's memory is gone: its name maps nothing under the new
    // lease, and its bytes are free.
    XCTAssertEqual(driver.map(fresh[1], name, client.name).status, status(1))
    let again = driver.described(fresh[1], client.name, 0, registerPage)
    XCTAssertEqual(driver.map(fresh[1], again, client.name).status, 0)
    XCTAssertEqual(host.charged(client.header), registerPage)
  }

  func testARangeServesOnlyTheProcessThatHoldsItsSlot() {
    var (host, driver, _, ranges) = rig()
    let client = driver.base.client()
    let name = driver.described(ranges[1], client.name, 0, registerPage)
    var header: UnsafePointer<ObjectHeader>? = nil
    _ = driver.base.devices.calls.withObject(named: ranges[1], need: 0) { header = $0 }
    var thief = MemoryKernel(host, host.process(handles: 16))
    let stolen = thief.base.install(header!, rights: TarwinRights.map | TarwinRights.manage)
    let target = thief.base.install(client.header, rights: TarwinRights.transfer)
    XCTAssertEqual(thief.describe(stolen, target, 4 * registerPage, registerPage).status, status(4))
    XCTAssertEqual(thief.map(stolen, name, target).status, status(4))
    XCTAssertEqual(thief.release(stolen, name), status(4))
    XCTAssertEqual(host.board.memoryMappings, [])
    XCTAssertEqual(host.charged(client.header), registerPage)
  }

  func testAMemoryNameServesOnlyItsOwnRange() {
    var (host, driver, _, ranges) = rig()
    let otherRanges = driver.base.ranges(driver.base.slot(host.node(2)))
    let client = driver.base.client()
    let name = driver.described(ranges[1], client.name, 0, registerPage)
    let mapped = driver.map(ranges[1], name, client.name)
    XCTAssertEqual(driver.map(otherRanges[1], name, client.name).status, status(1))
    XCTAssertEqual(driver.unmap(otherRanges[1], mapped.second), status(1))
    XCTAssertEqual(driver.release(otherRanges[1], name), status(1))
    // A mapping's name is not a memory's, nor a memory's a mapping's.
    XCTAssertEqual(driver.release(ranges[1], mapped.second), status(1))
    XCTAssertEqual(driver.unmap(ranges[1], name), status(1))
    XCTAssertEqual(host.board.memoryMappings.count, 1)
  }

  func testAnExitingClientLosesItsMappingsAndItsCharges() {
    var (host, driver, _, ranges) = rig()
    let owner = driver.base.client()
    let viewer = driver.base.client()
    let name = driver.described(ranges[1], owner.name, 0, 2 * registerPage)
    let other = driver.described(ranges[1], viewer.name, 4 * registerPage, registerPage)
    XCTAssertEqual(driver.map(ranges[1], name, owner.name).status, 0)
    XCTAssertEqual(driver.map(ranges[1], name, viewer.name).status, 0)
    XCTAssertEqual(driver.map(ranges[1], other, viewer.name).status, 0)
    XCTAssertTrue(
      host.deviceMemory.pointee.withdraw(client: owner.header, machine: host.bootMachine))
    // The viewer keeps what it has; the owner has nothing and pays nothing.
    XCTAssertEqual(host.board.memoryMappings.map(\.mapping.process), [viewer.koid, viewer.koid])
    XCTAssertEqual(host.charged(owner.header), 0)
    XCTAssertEqual(host.charged(viewer.header), registerPage)
    // The memory is still the driver's to release, and until then its bytes
    // are not described again and it takes no new mapping.
    XCTAssertEqual(driver.map(ranges[1], name, viewer.name).status, status(1))
    XCTAssertEqual(driver.describe(ranges[1], viewer.name, 0, registerPage).status, status(22))
    XCTAssertEqual(driver.release(ranges[1], name), status(22))
    XCTAssertTrue(
      host.deviceMemory.pointee.withdraw(client: viewer.header, machine: host.bootMachine))
    XCTAssertEqual(host.board.memoryMappings, [])
    XCTAssertEqual(driver.release(ranges[1], name), 0)
    XCTAssertEqual(driver.release(ranges[1], other), 0)
    XCTAssertEqual(host.deviceMemory.pointee.memoryCount, 0)
    XCTAssertEqual(host.charged(viewer.header), 0)
  }

  func testWithdrawingAClientKeepsWhatCannotBeUnmappedYet() {
    var (host, driver, _, ranges) = rig()
    let client = driver.base.client()
    let name = driver.described(ranges[1], client.name, 0, registerPage)
    let mapped = driver.map(ranges[1], name, client.name)
    host.board.note { $0.memoryUnmapsPending = true }
    XCTAssertFalse(
      host.deviceMemory.pointee.withdraw(client: client.header, machine: host.bootMachine))
    XCTAssertEqual(host.deviceMemory.pointee.mappingCount, 1)
    XCTAssertEqual(driver.unmap(ranges[1], mapped.second), status(22))
    host.board.note { $0.memoryUnmapsPending = false }
    XCTAssertTrue(
      host.deviceMemory.pointee.withdraw(client: client.header, machine: host.bootMachine))
    XCTAssertEqual(host.board.memoryMappings, [])
    XCTAssertEqual(host.deviceMemory.pointee.mappingCount, 0)
  }
}
