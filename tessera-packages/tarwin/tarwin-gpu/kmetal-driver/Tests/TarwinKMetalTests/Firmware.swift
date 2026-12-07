import TarwinKMetal
import XCTest

private func firmwareEvidence(
  form: KMetalFirmwareForm = .verifiedImage,
  verifier: UInt64 = 91,
  family: UInt16 = 7,
  hardwareRevision: UInt32 = 3,
  firmwareRevision: UInt32 = 19,
  interface: UInt64 = 5,
  digest: KMetalFirmwareDigest = KMetalFirmwareDigest(1, 2, 3, 4),
  bytes: UInt64 = 4096
) -> KMetalFirmwareEvidence {
  KMetalFirmwareEvidence(
    form: form, verifier: verifier, family: family,
    hardwareRevision: hardwareRevision, firmwareRevision: firmwareRevision,
    interface: interface, digest: digest, bytes: bytes)
}

private func firmwareMemory(
  allocation: UInt64 = 71,
  translation: UInt64 = 81,
  address: UInt64 = 0x20_0000,
  offset: UInt64 = 0,
  bytes: UInt64 = 4096,
  access: UInt64 = KMetalBufferAccess.deviceRead,
  slotEpoch: UInt64 = 7,
  frozen: Bool = true
) -> KMetalFirmwareMemoryProof {
  KMetalFirmwareMemoryProof(
    allocation: allocation, translation: translation, address: address,
    offset: offset, bytes: bytes, access: access, slotEpoch: slotEpoch,
    frozen: frozen)
}

private func withFirmware(
  capacity: Int = 8,
  epoch: UInt64 = 7,
  initialPhase: KMetalFirmwarePhase = .off,
  preservesExecutionState: Bool = false,
  _ body: (inout KMetalFirmwareController) -> Void
) {
  var imageSlots = [KMetalFirmwareImageSlot](repeating: KMetalFirmwareImageSlot(), count: capacity)
  imageSlots.withUnsafeMutableBufferPointer { slots in
    guard let adapter = KMetalFirmwareAdapter(
      adapter: 31, family: 7, hardwareRevision: 3, epoch: epoch,
      preservesExecutionState: preservesExecutionState),
      var firmware = KMetalFirmwareController(
        slots: slots, adapter: adapter, initialPhase: initialPhase)
    else { return XCTFail("firmware setup refused") }
    body(&firmware)
  }
}

private func powerOn(_ firmware: inout KMetalFirmwareController) {
  guard let ticket = firmware.beginPowerOn() else { return XCTFail("power-on refused") }
  XCTAssertEqual(firmware.complete(ticket, evidence: .completed(.stopped)), .accepted)
  XCTAssertEqual(firmware.phase, .stopped)
}

private func admitAndStart(
  _ firmware: inout KMetalFirmwareController, epoch: UInt64 = 7
) -> KMetalFirmwareImage? {
  guard let image = firmware.admit(
    memory: firmwareMemory(slotEpoch: epoch), evidence: firmwareEvidence())
  else { return nil }
  guard let ticket = firmware.beginStart(image) else { XCTFail("start refused"); return nil }
  XCTAssertEqual(firmware.complete(ticket, evidence: .completed(.running)), .accepted)
  return image
}

