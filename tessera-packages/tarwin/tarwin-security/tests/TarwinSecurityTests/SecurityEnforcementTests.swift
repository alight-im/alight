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

    let armOptional = requiredKernelHardening(
      .aarch64,
      features: armFeatures.union(.fpac).union(.gcs).union(.s1poe))
    XCTAssertTrue(armOptional!.contains(.faultingPointerAuthentication))
    XCTAssertTrue(armOptional!.contains(.hardwareShadowStack))
    XCTAssertTrue(armOptional!.contains(.protectedDataPermissionOverlay))
    XCTAssertFalse(arm!.contains(.faultingPointerAuthentication))
    XCTAssertFalse(arm!.contains(.hardwareShadowStack))
    XCTAssertFalse(arm!.contains(.protectedDataPermissionOverlay))
    XCTAssertFalse(arm!.contains(.enhancedUserAccessSeparation))
    let armEpan = requiredKernelHardening(.aarch64, features: armFeatures.union(.aarch64EPAN))
    XCTAssertTrue(armEpan!.contains(.enhancedUserAccessSeparation))

    let x64 = requiredKernelHardening(.x64, features: x64Features)
    XCTAssertNotNil(x64)
    XCTAssertFalse(x64!.contains(.codePointerAuthentication))
    XCTAssertFalse(x64!.contains(.memoryTagging))
    XCTAssertTrue(x64!.contains(.heapTypeIsolation))
    XCTAssertTrue(x64!.contains(.heapZeroInitialization))
    XCTAssertTrue(x64!.contains(.stackProtector))
    XCTAssertTrue(x64!.contains(.heapQuarantine))
    XCTAssertTrue(
      x64!.contains(.userModeInstructionPrevention),
      "mandatory UMIP support is not optional once the CPU is admitted")
    XCTAssertFalse(arm!.contains(.userModeInstructionPrevention))
    XCTAssertFalse(x64!.contains(.protectedDataPermissionOverlay))
    let x64Pks = requiredKernelHardening(.x64, features: x64Features.union(.pks))
    XCTAssertTrue(x64Pks!.contains(.protectedDataPermissionOverlay))
    XCTAssertFalse(x64!.contains(.enhancedUserAccessSeparation))
    let x64Lass = requiredKernelHardening(.x64, features: x64Features.union(.lass))
    XCTAssertTrue(x64Lass!.contains(.enhancedUserAccessSeparation))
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

    guard let x64Required = requiredKernelHardening(.x64, features: x64Features) else {
      XCTFail("supported x64 CPU rejected")
      return
    }
    var x64MissingUmip = x64Required
    x64MissingUmip.remove(.userModeInstructionPrevention)
    XCTAssertFalse(
      bootHardeningComplete(
        .x64,
        cpus: [CpuHardeningState(features: x64Features, active: x64MissingUmip)]))

    let epanFeatures = armFeatures.union(.aarch64EPAN)
    guard let epanRequired = requiredKernelHardening(.aarch64, features: epanFeatures),
      let lassRequired = requiredKernelHardening(.x64, features: x64Features.union(.lass))
    else {
      XCTFail("enhanced user-access separation hardware rejected")
      return
    }
    var epanMissing = epanRequired
    epanMissing.remove(.enhancedUserAccessSeparation)
    XCTAssertFalse(
      bootHardeningComplete(
        .aarch64, cpus: [CpuHardeningState(features: epanFeatures, active: epanMissing)]))
    var lassMissing = lassRequired
    lassMissing.remove(.enhancedUserAccessSeparation)
    XCTAssertFalse(
      bootHardeningComplete(
        .x64,
        cpus: [CpuHardeningState(features: x64Features.union(.lass), active: lassMissing)]))

    // Optional hardware counts as present only when every core has it. On a
    // heterogeneous machine the baseline hardening evidence is sufficient;
    // the one MTE-capable core does not create a per-core MTE requirement.
    let mteCore = CpuHardeningState(features: armFeatures.union(.mte), active: required)
    XCTAssertTrue(bootHardeningComplete(.aarch64, cpus: [ready, mteCore]))
    let mteFeatures = armFeatures.union(.mte)
    guard let mteRequired = requiredKernelHardening(.aarch64, features: mteFeatures) else {
      XCTFail("MTE-capable CPU rejected")
      return
    }
    var missingMte = mteRequired
    missingMte.remove(.memoryTagging)
    XCTAssertFalse(
      bootHardeningComplete(
        .aarch64,
        cpus: [
          CpuHardeningState(features: mteFeatures, active: missingMte),
          CpuHardeningState(features: mteFeatures, active: missingMte),
        ]))
    let lassCore = CpuHardeningState(
      features: x64Features.union(.lass), active: x64Required)
    XCTAssertTrue(
      bootHardeningComplete(
        .x64,
        cpus: [CpuHardeningState(features: x64Features, active: x64Required), lassCore]))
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
}
