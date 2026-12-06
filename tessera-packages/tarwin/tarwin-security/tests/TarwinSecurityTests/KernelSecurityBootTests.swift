import XCTest

@testable import TarwinSecurity

private let bootArmFeatures: CpuFeatures = [
  .aarch64Base, .aarch64VHE, .aarch64PAN, .aarch64PAN2, .aarch64TGran16,
  .gicv3, .genericTimer, .psci11,
]
private let bootA510 = CpuModelIdentifier.aarch64(
  implementer: 0x41, part: 0xD46, variant: 0, revision: 2)
private let bootEveryClass = SpeculativeMitigations(rawValue: 0xFF)

private func bootReadyHardening() -> CpuHardeningState {
  CpuHardeningState(
    features: bootArmFeatures,
    active: requiredKernelHardening(.aarch64, features: bootArmFeatures)!)
}

/// Zeroed slot storage the test owns for the composition's whole life. Zero
/// is the pristine pattern: a composition that writes nothing leaves it.
private final class BootKeyringStorage {
  let storage: UnsafeMutableBufferPointer<KeyringSlot>

  init(capacity: Int = 4) {
    storage = .allocate(capacity: capacity + 1)
    let raw = UnsafeMutableRawBufferPointer(storage)
    for index in raw.indices { raw[index] = 0 }
  }

  deinit { storage.deallocate() }

  var untouched: Bool {
    UnsafeRawBufferPointer(storage).allSatisfy { $0 == 0 }
  }
}

private func admitMachine(
  securityByte: UInt8 = 0,
  randomization: KernelRandomizationSurfaces = .complete,
  hardening: [CpuHardeningState],
  speculation: [CpuSpeculationState],
  table: CpuMitigationTable,
  runningTrain: UInt32 = 26,
  storage: UnsafeMutableBufferPointer<KeyringSlot>
) -> KernelSecurityBoot? {
  // Array.withUnsafeBufferPointer precedes noncopyable results, so the
  // composition is moved into a local the non-escaping closures capture.
  var result: KernelSecurityBoot? = nil
  hardening.withUnsafeBufferPointer { hardeningBuffer in
    speculation.withUnsafeBufferPointer { speculationBuffer in
      result = KernelSecurityBoot(
        securityByte: securityByte,
        architecture: .aarch64,
        randomization: randomization,
        hardeningCpus: hardeningBuffer,
        speculationCpus: speculationBuffer,
        table: table,
        runningTrain: runningTrain,
        keyringStorage: storage)
    }
  }
  return result
}

private func admittedSpeculation() -> [CpuSpeculationState] {
  [CpuSpeculationState(identifier: bootA510, active: bootEveryClass)]
}

private struct BootSummary {
  var admitted = false
  var predictorBarrier = false
  var branchHistoryClear = false
  var returnStackFill = false
  var guestEntryFlush = false
  var guestExitFlush = false
  var keyringCapacity = -1
  var installationKind: InstallationKind?
  var softReboot = false
}

// XCTest assertions take copyable values; the move-only composition is
// consumed once into a copyable summary of what admission produced.
private func summarize(_ boot: consuming KernelSecurityBoot?) -> BootSummary {
  switch boot {
  case .some(let value):
    return BootSummary(
      admitted: true,
      predictorBarrier: value.speculationPolicy.processPredictorBarrier,
      branchHistoryClear: value.speculationPolicy.branchHistoryClearOnUserEntry,
      returnStackFill: value.speculationPolicy.returnStackFillOnUserEntry,
      guestEntryFlush: value.speculationPolicy.guestEntryFlush,
      guestExitFlush: value.speculationPolicy.guestExitFlush,
      keyringCapacity: value.keyring.capacity,
      installationKind: value.securityState.installationKind,
      softReboot: value.securityState.softReboot)
  case .none:
    return BootSummary()
  }
}

final class KernelSecurityBootTests: XCTestCase {
  func testCompleteEvidenceAdmitsMachineAndConstructsKeyring() {
    let slots = BootKeyringStorage()
    let summary = summarize(admitMachine(
      hardening: [bootReadyHardening()],
      speculation: admittedSpeculation(),
      table: seedMitigationTable(train: 26),
      storage: slots.storage))
    XCTAssertTrue(summary.admitted)
    XCTAssertEqual(summary.predictorBarrier, true)
    XCTAssertEqual(summary.branchHistoryClear, true)
    XCTAssertEqual(summary.returnStackFill, true)
    XCTAssertEqual(summary.guestEntryFlush, true)
    XCTAssertEqual(summary.guestExitFlush, true)
    XCTAssertEqual(summary.keyringCapacity, 4)
    XCTAssertEqual(summary.installationKind, .certified)
  }

