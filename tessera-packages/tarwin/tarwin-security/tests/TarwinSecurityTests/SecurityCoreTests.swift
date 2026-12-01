import XCTest

@testable import TarwinSecurity

final class SecurityCoreTests: XCTestCase {
  func testMandatoryCpuFeaturesAndMitigations() {
    let arm: CpuFeatures = [
      .aarch64Base, .aarch64VHE, .aarch64PAN, .aarch64PAN2, .aarch64TGran16,
      .gicv3, .genericTimer, .psci11,
    ]
    XCTAssertTrue(cpuSetSupported(.aarch64, cpus: [arm, arm]))
    XCTAssertFalse(cpuSetSupported(.aarch64, cpus: [arm, arm.subtracting(.aarch64PAN)]))

    let x64Base: CpuFeatures = [
      .x64v3, .cetUser, .cetSupervisor, .smep, .smap, .umip, .x2apic,
      .invariantTsc, .tscDeadline,
    ]
    XCTAssertTrue(cpuSetSupported(.x64, cpus: [x64Base.union(.vmxEptUnrestrictedPosted)]))
    XCTAssertTrue(cpuSetSupported(.x64, cpus: [x64Base.union(.svmNptAvic)]))
    XCTAssertFalse(cpuSetSupported(.x64, cpus: [x64Base]))

    let model = CpuSecurityModel(
      architecture: .x64,
      required: [.branchHistoryClearOnEntry, .processPredictorBarrier, .guestExitFlush],
      vulnerableToSiblingLeak: true)
    XCTAssertTrue(
      mitigationsComplete(
        model,
        active: [
          .branchHistoryClearOnEntry, .processPredictorBarrier, .guestExitFlush,
          .userIndexMasking, .coreScheduling,
        ]))
    XCTAssertFalse(
      mitigationsComplete(
        model,
        active: [.branchHistoryClearOnEntry, .processPredictorBarrier, .guestExitFlush, .coreScheduling]))
    XCTAssertTrue(processSwitchNeedsPredictorBarrier(sameJob: false, model: model))
    XCTAssertFalse(processSwitchNeedsPredictorBarrier(sameJob: true, model: model))
    XCTAssertTrue(siblingPairAllowed(model: model, firstJob: 7, secondJob: 7))
    XCTAssertTrue(siblingPairAllowed(model: model, firstJob: nil, secondJob: 7))
    XCTAssertFalse(siblingPairAllowed(model: model, firstJob: 7, secondJob: 8))
  }

  func testGatedWriterAlwaysClosesAndUnmasks() {
    var writer = GatedWriter()
    var events: [String] = []
    let outcome = writer.write(
      validate: {
        events.append("validate")
        return protectedWriteAllowed(
          .pageTableEntry, role: .anonymous,
          mapping: MappingRights(writable: true, executable: false, user: true))
      },
      maskInterrupts: { events.append("mask") },
      openAlias: {
        events.append("open")
        return true
      },
      writeBytes: {
        events.append("write")
        return true
      },
      closeAlias: {
        events.append("close")
        return true
      },
      unmaskInterrupts: { events.append("unmask") })
    XCTAssertEqual(outcome, .written)
    XCTAssertEqual(events, ["mask", "open", "validate", "write", "close", "unmask"])

    events = []
    let invalid = writer.write(
      validate: { false }, maskInterrupts: { events.append("mask") },
      openAlias: { true }, writeBytes: {
        XCTFail("invalid write ran")
        return true
      },
      closeAlias: {
        events.append("close")
        return true
      }, unmaskInterrupts: { events.append("unmask") })
    XCTAssertEqual(invalid, .invalid)
    XCTAssertEqual(events, ["mask", "close", "unmask"])

    events = []
    let closeFailure = writer.write(
      validate: { true }, maskInterrupts: { events.append("mask") },
      openAlias: { true }, writeBytes: { true },
      closeAlias: {
        events.append("close")
        return false
      }, unmaskInterrupts: { events.append("unmask") })
    XCTAssertEqual(closeFailure, .aliasCloseFailed)
    XCTAssertEqual(events, ["mask", "close"])
    XCTAssertEqual(
      writer.write(
        validate: { true }, maskInterrupts: { events.append("mask") },
        openAlias: { true }, writeBytes: { true }, closeAlias: { true },
        unmaskInterrupts: { events.append("unmask") }),
      .busy)

    XCTAssertFalse(
      protectedWriteAllowed(
        .pageTableEntry, role: .anonymous,
        mapping: MappingRights(writable: true, executable: true, user: true)))
    XCTAssertTrue(protectedWriteAllowed(.handleRights, role: .protectedRecord, mapping: MappingRights(writable: false, executable: false, user: false), oldRights: 7, newRights: 3))
    XCTAssertFalse(protectedWriteAllowed(.handleRights, role: .protectedRecord, mapping: MappingRights(writable: false, executable: false, user: false), oldRights: 3, newRights: 7))
  }

