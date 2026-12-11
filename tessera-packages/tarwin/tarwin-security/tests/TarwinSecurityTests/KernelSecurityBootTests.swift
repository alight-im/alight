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

private func zeroBackingBytes<Element>(_ buffer: UnsafeMutableBufferPointer<Element>) {
  let raw = UnsafeMutableRawBufferPointer(buffer)
  for index in raw.indices { raw[index] = 0 }
}

private func backingBytesZero<Element>(_ buffer: UnsafeMutableBufferPointer<Element>) -> Bool {
  UnsafeRawBufferPointer(UnsafeMutableRawBufferPointer(buffer)).allSatisfy { $0 == 0 }
}

/// Zeroed pinned backing the test owns for the composition's whole life.
/// Zero is the pristine pattern: a composition that writes nothing leaves it.
private final class BootSecurityBacking {
  let keyringStorage: UnsafeMutableBufferPointer<KeyringSlot>
  let referenceStorage: UnsafeMutableBufferPointer<SpeculationSafeReferenceSlot>
  let objectStorage: UnsafeMutableBufferPointer<KernelKeyObjectSlot>
  let ownerStorage: UnsafeMutableBufferPointer<KernelKeyObjectBackendOwner>

  init(
    keyringCapacity: Int = 4,
    referenceCount: Int = 4,
    objectCount: Int = 4,
    ownerCount: Int? = nil
  ) {
    keyringStorage = .allocate(capacity: keyringCapacity + 1)
    referenceStorage = .allocate(capacity: referenceCount)
    objectStorage = .allocate(capacity: objectCount)
    ownerStorage = .allocate(capacity: ownerCount ?? keyringCapacity + 1)
    zeroBackingBytes(keyringStorage)
    zeroBackingBytes(referenceStorage)
    zeroBackingBytes(objectStorage)
    zeroBackingBytes(ownerStorage)
  }

  deinit {
    keyringStorage.deallocate()
    referenceStorage.deallocate()
    objectStorage.deallocate()
    ownerStorage.deallocate()
  }

  var untouched: Bool {
    backingBytesZero(keyringStorage)
      && backingBytesZero(referenceStorage)
      && backingBytesZero(objectStorage)
      && backingBytesZero(ownerStorage)
  }
}

private func admitMachine(
  securityByte: UInt8 = 0,
  randomization: KernelRandomizationSurfaces = .complete,
  hardening: [CpuHardeningState],
  speculation: [CpuSpeculationState],
  table: CpuMitigationTable,
  runningTrain: UInt32 = 26,
  keyringStorage: UnsafeMutableBufferPointer<KeyringSlot>,
  keyObjectReferenceStorage: UnsafeMutableBufferPointer<SpeculationSafeReferenceSlot>,
  keyObjectStorage: UnsafeMutableBufferPointer<KernelKeyObjectSlot>,
  keyObjectBackendOwnerStorage: UnsafeMutableBufferPointer<KernelKeyObjectBackendOwner>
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
        keyringStorage: keyringStorage,
        keyObjectReferenceStorage: keyObjectReferenceStorage,
        keyObjectStorage: keyObjectStorage,
        keyObjectBackendOwnerStorage: keyObjectBackendOwnerStorage)
    }
  }
  return result
}

private func admitMachine(
  securityByte: UInt8 = 0,
  randomization: KernelRandomizationSurfaces = .complete,
  hardening: [CpuHardeningState],
  speculation: [CpuSpeculationState],
  table: CpuMitigationTable,
  runningTrain: UInt32 = 26,
  backing: BootSecurityBacking
) -> KernelSecurityBoot? {
  admitMachine(
    securityByte: securityByte,
    randomization: randomization,
    hardening: hardening,
    speculation: speculation,
    table: table,
    runningTrain: runningTrain,
    keyringStorage: backing.keyringStorage,
    keyObjectReferenceStorage: backing.referenceStorage,
    keyObjectStorage: backing.objectStorage,
    keyObjectBackendOwnerStorage: backing.ownerStorage)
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
  var keyObjectCapacity = -1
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
      keyObjectCapacity: value.keyObjects.capacity,
      installationKind: value.securityState.installationKind,
      softReboot: value.securityState.softReboot)
  case .none:
    return BootSummary()
  }
}

