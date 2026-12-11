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
  protectionKeyControl: UnsafeMutablePointer<KernelAtomicUInt64>? = nil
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
        protectionKeyBitmap: activationBitmap,
        protectionKeyControl: activationControl)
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
  images: Int = 4, processes: Int = 4, cpus: Int = 1, keyed: Bool = false
) -> ModelPort {
  let layout = ProtectedDataLayout(
    imageCapacity: images, processCapacity: processes, pageWordCount: 512)!
  return ModelPort(
    cpuCount: cpus, pageWordCount: 512, pageCount: layout.wordCount / 512,
    requiresProtectionKeyAdmission: keyed)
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
}
