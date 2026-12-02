import XCTest

@testable import TarwinPanic

final class RecoveryTests: XCTestCase {
  private func evidence(
    signature: Bool = true, version: UInt64 = 7, floor: UInt64? = 7, target: Bool = true,
    image: Bool = true
  ) -> BootSetEvidence {
    BootSetEvidence(
      signatureValid: signature, securityVersion: version, rollbackFloor: floor,
      targetMatches: target, systemImageMatches: image)
  }

  private func session(_ image: KernelImageKind = .release) -> RecoverySession {
    RecoverySession(bootSlot: .recovery, image: image)!
  }

  func testRecoveryPowersExistOnlyWhenBootedFromTheRecoveryBootSet() {
    XCTAssertTrue(RecoverySession(bootSlot: .a, image: .release) == nil)
    XCTAssertTrue(RecoverySession(bootSlot: .b, image: .debug) == nil)
    XCTAssertTrue(RecoverySession(bootSlot: .recovery, image: .release) != nil)
  }

  func testRepairMakesEitherSlotBootableAgainWithFreshTries() throws {
    let recovery = session()
    for slot in [BootSlot.a, .b] {
      let reset = try recovery.repair(slot: slot, found: evidence()).get()
      XCTAssertEqual(reset.slot, slot)
      XCTAssertGreaterThan(reset.triesRemaining, 0)
      XCTAssertFalse(reset.successFlag, "the slot must prove itself again")
    }
  }

  func testRepairVouchesOnlyForAVerifiedIntactSlot() {
    let recovery = session()
    XCTAssertEqual(
      recovery.repair(slot: .a, found: evidence(signature: false)), .failure(.signatureInvalid))
    XCTAssertEqual(
      recovery.repair(slot: .a, found: evidence(version: 6)), .failure(.belowRollbackVersion))
    XCTAssertEqual(
      recovery.repair(slot: .a, found: evidence(floor: nil)), .failure(.belowRollbackVersion),
      "an unreadable counter admits nothing")
    XCTAssertEqual(recovery.repair(slot: .a, found: evidence(target: false)), .failure(.wrongTarget))
    XCTAssertEqual(recovery.repair(slot: .a, found: evidence(image: false)), .failure(.slotDamaged))
    XCTAssertEqual(recovery.repair(slot: .recovery, found: evidence()), .failure(.notASystemSlot))
  }

  func testReinstallHonoursRollbackProtection() throws {
    var recovery = session()
    XCTAssertEqual(
      recovery.reinstall(slot: .b, installed: evidence(version: 6)),
      .failure(.belowRollbackVersion))
    XCTAssertEqual(
      recovery.reinstall(slot: .b, installed: evidence(signature: false)),
      .failure(.signatureInvalid))
    XCTAssertEqual(
      recovery.reinstall(slot: .recovery, installed: evidence()), .failure(.notASystemSlot))
    let newer = try recovery.reinstall(slot: .b, installed: evidence(version: 9)).get()
    XCTAssertEqual(newer.slot, .b)
    XCTAssertFalse(newer.successFlag)
    XCTAssertNotNil(try? recovery.reinstall(slot: .a, installed: evidence()).get())
  }

  func testEraseRequiresTheConfirmedCredential() {
    var recovery = session()
    XCTAssertEqual(recovery.beginErase(), .failure(.credentialNotConfirmed))
    XCTAssertFalse(recovery.credentialChecked(.rejected))
    XCTAssertEqual(recovery.beginErase(), .failure(.credentialNotConfirmed))
    XCTAssertFalse(recovery.credentialChecked(.lockedOut))
    XCTAssertEqual(recovery.beginErase(), .failure(.credentialNotConfirmed))
    XCTAssertNil(recovery.pendingEraseStep)
    XCTAssertTrue(recovery.credentialChecked(.confirmed))
    XCTAssertNotNil(try? recovery.beginErase().get())
  }

