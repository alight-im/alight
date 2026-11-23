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

typealias Doorbells = KernelGpuDoorbellContext<Host.Machine>

let registerPage: UInt64 = 4096

/// A GPU: a register aperture of four pages, the last two of which its
/// enumeration designates as doorbells of a paravirtual device model, and a
/// second aperture with one doorbell page that is ordinary device memory.
func gpu(_ id: UInt16, group: UInt64) -> HardwareDevice {
  let base = 0x4000_0000 + UInt64(id) * 0x100_0000
  return function(
    id, group: group,
    mmio: [
      MmioAperture(range: DeviceRange(base: base, length: 4 * registerPage), frameBuffer: false),
      MmioAperture(
        range: DeviceRange(base: base + 0x10_0000, length: registerPage), frameBuffer: false),
    ])
}

extension Board {
  func designate(_ id: UInt16) {
    note {
      let trapped = DoorbellBacking.trapped(loadsFault: true, fetchesFault: true)
      for page in [2, 3] as [UInt64] {
        $0.doorbellPages[
          DoorbellPageKey(identity: UInt64(id), aperture: 0, offset: page * registerPage)] =
          trapped
      }
      $0.doorbellPages[DoorbellPageKey(identity: UInt64(id), aperture: 1, offset: 0)] =
        .memoryMapped
    }
  }
  var maps: [KernelDoorbellMapping] { note { $0.doorbellMaps } }
}

/// One driver thread's view of the kernel: the doorbell provider registered
/// over the kernel doorbell context, beside the device and handle calls.
struct DoorbellKernel {
  let host: Host
  let process: UnsafeMutablePointer<ProcessCallState>
  var devices: Devices
  var mmio: MmioCalls<Devices>
  var grants: DoorbellGrantCall<Doorbells>
  var handles: HandleCalls<Context>
  var root: UInt64 = 0
  var me: UInt64 = 0

  init(_ host: Host, _ process: UnsafeMutablePointer<ProcessCallState>) {
    self.host = host
    self.process = process
    let context = host.context(process, thread: 0)
    devices = Devices(calls: context, devices: UnsafePointer(host.devices))
    mmio = MmioCalls(devices)
    grants = DoorbellGrantCall(Doorbells(calls: context, space: UnsafePointer(host.doorbells)))
    handles = HandleCalls(context: context)
    root = install(UnsafePointer(host.deviceRoot), rights: ResourceDirectory.maximumRights)
    me = install(process.pointee.header, rights: TarwinRights.manage | TarwinRights.inspect)
  }

  mutating func install(_ header: UnsafePointer<ObjectHeader>, rights: UInt64) -> UInt64 {
    devices.calls.withWriter { table, _ in
      guard case .installed(let name) = table.install(header, rights: rights) else { return 0 }
      return name
    }
  }
  mutating func slot(_ node: UInt64, file: StaticString = #filePath, line: UInt = #line) -> UInt64 {
    let made = devices.createSlot(root: root, node: node, driver: me)
    XCTAssertEqual(made.status, 0, file: file, line: line)
    return made.first
  }
  /// The slot's range handles, through the caller's array at `Host.userBase`.
  mutating func ranges(_ slot: UInt64, file: StaticString = #filePath, line: UInt = #line)
    -> [UInt64]
  {
    let result = mmio.call(TarwinCall.deviceSlotMmioRanges, [slot, Host.userBase, 16])
    XCTAssertEqual(result.status, 0, file: file, line: line)
    return (0..<Int(result.second)).map { host.words[$0] }
  }
  /// A client process and the driver's handle to it, which carries no right
  /// the grant could ask for.
  mutating func client() -> (name: UInt64, koid: UInt64, header: UnsafePointer<ObjectHeader>) {
    let made = host.process(handles: 4)
    let header = made.pointee.header
    return (install(header, rights: TarwinRights.transfer), header.pointee.koid, header)
  }
  mutating func grant(_ range: UInt64, _ client: UInt64, _ offset: UInt64) -> UInt64 {
    grants.call(TarwinCall.mmioRangeGrantDoorbell, [range, client, offset]).status
  }
  mutating func close(_ name: UInt64, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(
      handles.call(TarwinCall.handleClose, [name]).status, 0, file: file, line: line)
  }
}

/// `MmioRange.grantDoorbell` over the kernel's call context, device slots
/// and doorbell space (Tarwin §22.3).
final class DoorbellSpaceTests: XCTestCase {
  private func rig(slots: Int = 4, doorbells: Int = 8, processes: Int = 8) -> (
    Host, DoorbellKernel, slot: UInt64, ranges: [UInt64]
  ) {
    let host = Host(slots: slots, processes: processes, doorbells: doorbells)
    XCTAssertTrue(host.plug([gpu(1, group: 7), gpu(2, group: 8)]))
    host.board.designate(1)
    host.board.designate(2)
    var driver = DoorbellKernel(host, host.process(handles: 64))
    let slot = driver.slot(host.node(1))
    let ranges = driver.ranges(slot)
    XCTAssertEqual(ranges.count, 2)
    return (host, driver, slot, ranges)
  }

