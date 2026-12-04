import TarwinDeviceKit
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private func packageEntry(
  name: String = "NvmeX", offers: [String] = ["Block"],
  matches: [MatchDictionary]? = nil, processModel: DriverProcessModel = .perDevice
) -> DriverManifestEntry {
  DriverManifestEntry(
    name: name, executable: "\(name).Main",
    matchDictionaries: matches ?? [
      MatchDictionary(forms: [("pci.vendor", .scalar(.u64(0x1e0f)))], score: 800)!
    ],
    familiesOffered: offers, familiesUsed: [],
    power: DriverPowerCapabilities(runtimeIdleMilliseconds: 50),
    processModel: processModel)
}

private func manifest(
  license: String = "GPL-3.0-or-later", drivers: [DriverManifestEntry]? = nil
) -> DriverPackageManifest {
  DriverPackageManifest(
    isDriverKind: true, modulesAreDriverProfile: true,
    hasSourceReproducibilityRecord: true,
    deviceKit: DriverAPIVersion(year: 26, month: 11)!, license: license,
    drivers: drivers ?? [packageEntry()])
}

final class DriverPackageValidationTests: XCTestCase {
  func testValidPackageAndSignatureAdmission() {
    XCTAssertEqual(validateDriverPackage(manifest()), [])
    XCTAssertEqual(
      admitDriverSignature(.pipeline, developerMode: false, deviceSelectedForDevelopment: false),
      .accept)
    XCTAssertEqual(
      admitDriverSignature(.makerPipeline, developerMode: false, deviceSelectedForDevelopment: false),
      .accept)
    XCTAssertEqual(
      admitDriverSignature(.development, developerMode: false, deviceSelectedForDevelopment: true),
      .refuseDevelopmentOnCertifiedDevice)
    XCTAssertEqual(
      admitDriverSignature(.development, developerMode: true, deviceSelectedForDevelopment: false),
      .refuseDevelopmentNotSelected)
    XCTAssertEqual(
      admitDriverSignature(.development, developerMode: true, deviceSelectedForDevelopment: true),
      .accept)
  }

  func testManifestRequirementsAndDriverEntryValidation() {
    XCTAssertEqual(
      validateDriverPackage(manifest(license: "MIT")), [.licenseNotGPLv3])
    XCTAssertEqual(
      validateDriverPackage(
        manifest(drivers: [packageEntry(matches: [])])), [.noMatchDictionaries])
    let duplicateNames = manifest(drivers: [packageEntry(name: "One"), packageEntry(name: "One")])
    XCTAssertEqual(validateDriverPackage(duplicateNames), [.duplicateDriverName])
    let noDrivers = DriverPackageManifest(
      isDriverKind: true, modulesAreDriverProfile: true,
      hasSourceReproducibilityRecord: true,
      deviceKit: DriverAPIVersion(year: 26, month: 11)!,
      license: "GPL-3.0-only", drivers: [])
    XCTAssertEqual(validateDriverPackage(noDrivers), [.noDrivers])
  }

  func testSharedProcessModelIsForbiddenForGpuAndDisplayOnly() {
    XCTAssertEqual(
      validateDriverPackage(
        manifest(drivers: [packageEntry(offers: ["Gpu"], processModel: .shared)])),
      [.sharedModelForbiddenByFamily])
    XCTAssertEqual(
      validateDriverPackage(
        manifest(drivers: [packageEntry(offers: ["Display"], processModel: .shared)])),
      [.sharedModelForbiddenByFamily])
    XCTAssertEqual(
      validateDriverPackage(
        manifest(drivers: [packageEntry(offers: ["Block"], processModel: .shared)])), [])
  }

  func testOnDemandInstallConsentRule() {
    XCTAssertTrue(peripheralInstallRequiresUserConsent(isGenericClassDriver: false))
    XCTAssertFalse(peripheralInstallRequiresUserConsent(isGenericClassDriver: true))
  }
}

final class FamilyAuthorityTests: XCTestCase {
  private func node(properties: [String: PropertyValue] = [:]) -> NodeInfo {
    NodeInfo(
      id: 1, stableID: StableNodeID(high: 0, low: 1), name: "device", provider: 0,
      families: [], properties: properties, state: .running, powerState: .on, driver: nil)
  }