final class KernelSecurityBootTests: XCTestCase {
  func testCompleteEvidenceAdmitsMachineAndConstructsKeyCustody() {
    let backing = BootSecurityBacking()
    let summary = summarize(admitMachine(
      hardening: [bootReadyHardening()],
      speculation: admittedSpeculation(),
      table: seedMitigationTable(train: 26),
      backing: backing))
    XCTAssertTrue(summary.admitted)
    XCTAssertEqual(summary.predictorBarrier, true)
    XCTAssertEqual(summary.branchHistoryClear, true)
    XCTAssertEqual(summary.returnStackFill, true)
    XCTAssertEqual(summary.guestEntryFlush, true)
    XCTAssertEqual(summary.guestExitFlush, true)
    XCTAssertEqual(summary.keyringCapacity, 4)
    XCTAssertEqual(summary.keyObjectCapacity, 3)
    XCTAssertEqual(summary.installationKind, .certified)
  }

  func testSecurityByteCarriesThroughAdmission() {
    let backing = BootSecurityBacking()
    // Bit 3 set: a standard installation; bit 4 set: reached by soft reboot.
    let summary = summarize(admitMachine(
      securityByte: 0x18,
      hardening: [bootReadyHardening()],
      speculation: admittedSpeculation(),
      table: seedMitigationTable(train: 26),
      backing: backing))
    XCTAssertEqual(summary.installationKind, .standard)
    XCTAssertEqual(summary.softReboot, true)
  }

  func testReservedSecurityByteRefusesAndWritesNothing() {
    let backing = BootSecurityBacking()
    XCTAssertFalse(summarize(admitMachine(
      securityByte: 0x20,
      hardening: [bootReadyHardening()],
      speculation: admittedSpeculation(),
      table: seedMitigationTable(train: 26),
      backing: backing)).admitted)
    XCTAssertTrue(backing.untouched)
  }

  func testIncompleteRandomizationRefusesAndWritesNothing() {
    let backing = BootSecurityBacking()
    let partial = KernelRandomizationSurfaces.complete.subtracting(.directMap)
    XCTAssertFalse(summarize(admitMachine(
      randomization: partial,
      hardening: [bootReadyHardening()],
      speculation: admittedSpeculation(),
      table: seedMitigationTable(train: 26),
      backing: backing)).admitted)
    XCTAssertTrue(backing.untouched)
  }

  func testIncompletelyHardenedCpuRefusesAndWritesNothing() {
    let backing = BootSecurityBacking()
    var missing = requiredKernelHardening(.aarch64, features: bootArmFeatures)!
    missing.remove(.backwardEdgeIntegrity)
    XCTAssertFalse(summarize(admitMachine(
      hardening: [CpuHardeningState(features: bootArmFeatures, active: missing)],
      speculation: admittedSpeculation(),
      table: seedMitigationTable(train: 26),
      backing: backing)).admitted)
    XCTAssertTrue(backing.untouched)
  }

  func testUnsupportedCpuSpeculationEvidenceRefusesAndWritesNothing() {
    let backing = BootSecurityBacking()
    XCTAssertFalse(summarize(admitMachine(
      hardening: [bootReadyHardening()],
      speculation: [
        CpuSpeculationState(
          identifier: bootA510, active: bootEveryClass.subtracting(.userIndexMasking))
      ],
      table: seedMitigationTable(train: 26),
      backing: backing)).admitted)
    XCTAssertTrue(backing.untouched)
  }