  func testADesignatedPageIsMappedIntoTheClientThroughTheDeviceModel() {
    var (host, driver, _, ranges) = rig()
    let client = driver.client()
    XCTAssertEqual(driver.grant(ranges[0], client.name, 2 * registerPage), 0)
    let maps = host.board.maps
    XCTAssertEqual(maps.count, 1)
    XCTAssertEqual(maps.first?.process, client.koid)
    XCTAssertEqual(maps.first?.offset, 2 * registerPage)
    XCTAssertEqual(maps.first?.bytes, registerPage)
    XCTAssertEqual(maps.first?.group, 7)
    // The page mapped is that page of the device's own aperture.
    let aperture = gpu(1, group: 7).mmio[0].range
    XCTAssertEqual(maps.first?.physical, aperture.base + 2 * registerPage)
    XCTAssertEqual(host.board.note { $0.doorbellEnforcements }, [.deviceModel])
    XCTAssertEqual(host.doorbells.pointee.grantCount, 1)
  }

  func testAStoreOnlyTranslationMapsAMemoryBackedDoorbell() {
    var (host, driver, _, ranges) = rig()
    let client = driver.client()
    // No supported translation keeps loads out of ordinary device memory.
    XCTAssertEqual(driver.grant(ranges[1], client.name, 0), status(10))
    XCTAssertEqual(host.board.maps, [])
    host.board.note {
      $0.doorbellTranslation = DoorbellTranslationFacts(
        writeWithoutRead: true, uncached: true, neverExecutable: true)
    }
    XCTAssertEqual(driver.grant(ranges[1], client.name, 0), 0)
    XCTAssertEqual(host.board.note { $0.doorbellEnforcements }, [.translation])
  }

  func testAPlatformThatCannotKeepThePageUncachedOrUnexecutableRefuses() {
    var (host, driver, _, ranges) = rig()
    let client = driver.client()
    for facts in [
      DoorbellTranslationFacts(writeWithoutRead: true, uncached: false, neverExecutable: true),
      DoorbellTranslationFacts(writeWithoutRead: true, uncached: true, neverExecutable: false),
    ] {
      host.board.note { $0.doorbellTranslation = facts }
      XCTAssertEqual(driver.grant(ranges[0], client.name, 2 * registerPage), status(10))
    }
    // A device model that lets loads or fetches through is no enforcement.
    host.board.note {
      $0.doorbellTranslation = .nativeStageOne
      $0.doorbellPages[DoorbellPageKey(identity: 1, aperture: 0, offset: 2 * registerPage)] =
        .trapped(loadsFault: true, fetchesFault: false)
    }
    XCTAssertEqual(driver.grant(ranges[0], client.name, 2 * registerPage), status(10))
    XCTAssertEqual(host.board.maps, [])
    XCTAssertEqual(host.doorbells.pointee.grantCount, 0)
  }

  func testOnlyOneDesignatedPageOfTheRangeIsGranted() {
    var (host, driver, _, ranges) = rig()
    let client = driver.client()
    // A register page the driver's device does not designate.
    XCTAssertEqual(driver.grant(ranges[0], client.name, 0), status(4))
    XCTAssertEqual(driver.grant(ranges[0], client.name, registerPage), status(4))
    // Not a page of the range.
    XCTAssertEqual(driver.grant(ranges[0], client.name, 2 * registerPage + 8), status(1))
    XCTAssertEqual(driver.grant(ranges[0], client.name, 4 * registerPage), status(1))
    XCTAssertEqual(driver.grant(ranges[0], client.name, UInt64.max - registerPage + 1), status(1))
    XCTAssertEqual(driver.grant(ranges[1], client.name, registerPage), status(1))
    XCTAssertEqual(host.board.maps, [])
  }

