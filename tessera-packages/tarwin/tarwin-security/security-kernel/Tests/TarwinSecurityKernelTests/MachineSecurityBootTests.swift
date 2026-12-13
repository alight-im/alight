import Foundation
import KCore
import TarwinSecurity
import XCTest

@testable import TarwinSecurityKernel

private let machineBootArmFeatures: CpuFeatures = [
  .aarch64Base, .aarch64VHE, .aarch64PAN, .aarch64PAN2, .aarch64TGran16,
  .gicv3, .genericTimer, .psci11,
]
private let machineBootA510 = CpuModelIdentifier.aarch64(
  implementer: 0x41, part: 0xD46, variant: 0, revision: 2)
private let machineBootEveryClass = SpeculativeMitigations(rawValue: 0xFF)

private func machineBootReadyHardening() -> CpuHardeningState {
  CpuHardeningState(
    features: machineBootArmFeatures,
    active: requiredKernelHardening(.aarch64, features: machineBootArmFeatures)!)
}

private func machineBootSpeculation() -> [CpuSpeculationState] {
  [CpuSpeculationState(identifier: machineBootA510, active: machineBootEveryClass)]
}

private func zeroMachineBackingBytes<Element>(_ buffer: UnsafeMutableBufferPointer<Element>) {
  let raw = UnsafeMutableRawBufferPointer(buffer)
  for index in raw.indices { raw[index] = 0 }
}

private func machineBackingBytesZero<Element>(_ buffer: UnsafeMutableBufferPointer<Element>) -> Bool {
  UnsafeRawBufferPointer(UnsafeMutableRawBufferPointer(buffer)).allSatisfy { $0 == 0 }
}

/// Pinned storage for the whole machine composition. Every byte starts
/// zeroed so a refused composition can prove that it wrote nothing.
private final class MachineSecurityBootBacking {
  let keyringStorage: UnsafeMutableBufferPointer<KeyringSlot>
  let referenceStorage: UnsafeMutableBufferPointer<SpeculationSafeReferenceSlot>
  let objectStorage: UnsafeMutableBufferPointer<KernelKeyObjectSlot>
  let ownerStorage: UnsafeMutableBufferPointer<KernelKeyObjectBackendOwner>
  let protectedState: UnsafeMutablePointer<ProtectedDataState>
  let imageLinks: UnsafeMutableBufferPointer<UInt32>
  let processLinks: UnsafeMutableBufferPointer<UInt32>
  let writers: UnsafeMutableBufferPointer<GatedWriter>

  init(
    keyringCapacity: Int = 4, objectCapacity: Int = 3, images: Int = 4,
    processes: Int = 4, cpus: Int = 1
  ) {
    keyringStorage = .allocate(capacity: keyringCapacity + 1)
    referenceStorage = .allocate(capacity: objectCapacity + 1)
    objectStorage = .allocate(capacity: objectCapacity + 1)
    ownerStorage = .allocate(capacity: keyringCapacity + 1)
    protectedState = .allocate(capacity: 1)
    imageLinks = .allocate(capacity: images + 1)
    processLinks = .allocate(capacity: processes + 1)
    writers = .allocate(capacity: cpus)

    zeroMachineBackingBytes(keyringStorage)
    zeroMachineBackingBytes(referenceStorage)
    zeroMachineBackingBytes(objectStorage)
    zeroMachineBackingBytes(ownerStorage)
    zeroMachineBackingBytes(imageLinks)
    zeroMachineBackingBytes(processLinks)
    zeroMachineBackingBytes(writers)
    let stateBytes = UnsafeMutableRawBufferPointer(
      start: UnsafeMutableRawPointer(protectedState),
      count: MemoryLayout<ProtectedDataState>.stride)
    for index in stateBytes.indices { stateBytes[index] = 0 }
  }

  deinit {
    keyringStorage.deallocate()
    referenceStorage.deallocate()
    objectStorage.deallocate()
    ownerStorage.deallocate()
    protectedState.deallocate()
    imageLinks.deallocate()
    processLinks.deallocate()
    writers.deallocate()
  }

  var untouched: Bool {
    machineBackingBytesZero(keyringStorage)
      && machineBackingBytesZero(referenceStorage)
      && machineBackingBytesZero(objectStorage)
      && machineBackingBytesZero(ownerStorage)
      && machineBackingBytesZero(imageLinks)
      && machineBackingBytesZero(processLinks)
      && machineBackingBytesZero(writers)
      && UnsafeRawBufferPointer(
        start: UnsafeRawPointer(protectedState),
        count: MemoryLayout<ProtectedDataState>.stride).allSatisfy { $0 == 0 }
  }

  /// Balance the protected-data constructor's initialization after a test
  /// has finished using a successful composition.
  func deinitializeControlMemory() {
    protectedState.deinitialize(count: 1)
    writers.deinitialize()
  }
}

/// Activation backing poisoned before use so a refused composition cannot
/// hide an initialization write of the zero value it would publish.
private final class MachineProtectionKeyBacking {
  let bitmap: UnsafeMutableBufferPointer<KernelAtomicUInt64>
  let control: UnsafeMutablePointer<KernelAtomicUInt64>

  init(cpuCount: Int = 1) {
    let words = ProtectionKeyAdmission.bitmapWords(cpuCount: cpuCount)!
    bitmap = .allocate(capacity: words)
    control = .allocate(capacity: 1)
    let bitmapBytes = UnsafeMutableRawBufferPointer(bitmap)
    for index in bitmapBytes.indices { bitmapBytes[index] = 0xA5 }
    let controlBytes = UnsafeMutableRawBufferPointer(
      start: UnsafeMutableRawPointer(control), count: MemoryLayout<KernelAtomicUInt64>.stride)
    for index in controlBytes.indices { controlBytes[index] = 0xA5 }
  }

  deinit {
    bitmap.deallocate()
    control.deallocate()
  }

  var poisoned: Bool {
    UnsafeRawBufferPointer(UnsafeMutableRawBufferPointer(bitmap)).allSatisfy { $0 == 0xA5 }
      && UnsafeRawBufferPointer(
        start: UnsafeRawPointer(control), count: MemoryLayout<KernelAtomicUInt64>.stride)
        .allSatisfy { $0 == 0xA5 }
  }

