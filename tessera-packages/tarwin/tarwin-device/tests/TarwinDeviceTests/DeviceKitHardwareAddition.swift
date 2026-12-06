import TarwinDevice
import TarwinDeviceKit
import XCTest

#if canImport(Glibc)
  import Glibc
#else
  import Darwin
#endif

/// Tests for hot-add discovery composition: committed DeviceRoot additions
/// become exactly one lifecycle supervision and probe round, in parent-first
/// order, without confusing partial registry commits or repeated events for
/// new hardware.
final class DeviceKitHardwareAdditionTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var time = timespec()
    clock_gettime(CLOCK_MONOTONIC, &time)
    return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
  }

  private func hardware(stableLow: UInt64) -> HardwareDevice {
    HardwareDevice(
      location: .pci(segment: 0, requester: 0x0100), parent: nil,
      stable: StableDeviceID(high: 7, low: stableLow), identity: 0x0001_1af4_0201_1af4,
      deviceClass: 0x010802, revision: 0x42, group: stableLow + 100, mmio: [],
      wiredInterrupts: 1, powerStates: DevicePowerState.d0.bit, wakeCapable: true)
  }

  private func registryNode(_ id: UInt64, parent: UInt64 = 0) -> RegistryNode {
    RegistryNode(id: id, parentID: parent, device: hardware(stableLow: id + 1_000))
  }

  private func vendorCandidate(score: UInt16 = 900) -> MatchCandidate {
    MatchCandidate(
      package: "vendor-package", driver: "VendorNvme",
      dictionary: MatchDictionary(
        forms: [
          ("pci.vendor", .scalar(.u64(0x1af4))),
          ("pci.device", .scalar(.u64(0x0201))),
        ], score: score)!,
      driverAPI: DriverAPICatalog.firstVersion)
  }

  private func genericCandidate(score: UInt16 = 100) -> MatchCandidate {
    MatchCandidate(
      package: "generic-package", driver: "GenericNvme",
      dictionary: MatchDictionary(
        forms: [("pci.class", .scalar(.u64(0x010802)))], score: score)!,
      driverAPI: DriverAPICatalog.firstVersion)
  }

  private func insertedPlan(
    _ nodes: [RegistryNode], registry: inout DeviceKitRegistry,
    mirror: inout DeviceRootInventoryMirror
  ) -> HardwareReconciliationPlan {
    let plan = mirror.planSnapshot(nodes, registry: registry)!
    XCTAssertNil(mirror.apply(plan, to: &registry))
    return plan
  }

  func testCommittedAdditionsProbeInParentOrderWithRegistryOverrides() {
    var registry = DeviceKitRegistry(nodeLimit: 16)!
    var mirror = DeviceRootInventoryMirror()
    var runtime = DeviceKitManagerRuntime()
    var updates = DeviceKitDriverUpdateCenter()
    let root = registryNode(1)
    let child = registryNode(2, parent: 1)
    let plan = insertedPlan([root, child], registry: &registry, mirror: &mirror)
    XCTAssertNil(
      registry.setMatchOverrides(
        node: 1, origin: .certifiedDevicePolicy,
        overrides: [.pin(package: "generic-package", driver: "GenericNvme")]))

    let batch = DeviceKitHardwareAdditionDiscovery.discover(
      plan: plan, mirror: mirror, registry: &registry, runtime: &runtime, updates: &updates,
      installedCandidates: [vendorCandidate(), genericCandidate()],
      driverAPIWindowEnd: DriverAPICatalog.firstVersion, at: 100)

    XCTAssertEqual(
      batch.rows,
      [
        DeviceKitHardwareAdditionRow(node: 1, disposition: .probeStarted(candidateCount: 1)),
        DeviceKitHardwareAdditionRow(node: 2, disposition: .probeStarted(candidateCount: 2)),
      ])
    XCTAssertEqual(batch.lifecycle.nodeActions.map(\.node), [1, 2])
    XCTAssertEqual(
      batch.lifecycle.nodeActions.map(\.action),
      [
        .probe(package: "generic-package", driver: "GenericNvme"),
        .probe(package: "vendor-package", driver: "VendorNvme"),
      ])
    XCTAssertEqual(registry.node(1)?.state, .matching)
    XCTAssertEqual(registry.node(2)?.state, .matching)
    XCTAssertEqual(runtime.state(of: 1), .matching)
    XCTAssertEqual(runtime.state(of: 2), .matching)
    XCTAssertEqual(updates.supervisedNodeCount, 2)
  }

  func testUnmatchedAdditionStaysDiscoveredAndReportsOnce() {
    var registry = DeviceKitRegistry(nodeLimit: 16)!
    var mirror = DeviceRootInventoryMirror()
    var runtime = DeviceKitManagerRuntime()
    var updates = DeviceKitDriverUpdateCenter()
    let plan = insertedPlan([registryNode(1)], registry: &registry, mirror: &mirror)

    let batch = DeviceKitHardwareAdditionDiscovery.discover(
      plan: plan, mirror: mirror, registry: &registry, runtime: &runtime, updates: &updates,
      installedCandidates: [], driverAPIWindowEnd: DriverAPICatalog.firstVersion, at: 100)

    XCTAssertEqual(
      batch.rows, [DeviceKitHardwareAdditionRow(node: 1, disposition: .unmatched)])
    XCTAssertTrue(batch.lifecycle.isEmpty)
    XCTAssertEqual(registry.node(1)?.state, .discovered)
    XCTAssertEqual(runtime.state(of: 1), .discovered)
    XCTAssertEqual(updates.supervisedNodeCount, 1)
    let logs = runtime.drainLogs()
    XCTAssertEqual(logs.count, 1)
    XCTAssertEqual(logs.first?.level, .notice)
    XCTAssertEqual(logs.first?.payload, .matchFailure(.noDriver))
  }

  func testPartialRegistryCommitDiscoversOnlyCommittedPrefix() {
    var registry = DeviceKitRegistry(nodeLimit: 1)!
    var mirror = DeviceRootInventoryMirror()
    var runtime = DeviceKitManagerRuntime()
    var updates = DeviceKitDriverUpdateCenter()
    let root = registryNode(1)
    let child = registryNode(2, parent: 1)
    let plan = mirror.planSnapshot([root, child], registry: registry)!
    XCTAssertEqual(mirror.apply(plan, to: &registry), .capacity)
    XCTAssertEqual(mirror.nodes, [1])

    let batch = DeviceKitHardwareAdditionDiscovery.discover(
      plan: plan, mirror: mirror, registry: &registry, runtime: &runtime, updates: &updates,
      installedCandidates: [vendorCandidate()],
      driverAPIWindowEnd: DriverAPICatalog.firstVersion, at: 100)

    XCTAssertEqual(
      batch.rows,
      [
        DeviceKitHardwareAdditionRow(node: 1, disposition: .probeStarted(candidateCount: 1)),
        DeviceKitHardwareAdditionRow(node: 2, disposition: .notCommitted),
      ])
    XCTAssertEqual(batch.lifecycle.nodeActions.count, 1)
    XCTAssertEqual(runtime.state(of: 1), .matching)
    XCTAssertNil(runtime.state(of: 2))
    XCTAssertEqual(updates.supervisedNodeCount, 1)
  }

  func testRepeatedPresentationIsInertAndDoesNotProbeAgain() {
    var registry = DeviceKitRegistry(nodeLimit: 16)!
    var mirror = DeviceRootInventoryMirror()
    var runtime = DeviceKitManagerRuntime()
    var updates = DeviceKitDriverUpdateCenter()
    let plan = insertedPlan([registryNode(1)], registry: &registry, mirror: &mirror)
    _ = DeviceKitHardwareAdditionDiscovery.discover(
      plan: plan, mirror: mirror, registry: &registry, runtime: &runtime, updates: &updates,
      installedCandidates: [vendorCandidate()],
      driverAPIWindowEnd: DriverAPICatalog.firstVersion, at: 100)

    let repeated = DeviceKitHardwareAdditionDiscovery.discover(
      plan: plan, mirror: mirror, registry: &registry, runtime: &runtime, updates: &updates,
      installedCandidates: [vendorCandidate()],
      driverAPIWindowEnd: DriverAPICatalog.firstVersion, at: 200)

    XCTAssertEqual(
      repeated.rows,
      [DeviceKitHardwareAdditionRow(node: 1, disposition: .alreadySupervised)])
    XCTAssertTrue(repeated.lifecycle.isEmpty)
    XCTAssertEqual(runtime.state(of: 1), .matching)
  }

  func testRegistryLifecycleMismatchIsFailClosed() {
    var registry = DeviceKitRegistry(nodeLimit: 16)!
    var mirror = DeviceRootInventoryMirror()
    var runtime = DeviceKitManagerRuntime()
    var updates = DeviceKitDriverUpdateCenter()
    let plan = insertedPlan([registryNode(1)], registry: &registry, mirror: &mirror)
    XCTAssertNil(registry.transition(1, to: .matching))

    let batch = DeviceKitHardwareAdditionDiscovery.discover(
      plan: plan, mirror: mirror, registry: &registry, runtime: &runtime, updates: &updates,
      installedCandidates: [vendorCandidate()],
      driverAPIWindowEnd: DriverAPICatalog.firstVersion, at: 100)

    XCTAssertEqual(
      batch.rows,
      [
        DeviceKitHardwareAdditionRow(
          node: 1, disposition: .registryStateMismatch(.matching))
      ])
    XCTAssertTrue(batch.lifecycle.isEmpty)
    XCTAssertNil(runtime.state(of: 1))
    XCTAssertEqual(updates.supervisedNodeCount, 0)
  }

  private func populated(
    unrelated: Int, additions: Int
  ) -> (
    registry: DeviceKitRegistry, mirror: DeviceRootInventoryMirror,
    runtime: DeviceKitManagerRuntime, updates: DeviceKitDriverUpdateCenter,
    additions: [RegistryNode]
  ) {
    var registry = DeviceKitRegistry(nodeLimit: 4096)!
    var mirror = DeviceRootInventoryMirror()
    var runtime = DeviceKitManagerRuntime()
    var updates = DeviceKitDriverUpdateCenter()
    let total = unrelated + additions
    let nodes = (UInt64(1)...UInt64(total)).map { registryNode($0) }
    let plan = mirror.planSnapshot(nodes, registry: registry)!
    XCTAssertNil(mirror.apply(plan, to: &registry))
    for node in nodes[..<unrelated] {
      _ = runtime.nodeDiscovered(
        node: node.id, stableID: StableNodeID(high: 7, low: node.id + 1_000),
        candidates: [], overrides: [], at: 1)
      updates.nodeDiscovered(node.id)
    }
    _ = runtime.drainLogs()
    return (registry, mirror, runtime, updates, Array(nodes[unrelated...]))
  }

  /// Hot-add discovery scale shape: one addition's trusted-property match and
  /// lifecycle creation must stay flat beside thousands of unrelated devices
  /// already in the registry and under supervision. The candidate inventory
  /// is fixed input to matching; what may not grow the operation is unrelated
  /// device population.
  func testHotAddDiscoveryBenchmarkAtRegistryScale() {
    let candidates = [vendorCandidate(), genericCandidate()]
    let iterations = 256
    func measure(_ unrelated: Int) -> UInt64 {
      var best = UInt64.max
      for _ in 0..<2 {
        var setup = populated(
          unrelated: unrelated, additions: iterations)
        var started = 0
        let start = Self.nanoseconds()
        for node in setup.additions {
          let batch = DeviceKitHardwareAdditionDiscovery.discover(
            plan: HardwareReconciliationPlan(additions: [node]), mirror: setup.mirror,
            registry: &setup.registry, runtime: &setup.runtime, updates: &setup.updates,
            installedCandidates: candidates,
            driverAPIWindowEnd: DriverAPICatalog.firstVersion, at: 1_000)
          if case .probeStarted = batch.rows.first?.disposition { started += 1 }
        }
        let end = Self.nanoseconds()
        XCTAssertEqual(started, iterations)
        best = min(best, end - start)
      }
      return best
    }

    let small = measure(256)
    let large = measure(3_840)
    print(
      "DeviceKit hot-add discovery benchmark: \(small) ns small, \(large) ns large for \(iterations) additions"
    )
    XCTAssertLessThanOrEqual(
      large, small * 4 + 10_000_000,
      "hot-add discovery cost grew toward an unrelated-device scan at 4,096 nodes")
  }
}