  func testKernelOnlyAndSystemServiceFamilies() {
    let n = node()
    XCTAssertEqual(FamilyAuthority.evaluate(family: "Block", node: n, principal: .kernel), .allow)
    XCTAssertEqual(
      FamilyAuthority.evaluate(family: "Block", node: n, principal: .systemService(.power)),
      .refuse(.clientRefusedNotAuthorized))
    XCTAssertEqual(
      FamilyAuthority.evaluate(family: "Display", node: n, principal: .systemService(.mosaicDisplay)),
      .allow)
    XCTAssertEqual(
      FamilyAuthority.evaluate(family: "Display", node: n, principal: .systemService(.audio)),
      .refuse(.clientRefusedNotAuthorized))
    XCTAssertEqual(
      FamilyAuthority.evaluate(family: "Battery", node: n, principal: .systemService(.power)),
      .allow)
    for family in ["Camera", "CameraSensor", "ImageSignalProcessor"] {
      XCTAssertEqual(
        FamilyAuthority.evaluate(family: family, node: n, principal: .systemService(.camera)),
        .allow)
      XCTAssertEqual(
        FamilyAuthority.evaluate(
          family: family, node: n,
          principal: .application(grants: [], userConsent: true)),
        .refuse(.clientRefusedNotAuthorized))
    }
  }

  func testKMetalFamiliesRequireKMetalsEntitlementDecision() {
    let n = node()
    XCTAssertEqual(
      FamilyAuthority.evaluate(family: "Gpu", node: n, principal: .kmetal(entitlementSatisfied: true)),
      .allow)
    XCTAssertEqual(
      FamilyAuthority.evaluate(family: "Gpu", node: n, principal: .kmetal(entitlementSatisfied: false)),
      .refuse(.clientRefusedNotAuthorized))
    XCTAssertEqual(
      FamilyAuthority.evaluate(family: "VideoEngine", node: n, principal: .kernel),
      .refuse(.clientRefusedNotAuthorized))
  }

  func testDriverConsumedBusAndPlatformFamiliesRequireDeclaredUse() {
    let n = node()
    XCTAssertEqual(
      FamilyAuthority.evaluate(family: "I2C", node: n, principal: .driver(declaredUse: true)),
      .allow)
    XCTAssertEqual(
      FamilyAuthority.evaluate(family: "I2C", node: n, principal: .driver(declaredUse: false)),
      .refuse(.clientRefusedNotAuthorized))
    XCTAssertEqual(
      FamilyAuthority.evaluate(family: "PowerDomain", node: n, principal: .driver(declaredUse: true)),
      .allow)
    XCTAssertEqual(
      FamilyAuthority.evaluate(family: "PowerDomain", node: n, principal: .systemService(.power)),
      .refuse(.clientRefusedNotAuthorized))
  }

  func testApplicationDeviceAccessRequiresExactGrantAndConsent() {
    let n = node(properties: ["usb.vendor": .u64(0x1234), "usb.product": .u64(0xabcd)])
    let grant = DeviceAccessGrant(vendor: 0x1234, product: 0xabcd)
    XCTAssertEqual(
      FamilyAuthority.evaluate(
        family: "UsbDevice", node: n,
        principal: .application(grants: [grant], userConsent: true)), .allow)
    XCTAssertEqual(
      FamilyAuthority.evaluate(
        family: "UsbDevice", node: n,
        principal: .application(grants: [grant], userConsent: false)),
      .refuse(.clientRefusedNotAuthorized))
    XCTAssertEqual(
      FamilyAuthority.evaluate(
        family: "Serial", node: n,
        principal: .application(
          grants: [DeviceAccessGrant(vendor: 0x1234, product: 0xdcba)], userConsent: true)),
      .refuse(.clientRefusedNotAuthorized))
    // A class driver with a declared use may connect to UsbDevice without the
    // application device-access consent path.
    XCTAssertEqual(
      FamilyAuthority.evaluate(family: "UsbDevice", node: n, principal: .driver(declaredUse: true)),
      .allow)
  }

  func testUnknownFamilyAndMissingIdentityFailClosed() {
    let n = node()
    XCTAssertEqual(
      FamilyAuthority.evaluate(family: "FutureFamily", node: n, principal: .kernel),
      .refuse(.clientRefusedNotAuthorized))
    XCTAssertEqual(
      FamilyAuthority.evaluate(
        family: "UsbDevice", node: n,
        principal: .application(
          grants: [DeviceAccessGrant(vendor: 1, product: 1)], userConsent: true)),
      .refuse(.clientRefusedNotAuthorized))
  }
}