  var initializedZero: Bool {
    UnsafeRawBufferPointer(UnsafeMutableRawBufferPointer(bitmap)).allSatisfy { $0 == 0 }
      && UnsafeRawBufferPointer(
        start: UnsafeRawPointer(control), count: MemoryLayout<KernelAtomicUInt64>.stride)
        .allSatisfy { $0 == 0 }
  }

  func deinitialize() {
    bitmap.deinitialize()
    control.deinitialize(count: 1)
  }
}

private func admitMachineSecurityBoot(
  securityByte: UInt8 = 0,
  hardening: [CpuHardeningState] = [machineBootReadyHardening()],
  speculation: [CpuSpeculationState] = machineBootSpeculation(),
  backing: MachineSecurityBootBacking,
  port: ModelPort,
  resources: ResourceRightsDirectoryLayout = resourceLayout,
  keyringStorage: UnsafeMutableBufferPointer<KeyringSlot>? = nil,
  referenceStorage: UnsafeMutableBufferPointer<SpeculationSafeReferenceSlot>? = nil,
  objectStorage: UnsafeMutableBufferPointer<KernelKeyObjectSlot>? = nil,
  ownerStorage: UnsafeMutableBufferPointer<KernelKeyObjectBackendOwner>? = nil,
  protectedState: UnsafeMutablePointer<ProtectedDataState>? = nil,
  imageLinks: UnsafeMutableBufferPointer<UInt32>? = nil,
  processLinks: UnsafeMutableBufferPointer<UInt32>? = nil,
  writers: UnsafeMutableBufferPointer<GatedWriter>? = nil,
  protectionKeyBacking: MachineProtectionKeyBacking? = nil,
  protectionKeyBitmap: UnsafeMutableBufferPointer<KernelAtomicUInt64>? = nil,
  protectionKeyControl: UnsafeMutablePointer<KernelAtomicUInt64>? = nil,
  revocationPages: Int = 0,
  trustRoots: Int = 0,
  pageTableFormat: ProtectedPageTableFormat? = nil,
  bootRevocations: UnsafeRawBufferPointer? = nil,
  bootResources: UnsafeBufferPointer<ProtectedBootResource>? = nil,
  bootTrustRoots: UnsafeBufferPointer<ProtectedBootTrustRoot>? = nil
) -> KernelSecurityMachineBoot<ModelPort>? {
  let keyring = keyringStorage ?? backing.keyringStorage
  let references = referenceStorage ?? backing.referenceStorage
  let objects = objectStorage ?? backing.objectStorage
  let owners = ownerStorage ?? backing.ownerStorage
  let state = protectedState ?? backing.protectedState
  let images = imageLinks ?? backing.imageLinks
  let processes = processLinks ?? backing.processLinks
  let writerStorage = writers ?? backing.writers
  let activationBitmap = protectionKeyBitmap ?? protectionKeyBacking?.bitmap
  let activationControl = protectionKeyControl ?? protectionKeyBacking?.control
  let table = seedMitigationTable(train: 26)
  var result: KernelSecurityMachineBoot<ModelPort>? = nil
  hardening.withUnsafeBufferPointer { hardeningBuffer in
    speculation.withUnsafeBufferPointer { speculationBuffer in
      result = KernelSecurityMachineBoot(
        securityByte: securityByte,
        architecture: .aarch64,
        randomization: .complete,
        hardeningCpus: hardeningBuffer,
        speculationCpus: speculationBuffer,
        table: table,
        runningTrain: 26,
        keyringStorage: keyring,
        keyObjectReferenceStorage: references,
        keyObjectStorage: objects,
        keyObjectBackendOwnerStorage: owners,
        port: port,
        protectedResources: resources,
        protectedState: state,
        imageLinks: images,
        processLinks: processes,
        writers: writerStorage,
        revocationPageCount: revocationPages,
        trustRootCapacity: trustRoots,
        pageTableFormat: pageTableFormat,
        protectionKeyBitmap: activationBitmap,
        protectionKeyControl: activationControl,
        bootRevocations: bootRevocations,
        bootResources: bootResources,
        bootTrustRoots: bootTrustRoots)
    }
  }
  return result
}

// XCTest assertions take copyable values; consume the move-only composition
// into the copyable admission fact a refusal test needs.
private func machineBootWasRefused(
  _ boot: consuming KernelSecurityMachineBoot<ModelPort>?
) -> Bool {
  switch boot {
  case .none: return true
  case .some(_): return false
  }
}

private func machineBootPort(
  images: Int = 4, processes: Int = 4, cpus: Int = 1, keyed: Bool = false,
  revocationPages: Int = 0, trustRoots: Int = 0
) -> ModelPort {
  let layout = ProtectedDataLayout(
    imageCapacity: images, processCapacity: processes, pageWordCount: 512,
    pageTablePageCount: 0, revocationPageCount: revocationPages,
    trustRootCapacity: trustRoots)!
  return ModelPort(
    cpuCount: cpus, pageWordCount: 512, pageCount: layout.wordCount / 512,
    requiresProtectionKeyAdmission: keyed)
}

/// Canonical TRV1 members for machine-boot tests, in the same shape the
/// protected-revocation tests use: strictly increasing canonical inputs the
/// wire writer admits, so a refusal is never the input writer's own.
private func machineBootRevocationWire(
  week: UInt8, buildCount: Int, serialValues: [UInt8]
) -> [UInt8]? {
  guard let train = TarwinTrainVersion(year: 26, month: 1, week: week),
    let byteCount = revocationWireListByteCount(
      buildIdentifierCount: buildCount, serialCount: serialValues.count)
  else { return nil }
  var builds = [UInt8](repeating: 0, count: buildCount * RevocationWireList.buildIdentifierBytes)
  for index in 0..<buildCount {
    for lane in 0..<8 {
      builds[index * RevocationWireList.buildIdentifierBytes + lane] =
        UInt8(truncatingIfNeeded: UInt64(index + 1) >> UInt64(lane * 8))
    }
  }
  var serials = [UInt8](
    repeating: 0, count: serialValues.count * RevocationWireList.serialRecordBytes)
  for (index, value) in serialValues.enumerated() {
    let at = index * RevocationWireList.serialRecordBytes
    serials[at] = 0
    serials[at + 1] = 4
    serials[at + 4] = value
  }
  var output = [UInt8](repeating: 0, count: byteCount)
  let written = builds.withUnsafeBytes { buildBytes in
    serials.withUnsafeBytes { serialBytes in
      output.withUnsafeMutableBytes { outputBytes in
        writeRevocationWireList(
          train: train, buildIdentifiers: buildBytes, serialRecords: serialBytes,
          into: outputBytes)
      }
    }
  }
  return written ? output : nil
}

