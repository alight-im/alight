import TarwinDeviceKit
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private func launchMatchDictionary() -> MatchDictionary {
  MatchDictionary(forms: [(key: "pci.vendor", form: .scalar(.u64(0x1af4)))], score: 100)!
}

private func launchManifest(
  model: DriverProcessModel = .perDevice,
  offered: [String] = ["Block"],
  used: [String] = [],
  api: DriverAPIVersion = DriverAPIVersion(year: 26, month: 11)!,
  firmware: [DriverFirmwareResource] = [DriverFirmwareResource(path: "firmware/device.bin")],
  license: String = "GPL-3.0-or-later"
) -> DriverPackageManifest {
  DriverPackageManifest(
    isDriverKind: true, modulesAreDriverProfile: true,
    hasSourceReproducibilityRecord: true, deviceKit: api, license: license,
    drivers: [
      DriverManifestEntry(
        name: "driver", executable: "driver-module",
        matchDictionaries: [launchMatchDictionary()], familiesOffered: offered,
        familiesUsed: used,
        power: DriverPowerCapabilities(runtimeIdleMilliseconds: 20),
        processModel: model)
    ], firmware: firmware)
}

private func planLaunch(
  registry: inout DriverProcessRegistry,
  manifest: DriverPackageManifest,
  node: UInt64,
  requiresSlot: Bool = true,
  slot: DriverSlotGrant? = nil,
  endpoints: [DriverFamilyEndpointGrant] = [],
  restartStateBytes: UInt64 = 4096,
  processIdentity: UInt64 = 77,
  windowEnd: DriverAPIVersion = DriverAPIVersion(year: 26, month: 11)!,
  cpuHasMTE: Bool = true,
  synchronousMTEEnabled: Bool = true
) -> DriverLaunchPlanning {
  planDriverLaunch(
    registry: &registry,
    package: "com.example.driver",
    manifest: manifest,
    driverName: "driver",
    node: node,
    requiresSlot: requiresSlot,
    slot: slot,
    familyEndpoints: endpoints,
    restartStateBytes: restartStateBytes,
    jobPolicy: DriverJobPolicy(memoryLimitBytes: 4 * 1024 * 1024, threadLimit: 8, killOnClose: true),
    processIdentity: processIdentity,
    windowEnd: windowEnd,
    cpuHasMTE: cpuHasMTE,
    synchronousMTEEnabled: synchronousMTEEnabled)
}

private func rejections(of result: DriverLaunchPlanning) -> [DriverLaunchRejection] {
  guard case .rejected(let rejections) = result else {
    XCTFail("expected launch rejection, got \(result)")
    return []
  }
  return rejections
}

final class DeviceKitLaunchTests: XCTestCase {
  func testPerDeviceHardwareLaunchComposesJobSandboxAndProcessKey() {
    var registry = DriverProcessRegistry()
    let slot = DriverSlotGrant(node: 7, group: 3, epoch: 4)
    let result = planLaunch(
      registry: &registry, manifest: launchManifest(), node: 7, slot: slot)

    guard case .planned(.launch(let launch)) = result else {
      return XCTFail("expected first launch, got \(result)")
    }
    let identity = DriverIdentity(package: "com.example.driver", driver: "driver")
    XCTAssertEqual(launch.processKey, .perDevice(identity, node: 7))
    XCTAssertEqual(launch.executable, "driver-module")
    XCTAssertEqual(launch.jobPolicy, DriverJobPolicy(memoryLimitBytes: 4 * 1024 * 1024, threadLimit: 8, killOnClose: true))
    XCTAssertEqual(launch.qosCeiling, .userInitiated)
    XCTAssertFalse(launch.mayUseDeadlineClass)
    XCTAssertEqual(launch.sandbox.evaluate(.slot(slot)), .permit)
    XCTAssertEqual(launch.sandbox.evaluate(.restartState), .permit)
    XCTAssertEqual(launch.sandbox.evaluate(.packageResource("firmware/device.bin")), .permit)
    XCTAssertEqual(
      launch.sandbox.evaluate(.packageResource("firmware/other.bin")),
      .deny(.packageResourceNotGranted))
    XCTAssertEqual(
      launch.sandbox.evaluate(.fileSystem("firmware/device.bin")),
      .deny(.fileSystemOutsidePackage))
    XCTAssertEqual(registry.process(for: 7), launch.processKey)
  }

  func testSharedModelFirstLaunchThenPerNodeAttachments() {
    var registry = DriverProcessRegistry()
    let manifest = launchManifest(
      model: .shared, offered: ["Input"], used: ["UsbDevice"], firmware: [])
    let firstSlot = DriverSlotGrant(node: 1, group: 10, epoch: 1)
    let first = planLaunch(
      registry: &registry, manifest: manifest, node: 1, slot: firstSlot,
      endpoints: [DriverFamilyEndpointGrant(node: 1, family: "UsbDevice")])
    guard case .planned(.launch(let launch)) = first else {
      return XCTFail("expected shared first launch, got \(first)")
    }
    XCTAssertEqual(launch.qosCeiling, .userInteractive)

    let secondSlot = DriverSlotGrant(node: 2, group: 11, epoch: 1)
    let endpoints = [DriverFamilyEndpointGrant(node: 2, family: "UsbDevice")]
    let second = planLaunch(
      registry: &registry, manifest: manifest, node: 2, slot: secondSlot,
      endpoints: endpoints, processIdentity: 78)
    guard case .planned(.attach(let attachment)) = second else {
      return XCTFail("expected shared-node attachment, got \(second)")
    }
    XCTAssertEqual(attachment.processKey, launch.processKey)
    XCTAssertEqual(attachment.slot, secondSlot)
    XCTAssertEqual(attachment.familyEndpoints, endpoints)
    XCTAssertEqual(registry.members(of: launch.processKey), [1, 2])
  }

