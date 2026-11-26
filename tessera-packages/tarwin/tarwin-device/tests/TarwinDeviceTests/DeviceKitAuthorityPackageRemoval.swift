import TarwinDeviceKit
import XCTest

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
}
