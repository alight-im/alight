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

typealias Addresses = KernelGpuAddressContext<Host.Machine>

/// One driver thread's view of the kernel: the address-placement calls over
/// the kernel context, beside the device and handle calls.
struct AddressKernel {
  var base: DoorbellKernel
  var addresses: AddressReservationCalls<Addresses>
  var host: Host { base.host }

  init(_ host: Host, _ process: UnsafeMutablePointer<ProcessCallState>) {
    base = DoorbellKernel(host, process)
    addresses = AddressReservationCalls(
      Addresses(calls: host.context(process, thread: 0), space: UnsafePointer(host.addresses)))
  }
  mutating func reserve(_ slot: UInt64, _ client: UInt64, _ bytes: UInt64) -> CallResult {
    addresses.call(TarwinCall.deviceSlotReserveAddresses, [slot, client, bytes])
  }
  /// Reserve and expect success; the base.
  mutating func reserved(
    _ slot: UInt64, _ client: UInt64, _ bytes: UInt64, file: StaticString = #filePath,
    line: UInt = #line
  ) -> UInt64 {
    let made = reserve(slot, client, bytes)
    XCTAssertEqual(made.status, 0, file: file, line: line)
    return made.first
  }
  mutating func release(_ slot: UInt64, _ client: UInt64, _ base: UInt64) -> UInt64 {
    addresses.call(TarwinCall.deviceSlotReleaseAddresses, [slot, client, base]).status
  }
  /// A client process, the driver's handle to it (which carries no right
  /// the calls could ask for) and its call state.
  mutating func client() -> (name: UInt64, state: UnsafeMutablePointer<ProcessCallState>) {
    let made = host.process(handles: 4)
    return (base.install(made.pointee.header, rights: TarwinRights.transfer), made)
  }
}

/// `DeviceSlot.reserveAddresses` and `DeviceSlot.releaseAddresses` over the
/// kernel's call context, device slots and reservation space (Tarwin §13.9,
/// §22.1 rule 3, Appendix A.2; decision GP-064).
final class AddressReservationSpaceTests: XCTestCase {
  private let granule: UInt64 = 1 << 21

  private func rig(
    tables: Int = 4, perProcess: Int = 8, grants: Int = 16, processes: Int = 12
  ) -> (Host, AddressKernel, slots: [UInt64]) {
    let host = Host(
      slots: 4, processes: processes, addressTables: tables, addressesPerProcess: perProcess,
      addressGrants: grants, addressGranule: granule)
    XCTAssertTrue(host.plug([gpu(1, group: 7), gpu(2, group: 8)]))
    var driver = AddressKernel(host, host.process(handles: 64))
    let slots = [driver.base.slot(host.node(1)), driver.base.slot(host.node(2))]
    return (host, driver, slots)
  }

  private func exit(_ host: Host, _ process: UnsafeMutablePointer<ProcessCallState>) {
    XCTAssertTrue(
      host.tasks.pointee.terminate(
        process, cause: TaskExit(.killed, code: 0), machine: host.bootMachine))
  }

  func testAReservationLiesInTheGpuRegionOnTheKernelsGranule() {
    var (host, driver, slots) = rig()
    let client = driver.client()
    let bytes = 3 * granule
    let base = driver.reserved(slots[0], client.name, bytes)
    XCTAssertEqual(base % granule, 0)
    XCTAssertTrue(gpuAddressReservationRegion.contains(base))
    XCTAssertTrue(gpuAddressReservationRegion.contains(base + bytes - 1))
    XCTAssertEqual(host.addresses.pointee.reservationCount, 1)
  }

  func testAddressSpacesOfOneProcessNeverOverlapWhicheverDriverMadeThem() {
    var (host, driver, slots) = rig(perProcess: 8)
    let client = driver.client()
    var ranges: [Range<UInt64>] = []
    for round in 0..<8 {
      let bytes = UInt64(round + 1) * granule
      let base = driver.reserved(slots[round % 2], client.name, bytes)
      ranges.append(base..<base + bytes)
    }
    for (at, range) in ranges.enumerated() {
      for other in ranges[(at + 1)...] { XCTAssertFalse(range.overlaps(other)) }
    }
    XCTAssertEqual(host.addresses.pointee.reservationCount, 8)
    // A process holds no more address spaces than the kernel has records
    // for; one given back makes room.
    XCTAssertEqual(driver.reserve(slots[0], client.name, granule).status, status(30))
    XCTAssertEqual(driver.release(slots[0], client.name, ranges[0].lowerBound), 0)
    let again = driver.reserved(slots[0], client.name, granule)
    for range in ranges[1...] { XCTAssertFalse(range.contains(again)) }
  }