  func testRejectedLaunchDoesNotBindNodeOrWidenAuthority() {
    var registry = DriverProcessRegistry()
    let validSlot = DriverSlotGrant(node: 7, group: 3, epoch: 4)

    let missingSlot = planLaunch(
      registry: &registry, manifest: launchManifest(), node: 7)
    XCTAssertTrue(rejections(of: missingSlot).contains(.missingRequiredSlot))

    let softwareSlot = planLaunch(
      registry: &registry, manifest: launchManifest(), node: 7,
      requiresSlot: false, slot: validSlot)
    XCTAssertTrue(rejections(of: softwareSlot).contains(.unexpectedSlot))

    let wrongNode = planLaunch(
      registry: &registry, manifest: launchManifest(), node: 7,
      slot: DriverSlotGrant(node: 8, group: 3, epoch: 4))
    XCTAssertTrue(rejections(of: wrongNode).contains(.slotNodeMismatch))

    let undeclaredEndpoint = planLaunch(
      registry: &registry, manifest: launchManifest(), node: 7, slot: validSlot,
      endpoints: [DriverFamilyEndpointGrant(node: 7, family: "UsbDevice")])
    XCTAssertTrue(rejections(of: undeclaredEndpoint).contains(.endpointFamilyNotDeclared))

    let wrongEndpointNode = planLaunch(
      registry: &registry,
      manifest: launchManifest(used: ["UsbDevice"]), node: 7, slot: validSlot,
      endpoints: [DriverFamilyEndpointGrant(node: 8, family: "UsbDevice")])
    XCTAssertTrue(rejections(of: wrongEndpointNode).contains(.endpointNodeMismatch))

    let missingEndpoint = planLaunch(
      registry: &registry,
      manifest: launchManifest(used: ["UsbDevice"]), node: 7, slot: validSlot)
    XCTAssertTrue(rejections(of: missingEndpoint).contains(.missingUsedFamilyEndpoint))

    let outsideWindow = planLaunch(
      registry: &registry,
      manifest: launchManifest(api: DriverAPIVersion(year: 27, month: 11)!),
      node: 7, slot: validSlot)
    XCTAssertTrue(rejections(of: outsideWindow).contains(.driverAPIOutsideWindow))

    let unsignedShape = planLaunch(
      registry: &registry, manifest: launchManifest(license: "MIT"), node: 7, slot: validSlot)
    guard case .invalidDriverPackage(let packageRejections)? = rejections(of: unsignedShape).first
    else { return XCTFail("expected package-shape rejection") }
    XCTAssertTrue(packageRejections.contains(.licenseNotGPLv3))

    let asynchronousMTE = planLaunch(
      registry: &registry, manifest: launchManifest(), node: 7, slot: validSlot,
      synchronousMTEEnabled: false)
    guard case .invalidSandbox(let sandboxRejections)? = rejections(of: asynchronousMTE).first
    else { return XCTFail("expected sandbox rejection") }
    XCTAssertTrue(sandboxRejections.contains(.synchronousMemoryTaggingRequired))

    XCTAssertNil(registry.process(for: 7))
  }

  func testAlreadyBoundNodeIsNeverReused() {
    var registry = DriverProcessRegistry()
    let slot = DriverSlotGrant(node: 7, group: 3, epoch: 4)
    let first = planLaunch(
      registry: &registry, manifest: launchManifest(), node: 7, slot: slot)
    guard case .planned = first else { return XCTFail("first launch should succeed") }
    let second = planLaunch(
      registry: &registry, manifest: launchManifest(), node: 7, slot: slot, processIdentity: 78)
    XCTAssertTrue(rejections(of: second).contains(.nodeAlreadyBound))
    XCTAssertNotNil(registry.process(for: 7))
  }

  private static func nanoseconds() -> UInt64 {
    var time = timespec()
    clock_gettime(CLOCK_MONOTONIC, &time)
    return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
  }

  /// Launch composition is a hot-plug manager operation. Its process-registry
  /// lookups must remain indexed: validating and binding one more node must
  /// not scan driver processes bound for unrelated nodes.
  func testLaunchCompositionBenchmarkAtProcessRegistryScale() {
    func measure(population: UInt64, launches: UInt64) -> UInt64 {
      var registry = DriverProcessRegistry()
      let identity = DriverIdentity(package: "com.example.driver", driver: "driver")
      for node in 1...population {
        XCTAssertNotNil(registry.bind(identity, node: node, model: .perDevice))
      }
      let manifest = launchManifest(firmware: [])
      let start = Self.nanoseconds()
      for offset in 1...launches {
        let node = population + offset
        let result = planLaunch(
          registry: &registry, manifest: manifest, node: node,
          slot: DriverSlotGrant(node: node, group: node, epoch: 1),
          processIdentity: 10_000 + offset)
        guard case .planned = result else {
          XCTFail("benchmark launch was rejected: \(result)")
          return UInt64.max
        }
      }
      return Self.nanoseconds() - start
    }

    let launches: UInt64 = 256
    let small = measure(population: 512, launches: launches)
    let large = measure(population: 4096, launches: launches)
    print("driver launch benchmark: \(small) ns small, \(large) ns large for \(launches) launches")
    XCTAssertLessThanOrEqual(
      large, small * 3 + 5_000_000,
      "driver launch composition grew with unrelated driver-process population")
  }
}
