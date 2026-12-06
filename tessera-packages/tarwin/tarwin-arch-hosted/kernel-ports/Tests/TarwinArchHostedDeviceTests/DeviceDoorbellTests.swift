import Foundation
import KCore
import TarwinArchHostedMachine
import TarwinDevice
import TarwinDeviceKernel
import TarwinObject
import XCTest

@testable import TarwinArchHostedDevice

private final class DoorbellRegisters: HostedDeviceRegisters, @unchecked Sendable {
  struct Store: Equatable {
    var offset: UInt64
    var width: Int
    var value: UInt64
  }
  private let lock = NSLock()
  private var taken: [Store] = []

  func store(offset: UInt64, width: Int, value: UInt64) {
    lock.lock()
    taken.append(Store(offset: offset, width: width, value: value))
    lock.unlock()
  }

  func load(offset: UInt64, width: Int) -> UInt64 { 0 }

  var stores: [Store] {
    lock.lock()
    defer { lock.unlock() }
    return taken
  }
}

private func testProcessHeader() -> UnsafePointer<ObjectHeader> {
  let source = UnsafeMutablePointer<KoidSource>.allocate(capacity: 1)
  source.initialize(to: KoidSource())
  let storage = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
  storage.initialize(
    to: ObjectHeader(
      source: source.pointee, ownerJob: 1, kind: TarwinKind.process, maximumRights: 0)!)
  return UnsafePointer(storage)
}

private func testNode(_ id: UInt64) -> RegistryNode {
  RegistryNode(
    id: id, parentID: 0,
    device: HardwareDevice(
      location: .firmware(id), parent: nil, stable: StableDeviceID(high: 0, low: id),
      identity: id, deviceClass: 0, group: id + 1, mmio: MmioApertureList(),
      wiredInterrupts: 0, powerStates: 0, wakeCapable: false))
}

private func doorbellLease(node: UInt64 = 7, epoch: UInt64 = 1) -> GroupLease {
  GroupLease(node: node, group: node + 100, process: 30, epoch: epoch)
}

/// Doorbell grants over the hosted machine's write-only user device
/// mappings, with device accesses as the behavioral evidence.
final class HostedDeviceDoorbellTests: XCTestCase {
  private func page(for space: HostedAddressSpace) -> UInt64 { UInt64(space.pageBytes) }

