import KCore
import TarwinSecurity

// Machine-wide boot composition of kernel security evidence and protected
// data (Tarwin.md sections 25.1, 25.2 and 25.7). `KernelSecurityBoot` owns
// the boot-chain, randomization, hardening, speculation and key-custody
// admission order; `KernelProtectedData` owns protected records and their
// gated writer. This type joins the pinned memory of the two machines before
// either one initializes it: custody backing and protected-data control
// backing are independently mutable security evidence, so an overlap is not
// a caller mistake to tolerate but a boot refusal.

@inline(__always)
private func machineBootBuffersDisjoint<Element: ~Copyable, Other: ~Copyable>(
  _ first: UnsafeMutableBufferPointer<Element>,
  _ second: UnsafeMutableBufferPointer<Other>
) -> Bool {
  let firstBytes = UnsafeMutableRawBufferPointer(first)
  let secondBytes = UnsafeMutableRawBufferPointer(second)
  return memoryRegionsDisjoint(
    UnsafeRawPointer(firstBytes.baseAddress), firstBytes.count,
    UnsafeRawPointer(secondBytes.baseAddress), secondBytes.count)
}

@inline(__always)
private func machineBootStateDisjoint<Element: ~Copyable>(
  _ state: UnsafeMutablePointer<ProtectedDataState>,
  _ buffer: UnsafeMutableBufferPointer<Element>
) -> Bool {
  let bytes = UnsafeMutableRawBufferPointer(buffer)
  return memoryRegionsDisjoint(
    UnsafeRawPointer(state), MemoryLayout<ProtectedDataState>.stride,
    UnsafeRawPointer(bytes.baseAddress), bytes.count)
}

@inline(__always)
private func machineBootControlWordDisjoint<Element: ~Copyable>(
  _ control: UnsafeMutablePointer<KernelAtomicUInt64>,
  _ buffer: UnsafeMutableBufferPointer<Element>
) -> Bool {
  let bytes = UnsafeMutableRawBufferPointer(buffer)
  return memoryRegionsDisjoint(
    UnsafeRawPointer(control), MemoryLayout<KernelAtomicUInt64>.stride,
    UnsafeRawPointer(bytes.baseAddress), bytes.count)
}

@inline(__always)
private func machineBootActivationDisjoint<Element: ~Copyable>(
  bitmap: UnsafeMutableBufferPointer<KernelAtomicUInt64>,
  control: UnsafeMutablePointer<KernelAtomicUInt64>,
  from backing: UnsafeMutableBufferPointer<Element>
) -> Bool {
  machineBootBuffersDisjoint(bitmap, backing) && machineBootControlWordDisjoint(control, backing)
}

@inline(__always)
private func machineBootActivationDisjointFromProtectedControl(
  bitmap: UnsafeMutableBufferPointer<KernelAtomicUInt64>,
  control: UnsafeMutablePointer<KernelAtomicUInt64>,
  state: UnsafeMutablePointer<ProtectedDataState>,
  imageLinks: UnsafeMutableBufferPointer<UInt32>,
  processLinks: UnsafeMutableBufferPointer<UInt32>,
  writers: UnsafeMutableBufferPointer<GatedWriter>
) -> Bool {
  machineBootStateDisjoint(state, bitmap)
    && machineBootBuffersDisjoint(bitmap, imageLinks)
    && machineBootBuffersDisjoint(bitmap, processLinks)
    && machineBootBuffersDisjoint(bitmap, writers)
    && machineBootControlWordDisjoint(control, imageLinks)
    && machineBootControlWordDisjoint(control, processLinks)
    && machineBootControlWordDisjoint(control, writers)
    && memoryRegionsDisjoint(
      UnsafeRawPointer(control), MemoryLayout<KernelAtomicUInt64>.stride,
      UnsafeRawPointer(state), MemoryLayout<ProtectedDataState>.stride)
}

