import TarwinDevice
import TarwinDeviceKit
import XCTest

#if canImport(Glibc)
  import Glibc
#else
  import Darwin
#endif

private enum HotplugCapabilityRecord: Equatable {
  case prepare(HardwareRemovalBatchCall)
  case stopRemoved(HardwareRemovalBatchCall)
  case probe(node: UInt64, package: String, driver: String)
  case stopDriver(node: UInt64)
  case restartScheduled(node: UInt64)
  case ping(process: DriverProcessKey, generation: UInt64)
  case arm(ManagerRestartTimer)
}

private final class HotplugCapabilityRecorder: DeviceKitHotplugShellCapabilities, @unchecked Sendable {
  private(set) var records: [HotplugCapabilityRecord] = []

  func invokePrepareForRemoval(_ call: HardwareRemovalBatchCall) {
    records.append(.prepare(call))
  }
  func invokeStopRemoved(_ call: HardwareRemovalBatchCall) {
    records.append(.stopRemoved(call))
  }
  func probe(node: UInt64, package: String, driver: String) {
    records.append(.probe(node: node, package: package, driver: driver))
  }
  func start(node: UInt64, restartOrdinal: UInt32) {}
  func suspendDriver(node: UInt64, target: NodePowerState) {}
  func resumeDriver(node: UInt64) {}
  func stopDriver(node: UInt64) { records.append(.stopDriver(node: node)) }
  func killDriver(node: UInt64) {}
  func restartScheduled(node: UInt64, afterMilliseconds: UInt64) {
    records.append(.restartScheduled(node: node))
  }
  func markUnavailable(node: UInt64) {}
  func reportUnmatched(node: UInt64) {}
  func sendPing(process: DriverProcessKey, generation: UInt64) {
    records.append(.ping(process: process, generation: generation))
  }
  func armRestartTimer(_ timer: ManagerRestartTimer) { records.append(.arm(timer)) }
}