private func machineBootBuildIdentifier(_ number: UInt64) -> [UInt8] {
  var bytes = [UInt8](repeating: 0, count: RevocationWireList.buildIdentifierBytes)
  for lane in 0..<8 {
    bytes[lane] = UInt8(truncatingIfNeeded: number >> UInt64(lane * 8))
  }
  return bytes
}

final class MachineSecurityBootTests: XCTestCase {
  /// Complete evidence admits one machine: key custody and protected data
  /// are both present, with the exact sacrificial-backed capacities their
  /// storage describes.
  func testCompleteEvidenceAdmitsSecurityAndProtectedDataTogether() throws {
    let backing = MachineSecurityBootBacking()
    let port = machineBootPort()
    guard let boot = admitMachineSecurityBoot(backing: backing, port: port) else {
      return XCTFail("complete machine evidence was refused")
    }

    XCTAssertEqual(boot.admission.securityState.installationKind, .certified)
    XCTAssertEqual(boot.admission.keyring.capacity, 4)
    XCTAssertEqual(boot.admission.keyObjects.capacity, 3)
    XCTAssertEqual(boot.protectedData.imageCapacity, 4)
    XCTAssertEqual(boot.protectedData.processCapacity, 4)
    XCTAssertNil(boot.protectionKeyAdmission)
    let protectedData = boot.protectedData
    port.run(cpu: 0) {
      guard
        case .named(let image) = protectedData.nameImage(
          source: .verifiedImage, identity: identity(1), canonicalByteCount: 0x4000,
          train: 26)
      else { return XCTFail("image not named") }
      XCTAssertEqual(protectedData.markExecutable(image), .written)
      XCTAssertTrue(protectedData.permitsExecution(image, identity: identity(1)))
    }
    XCTAssertEqual(port.refusedStores, 0)
    let bootRefused = machineBootWasRefused(consume boot)
    XCTAssertFalse(bootRefused)
    backing.deinitializeControlMemory()
  }

  /// Translation-format evidence is immutable boot evidence and must belong
  /// to the architecture being admitted; another architecture's optional
  /// encoding rules are never installed on this machine.
  func testPageTableFormatEvidenceMustMatchBootArchitecture() throws {
    do {
      let format = ProtectedPageTableFormat.aarch64(lpa2: true, permissionIndirection: false)
      let backing = MachineSecurityBootBacking()
      let port = machineBootPort()
      guard
        let boot = admitMachineSecurityBoot(
          backing: backing, port: port, pageTableFormat: format)
      else { return XCTFail("matching machine format evidence was refused") }
      XCTAssertEqual(boot.protectedData.pageTableFormat, format)
      let bootRefused = machineBootWasRefused(consume boot)
      XCTAssertFalse(bootRefused)
      backing.deinitializeControlMemory()
    }

    do {
      let backing = MachineSecurityBootBacking()
      let port = machineBootPort()
      XCTAssertTrue(
        machineBootWasRefused(
          admitMachineSecurityBoot(
            backing: backing, port: port,
            pageTableFormat: .x64(la57: true, page1GiB: true))))
      XCTAssertTrue(backing.untouched)
    }
  }

  /// Aarch64 GCS is optional machine evidence, not a format preference. The
  /// immutable translation format must agree with the intersection of every
  /// hardening CPU's feature inventory in both directions.
  func testAarch64GuardedControlStackFormatEvidenceMustMatchMachineWideFeatures() throws {
    let gcsFeatures = machineBootArmFeatures.union(CpuFeatures.gcs)
    let gcsHardening = CpuHardeningState(
      features: gcsFeatures,
      active: requiredKernelHardening(.aarch64, features: gcsFeatures)!)
    let gcsFormat = ProtectedPageTableFormat.aarch64(
      lpa2: false, permissionIndirection: true, guardedControlStack: true)
    let formatWithoutGCS = ProtectedPageTableFormat.aarch64(
      lpa2: false, permissionIndirection: true)

    do {
      let backing = MachineSecurityBootBacking()
      let port = machineBootPort()
      guard
        let boot = admitMachineSecurityBoot(
          hardening: [gcsHardening], backing: backing, port: port,
          pageTableFormat: gcsFormat)
      else { return XCTFail("matching machine-wide GCS evidence was refused") }
      XCTAssertEqual(boot.protectedData.pageTableFormat, gcsFormat)
      let bootRefused = machineBootWasRefused(consume boot)
      XCTAssertFalse(bootRefused)
      backing.deinitializeControlMemory()
    }

    do {
      // The format may not claim a control-flow mechanism absent from even
      // the one CPU in the machine inventory.
      let backing = MachineSecurityBootBacking()
      let port = machineBootPort()
      XCTAssertTrue(
        machineBootWasRefused(
          admitMachineSecurityBoot(
            backing: backing, port: port, pageTableFormat: gcsFormat)))
      XCTAssertTrue(backing.untouched)
    }

    do {
      // Omitting the encoding is equally inconsistent on a machine whose
      // whole inventory has FEAT_GCS: section 25.2 makes the mechanism
      // mandatory there, and a format without it could never publish the
      // required control-stack translations.
      let backing = MachineSecurityBootBacking()
      let port = machineBootPort()
      XCTAssertTrue(
        machineBootWasRefused(
          admitMachineSecurityBoot(
            hardening: [gcsHardening], backing: backing, port: port,
            pageTableFormat: formatWithoutGCS)))
      XCTAssertTrue(backing.untouched)
    }

    do {
      // Omitting the format is not outside this relation: it selects the
      // base profile's false control-flow evidence, which is still a mismatch
      // on a machine whose CPUs all have FEAT_GCS.
      let backing = MachineSecurityBootBacking()
      let port = machineBootPort()
      XCTAssertTrue(
        machineBootWasRefused(
          admitMachineSecurityBoot(
            hardening: [gcsHardening], backing: backing, port: port)))
      XCTAssertTrue(backing.untouched)
    }

    do {
      // Presence is the section 5.1 intersection. One core without FEAT_GCS
      // makes the machine a no-GCS machine even when another core has it.
      let backing = MachineSecurityBootBacking(cpus: 2)
      let port = machineBootPort(cpus: 2)
      let speculationState = machineBootSpeculation()[0]
      XCTAssertTrue(
        machineBootWasRefused(
          admitMachineSecurityBoot(
            hardening: [gcsHardening, machineBootReadyHardening()],
            speculation: [speculationState, speculationState],
            backing: backing, port: port, pageTableFormat: gcsFormat)))
      XCTAssertTrue(backing.untouched)
    }

    do {
      // The same heterogeneous inventory is a valid no-GCS machine when the
      // format agrees with that intersection rather than over-refusing the
      // ordinary guarded-layout translations.
      let backing = MachineSecurityBootBacking(cpus: 2)
      let port = machineBootPort(cpus: 2)
      let speculationState = machineBootSpeculation()[0]
      guard
        let boot = admitMachineSecurityBoot(
          hardening: [gcsHardening, machineBootReadyHardening()],
          speculation: [speculationState, speculationState],
          backing: backing, port: port, pageTableFormat: formatWithoutGCS)
      else { return XCTFail("matching heterogeneous no-GCS evidence was refused") }
      let bootRefused = machineBootWasRefused(consume boot)
      XCTAssertFalse(bootRefused)
      backing.deinitializeControlMemory()
    }
  }