@inline(__always)
private func machineBootActivationDisjoint(
  bitmap: UnsafeMutableBufferPointer<KernelAtomicUInt64>,
  control: UnsafeMutablePointer<KernelAtomicUInt64>,
  keyringStorage: UnsafeMutableBufferPointer<KeyringSlot>,
  keyObjectReferenceStorage: UnsafeMutableBufferPointer<SpeculationSafeReferenceSlot>,
  keyObjectStorage: UnsafeMutableBufferPointer<KernelKeyObjectSlot>,
  keyObjectBackendOwnerStorage: UnsafeMutableBufferPointer<KernelKeyObjectBackendOwner>,
  protectedState: UnsafeMutablePointer<ProtectedDataState>,
  imageLinks: UnsafeMutableBufferPointer<UInt32>,
  processLinks: UnsafeMutableBufferPointer<UInt32>,
  writers: UnsafeMutableBufferPointer<GatedWriter>
) -> Bool {
  machineBootActivationDisjoint(bitmap: bitmap, control: control, from: keyringStorage)
    && machineBootActivationDisjoint(
      bitmap: bitmap, control: control, from: keyObjectReferenceStorage)
    && machineBootActivationDisjoint(bitmap: bitmap, control: control, from: keyObjectStorage)
    && machineBootActivationDisjoint(
      bitmap: bitmap, control: control, from: keyObjectBackendOwnerStorage)
    && machineBootActivationDisjointFromProtectedControl(
      bitmap: bitmap, control: control, state: protectedState,
      imageLinks: imageLinks, processLinks: processLinks, writers: writers)
}

@inline(__always)
private func machineBootKeyBackingDisjoint<Element: ~Copyable>(
  _ backing: UnsafeMutableBufferPointer<Element>,
  state: UnsafeMutablePointer<ProtectedDataState>,
  imageLinks: UnsafeMutableBufferPointer<UInt32>,
  processLinks: UnsafeMutableBufferPointer<UInt32>,
  writers: UnsafeMutableBufferPointer<GatedWriter>
) -> Bool {
  machineBootStateDisjoint(state, backing)
    && machineBootBuffersDisjoint(backing, imageLinks)
    && machineBootBuffersDisjoint(backing, processLinks)
    && machineBootBuffersDisjoint(backing, writers)
}

@inline(__always)
private func machineBootPinnedMemoryDisjoint(
  keyringStorage: UnsafeMutableBufferPointer<KeyringSlot>,
  keyObjectReferenceStorage: UnsafeMutableBufferPointer<SpeculationSafeReferenceSlot>,
  keyObjectStorage: UnsafeMutableBufferPointer<KernelKeyObjectSlot>,
  keyObjectBackendOwnerStorage: UnsafeMutableBufferPointer<KernelKeyObjectBackendOwner>,
  protectedState: UnsafeMutablePointer<ProtectedDataState>,
  imageLinks: UnsafeMutableBufferPointer<UInt32>,
  processLinks: UnsafeMutableBufferPointer<UInt32>,
  writers: UnsafeMutableBufferPointer<GatedWriter>
) -> Bool {
  machineBootKeyBackingDisjoint(
    keyringStorage, state: protectedState, imageLinks: imageLinks,
    processLinks: processLinks, writers: writers)
    && machineBootKeyBackingDisjoint(
      keyObjectReferenceStorage, state: protectedState, imageLinks: imageLinks,
      processLinks: processLinks, writers: writers)
    && machineBootKeyBackingDisjoint(
      keyObjectStorage, state: protectedState, imageLinks: imageLinks,
      processLinks: processLinks, writers: writers)
    && machineBootKeyBackingDisjoint(
      keyObjectBackendOwnerStorage, state: protectedState, imageLinks: imageLinks,
      processLinks: processLinks, writers: writers)
}

