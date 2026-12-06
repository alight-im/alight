import TarwinFirmware
import XCTest

#if canImport(Glibc)
  import Glibc
#else
  import Darwin
#endif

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