  func testTheNamesAreCheckedForTypeBeforeRights() {
    var (host, driver, slot, ranges) = rig()
    let client = driver.client()
    let page = 2 * registerPage
    XCTAssertEqual(driver.grant(0xdead_0000, client.name, page), status(2))
    XCTAssertEqual(driver.grant(ranges[0], 0xdead_0000, page), status(2))
    XCTAssertEqual(driver.grant(slot, client.name, page), status(3))
    XCTAssertEqual(driver.grant(ranges[0], slot, page), status(3))
    // A range handle that may be mapped but not managed grants nothing.
    var header: UnsafePointer<ObjectHeader>? = nil
    _ = driver.devices.calls.withObject(named: ranges[0], need: 0) { header = $0 }
    let weak = driver.install(header!, rights: TarwinRights.map)
    XCTAssertEqual(driver.grant(weak, client.name, page), status(4))
    XCTAssertEqual(host.board.maps, [])
    // The process handle only names the client: no right is asked of it.
    XCTAssertEqual(driver.grant(ranges[0], client.name, page), 0)
  }

  func testAPageHasOneClientUntilItsGrantIsWithdrawn() {
    var (host, driver, _, ranges) = rig()
    let first = driver.client()
    let second = driver.client()
    XCTAssertEqual(driver.grant(ranges[0], first.name, 2 * registerPage), 0)
    XCTAssertEqual(driver.grant(ranges[0], second.name, 2 * registerPage), status(22))
    XCTAssertEqual(driver.grant(ranges[0], first.name, 2 * registerPage), status(22))
    // Another page of the range is its own grant.
    XCTAssertEqual(driver.grant(ranges[0], second.name, 3 * registerPage), 0)
    XCTAssertEqual(host.board.maps.map(\.process), [first.koid, second.koid])

    // The first client's address space goes: only its page is unmapped, and
    // the page can be granted again.
    XCTAssertTrue(host.doorbells.pointee.withdraw(client: first.header, machine: host.bootMachine))
    XCTAssertEqual(host.board.maps.map(\.process), [second.koid])
    XCTAssertEqual(host.doorbells.pointee.grantCount, 1)
    XCTAssertEqual(driver.grant(ranges[0], second.name, 2 * registerPage), 0)
    XCTAssertEqual(host.board.maps.count, 2)
  }

  func testARefusedMappingLeavesNoGrant() {
    var (host, driver, _, ranges) = rig()
    let client = driver.client()
    let page = 2 * registerPage
    for (refusal, code) in [
      (DoorbellMapOutcome.outOfMemory, 30), (.unsupported, 10), (.clientExiting, 1),
    ] as [(DoorbellMapOutcome, UInt32)] {
      host.board.note { $0.doorbellMapRefusal = refusal }
      XCTAssertEqual(driver.grant(ranges[0], client.name, page), status(code))
      XCTAssertEqual(host.doorbells.pointee.grantCount, 0)
    }
    host.board.note { $0.doorbellMapRefusal = nil }
    XCTAssertEqual(driver.grant(ranges[0], client.name, page), 0)
  }

  func testAFullGrantPoolRefusesAndServesAgainAfterAWithdrawal() {
    var (host, driver, _, ranges) = rig(doorbells: 1)
    let client = driver.client()
    XCTAssertEqual(driver.grant(ranges[0], client.name, 2 * registerPage), 0)
    XCTAssertEqual(driver.grant(ranges[0], client.name, 3 * registerPage), status(30))
    XCTAssertEqual(host.board.maps.count, 1)
    XCTAssertTrue(host.doorbells.pointee.withdraw(client: client.header, machine: host.bootMachine))
    XCTAssertEqual(driver.grant(ranges[0], client.name, 3 * registerPage), 0)
  }

  func testTheGrantsAreRevokedWithTheDriversSlot() {
    var (host, driver, slot, ranges) = rig()
    let other = driver.slot(host.node(2))
    let otherRanges = driver.ranges(other)
    let client = driver.client()
    XCTAssertEqual(driver.grant(ranges[0], client.name, 2 * registerPage), 0)
    XCTAssertEqual(driver.grant(ranges[0], client.name, 3 * registerPage), 0)
    XCTAssertEqual(driver.grant(otherRanges[0], client.name, 2 * registerPage), 0)
    driver.close(slot)
    host.settleAll()
    // Only the other slot's page is still mapped, and it was unmapped before
    // the group's mappings were reported revoked.
    XCTAssertEqual(host.board.maps.map(\.group), [8])
    XCTAssertEqual(host.doorbells.pointee.grantCount, 1)
    XCTAssertTrue(host.board.note { $0.teardown.contains("maps-7") })
    // The revoked slot's range grants nothing more.
    XCTAssertEqual(driver.grant(ranges[0], client.name, 2 * registerPage), status(70))
    XCTAssertEqual(driver.grant(otherRanges[0], client.name, 3 * registerPage), 0)
  }

