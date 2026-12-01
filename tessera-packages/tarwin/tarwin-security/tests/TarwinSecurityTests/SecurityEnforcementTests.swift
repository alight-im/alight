import XCTest

@testable import TarwinSecurity

final class SecurityEnforcementTests: XCTestCase {
  private let armFeatures: CpuFeatures = [
    .aarch64Base, .aarch64VHE, .aarch64PAN, .aarch64PAN2, .aarch64TGran16,
    .gicv3, .genericTimer, .psci11,
  ]
  private let x64Features: CpuFeatures = [
    .x64v3, .cetUser, .cetSupervisor, .smep, .smap, .umip, .x2apic,
    .invariantTsc, .tscDeadline, .vmxEptUnrestrictedPosted,
  ]

  func testRequiredHardeningMatchesArchitectureAndOptionalMTE() {
    let arm = requiredKernelHardening(.aarch64, features: armFeatures)
    XCTAssertNotNil(arm)
    XCTAssertTrue(arm!.contains(.userExecutionPrevention))
    XCTAssertTrue(arm!.contains(.userAccessPrevention))
    XCTAssertTrue(arm!.contains(.forwardEdgeIntegrity))
    XCTAssertTrue(arm!.contains(.backwardEdgeIntegrity))
    XCTAssertTrue(arm!.contains(.codePointerAuthentication))
    XCTAssertTrue(arm!.contains(.readOnlyAfterInitialization))
    XCTAssertTrue(arm!.contains(.protectedDataGating))
    XCTAssertTrue(arm!.contains(.heapTypeIsolation))
    XCTAssertTrue(arm!.contains(.heapZeroInitialization))
    XCTAssertTrue(arm!.contains(.stackProtector))
    XCTAssertTrue(arm!.contains(.addressRandomization))
    XCTAssertFalse(arm!.contains(.heapQuarantine))
    XCTAssertFalse(arm!.contains(.memoryTagging))

    let tagged = requiredKernelHardening(.aarch64, features: armFeatures.union(.mte))
    XCTAssertTrue(tagged!.contains(.memoryTagging))

    let x64 = requiredKernelHardening(.x64, features: x64Features)
    XCTAssertNotNil(x64)
    XCTAssertFalse(x64!.contains(.codePointerAuthentication))
    XCTAssertFalse(x64!.contains(.memoryTagging))
    XCTAssertTrue(x64!.contains(.heapTypeIsolation))
    XCTAssertTrue(x64!.contains(.heapZeroInitialization))
    XCTAssertTrue(x64!.contains(.stackProtector))
    XCTAssertTrue(x64!.contains(.heapQuarantine))
  }

  func testUnsupportedCpuHasNoWeakenedHardeningRequirement() {
    XCTAssertNil(
      requiredKernelHardening(.aarch64, features: armFeatures.subtracting(.aarch64PAN)))
    XCTAssertNil(requiredKernelHardening(.x64, features: x64Features.subtracting(.smep)))
  }

  func testBootRequiresEveryCpuFullyHardenedBeforeUserCode() {
    guard let required = requiredKernelHardening(.aarch64, features: armFeatures) else {
      XCTFail("supported CPU rejected")
      return
    }
    let ready = CpuHardeningState(features: armFeatures, active: required)
    XCTAssertTrue(bootHardeningComplete(.aarch64, cpus: [ready, ready]))
    XCTAssertFalse(bootHardeningComplete(.aarch64, cpus: []))
    var missing = required
    missing.remove(.backwardEdgeIntegrity)
    XCTAssertFalse(
      bootHardeningComplete(
        .aarch64,
        cpus: [ready, CpuHardeningState(features: armFeatures, active: missing)]))
    XCTAssertFalse(
      bootHardeningComplete(
        .aarch64,
        cpus: [
          ready,
          CpuHardeningState(features: armFeatures.subtracting(.psci11), active: required),
        ]))
  }

  func testAddressRandomizationRequiresEveryIndependentSurface() {
    XCTAssertTrue(kernelAddressRandomizationComplete(.complete))
    for bit in [
      KernelRandomizationSurfaces.kernelVirtualBase,
      .kernelPhysicalPlacement, .directMap, .allocatorRegions, .perCpuAreas,
    ] {
      XCTAssertFalse(kernelAddressRandomizationComplete(.complete.subtracting(bit)))
    }
  }

  func testNoProcessHardeningExceptionExists() {
    XCTAssertFalse(processHardeningExceptionPermitted())
  }

  func testDeviceGrantRequiresInterruptRemappingAndIOMMUForDMA() {
    XCTAssertTrue(
      deviceDriverGrantSecurityPermitted(
        dmaCapable: true, iommuCovered: true, interruptRemapped: true))
    XCTAssertFalse(
      deviceDriverGrantSecurityPermitted(
        dmaCapable: true, iommuCovered: false, interruptRemapped: true))
    XCTAssertFalse(
      deviceDriverGrantSecurityPermitted(
        dmaCapable: true, iommuCovered: true, interruptRemapped: false))
    XCTAssertTrue(
      deviceDriverGrantSecurityPermitted(
        dmaCapable: false, iommuCovered: false, interruptRemapped: true))
    XCTAssertFalse(
      deviceDriverGrantSecurityPermitted(
        dmaCapable: false, iommuCovered: false, interruptRemapped: false))
  }
}