  func testThePositionIsTheKernelsDrawNotAFunctionOfTheRequest() {
    // The same requests on two kernels whose generators differ land in
    // different places; on kernels whose generators agree, in the same.
    func bases(seed: UInt64) -> [UInt64] {
      var (host, driver, slots) = rig()
      host.board.note { $0.addressSeed = seed }
      let client = driver.client()
      return (0..<4).map { _ in driver.reserved(slots[0], client.name, granule) }
    }
    XCTAssertEqual(bases(seed: 11), bases(seed: 11))
    XCTAssertNotEqual(bases(seed: 11), bases(seed: 12))
    // And two clients asked the same thing are placed apart from each other.
    var (_, driver, slots) = rig()
    let first = driver.client()
    let second = driver.client()
    XCTAssertNotEqual(
      driver.reserved(slots[0], first.name, granule),
      driver.reserved(slots[0], second.name, granule))
  }

  func testTheDrawSpreadsOverTheRegion() {
    // 64 draws for fresh clients are 64 distinct bases, spread over more
    // than a quarter of the region.
    var (_, driver, slots) = rig(tables: 2, processes: 80)
    var seen = Set<UInt64>()
    for _ in 0..<64 {
      let client = driver.client()
      let base = driver.reserved(slots[0], client.name, granule)
      seen.insert(base)
      XCTAssertEqual(driver.release(slots[0], client.name, base), 0)
      driver.base.close(client.name)
    }
    XCTAssertEqual(seen.count, 64)
    let region = gpuAddressReservationRegion
    XCTAssertGreaterThan(
      (seen.max() ?? 0) - (seen.min() ?? 0), (region.upperBound - region.lowerBound) / 4)
  }

  func testASizeThatCannotBePlacedIsRefused() {
    var (host, driver, slots) = rig()
    let client = driver.client()
    XCTAssertEqual(driver.reserve(slots[0], client.name, 0).status, status(1))
    XCTAssertEqual(driver.reserve(slots[0], client.name, granule + 4096).status, status(1))
    // The whole region leaves no room for the draw.
    let all = gpuAddressReservationRegion.upperBound - gpuAddressReservationRegion.lowerBound
    XCTAssertEqual(driver.reserve(slots[0], client.name, all).status, status(1))
    XCTAssertEqual(host.addresses.pointee.reservationCount, 0)
    // A refusal held nothing of the client.
    _ = driver.reserved(slots[0], client.name, granule)
  }

  func testWithoutARandomWordNothingIsPlaced() {
    var (host, driver, slots) = rig()
    let client = driver.client()
    host.board.note { $0.addressWordsDry = true }
    XCTAssertEqual(driver.reserve(slots[0], client.name, granule).status, status(22))
    XCTAssertEqual(host.addresses.pointee.reservationCount, 0)
    host.board.note { $0.addressWordsDry = false }
    _ = driver.reserved(slots[0], client.name, granule)
  }

  func testTheNamesAreCheckedForTypeAndRights() {
    var (_, driver, slots) = rig()
    let client = driver.client()
    XCTAssertEqual(driver.reserve(slots[0], slots[0], granule).status, status(3))
    XCTAssertEqual(driver.reserve(client.name, client.name, granule).status, status(3))
    XCTAssertEqual(driver.reserve(0x7777, client.name, granule).status, status(2))
    // A slot handle without MANAGE places nothing.
    var header: UnsafePointer<ObjectHeader>? = nil
    _ = driver.base.devices.calls.withObject(named: slots[0], need: 0) { header = $0 }
    let weak = driver.base.install(header!, rights: TarwinRights.transfer)
    XCTAssertEqual(driver.reserve(weak, client.name, granule).status, status(4))
  }

  func testOnlyTheProcessHoldingTheSlotPlacesAndEndsItsAddressSpaces() {
    var (host, driver, slots) = rig()
    let client = driver.client()
    let base = driver.reserved(slots[0], client.name, granule)
    var header: UnsafePointer<ObjectHeader>? = nil
    _ = driver.base.devices.calls.withObject(named: slots[0], need: 0) { header = $0 }
    var thief = AddressKernel(host, host.process(handles: 16))
    let stolen = thief.base.install(header!, rights: TarwinRights.manage)
    let target = thief.base.install(client.state.pointee.header, rights: TarwinRights.transfer)
    XCTAssertEqual(thief.reserve(stolen, target, granule).status, status(4))
    XCTAssertEqual(thief.release(stolen, target, base), status(4))
    XCTAssertEqual(host.addresses.pointee.reservationCount, 1)
  }

  func testAReservationIsEndedOnlyThroughTheDeviceThatMadeIt() {
    var (host, driver, slots) = rig()
    let client = driver.client()
    let other = driver.client()
    let base = driver.reserved(slots[0], client.name, 2 * granule)
    // Not through another device's slot, not for another client, not by an
    // address inside it.
    XCTAssertEqual(driver.release(slots[1], client.name, base), status(1))
    XCTAssertEqual(driver.release(slots[0], other.name, base), status(1))
    XCTAssertEqual(driver.release(slots[0], client.name, base + granule), status(1))
    XCTAssertEqual(host.addresses.pointee.reservationCount, 1)
    XCTAssertEqual(driver.release(slots[0], client.name, base), 0)
    XCTAssertEqual(driver.release(slots[0], client.name, base), status(1))
    XCTAssertEqual(host.addresses.pointee.reservationCount, 0)
  }