private final class HotplugBenchmarkCapabilities: DeviceKitHotplugShellCapabilities, @unchecked Sendable {
  func invokePrepareForRemoval(_ call: HardwareRemovalBatchCall) {}
  func invokeStopRemoved(_ call: HardwareRemovalBatchCall) {}
  func probe(node: UInt64, package: String, driver: String) {}
  func start(node: UInt64, restartOrdinal: UInt32) {}
  func suspendDriver(node: UInt64, target: NodePowerState) {}
  func resumeDriver(node: UInt64) {}
  func stopDriver(node: UInt64) {}
  func killDriver(node: UInt64) {}
  func restartScheduled(node: UInt64, afterMilliseconds: UInt64) {}
  func markUnavailable(node: UInt64) {}
  func reportUnmatched(node: UInt64) {}
  func sendPing(process: DriverProcessKey, generation: UInt64) {}
  func armRestartTimer(_ timer: ManagerRestartTimer) {}
}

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
    var updates = DeviceKitDriverUpdateCenter()
    let addition = registryNode(1)
    let plan = mirror.planSnapshot([addition], registry: registry)!
    var transaction = DeviceKitHotplugReconciliation(plan: plan)!
    let pin = MatchOverridePolicy(
      origin: .certifiedDevicePolicy,
      overrides: [.pin(package: "generic-package", driver: "GenericNvme")])

    let start = transaction.start(
      runtime: &runtime, updates: &updates, mirror: &mirror, registry: &registry,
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
    XCTAssertEqual(updates.supervisedNodeCount, 1)
  }

  func testRemovalBarrierAtomicallyOrdersRetirementRegistryMutationAndAdditionProbe() {
    var registry = DeviceKitRegistry(nodeLimit: 16)!
    var mirror = DeviceRootInventoryMirror()
    var runtime = DeviceKitManagerRuntime()
    var updates = DeviceKitDriverUpdateCenter()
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
    updates.nodeDiscovered(1)
    updates.nodeDiscovered(2)
    XCTAssertEqual(updates.supervisedNodeCount, 2)

    let start = transaction.start(
      runtime: &runtime, updates: &updates, mirror: &mirror, registry: &registry,
      discovery: discovery, at: 10)
    XCTAssertEqual(start.calls.count, 1)
    XCTAssertNil(start.publication)
    XCTAssertEqual(start.calls.first?.step, .prepareForRemoval(node: 2))
    XCTAssertEqual(updates.supervisedNodeCount, 0)

    var outcome = transaction.complete(
      start.calls[0], result: .success(()), runtime: &runtime, updates: &updates, mirror: &mirror,
      registry: &registry, discovery: discovery, at: 11)
    guard case .issued(let second) = outcome.batch else {
      return XCTFail("first prepare did not issue the parent's prepare")
    }
    XCTAssertEqual(second.step, .prepareForRemoval(node: 1))
    XCTAssertNotNil(registry.node(1))
    XCTAssertNil(registry.node(3))

    outcome = transaction.complete(
      second, result: .success(()), runtime: &runtime, updates: &updates, mirror: &mirror,
      registry: &registry, discovery: discovery, at: 12)
    guard case .issued(let third) = outcome.batch else {
      return XCTFail("second prepare did not issue the leaf stop")
    }
    XCTAssertEqual(third.step, .stopRemoved(node: 2))

    outcome = transaction.complete(
      third, result: .success(()), runtime: &runtime, updates: &updates, mirror: &mirror,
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
      fourth, result: .success(()), runtime: &runtime, updates: &updates, mirror: &mirror,
      registry: &registry, discovery: discovery, at: 14)

    XCTAssertEqual(outcome.batch, .finished)
    XCTAssertTrue(transaction.finished)
    XCTAssertEqual(outcome.publication?.committed, true)
    XCTAssertNil(registry.node(1))
    XCTAssertNil(registry.node(2))
    XCTAssertEqual(registry.node(3)?.state, .matching)
    XCTAssertNil(runtime.state(of: 1))
    XCTAssertEqual(runtime.state(of: 3), .matching)
    XCTAssertEqual(updates.supervisedNodeCount, 1)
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

  func testShellExecutorPublishesImmediateAdditionExactlyOnce() {
    var registry = DeviceKitRegistry(nodeLimit: 16)!
    var mirror = DeviceRootInventoryMirror()
    var runtime = DeviceKitManagerRuntime()
    var updates = DeviceKitDriverUpdateCenter()
    let addition = registryNode(1)
    let plan = mirror.planSnapshot([addition], registry: registry)!
    let capabilities = HotplugCapabilityRecorder()
    var executor = DeviceKitHotplugShellExecutor(plan: plan, capabilities: capabilities)!
    let pin = MatchOverridePolicy(
      origin: .certifiedDevicePolicy,
      overrides: [.pin(package: "generic-package", driver: "GenericNvme")])

    let start = executor.start(
      runtime: &runtime, updates: &updates, mirror: &mirror, registry: &registry,
      discovery: input(policies: [stableID(of: addition): pin]), at: 100)

    XCTAssertTrue(start.publication?.committed == true)
    XCTAssertEqual(
      capabilities.records,
      [.probe(node: 1, package: "generic-package", driver: "GenericNvme")])
    XCTAssertEqual(registry.matchOverrides(for: 1), pin.overrides)
    XCTAssertTrue(executor.finished)
  }

  func testShellExecutorInvokesRemovalScriptBarrierAndLifecycleInOrder() {
    var registry = DeviceKitRegistry(nodeLimit: 16)!
    var mirror = DeviceRootInventoryMirror()
    var runtime = DeviceKitManagerRuntime()
    var updates = DeviceKitDriverUpdateCenter()
    let root = registryNode(1)
    let child = registryNode(2, parent: 1)
    mirrorExisting([root, child], registry: &registry, mirror: &mirror)
    _ = runtime.nodeDiscovered(
      node: 1, stableID: stableID(of: root), candidates: [vendorCandidate()], overrides: [], at: 1)
    _ = runtime.drainLogs()

    let addition = registryNode(3)
    let plan = mirror.planEvents(
      [.removed(1, .orderly), .added(addition)], registry: registry)!
    let capabilities = HotplugCapabilityRecorder()
    var executor = DeviceKitHotplugShellExecutor(plan: plan, capabilities: capabilities)!
    let pin = MatchOverridePolicy(
      origin: .certifiedDevicePolicy,
      overrides: [.pin(package: "generic-package", driver: "GenericNvme")])
    let discovery = input(policies: [stableID(of: addition): pin])

    let start = executor.start(
      runtime: &runtime, updates: &updates, mirror: &mirror, registry: &registry,
      discovery: discovery, at: 10)
    XCTAssertEqual(start.calls.count, 1)
    XCTAssertEqual(capabilities.records.count, 1)
    guard case .prepare(let first)? = capabilities.records.first else {
      return XCTFail("expected first prepare invocation")
    }
    XCTAssertEqual(first.step, .prepareForRemoval(node: 2))

    var outcome = executor.complete(
      first, result: .success(()), runtime: &runtime, updates: &updates, mirror: &mirror,
      registry: &registry, discovery: discovery, at: 11)
    guard case .issued(let second) = outcome.batch else {
      return XCTFail("first prepare did not issue parent prepare")
    }
    outcome = executor.complete(
      second, result: .success(()), runtime: &runtime, updates: &updates, mirror: &mirror,
      registry: &registry, discovery: discovery, at: 12)
    guard case .issued(let third) = outcome.batch else {
      return XCTFail("second prepare did not issue leaf stop")
    }
    outcome = executor.complete(
      third, result: .success(()), runtime: &runtime, updates: &updates, mirror: &mirror,
      registry: &registry, discovery: discovery, at: 13)
    guard case .issued(let fourth) = outcome.batch else {
      return XCTFail("leaf stop did not issue root stop")
    }
    outcome = executor.complete(
      fourth, result: .success(()), runtime: &runtime, updates: &updates, mirror: &mirror,
      registry: &registry, discovery: discovery, at: 14)

    XCTAssertEqual(outcome.batch, .finished)
    XCTAssertTrue(executor.finished)
    XCTAssertEqual(capabilities.records.count, 6)
    guard case .prepare = capabilities.records[0],
      case .prepare = capabilities.records[1],
      case .stopRemoved(let stopChild) = capabilities.records[2],
      case .stopRemoved(let stopRoot) = capabilities.records[3]
    else { return XCTFail("removal calls were not invoked in script order") }
    XCTAssertEqual(stopChild.step, .stopRemoved(node: 2))
    XCTAssertEqual(stopRoot.step, .stopRemoved(node: 1))
    XCTAssertEqual(capabilities.records[4], .stopDriver(node: 1))
    XCTAssertEqual(
      capabilities.records[5],
      .probe(node: 3, package: "generic-package", driver: "GenericNvme"))
  }

  func testShellExecutorRetryRetiresStaleAnswerAndFailureStillAdvancesRemoval() {
    var registry = DeviceKitRegistry(nodeLimit: 16)!
    var mirror = DeviceRootInventoryMirror()
    var runtime = DeviceKitManagerRuntime()
    var updates = DeviceKitDriverUpdateCenter()
    let root = registryNode(1)
    mirrorExisting([root], registry: &registry, mirror: &mirror)
    let plan = mirror.planEvents([.removed(1, .surprise)], registry: registry)!
    let capabilities = HotplugCapabilityRecorder()
    var executor = DeviceKitHotplugShellExecutor(plan: plan, capabilities: capabilities)!
    let discovery = input()

    let start = executor.start(
      runtime: &runtime, updates: &updates, mirror: &mirror, registry: &registry,
      discovery: discovery, at: 20)
    guard let first = start.calls.first else { return XCTFail("expected stop call") }
    guard let retry = executor.retry(first) else { return XCTFail("expected retokened retry") }
    XCTAssertNotEqual(retry, first)
    XCTAssertEqual(capabilities.records.count, 2)

    let recordsBeforeStale = capabilities.records
    let stale = executor.complete(
      first, result: .success(()), runtime: &runtime, updates: &updates, mirror: &mirror,
      registry: &registry, discovery: discovery, at: 21)
    XCTAssertEqual(stale.batch, .rejected(.staleCall))
    XCTAssertEqual(capabilities.records, recordsBeforeStale)

    let outcome = executor.complete(
      retry, result: .failure(.deviceNotResponding), runtime: &runtime, updates: &updates, mirror: &mirror,
      registry: &registry, discovery: discovery, at: 22)
    XCTAssertEqual(outcome.batch, .finished)
    XCTAssertEqual(executor.failures.count, 1)
    XCTAssertEqual(executor.failures.first?.step, .stopRemoved(node: 1))
    XCTAssertNil(registry.node(1), "driver failure must never veto physical removal")
    XCTAssertTrue(executor.finished)
  }

  func testShellExecutorPublicationRetryDoesNotRepeatLifecycleEffects() {
    var registry = DeviceKitRegistry(nodeLimit: 16)!
    var mirror = DeviceRootInventoryMirror()
    var runtime = DeviceKitManagerRuntime()
    var updates = DeviceKitDriverUpdateCenter()
    let addition = registryNode(1)
    let plan = mirror.planSnapshot([addition], registry: registry)!
    let capabilities = HotplugCapabilityRecorder()
    var executor = DeviceKitHotplugShellExecutor(plan: plan, capabilities: capabilities)!
    let malformed = MatchOverridePolicy(
      origin: .certifiedDevicePolicy,
      overrides: [
        .pin(package: "vendor-package", driver: "VendorNvme"),
        .pin(package: "vendor-package", driver: "VendorNvme"),
      ])
    let stable = stableID(of: addition)

    let rejected = executor.start(
      runtime: &runtime, updates: &updates, mirror: &mirror, registry: &registry,
      discovery: input(policies: [stable: malformed]), at: 30)
    XCTAssertEqual(rejected.publication?.policyFailure?.phase, .validation)
    XCTAssertTrue(capabilities.records.isEmpty)
    XCTAssertFalse(executor.finished)

    let corrected = executor.publish(
      mirror: &mirror, registry: &registry, runtime: &runtime, updates: &updates,
      discovery: input(), at: 31)
    XCTAssertTrue(corrected.committed)
    XCTAssertEqual(
      capabilities.records,
      [.probe(node: 1, package: "vendor-package", driver: "VendorNvme")])
    XCTAssertTrue(executor.finished)

    let repeated = executor.publish(
      mirror: &mirror, registry: &registry, runtime: &runtime, updates: &updates,
      discovery: input(), at: 32)
    XCTAssertTrue(repeated.lifecycle.isEmpty)
    XCTAssertEqual(capabilities.records.count, 1)
  }

  func testPublishBeforeTheRemovalBarrierIsInert() {
    var registry = DeviceKitRegistry(nodeLimit: 16)!
    var mirror = DeviceRootInventoryMirror()
    var runtime = DeviceKitManagerRuntime()
    var updates = DeviceKitDriverUpdateCenter()
    let root = registryNode(1)
    mirrorExisting([root], registry: &registry, mirror: &mirror)
    let addition = registryNode(2)
    let plan = mirror.planEvents(
      [.removed(1, .surprise), .added(addition)], registry: registry)!
    var transaction = DeviceKitHotplugReconciliation(plan: plan)!
    let discovery = input()
    _ = transaction.start(
      runtime: &runtime, updates: &updates, mirror: &mirror, registry: &registry,
      discovery: discovery, at: 10)

    let early = transaction.publish(
      mirror: &mirror, registry: &registry, runtime: &runtime, updates: &updates,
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
    var updates = DeviceKitDriverUpdateCenter()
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
      runtime: &runtime, updates: &updates, mirror: &mirror, registry: &registry,
      discovery: discovery, at: 15)
    XCTAssertEqual(start.calls.count, 1)

    let outcome = transaction.complete(
      start.calls[0], result: .success(()), runtime: &runtime, updates: &updates, mirror: &mirror,
      registry: &registry, discovery: discovery, at: 16)

    XCTAssertEqual(outcome.batch, .finished)
    XCTAssertEqual(outcome.publication?.policyFailure?.phase, .validation)
    XCTAssertNil(registry.node(1), "physical removal waited on addition policy")
    XCTAssertFalse(mirror.nodes.contains(1))
    XCTAssertNil(registry.node(2), "addition was published without valid policy")
    XCTAssertEqual(updates.supervisedNodeCount, 0)
    XCTAssertFalse(transaction.finished)

    let corrected = transaction.publish(
      mirror: &mirror, registry: &registry, runtime: &runtime, updates: &updates,
      discovery: input(), at: 17)
    XCTAssertTrue(corrected.committed)
    XCTAssertEqual(registry.node(2)?.state, .matching)
    XCTAssertEqual(updates.supervisedNodeCount, 1)
    XCTAssertTrue(transaction.finished)
  }

  func testMalformedPolicyFailsClosedBeforeAnyAdditionMutationAndCanBeCorrected() {
    var registry = DeviceKitRegistry(nodeLimit: 16)!
    var mirror = DeviceRootInventoryMirror()
    var runtime = DeviceKitManagerRuntime()
    var updates = DeviceKitDriverUpdateCenter()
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
      mirror: &mirror, registry: &registry, runtime: &runtime, updates: &updates,
      discovery: input(policies: [stable: malformed]), at: 20)

    XCTAssertEqual(rejected.policyFailure?.node, 1)
    XCTAssertEqual(rejected.policyFailure?.stableID, stable)
    XCTAssertEqual(rejected.policyFailure?.phase, .validation)
    XCTAssertEqual(rejected.policyFailure?.rejection, .duplicateOverride)
    XCTAssertFalse(rejected.committed)
    XCTAssertNil(registry.node(1))
    XCTAssertFalse(mirror.nodes.contains(1))
    XCTAssertNil(runtime.state(of: 1))
    XCTAssertEqual(updates.supervisedNodeCount, 0)
    XCTAssertFalse(transaction.finished)

    let corrected = transaction.publish(
      mirror: &mirror, registry: &registry, runtime: &runtime, updates: &updates,
      discovery: input(), at: 21)
    XCTAssertTrue(corrected.committed)
    XCTAssertEqual(registry.node(1)?.state, .matching)
    XCTAssertEqual(updates.supervisedNodeCount, 1)
    XCTAssertTrue(transaction.finished)
  }

  func testPartialRegistryCommitIsExactAndRetryable() {
    var registry = DeviceKitRegistry(nodeLimit: 2)!
    var mirror = DeviceRootInventoryMirror()
    var runtime = DeviceKitManagerRuntime()
    var updates = DeviceKitDriverUpdateCenter()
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
      mirror: &mirror, registry: &registry, runtime: &runtime, updates: &updates,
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
      mirror: &mirror, registry: &registry, runtime: &runtime, updates: &updates,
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
    runtime: DeviceKitManagerRuntime, updates: DeviceKitDriverUpdateCenter
  ) {
    var registry = DeviceKitRegistry(nodeLimit: 4096)!
    var mirror = DeviceRootInventoryMirror()
    var runtime = DeviceKitManagerRuntime()
    var updates = DeviceKitDriverUpdateCenter()
    let existing = (UInt64(1)...UInt64(unrelated)).map { registryNode($0) }
    mirrorExisting(existing, registry: &registry, mirror: &mirror)
    for node in existing {
      _ = runtime.nodeDiscovered(
        node: node.id, stableID: stableID(of: node), candidates: [], overrides: [], at: 1)
      updates.nodeDiscovered(node.id)
    }
    _ = runtime.drainLogs()
    return (registry, mirror, runtime, updates)
  }

  private func measureShellExecutorFanout(_ count: Int) -> Double {
    let removals = (UInt64(1)...UInt64(count)).map {
      HardwareRemovalPlan(
        root: $0, ordering: .surprise, script: [.stopRemoved(node: $0)])
    }
    let plan = HardwareReconciliationPlan(removals: removals)
    let discovery = DeviceKitHotplugDiscoveryInput(
      driverAPIWindowEnd: DriverAPICatalog.firstVersion)
    var registry = DeviceKitRegistry(nodeLimit: 16)!
    var mirror = DeviceRootInventoryMirror()
    var runtime = DeviceKitManagerRuntime()
    var updates = DeviceKitDriverUpdateCenter()
    let capabilities = HotplugBenchmarkCapabilities()
    let rounds = max(1, 8_192 / count)
    var best = UInt64.max
    for _ in 0..<10 {
      let start = Self.nanoseconds()
      for _ in 0..<rounds {
        var executor = DeviceKitHotplugShellExecutor(
          plan: plan, capabilities: capabilities)!
        let outcome = executor.start(
          runtime: &runtime, updates: &updates, mirror: &mirror, registry: &registry,
          discovery: discovery, at: 1)
        if outcome.calls.count != count { XCTFail("missing fan-out invocation") }
      }
      best = min(best, Self.nanoseconds() - start)
    }
    return Double(best) / Double(rounds) / Double(count)
  }

  /// The shell adapter's fan-out over independent hot-unplug subtrees is
  /// indexed work proportional to the batch, not a scan or quadratic pairing
  /// of calls. Compare cost per invoked removal call at small and large
  /// batch widths.
  func testHotplugShellExecutorFanoutIsLinear() {
    _ = measureShellExecutorFanout(64)
    let small = measureShellExecutorFanout(64)
    let large = measureShellExecutorFanout(4_096)
    print(
      "DeviceKit hotplug shell fanout: \(small) ns/call at 64, \(large) ns/call at 4096")
    XCTAssertLessThan(large, small * 4)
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
            runtime: &setup.runtime, updates: &setup.updates, mirror: &setup.mirror,
            registry: &setup.registry, discovery: input(candidates: candidates), at: 1_000)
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
