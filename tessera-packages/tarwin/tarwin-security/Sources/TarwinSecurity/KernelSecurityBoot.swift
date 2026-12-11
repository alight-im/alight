// The one all-or-nothing boot admission of a machine's kernel security
// state. Sections 25.1, 25.2, 25.8 and 25.7 each fix a mechanism the boot
// must establish before user code runs; this composition fixes the order in
// which their evidence is evaluated and the exact failure behavior of the
// whole: one refused step admits nothing, initializes nothing and leaves the
// caller's keyring and key-object storage untouched, because a partially
// admitted machine is not a degraded mode — it is a boot failure.

@inline(__always)
private func pinnedBootSecurityBuffersDisjoint<Element, Other>(
  _ first: UnsafeMutableBufferPointer<Element>,
  _ second: UnsafeMutableBufferPointer<Other>
) -> Bool {
  let firstBytes = UnsafeMutableRawBufferPointer(first)
  let secondBytes = UnsafeMutableRawBufferPointer(second)
  return memoryRegionsDisjoint(
    UnsafeRawPointer(firstBytes.baseAddress), firstBytes.count,
    UnsafeRawPointer(secondBytes.baseAddress), secondBytes.count)
}

/// The admitted kernel security state of one booted machine.
///
/// Construction is the proof: a value of this type exists only when the
/// boot-chain security byte was well formed, every address-randomization
/// surface was randomized, every CPU's hardening evidence covers the
/// hardening section 25.2 requires of the machine's common features, every
/// CPU was admitted by the running train's speculation table, and the
/// machine's keyring plus fixed key-object custody initialized as one
/// disjoint pinned pair. The kernel must not run user code when construction
/// fails, and must not construct the pieces separately: admitting them apart
/// would re-open the ordering questions this type answers once.
public struct KernelSecurityBoot: ~Copyable {
  /// The boot-chain facts of the boot-information security byte, evidence
  /// for image trust, developer-mode rules and attestation installation mode.
  public let securityState: BootSecurityState
  /// The dynamic speculation obligations trap handling, scheduling,
  /// virtualization and sibling placement owe the admitted machine on every
  /// core.
  public let speculationPolicy: MachineSpeculationPolicy
  /// The machine's kernel keyring, constructed only after admission.
  public var keyring: KernelKeyring
  /// The fixed object-custody table joining key objects to `keyring`
  /// backends. Keys are kernel objects from the first boot composition that
  /// can publish them; there is no admitted intermediate state in which the
  /// machine has backend custody but no object-custody registry.
  public var keyObjects: KernelKeyObjectTable

  /// Admit one machine, or nil when any step refuses.
  ///
  /// The evaluation order is exact. The security byte is decoded first:
  /// malformed boot-chain evidence is refused before any CPU evidence is
  /// evaluated, so a kernel of one train never guesses at a later block's
  /// reserved bits. Randomization and hardening evidence come next because
  /// they are the cheaper refusals and because section 25.1 rule 3 makes
  /// them precede any mitigation decision a running machine depends on.
  /// Speculation admission follows; it is the last evidence evaluation.
  ///
  /// Key custody storage is then completely validated before its first
  /// write: keyring shape, key-object table shape, reverse-owner capacity
  /// and pairwise disjointness of all four pinned backing arrays. Overlap is
  /// a boot refusal, not a composition convention, because object metadata
  /// and keyring slots are both security evidence whose indexed writes must
  /// never corrupt each other. The keyring and object table are constructed
  /// only after every admission and storage proof has passed, so a refused
  /// boot writes nothing into any of the four backing arrays.
  ///
  /// `hardeningCpus` and `speculationCpus` are two evidence arrays over one
  /// processor population. Unequal counts are a kernel composition error and
  /// refuse: admitting hardening evidence for one machine and mitigation
  /// evidence for another would silently produce the mixed-security state
  /// section 25.1 forbids.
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
    keyObjectBackendOwnerStorage: UnsafeMutableBufferPointer<KernelKeyObjectBackendOwner>
  ) {
    guard let state = BootSecurityState(byte: securityByte) else { return nil }
    guard kernelAddressRandomizationComplete(randomization),
      bootHardeningComplete(architecture, cpus: hardeningCpus)
    else { return nil }
    guard !hardeningCpus.isEmpty, hardeningCpus.count == speculationCpus.count,
      let policy = bootSpeculationAdmission(
        architecture, table: table, runningTrain: runningTrain, cpus: speculationCpus)
    else { return nil }

    guard KernelKeyring.storageShapeValid(count: keyringStorage.count) else { return nil }
    let keyringCapacity = keyringStorage.count - 1
    guard KernelKeyObjectTable.storageShapeValid(
      referenceCount: keyObjectReferenceStorage.count,
      objectCount: keyObjectStorage.count,
      backendOwnerCount: keyObjectBackendOwnerStorage.count,
      keyringCapacity: keyringCapacity),
      pinnedBootSecurityBuffersDisjoint(keyringStorage, keyObjectReferenceStorage),
      pinnedBootSecurityBuffersDisjoint(keyringStorage, keyObjectStorage),
      pinnedBootSecurityBuffersDisjoint(keyringStorage, keyObjectBackendOwnerStorage),
      pinnedBootSecurityBuffersDisjoint(keyObjectReferenceStorage, keyObjectStorage),
      pinnedBootSecurityBuffersDisjoint(keyObjectReferenceStorage, keyObjectBackendOwnerStorage),
      pinnedBootSecurityBuffersDisjoint(keyObjectStorage, keyObjectBackendOwnerStorage)
    else { return nil }

    guard let keyring = KernelKeyring(storage: keyringStorage),
      let keyObjects = KernelKeyObjectTable(
        referenceStorage: keyObjectReferenceStorage,
        objectStorage: keyObjectStorage,
        backendOwnerStorage: keyObjectBackendOwnerStorage,
        keyringCapacity: keyringCapacity)
    else { return nil }
    securityState = state
    speculationPolicy = policy
    self.keyring = keyring
    self.keyObjects = keyObjects
  }
}