final class RemovalSequencingTests: XCTestCase {
  private func registryWithTree() -> DeviceKitRegistry {
    var registry = DeviceKitRegistry()!
    func insert(_ id: UInt64, provider: UInt64) {
      XCTAssertNil(registry.insert(
        id: id, stableID: StableNodeID(high: 0, low: id), name: "n\(id)",
        provider: provider, properties: [:]))
    }
    insert(1, provider: 0)
    insert(2, provider: 1)
    insert(3, provider: 2)
    insert(4, provider: 2)
    insert(5, provider: 1)
    return registry
  }

  func testOrderlyRemovalIsTwoLeafToRootPhases() {
    let registry = registryWithTree()
    XCTAssertEqual(registry.removalOrder(root: 2), [3, 4, 2])
    XCTAssertEqual(
      registry.removalScript(root: 2, ordering: .orderly),
      [
        .prepareForRemoval(node: 3), .prepareForRemoval(node: 4), .prepareForRemoval(node: 2),
        .stopRemoved(node: 3), .stopRemoved(node: 4), .stopRemoved(node: 2),
      ])
  }

  func testSurpriseRemovalSkipsPrepareAndUnknownRootHasNoScript() {
    let registry = registryWithTree()
    XCTAssertEqual(
      registry.removalScript(root: 1, ordering: .surprise),
      [
        .stopRemoved(node: 3), .stopRemoved(node: 4), .stopRemoved(node: 2),
        .stopRemoved(node: 5), .stopRemoved(node: 1),
      ])
    XCTAssertEqual(registry.removalOrder(root: 99), [])
    XCTAssertEqual(registry.removalScript(root: 99, ordering: .orderly), [])
  }

  private func makeExecution(root: UInt64 = 2, ordering: RemovalOrdering = .orderly)
    -> HardwareRemovalExecution
  {
    let registry = registryWithTree()
    return HardwareRemovalExecution(
      plan: HardwareRemovalPlan(
        root: root, ordering: ordering,
        script: registry.removalScript(root: root, ordering: ordering)))
  }

  func testRemovalExecutionSerializesTheScriptWithExactCallTokens() {
    var execution = makeExecution()
    let first = try! XCTUnwrap(execution.start())
    XCTAssertEqual(first.step, .prepareForRemoval(node: 3))
    XCTAssertEqual(first.generation, 1)
    // Starting again is idempotent while that asynchronous call is alive.
    XCTAssertEqual(execution.start(), first)

    guard case .issued(let second) = execution.complete(first, result: .success(())) else {
      return XCTFail("the second removal step was not issued")
    }
    XCTAssertEqual(second.step, .prepareForRemoval(node: 4))
    var current = second
    var issued: [RemovalStep] = []
    while true {
      switch execution.complete(current, result: .success(())) {
      case .issued(let next):
        issued.append(next.step)
        current = next
      case .finished:
        XCTAssertEqual(
          issued,
          [
            .prepareForRemoval(node: 2),
            .stopRemoved(node: 3), .stopRemoved(node: 4), .stopRemoved(node: 2),
          ])
        XCTAssertTrue(execution.finished)
        XCTAssertEqual(execution.completedCount, 6)
        XCTAssertTrue(execution.failures.isEmpty)
        return
      case .rejected(let rejection):
        return XCTFail("an exact completion was rejected: \(rejection)")
      }
    }
  }

  func testRemovalExecutionRejectsStaleAndForeignAnswers() {
    var execution = makeExecution()
    let first = try! XCTUnwrap(execution.start())
    let retry = try! XCTUnwrap(execution.retryCurrent())
    XCTAssertEqual(retry.step, first.step)
    XCTAssertNotEqual(retry.generation, first.generation)
    XCTAssertEqual(
      execution.complete(first, result: .success(())),
      .rejected(.staleCall))
    XCTAssertEqual(execution.current, retry)
    XCTAssertEqual(
      execution.complete(
        RemovalDriverCall(generation: retry.generation, step: .stopRemoved(node: 3)),
        result: .success(())),
      .rejected(.unknownCall))
    XCTAssertEqual(execution.current, retry)
    XCTAssertEqual(execution.completedCount, 0)
  }