/// The admitted security state of one machine whose protected data is part
/// of the same boot boundary as its CPU evidence and key custody.
///
/// A value exists only after every storage shape has been proved and every
/// pinned backing array of the security machines has been proved disjoint.
/// Validation is deliberately completed before any subsystem's first
/// initialization write. Consequently a malformed security byte, incomplete
/// CPU evidence, a processor-population mismatch, bad key-custody backing,
/// bad protected-data backing, bad activation backing or any cross-subsystem
/// overlap is one boot refusal with all of that memory still the caller's;
/// there is no partially admitted machine whose key custody exists while
/// protected-data or activation construction failed, or vice versa.
///
/// The port remains the proof owner for the protected pages themselves and
/// for its architecture-specific mechanism backing. This composition joins
/// ordinary pinned kernel memory: keyring slots, object metadata and reverse
/// ownership on one side, and the protected-data lock state, free chains,
/// per-CPU writer objects and optional protection-key activation evidence on
/// the other. Those regions are mutable through unrelated indexed operations
/// after boot, so aliasing any pair could let a valid key, protected-record
/// or activation operation overwrite evidence used by another machine.
public struct KernelSecurityMachineBoot<Port: ProtectedMemoryPort>: ~Copyable {
  /// Boot-chain, CPU, speculation and fixed key-custody admission.
  public var admission: KernelSecurityBoot
  /// The machine's protected records over `port`.
  public let protectedData: KernelProtectedData<Port>
  /// Exact-once activation evidence for a machine using a protection-key
  /// protected-data port. Nil for a machine whose port is the per-CPU alias
  /// mechanism and therefore has no key activation to admit.
  public let protectionKeyAdmission: ProtectionKeyAdmission?