  /// A keyed machine's exact-once activation evidence is constructed in the
  /// same write-boundary as the rest of boot security.
  func testProtectionKeyAdmissionJoinsMachineBoot() throws {
    let backing = MachineSecurityBootBacking()
    let keyBacking = MachineProtectionKeyBacking()
    let port = machineBootPort(keyed: true)
    guard
      let boot = admitMachineSecurityBoot(
        backing: backing, port: port, protectionKeyBacking: keyBacking)
    else { return XCTFail("keyed machine evidence was refused") }

    XCTAssertEqual(boot.protectionKeyAdmission?.cpuCount, 1)
    XCTAssertEqual(boot.protectionKeyAdmission?.machineAdmitted, false)
    XCTAssertEqual(boot.protectionKeyAdmission?.machineFailed, false)
    XCTAssertTrue(keyBacking.initializedZero)
    let bootRefused = machineBootWasRefused(consume boot)
    XCTAssertFalse(bootRefused)
    backing.deinitializeControlMemory()
    keyBacking.deinitialize()
  }

  /// Activation evidence is mandatory for a keyed mechanism and unrelated
  /// state beside an alias mechanism; neither mismatch is admissible.
  func testActivationBackingMustMatchThePortMechanism() {
    do {
      let backing = MachineSecurityBootBacking()
      let port = machineBootPort(keyed: true)
      XCTAssertTrue(
        machineBootWasRefused(admitMachineSecurityBoot(backing: backing, port: port)))
      XCTAssertTrue(backing.untouched)
    }

    do {
      let backing = MachineSecurityBootBacking()
      let keyBacking = MachineProtectionKeyBacking()
      let port = machineBootPort()
      XCTAssertTrue(
        machineBootWasRefused(
          admitMachineSecurityBoot(
            backing: backing, port: port, protectionKeyBacking: keyBacking)))
      XCTAssertTrue(keyBacking.poisoned)
      XCTAssertTrue(backing.untouched)
    }
  }

  /// Activation backing is independently mutable security evidence: an
  /// overlap with protected writer state refuses before either initializer.
  func testProtectionKeyOverlapRefusesBeforeWriting() {
    let backing = MachineSecurityBootBacking()
    let keyBacking = MachineProtectionKeyBacking()
    let port = machineBootPort(keyed: true)
    let overlapping = UnsafeMutableRawBufferPointer.allocate(byteCount: 1024, alignment: 64)
    for index in overlapping.indices { overlapping[index] = 0xA5 }
    defer { overlapping.deallocate() }
    let bitmap = UnsafeMutableBufferPointer<KernelAtomicUInt64>(
      start: overlapping.baseAddress!.assumingMemoryBound(to: KernelAtomicUInt64.self), count: 1)
    let writers = UnsafeMutableBufferPointer<GatedWriter>(
      start: overlapping.baseAddress!.assumingMemoryBound(to: GatedWriter.self), count: 1)

    XCTAssertTrue(
      machineBootWasRefused(
        admitMachineSecurityBoot(
          backing: backing, port: port, writers: writers,
          protectionKeyBacking: keyBacking, protectionKeyBitmap: bitmap)))
    XCTAssertTrue(overlapping.allSatisfy { $0 == 0xA5 })
    XCTAssertTrue(keyBacking.poisoned)
    XCTAssertTrue(backing.untouched)
  }

  /// The port, hardening evidence, speculation evidence and activation proof
  /// are evidence about one processor population, not unrelated counts.
  func testMismatchedProtectedCpuPopulationRefusesBeforeWriting() {
    let backing = MachineSecurityBootBacking(cpus: 2)
    let port = machineBootPort(cpus: 2)
    XCTAssertTrue(
      machineBootWasRefused(admitMachineSecurityBoot(backing: backing, port: port)))
    XCTAssertTrue(backing.untouched)
  }

  /// Machine evidence refusal happens before either subsystem initializes
  /// pinned storage.
  func testMalformedMachineEvidenceRefusesAndWritesNothing() {
    let backing = MachineSecurityBootBacking()
    let port = machineBootPort()
    XCTAssertTrue(
      machineBootWasRefused(
        admitMachineSecurityBoot(securityByte: 0x20, backing: backing, port: port)))
    XCTAssertTrue(backing.untouched)
  }

  /// A protected-data shape failure is known before key-custody backing is
  /// initialized, so the refusal is machine-wide rather than half-built.
  func testProtectedShapeFailureRefusesBeforeKeyCustodyWrites() {
    let backing = MachineSecurityBootBacking()
    let port = machineBootPort()
    let wrongWriters = UnsafeMutableBufferPointer<GatedWriter>.allocate(capacity: 2)
    zeroMachineBackingBytes(wrongWriters)
    defer { wrongWriters.deallocate() }

    XCTAssertTrue(
      machineBootWasRefused(
        admitMachineSecurityBoot(backing: backing, port: port, writers: wrongWriters)))
    XCTAssertTrue(backing.untouched)
    XCTAssertTrue(machineBackingBytesZero(wrongWriters))
  }