  func testRemovalFailuresAreOwnedExactlyAndDoNotVetoRemoval() {
    var execution = makeExecution()
    var call = try! XCTUnwrap(execution.start())
    guard case .issued(let second) = execution.complete(
      call, result: .failure(.invalidRequest("driver refused preparation")))
    else { return XCTFail("a failed preparation blocked the removal") }
    call = second
    while case .issued(let next) = execution.complete(call, result: .success(())) {
      call = next
    }
    XCTAssertTrue(execution.finished)
    XCTAssertEqual(execution.failures.count, 1)
    XCTAssertEqual(execution.failures.first?.step, .prepareForRemoval(node: 3))
    XCTAssertEqual(execution.failures.first?.error, .invalidRequest("driver refused preparation"))

    var stopFailure = makeExecution(ordering: .surprise)
    call = try! XCTUnwrap(stopFailure.start())
    guard case .issued = stopFailure.complete(
      call, result: .failure(.deviceNotResponding))
    else { return XCTFail("a failed stop blocked the surprise removal") }
    XCTAssertEqual(stopFailure.failures.first?.step, .stopRemoved(node: 3))
    XCTAssertEqual(stopFailure.failures.first?.error, .deviceNotResponding)
  }

  func testRemovalFailureDiagnosticsAreBounded() {
    var execution = makeExecution()
    let call = try! XCTUnwrap(execution.start())
    let long = String(repeating: "x", count: 1_000)
    _ = execution.complete(call, result: .failure(.unsupported(long)))
    guard case .unsupported(let text) = execution.failures.first?.error else {
      return XCTFail("the failure was not recorded")
    }
    XCTAssertEqual(text.count, 256)
  }

  private func removalPlan(
    root: UInt64, ordering: RemovalOrdering = .orderly
  ) -> HardwareRemovalPlan {
    let registry = registryWithTree()
    return HardwareRemovalPlan(
      root: root, ordering: ordering,
      script: registry.removalScript(root: root, ordering: ordering))
  }

  func testRemovalBatchRunsIndependentSubtreesConcurrentlyWithGlobalTokens() {
    var batch = try! XCTUnwrap(
      HardwareRemovalBatchExecution(removals: [
        removalPlan(root: 2), removalPlan(root: 5, ordering: .surprise),
      ]))
    let calls = batch.start()
    XCTAssertEqual(calls.count, 2)
    XCTAssertEqual(calls[0].root, 2)
    XCTAssertEqual(calls[0].step, .prepareForRemoval(node: 3))
    XCTAssertEqual(calls[1].root, 5)
    XCTAssertEqual(calls[1].step, .stopRemoved(node: 5))
    XCTAssertNotEqual(calls[0].generation, calls[1].generation)
    // Starting again is an inventory of the live calls, not duplicated work.
    XCTAssertEqual(batch.start(), calls)

    guard case .issued(let second) = batch.complete(calls[0], result: .success(())) else {
      return XCTFail("the first subtree did not advance")
    }
    XCTAssertEqual(second.root, 2)
    XCTAssertEqual(second.step, .prepareForRemoval(node: 4))
    XCTAssertEqual(batch.outstandingCalls, [second, calls[1]])
    XCTAssertEqual(
      batch.complete(calls[1], result: .success(())),
      .subtreeFinished(root: 5))
    XCTAssertFalse(batch.finished)

    var current = second
    while true {
      switch batch.complete(current, result: .success(())) {
      case .issued(let next): current = next
      case .finished:
        XCTAssertTrue(batch.finished)
        XCTAssertEqual(batch.completedCount, 7)
        XCTAssertTrue(batch.failures.isEmpty)
        XCTAssertEqual(batch.executions[0].completedCount, 6)
        XCTAssertEqual(batch.executions[1].completedCount, 1)
        return
      case .subtreeFinished(let root):
        return XCTFail("unexpected extra subtree completion for \(root)")
      case .rejected(let rejection):
        return XCTFail("an exact batch completion was rejected: \(rejection)")
      }
    }
  }

  func testRemovalBatchRetriesTransportLossAndRejectsStaleAnswers() {
    var batch = try! XCTUnwrap(
      HardwareRemovalBatchExecution(removals: [
        removalPlan(root: 2), removalPlan(root: 5, ordering: .surprise),
      ]))
    let calls = batch.start()
    let first = calls[0]
    let retry = try! XCTUnwrap(batch.retry(first))
    XCTAssertEqual(retry.root, first.root)
    XCTAssertEqual(retry.step, first.step)
    XCTAssertNotEqual(retry.generation, first.generation)
    XCTAssertEqual(
      batch.complete(first, result: .success(())),
      .rejected(.staleCall))
    XCTAssertEqual(batch.outstandingCalls[0], retry)
    XCTAssertEqual(
      batch.complete(
        HardwareRemovalBatchCall(
          generation: retry.generation, root: 5, step: .stopRemoved(node: 5)),
        result: .success(())),
      .rejected(.unknownCall))
    XCTAssertEqual(batch.completedCount, 0)
    // The exact retried call still advances its own subtree.
    guard case .issued(let next) = batch.complete(retry, result: .success(())) else {
      return XCTFail("the exact retried batch call was not accepted")
    }
    XCTAssertEqual(next.step, .prepareForRemoval(node: 4))
  }