  func testInstallMapsExactlyTheDesignatedRegisterPageAndUnmapRemovesIt() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, counter: .manual(start: 0)))
    let space = HostedAddressSpace(machine: machine)
    let page = page(for: space)
    let device = DoorbellRegisters()
    let physicalBase: UInt64 = 0x8000_0000
    let pageOffset: UInt64 = page
    let physical = physicalBase + pageOffset
    var port = HostedDeviceDoorbells(
      machine: machine,
      wiring: HostedDoorbellWiring(
        designations: [
          HostedDoorbellDesignation(node: 7, aperture: 0, offset: pageOffset, bytes: page)
        ],
        apertures: [
          HostedDoorbellAperture(
            node: 7, physicalBase: physicalBase, physicalBytes: 4 * page, registers: device)
        ]),
      grantCapacity: 2)
    let client = testProcessHeader()
    let clientKoid = unsafe client.pointee.koid
    let base = UInt(64 * page)
    XCTAssertTrue(port.registerClient(clientKoid, space: space, doorbellBase: base))

    XCTAssertTrue(port.designates(node: testNode(7), aperture: 0, offset: pageOffset, bytes: page))
    XCTAssertFalse(
      port.designates(node: testNode(7), aperture: 0, offset: pageOffset + page, bytes: page),
      "only the exact bound page is a doorbell")

    let lease = doorbellLease()
    XCTAssertTrue(port.install(lease: lease, client: client, physical: physical, bytes: page))
    let address = try XCTUnwrap(
      port.mappedAddress(lease: lease, clientKoid: clientKoid, physical: physical, bytes: page))
    XCTAssertEqual(space.deviceMappedPageCount, 1)
    XCTAssertEqual(space.deviceAccess(at: address), .write)

    machine.run(cpu: 0) {
      machine.activate(space)
      XCTAssertNil(machine.userDeviceStore(0x1234_5678, to: UInt64(address) + 4, width: 4))
      XCTAssertNil(try? machine.userDeviceLoad(from: UInt64(address) + 4, width: 4).get())
    }
    XCTAssertEqual(
      device.stores, [.init(offset: pageOffset + 4, width: 4, value: 0x1234_5678)],
      "the user store reaches the backing register page at its device offset")
    XCTAssertEqual(machine.writeOnlyDeviceLoadCount, 0, "the hosted machine refuses the load")

    // A mismatched epoch is not destructive. Device teardown retries with
    // the exact lease whose grant it owns.
    XCTAssertTrue(
      port.unmap(
        lease: doorbellLease(epoch: 2), client: client, physical: physical, bytes: page))
    XCTAssertNotNil(
      port.mappedAddress(lease: lease, clientKoid: clientKoid, physical: physical, bytes: page))
    XCTAssertTrue(port.unmap(lease: lease, client: client, physical: physical, bytes: page))
    XCTAssertNil(
      port.mappedAddress(lease: lease, clientKoid: clientKoid, physical: physical, bytes: page))
    XCTAssertEqual(space.deviceMappedPageCount, 0)
    machine.run(cpu: 0) {
      machine.activate(space)
      XCTAssertEqual(
        machine.userDeviceStore(1, to: UInt64(address), width: 4),
        .access(address: UInt64(address), access: .write))
    }
    XCTAssertEqual(device.stores.count, 1, "no store after unmap reaches the device")
  }

  func testMachineWithoutWriteOnlyMappingsAndFullGrantStorageRefuseCleanly() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, counter: .manual(start: 0)))
    let space = HostedAddressSpace(machine: machine)
    let page = page(for: space)
    let device = DoorbellRegisters()
    let physicalBase: UInt64 = 0x9000_0000
    let wiring = HostedDoorbellWiring(
      designations: [],
      apertures: [
        HostedDoorbellAperture(
          node: 7, physicalBase: physicalBase, physicalBytes: 8 * page, registers: device)
      ])
    var port = HostedDeviceDoorbells(
      machine: machine, wiring: wiring, grantCapacity: 1)
    let client = testProcessHeader()
    let clientKoid = unsafe client.pointee.koid
    XCTAssertTrue(port.registerClient(clientKoid, space: space, doorbellBase: UInt(128 * page)))
    let lease = doorbellLease()

    XCTAssertTrue(machine.setWriteOnlyUserMappings(false))
    XCTAssertFalse(
      port.install(lease: lease, client: client, physical: physicalBase, bytes: page),
      "a platform that cannot enforce write-only mappings must refuse")
    XCTAssertEqual(machine.userDeviceMappedPageCount, 0)

    let writableMachine = try XCTUnwrap(HostedMachine(cpuCount: 1, counter: .manual(start: 0)))
    let writableSpace = HostedAddressSpace(machine: writableMachine)
    port = HostedDeviceDoorbells(
      machine: writableMachine, wiring: wiring, grantCapacity: 1)
    XCTAssertFalse(
      port.registerClient(clientKoid, space: space, doorbellBase: UInt(128 * page)),
      "a client space of another machine is not this port's client")
    XCTAssertTrue(
      port.registerClient(clientKoid, space: writableSpace, doorbellBase: UInt(128 * page)))
    XCTAssertTrue(port.install(lease: lease, client: client, physical: physicalBase, bytes: page))
    XCTAssertFalse(
      port.install(lease: lease, client: client, physical: physicalBase + page, bytes: page),
      "the fixed grant storage refuses growth")
    XCTAssertTrue(port.unmap(lease: lease, client: client, physical: physicalBase, bytes: page))
    XCTAssertTrue(
      port.install(lease: lease, client: client, physical: physicalBase + page, bytes: page),
      "the released slot can be used again")
    XCTAssertTrue(
      port.unmap(lease: lease, client: client, physical: physicalBase + page, bytes: page))
  }

  func testUnregisteredClientStillUnmapsTheExactGrant() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, counter: .manual(start: 0)))
    let space = HostedAddressSpace(machine: machine)
    let page = page(for: space)
    let device = DoorbellRegisters()
    let physical: UInt64 = 0xA000_0000
    var port = HostedDeviceDoorbells(
      machine: machine,
      wiring: HostedDoorbellWiring(
        designations: [],
        apertures: [
          HostedDoorbellAperture(
            node: 7, physicalBase: physical, physicalBytes: page, registers: device)
        ]))
    let client = testProcessHeader()
    let clientKoid = unsafe client.pointee.koid
    XCTAssertTrue(port.registerClient(clientKoid, space: space, doorbellBase: UInt(256 * page)))
    let lease = doorbellLease()
    XCTAssertTrue(port.install(lease: lease, client: client, physical: physical, bytes: page))
    XCTAssertTrue(port.unregisterClient(clientKoid), "process teardown deregisters the client")
    XCTAssertTrue(port.unmap(lease: lease, client: client, physical: physical, bytes: page))
    XCTAssertNil(
      port.mappedAddress(lease: lease, clientKoid: clientKoid, physical: physical, bytes: page))
    XCTAssertEqual(space.deviceMappedPageCount, 0)
  }

  /// Grant installation and removal cost the fixed record and page work of
  /// one grant, not the population of grants already live. Measurements are
  /// printed because this shared host is not a timing oracle.
  func testBenchmarkDoorbellInstallAndUnmapAtScale() throws {
    let grants = 128
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, counter: .manual(start: 0)))
    let space = HostedAddressSpace(machine: machine)
    let page = page(for: space)
    let device = DoorbellRegisters()
    let physicalBase: UInt64 = 0xB000_0000
    var port = HostedDeviceDoorbells(
      machine: machine,
      wiring: HostedDoorbellWiring(
        designations: [],
        apertures: [
          HostedDoorbellAperture(
            node: 7, physicalBase: physicalBase, physicalBytes: UInt64(grants) * page,
            registers: device)
        ]),
      grantCapacity: grants)
    let client = testProcessHeader()
    let clientKoid = unsafe client.pointee.koid
    XCTAssertTrue(port.registerClient(clientKoid, space: space, doorbellBase: UInt(512 * page)))
    let lease = doorbellLease()
    let clock = ContinuousClock()
    let install = clock.measure {
      for index in 0..<grants {
        XCTAssertTrue(
          port.install(
            lease: lease, client: client, physical: physicalBase + UInt64(index) * page,
            bytes: page))
      }
    }
    let unmap = clock.measure {
      for index in 0..<grants {
        XCTAssertTrue(
          port.unmap(
            lease: lease, client: client, physical: physicalBase + UInt64(index) * page,
            bytes: page))
      }
    }
    func nanoseconds(_ duration: Duration) -> Double {
      Double(duration.components.seconds) * 1e9 + Double(duration.components.attoseconds) / 1e9
    }
    print(
      "hosted-device-doorbells: install \(Int(nanoseconds(install)) / grants) ns, "
        + "unmap \(Int(nanoseconds(unmap)) / grants) ns per grant")
    XCTAssertEqual(machine.userDeviceMappedPageCount, 0)
  }
}