/// Firmware management and adapter power ownership (Tarwin.md section 22.5
/// rule 2, section 22.10 rule 1 and section 22.11 rule 2).
final class KMetalFirmwareTests: XCTestCase {
  func testAdmissionComposesVerifiedFormAdapterAndFrozenMemoryExactly() {
    withFirmware { firmware in
      XCTAssertNil(firmware.admit(
        memory: firmwareMemory(), evidence: firmwareEvidence(form: .sourceText)))
      XCTAssertNil(firmware.admit(
        memory: firmwareMemory(), evidence: firmwareEvidence(form: .intermediate)))
      XCTAssertNil(firmware.admit(
        memory: firmwareMemory(), evidence: firmwareEvidence(form: .unverifiedMachineCode)))
      XCTAssertNil(firmware.admit(
        memory: firmwareMemory(), evidence: firmwareEvidence(verifier: 0)))
      XCTAssertNil(firmware.admit(
        memory: firmwareMemory(), evidence: firmwareEvidence(family: 8)))
      XCTAssertNil(firmware.admit(
        memory: firmwareMemory(), evidence: firmwareEvidence(hardwareRevision: 4)))
      XCTAssertNil(firmware.admit(
        memory: firmwareMemory(), evidence: firmwareEvidence(interface: 0)))
      XCTAssertNil(firmware.admit(
        memory: firmwareMemory(),
        evidence: firmwareEvidence(digest: KMetalFirmwareDigest(0, 0, 0, 0))))
      XCTAssertNil(firmware.admit(
        memory: firmwareMemory(bytes: 2048), evidence: firmwareEvidence()))
      XCTAssertNil(firmware.admit(
        memory: firmwareMemory(address: UInt64.max - 2047), evidence: firmwareEvidence()),
        "a device-address extent that wraps admitted firmware memory")
      XCTAssertNil(firmware.admit(
        memory: firmwareMemory(access: KMetalBufferAccess.deviceRead | KMetalBufferAccess.deviceWrite),
        evidence: firmwareEvidence()))
      XCTAssertNil(firmware.admit(
        memory: firmwareMemory(access: KMetalBufferAccess.deviceRead | KMetalBufferAccess.deviceExecute),
        evidence: firmwareEvidence()))
      XCTAssertNil(firmware.admit(
        memory: firmwareMemory(slotEpoch: 8), evidence: firmwareEvidence()))
      XCTAssertNil(firmware.admit(
        memory: firmwareMemory(frozen: false), evidence: firmwareEvidence()))
      XCTAssertEqual(firmware.imageCount, 0)

      XCTAssertNotNil(firmware.admit(memory: firmwareMemory(), evidence: firmwareEvidence()))
      XCTAssertEqual(firmware.imageCount, 1)
    }
  }

  func testPowerOnStartAndTicketConsumptionAreExact() {
    withFirmware { firmware in
      guard let powerTicket = firmware.beginPowerOn() else { return XCTFail() }
      XCTAssertEqual(firmware.state().transactionInProgress, true)
      XCTAssertEqual(firmware.complete(powerTicket, evidence: .refused(.off)), .accepted)
      XCTAssertEqual(firmware.phase, .off, "exact negative power evidence is not success")
      guard let secondPowerTicket = firmware.beginPowerOn() else { return XCTFail() }
      XCTAssertEqual(firmware.complete(secondPowerTicket, evidence: .completed(.stopped)), .accepted)

      guard let image = firmware.admit(
        memory: firmwareMemory(), evidence: firmwareEvidence())
      else { return XCTFail("admission refused") }
      guard let startTicket = firmware.beginStart(image) else { return XCTFail("start refused") }
      XCTAssertEqual(firmware.complete(powerTicket, evidence: .completed(.running)), .wrongTicket)
      XCTAssertEqual(firmware.phase, .starting, "a stale ticket never mutates the live transaction")
      XCTAssertEqual(firmware.complete(startTicket, evidence: .completed(.running)), .accepted)
      XCTAssertEqual(firmware.phase, .running)
      XCTAssertEqual(firmware.state().active, image)
      XCTAssertEqual(firmware.complete(startTicket, evidence: .completed(.running)), .noOperation)
      XCTAssertNil(firmware.beginStart(image))
      XCTAssertNotNil(firmware.resolve(image))
    }
  }

  func testStopRequiresPositiveEvidenceAndPowerOffIsSeparate() {
    withFirmware { firmware in
      powerOn(&firmware)
      guard admitAndStart(&firmware) != nil else { return XCTFail("start refused") }
      XCTAssertNil(firmware.beginPowerOff())

      guard let firstStop = firmware.beginStop() else { return XCTFail() }
      XCTAssertEqual(firmware.complete(firstStop, evidence: .refused(.running)), .accepted)
      XCTAssertEqual(firmware.phase, .running, "still running is honest negative evidence")
      guard let secondStop = firmware.beginStop() else { return XCTFail() }
      XCTAssertEqual(firmware.complete(secondStop, evidence: .completed(.stopped)), .accepted)
      XCTAssertEqual(firmware.phase, .stopped)
      XCTAssertNil(firmware.state().active)

      guard let failedOff = firmware.beginPowerOff() else { return XCTFail() }
      XCTAssertEqual(firmware.complete(failedOff, evidence: .refused(.stopped)), .accepted)
      XCTAssertEqual(firmware.phase, .stopped)
      guard let off = firmware.beginPowerOff() else { return XCTFail() }
      XCTAssertEqual(firmware.complete(off, evidence: .completed(.off)), .accepted)
      XCTAssertEqual(firmware.phase, .off)
    }
  }

