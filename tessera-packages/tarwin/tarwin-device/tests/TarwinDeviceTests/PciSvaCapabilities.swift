import TarwinDeviceKit
import XCTest

@testable import TarwinDevice

/// A dword-indexed 4 KiB PCIe configuration space with an extended
/// capability chain. The test mutates individual registers to model exact
/// malformed evidence rather than weakening the decoder under test.
private final class SvaConfigModel {
  private var dwords = [UInt32](repeating: 0, count: 1024)
  private var absent = Set<UInt32>()
  private var lastExtended = 0

  func set32(_ offset: Int, _ value: UInt32) {
    dwords[offset >> 2] = value
  }

  func get32(_ offset: Int) -> UInt32 {
    dwords[offset >> 2]
  }

  @discardableResult
  func extended(_ id: UInt16, at offset: Int) -> SvaConfigModel {
    if lastExtended != 0 {
      let previous = get32(lastExtended) & 0x000f_ffff
      set32(lastExtended, previous | UInt32(offset) << 20)
    }
    set32(offset, 0x0001_0000 | UInt32(id))
    lastExtended = offset
    return self
  }

  func drop(_ offset: Int) {
    absent.insert(UInt32(offset))
  }

  func read(_ offset: UInt32) -> UInt32? {
    guard offset < 4096, offset & 3 == 0, !absent.contains(offset) else { return nil }
    return dwords[Int(offset >> 2)]
  }
}

private func discovered(_ model: SvaConfigModel)
  -> Result<PciSvaConfigurationFacts, PciSvaDiscoveryRejection>
{
  PciSvaConfigurationFacts.discover(read: model.read)
}

/// ATS at 0x100, PRI at 0x110 and PASID at 0x120, all version one,
/// disabled and stopped as clean firmware enumeration evidence.
private func svaModel() -> SvaConfigModel {
  let model = SvaConfigModel()
  model.extended(0x000f, at: 0x100)
  // ATS queue-depth encoding zero means 32; page-aligned requests are set,
  // and the disabled control selects STU shift 15 (encoding 3).
  model.set32(0x104, 0x0003_0020)
  model.extended(0x0013, at: 0x110)
  // Control zero; status has PRI Stopped and PRG Response PASID Required.
  model.set32(0x114, 0x8100_0000)
  model.set32(0x118, 64)
  model.set32(0x11c, 17)
  model.extended(0x001b, at: 0x120)
  // Width 20, execute and privileged modes supported, all disabled.
  model.set32(0x124, 0x0000_1406)
  return model
}

final class PciSvaCapabilityDiscoveryTests: XCTestCase {
  func testDiscoveryDecodesExactCapabilityAndControlEvidence() {
    guard case .success(let facts) = discovered(svaModel()) else {
      return XCTFail("clean SVA capabilities refused")
    }
    XCTAssertEqual(facts.ats?.offset, 0x100)
    XCTAssertEqual(facts.ats?.invalidateQueueDepth, 32)
    XCTAssertEqual(facts.ats?.pageAlignedRequests, true)
    XCTAssertEqual(facts.ats?.enabled, false)
    XCTAssertEqual(facts.ats?.smallestTranslationUnitShift, 15)

    XCTAssertEqual(facts.pri?.offset, 0x110)
    XCTAssertEqual(facts.pri?.outstandingPageRequestCapacity, 64)
    XCTAssertEqual(facts.pri?.allocatedOutstandingPageRequests, 17)
    XCTAssertEqual(facts.pri?.enabled, false)
    XCTAssertEqual(facts.pri?.stopped, true)
    XCTAssertEqual(facts.pri?.responsePasidRequired, true)
    XCTAssertEqual(facts.pri?.responseFailure, false)
    XCTAssertEqual(facts.pri?.unexpectedPageRequestGroupIndex, false)

    XCTAssertEqual(facts.pasid?.offset, 0x120)
    XCTAssertEqual(facts.pasid?.maximumWidthBits, 20)
    XCTAssertEqual(facts.pasid?.executePermissionSupported, true)
    XCTAssertEqual(facts.pasid?.privilegedModeSupported, true)
    XCTAssertEqual(facts.pasid?.enabled, false)
    XCTAssertFalse(facts.hasEnabledFeatures)
  }

  func testDiscoveryPreservesFirmwareEnabledStateAsEvidence() {
    let model = svaModel()
    // ATS enable with STU encoding zero, PRI enable and PASID enable with
    // privileged mode (but not execute) enabled.
    model.set32(0x104, 0x8000_0020)
    model.set32(0x114, 0x8100_0001)
    model.set32(0x124, 0x0005_1406)
    guard case .success(let facts) = discovered(model) else {
      return XCTFail("enabled evidence refused")
    }
    XCTAssertTrue(allEnabled(facts))
    XCTAssertEqual(facts.ats?.smallestTranslationUnitShift, 12)
    XCTAssertEqual(facts.pasid?.executePermissionEnabled, false)
    XCTAssertEqual(facts.pasid?.privilegedModeEnabled, true)
  }

  private func allEnabled(_ facts: PciSvaConfigurationFacts) -> Bool {
    facts.hasEnabledFeatures && facts.ats?.enabled == true && facts.pri?.enabled == true
      && facts.pasid?.enabled == true
  }

  func testEmptyAndAcsOnlyChainsDiscoverNoSvaCapabilities() {
    guard case .success(let empty) = discovered(SvaConfigModel()) else {
      return XCTFail("empty chain refused")
    }
    XCTAssertNil(empty.ats)
    XCTAssertNil(empty.pri)
    XCTAssertNil(empty.pasid)

    let acs = SvaConfigModel()
    acs.extended(0x000d, at: 0x100)
    guard case .success(let facts) = discovered(acs) else {
      return XCTFail("ACS-only chain refused")
    }
    XCTAssertNil(facts.ats)
    XCTAssertNil(facts.pri)
    XCTAssertNil(facts.pasid)
  }