  /// Admit the machine and construct its protected data as one boundary, or
  /// return nil with none of the supplied pinned backing initialized.
  ///
  /// Evidence evaluation itself remains `KernelSecurityBoot`'s exact order:
  /// security byte, randomization, hardening and speculation. The pure
  /// population, shape and cross-memory proofs run before that construction
  /// so a refusal caused by mixed evidence or overlapping backing cannot
  /// leave key custody initialized. `protectionKeyBitmap` and
  /// `protectionKeyControl` must either both be present, for a machine using
  /// a protection-key port, or both be absent, for an alias-port machine.
  /// `revocationPageCount` reserves whole protected pages for the machine's
  /// canonical train revocation member before translation-table pages.
  /// After every proof has passed, the failable subsystem constructors
  /// repeat their own admissions and then initialize their own memory. Boot
  /// execution is the single-threaded owner of this pinned memory, so no
  /// other writer can invalidate those proofs between validation and
  /// construction.
  public init?(
    securityByte: UInt8,
    architecture: CpuArchitecture,
    randomization: KernelRandomizationSurfaces,
    hardeningCpus: UnsafeBufferPointer<CpuHardeningState>,
    speculationCpus: UnsafeBufferPointer<CpuSpeculationState>,
    table: borrowing CpuMitigationTable,
    runningTrain: UInt32,
    keyringStorage: UnsafeMutableBufferPointer<KeyringSlot>,
    keyObjectReferenceStorage: UnsafeMutableBufferPointer<SpeculationSafeReferenceSlot>,
    keyObjectStorage: UnsafeMutableBufferPointer<KernelKeyObjectSlot>,
    keyObjectBackendOwnerStorage: UnsafeMutableBufferPointer<KernelKeyObjectBackendOwner>,
    port: Port,
    protectedResources directoryLayout: ResourceRightsDirectoryLayout,
    protectedState: UnsafeMutablePointer<ProtectedDataState>,
    imageLinks: UnsafeMutableBufferPointer<UInt32>,
    processLinks: UnsafeMutableBufferPointer<UInt32>,
    writers: UnsafeMutableBufferPointer<GatedWriter>,
    pageTablePageCount: Int = 0,
    revocationPageCount: Int = 0,
    protectionKeyBitmap: UnsafeMutableBufferPointer<KernelAtomicUInt64>? = nil,
    protectionKeyControl: UnsafeMutablePointer<KernelAtomicUInt64>? = nil
  ) {
    // The evidence arrays, protected writer array and activation proof must
    // all describe the same processor population. Admitting hardening or
    // speculation for one count while protected data belongs to another
    // would be the mixed-machine state section 25.1 forbids.
    guard port.cpuCount == hardeningCpus.count,
      hardeningCpus.count == speculationCpus.count
    else { return nil }

    var activationBitmap: UnsafeMutableBufferPointer<KernelAtomicUInt64>? = nil
    var activationControl: UnsafeMutablePointer<KernelAtomicUInt64>? = nil
    switch (protectionKeyBitmap, protectionKeyControl) {
    case (.none, .none):
      // An alias port has no activation evidence; a keyed port cannot be
      // admitted without it.
      guard !port.requiresProtectionKeyAdmission else { return nil }
    case (.some(let bitmap), .some(let control)):
      // Activation evidence belongs only to the port mechanism that needs
      // it; extra machine-wide key state beside an alias port would be
      // unrelated security evidence rather than a redundant proof.
      guard port.requiresProtectionKeyAdmission,
        ProtectionKeyAdmission.storageShapeValid(
          cpuCount: port.cpuCount, bitmap: bitmap, control: control),
        machineBootActivationDisjoint(
          bitmap: bitmap, control: control,
          keyringStorage: keyringStorage,
          keyObjectReferenceStorage: keyObjectReferenceStorage,
          keyObjectStorage: keyObjectStorage,
          keyObjectBackendOwnerStorage: keyObjectBackendOwnerStorage,
          protectedState: protectedState,
          imageLinks: imageLinks,
          processLinks: processLinks,
          writers: writers)
      else { return nil }
      activationBitmap = bitmap
      activationControl = control
    default:
      return nil
    }

    guard
      KernelProtectedData<Port>.storageShapeValid(
        port: port, resources: directoryLayout, state: protectedState,
        imageLinks: imageLinks, processLinks: processLinks, writers: writers,
        pageTablePageCount: pageTablePageCount, revocationPageCount: revocationPageCount),
      machineBootPinnedMemoryDisjoint(
        keyringStorage: keyringStorage,
        keyObjectReferenceStorage: keyObjectReferenceStorage,
        keyObjectStorage: keyObjectStorage,
        keyObjectBackendOwnerStorage: keyObjectBackendOwnerStorage,
        protectedState: protectedState,
        imageLinks: imageLinks,
        processLinks: processLinks,
        writers: writers)
    else { return nil }

    guard
      let admission = KernelSecurityBoot(
        securityByte: securityByte,
        architecture: architecture,
        randomization: randomization,
        hardeningCpus: hardeningCpus,
        speculationCpus: speculationCpus,
        table: table,
        runningTrain: runningTrain,
        keyringStorage: keyringStorage,
        keyObjectReferenceStorage: keyObjectReferenceStorage,
        keyObjectStorage: keyObjectStorage,
        keyObjectBackendOwnerStorage: keyObjectBackendOwnerStorage),
      let protectedData = KernelProtectedData(
        port: port,
        resources: directoryLayout,
        state: protectedState,
        imageLinks: imageLinks,
        processLinks: processLinks,
        writers: writers,
        pageTablePageCount: pageTablePageCount,
        revocationPageCount: revocationPageCount)
    else { return nil }

    var keyAdmission: ProtectionKeyAdmission? = nil
    if let bitmap = activationBitmap, let control = activationControl {
      guard
        let activation = ProtectionKeyAdmission(
          cpuCount: port.cpuCount, bitmap: bitmap, control: control)
      else { return nil }
      keyAdmission = activation
    }

    self.admission = admission
    self.protectedData = protectedData
    protectionKeyAdmission = keyAdmission
  }
}
