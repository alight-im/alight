import TarwinDevice
import TarwinDeviceKit
import XCTest

#if canImport(Glibc)
  import Glibc
#else
  import Darwin
#endif

/// Tests for whole-batch hot-plug reconciliation: removal driver calls are a
/// barrier before registry mutation, stable-identity policy is present before
/// matching, and replacement hardware is discovered in the same serialized
/// transaction rather than by an unordered shell step.
final class DeviceKitHotplugTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var time = timespec()
    clock_gettime(CLOCK_MONOTONIC, &time)
    return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
  }

  private func hardware(stableLow: UInt64, requester: UInt16 = 0x0100) -> HardwareDevice {
    HardwareDevice(
      location: .pci(segment: 0, requester: requester), parent: nil,
      stable: StableDeviceID(high: 7, low: stableLow), identity: 0x0001_1af4_0201_1af4,
      deviceClass: 0x010802, revision: 0x42, group: stableLow + 100, mmio: [],
      wiredInterrupts: 1, powerStates: DevicePowerState.d0.bit, wakeCapable: true)
  }

  private func registryNode(_ id: UInt64, parent: UInt64 = 0) -> RegistryNode {
    RegistryNode(id: id, parentID: parent, device: hardware(stableLow: id + 1_000))
  }

  private func stableID(of node: RegistryNode) -> StableNodeID {
    StableNodeID(high: node.device.stable.high, low: node.device.stable.low)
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

  private func input(
    policies: [StableNodeID: MatchOverridePolicy] = [:],
    candidates: [MatchCandidate]? = nil
  ) -> DeviceKitHotplugDiscoveryInput {
    DeviceKitHotplugDiscoveryInput(
      policies: policies,
      installedCandidates: candidates ?? [vendorCandidate(), genericCandidate()],
      driverAPIWindowEnd: DriverAPICatalog.firstVersion)
  }

  private func mirrorExisting(
    _ nodes: [RegistryNode], registry: inout DeviceKitRegistry,
    mirror: inout DeviceRootInventoryMirror
  ) {
    let plan = mirror.planSnapshot(nodes, registry: registry)!
    XCTAssertNil(mirror.apply(plan, to: &registry))
  }

  func testImmediateAdditionPublishesPolicyBeforeItsFirstMatch() {
    var registry = DeviceKitRegistry(nodeLimit: 16)!
    var mirror = DeviceRootInventoryMirror()
    var runtime = DeviceKitManagerRuntime()
    let addition = registryNode(1)
    let plan = mirror.planSnapshot([addition], registry: registry)!
    var transaction = DeviceKitHotplugReconciliation(plan: plan)!
    let pin = MatchOverridePolicy(
      origin: .certifiedDevicePolicy,
      overrides: [.pin(package: "generic-package", driver: "GenericNvme")])

    let start = transaction.start(
      runtime: &runtime, mirror: &mirror, registry: &registry,
      discovery: input(policies: [stableID(of: addition): pin]), at: 100)

    XCTAssertEqual(start.calls, [])
    XCTAssertTrue(transaction.finished)
    XCTAssertEqual(start.publication?.committed, true)
    XCTAssertEqual(start.publication?.registryRejection, nil)
    XCTAssertEqual(
      start.publication?.rows,
      [DeviceKitHardwareAdditionRow(node: 1, disposition: .probeStarted(candidateCount: 1))])
    XCTAssertEqual(
      start.lifecycle.nodeActions,
      [ManagerNodeAction(node: 1, action: .probe(package: "generic-package", driver: "GenericNvme"))])
    XCTAssertEqual(registry.node(1)?.state, .matching)
    XCTAssertEqual(registry.matchOverrides(for: 1), pin.overrides)
    XCTAssertEqual(runtime.state(of: 1), .matching)
  }

  func testRemovalBarrierAtomicallyOrdersRetirementRegistryMutationAndAdditionProbe() {
    var registry = DeviceKitRegistry(nodeLimit: 16)!
    var mirror = DeviceRootInventoryMirror()
    var runtime = DeviceKitManagerRuntime()
    let root = registryNode(1)
    let child = registryNode(2, parent: 1)
    mirrorExisting([root, child], registry: &registry, mirror: &mirror)
    _ = runtime.nodeDiscovered(
      node: 1, stableID: stableID(of: root), candidates: [vendorCandidate()], overrides: [], at: 1)
    _ = runtime.drainLogs()

    let addition = registryNode(3)
    let plan = mirror.planEvents(
      [.removed(1, .orderly), .added(addition)], registry: registry)!
    var transaction = DeviceKitHotplugReconciliation(plan: plan)!
    let pin = MatchOverridePolicy(
      origin: .certifiedDevicePolicy,
      overrides: [.pin(package: "generic-package", driver: "GenericNvme")])
    let discovery = input(policies: [stableID(of: addition): pin])

    let start = transaction.start(
      runtime: &runtime, mirror: &mirror, registry: &registry,
      discovery: discovery, at: 10)
    XCTAssertEqual(start.calls.count, 1)
    XCTAssertNil(start.publication)
    XCTAssertEqual(start.calls.first?.step, .prepareForRemoval(node: 2))

    var outcome = transaction.complete(
      start.calls[0], result: .success(()), runtime: &runtime, mirror: &mirror,
      registry: &registry, discovery: discovery, at: 11)
    guard case .issued(let second) = outcome.batch else {
      return XCTFail("first prepare did not issue the parent's prepare")
    }
    XCTAssertEqual(second.step, .prepareForRemoval(node: 1))
    XCTAssertNotNil(registry.node(1))
    XCTAssertNil(registry.node(3))

    outcome = transaction.complete(
      second, result: .success(()), runtime: &runtime, mirror: &mirror,
      registry: &registry, discovery: discovery, at: 12)
    guard case .issued(let third) = outcome.batch else {
      return XCTFail("second prepare did not issue the leaf stop")
    }
    XCTAssertEqual(third.step, .stopRemoved(node: 2))

    outcome = transaction.complete(
      third, result: .success(()), runtime: &runtime, mirror: &mirror,
      registry: &registry, discovery: discovery, at: 13)
    guard case .issued(let fourth) = outcome.batch else {
      return XCTFail("leaf stop did not issue the root stop")
    }
    XCTAssertEqual(fourth.step, .stopRemoved(node: 1))
    XCTAssertNil(outcome.publication)
    XCTAssertNotNil(registry.node(1))
    XCTAssertNil(registry.node(3))
    XCTAssertNotNil(runtime.state(of: 1))

    outcome = transaction.complete(
      fourth, result: .success(()), runtime: &runtime, mirror: &mirror,
      registry: &registry, discovery: discovery, at: 14)

    XCTAssertEqual(outcome.batch, .finished)
    XCTAssertTrue(transaction.finished)
    XCTAssertEqual(outcome.publication?.committed, true)
    XCTAssertNil(registry.node(1))
    XCTAssertNil(registry.node(2))
    XCTAssertEqual(registry.node(3)?.state, .matching)
    XCTAssertNil(runtime.state(of: 1))
    XCTAssertEqual(runtime.state(of: 3), .matching)
    XCTAssertEqual(
      outcome.lifecycle.nodeActions,
      [
        ManagerNodeAction(node: 1, action: .stopDriver),
        ManagerNodeAction(node: 3, action: .probe(package: "generic-package", driver: "GenericNvme")),
      ])
    XCTAssertEqual(
      outcome.publication?.rows,
      [DeviceKitHardwareAdditionRow(node: 3, disposition: .probeStarted(candidateCount: 1))])
  }

  func testPublishBeforeTheRemovalBarrierIsInert() {
    var registry = DeviceKitRegistry(nodeLimit: 16)!
    var mirror = DeviceRootInventoryMirror()
    var runtime = DeviceKitManagerRuntime()
    let root = registryNode(1)
    mirrorExisting([root], registry: &registry, mirror: &mirror)
    let addition = registryNode(2)
    let plan = mirror.planEvents(
      [.removed(1, .surprise), .added(addition)], registry: registry)!
    var transaction = DeviceKitHotplugReconciliation(plan: plan)!
    let discovery = input()
    _ = transaction.start(
      runtime: &runtime, mirror: &mirror, registry: &registry,
      discovery: discovery, at: 10)

    let early = transaction.publish(
      mirror: &mirror, registry: &registry, runtime: &runtime,
      discovery: discovery, at: 11)

    XCTAssertFalse(early.removalComplete)
    XCTAssertFalse(early.committed)
    XCTAssertTrue(early.rows.isEmpty)
    XCTAssertTrue(early.lifecycle.isEmpty)
    XCTAssertNotNil(registry.node(1))
    XCTAssertNil(registry.node(2))
    XCTAssertNil(runtime.state(of: 2))
    XCTAssertFalse(transaction.finished)
  }

  func testMalformedPolicyNeverVetoesCommittedPhysicalRemoval() {
    var registry = DeviceKitRegistry(nodeLimit: 16)!
    var mirror = DeviceRootInventoryMirror()
    var runtime = DeviceKitManagerRuntime()
    let root = registryNode(1)
    mirrorExisting([root], registry: &registry, mirror: &mirror)
    let addition = registryNode(2)
    let plan = mirror.planEvents(
      [.removed(1, .surprise), .added(addition)], registry: registry)!
    var transaction = DeviceKitHotplugReconciliation(plan: plan)!
    let stable = stableID(of: addition)
    let malformed = MatchOverridePolicy(
      origin: .certifiedDevicePolicy,
      overrides: [
        .pin(package: "vendor-package", driver: "VendorNvme"),
        .pin(package: "vendor-package", driver: "VendorNvme"),
      ])
    let discovery = input(policies: [stable: malformed])
    let start = transaction.start(
      runtime: &runtime, mirror: &mirror, registry: &registry,
      discovery: discovery, at: 15)
    XCTAssertEqual(start.calls.count, 1)

    let outcome = transaction.complete(
      start.calls[0], result: .success(()), runtime: &runtime, mirror: &mirror,
      registry: &registry, discovery: discovery, at: 16)

    XCTAssertEqual(outcome.batch, .finished)
    XCTAssertEqual(outcome.publication?.policyFailure?.phase, .validation)
    XCTAssertNil(registry.node(1), "physical removal waited on addition policy")
    XCTAssertFalse(mirror.nodes.contains(1))
    XCTAssertNil(registry.node(2), "addition was published without valid policy")
    XCTAssertFalse(transaction.finished)

    let corrected = transaction.publish(
      mirror: &mirror, registry: &registry, runtime: &runtime,
      discovery: input(), at: 17)
    XCTAssertTrue(corrected.committed)
    XCTAssertEqual(registry.node(2)?.state, .matching)
    XCTAssertTrue(transaction.finished)
  }

  func testMalformedPolicyFailsClosedBeforeAnyAdditionMutationAndCanBeCorrected() {
    var registry = DeviceKitRegistry(nodeLimit: 16)!
    var mirror = DeviceRootInventoryMirror()
    var runtime = DeviceKitManagerRuntime()
    let addition = registryNode(1)
    let plan = mirror.planSnapshot([addition], registry: registry)!
    var transaction = DeviceKitHotplugReconciliation(plan: plan)!
    let stable = stableID(of: addition)
    let malformed = MatchOverridePolicy(
      origin: .certifiedDevicePolicy,
      overrides: [
        .pin(package: "vendor-package", driver: "VendorNvme"),
        .pin(package: "vendor-package", driver: "VendorNvme"),
      ])

    let rejected = transaction.publish(
      mirror: &mirror, registry: &registry, runtime: &runtime,
      discovery: input(policies: [stable: malformed]), at: 20)

    XCTAssertEqual(rejected.policyFailure?.node, 1)
    XCTAssertEqual(rejected.policyFailure?.stableID, stable)
    XCTAssertEqual(rejected.policyFailure?.phase, .validation)
    XCTAssertEqual(rejected.policyFailure?.rejection, .duplicateOverride)
    XCTAssertFalse(rejected.committed)
    XCTAssertNil(registry.node(1))
    XCTAssertFalse(mirror.nodes.contains(1))
    XCTAssertNil(runtime.state(of: 1))
    XCTAssertFalse(transaction.finished)

    let corrected = transaction.publish(
      mirror: &mirror, registry: &registry, runtime: &runtime,
      discovery: input(), at: 21)
    XCTAssertTrue(corrected.committed)
    XCTAssertEqual(registry.node(1)?.state, .matching)
    XCTAssertTrue(transaction.finished)
  }

  func testPartialRegistryCommitIsExactAndRetryable() {
    var registry = DeviceKitRegistry(nodeLimit: 2)!
    var mirror = DeviceRootInventoryMirror()
    var runtime = DeviceKitManagerRuntime()
    XCTAssertNil(
      registry.insert(
        id: 9, stableID: StableNodeID(high: 9, low: 9), name: "unrelated", provider: 0,
        properties: [:]))
    let first = registryNode(1)
    let second = registryNode(2)
    let plan = mirror.planSnapshot([first, second], registry: registry)!
    var transaction = DeviceKitHotplugReconciliation(plan: plan)!
    let discovery = input()

    let partial = transaction.publish(
      mirror: &mirror, registry: &registry, runtime: &runtime,
      discovery: discovery, at: 30)

    XCTAssertEqual(partial.registryRejection, .capacity)
    XCTAssertFalse(partial.committed)
    XCTAssertEqual(
      partial.rows,
      [
        DeviceKitHardwareAdditionRow(node: 1, disposition: .probeStarted(candidateCount: 2)),
        DeviceKitHardwareAdditionRow(node: 2, disposition: .notCommitted),
      ])
    XCTAssertEqual(runtime.state(of: 1), .matching)
    XCTAssertNil(runtime.state(of: 2))
    XCTAssertFalse(transaction.finished)

    registry.removeSubtree(root: 9)
    let retry = transaction.publish(
      mirror: &mirror, registry: &registry, runtime: &runtime,
      discovery: discovery, at: 31)

    XCTAssertNil(retry.registryRejection)
    XCTAssertTrue(retry.committed)
    XCTAssertEqual(
      retry.rows,
      [
        DeviceKitHardwareAdditionRow(node: 1, disposition: .alreadySupervised),
        DeviceKitHardwareAdditionRow(node: 2, disposition: .probeStarted(candidateCount: 2)),
      ])
    XCTAssertEqual(runtime.state(of: 2), .matching)
    XCTAssertTrue(transaction.finished)
  }

  private func populated(
    unrelated: Int
  ) -> (
    registry: DeviceKitRegistry, mirror: DeviceRootInventoryMirror,
    runtime: DeviceKitManagerRuntime
  ) {
    var registry = DeviceKitRegistry(nodeLimit: 4096)!
    var mirror = DeviceRootInventoryMirror()
    var runtime = DeviceKitManagerRuntime()
    let existing = (UInt64(1)...UInt64(unrelated)).map { registryNode($0) }
    mirrorExisting(existing, registry: &registry, mirror: &mirror)
    for node in existing {
      _ = runtime.nodeDiscovered(
        node: node.id, stableID: stableID(of: node), candidates: [], overrides: [], at: 1)
    }
    _ = runtime.drainLogs()
    return (registry, mirror, runtime)
  }

  /// Whole-hotplug publication scale shape: publishing one addition after an
  /// already-empty removal barrier must stay flat beside thousands of
  /// unrelated supervised devices. The candidate inventory is fixed input;
  /// unrelated registry population may not be scanned.
  func testHotplugPublicationBenchmarkAtRegistryScale() {
    let candidates = [vendorCandidate(), genericCandidate()]
    let iterations = 192
    func measure(_ unrelated: Int) -> UInt64 {
      var best = UInt64.max
      for _ in 0..<2 {
        var setup = populated(unrelated: unrelated)
        let additions = (UInt64(1)...UInt64(iterations)).map {
          registryNode(UInt64(unrelated) + $0)
        }
        var total = 0
        let start = Self.nanoseconds()
        for addition in additions {
          var transaction = DeviceKitHotplugReconciliation(
            plan: HardwareReconciliationPlan(additions: [addition]))!
          let outcome = transaction.start(
            runtime: &setup.runtime, mirror: &setup.mirror, registry: &setup.registry,
            discovery: input(candidates: candidates), at: 1_000)
          if outcome.publication?.committed == true { total += 1 }
        }
        let end = Self.nanoseconds()
        XCTAssertEqual(total, iterations)
        best = min(best, end - start)
      }
      return best
    }

    let small = measure(256)
    let large = measure(3_840)
    print(
      "DeviceKit hotplug publication benchmark: \(small) ns small, \(large) ns large for \(iterations) publications"
    )
    XCTAssertLessThanOrEqual(
      large, small * 4 + 10_000_000,
      "hotplug publication cost grew toward an unrelated-device scan at 4,096 nodes")
  }
}