  func testFactsConvertIntoDeviceKitAdmissionInput() {
    guard case .success(let facts) = discovered(svaModel()) else {
      return XCTFail("clean SVA capabilities refused")
    }
    let capabilities = PciSvaCapabilities(configurationFacts: facts)
    XCTAssertNotNil(capabilities.ats)
    XCTAssertEqual(capabilities.pri?.outstandingPageRequestCapacity, 64)
    XCTAssertEqual(capabilities.pasid?.maximumWidthBits, 20)

    let platform = PciSvaPlatformSupport(
      supportsAts: true, supportsPri: true, pasidWidthBits: 16,
      acsBlocksTranslation: false)!
    XCTAssertEqual(
      pciSvaFeatureDecision(
        familyNeedsSva: true, capabilities: capabilities, platform: platform,
        requestedOutstandingPageRequests: 17),
      .enable(PciSvaEnablement(pasidWidthBits: 16, outstandingPageRequests: 17)!))
  }

  func testZeroWidthPasidIsExactDiscoveryButNoSvaAdmission() {
    let model = svaModel()
    model.set32(0x124, 0x0000_0006)
    guard case .success(let facts) = discovered(model) else {
      return XCTFail("zero-width PASID evidence refused")
    }
    XCTAssertEqual(facts.pasid?.maximumWidthBits, 0)
    XCTAssertNil(PciSvaCapabilities(configurationFacts: facts).pasid)
  }

  func testMalformedStaticFieldsRejectTheirExactCapability() {
    let ats = svaModel()
    // ATS capability bit six is reserved.
    ats.set32(0x104, 0x0003_0060)
    XCTAssertEqual(discovered(ats), .failure(.malformedAtsCapability))

    let pri = svaModel()
    // PRI status bit two is reserved.
    pri.set32(0x114, 0x8104_0000)
    XCTAssertEqual(discovered(pri), .failure(.malformedPriCapability))

    let pasid = svaModel()
    // PASID capability bit zero is reserved.
    pasid.set32(0x124, 0x0000_1407)
    XCTAssertEqual(discovered(pasid), .failure(.malformedPasidCapability))
  }

  func testMalformedWidthsAllocationsAndPermissionContradictionsFailClosed() {
    let wide = svaModel()
    wide.set32(0x124, 0x0000_1506)
    XCTAssertEqual(discovered(wide), .failure(.malformedPasidCapability))

    let contradictory = svaModel()
    // Execute enabled although the capability does not support it.
    contradictory.set32(0x124, 0x0002_1404)
    XCTAssertEqual(discovered(contradictory), .failure(.malformedPasidCapability))

    let noCapacity = svaModel()
    noCapacity.set32(0x118, 0)
    noCapacity.set32(0x11c, 0)
    guard case .success(let exactZero) = discovered(noCapacity) else {
      return XCTFail("zero-capacity PRI evidence refused")
    }
    XCTAssertEqual(exactZero.pri?.outstandingPageRequestCapacity, 0)
    XCTAssertNil(PciSvaCapabilities(configurationFacts: exactZero).pri)

    let overallocated = svaModel()
    overallocated.set32(0x11c, 65)
    XCTAssertEqual(discovered(overallocated), .failure(.malformedPriCapability))
  }

  func testUnsupportedCapabilityVersionAndIdMismatchRejectExactCapability() {
    let version = svaModel()
    version.set32(0x100, 0x0002_000f)
    XCTAssertEqual(discovered(version), .failure(.malformedAtsCapability))

    let pri = svaModel()
    pri.set32(0x110, 0x0002_0013)
    XCTAssertEqual(discovered(pri), .failure(.malformedPriCapability))

    let pasid = svaModel()
    pasid.set32(0x120, 0x0002_001b)
    XCTAssertEqual(discovered(pasid), .failure(.malformedPasidCapability))
  }

  func testDuplicateSvaCapabilitiesAreAmbiguousFirmwareEvidence() {
    let model = svaModel()
    model.extended(0x000f, at: 0x130)
    model.set32(0x134, 0x0000_0020)
    XCTAssertEqual(discovered(model), .failure(.duplicateCapabilities))
  }

  func testUnreadableRequiredRegisterAndMalformedChainKeepExactFailure() {
    let unreadable = svaModel()
    unreadable.drop(0x104)
    XCTAssertEqual(discovered(unreadable), .failure(.malformedConfigurationRead))

    let cycle = svaModel()
    cycle.set32(0x100, 0x1001_000f)
    XCTAssertEqual(discovered(cycle), .failure(.capabilityListCycle))
  }

  func testBoundaryExtentsAreExact() {
    XCTAssertNotNil(PciAtsCapabilityFacts(offset: 0xff8, capabilityControl: 0))
    XCTAssertNil(PciAtsCapabilityFacts(offset: 0xffc, capabilityControl: 0))
    XCTAssertNotNil(
      PciPriCapabilityFacts(
        offset: 0xff0, controlStatus: 0, maximumOutstanding: 1,
        allocatedOutstanding: 0))
    XCTAssertNil(
      PciPriCapabilityFacts(
        offset: 0xff4, controlStatus: 0, maximumOutstanding: 1,
        allocatedOutstanding: 0))
    XCTAssertNotNil(PciPasidCapabilityFacts(offset: 0xff8, capabilityControl: 0))
    XCTAssertNil(PciPasidCapabilityFacts(offset: 0xffc, capabilityControl: 0))
  }
}