  func testSecurityByteCarriesThroughAdmission() {
    let slots = BootKeyringStorage()
    // Bit 3 set: a standard installation; bit 4 set: reached by soft reboot.
    let summary = summarize(admitMachine(
      securityByte: 0x18,
      hardening: [bootReadyHardening()],
      speculation: admittedSpeculation(),
      table: seedMitigationTable(train: 26),
      storage: slots.storage))
    XCTAssertEqual(summary.installationKind, .standard)
    XCTAssertEqual(summary.softReboot, true)
  }

  func testReservedSecurityByteRefusesAndWritesNothing() {
    let slots = BootKeyringStorage()
    XCTAssertFalse(summarize(admitMachine(
      securityByte: 0x20,
      hardening: [bootReadyHardening()],
      speculation: admittedSpeculation(),
      table: seedMitigationTable(train: 26),
      storage: slots.storage)).admitted)
    XCTAssertTrue(slots.untouched)
  }

  func testIncompleteRandomizationRefusesAndWritesNothing() {
    let slots = BootKeyringStorage()
    let partial = KernelRandomizationSurfaces.complete.subtracting(.directMap)
    XCTAssertFalse(summarize(admitMachine(
      randomization: partial,
      hardening: [bootReadyHardening()],
      speculation: admittedSpeculation(),
      table: seedMitigationTable(train: 26),
      storage: slots.storage)).admitted)
    XCTAssertTrue(slots.untouched)
  }

  func testIncompletelyHardenedCpuRefusesAndWritesNothing() {
    let slots = BootKeyringStorage()
    var missing = requiredKernelHardening(.aarch64, features: bootArmFeatures)!
    missing.remove(.backwardEdgeIntegrity)
    XCTAssertFalse(summarize(admitMachine(
      hardening: [CpuHardeningState(features: bootArmFeatures, active: missing)],
      speculation: admittedSpeculation(),
      table: seedMitigationTable(train: 26),
      storage: slots.storage)).admitted)
    XCTAssertTrue(slots.untouched)
  }

  func testUnsupportedCpuSpeculationEvidenceRefusesAndWritesNothing() {
    let slots = BootKeyringStorage()
    XCTAssertFalse(summarize(admitMachine(
      hardening: [bootReadyHardening()],
      speculation: [
        CpuSpeculationState(
          identifier: bootA510, active: bootEveryClass.subtracting(.userIndexMasking))
      ],
      table: seedMitigationTable(train: 26),
      storage: slots.storage)).admitted)
    XCTAssertTrue(slots.untouched)
  }

  func testTableOfAnotherTrainRefusesAndWritesNothing() {
    let slots = BootKeyringStorage()
    XCTAssertFalse(summarize(admitMachine(
      hardening: [bootReadyHardening()],
      speculation: admittedSpeculation(),
      table: seedMitigationTable(train: 25),
      storage: slots.storage)).admitted)
    XCTAssertTrue(slots.untouched)
  }

  func testMismatchedCpuEvidenceCountsRefuse() {
    let slots = BootKeyringStorage()
    XCTAssertFalse(summarize(admitMachine(
      hardening: [bootReadyHardening(), bootReadyHardening()],
      speculation: admittedSpeculation(),
      table: seedMitigationTable(train: 26),
      storage: slots.storage)).admitted)
    XCTAssertTrue(slots.untouched)
  }

  func testEmptyKeyringStorageRefusesAfterAdmissionPasses() {
    let storage = UnsafeMutableBufferPointer<KeyringSlot>.allocate(capacity: 0)
    defer { storage.deallocate() }
    XCTAssertFalse(summarize(admitMachine(
      hardening: [bootReadyHardening()],
      speculation: admittedSpeculation(),
      table: seedMitigationTable(train: 26),
      storage: storage)).admitted)
  }

  func testNoCpusRefuseAndWriteNothing() {
    let slots = BootKeyringStorage()
    XCTAssertFalse(summarize(admitMachine(
      hardening: [],
      speculation: [],
      table: seedMitigationTable(train: 26),
      storage: slots.storage)).admitted)
    XCTAssertTrue(slots.untouched)
  }
}