  func testRemovalBatchFailuresCarryTheirExactSubtreeAndDoNotVetoPeers() {
    var batch = try! XCTUnwrap(
      HardwareRemovalBatchExecution(removals: [
        removalPlan(root: 2), removalPlan(root: 5, ordering: .surprise),
      ]))
    let calls = batch.start()
    guard case .issued = batch.complete(
      calls[0], result: .failure(.deviceNotResponding))
    else { return XCTFail("a failed preparation vetoed its subtree") }
    XCTAssertEqual(batch.failures.count, 1)
    XCTAssertEqual(batch.failures.first?.root, 2)
    XCTAssertEqual(batch.failures.first?.step, .prepareForRemoval(node: 3))
    XCTAssertEqual(batch.failures.first?.error, .deviceNotResponding)
    XCTAssertEqual(
      batch.complete(calls[1], result: .success(())),
      .subtreeFinished(root: 5))
    XCTAssertFalse(batch.finished)
  }

  func testRemovalBatchRejectsDuplicateRootsAndEmptyScriptsFinishImmediately() {
    let empty = HardwareRemovalPlan(root: 99, ordering: .orderly, script: [])
    let batch = try! XCTUnwrap(HardwareRemovalBatchExecution(removals: [empty]))
    XCTAssertTrue(batch.finished)
    XCTAssertEqual(batch.start(), [])
    XCTAssertNil(
      HardwareRemovalBatchExecution(removals: [
        removalPlan(root: 2), removalPlan(root: 2),
      ]))
    XCTAssertNil(
      HardwareRemovalBatchExecution(removals: [
        removalPlan(root: 2),
        HardwareRemovalPlan(root: 99, ordering: .surprise, script: [.stopRemoved(node: 3)]),
      ]))
  }

  private static func nanoseconds() -> UInt64 {
    var time = timespec()
    clock_gettime(CLOCK_MONOTONIC, &time)
    return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
  }

  private func wideRemovalBatch(_ subtrees: UInt64, scriptLength: Int)
    -> HardwareRemovalBatchExecution
  {
    let removals = (UInt64(1)...subtrees).map { root in
      HardwareRemovalPlan(
        root: root, ordering: .surprise,
        script: (0..<scriptLength).map { .stopRemoved(node: root &* 1_000 &+ UInt64($0)) })
    }
    var batch = HardwareRemovalBatchExecution(removals: removals)!
    _ = batch.start()
    return batch
  }

  private func measureRemovalCompletion(population: UInt64, iterations: Int) -> UInt64 {
    var batch = wideRemovalBatch(population, scriptLength: iterations + 2)
    var call = batch.outstandingCalls[0]
    let start = Self.nanoseconds()
    for _ in 0..<iterations {
      guard case .issued(let next) = batch.complete(call, result: .success(())) else {
        XCTFail("the benchmark subtree ended early")
        return 0
      }
      call = next
    }
    return Self.nanoseconds() - start
  }

  func testRemovalBatchCompletionCostDoesNotGrowWithUnrelatedSubtrees() {
    let iterations = 128
    // Warm both shapes before measuring; shared-builder noise dwarfs one
    // short sample, while the comparison still catches a scan of unrelated
    // independent removals.
    _ = measureRemovalCompletion(population: 16, iterations: 16)
    _ = measureRemovalCompletion(population: 2_048, iterations: 16)
    let small = measureRemovalCompletion(population: 16, iterations: iterations)
    let large = measureRemovalCompletion(population: 2_048, iterations: iterations)
    print("removal batch completion benchmark: \(small) ns beside 16, \(large) ns beside 2,048 for \(iterations) completions")
    XCTAssertLessThanOrEqual(
      large, small * 4 + 2_000_000,
      "batch completion cost grew toward a scan of unrelated removal subtrees")
  }
}