  /// Every key-custody backing family is disjoint from every protected-data
  /// control family. These four representative pairs cover both sides of the
  /// cross-subsystem proof; each refusal must occur before either initializer.
  func testCrossSubsystemOverlapRefusesBeforeWriting() throws {
    for pair in 0..<4 {
      let backing = MachineSecurityBootBacking()
      let port = machineBootPort()
      let overlapping = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 64)
      for index in overlapping.indices { overlapping[index] = 0 }
      defer { overlapping.deallocate() }

      let overlappedState = overlapping.baseAddress!.assumingMemoryBound(
        to: ProtectedDataState.self)
      let overlappedImageLinks = UnsafeMutableBufferPointer<UInt32>(
        start: overlapping.baseAddress!.assumingMemoryBound(to: UInt32.self), count: 5)
      let overlappedProcessLinks = overlappedImageLinks
      let overlappedWriters = UnsafeMutableBufferPointer<GatedWriter>(
        start: overlapping.baseAddress!.assumingMemoryBound(to: GatedWriter.self), count: 1)
      let overlappedKeyring = UnsafeMutableBufferPointer<KeyringSlot>(
        start: overlapping.baseAddress!.assumingMemoryBound(to: KeyringSlot.self), count: 5)
      let overlappedReferences = UnsafeMutableBufferPointer<SpeculationSafeReferenceSlot>(
        start: overlapping.baseAddress!.assumingMemoryBound(
          to: SpeculationSafeReferenceSlot.self),
        count: 4)
      let overlappedObjects = UnsafeMutableBufferPointer<KernelKeyObjectSlot>(
        start: overlapping.baseAddress!.assumingMemoryBound(to: KernelKeyObjectSlot.self),
        count: 4)
      let overlappedOwners = UnsafeMutableBufferPointer<KernelKeyObjectBackendOwner>(
        start: overlapping.baseAddress!.assumingMemoryBound(
          to: KernelKeyObjectBackendOwner.self),
        count: 5)

      let refused: Bool
      switch pair {
      case 0:
        // Keyring slots overlap protected free-chain links.
        refused = machineBootWasRefused(
          admitMachineSecurityBoot(
            backing: backing, port: port, keyringStorage: overlappedKeyring,
            imageLinks: overlappedImageLinks))
      case 1:
        // Object-reference metadata overlaps protected lock state.
        refused = machineBootWasRefused(
          admitMachineSecurityBoot(
            backing: backing, port: port, referenceStorage: overlappedReferences,
            protectedState: overlappedState))
      case 2:
        // Object payloads overlap protected entitlement free-chain links.
        refused = machineBootWasRefused(
          admitMachineSecurityBoot(
            backing: backing, port: port, objectStorage: overlappedObjects,
            processLinks: overlappedProcessLinks))
      default:
        // Reverse-owner storage overlaps the per-CPU gated-writer array.
        refused = machineBootWasRefused(
          admitMachineSecurityBoot(
            backing: backing, port: port, ownerStorage: overlappedOwners,
            writers: overlappedWriters))
      }
      XCTAssertTrue(refused, "overlapping pair \(pair) was admitted")
      XCTAssertTrue(overlapping.allSatisfy { $0 == 0 }, "pair \(pair) wrote overlap memory")
      XCTAssertTrue(backing.untouched, "pair \(pair) wrote disjoint backing memory")
    }
  }

  /// A boot carrying the train's canonical revocation member installs it in
  /// protected storage inside the same boundary that admits the machine:
  /// the composition answers the member's train and lock-free readers
  /// binary-search the protected bytes immediately after construction.
  func testBootRevocationsInstallInsideTheMachineBoundary() throws {
    let backing = MachineSecurityBootBacking()
    let port = machineBootPort(revocationPages: 1)
    let wire = try XCTUnwrap(machineBootRevocationWire(week: 1, buildCount: 3, serialValues: [3, 9]))
    // Move-only construction inside the gated write context assigns through
    // a capture rather than returning the composition through the closure.
    var boot: KernelSecurityMachineBoot<ModelPort>? = nil
    wire.withUnsafeBytes { bytes in
      port.run(cpu: 0) {
        boot = admitMachineSecurityBoot(
          backing: backing, port: port, revocationPages: 1, bootRevocations: bytes)
      }
    }
    guard let boot else { return XCTFail("machine carrying revocation evidence was refused") }

    XCTAssertEqual(
      boot.bootRevocationTrain, TarwinTrainVersion(year: 26, month: 1, week: 1))
    XCTAssertEqual(
      boot.protectedData.installedRevocationTrain, TarwinTrainVersion(year: 26, month: 1, week: 1))
    machineBootBuildIdentifier(2).withUnsafeBytes { identifier in
      XCTAssertTrue(boot.protectedData.revocationBuildIdentifierRevoked(identifier))
    }
    machineBootBuildIdentifier(4).withUnsafeBytes { identifier in
      XCTAssertFalse(boot.protectedData.revocationBuildIdentifierRevoked(identifier))
    }
    XCTAssertEqual(port.refusedStores, 0)
    let bootRefused = machineBootWasRefused(consume boot)
    XCTAssertFalse(bootRefused)
    backing.deinitializeControlMemory()
  }

  /// A boot without revocation evidence behaves exactly as before: no train
  /// is installed, and the member region remains empty protected storage.
  func testBootWithoutRevocationsInstallsNoMember() throws {
    let backing = MachineSecurityBootBacking()
    let port = machineBootPort(revocationPages: 1)
    guard
      let boot = admitMachineSecurityBoot(backing: backing, port: port, revocationPages: 1)
    else { return XCTFail("machine without revocation evidence was refused") }

    XCTAssertNil(boot.bootRevocationTrain)
    XCTAssertNil(boot.protectedData.installedRevocationTrain)
    let bootRefused = machineBootWasRefused(consume boot)
    XCTAssertFalse(bootRefused)
    backing.deinitializeControlMemory()
  }

  /// Revocation input whose shape, capacity or storage is invalid is a boot
  /// refusal before any subsystem initializes pinned memory.
  func testInvalidBootRevocationsRefuseBeforeWriting() throws {
    // A member without revocation storage reserved for it.
    do {
      let backing = MachineSecurityBootBacking()
      let port = machineBootPort()
      let wire = try XCTUnwrap(machineBootRevocationWire(week: 1, buildCount: 1, serialValues: []))
      let refused = wire.withUnsafeBytes { bytes in
        machineBootWasRefused(
          admitMachineSecurityBoot(backing: backing, port: port, bootRevocations: bytes))
      }
      XCTAssertTrue(refused)
      XCTAssertTrue(backing.untouched)
    }

    // A malformed member, however large the reserved storage.
    do {
      let backing = MachineSecurityBootBacking()
      let port = machineBootPort(revocationPages: 1)
      var wire = try XCTUnwrap(machineBootRevocationWire(week: 1, buildCount: 1, serialValues: []))
      wire[0] = 0xFF
      let refused = wire.withUnsafeBytes { bytes in
        machineBootWasRefused(
          admitMachineSecurityBoot(
            backing: backing, port: port, revocationPages: 1, bootRevocations: bytes))
      }
      XCTAssertTrue(refused)
      XCTAssertTrue(backing.untouched)
    }

    // A canonical member larger than the reserved protected capacity:
    // one 512-word page holds 4,088 member bytes after the validity word.
    do {
      let backing = MachineSecurityBootBacking()
      let port = machineBootPort(revocationPages: 1)
      let wire = try XCTUnwrap(machineBootRevocationWire(week: 1, buildCount: 128, serialValues: []))
      XCTAssertGreaterThan(wire.count, 512 * 8 - 8)
      let refused = wire.withUnsafeBytes { bytes in
        machineBootWasRefused(
          admitMachineSecurityBoot(
            backing: backing, port: port, revocationPages: 1, bootRevocations: bytes))
      }
      XCTAssertTrue(refused)
      XCTAssertTrue(backing.untouched)
    }
  }

  /// Revocation input overlapping the protected run or any pinned mutable
  /// backing is refused before the first initialization write: the copy
  /// must install exactly the bytes canonical validation read.
  func testOverlappingBootRevocationsRefuseBeforeWriting() throws {
    // Input inside the protected run itself.
    do {
      let backing = MachineSecurityBootBacking()
      let port = machineBootPort(revocationPages: 1)
      let wire = try XCTUnwrap(machineBootRevocationWire(week: 1, buildCount: 1, serialValues: []))
      let protectedRun = try XCTUnwrap(port.protectedRunBytes)
      XCTAssertLessThan(wire.count, protectedRun.count)
      let overlapping = UnsafeRawBufferPointer(
        start: protectedRun.baseAddress, count: wire.count)
      // The bytes are not a canonical member either; copy one in so the
      // overlap proof, not the shape proof, is what can refuse.
      wire.withUnsafeBytes { bytes in
        let mutable = UnsafeMutableRawBufferPointer(
          start: UnsafeMutableRawPointer(mutating: protectedRun.baseAddress), count: wire.count)
        mutable.copyMemory(from: bytes)
      }
      let refused = machineBootWasRefused(
        admitMachineSecurityBoot(
          backing: backing, port: port, revocationPages: 1, bootRevocations: overlapping))
      XCTAssertTrue(refused)
      XCTAssertTrue(backing.untouched)
      // Zero the run copy back out of the protected pages for the port's
      // own deinitialization symmetry.
      let mutable = UnsafeMutableRawBufferPointer(
        start: UnsafeMutableRawPointer(mutating: protectedRun.baseAddress), count: wire.count)
      for index in mutable.indices { mutable[index] = 0 }
    }

    // Input overlapping key-custody backing: construction would overwrite
    // the bytes between validation and the protected copy.
    do {
      let backing = MachineSecurityBootBacking()
      let port = machineBootPort(revocationPages: 1)
      let wire = try XCTUnwrap(machineBootRevocationWire(week: 1, buildCount: 1, serialValues: []))
      let keyringBytes = UnsafeMutableRawBufferPointer(backing.keyringStorage)
      XCTAssertLessThan(wire.count, keyringBytes.count)
      wire.withUnsafeBytes { bytes in
        keyringBytes.copyMemory(from: bytes)
      }
      let overlapping = UnsafeRawBufferPointer(start: keyringBytes.baseAddress, count: wire.count)
      let refused = machineBootWasRefused(
        admitMachineSecurityBoot(
          backing: backing, port: port, revocationPages: 1, bootRevocations: overlapping))
      XCTAssertTrue(refused)
      // No constructor ran, so the only bytes in the keyring backing are
      // the test's own copy; clearing them restores the untouched proof.
      for index in keyringBytes.indices { keyringBytes[index] = 0 }
      XCTAssertTrue(backing.untouched)
    }
  }

  /// Boot-carried resources are recorded and the directory sealed inside
  /// the same machine boundary: the admitted composition answers the exact
  /// recorded triples and no other creation is possible afterwards.
  func testBootResourcesInstallInsideTheMachineBoundary() throws {
    let backing = MachineSecurityBootBacking()
    let port = machineBootPort()
    let triples = [
      ProtectedBootResource(kind: 1, object: 7, rights: 0x3),
      ProtectedBootResource(kind: 2, object: 9, rights: 0xff),
    ]
    // The recording pass stores through the boot processor's gated writer.
    var boot: KernelSecurityMachineBoot<ModelPort>? = nil
    triples.withUnsafeBufferPointer { buffer in
      port.run(cpu: 0) {
        boot = admitMachineSecurityBoot(backing: backing, port: port, bootResources: buffer)
      }
    }
    guard let boot else { return XCTFail("machine carrying boot resources was refused") }

    XCTAssertEqual(boot.bootResourceCount, 2)
    XCTAssertTrue(boot.protectedData.resourcesSealed)
    XCTAssertEqual(boot.protectedData.resourceObject(kind: 1), 7)
    XCTAssertEqual(boot.protectedData.resourceObject(kind: 2), 9)
    XCTAssertEqual(boot.protectedData.resourceObject(kind: 3), 0)
    XCTAssertEqual(boot.protectedData.resourceRights(kind: 1, object: 7), 0x3)
    XCTAssertTrue(boot.protectedData.resourcePermits(
      kind: 1, object: 7, handleRights: 0x3, required: 0x2))
    XCTAssertFalse(boot.protectedData.resourcePermits(
      kind: 1, object: 7, handleRights: 0x3, required: 0x4))
    XCTAssertEqual(port.refusedStores, 0)
    let bootRefused = machineBootWasRefused(consume boot)
    XCTAssertFalse(bootRefused)
    backing.deinitializeControlMemory()
  }

  /// A boot that carries no resources records none and seals nothing: the
  /// directory remains exactly as construction left it rather than being
  /// sealed empty by an operation the machine never named.
  func testBootWithoutResourcesAdmitsNoResources() throws {
    let backing = MachineSecurityBootBacking()
    let port = machineBootPort()
    guard let boot = admitMachineSecurityBoot(backing: backing, port: port) else {
      return XCTFail("complete machine evidence was refused")
    }

    XCTAssertNil(boot.bootResourceCount)
    XCTAssertFalse(boot.protectedData.resourcesSealed)
    let bootRefused = machineBootWasRefused(consume boot)
    XCTAssertFalse(bootRefused)
    backing.deinitializeControlMemory()
  }

  /// Resource input violating the recording policy — an undefined kind, a
  /// zero object, rights outside the directory maximum, a duplicate or more
  /// triples than the train defines kinds — is one boot refusal before the
  /// first initialization write, with every backing byte still the caller's.
  func testInvalidBootResourcesRefuseBeforeWriting() {
    func refuseBeforeWriting(
      _ triples: [ProtectedBootResource], file: StaticString = #filePath, line: UInt = #line
    ) {
      let backing = MachineSecurityBootBacking()
      let port = machineBootPort()
      let refused = triples.withUnsafeBufferPointer { buffer in
        machineBootWasRefused(
          admitMachineSecurityBoot(backing: backing, port: port, bootResources: buffer))
      }
      XCTAssertTrue(refused, file: file, line: line)
      XCTAssertTrue(backing.untouched, file: file, line: line)
    }

    refuseBeforeWriting([ProtectedBootResource(kind: 4, object: 7, rights: 0x3)])
    refuseBeforeWriting([ProtectedBootResource(kind: 1, object: 0, rights: 0x3)])
    refuseBeforeWriting([ProtectedBootResource(kind: 1, object: 7, rights: 0x100)])
    refuseBeforeWriting([
      ProtectedBootResource(kind: 1, object: 7, rights: 0x3),
      ProtectedBootResource(kind: 1, object: 9, rights: 0x3),
    ])
    refuseBeforeWriting([
      ProtectedBootResource(kind: 1, object: 7, rights: 0x3),
      ProtectedBootResource(kind: 2, object: 7, rights: 0x3),
    ])
    refuseBeforeWriting([
      ProtectedBootResource(kind: 0, object: 1, rights: 0x1),
      ProtectedBootResource(kind: 1, object: 2, rights: 0x1),
      ProtectedBootResource(kind: 2, object: 3, rights: 0x1),
      ProtectedBootResource(kind: 3, object: 4, rights: 0x1),
      ProtectedBootResource(kind: 0, object: 5, rights: 0x1),
    ])
  }

  /// Resource input overlapping the protected run or any pinned mutable
  /// backing is refused before the first initialization write: the
  /// recording pass must copy exactly the triples the policy proof read.
  func testOverlappingBootResourcesRefuseBeforeWriting() throws {
    // Input inside the protected run itself.
    do {
      let backing = MachineSecurityBootBacking()
      let port = machineBootPort()
      let triples = [ProtectedBootResource(kind: 1, object: 7, rights: 0x3)]
      let protectedRun = try XCTUnwrap(port.protectedRunBytes)
      let byteCount = MemoryLayout<ProtectedBootResource>.stride
      XCTAssertLessThan(byteCount, protectedRun.count)
      // Copy a valid triple in so the overlap proof, not the policy proof,
      // is what can refuse.
      triples.withUnsafeBufferPointer { buffer in
        let mutable = UnsafeMutableRawBufferPointer(
          start: UnsafeMutableRawPointer(mutating: protectedRun.baseAddress), count: byteCount)
        mutable.copyMemory(
          from: UnsafeRawBufferPointer(
            start: UnsafeRawPointer(buffer.baseAddress), count: byteCount))
      }
      let overlapping = UnsafeBufferPointer<ProtectedBootResource>(
        start: protectedRun.baseAddress!.assumingMemoryBound(to: ProtectedBootResource.self),
        count: 1)
      let refused = machineBootWasRefused(
        admitMachineSecurityBoot(backing: backing, port: port, bootResources: overlapping))
      XCTAssertTrue(refused)
      XCTAssertTrue(backing.untouched)
      let mutable = UnsafeMutableRawBufferPointer(
        start: UnsafeMutableRawPointer(mutating: protectedRun.baseAddress), count: byteCount)
      for index in mutable.indices { mutable[index] = 0 }
    }

    // Input overlapping key-custody backing: construction would overwrite
    // the triples between the policy proof and the recording pass.
    do {
      let backing = MachineSecurityBootBacking()
      let port = machineBootPort()
      let triples = [ProtectedBootResource(kind: 1, object: 7, rights: 0x3)]
      let keyringBytes = UnsafeMutableRawBufferPointer(backing.keyringStorage)
      let byteCount = MemoryLayout<ProtectedBootResource>.stride
      XCTAssertLessThan(byteCount, keyringBytes.count)
      triples.withUnsafeBufferPointer { buffer in
        keyringBytes.copyMemory(
          from: UnsafeRawBufferPointer(
            start: UnsafeRawPointer(buffer.baseAddress), count: byteCount))
      }
      let overlapping = UnsafeBufferPointer<ProtectedBootResource>(
        start: keyringBytes.baseAddress!.assumingMemoryBound(to: ProtectedBootResource.self),
        count: 1)
      let refused = machineBootWasRefused(
        admitMachineSecurityBoot(backing: backing, port: port, bootResources: overlapping))
      XCTAssertTrue(refused)
      // No constructor ran, so the only bytes in the keyring backing are
      // the test's own copy; clearing them restores the untouched proof.
      for index in keyringBytes.indices { keyringBytes[index] = 0 }
      XCTAssertTrue(backing.untouched)
    }
  }

  /// Boot-carried trust roots are enrolled inside the machine boundary and
  /// authenticate only their exact protected certificate bytes immediately
  /// after construction.
  func testBootTrustRootsEnrollInsideTheMachineBoundary() throws {
    let backing = MachineSecurityBootBacking()
    let port = machineBootPort(trustRoots: 2)
    var releaseRoot = [UInt8](repeating: 0, count: 96)
    var platformRoot = [UInt8](repeating: 0, count: 128)
    for index in releaseRoot.indices { releaseRoot[index] = UInt8(truncatingIfNeeded: index * 17 + 3) }
    for index in platformRoot.indices { platformRoot[index] = UInt8(truncatingIfNeeded: index * 29 + 5) }

    var boot: KernelSecurityMachineBoot<ModelPort>? = nil
    releaseRoot.withUnsafeBytes { releaseBytes in
      platformRoot.withUnsafeBytes { platformBytes in
        let roots = [
          ProtectedBootTrustRoot(certificate: releaseBytes, role: .release),
          ProtectedBootTrustRoot(certificate: platformBytes, role: .enrolledPlatform),
        ]
        roots.withUnsafeBufferPointer { rootBuffer in
          port.run(cpu: 0) {
            boot = admitMachineSecurityBoot(
              backing: backing, port: port, trustRoots: 2, bootTrustRoots: rootBuffer)
          }
        }
      }
    }
    guard let boot else { return XCTFail("machine carrying trust roots was refused") }

    XCTAssertEqual(boot.bootTrustRootCount, 2)
    releaseRoot.withUnsafeBytes { bytes in
      XCTAssertEqual(boot.protectedData.trustRootClass(ofRoot: bytes), .release)
    }
    platformRoot.withUnsafeBytes { bytes in
      XCTAssertEqual(boot.protectedData.trustRootClass(ofRoot: bytes), .enrolledPlatform)
    }
    var changed = releaseRoot
    changed[95] ^= 1
    changed.withUnsafeBytes { bytes in
      XCTAssertNil(boot.protectedData.trustRootClass(ofRoot: bytes))
    }
    XCTAssertEqual(port.refusedStores, 0)
    let bootRefused = machineBootWasRefused(consume boot)
    XCTAssertFalse(bootRefused)
    backing.deinitializeControlMemory()
  }

  /// An explicitly empty boot trust population is exact input too: no root
  /// needs storage, and the boundary records that it carried zero roots.
  func testEmptyBootTrustPopulationNeedsNoStorage() throws {
    let backing = MachineSecurityBootBacking()
    let port = machineBootPort()
    let roots = [ProtectedBootTrustRoot]()
    var boot: KernelSecurityMachineBoot<ModelPort>? = nil
    roots.withUnsafeBufferPointer { buffer in
      boot = admitMachineSecurityBoot(backing: backing, port: port, bootTrustRoots: buffer)
    }
    guard let boot else { return XCTFail("empty boot trust population was refused") }

    XCTAssertEqual(boot.bootTrustRootCount, 0)
    XCTAssertEqual(boot.protectedData.trustRootCapacity, 0)
    let bootRefused = machineBootWasRefused(consume boot)
    XCTAssertFalse(bootRefused)
    backing.deinitializeControlMemory()
  }

  /// Malformed, duplicate or over-capacity boot trust input is refused
  /// before custody or protected-data control memory is initialized.
  func testInvalidBootTrustRootsRefuseBeforeWriting() throws {
    func refuseBeforeWriting(
      capacity: Int, certificates: [[UInt8]], file: StaticString = #filePath, line: UInt = #line
    ) {
      let backing = MachineSecurityBootBacking()
      let port = machineBootPort(trustRoots: capacity)
      let byteCount = max(1, certificates.reduce(0) { $0 + $1.count })
      let certificateStorage = UnsafeMutableRawBufferPointer.allocate(
        byteCount: byteCount, alignment: 8)
      defer { certificateStorage.deallocate() }
      var offset = 0
      var roots: [ProtectedBootTrustRoot] = []
      for certificate in certificates {
        if !certificate.isEmpty {
          certificate.withUnsafeBytes { source in
            UnsafeMutableRawBufferPointer(
              start: certificateStorage.baseAddress?.advanced(by: offset),
              count: certificate.count
            ).copyMemory(from: source)
          }
        }
        roots.append(
          ProtectedBootTrustRoot(
            certificate: UnsafeRawBufferPointer(
              start: certificateStorage.baseAddress?.advanced(by: offset),
              count: certificate.count),
            role: .release))
        offset += certificate.count
      }
      let refused = roots.withUnsafeBufferPointer { buffer in
        machineBootWasRefused(
          admitMachineSecurityBoot(
            backing: backing, port: port, trustRoots: capacity, bootTrustRoots: buffer))
      }
      XCTAssertTrue(refused, file: file, line: line)
      XCTAssertTrue(backing.untouched, file: file, line: line)
    }

    // Capacity zero cannot carry a root, and capacity one cannot carry two.
    refuseBeforeWriting(capacity: 0, certificates: [[1, 2, 3]])
    refuseBeforeWriting(capacity: 1, certificates: [[1, 2, 3], [4, 5, 6]])
    // Empty, oversized and duplicate exact bytes are input-shape failures.
    refuseBeforeWriting(capacity: 1, certificates: [[]])
    refuseBeforeWriting(
      capacity: 1,
      certificates: [[UInt8](
        repeating: 1, count: ProtectedTrustRootLayout.maximumCertificateByteCount + 1)])
    refuseBeforeWriting(capacity: 2, certificates: [[9, 8, 7], [9, 8, 7]])
  }

  /// A boot root certificate overlapping memory construction rewrites is
  /// refused before writing, so enrollment cannot copy bytes the pure proof
  /// never saw.
  func testOverlappingBootTrustRootsRefuseBeforeWriting() throws {
    // Certificate bytes inside the protected run itself.
    do {
      let backing = MachineSecurityBootBacking()
      let port = machineBootPort(trustRoots: 1)
      let protectedRun = try XCTUnwrap(port.protectedRunBytes)
      let certificate = UnsafeRawBufferPointer(start: protectedRun.baseAddress, count: 16)
      let roots = [ProtectedBootTrustRoot(certificate: certificate, role: .release)]
      let refused = roots.withUnsafeBufferPointer { buffer in
        machineBootWasRefused(
          admitMachineSecurityBoot(
            backing: backing, port: port, trustRoots: 1, bootTrustRoots: buffer))
      }
      XCTAssertTrue(refused)
      XCTAssertTrue(backing.untouched)
    }

    // Certificate bytes inside key-custody backing, which construction
    // initializes before the enrollment pass would read them.
    do {
      let backing = MachineSecurityBootBacking()
      let port = machineBootPort(trustRoots: 1)
      let keyringBytes = UnsafeMutableRawBufferPointer(backing.keyringStorage)
      keyringBytes[0] = 1
      let certificate = UnsafeRawBufferPointer(start: keyringBytes.baseAddress, count: 16)
      let roots = [ProtectedBootTrustRoot(certificate: certificate, role: .release)]
      let refused = roots.withUnsafeBufferPointer { buffer in
        machineBootWasRefused(
          admitMachineSecurityBoot(
            backing: backing, port: port, trustRoots: 1, bootTrustRoots: buffer))
      }
      XCTAssertTrue(refused)
      keyringBytes[0] = 0
      XCTAssertTrue(backing.untouched)
    }
  }
}
