import Foundation
import KCore
import TarwinArchHostedDevice
import TarwinArchHostedMachine
import TarwinDevice
import TarwinDeviceKernel
import TarwinObject

// Supplemental doorbell validation. Section 22.3's grant boundary is only
// meaningful when a user write really reaches the designated device register
// page and no read or stale teardown can. The case keeps the `hosted.` key:
// it is development evidence for the hosted port, not device acceptance.

private final class HostedDoorbellConformanceRegisters: HostedDeviceRegisters, @unchecked Sendable {
  struct Store: Equatable {
    var offset: UInt64
    var width: Int
    var value: UInt64
  }

  private let lock = NSLock()
  private var written: [Store] = []

  func store(offset: UInt64, width: Int, value: UInt64) {
    lock.lock()
    written.append(Store(offset: offset, width: width, value: value))
    lock.unlock()
  }

  func load(offset: UInt64, width: Int) -> UInt64 { 0 }

  var stores: [Store] {
    lock.lock()
    defer { lock.unlock() }
    return written
  }
}

private func conformanceDoorbellProcess() -> UnsafePointer<ObjectHeader> {
  let source = UnsafeMutablePointer<KoidSource>.allocate(capacity: 1)
  source.initialize(to: KoidSource())
  let storage = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
  storage.initialize(
    to: ObjectHeader(
      source: source.pointee, ownerJob: 1, kind: TarwinKind.process, maximumRights: 0)!)
  return UnsafePointer(storage)
}

private func conformanceDoorbellNode(_ id: UInt64) -> RegistryNode {
  RegistryNode(
    id: id, parentID: 0,
    device: HardwareDevice(
      location: .firmware(id), parent: nil, stable: StableDeviceID(high: 0, low: id),
      identity: id, deviceClass: 0, group: id + 1, mmio: MmioApertureList(),
      wiredInterrupts: 0, powerStates: 0, wakeCapable: false))
}

private func conformanceDoorbellLease(epoch: UInt64 = 1) -> GroupLease {
  GroupLease(node: 7, group: 107, process: 30, epoch: epoch)
}

private struct HostedDoorbellObservation {
  var designationExact = false
  var writeOnlyMapping = false
  var deviceWrite = false
  var teardownExact = false
}

private func hostedDoorbellSequence(
  _ machine: HostedMachine
) -> HostedDoorbellObservation? {
  let space = HostedAddressSpace(machine: machine)
  let page = UInt64(space.pageBytes)
  let registers = HostedDoorbellConformanceRegisters()
  let physicalBase: UInt64 = 0x8000_0000
  let pageOffset = page
  let physical = physicalBase + pageOffset
  var port = HostedDeviceDoorbells(
    machine: machine,
    wiring: HostedDoorbellWiring(
      designations: [
        HostedDoorbellDesignation(node: 7, aperture: 0, offset: pageOffset, bytes: page)
      ],
      apertures: [
        HostedDoorbellAperture(
          node: 7, physicalBase: physicalBase, physicalBytes: 4 * page,
          registers: registers)
      ]),
    grantCapacity: 2)
  let client = conformanceDoorbellProcess()
  let clientKoid = unsafe client.pointee.koid
  guard port.registerClient(clientKoid, space: space, doorbellBase: UInt(64 * page))
  else { return nil }

  var observed = HostedDoorbellObservation()
  observed.designationExact = port.designates(
    node: conformanceDoorbellNode(7), aperture: 0, offset: pageOffset, bytes: page)
    && !port.designates(
      node: conformanceDoorbellNode(7), aperture: 0, offset: pageOffset + page,
      bytes: page)
  let lease = conformanceDoorbellLease()
  guard port.install(lease: lease, client: client, physical: physical, bytes: page),
    let address = port.mappedAddress(
      lease: lease, clientKoid: clientKoid, physical: physical, bytes: page)
  else { return observed }

  let access = space.deviceAccess(at: address)
  let userBehavior = machine.run(cpu: 0) {
    machine.activate(space)
    let storeFault = machine.userDeviceStore(0x1234_5678, to: UInt64(address) + 4, width: 4)
    let loadAnswer = try? machine.userDeviceLoad(from: UInt64(address) + 4, width: 4).get()
    return storeFault == nil && loadAnswer == nil
  } ?? false
  observed.writeOnlyMapping = access == .write && userBehavior
    && machine.writeOnlyDeviceLoadCount == 0
  observed.deviceWrite = registers.stores == [
    .init(offset: pageOffset + 4, width: 4, value: 0x1234_5678)
  ]

  let staleEpochKept = port.unmap(
    lease: conformanceDoorbellLease(epoch: 2), client: client, physical: physical,
    bytes: page)
    && port.mappedAddress(
      lease: lease, clientKoid: clientKoid, physical: physical, bytes: page) != nil
  let exactRemoved = port.unmap(lease: lease, client: client, physical: physical, bytes: page)
    && port.mappedAddress(
      lease: lease, clientKoid: clientKoid, physical: physical, bytes: page) == nil
    && space.deviceMappedPageCount == 0
  let storeAfterRemoval = machine.run(cpu: 0) {
    machine.activate(space)
    return machine.userDeviceStore(1, to: UInt64(address), width: 4) != nil
  } ?? false
  observed.teardownExact = staleEpochKept && exactRemoved && storeAfterRemoval
    && registers.stores.count == 1
  return observed
}

func makeHostedDoorbellCase() -> HostedCase {
  HostedCase(
    key: "hosted.devices.doorbell-grants", suite: HostedSuiteName.devices,
    title: "doorbell grants over write-only hosted user device mappings"
  ) { context in
    guard let observed = hostedDoorbellSequence(context.machine) else {
      return .notVerified("the hosted doorbell composition could not be constructed")
    }
    let verdict = { $0 ? "completed-passed" : "completed-failed" }
    let rows = [
      "doorbell\tdesignated-page-exact\t" + verdict(observed.designationExact),
      "doorbell\twrite-only-user-mapping\t" + verdict(observed.writeOnlyMapping),
      "doorbell\tdevice-register-write\t" + verdict(observed.deviceWrite),
      "doorbell\tlease-exact-teardown\t" + verdict(observed.teardownExact),
    ]
    let holds = observed.designationExact && observed.writeOnlyMapping
      && observed.deviceWrite && observed.teardownExact
    let row = "device-behavior\tdoorbell-grant-validation-port\t" + verdict(holds)
    return holds
      ? .passed(
        "the hosted doorbell port mapped only the designated write-only page and withdrew it exactly",
        rows: rows + [row])
      : .failed(
        "the hosted doorbell boundary violated designation access or teardown behavior",
        rows: rows + [row])
  }
}
