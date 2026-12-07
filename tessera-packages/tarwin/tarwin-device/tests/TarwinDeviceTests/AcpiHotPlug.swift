import TarwinDevice
import TarwinFirmware
import XCTest

#if canImport(Glibc)
  import Glibc
#else
  import Darwin
#endif

private struct EmptyPciAccess: PciEnumerationAccess {
  mutating func read32(segment: UInt16, requester: UInt16, offset: UInt32) -> UInt32 {
    0xffff_ffff
  }
  mutating func write32(segment: UInt16, requester: UInt16, offset: UInt32, value: UInt32) {}
}

/// The machine fixture's `VIO0` already has zero-argument (`VOID`) and
/// two-argument (`PAIR`) methods. Rename one method object to `_EJ0` in a
/// test copy so the eject path executes real AML rather than a mock. The
/// DSDT checksum is repaired after the rename.
private func acpiMachineWithEjectMethod(named original: String) -> TestAcpi {
  var table = acpiMachineTable
  let needle = Array(original.utf8)
  let replacement = Array("_EJ0".utf8)
  precondition(needle.count == replacement.count)
  guard let start = table.indices.first(where: {
    $0 + needle.count <= table.count && Array(table[$0..<($0 + needle.count)]) == needle
  }) else {
    preconditionFailure("fixture method \(original) disappeared")
  }
  table.replaceSubrange(start..<(start + needle.count), with: replacement)
  table[9] = 0
  let sum = table.reduce(0) { $0 + Int($1) } & 0xff
  table[9] = UInt8((256 - sum) & 0xff)
  return acpiLoaded(table)
}

private func acpiHotPlugOwner() -> AcpiHotPlugMachineOwner<EmptyPciAccess> {
  AcpiHotPlugMachineOwner(
    input: AcpiHotPlugMachineInput(hosts: []), access: EmptyPciAccess())
}

private func acpiDevice(
  _ index: Int, generation: UInt32 = 1, parent: AcpiNodeID? = nil,
  hardwareID: [UInt8]? = Array("PNP0A03".utf8), address: UInt64? = nil,
  powerStates: UInt8 = 1
) -> AcpiDevice {
  let path = Array("\\_SB_.PCI0.D\(index)".utf8)
  return AcpiDevice(
    node: AcpiNodeID(index: Int32(index), generation: generation), parent: parent,
    path: path, hardwareID: hardwareID, compatibleIDs: [], uniqueID: nil,
    address: address, status: AcpiStatus(bits: 0x0f), resources: nil, pciRoot: nil,
    powerStates: powerStates, wakeCapable: false, dmaCoherent: nil, properties: [],
    faulted: false)
}

