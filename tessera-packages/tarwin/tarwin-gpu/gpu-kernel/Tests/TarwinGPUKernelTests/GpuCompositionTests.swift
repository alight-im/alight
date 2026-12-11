import Foundation
import TarwinABI
import TarwinCallKernel
import TarwinDevice
import TarwinGPU
import TarwinGPUKernel
import TarwinSyscall
import XCTest

/// The cross-space lifecycle composition: not what doorbells, memory or
/// reservations do individually (their suites cover that), but what the
/// composition promises about their order when one client address space is
/// withdrawn.
final class GpuCompositionTests: XCTestCase {
  private func lifecycle(_ host: Host) -> KernelGpuLifecycle {
    KernelGpuLifecycle(
      fences: UnsafePointer(host.fences), memory: UnsafePointer(host.deviceMemory),
      doorbells: UnsafePointer(host.doorbells), addresses: UnsafePointer(host.addresses))
  }

  func testClientWithdrawalKeepsReservationsUntilEveryDeviceMappingIsGone() {
    let host = Host(slots: 4, processes: 8, addressGranule: 1 << 21)
    XCTAssertTrue(host.plug([gpuWithMemory(1, group: 7)]))
    host.board.designate(1)
    var driver = MemoryKernel(host, host.process(handles: 64))
    let slot = driver.base.slot(host.node(1))
    let ranges = driver.base.ranges(slot)
    let client = driver.base.client()

    XCTAssertEqual(driver.base.grant(ranges[0], client.name, 2 * registerPage), 0)
    let memory = driver.described(ranges[1], client.name, 0, registerPage)
    let mapped = driver.map(ranges[1], memory, client.name)
    XCTAssertEqual(mapped.status, 0)
    var addresses = AddressReservationCalls(
      Addresses(calls: host.context(driver.base.process, thread: 0), space: UnsafePointer(host.addresses)))
    let reserved = addresses.call(TarwinCall.deviceSlotReserveAddresses, [slot, client.name, 1 << 21])
    XCTAssertEqual(reserved.status, 0)
    XCTAssertEqual(host.doorbells.pointee.grantCount, 1)
    XCTAssertEqual(host.deviceMemory.pointee.mappingCount, 1)
    XCTAssertEqual(host.addresses.pointee.reservationCount, 1)

    // While either unmap is incomplete the composition answers false and,
    // crucially, does not release the address reservation early. The first
    // pass still retires what can be retired; retry is idempotent rather
    // than a fresh teardown of the same records.
    host.board.note {
      $0.doorbellUnmapsPending = true
      $0.memoryUnmapsPending = true
    }
    let machine = host.bootMachine
    XCTAssertFalse(lifecycle(host).withdrawClient(client: client.header, machine: machine))
    XCTAssertEqual(host.doorbells.pointee.grantCount, 1)
    XCTAssertEqual(host.deviceMemory.pointee.mappingCount, 1)
    XCTAssertEqual(host.addresses.pointee.reservationCount, 1)
    XCTAssertEqual(host.board.maps.count, 1)
    XCTAssertEqual(host.board.memoryMappings.count, 1)

    host.board.note { $0.doorbellUnmapsPending = false }
    XCTAssertFalse(lifecycle(host).withdrawClient(client: client.header, machine: machine))
    XCTAssertEqual(host.doorbells.pointee.grantCount, 0)
    XCTAssertEqual(host.board.maps, [])
    XCTAssertEqual(host.deviceMemory.pointee.mappingCount, 1)
    XCTAssertEqual(host.addresses.pointee.reservationCount, 1)

    host.board.note { $0.memoryUnmapsPending = false }
    XCTAssertTrue(lifecycle(host).withdrawClient(client: client.header, machine: machine))
    XCTAssertEqual(host.deviceMemory.pointee.mappingCount, 0)
    XCTAssertEqual(host.board.memoryMappings, [])
    XCTAssertEqual(host.addresses.pointee.reservationCount, 0)
    XCTAssertEqual(host.charged(client.header), 0)
    // A completed withdrawal is a no-op when repeated by process teardown.
    XCTAssertTrue(lifecycle(host).withdrawClient(client: client.header, machine: machine))
    XCTAssertEqual(host.addresses.pointee.reservationCount, 0)
  }