  func testImageMemoryCannotRetireBeforeDeviceAndTranslationDrain() {
    withFirmware { firmware in
      powerOn(&firmware)
      guard let image = admitAndStart(&firmware) else { return XCTFail("start refused") }
      XCTAssertEqual(firmware.retire(image, translationDrained: { true }), .draining)
      XCTAssertNil(firmware.resolve(image), "the first close ends new use even while draining")

      guard let stop = firmware.beginStop() else { return XCTFail() }
      XCTAssertFalse(firmware.imageReferenceDrained(image))
      XCTAssertEqual(firmware.complete(stop, evidence: .completed(.stopped)), .accepted)
      XCTAssertEqual(firmware.retire(image, translationDrained: { true }), .draining)
      XCTAssertTrue(firmware.imageReferenceDrained(image))
      XCTAssertFalse(firmware.imageReferenceDrained(image), "one start reference drains exactly once")
      XCTAssertEqual(firmware.retire(image, translationDrained: { false }), .draining)
      XCTAssertEqual(firmware.imageCount, 1)
      XCTAssertEqual(firmware.retire(image, translationDrained: { true }), .released)
      XCTAssertEqual(firmware.imageCount, 0)
      XCTAssertEqual(firmware.retire(image, translationDrained: { true }), .refused)
    }
  }

  func testARefusedStartStillWaitsForDeviceReferenceDrain() {
    withFirmware { firmware in
      powerOn(&firmware)
      guard let image = firmware.admit(
        memory: firmwareMemory(), evidence: firmwareEvidence())
      else { return XCTFail("admission refused") }
      guard let start = firmware.beginStart(image) else { return XCTFail() }
      XCTAssertEqual(firmware.complete(start, evidence: .refused(.stopped)), .accepted)
      XCTAssertEqual(firmware.phase, .stopped)
      XCTAssertNil(firmware.state().active)
      XCTAssertEqual(firmware.retire(image, translationDrained: { true }), .draining)
      XCTAssertTrue(firmware.imageReferenceDrained(image))
      XCTAssertEqual(firmware.retire(image, translationDrained: { true }), .released)
    }
  }

  func testResetAdoptsAFreshEpochOnlyAfterPositiveCompletion() {
    withFirmware { firmware in
      powerOn(&firmware)
      guard let oldImage = admitAndStart(&firmware) else { return XCTFail("start refused") }
      XCTAssertNil(firmware.beginReset(freshEpoch: 7))
      guard let failedReset = firmware.beginReset(freshEpoch: 11) else { return XCTFail() }
      XCTAssertEqual(firmware.complete(failedReset, evidence: .refused(.running)), .accepted)
      XCTAssertEqual(firmware.adapter.epoch, 7, "a negative reset adopts no epoch")
      XCTAssertEqual(firmware.phase, .running)

      guard let reset = firmware.beginReset(freshEpoch: 11) else { return XCTFail() }
      XCTAssertEqual(firmware.complete(reset, evidence: .completed(.stopped)), .accepted)
      XCTAssertEqual(firmware.adapter.epoch, 11)
      XCTAssertEqual(firmware.phase, .stopped)
      XCTAssertNil(firmware.resolve(oldImage), "old-epoch firmware evidence does not follow the reset")
      XCTAssertNil(firmware.beginStart(oldImage))

      XCTAssertTrue(firmware.imageReferenceDrained(oldImage))
      XCTAssertEqual(firmware.retire(oldImage, translationDrained: { true }), .released)
      XCTAssertNil(firmware.admit(
        memory: firmwareMemory(slotEpoch: 7), evidence: firmwareEvidence()))
      XCTAssertNotNil(firmware.admit(
        memory: firmwareMemory(slotEpoch: 11), evidence: firmwareEvidence()))
    }
  }