  func testTableOfAnotherTrainRefusesAndWritesNothing() {
    let backing = BootSecurityBacking()
    XCTAssertFalse(summarize(admitMachine(
      hardening: [bootReadyHardening()],
      speculation: admittedSpeculation(),
      table: seedMitigationTable(train: 25),
      backing: backing)).admitted)
    XCTAssertTrue(backing.untouched)
  }

  func testMismatchedCpuEvidenceCountsRefuse() {
    let backing = BootSecurityBacking()
    XCTAssertFalse(summarize(admitMachine(
      hardening: [bootReadyHardening(), bootReadyHardening()],
      speculation: admittedSpeculation(),
      table: seedMitigationTable(train: 26),
      backing: backing)).admitted)
    XCTAssertTrue(backing.untouched)
  }

  func testMismatchedKeyObjectBackingRefusesAndWritesNothing() {
    let backing = BootSecurityBacking(referenceCount: 3)
    XCTAssertFalse(summarize(admitMachine(
      hardening: [bootReadyHardening()],
      speculation: admittedSpeculation(),
      table: seedMitigationTable(train: 26),
      backing: backing)).admitted)
    XCTAssertTrue(backing.untouched)
  }

  func testWrongReverseOwnerCountRefusesAndWritesNothing() {
    let backing = BootSecurityBacking(ownerCount: 4)
    XCTAssertFalse(summarize(admitMachine(
      hardening: [bootReadyHardening()],
      speculation: admittedSpeculation(),
      table: seedMitigationTable(train: 26),
      backing: backing)).admitted)
    XCTAssertTrue(backing.untouched)
  }

  func testOverlappingKeyCustodyBackingRefusesBeforeWriting() {
    let separate = BootSecurityBacking()
    let overlapping = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 16)
    defer { overlapping.deallocate() }
    for index in overlapping.indices { overlapping[index] = 0 }
    let keyringStorage = UnsafeMutableBufferPointer<KeyringSlot>(
      start: overlapping.baseAddress!.assumingMemoryBound(to: KeyringSlot.self), count: 5)
    let referenceStorage = UnsafeMutableBufferPointer<SpeculationSafeReferenceSlot>(
      start: overlapping.baseAddress!.assumingMemoryBound(to: SpeculationSafeReferenceSlot.self),
      count: 4)

    XCTAssertFalse(summarize(admitMachine(
      hardening: [bootReadyHardening()],
      speculation: admittedSpeculation(),
      table: seedMitigationTable(train: 26),
      keyringStorage: keyringStorage,
      keyObjectReferenceStorage: referenceStorage,
      keyObjectStorage: separate.objectStorage,
      keyObjectBackendOwnerStorage: separate.ownerStorage)).admitted)
    XCTAssertTrue(overlapping.allSatisfy { $0 == 0 })
    XCTAssertTrue(separate.untouched)
  }

  func testEmptyKeyringStorageRefusesAfterAdmissionPasses() {
    let backing = BootSecurityBacking()
    let storage = UnsafeMutableBufferPointer<KeyringSlot>.allocate(capacity: 0)
    defer { storage.deallocate() }
    XCTAssertFalse(summarize(admitMachine(
      hardening: [bootReadyHardening()],
      speculation: admittedSpeculation(),
      table: seedMitigationTable(train: 26),
      keyringStorage: storage,
      keyObjectReferenceStorage: backing.referenceStorage,
      keyObjectStorage: backing.objectStorage,
      keyObjectBackendOwnerStorage: backing.ownerStorage)).admitted)
    XCTAssertTrue(backing.untouched)
  }

  func testNoCpusRefuseAndWriteNothing() {
    let backing = BootSecurityBacking()
    XCTAssertFalse(summarize(admitMachine(
      hardening: [],
      speculation: [],
      table: seedMitigationTable(train: 26),
      backing: backing)).admitted)
    XCTAssertTrue(backing.untouched)
  }
}