  func testGroupMappingTeardownHoldsThePlatformStepUntilGpuUnmapsComplete() {
    let host = Host(slots: 4, processes: 8, addressGranule: 1 << 21)
    XCTAssertTrue(host.plug([gpuWithMemory(1, group: 7)]))
    host.board.designate(1)
    var driver = MemoryKernel(host, host.process(handles: 64))
    let slot = driver.base.slot(host.node(1))
    let ranges = driver.base.ranges(slot)
    let client = driver.base.client()

    XCTAssertEqual(driver.base.grant(ranges[0], client.name, 2 * registerPage), 0)
    let memory = driver.described(ranges[1], client.name, 0, registerPage)
    XCTAssertEqual(driver.map(ranges[1], memory, client.name).status, 0)
    var addresses = AddressReservationCalls(
      Addresses(calls: host.context(driver.base.process, thread: 0), space: UnsafePointer(host.addresses)))
    XCTAssertEqual(
      addresses.call(TarwinCall.deviceSlotReserveAddresses, [slot, client.name, 1 << 21]).status, 0)
    XCTAssertEqual(host.doorbells.pointee.grantCount, 1)
    XCTAssertEqual(host.deviceMemory.pointee.mappingCount, 1)
    XCTAssertEqual(host.addresses.pointee.reservationCount, 1)

    host.board.note {
      $0.doorbellUnmapsPending = true
      $0.memoryUnmapsPending = true
    }
    let machine = host.bootMachine
    XCTAssertEqual(machine.completionThread(group: 7, register: true), 0)
    XCTAssertEqual(host.completionGroup(thread: 0), 7)
    var teardown = machine.teardown()
    XCTAssertTrue(teardown.maskInterrupts(group: 7))
    XCTAssertNil(host.completionGroup(thread: 0),
      "fence revocation is followed by completion-worker retirement in the same step")
    XCTAssertEqual(host.board.teardown, ["mask-7"])

    XCTAssertFalse(teardown.revokeMaps(group: 7))
    // The platform's own map-revocation step is not even attempted while a
    // GPU mapping is uncertain. The group's address reservation is immediate
    // lease-owned state and is already gone, but both mapping records remain
    // pending exactly once for the retry.
    XCTAssertEqual(host.board.teardown, ["mask-7"])
    XCTAssertEqual(host.doorbells.pointee.grantCount, 1)
    XCTAssertEqual(host.deviceMemory.pointee.mappingCount, 1)
    XCTAssertEqual(host.addresses.pointee.reservationCount, 0)
    XCTAssertEqual(host.board.maps.count, 1)
    XCTAssertEqual(host.board.memoryMappings.count, 1)

    host.board.note { $0.doorbellUnmapsPending = false }
    XCTAssertFalse(teardown.revokeMaps(group: 7))
    XCTAssertEqual(host.board.teardown, ["mask-7"])
    XCTAssertEqual(host.doorbells.pointee.grantCount, 0)
    XCTAssertEqual(host.deviceMemory.pointee.mappingCount, 1)

    host.board.note { $0.memoryUnmapsPending = false }
    XCTAssertTrue(teardown.revokeMaps(group: 7))
    // Only the completed pass reaches the wrapped platform teardown; the
    // incomplete retries above did not unmap the same record twice.
    XCTAssertEqual(host.board.teardown, ["mask-7", "maps-7"])
    XCTAssertEqual(host.deviceMemory.pointee.mappingCount, 0)
    XCTAssertEqual(host.board.maps, [])
    XCTAssertEqual(host.board.memoryMappings, [])
    XCTAssertEqual(host.charged(client.header), 0)
  }
}