  func testSurpriseRemovalRevokesTheDevicesGrants() {
    var (host, driver, _, ranges) = rig()
    let client = driver.client()
    XCTAssertEqual(driver.grant(ranges[0], client.name, 2 * registerPage), 0)
    XCTAssertTrue(host.plug([gpu(2, group: 8)], reason: .surprise))
    XCTAssertEqual(host.board.maps, [])
    XCTAssertEqual(driver.grant(ranges[0], client.name, 3 * registerPage), status(70))
  }

  func testTheSlotIsNotTornDownWhileADoorbellIsStillMapped() {
    var (host, driver, slot, ranges) = rig()
    let client = driver.client()
    XCTAssertEqual(driver.grant(ranges[0], client.name, 2 * registerPage), 0)
    XCTAssertEqual(driver.grant(ranges[0], client.name, 3 * registerPage), 0)
    host.board.note { $0.doorbellUnmapsPending = true }
    driver.close(slot)
    host.settleAll()
    // The unmapping has not reached every CPU: the teardown stops before
    // the group's mappings count as revoked, and the device is not reset.
    XCTAssertEqual(host.board.maps.count, 2)
    XCTAssertEqual(host.doorbells.pointee.grantCount, 2)
    XCTAssertFalse(host.board.note { $0.teardown.contains("maps-7") })
    XCTAssertFalse(host.board.note { $0.teardown.contains("reset-7") })
    host.board.note { $0.doorbellUnmapsPending = false }
    host.settleAll()
    XCTAssertEqual(host.board.maps, [])
    XCTAssertEqual(host.doorbells.pointee.grantCount, 0)
    XCTAssertTrue(host.board.note { $0.teardown.contains("reset-7") })
  }

  func testASlotGrantedAgainGrantsItsPagesAfresh() {
    var (host, driver, slot, ranges) = rig()
    let client = driver.client()
    XCTAssertEqual(driver.grant(ranges[0], client.name, 2 * registerPage), 0)
    driver.close(slot)
    host.settleAll()
    let again = driver.slot(host.node(1))
    let fresh = driver.ranges(again)
    XCTAssertEqual(driver.grant(fresh[0], client.name, 2 * registerPage), 0)
    XCTAssertEqual(host.board.maps.count, 1)
    // The old lease's handle stays dead.
    XCTAssertEqual(driver.grant(ranges[0], client.name, 3 * registerPage), status(70))
  }

  func testARangeGrantsOnlyForTheProcessThatHoldsItsSlot() {
    var (host, driver, _, ranges) = rig()
    let client = driver.client()
    // Another process is handed the driver's range handle.
    var header: UnsafePointer<ObjectHeader>? = nil
    _ = driver.devices.calls.withObject(named: ranges[0], need: 0) { header = $0 }
    var thief = DoorbellKernel(host, host.process(handles: 16))
    let stolen = thief.install(header!, rights: TarwinRights.map | TarwinRights.manage)
    let target = thief.install(client.header, rights: TarwinRights.transfer)
    XCTAssertEqual(thief.grant(stolen, target, 2 * registerPage), status(4))
    XCTAssertEqual(host.board.maps, [])
    XCTAssertEqual(driver.grant(ranges[0], client.name, 2 * registerPage), 0)
  }

  func testWithdrawingAClientKeepsWhatCannotBeUnmappedYet() {
    var (host, driver, _, ranges) = rig()
    let client = driver.client()
    XCTAssertEqual(driver.grant(ranges[0], client.name, 2 * registerPage), 0)
    XCTAssertEqual(driver.grant(ranges[0], client.name, 3 * registerPage), 0)
    host.board.note { $0.doorbellUnmapsPending = true }
    XCTAssertFalse(host.doorbells.pointee.withdraw(client: client.header, machine: host.bootMachine))
    XCTAssertEqual(host.doorbells.pointee.grantCount, 2)
    XCTAssertEqual(driver.grant(ranges[0], client.name, 2 * registerPage), status(22))
    host.board.note { $0.doorbellUnmapsPending = false }
    XCTAssertTrue(host.doorbells.pointee.withdraw(client: client.header, machine: host.bootMachine))
    XCTAssertEqual(host.board.maps, [])
    XCTAssertEqual(host.doorbells.pointee.grantCount, 0)
  }
}
