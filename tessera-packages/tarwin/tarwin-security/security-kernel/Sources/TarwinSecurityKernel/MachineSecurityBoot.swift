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
private func machineBootInputDisjoint<Element: ~Copyable>(
  _ backing: UnsafeMutableBufferPointer<Element>, from input: UnsafeRawBufferPointer
) -> Bool {
  let raw = UnsafeMutableRawBufferPointer(backing)
  return memoryRegionsDisjoint(
    UnsafeRawPointer(raw.baseAddress), raw.count, input.baseAddress, input.count)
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

@inline(__always)
private func machineBootInputMemoryDisjoint(
  inputBase: UnsafeRawPointer?, inputCount: Int,
  protectedRun: UnsafeRawBufferPointer,
  keyringStorage: UnsafeMutableBufferPointer<KeyringSlot>,
  keyObjectReferenceStorage: UnsafeMutableBufferPointer<SpeculationSafeReferenceSlot>,
  keyObjectStorage: UnsafeMutableBufferPointer<KernelKeyObjectSlot>,
  keyObjectBackendOwnerStorage: UnsafeMutableBufferPointer<KernelKeyObjectBackendOwner>,
  protectedState: UnsafeMutablePointer<ProtectedDataState>,
  imageLinks: UnsafeMutableBufferPointer<UInt32>,
  processLinks: UnsafeMutableBufferPointer<UInt32>,
  writers: UnsafeMutableBufferPointer<GatedWriter>,
  activationBitmap: UnsafeMutableBufferPointer<KernelAtomicUInt64>?,
  activationControl: UnsafeMutablePointer<KernelAtomicUInt64>?
) -> Bool {
  let input = UnsafeRawBufferPointer(start: inputBase, count: inputCount)
  var disjoint = memoryRegionsDisjoint(
    protectedRun.baseAddress, protectedRun.count, input.baseAddress, input.count)
    && machineBootInputDisjoint(keyringStorage, from: input)
    && machineBootInputDisjoint(keyObjectReferenceStorage, from: input)
    && machineBootInputDisjoint(keyObjectStorage, from: input)
    && machineBootInputDisjoint(keyObjectBackendOwnerStorage, from: input)
    && machineBootInputDisjoint(imageLinks, from: input)
    && machineBootInputDisjoint(processLinks, from: input)
    && machineBootInputDisjoint(writers, from: input)
    && memoryRegionsDisjoint(
      input.baseAddress, input.count,
      UnsafeRawPointer(protectedState), MemoryLayout<ProtectedDataState>.stride)
  if let bitmap = activationBitmap, let control = activationControl {
    disjoint = disjoint && machineBootInputDisjoint(bitmap, from: input)
      && memoryRegionsDisjoint(
        input.baseAddress, input.count,
        UnsafeRawPointer(control), MemoryLayout<KernelAtomicUInt64>.stride)
  }
  return disjoint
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
  /// The train of the canonical revocation member installed into protected
  /// storage by this boot boundary, or nil when the boot carried no member.
  public let bootRevocationTrain: TarwinTrainVersion?
  /// The number of boot resources recorded and sealed into the resource
  /// directory by this boot boundary, or nil when the boot carried none.
  public let bootResourceCount: Int?
  /// The number of boot-carried image trust roots enrolled into protected
  /// storage by this boot boundary, or nil when the boot carried none.
  public let bootTrustRootCount: Int?

  /// Admit the machine and construct its protected data as one boundary.
  /// Every refusal returns nil with none of the supplied pinned backing
  /// initialized; the single exception is a protected-gate failure while
  /// copying boot-carried trust, revocation or resource state after
  /// construction, which is fatal machine evidence rather than a refusal —
  /// custody memory is already initialized, protected mutation may already
  /// have begun, and nil there means the boot must halt rather than retry or
  /// degrade.
  ///
  /// Evidence evaluation itself remains `KernelSecurityBoot`'s exact order:
  /// security byte, randomization, hardening and speculation. The pure
  /// population, shape and cross-memory proofs run before that construction
  /// so a refusal caused by mixed evidence or overlapping backing cannot
  /// leave key custody initialized. `protectionKeyBitmap` and
  /// `protectionKeyControl` must either both be present, for a machine using
  /// a protection-key port, or both be absent, for an alias-port machine.
  /// `trustRootCapacity` reserves fixed-size protected image trust-root
  /// records after the resource directory. `revocationPageCount` reserves
  /// whole protected pages for the machine's canonical train revocation
  /// member after those roots and before translation-table pages.
  /// After every proof has passed, the failable subsystem constructors
  /// repeat their own admissions and then initialize their own memory. Boot
  /// execution is the single-threaded owner of this pinned memory, so no
  /// other writer can invalidate those proofs between validation and
  /// construction.
  ///
  /// `bootTrustRoots` is the machine's boot-carried image trust population
  /// when the boot carries one. Each root certificate is copied into
  /// protected storage, so enrollment is not vulnerable to later reuse of
  /// the handoff bytes. Because constructors initialize the pinned backing
  /// before those copies, the input array and every certificate interval
  /// are proved disjoint from the protected run and every pinned mutable
  /// backing array before the first initialization write. Count within
  /// capacity, nonempty length within the fixed root bound and absence of
  /// exact duplicate certificates are pure input proofs in the same pass.
  /// Violation is one boot refusal with all backing still the caller's.
  /// After construction each root is enrolled exactly once; a failure then
  /// can only be a protected-gate failure and is fatal machine evidence.
  ///
  /// `bootRevocations` is the running train's complete authenticated
  /// canonical TRV1 member when the boot carries one. Section 25.3 rule 4
  /// never forgets a revocation, so the member's installation is part of
  /// this boundary rather than a separate later operation: its canonical
  /// shape, exact protected capacity, disjointness from the protected run
  /// and disjointness from every pinned mutable backing array are all pure
  /// proofs completed before the first initialization write. The backing
  /// proofs are what make installation inside the boundary exact — input
  /// overlapping key custody, protected control memory or activation
  /// evidence would be overwritten by those constructors between validation
  /// and the protected copy, installing bytes the proof never saw. A member
  /// supplied without revocation storage, a malformed or oversized member,
  /// or overlapping input is one boot refusal with every backing byte still
  /// the caller's. After construction the member is copied exactly once
  /// through `installRevocations`; at that point every validation refusal is
  /// already excluded, so the only remaining failure is a gate failure,
  /// which is fatal machine evidence rather than a degraded machine without
  /// revocation state. Construction runs on the boot processor whose gated
  /// writer opens the protected pages.
  ///
  /// `bootResources` is the machine's boot resource population when the
  /// boot carries one: the fixed kinds, nonzero kernel object identifiers
  /// and maximum handle-rights ceilings section 25.2 has the kernel create
  /// before user code runs. Recording and sealing them is part of this
  /// boundary rather than a separate operation the boot sequence must
  /// remember to perform, for the same reason as the revocation member: a
  /// composition that constructed the whole admitted machine and never
  /// recorded its resources would run with an unsealed empty directory.
  /// The recording policy — count within the directory's kinds, every kind
  /// defined, every object nonzero, every rights word within the maximum,
  /// no duplicate kind or object — is pure in the input bytes and the
  /// directory layout, so it is proved completely before the first
  /// initialization write alongside the same disjointness proofs the
  /// revocation input receives. Input overlapping the protected run or any
  /// pinned mutable backing is one boot refusal with every backing byte
  /// still the caller's. After construction the triples are recorded and
  /// the directory sealed exactly once through `admitBootResources`; every
  /// policy refusal is already excluded at that point and a fresh directory
  /// is empty, so the only remaining failure is a creation or seal gate
  /// failure, which is fatal machine evidence rather than a degraded
  /// machine that runs user code with unrecorded boot authority.
  ///
  /// `pageTableFormat` is the immutable machine translation-format evidence
  /// protected translation-table validation uses for the life of the kernel.
  /// It must describe this boot's exact `architecture`; omitting it admits
  /// only that architecture's unconditional base profile. On aarch64 its
  /// optional guarded-control-stack evidence must also be exactly the
  /// machine-wide intersection of the hardening CPU inventory: present when
  /// every core has FEAT_GCS and absent when any core does not. Omitting the
  /// format selects base-profile false evidence and is therefore valid only
  /// on a no-GCS machine.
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
    trustRootCapacity: Int = 0,
    pageTableFormat: ProtectedPageTableFormat? = nil,
    protectionKeyBitmap: UnsafeMutableBufferPointer<KernelAtomicUInt64>? = nil,
    protectionKeyControl: UnsafeMutablePointer<KernelAtomicUInt64>? = nil,
    bootRevocations: UnsafeRawBufferPointer? = nil,
    bootResources: UnsafeBufferPointer<ProtectedBootResource>? = nil,
    bootTrustRoots: UnsafeBufferPointer<ProtectedBootTrustRoot>? = nil
  ) {
    // The evidence arrays, protected writer array and activation proof must
    // all describe the same processor population. Admitting hardening or
    // speculation for one count while protected data belongs to another
    // would be the mixed-machine state section 25.1 forbids.
    guard port.cpuCount == hardeningCpus.count,
      hardeningCpus.count == speculationCpus.count
    else { return nil }
    if let pageTableFormat {
      guard pageTableFormat.architecture == architecture else { return nil }
    }
    if architecture == .aarch64 {
      // The optional translation encoding and the CPU inventory are two
      // copies of one machine fact. Section 5.1 makes FEAT_GCS present only
      // when every core has it, while section 25.2 makes the mechanism
      // mandatory on exactly that machine; either direction of mismatch is
      // therefore malformed boot evidence rather than a conservative format
      // choice. Computing the intersection here keeps the refusal pure,
      // before the first backing initialization write.
      guard let firstCpu = hardeningCpus.first else { return nil }
      var machineWideFeatures = firstCpu.features
      for cpu in hardeningCpus {
        machineWideFeatures.formIntersection(cpu.features)
      }
      // The omitted form is not outside the comparison: it is the same
      // unconditional base profile validation uses for every write.
      let effectiveFormat = pageTableFormat ?? .base(for: architecture)
      guard effectiveFormat.guardedControlStackEvidenceMatches(
        machineWideFeatures: machineWideFeatures)
      else { return nil }
    }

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
        pageTablePageCount: pageTablePageCount, revocationPageCount: revocationPageCount,
        trustRootCapacity: trustRootCapacity),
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

    // Boot-carried trust roots are likewise pure input evidence. The input
    // array and every certificate byte interval must survive construction
    // unchanged: the constructors initialize the pinned mutable backing below
    // and enrollment rereads every certificate afterward. Exact duplicate
    // detection is part of the pure proof because the first of two duplicate
    // inputs would otherwise be live before the second was refused.
    if let trustRoots = bootTrustRoots {
      guard trustRoots.count <= trustRootCapacity,
        protectedBootTrustRootInputValid(trustRoots),
        let protectedRun = port.protectedRunBytes
      else { return nil }
      let inputBytes = trustRoots.count.multipliedReportingOverflow(
        by: MemoryLayout<ProtectedBootTrustRoot>.stride)
      guard !inputBytes.overflow,
        machineBootInputMemoryDisjoint(
          inputBase: UnsafeRawPointer(trustRoots.baseAddress), inputCount: inputBytes.partialValue,
          protectedRun: protectedRun,
          keyringStorage: keyringStorage,
          keyObjectReferenceStorage: keyObjectReferenceStorage,
          keyObjectStorage: keyObjectStorage,
          keyObjectBackendOwnerStorage: keyObjectBackendOwnerStorage,
          protectedState: protectedState,
          imageLinks: imageLinks,
          processLinks: processLinks,
          writers: writers,
          activationBitmap: activationBitmap,
          activationControl: activationControl)
      else { return nil }
      var rootIndex = 0
      while rootIndex < trustRoots.count {
        let certificate = trustRoots[rootIndex].certificate
        guard machineBootInputMemoryDisjoint(
          inputBase: certificate.baseAddress, inputCount: certificate.count,
          protectedRun: protectedRun,
          keyringStorage: keyringStorage,
          keyObjectReferenceStorage: keyObjectReferenceStorage,
          keyObjectStorage: keyObjectStorage,
          keyObjectBackendOwnerStorage: keyObjectBackendOwnerStorage,
          protectedState: protectedState,
          imageLinks: imageLinks,
          processLinks: processLinks,
          writers: writers,
          activationBitmap: activationBitmap,
          activationControl: activationControl)
        else { return nil }
        rootIndex += 1
      }
    }

    // Boot-carried revocation evidence is proved completely before the
    // first initialization write, exactly like the storage shapes above.
    // The input must additionally be disjoint from every pinned mutable
    // backing array: those constructors overwrite their backing, so input
    // overlapping one of them would be replaced between this proof and the
    // protected copy performed after construction, installing bytes the
    // canonical validation never saw. The capacity subtraction cannot
    // underflow: the layout proof above admits only a positive page word
    // count, so a positive revocation page count is at least one word and
    // the first word is the validity word rather than member bytes.
    if let revocations = bootRevocations {
      let revocationWords = revocationPageCount.multipliedReportingOverflow(
        by: port.pageWordCount)
      let revocationBytes = revocationWords.partialValue.multipliedReportingOverflow(by: 8)
      guard revocationPageCount > 0,
        !revocationWords.overflow, !revocationBytes.overflow,
        revocations.count <= revocationBytes.partialValue - 8,
        RevocationWireList(revocations) != nil
      else { return nil }
      guard let protectedRun = port.protectedRunBytes,
        memoryRegionsDisjoint(
          protectedRun.baseAddress, protectedRun.count,
          revocations.baseAddress, revocations.count)
      else { return nil }
      guard machineBootInputDisjoint(keyringStorage, from: revocations),
        machineBootInputDisjoint(keyObjectReferenceStorage, from: revocations),
        machineBootInputDisjoint(keyObjectStorage, from: revocations),
        machineBootInputDisjoint(keyObjectBackendOwnerStorage, from: revocations),
        machineBootInputDisjoint(imageLinks, from: revocations),
        machineBootInputDisjoint(processLinks, from: revocations),
        machineBootInputDisjoint(writers, from: revocations),
        memoryRegionsDisjoint(
          revocations.baseAddress, revocations.count,
          UnsafeRawPointer(protectedState), MemoryLayout<ProtectedDataState>.stride)
      else { return nil }
      if let bitmap = activationBitmap, let control = activationControl {
        guard machineBootInputDisjoint(bitmap, from: revocations),
          memoryRegionsDisjoint(
            revocations.baseAddress, revocations.count,
            UnsafeRawPointer(control), MemoryLayout<KernelAtomicUInt64>.stride)
        else { return nil }
      }
    }

    // Boot-carried resource evidence is proved completely before the first
    // initialization write by the same argument as the revocation member
    // above: the constructors overwrite their pinned backing, so input
    // overlapping one of those arrays would be replaced between this proof
    // and the recording pass performed after construction, recording
    // triples the policy proof never saw. The count proof runs first
    // because the input's byte extent governs every memory disjointness
    // multiplication below; once bounded by the kind count it cannot
    // overflow, because a UInt32 number of fixed-stride triples is far
    // inside a machine word on every supported architecture. The content
    // policy is exactly the one `admitBootResources`
    // repeats under the store lock, so a refusal here and a refusal there
    // are the same policy rather than two drift-prone copies.
    if let resources = bootResources {
      guard resources.count <= Int(directoryLayout.kindCount),
        protectedBootResourceContentRefusal(resources, layout: directoryLayout) == nil
      else { return nil }
      let resourceByteCount = resources.count * MemoryLayout<ProtectedBootResource>.stride
      let resourceInput = UnsafeRawBufferPointer(
        start: UnsafeRawPointer(resources.baseAddress), count: resourceByteCount)
      guard let protectedRun = port.protectedRunBytes,
        memoryRegionsDisjoint(
          protectedRun.baseAddress, protectedRun.count,
          resourceInput.baseAddress, resourceInput.count)
      else { return nil }
      guard machineBootInputDisjoint(keyringStorage, from: resourceInput),
        machineBootInputDisjoint(keyObjectReferenceStorage, from: resourceInput),
        machineBootInputDisjoint(keyObjectStorage, from: resourceInput),
        machineBootInputDisjoint(keyObjectBackendOwnerStorage, from: resourceInput),
        machineBootInputDisjoint(imageLinks, from: resourceInput),
        machineBootInputDisjoint(processLinks, from: resourceInput),
        machineBootInputDisjoint(writers, from: resourceInput),
        memoryRegionsDisjoint(
          resourceInput.baseAddress, resourceInput.count,
          UnsafeRawPointer(protectedState), MemoryLayout<ProtectedDataState>.stride)
      else { return nil }
      if let bitmap = activationBitmap, let control = activationControl {
        guard machineBootInputDisjoint(bitmap, from: resourceInput),
          memoryRegionsDisjoint(
            resourceInput.baseAddress, resourceInput.count,
            UnsafeRawPointer(control), MemoryLayout<KernelAtomicUInt64>.stride)
        else { return nil }
      }
    }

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
        revocationPageCount: revocationPageCount,
        trustRootCapacity: trustRootCapacity,
        pageTableFormat: pageTableFormat)
    else { return nil }

    var keyAdmission: ProtectionKeyAdmission? = nil
    if let bitmap = activationBitmap, let control = activationControl {
      guard
        let activation = ProtectionKeyAdmission(
          cpuCount: port.cpuCount, bitmap: bitmap, control: control)
      else { return nil }
      keyAdmission = activation
    }

    var enrolledTrustRoots: Int? = nil
    if let trustRoots = bootTrustRoots {
      // The fresh store is empty and the pre-construction proof excluded
      // malformed, duplicate, oversized, over-capacity and overlapping input.
      // A failure here is therefore a gate failure after mutation may have
      // begun: fatal machine evidence, not a boot that proceeds with part of
      // its trust population.
      var rootIndex = 0
      while rootIndex < trustRoots.count {
        let root = trustRoots[rootIndex]
        guard case .enrolled = protectedData.enrollTrustRoot(
          root.certificate, as: root.role)
        else { return nil }
        rootIndex += 1
      }
      enrolledTrustRoots = trustRoots.count
    }

    var installedTrain: TarwinTrainVersion? = nil
    if let revocations = bootRevocations {
      // Every validation refusal is excluded by the pre-construction proofs
      // and a fresh revocation region is empty, so the only outcome still
      // possible here is a gate failure. That is fatal machine evidence with
      // the validity word already cleared and lookups failing closed, never
      // a degraded machine that runs user code without its revocation state;
      // the composition therefore admits nothing rather than returning one.
      guard case .installed(let train) = protectedData.installRevocations(revocations)
      else { return nil }
      installedTrain = train
    }

    var admittedResources: Int? = nil
    if let resources = bootResources {
      // Every policy refusal is excluded by the pre-construction proofs and
      // a fresh resource directory is empty, so the only outcomes still
      // possible here are creation and seal gate failures. Either is fatal
      // machine evidence — a partially recorded or unsealed boot resource
      // population is not a machine that may run user code — rather than a
      // refusal the boot sequence could retry or degrade around.
      guard case .admitted(let count) = protectedData.admitBootResources(resources)
      else { return nil }
      admittedResources = count
    }

    self.admission = admission
    self.protectedData = protectedData
    protectionKeyAdmission = keyAdmission
    bootRevocationTrain = installedTrain
    bootResourceCount = admittedResources
    bootTrustRootCount = enrolledTrustRoots
  }
}