final class AcpiHotPlugTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var time = timespec()
    clock_gettime(CLOCK_MONOTONIC, &time)
    return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
  }

  func testDeviceRenumberingAtSamePathIsNotAHardwareChange() {
    let before = [acpiDevice(1, generation: 1)]
    guard var reconciler = AcpiHotPlugReconciler(devices: before) else {
      return XCTFail("unambiguous baseline was rejected")
    }
    let after = [acpiDevice(1, generation: 2)]
    let result = reconciler.reconcile(
      noticeValue: 0x01, notifiedPath: after[0].path, devices: after)
    let reconciliation = try! result.get()
    XCTAssertEqual(reconciliation.directive, .enumerateDevice)
    XCTAssertEqual(reconciliation.arrived, [])
    XCTAssertEqual(reconciliation.changed, [])
    XCTAssertEqual(reconciliation.removed, [])
  }

  func testBusCheckReportsArrivalChangeAndRemovalInInventoryOrder() {
    let removed = acpiDevice(1)
    let surviving = acpiDevice(2, address: 0x20)
    guard var reconciler = AcpiHotPlugReconciler(devices: [removed, surviving]) else {
      return XCTFail("unambiguous baseline was rejected")
    }
    let changed = acpiDevice(2, generation: 2, address: 0x20, powerStates: 0x0b)
    let arrived = acpiDevice(3)
    let after = [changed, arrived]
    let result = reconciler.reconcile(
      noticeValue: 0x00, notifiedPath: Array("\\_SB_.PCI0".utf8), devices: after)
    let reconciliation = try! result.get()
    XCTAssertEqual(reconciliation.directive, .enumerateBus)
    XCTAssertEqual(reconciliation.arrived, [arrived])
    XCTAssertEqual(reconciliation.changed.count, 1)
    XCTAssertEqual(reconciliation.changed.first?.before, surviving)
    XCTAssertEqual(reconciliation.changed.first?.after, changed)
    XCTAssertEqual(reconciliation.removed, [removed])
  }

  func testEjectRequestIsNotRemovalEvidence() {
    let device = acpiDevice(7)
    guard var reconciler = AcpiHotPlugReconciler(devices: [device]) else {
      return XCTFail("unambiguous baseline was rejected")
    }
    let result = reconciler.reconcile(
      noticeValue: 0x03, notifiedPath: device.path, devices: [device])
    let reconciliation = try! result.get()
    XCTAssertEqual(reconciliation.directive, .prepareEject)
    XCTAssertEqual(reconciliation.removed, [])
    XCTAssertEqual(reconciliation.arrived, [])
  }

  func testDuplicatePathsRejectInventoryWithoutReplacingBaseline() {
    let original = acpiDevice(1)
    guard var reconciler = AcpiHotPlugReconciler(devices: [original]) else {
      return XCTFail("unambiguous baseline was rejected")
    }
    let firstDuplicate = acpiDevice(1, generation: 2)
    let secondDuplicate = acpiDevice(1, generation: 3)
    switch reconciler.reconcile(
      noticeValue: 0x00, notifiedPath: original.path, devices: [firstDuplicate, secondDuplicate])
    {
    case .failure(.duplicatePath(let path)): XCTAssertEqual(path, original.path)
    default: XCTFail("duplicate identity evidence was accepted")
    }

    let valid = acpiDevice(2)
    let result = reconciler.reconcile(
      noticeValue: 0x00, notifiedPath: original.path, devices: [valid])
    let reconciliation = try! result.get()
    XCTAssertEqual(reconciliation.arrived, [valid])
    XCTAssertEqual(reconciliation.removed, [original])
  }

  func testInterpreterAdapterResolvesNotificationAndReportsArrival() throws {
    var acpi = acpiLoaded(acpiMachineTable)
    guard var reconciler = AcpiHotPlugReconciler(devices: acpi.devices()) else {
      return XCTFail("unambiguous baseline was rejected")
    }
    XCTAssertFalse(acpi.devices().contains { $0.path == acpiText("\\_SB_.UAR0") })
    acpi.host.poke(space: AcpiRegionSpace.systemMemory, 0xfed4_0000, 1)
    let node = try XCTUnwrap(acpi.lookup(acpiText("\\_SB.UAR0")))
    let result = acpi.reconcileHotPlugNotification(
      node: node, value: 0x01, reconciler: &reconciler)
    let reconciliation = try result.get()
    XCTAssertEqual(reconciliation.directive, .enumerateDevice)
    XCTAssertEqual(reconciliation.notifiedPath, acpiText("\\_SB_.UAR0"))
    XCTAssertEqual(reconciliation.arrived.map(\.path), [acpiText("\\_SB_.UAR0")])
    XCTAssertEqual(reconciliation.removed, [])
  }

  func testMachineOwnerPublishesCompleteInventoryForDeviceCheck() throws {
    var acpi = acpiLoaded(acpiMachineTable)
    guard var reconciler = AcpiHotPlugReconciler(devices: acpi.devices()) else {
      return XCTFail("unambiguous baseline was rejected")
    }
    var hosts: [MachinePciHost] = []
    var routing: [UInt64: MachinePciRouting] = [:]
    var load = AcpiInterruptLoad()
    for device in acpi.devices() where device.pciRoot != nil {
      guard let host = MachinePciHost(acpi: device, lastBus: 0xff) else { continue }
      hosts.append(host)
      if case .success(let table?) = acpi.interruptRouting(of: device.node, programming: &load) {
        routing[device.firmwareLocation] = MachinePciRouting(acpi: table)
      }
    }
    var owner = AcpiHotPlugMachineOwner(
      input: AcpiHotPlugMachineInput(hosts: hosts, routing: routing), access: EmptyPciAccess())
    acpi.host.poke(space: AcpiRegionSpace.systemMemory, 0xfed4_0000, 1)
    let node = try XCTUnwrap(acpi.lookup(acpiText("\\_SB.UAR0")))
    let outcome = try owner.service(
      interpreter: &acpi, node: node, value: 0x01, reconciler: &reconciler,
      stableIdentity: { path in
        let location = acpiFirmwareLocation(path: path)
        // The location digest is already the test fixture's unique stable
        // path evidence. Reusing it in the low half keeps every firmware-only
        // group distinct; a path-length-derived value collides across unrelated
        // same-length namespace paths and is not stable identity.
        return StableDeviceID(high: location, low: location)
      }).get()
    guard case .published(let publication) = outcome else {
      return XCTFail("device check did not publish a machine inventory: \(outcome)")
    }
    let arrivedPath = acpiText("\\_SB_.UAR0")
    XCTAssertEqual(publication.reconciliation.arrived.map(\.path), [arrivedPath])
    XCTAssertTrue(
      publication.inventory.devices.contains {
        $0.location == .firmware(acpiFirmwareLocation(path: arrivedPath))
      })
    // Device Check is evidence that the notified object may have appeared as
    // a same-looking replacement. Its generation boundary names that exact
    // device, not its namespace siblings.
    XCTAssertEqual(
      publication.replacementLocations,
      [.firmware(acpiFirmwareLocation(path: arrivedPath))])
    XCTAssertFalse(
      publication.replacementLocations.contains(
        .firmware(acpiFirmwareLocation(path: acpiText("\\_SB_.VIO0")))))
  }

  /// Bus Check scopes replacement-generation evidence to the notified
  /// namespace subtree. Hardware beside the bus keeps its generation when
  /// enumeration content is unchanged; hardware within it cannot be treated
  /// as the old device merely because every visible resource compares equal.
  func testBusCheckReplacementScopeFollowsNamespaceTopology() throws {
    var acpi = acpiLoaded(acpiMachineTable)
    guard var reconciler = AcpiHotPlugReconciler(devices: acpi.devices()) else {
      return XCTFail("unambiguous baseline was rejected")
    }
    var owner = acpiHotPlugOwner()
    let pciPath = acpiText("\\_SB_.PCI0")
    let node = try XCTUnwrap(acpi.lookup(acpiText("\\_SB.PCI0")))
    let outcome = try owner.service(
      interpreter: &acpi, node: node, value: 0x00, reconciler: &reconciler,
      stableIdentity: { path in
        let location = acpiFirmwareLocation(path: path)
        return StableDeviceID(high: location, low: location)
      }).get()
    guard case .published(let publication) = outcome else {
      return XCTFail("bus check did not publish a machine inventory: \(outcome)")
    }
    XCTAssertTrue(
      publication.replacementLocations.contains(
        .firmware(acpiFirmwareLocation(path: pciPath))))
    XCTAssertTrue(
      publication.replacementLocations.contains(
        .firmware(acpiFirmwareLocation(path: acpiText("\\_SB_.PCI0.BRG0")))))
    XCTAssertTrue(
      publication.replacementLocations.contains(
        .firmware(acpiFirmwareLocation(path: acpiText("\\_SB_.PCI0.BRG0.SSD0")))))
    XCTAssertFalse(
      publication.replacementLocations.contains(
        .firmware(acpiFirmwareLocation(path: acpiText("\\_SB_.VIO0")))))
    XCTAssertFalse(
      publication.replacementLocations.contains(
        .firmware(acpiFirmwareLocation(path: acpiText("\\_SB_.UAR0")))))
  }

  func testMachineIdentityUsesStableNamespacePathAcrossRenumbering() {
    let before = acpiDevice(9, generation: 1)
    let after = acpiDevice(9, generation: 2)
    XCTAssertNotEqual(before.node.firmwareLocation, after.node.firmwareLocation)
    XCTAssertEqual(
      MachineFirmwareDevice(acpi: before).id, MachineFirmwareDevice(acpi: after).id)
    XCTAssertEqual(MachineFirmwareDevice(acpi: before).path, before.path)
  }

  func testEjectRunsExactZeroArgumentMethodOfBaselineDevice() throws {
    var acpi = acpiMachineWithEjectMethod(named: "VOID")
    guard let reconciler = AcpiHotPlugReconciler(devices: acpi.devices()) else {
      return XCTFail("unambiguous baseline was rejected")
    }
    var owner = acpiHotPlugOwner()
    let path = acpiText("\\_SB_.VIO0")
    XCTAssertEqual(
      owner.eject(interpreter: &acpi, path: path, reconciler: reconciler), .completed)
    XCTAssertEqual(
      acpi.host.cells[
        AcpiTestHost.Cell(
          space: AcpiRegionSpace.systemMemory, function: 0, address: 0xfed4_0001)], 0x55)
  }

  func testEjectRefusesUnknownOrUnsupportedDevice() throws {
    var acpi = acpiMachineWithEjectMethod(named: "VOID")
    guard let reconciler = AcpiHotPlugReconciler(devices: acpi.devices()) else {
      return XCTFail("unambiguous baseline was rejected")
    }
    var owner = acpiHotPlugOwner()
    XCTAssertEqual(
      owner.eject(
        interpreter: &acpi, path: acpiText("\\_SB_.NONE"), reconciler: reconciler),
      .unknownDevice)
    XCTAssertEqual(
      owner.eject(
        interpreter: &acpi, path: acpiText("\\_SB_.HPET"), reconciler: reconciler),
      .unsupported)
  }

  func testEjectRejectsMethodWithArguments() throws {
    var acpi = acpiMachineWithEjectMethod(named: "PAIR")
    guard let reconciler = AcpiHotPlugReconciler(devices: acpi.devices()) else {
      return XCTFail("unambiguous baseline was rejected")
    }
    var owner = acpiHotPlugOwner()
    XCTAssertEqual(
      owner.eject(
        interpreter: &acpi, path: acpiText("\\_SB_.VIO0"), reconciler: reconciler),
      .malformedMethod)
  }

  func testEjectEvaluationFailureIsUncertain() throws {
    var acpi = acpiMachineWithEjectMethod(named: "VOID")
    guard let reconciler = AcpiHotPlugReconciler(devices: acpi.devices()) else {
      return XCTFail("unambiguous baseline was rejected")
    }
    var owner = acpiHotPlugOwner()
    acpi.host.refuseRegions = true
    XCTAssertEqual(
      owner.eject(
        interpreter: &acpi, path: acpiText("\\_SB_.VIO0"), reconciler: reconciler),
      .uncertain)
  }

  func testEjectBaselineLookupIsIndexed() throws {
    // Behavior, not timing proof: after the baseline advances, ejection must
    // use the new accepted inventory rather than either the boot inventory or
    // caller-supplied node identity. The implementation's persistent path
    // index is what keeps that lookup independent of namespace population.
    var acpi = acpiMachineWithEjectMethod(named: "VOID")
    guard var reconciler = AcpiHotPlugReconciler(devices: acpi.devices()) else {
      return XCTFail("unambiguous baseline was rejected")
    }
    var owner = acpiHotPlugOwner()
    let path = acpiText("\\_SB_.VIO0")
    XCTAssertEqual(
      owner.eject(interpreter: &acpi, path: path, reconciler: reconciler), .completed)
    acpi.host.cells[
      AcpiTestHost.Cell(space: AcpiRegionSpace.systemMemory, function: 0, address: 0xfed4_0001)] = 0

    // Reconcile a renumbered but externally identical inventory. Ejection of
    // the same stable path still reaches firmware, proving the baseline key
    // did not depend on the old interpreter node or a linear old-inventory
    // comparison.
    let renumbered = acpi.devices().map { device in
      AcpiDevice(
        node: AcpiNodeID(index: device.node.index, generation: device.node.generation + 1),
        parent: device.parent, path: device.path, hardwareID: device.hardwareID,
        compatibleIDs: device.compatibleIDs, uniqueID: device.uniqueID,
        address: device.address, status: device.status, resources: device.resources,
        pciRoot: device.pciRoot, powerStates: device.powerStates,
        wakeCapable: device.wakeCapable, dmaCoherent: device.dmaCoherent,
        properties: device.properties, faulted: device.faulted,
        parentPath: device.parentPath)
    }
    guard case .success = reconciler.reconcile(
      noticeValue: 0x01, notifiedPath: path, devices: renumbered)
    else { return XCTFail("renumbered inventory was rejected") }
    XCTAssertEqual(
      owner.eject(interpreter: &acpi, path: path, reconciler: reconciler), .completed)
    XCTAssertEqual(
      acpi.host.cells[
        AcpiTestHost.Cell(
          space: AcpiRegionSpace.systemMemory, function: 0, address: 0xfed4_0001)], 0x55)
  }

  func testLargeInventoryReconciliationUsesCompleteSnapshotSemantics() {
    let count = 4096
    let before = (0..<count).map { acpiDevice($0) }
    guard var reconciler = AcpiHotPlugReconciler(devices: before) else {
      return XCTFail("unambiguous baseline was rejected")
    }
    var after = before
    after.remove(at: count - 2)
    after.append(acpiDevice(count))
    after[3] = acpiDevice(3, generation: 2, powerStates: 0x0f)
    let result = reconciler.reconcile(
      noticeValue: 0x00, notifiedPath: Array("\\_SB_.PCI0".utf8), devices: after)
    let reconciliation = try! result.get()
    XCTAssertEqual(reconciliation.arrived, [acpiDevice(count)])
    XCTAssertEqual(reconciliation.removed, [before[count - 2]])
    XCTAssertEqual(reconciliation.changed.count, 1)
    XCTAssertEqual(reconciliation.changed.first?.after, after[3])
  }

  /// Ejection lookup must not scan the accepted namespace. The benchmark
  /// compares exact-path lookup cost at two populations; linear scanning
  /// makes the large measurement diverge.
  func testEjectBaselineLookupBenchmarkAtNamespaceScale() {
    func measure(_ count: Int, iterations: Int) -> UInt64 {
      let devices = (0..<count).map { acpiDevice($0) }
      guard let reconciler = AcpiHotPlugReconciler(devices: devices) else {
        XCTFail("benchmark baseline rejected")
        return UInt64.max
      }
      let path = devices[count / 2].path
      var found = false
      var best = UInt64.max
      for _ in 0..<2 {
        let start = Self.nanoseconds()
        for _ in 0..<iterations {
          found = reconciler.device(atPath: path) != nil
        }
        best = min(best, Self.nanoseconds() - start)
      }
      XCTAssertTrue(found)
      return best
    }
    let iterations = 2_000
    let small = measure(512, iterations: iterations) / UInt64(iterations)
    let large = measure(4_096, iterations: iterations) / UInt64(iterations)
    print("ACPI eject lookup benchmark: \(small) ns at 512, \(large) ns at 4,096")
    XCTAssertLessThanOrEqual(
      large, small * 4 + 100, "baseline eject lookup cost grew toward a scan")
  }

  /// Replacement-scope construction is part of every ACPI machine
  /// publication. It indexes companions once and propagates through one
  /// parent-first hardware pass, so per-device cost stays flat instead of
  /// scanning companions or descendants for every namespace object.
  func testReplacementScopeBenchmarkAtMachineScale() throws {
    func publication(_ count: Int) throws -> AcpiHotPlugMachinePublication {
      let acpiDevices = (0..<count).map { acpiDevice($0) }
      var access = EmptyPciAccess()
      let inventory = try enumerateMachine(
        firmware: acpiDevices.map { MachineFirmwareDevice(acpi: $0) },
        hosts: [], access: &access,
        stableIdentity: { path in
          let location = acpiFirmwareLocation(path: path)
          return StableDeviceID(high: location, low: location)
        })
      return AcpiHotPlugMachinePublication(
        reconciliation: AcpiHotPlugReconciliation(
          directive: .enumerateBus, notifiedPath: acpiText("\\_SB_.PCI0"),
          arrived: [], changed: [], removed: [], inventory: acpiDevices),
        inventory: inventory)
    }
    func measure(_ count: Int, iterations: Int) throws -> UInt64 {
      let subject = try publication(count)
      XCTAssertEqual(subject.replacementLocations.count, count)
      var observed = 0
      var best = UInt64.max
      for _ in 0..<2 {
        let start = Self.nanoseconds()
        for _ in 0..<iterations {
          observed ^= subject.replacementLocations.count
        }
        best = min(best, Self.nanoseconds() - start)
      }
      XCTAssertEqual(observed, iterations.isMultiple(of: 2) ? 0 : count)
      return best
    }
    let smallCount = 512
    let largeCount = 4_096
    let smallIterations = 128
    let largeIterations = 16
    let small = try measure(smallCount, iterations: smallIterations)
    let large = try measure(largeCount, iterations: largeIterations)
    let smallPerDevice = small / UInt64(smallIterations * smallCount)
    let largePerDevice = large / UInt64(largeIterations * largeCount)
    print(
      "ACPI replacement scope benchmark: \(smallPerDevice) ns/device at 512, "
        + "\(largePerDevice) ns/device at 4,096")
    XCTAssertLessThanOrEqual(
      largePerDevice, smallPerDevice * 4 + 100,
      "replacement scope cost grew toward a per-device scan")
  }

  /// Reconciliation is deliberately linear in the inventory it answers. The
  /// benchmark proves per-device cost stays flat as namespace size grows; a
  /// scan per device would make the large measurement diverge.
  func testReconciliationBenchmarkAtNamespaceScale() {
    func inventory(_ count: Int) -> [AcpiDevice] { (0..<count).map { acpiDevice($0) } }
    func measure(_ count: Int, iterations: Int) -> UInt64 {
      let before = inventory(count)
      var after = before
      after[count / 2] = acpiDevice(count / 2, generation: 2, powerStates: 0x0f)
      var best = UInt64.max
      for _ in 0..<2 {
        let start = Self.nanoseconds()
        for _ in 0..<iterations {
          guard var reconciler = AcpiHotPlugReconciler(devices: before) else {
            XCTFail("benchmark baseline rejected")
            return UInt64.max
          }
          guard case .success = reconciler.reconcile(
            noticeValue: 0x00, notifiedPath: [], devices: after)
          else {
            XCTFail("benchmark reconciliation rejected")
            return UInt64.max
          }
        }
        best = min(best, Self.nanoseconds() - start)
      }
      return best
    }
    let iterations = 8
    let smallCount = 512
    let largeCount = 4096
    let small = measure(smallCount, iterations: iterations)
    let large = measure(largeCount, iterations: iterations)
    let smallPerDevice = small / UInt64(iterations * smallCount)
    let largePerDevice = large / UInt64(iterations * largeCount)
    print(
      "ACPI hot-plug reconciliation benchmark: \(smallPerDevice) ns/device at 512, \(largePerDevice) ns/device at 4,096")
    XCTAssertLessThanOrEqual(
      largePerDevice, smallPerDevice * 4 + 500,
      "reconciliation per-device cost grew toward a scan per device")
  }
}