  func testAFullPoolRefusesAndServesAgainAfterARelease() {
    var (_, driver, slots) = rig(tables: 2, perProcess: 4, grants: 3)
    let first = driver.client()
    let second = driver.client()
    let third = driver.client()
    let base = driver.reserved(slots[0], first.name, granule)
    _ = driver.reserved(slots[0], second.name, granule)
    // Two processes hold tables: a third has none to take.
    XCTAssertEqual(driver.reserve(slots[0], third.name, granule).status, status(30))
    _ = driver.reserved(slots[0], second.name, granule)
    // Every grant record is in use.
    XCTAssertEqual(driver.reserve(slots[0], second.name, granule).status, status(30))
    // The first client's last reservation frees its table and a record.
    XCTAssertEqual(driver.release(slots[0], first.name, base), 0)
    _ = driver.reserved(slots[0], third.name, granule)
  }

  func testTheReservationsAreGivenBackWithTheDriversSlot() {
    var (host, driver, slots) = rig()
    let client = driver.client()
    _ = driver.reserved(slots[0], client.name, granule)
    _ = driver.reserved(slots[0], client.name, granule)
    let kept = driver.reserved(slots[1], client.name, granule)
    driver.base.close(slots[0])
    host.settleAll()
    XCTAssertEqual(host.addresses.pointee.reservationCount, 1)
    XCTAssertTrue(host.board.note { $0.teardown.contains("maps-7") })
    // The other device's reservation is intact.
    XCTAssertEqual(driver.release(slots[1], client.name, kept), 0)
    XCTAssertEqual(host.addresses.pointee.reservationCount, 0)
  }

  func testASlotGrantedAgainDoesNotEndTheOldLeasesReservations() {
    var (host, driver, slots) = rig()
    let client = driver.client()
    let old = driver.reserved(slots[0], client.name, granule)
    driver.base.close(slots[0])
    host.settleAll()
    XCTAssertEqual(host.addresses.pointee.reservationCount, 0)
    let again = driver.base.slot(host.node(1))
    XCTAssertEqual(driver.release(again, client.name, old), status(1))
    let base = driver.reserved(again, client.name, granule)
    XCTAssertEqual(driver.release(again, client.name, base), 0)
  }

  func testSurpriseRemovalGivesBackTheDevicesReservations() {
    var (host, driver, slots) = rig()
    let client = driver.client()
    _ = driver.reserved(slots[0], client.name, granule)
    XCTAssertTrue(host.plug([gpu(2, group: 8)], reason: .surprise))
    XCTAssertEqual(host.addresses.pointee.reservationCount, 0)
    XCTAssertEqual(driver.reserve(slots[0], client.name, granule).status, status(70))
  }

  func testAnExitingClientsReservationsAndTableAreFree() {
    var (host, driver, slots) = rig(tables: 1)
    let client = driver.client()
    let other = driver.client()
    let base = driver.reserved(slots[0], client.name, granule)
    _ = driver.reserved(slots[1], client.name, granule)
    XCTAssertEqual(driver.reserve(slots[0], other.name, granule).status, status(30))
    exit(host, client.state)
    XCTAssertEqual(host.addresses.pointee.reservationCount, 0)
    // Nothing is placed in a process that is going, and nothing of it is
    // left to give back.
    XCTAssertEqual(driver.reserve(slots[0], client.name, granule).status, status(1))
    XCTAssertEqual(driver.release(slots[0], client.name, base), status(1))
    // Its table serves another process.
    _ = driver.reserved(slots[0], other.name, granule)
  }

  func testDriversOnManyThreadsPlaceOneClientsAddressSpacesApart() {
    let (host, driver, slots) = rig(perProcess: 64, grants: 64)
    var first = driver
    let client = first.client()
    let granule = self.granule
    let runs = (0..<4).map { thread in
      Running<[UInt64]> {
        var kernel = AddressKernel(host, driver.base.process)
        kernel.addresses.context.calls = host.context(driver.base.process, thread: thread)
        var bases: [UInt64] = []
        for round in 0..<200 {
          let made = kernel.reserve(slots[thread % 2], client.name, granule)
          guard made.status == 0 else { continue }
          if round % 4 == 3 {
            bases.append(made.first)
          } else if kernel.release(slots[thread % 2], client.name, made.first) != 0 {
            XCTFail("a reservation just made was not found")
          }
        }
        return bases
      }
    }
    let kept = runs.flatMap { $0.result() ?? [] }
    XCTAssertEqual(Set(kept).count, kept.count)
    XCTAssertEqual(host.addresses.pointee.reservationCount, kept.count)
    XCTAssertGreaterThan(kept.count, 0)
  }
}