  func testResetFromStoppedRequiresCompletionEvidenceNotStateAlone() {
    withFirmware(initialPhase: .stopped) { firmware in
      guard let refused = firmware.beginReset(freshEpoch: 8) else { return XCTFail() }
      XCTAssertEqual(firmware.complete(refused, evidence: .refused(.stopped)), .accepted)
      XCTAssertEqual(firmware.adapter.epoch, 7, "the same state alone does not prove reset")
      XCTAssertEqual(firmware.phase, .stopped)

      guard let completed = firmware.beginReset(freshEpoch: 8) else { return XCTFail() }
      XCTAssertEqual(firmware.complete(completed, evidence: .completed(.stopped)), .accepted)
      XCTAssertEqual(firmware.adapter.epoch, 8)
      XCTAssertEqual(firmware.phase, .stopped)
    }
  }

  func testSuspendAndResumeRequireExactPreservationEvidence() {
    withFirmware(preservesExecutionState: true) { firmware in
      powerOn(&firmware)
      guard admitAndStart(&firmware) != nil else { return XCTFail("start refused") }
      guard let suspend = firmware.beginSuspend(work: .preserved) else { return XCTFail() }
      XCTAssertEqual(firmware.complete(suspend, evidence: .completed(.suspended)), .accepted)
      XCTAssertEqual(firmware.phase, .suspended)
      XCTAssertTrue(firmware.preservedExecutionWhileSuspended())
      XCTAssertNil(firmware.beginPowerOff())
      XCTAssertNil(firmware.beginStop())

      guard let negativeResume = firmware.beginResume() else { return XCTFail() }
      XCTAssertEqual(firmware.complete(negativeResume, evidence: .refused(.suspended)), .accepted)
      XCTAssertEqual(firmware.phase, .suspended)
      guard let resume = firmware.beginResume() else { return XCTFail() }
      XCTAssertEqual(firmware.complete(resume, evidence: .completed(.running)), .accepted)
      XCTAssertEqual(firmware.phase, .running)
      XCTAssertFalse(firmware.preservedExecutionWhileSuspended())
    }
  }

  func testSuspendRefusesPreservationTheAdapterDoesNotProve() {
    withFirmware(preservesExecutionState: false) { firmware in
      powerOn(&firmware)
      guard admitAndStart(&firmware) != nil else { return XCTFail("start refused") }
      XCTAssertNil(firmware.beginSuspend(work: .preserved))
      guard let suspend = firmware.beginSuspend(work: .drained) else { return XCTFail() }
      XCTAssertEqual(firmware.complete(suspend, evidence: .refused(.running)), .accepted)
      XCTAssertEqual(firmware.phase, .running)
    }
  }

  func testContradictoryOrUnknownCompletionIsFirmwareLoss() {
    withFirmware { firmware in
      powerOn(&firmware)
      guard let image = firmware.admit(
        memory: firmwareMemory(), evidence: firmwareEvidence())
      else { return XCTFail("admission refused") }
      guard let start = firmware.beginStart(image) else { return XCTFail() }
      XCTAssertEqual(firmware.complete(start, evidence: .completed(.suspended)), .faulted)
      XCTAssertEqual(firmware.phase, .lost)
      XCTAssertEqual(firmware.complete(start, evidence: .completed(.running)), .noOperation)
      XCTAssertNil(firmware.beginReset())
    }

    withFirmware { firmware in
      powerOn(&firmware)
      guard let image = firmware.admit(
        memory: firmwareMemory(), evidence: firmwareEvidence())
      else { return XCTFail("admission refused") }
      guard let start = firmware.beginStart(image) else { return XCTFail() }
      XCTAssertEqual(firmware.complete(start, evidence: .completed(.unknown)), .faulted)
      XCTAssertEqual(firmware.phase, .lost)
    }
  }

  func testPowerLossAndFaultInvalidateOutstandingTransactions() {
    withFirmware { firmware in
      powerOn(&firmware)
      guard let image = firmware.admit(
        memory: firmwareMemory(), evidence: firmwareEvidence())
      else { return XCTFail("admission refused") }
      guard let start = firmware.beginStart(image) else { return XCTFail() }
      firmware.powerLost()
      XCTAssertEqual(firmware.phase, .lost)
      XCTAssertEqual(firmware.complete(start, evidence: .completed(.running)), .noOperation)
      firmware.powerLost()
      XCTAssertEqual(firmware.phase, .lost)
    }

    withFirmware { firmware in
      powerOn(&firmware)
      guard admitAndStart(&firmware) != nil else { return XCTFail("start refused") }
      firmware.firmwareFaulted()
      XCTAssertEqual(firmware.phase, .lost)
      XCTAssertNil(firmware.beginSuspend(work: .drained))
    }
  }
}