  func testKeysNeverOperateLockedSealedOrRetired() {
    let measurement = Measurement256(w0: 1, w1: 2, w2: 3, w3: 4)
    var sealed = KernelKey(id: 9, kind: .sealedBoot, reference: 44, measurement: measurement)
    XCTAssertNotNil(sealed)
    XCTAssertNil(sealed?.operate { ref in ref })
    XCTAssertFalse(sealed!.unseal(boot: Measurement256(w0: 0, w1: 2, w2: 3, w3: 4)))
    XCTAssertTrue(sealed!.unseal(boot: measurement))
    XCTAssertEqual(sealed?.operate { ref in ref + 1 }, 45)

    var user = KernelKey(id: 10, kind: .user, reference: 50)
    XCTAssertNotNil(user)
    XCTAssertNil(user?.operate { ref in ref })
    XCTAssertFalse(user!.unlockUser(credentialProofValid: false))
    XCTAssertTrue(user!.unlockUser(credentialProofValid: true))
    XCTAssertEqual(user?.operate { ref in ref }, 50)
    XCTAssertTrue(user!.lockUser())
    XCTAssertTrue(user!.unlockUser(credentialProofValid: true))
    XCTAssertTrue(user!.retire(zeroizeReference: { $0 == 50 }))
    XCTAssertNil(user?.operate { ref in ref })
  }

  func testAttestationBindsNonceMeasurementKindAndModes() {
    let measurement = Measurement256(w0: 1, w1: 2, w2: 3, w3: 4)
    let mode = InstallationMode(kind: .standard, developerMode: true, debugImage: false)
    let statement = AttestationStatement(
      bootMeasurement: measurement, nonce: [1, 2, 3], identityCertificate: [4], quote: [5],
      mode: mode)
    guard let catalog = AttestationMeasurementCatalog([measurement]) else {
      XCTFail("one measurement must form a valid catalog")
      return
    }
    XCTAssertTrue(
      validAttestation(
        statement, expectedNonce: [1, 2, 3], trustedMeasurements: catalog,
        certifiedReleaseRoot: false, enrolledUserRoot: true,
        measuredDeveloperMode: true, measuredDebugImage: false,
        quoteValid: { $0.quote == [5] }, identityChainValid: { $0 == [4] }))
    XCTAssertFalse(
      validAttestation(
        statement, expectedNonce: [1, 2, 4], trustedMeasurements: catalog,
        certifiedReleaseRoot: false, enrolledUserRoot: true,
        measuredDeveloperMode: true, measuredDebugImage: false,
        quoteValid: { _ in true }, identityChainValid: { _ in true }))
    XCTAssertFalse(
      validAttestation(
        statement, expectedNonce: [1, 2, 3], trustedMeasurements: catalog,
        certifiedReleaseRoot: true, enrolledUserRoot: false,
        measuredDeveloperMode: true, measuredDebugImage: false,
        quoteValid: { _ in true }, identityChainValid: { _ in true }))
    XCTAssertFalse(
      validAttestation(
        statement, expectedNonce: [1, 2, 3], trustedMeasurements: catalog,
        certifiedReleaseRoot: false, enrolledUserRoot: true,
        measuredDeveloperMode: false, measuredDebugImage: false,
        quoteValid: { _ in true }, identityChainValid: { _ in true }))
  }

  func testAttestationMeasurementCatalogIndexesUnsortedInputAndRejectsDuplicates() {
    let low = Measurement256(w0: 1, w1: 0, w2: 0, w3: 0)
    let middle = Measurement256(w0: 2, w1: 0, w2: 0, w3: 0)
    let high = Measurement256(w0: 3, w1: 0, w2: 0, w3: 0)
    let catalog = AttestationMeasurementCatalog([high, low, middle])
    XCTAssertNotNil(catalog)
    XCTAssertTrue(catalog!.contains(low))
    XCTAssertTrue(catalog!.contains(middle))
    XCTAssertTrue(catalog!.contains(high))
    XCTAssertFalse(catalog!.contains(Measurement256(w0: 4, w1: 0, w2: 0, w3: 0)))
    XCTAssertNil(AttestationMeasurementCatalog([middle, middle]))
    XCTAssertNotNil(AttestationMeasurementCatalog([]))
    XCTAssertFalse(AttestationMeasurementCatalog([])!.contains(low))
  }

  func testEveryPageInIsVerifiedAndMismatchTerminatesOnce() {
    var terminations = 0
    var pager = CodeImagePager(pageCount: 2, loaderAuthenticationValid: true, signerPolicyValid: true)
    XCTAssertNotNil(pager)
    XCTAssertFalse(pager!.pageIn(0, verifyPage: { _ in true }, terminateProcess: {}))
    XCTAssertTrue(pager!.sealExecutable())
    var verified: [UInt64] = []
    XCTAssertTrue(
      pager!.pageIn(0, verifyPage: {
        verified.append($0)
        return true
      }, terminateProcess: {}))
    XCTAssertTrue(
      pager!.pageIn(0, verifyPage: {
        verified.append($0)
        return true
      }, terminateProcess: {}))
    XCTAssertEqual(verified, [0, 0])
    XCTAssertFalse(
      pager!.pageIn(1, verifyPage: { _ in false }, terminateProcess: { terminations += 1 }))
    XCTAssertFalse(
      pager!.pageIn(1, verifyPage: { _ in true }, terminateProcess: { terminations += 1 }))
    XCTAssertEqual(terminations, 1)

    XCTAssertTrue(entitlementGranted(.hypervisor, signedMask: 0b100000, jobCeiling: 0b111111))
    XCTAssertFalse(entitlementGranted(.hypervisor, signedMask: 0b100000, jobCeiling: 0b011111))
    XCTAssertFalse(entitlementGranted(.networkServer, signedMask: 0b100000, jobCeiling: 0b111111))
  }
}