  func testAFailedAttemptAfterAConfirmationWithdrawsIt() {
    var recovery = session()
    XCTAssertTrue(recovery.credentialChecked(.confirmed))
    XCTAssertFalse(recovery.credentialChecked(.rejected))
    XCTAssertEqual(recovery.beginErase(), .failure(.credentialNotConfirmed))
  }

  func testADeviceWithNoCredentialEnrolledMayBeErased() {
    var recovery = session()
    XCTAssertTrue(recovery.credentialChecked(.notEnrolled))
    XCTAssertNotNil(try? recovery.beginErase().get())
  }

  private func runErase(_ recovery: inout RecoverySession) throws -> [EraseStep] {
    var step = try recovery.beginErase().get()
    var order = [step]
    while let next = recovery.eraseStepCompleted(step) {
      order.append(next)
      step = next
    }
    return order
  }

  func testEraseDestroysTheKeysBeforeAnythingElse() throws {
    var recovery = session()
    _ = recovery.credentialChecked(.confirmed)
    let order = try runErase(&recovery)
    XCTAssertEqual(order.first, .destroyKeys)
    XCTAssertEqual(order.last, .finished)
    XCTAssertLessThan(
      order.firstIndex(of: .destroyKeys)!, order.firstIndex(of: .discardUserData)!)
    XCTAssertLessThan(
      order.firstIndex(of: .destroyKeys)!, order.firstIndex(of: .removeCredential)!)
    XCTAssertNil(recovery.pendingEraseStep)
  }

  func testEraseStepsCannotBeSkippedOrRepeated() throws {
    var recovery = session()
    _ = recovery.credentialChecked(.confirmed)
    let first = try recovery.beginErase().get()
    XCTAssertNil(recovery.eraseStepCompleted(.discardUserData), "skipping the key destruction")
    XCTAssertEqual(recovery.pendingEraseStep, first)
    let second = recovery.eraseStepCompleted(first)
    XCTAssertNotNil(second)
    XCTAssertNil(recovery.eraseStepCompleted(first), "completing a step twice")
    XCTAssertEqual(recovery.pendingEraseStep, second)
  }

  func testNothingElseRunsDuringAnErase() throws {
    var recovery = session(.debug)
    _ = recovery.credentialChecked(.confirmed)
    _ = try recovery.beginErase().get()
    XCTAssertEqual(recovery.beginErase(), .failure(.busy))
    XCTAssertEqual(recovery.repair(slot: .a, found: evidence()), .failure(.busy))
    XCTAssertEqual(recovery.reinstall(slot: .a, installed: evidence()), .failure(.busy))
    XCTAssertFalse(recovery.mayExport(.panicRecord))
  }

  func testEachEraseNeedsItsOwnConfirmation() throws {
    var recovery = session()
    _ = recovery.credentialChecked(.confirmed)
    _ = try runErase(&recovery)
    XCTAssertEqual(recovery.beginErase(), .failure(.credentialNotConfirmed))
  }

  func testAnErasedDeviceMustBeReinstalledNotRepaired() throws {
    var recovery = session()
    _ = recovery.credentialChecked(.confirmed)
    _ = try runErase(&recovery)
    XCTAssertEqual(recovery.repair(slot: .a, found: evidence()), .failure(.busy))
    XCTAssertNotNil(try? recovery.reinstall(slot: .a, installed: evidence()).get())
    XCTAssertNotNil(try? recovery.repair(slot: .b, found: evidence()).get())
  }

  func testDiagnosticsExport() {
    let release = session(.release)
    let debug = session(.debug)
    for artifact in [
      DiagnosticArtifact.panicRecord, .measurementLog, .slotState, .recoveryLog,
    ] {
      XCTAssertTrue(release.mayExport(artifact))
      XCTAssertTrue(debug.mayExport(artifact))
    }
    XCTAssertFalse(release.mayExport(.kernelDump), "release images write no kernel dump")
    XCTAssertTrue(debug.mayExport(.kernelDump))
  }
}
