import TarwinDevice
import TarwinDeviceKit
import XCTest

#if canImport(Glibc)
  import Glibc
#else
  import Darwin
#endif

final class DeviceKitDeviceRootMirrorTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var time = timespec()
    clock_gettime(CLOCK_MONOTONIC, &time)
    return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
  }

  private func hardware(
    stableLow: UInt64, identity: UInt64 = 0x0001_1af4_0201_1af4,
    revision: UInt8 = 0x42
  ) -> HardwareDevice {
    HardwareDevice(
      location: .pci(segment: 0, requester: 0x0100), parent: nil,
      stable: StableDeviceID(high: 7, low: stableLow), identity: identity,
      deviceClass: 0x010802, revision: revision, group: stableLow + 100, mmio: [],
      wiredInterrupts: 1, powerStates: DevicePowerState.d0.bit, wakeCapable: true)
  }

  private func registryNode(_ id: UInt64, parent: UInt64 = 0, stableLow: UInt64? = nil)
    -> RegistryNode
  {
    RegistryNode(
      id: id, parentID: parent, device: hardware(stableLow: stableLow ?? (id + 1_000)))
  }

  func testSnapshotInsertsHardwareWithKernelIDsProvidersAndProjectedProperties() {
    var registry = DeviceKitRegistry(nodeLimit: 16)!
    var mirror = DeviceRootInventoryMirror()
    let root = registryNode(1)
    let child = registryNode(2, parent: 1)

    let plan = mirror.planSnapshot([root, child], registry: registry)

    XCTAssertEqual(plan?.removals, [])
    XCTAssertEqual(plan?.additions, [root, child])
    XCTAssertNil(mirror.apply(plan!, to: &registry))
    XCTAssertEqual(mirror.nodes, [1, 2])
    XCTAssertEqual(registry.node(2)?.provider, 1)
    XCTAssertEqual(registry.node(2)?.stableID, StableNodeID(high: 7, low: 1_002))
    XCTAssertEqual(registry.node(2)?.properties["pci.revision"], .u64(0x42))
    XCTAssertEqual(registry.node(2)?.state, .discovered)
  }

  func testSnapshotCarriesFirmwareEvidenceIntoInsertedNodeProperties() {
    var registry = DeviceKitRegistry(nodeLimit: 16)!
    var mirror = DeviceRootInventoryMirror()
    let node = registryNode(1)
    let value = FirmwareMatchEvidence.acpi(
      hardwareID: Array("ACPI0001".utf8), compatibleIDs: [], uniqueID: nil,
      address: 0x0001_0000)
    let evidence = [node.device.location: value]

    let plan = mirror.planSnapshot([node], registry: registry, firmwareEvidence: evidence)

    XCTAssertEqual(plan?.firmwareEvidence, evidence)
    XCTAssertNil(mirror.apply(plan!, to: &registry))
    XCTAssertEqual(registry.node(1)?.properties["acpi.hid"], .string("ACPI0001"))
    XCTAssertEqual(registry.node(1)?.properties["acpi.adr"], .u64(0x0001_0000))
  }

  func testOrderlyRemovalEventPlansLifecycleBeforeCommittingSubtreeRemoval() {
    var registry = DeviceKitRegistry(nodeLimit: 16)!
    var mirror = DeviceRootInventoryMirror()
    let root = registryNode(1)
    let hardwareChild = registryNode(2, parent: 1)
    XCTAssertNil(
      mirror.apply(mirror.planSnapshot([root, hardwareChild], registry: registry)!, to: &registry))
    XCTAssertNil(
      registry.insert(
        id: 20, stableID: StableNodeID(high: 9, low: 20), name: "driver-function", provider: 2,
        properties: [:]))

    let plan = mirror.planEvent(.removed(2, .orderly), registry: registry)

    XCTAssertEqual(plan.removals.count, 1)
    XCTAssertEqual(plan.removals[0].ordering, .orderly)
    XCTAssertEqual(
      plan.removals[0].script,
      [
        .prepareForRemoval(node: 20), .prepareForRemoval(node: 2),
        .stopRemoved(node: 20), .stopRemoved(node: 2),
      ])
    XCTAssertNotNil(registry.node(2), "planning must not mutate the registry before driver calls")
    XCTAssertNil(mirror.apply(plan, to: &registry))
    XCTAssertNil(registry.node(2))
    XCTAssertNil(registry.node(20))
    XCTAssertEqual(mirror.nodes, [1])
    XCTAssertTrue(mirror.planEvent(.removed(2, .orderly), registry: registry).isEmpty)
  }

  func testLappedSnapshotCompactsDisappearedSubtreeIntoOneSurpriseRemoval() {
    var registry = DeviceKitRegistry(nodeLimit: 16)!
    var mirror = DeviceRootInventoryMirror()
    let root = registryNode(1)
    let child = registryNode(2, parent: 1)
    XCTAssertNil(
      mirror.apply(mirror.planSnapshot([root, child], registry: registry)!, to: &registry))

    let plan = mirror.planSnapshot([], registry: registry)

    XCTAssertEqual(plan?.removals.count, 1)
    XCTAssertEqual(plan?.removals[0].root, 1)
    XCTAssertEqual(plan?.removals[0].ordering, .surprise)
    XCTAssertEqual(plan?.removals[0].script, [.stopRemoved(node: 2), .stopRemoved(node: 1)])
    XCTAssertEqual(plan?.additions, [])
    XCTAssertNil(mirror.apply(plan!, to: &registry))
    XCTAssertEqual(mirror.nodes, [])
    XCTAssertNil(registry.node(1))
    XCTAssertNil(registry.node(2))
  }

  func testUnchangedSnapshotIsEmptyAndDoesNotRestartLifecycle() {
    var registry = DeviceKitRegistry(nodeLimit: 16)!
    var mirror = DeviceRootInventoryMirror()
    let root = registryNode(1)
    let snapshot = [root]
    XCTAssertNil(mirror.apply(mirror.planSnapshot(snapshot, registry: registry)!, to: &registry))
    XCTAssertNil(registry.transition(1, to: .matching))

    let plan = mirror.planSnapshot(snapshot, registry: registry)

    XCTAssertEqual(plan, HardwareReconciliationPlan())
    XCTAssertEqual(registry.node(1)?.state, .matching)
  }

  func testOneRevisionCombinesSubtreeRemovalsIntoOneTwoPhaseOrderlyScript() {
    var registry = DeviceKitRegistry(nodeLimit: 16)!
    var mirror = DeviceRootInventoryMirror()
    let root = registryNode(1)
    let child = registryNode(2, parent: 1)
    XCTAssertNil(
      mirror.apply(mirror.planSnapshot([root, child], registry: registry)!, to: &registry))

    let plan = mirror.planEvents(
      [.removed(2, .orderly), .removed(1, .orderly)], registry: registry)

    XCTAssertEqual(plan?.removals.count, 1)
    XCTAssertEqual(plan?.removals[0].root, 1)
    XCTAssertEqual(
      plan?.removals[0].script,
      [
        .prepareForRemoval(node: 2), .prepareForRemoval(node: 1),
        .stopRemoved(node: 2), .stopRemoved(node: 1),
      ])
    XCTAssertNil(
      mirror.planEvents([.removed(2, .orderly), .removed(1, .surprise)], registry: registry))
    XCTAssertNil(
      mirror.planEvents([.added(registryNode(9)), .removed(1, .orderly)], registry: registry))
  }

  /// Hot-plug reconciliation scale shape: replacing one parentless hardware
  /// node must stay flat beside thousands of unrelated hardware nodes. The
  /// measurement includes planning, lifecycle-script construction and the
  /// registry mutation for both removal and addition.
  func testHotPlugEventReconciliationBenchmarkAtRegistryScale() {
    func populated(_ count: UInt64) -> (DeviceKitRegistry, DeviceRootInventoryMirror, UInt64) {
      var registry = DeviceKitRegistry(nodeLimit: 4096)!
      var mirror = DeviceRootInventoryMirror()
      let snapshot = (UInt64(1)...count).map { registryNode($0) }
      XCTAssertNil(mirror.apply(mirror.planSnapshot(snapshot, registry: registry)!, to: &registry))
      return (registry, mirror, count)
    }
    func measure(
      _ initial: (DeviceKitRegistry, DeviceRootInventoryMirror, UInt64), iterations: Int
    ) -> UInt64 {
      var (registry, mirror, next) = initial
      let baseCount = Int(next)
      var current = registryNode(next + 1)
      XCTAssertNil(
        mirror.apply(mirror.planEvent(.added(current), registry: registry), to: &registry))
      next += 1
      // Shared-builder noise is much larger than one short sample. The best
      // of three samples preserves the scale comparison without making a
      // preempted run look like algorithmic growth. Population is constant
      // across samples because every removal is paired with one addition.
      var best = UInt64.max
      for _ in 0..<3 {
        let start = Self.nanoseconds()
        for _ in 0..<iterations {
          let removal = mirror.planEvent(.removed(current.id, .orderly), registry: registry)
          XCTAssertNil(mirror.apply(removal, to: &registry))
          next += 1
          current = registryNode(next)
          let addition = mirror.planEvent(.added(current), registry: registry)
          XCTAssertNil(mirror.apply(addition, to: &registry))
        }
        let end = Self.nanoseconds()
        best = min(best, end - start)
      }
      XCTAssertEqual(mirror.nodes.count, baseCount + 1)
      XCTAssertNotNil(registry.node(next))
      return best
    }

    let iterations = 256
    let small = measure(populated(512), iterations: iterations)
    let large = measure(populated(4095), iterations: iterations)
    print("DeviceRoot hot-plug reconciliation benchmark: \(small) ns small, \(large) ns large for \(iterations) replacements")
    XCTAssertLessThanOrEqual(
      large, small * 4 + 10_000_000,
      "hot-plug reconciliation cost grew toward a full-registry scan at 4,096 nodes")
  }

  func testMalformedSnapshotIsRejectedWithoutMutation() {
    let registry = DeviceKitRegistry(nodeLimit: 16)!
    let mirror = DeviceRootInventoryMirror()
    let orphan = registryNode(2, parent: 1)
    let duplicateA = registryNode(3)
    let duplicateB = registryNode(3)

    XCTAssertNil(mirror.planSnapshot([orphan], registry: registry))
    XCTAssertNil(mirror.planSnapshot([duplicateA, duplicateB], registry: registry))
    XCTAssertTrue(mirror.nodes.isEmpty)
    XCTAssertNil(registry.node(2))
    XCTAssertNil(registry.node(3))
  }
}
