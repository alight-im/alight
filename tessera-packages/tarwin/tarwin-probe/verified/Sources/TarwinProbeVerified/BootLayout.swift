import TarwinCallKernel
import TarwinObject
import TarwinProbe
import TarwinProbeEntries
import TarwinProbeKernel
import TarwinSecurity

/// The initial device-trust facts of one verified-probe boot composition.
/// These are composition-time pointers into already pinned keyring, serial
/// and authenticated train memory; the structure neither copies nor owns any
/// of them. `keyring` must denote the live kernel keyring for the duration
/// of `VerifiedProbeBootStorageLayout.install`, `classical` and
/// `postQuantum` two references that must form the canonical probe-role
/// device signing key pair, `deviceSerial` that signer's exact certificate
/// serial, `initialTrain` the already authenticated canonical revocation
/// member for the train the kernel is running, and `keyWork` pinned ML-DSA
/// public-key extraction scratch.
///
/// The initial train is still copied and validated inside the revocation
/// directory before publication. Authentication of the train member itself
/// remains the boot trust store's responsibility; this boundary makes the
/// copy exact, atomic with object initialization and bound to the expected
/// running train.
@safe
public struct VerifiedProbeBootInitialTrust {
  public let keyring: UnsafePointer<KernelKeyring>
  public let classical: UInt64
  public let postQuantum: UInt64
  public let deviceSerial: UnsafeRawBufferPointer
  public let initialTrain: UnsafeRawBufferPointer
  public let expectedTrain: ProbeTrainVersion
  public let keyWork: UnsafeMutableBufferPointer<Int32>

  public init(
    keyring: UnsafePointer<KernelKeyring>,
    classical: UInt64,
    postQuantum: UInt64,
    deviceSerial: UnsafeRawBufferPointer,
    initialTrain: UnsafeRawBufferPointer,
    expectedTrain: ProbeTrainVersion,
    keyWork: UnsafeMutableBufferPointer<Int32>
  ) {
    unsafe self.keyring = keyring
    self.classical = classical
    self.postQuantum = postQuantum
    unsafe self.deviceSerial = deviceSerial
    unsafe self.initialTrain = initialTrain
    self.expectedTrain = expectedTrain
    unsafe self.keyWork = keyWork
  }
}

/// The initialized object locations of one complete verified-probe boot
/// composition. Every pointer names pinned boot memory whose backing tables
/// came from `VerifiedProbeBootStorageLayout`; none of the objects owns or
/// copies that memory.
@safe
public struct VerifiedProbeBootObjects<Trust: ProbeVerificationTrust, Ports: ProbeVerifiedBackingPorts> {
  public let hookDirectory: UnsafeMutablePointer<ProbeHookDirectory>
  public let probeSpace: UnsafeMutablePointer<KernelProbeSpace>
  public let revocationDirectory: UnsafeMutablePointer<ProbeTrainRevocationDirectory>
  public let verifier: UnsafeMutablePointer<ProbeSignatureVerifier<Trust>>
  public let backingStore: UnsafeMutablePointer<ProbeVerifiedBackingStore<Ports>>
  public let dispatcher: UnsafeMutablePointer<ProbeDispatcher>
  public let instructionMeters: UnsafeMutablePointer<ProbeInstructionMeters>
  /// The canonical kernel-wide hook identifiers installed before any
  /// kernel-specific tracepoint, function or filter hook may be registered.
  public let canonicalHooks: ProbeCanonicalHookSet

  /// Construct the verified integration over exactly these object locations.
  /// The integration initializer remains the final cross-package witness:
  /// resident image slots hold the verifier maximum plus the detached
  /// signature, and the dispatcher and meter evidence cover exactly the probe
  /// policy CPUs.
  public func integration()
    -> VerifiedProbeKernelIntegration<Trust, ProbeVerifiedBackingStore<Ports>>?
  {
    unsafe VerifiedProbeKernelIntegration(
      probes: UnsafePointer(probeSpace), verifier: verifier,
      backing: UnsafePointer(backingStore), dispatcher: UnsafePointer(dispatcher),
      instructionMeters: UnsafePointer(instructionMeters))
  }

  /// Run the architecture's per-CPU meter reservation operation through the
  /// canonical evidence bitset. This is deliberately separate from `install`:
  /// memory composition must be atomic, while counter reservation is the
  /// architecture boot action that makes that composition usable for attach.
  public func armInstructionMeters(
    _ operation: (UInt64) -> Bool
  ) -> ProbeInstructionMeterArmResult {
    unsafe instructionMeters.pointee.armAll(operation)
  }
}

/// One checked boot-memory layout for the complete verified signed-probe
/// composition.
///
/// The lower packages already have individual layouts for probe objects,
/// verifier scratch, backing tables, dispatcher state and live train trust.
/// A kernel that concatenates those allocations by hand can still make the
/// resident image slot smaller than the verifier maximum plus signature, use
/// different CPU populations for metering and execution, overlap two object
/// locations, or let one object live inside another object's backing bytes.
/// This layout derives the image-slot size from the verifier maximum, places
/// every backing extent in one page-aligned boot extent and validates all
/// seven object locations before any object is initialized. It owns no memory;
/// the kernel boot allocator remains the memory owner.
@safe
public struct VerifiedProbeBootStorageLayout<Trust: ProbeVerificationTrust, Ports: ProbeVerifiedBackingPorts>:
  Sendable
{
  public let probeSlots: Int
  public let hookPointCapacity: Int
  public let cpus: UInt64
  public let maximumImageBytes: UInt64
  public let imageSlotBytes: Int
  public let totalBytes: Int

  public let probeLayout: ProbeKernelStorageLayout
  public let verificationLayout: ProbeVerificationStorageLayout<Trust>
  public let backingLayout: ProbeVerifiedBackingStorageLayout<Ports>
  public let dispatcherLayout: ProbeDispatcherStorageLayout
  public let meterLayout: ProbeInstructionMeterStorageLayout
  public let trainLayout: ProbeTrainRevocationStorageLayout

  public let probeOffset: Int
  public let verificationOffset: Int
  public let backingOffset: Int
  public let dispatcherOffset: Int
  public let meterOffset: Int
  public let trainOffset: Int

  private static func aligned(_ value: UInt64, to alignment: UInt64) -> UInt64? {
    guard alignment != 0, alignment & (alignment - 1) == 0,
      value <= UInt64.max - (alignment - 1)
    else { return nil }
    return (value + alignment - 1) & ~(alignment - 1)
  }

  private static func section(at offset: inout UInt64, bytes: Int) -> UInt64? {
    guard bytes > 0, let start = aligned(offset, to: 4096),
      start <= UInt64.max - UInt64(bytes)
    else { return nil }
    offset = start + UInt64(bytes)
    return start
  }

  /// Compute the complete layout. `maximumImageBytes` is the largest unsigned
  /// canonical ELF half the verifier may authenticate; every resident slot is
  /// page-rounded large enough for that image plus the exact detached hybrid
  /// signature copied on the attach wire. `cpus` is the single probe-policy,
  /// instruction-meter and dispatcher population. `hookPointCapacity` must
  /// hold the six canonical kernel-wide hook points plus every kernel-specific
  /// point the boot will register. Nil means the population, capacities or
  /// machine-memory arithmetic cannot satisfy the composition exactly.
  public init?(
    probeSlots: Int,
    maximumImageBytes: UInt64,
    hookPointCapacity: Int,
    cpus: UInt64,
    revocationCapacity: Int,
    deviceSerialBytes: Int
  ) {
    guard maximumImageBytes != 0,
      maximumImageBytes <= UInt64.max - ProbeDeviceSignatureLayout.bytes
    else { return nil }
    let wireBytes = maximumImageBytes + ProbeDeviceSignatureLayout.bytes
    // KernelProbeSpace reserves the first page of every slot for the helper
    // vector below the canonical text load at 0x1000. The smallest whole-page
    // slot that can satisfy that contract is therefore two pages.
    guard let roundedWire = Self.aligned(wireBytes, to: 4096) else { return nil }
    let slotBytes = max(roundedWire, 8192)
    guard slotBytes <= UInt64(Int.max), hookPointCapacity >= Int(ProbeCanonicalHookSet.count),
      let probeLayout = ProbeKernelStorageLayout(
        probeSlots: probeSlots, imageSlotBytes: Int(slotBytes),
        hookPointCapacity: hookPointCapacity),
      let verificationLayout = ProbeVerificationStorageLayout<Trust>(
        maximumImageBytes: maximumImageBytes),
      let backingLayout = ProbeVerifiedBackingStorageLayout<Ports>(probeSlots: probeSlots),
      let dispatcherLayout = ProbeDispatcherStorageLayout(cpus: cpus),
      let meterLayout = ProbeInstructionMeterStorageLayout(cpus: cpus),
      let trainLayout = ProbeTrainRevocationStorageLayout(
        capacity: revocationCapacity, serialBytes: deviceSerialBytes)
    else { return nil }

    var at: UInt64 = 0
    guard let probe = Self.section(at: &at, bytes: probeLayout.totalBytes),
      let verification = Self.section(at: &at, bytes: verificationLayout.totalBytes),
      let backing = Self.section(at: &at, bytes: backingLayout.totalBytes),
      let dispatcher = Self.section(at: &at, bytes: dispatcherLayout.totalBytes),
      let meters = Self.section(at: &at, bytes: meterLayout.totalBytes),
      let train = Self.section(at: &at, bytes: trainLayout.totalBytes),
      let total = Self.aligned(at, to: 4096), total <= UInt64(Int.max),
      probe <= UInt64(Int.max), verification <= UInt64(Int.max),
      backing <= UInt64(Int.max), dispatcher <= UInt64(Int.max),
      meters <= UInt64(Int.max), train <= UInt64(Int.max)
    else { return nil }

    self.probeSlots = probeSlots
    self.hookPointCapacity = hookPointCapacity
    self.cpus = cpus
    self.maximumImageBytes = maximumImageBytes
    self.imageSlotBytes = Int(slotBytes)
    self.totalBytes = Int(total)
    self.probeLayout = probeLayout
    self.verificationLayout = verificationLayout
    self.backingLayout = backingLayout
    self.dispatcherLayout = dispatcherLayout
    self.meterLayout = meterLayout
    self.trainLayout = trainLayout
    probeOffset = Int(probe)
    verificationOffset = Int(verification)
    backingOffset = Int(backing)
    dispatcherOffset = Int(dispatcher)
    meterOffset = Int(meters)
    trainOffset = Int(train)
  }

  /// Whether `storage` is one page-aligned extent large enough for every
  /// backing region. Padding inside the individual page-rounded regions is
  /// layout-owned and is never valid object storage.
  public func valid(storage: UnsafeMutableRawBufferPointer) -> Bool {
    guard let base = storage.baseAddress else { return false }
    return UInt(bitPattern: base) % 4096 == 0 && storage.count >= totalBytes
  }

  private func region(
    in storage: UnsafeMutableRawBufferPointer, offset: Int, bytes: Int
  ) -> UnsafeMutableRawBufferPointer? {
    guard unsafe valid(storage: storage), let base = storage.baseAddress else { return nil }
    return unsafe UnsafeMutableRawBufferPointer(start: base.advanced(by: offset), count: bytes)
  }

  /// The probe object-space backing region passed to `probeLayout`.
  public func probeStorage(in storage: UnsafeMutableRawBufferPointer)
    -> UnsafeMutableRawBufferPointer?
  {
    unsafe region(in: storage, offset: probeOffset, bytes: probeLayout.totalBytes)
  }

  /// The verifier scratch backing region passed to `verificationLayout`.
  public func verificationStorage(in storage: UnsafeMutableRawBufferPointer)
    -> UnsafeMutableRawBufferPointer?
  {
    unsafe region(in: storage, offset: verificationOffset, bytes: verificationLayout.totalBytes)
  }

  /// The executable-range and map-pin backing region passed to
  /// `backingLayout`.
  public func backingStorage(in storage: UnsafeMutableRawBufferPointer)
    -> UnsafeMutableRawBufferPointer?
  {
    unsafe region(in: storage, offset: backingOffset, bytes: backingLayout.totalBytes)
  }

  /// The per-CPU dispatcher backing region passed to `dispatcherLayout`.
  public func dispatcherStorage(in storage: UnsafeMutableRawBufferPointer)
    -> UnsafeMutableRawBufferPointer?
  {
    unsafe region(in: storage, offset: dispatcherOffset, bytes: dispatcherLayout.totalBytes)
  }

  /// The per-CPU instruction-meter evidence backing region passed to
  /// `meterLayout`.
  public func meterStorage(in storage: UnsafeMutableRawBufferPointer)
    -> UnsafeMutableRawBufferPointer?
  {
    unsafe region(in: storage, offset: meterOffset, bytes: meterLayout.totalBytes)
  }

  /// The live train-trust backing region passed to `trainLayout`.
  public func trainStorage(in storage: UnsafeMutableRawBufferPointer)
    -> UnsafeMutableRawBufferPointer?
  {
    unsafe region(in: storage, offset: trainOffset, bytes: trainLayout.totalBytes)
  }

  private static func rangesDisjoint(
    _ first: UInt, _ firstBytes: Int, _ second: UInt, _ secondBytes: Int
  ) -> Bool {
    guard firstBytes > 0, secondBytes > 0,
      first <= UInt.max - UInt(firstBytes), second <= UInt.max - UInt(secondBytes)
    else { return false }
    return first + UInt(firstBytes) <= second || second + UInt(secondBytes) <= first
  }

  private func objectLocationsValid(
    storage: UnsafeMutableRawBufferPointer,
    hookDirectory: UnsafeMutablePointer<ProbeHookDirectory>,
    probeSpace: UnsafeMutablePointer<KernelProbeSpace>,
    revocationDirectory: UnsafeMutablePointer<ProbeTrainRevocationDirectory>,
    verifier: UnsafeMutablePointer<ProbeSignatureVerifier<Trust>>,
    backingStore: UnsafeMutablePointer<ProbeVerifiedBackingStore<Ports>>,
    dispatcher: UnsafeMutablePointer<ProbeDispatcher>,
    instructionMeters: UnsafeMutablePointer<ProbeInstructionMeters>
  ) -> Bool {
    guard let base = storage.baseAddress else { return false }
    let storageStart = UInt(bitPattern: base)
    let hookStart = UInt(bitPattern: hookDirectory)
    let spaceStart = UInt(bitPattern: probeSpace)
    let revocationStart = UInt(bitPattern: revocationDirectory)
    let verifierStart = UInt(bitPattern: verifier)
    let backingStart = UInt(bitPattern: backingStore)
    let dispatcherStart = UInt(bitPattern: dispatcher)
    let metersStart = UInt(bitPattern: instructionMeters)

    let hookBytes = MemoryLayout<ProbeHookDirectory>.size
    let spaceBytes = MemoryLayout<KernelProbeSpace>.size
    let revocationBytes = MemoryLayout<ProbeTrainRevocationDirectory>.size
    let verifierBytes = MemoryLayout<ProbeSignatureVerifier<Trust>>.size
    let backingBytes = MemoryLayout<ProbeVerifiedBackingStore<Ports>>.size
    let dispatcherBytes = MemoryLayout<ProbeDispatcher>.size
    let metersBytes = MemoryLayout<ProbeInstructionMeters>.size

    guard hookStart % UInt(MemoryLayout<ProbeHookDirectory>.alignment) == 0,
      spaceStart % UInt(MemoryLayout<KernelProbeSpace>.alignment) == 0,
      revocationStart % UInt(MemoryLayout<ProbeTrainRevocationDirectory>.alignment) == 0,
      verifierStart % UInt(MemoryLayout<ProbeSignatureVerifier<Trust>>.alignment) == 0,
      backingStart % UInt(MemoryLayout<ProbeVerifiedBackingStore<Ports>>.alignment) == 0,
      dispatcherStart % UInt(MemoryLayout<ProbeDispatcher>.alignment) == 0,
      metersStart % UInt(MemoryLayout<ProbeInstructionMeters>.alignment) == 0,
      Self.rangesDisjoint(storageStart, storage.count, hookStart, hookBytes),
      Self.rangesDisjoint(storageStart, storage.count, spaceStart, spaceBytes),
      Self.rangesDisjoint(storageStart, storage.count, revocationStart, revocationBytes),
      Self.rangesDisjoint(storageStart, storage.count, verifierStart, verifierBytes),
      Self.rangesDisjoint(storageStart, storage.count, backingStart, backingBytes),
      Self.rangesDisjoint(storageStart, storage.count, dispatcherStart, dispatcherBytes),
      Self.rangesDisjoint(storageStart, storage.count, metersStart, metersBytes)
    else { return false }

    return Self.rangesDisjoint(hookStart, hookBytes, spaceStart, spaceBytes)
      && Self.rangesDisjoint(hookStart, hookBytes, revocationStart, revocationBytes)
      && Self.rangesDisjoint(hookStart, hookBytes, verifierStart, verifierBytes)
      && Self.rangesDisjoint(hookStart, hookBytes, backingStart, backingBytes)
      && Self.rangesDisjoint(hookStart, hookBytes, dispatcherStart, dispatcherBytes)
      && Self.rangesDisjoint(hookStart, hookBytes, metersStart, metersBytes)
      && Self.rangesDisjoint(spaceStart, spaceBytes, revocationStart, revocationBytes)
      && Self.rangesDisjoint(spaceStart, spaceBytes, verifierStart, verifierBytes)
      && Self.rangesDisjoint(spaceStart, spaceBytes, backingStart, backingBytes)
      && Self.rangesDisjoint(spaceStart, spaceBytes, dispatcherStart, dispatcherBytes)
      && Self.rangesDisjoint(spaceStart, spaceBytes, metersStart, metersBytes)
      && Self.rangesDisjoint(revocationStart, revocationBytes, verifierStart, verifierBytes)
      && Self.rangesDisjoint(revocationStart, revocationBytes, backingStart, backingBytes)
      && Self.rangesDisjoint(revocationStart, revocationBytes, dispatcherStart, dispatcherBytes)
      && Self.rangesDisjoint(revocationStart, revocationBytes, metersStart, metersBytes)
      && Self.rangesDisjoint(verifierStart, verifierBytes, backingStart, backingBytes)
      && Self.rangesDisjoint(verifierStart, verifierBytes, dispatcherStart, dispatcherBytes)
      && Self.rangesDisjoint(verifierStart, verifierBytes, metersStart, metersBytes)
      && Self.rangesDisjoint(backingStart, backingBytes, dispatcherStart, dispatcherBytes)
      && Self.rangesDisjoint(backingStart, backingBytes, metersStart, metersBytes)
      && Self.rangesDisjoint(dispatcherStart, dispatcherBytes, metersStart, metersBytes)
  }

  /// Initialize the complete verified-probe object set in caller-pinned
  /// object locations over one layout extent. Every object location must be
  /// naturally aligned, uninitialized, mutually disjoint and outside every
  /// backing byte. `policy.cpus` must equal the layout's single CPU
  /// population. False initializes none of the seven object locations;
  /// backing bytes may have been zeroed or prepared but no partially
  /// initialized object is published.
  ///
  /// `trust` is a construction-time nonretained factory. It receives the
  /// pinned revocation-directory address before that object is initialized so
  /// production trust can reference the same directory the verifier will use;
  /// it must not dereference the object yet. When `initialTrust` is present,
  /// installation also copies both public key halves through the keyring's
  /// erasing extraction boundary, copies the exact signer serial and publishes
  /// the authenticated initial train inside the not-yet-visible revocation
  /// directory. The copied train is validated and compared with the running
  /// train after copying; any failure erases the identity bytes and returns
  /// nil before every object location is initialized. Omitting `initialTrust`
  /// leaves the directory empty and fail-closed for compositions whose boot
  /// trust store installs those facts through the same operations itself.
  // Invariant: The caller's pin and initialization promises, taken once.
  @_semantics("tarwin.context.any")
  public func install(
    storage: UnsafeMutableRawBufferPointer,
    hookDirectoryAt hookDirectory: UnsafeMutablePointer<ProbeHookDirectory>,
    probeSpaceAt probeSpace: UnsafeMutablePointer<KernelProbeSpace>,
    revocationDirectoryAt revocationDirectory: UnsafeMutablePointer<ProbeTrainRevocationDirectory>,
    verifierAt verifier: UnsafeMutablePointer<ProbeSignatureVerifier<Trust>>,
    backingStoreAt backingStore: UnsafeMutablePointer<ProbeVerifiedBackingStore<Ports>>,
    dispatcherAt dispatcher: UnsafeMutablePointer<ProbeDispatcher>,
    instructionMetersAt instructionMeters: UnsafeMutablePointer<ProbeInstructionMeters>,
    objects: UnsafePointer<KernelObjectSpace>, koids: UnsafePointer<KoidSource>,
    resources: UnsafePointer<ResourceDirectory>, policy: ProbeKernelPolicy,
    trust: (UnsafePointer<ProbeTrainRevocationDirectory>) -> Trust?,
    ports: Ports, shadowStack: Bool = false,
    initialTrust: VerifiedProbeBootInitialTrust? = nil
  ) -> VerifiedProbeBootObjects<Trust, Ports>? {
    guard unsafe valid(storage: storage),
      unsafe objectLocationsValid(
        storage: storage, hookDirectory: hookDirectory, probeSpace: probeSpace,
        revocationDirectory: revocationDirectory, verifier: verifier,
        backingStore: backingStore, dispatcher: dispatcher,
        instructionMeters: instructionMeters),
      policy.cpus == cpus,
      let trustValue = unsafe trust(UnsafePointer(revocationDirectory)),
      unsafe trustValue.probeEd25519PublicKey().count == 32,
      unsafe trustValue.probeMLDSA65PublicKey().count == 1952,
      let probeRegion = unsafe probeStorage(in: storage),
      let verificationRegion = unsafe verificationStorage(in: storage),
      let backingRegion = unsafe backingStorage(in: storage),
      let dispatcherRegion = unsafe dispatcherStorage(in: storage),
      let meterRegion = unsafe meterStorage(in: storage),
      let trainRegion = unsafe trainStorage(in: storage),
      let hookStorage = unsafe probeLayout.hookPointStorage(in: probeRegion),
      let records = unsafe probeLayout.records(in: probeRegion),
      let headers = unsafe probeLayout.headers(in: probeRegion),
      let loaded = unsafe probeLayout.loaded(in: probeRegion),
      let bindings = unsafe probeLayout.bindings(in: probeRegion),
      let locks = unsafe probeLayout.locks(in: probeRegion),
      let cells = unsafe probeLayout.cells(in: probeRegion),
      let images = unsafe probeLayout.images(in: probeRegion),
      let scratch = unsafe verificationLayout.scratch(in: verificationRegion),
      let work = unsafe verificationLayout.work(in: verificationRegion),
      let ranges = unsafe backingLayout.ranges(in: backingRegion),
      let pins = unsafe backingLayout.pins(in: backingRegion),
      let dispatcherBacking = unsafe dispatcherLayout.backing(in: dispatcherRegion),
      let firstWire = unsafe trainLayout.firstWire(in: trainRegion),
      let secondWire = unsafe trainLayout.secondWire(in: trainRegion),
      let listSlots = unsafe trainLayout.listSlots(in: trainRegion),
      let ed25519Key = unsafe trainLayout.ed25519Key(in: trainRegion),
      let mldsa65Key = unsafe trainLayout.mldsa65Key(in: trainRegion),
      let deviceSerial = unsafe trainLayout.deviceSerial(in: trainRegion)
    else { return nil }

    unsafe ed25519Key.initializeMemory(as: UInt8.self, repeating: 0)
    unsafe mldsa65Key.initializeMemory(as: UInt8.self, repeating: 0)
    unsafe deviceSerial.initializeMemory(as: UInt8.self, repeating: 0)
    unsafe listSlots.initializeElement(at: 0, to: ProbeTrainRevocationListSlot())
    unsafe listSlots.initializeElement(at: 1, to: ProbeTrainRevocationListSlot())

    guard var hookValue = unsafe ProbeHookDirectory(storage: hookStorage),
      let spaceValue = unsafe KernelProbeSpace(
        objects: objects, koids: koids, resources: resources,
        hooks: UnsafePointer(hookDirectory), policy: policy,
        records: records, headers: headers, loaded: loaded, bindings: bindings,
        locks: locks, cells: cells, images: images),
      let revocationValue = unsafe ProbeTrainRevocationDirectory(
        first: firstWire, second: secondWire, listStorage: listSlots),
      let verifierValue = unsafe ProbeSignatureVerifier(
        trust: trustValue, maximumImageBytes: maximumImageBytes,
        scratch: scratch, work: work),
      let backingValue = unsafe ProbeVerifiedBackingStore(
        ports: ports, rangeStorage: ranges, pinStorage: pins),
      let dispatcherValue = unsafe ProbeDispatcher(
        storage: dispatcherBacking, cpus: cpus, shadowStack: shadowStack),
      let meterValue = unsafe ProbeInstructionMeters(storage: meterRegion, cpus: cpus)
    else { return nil }

    guard let canonicalHooks = ProbeCanonicalHookSet.register(into: &hookValue)
    else { return nil }

    if let initialTrust {
      func eraseIdentity() {
        unsafe ed25519Key.initializeMemory(as: UInt8.self, repeating: 0)
        unsafe mldsa65Key.initializeMemory(as: UInt8.self, repeating: 0)
        unsafe deviceSerial.initializeMemory(as: UInt8.self, repeating: 0)
      }
      guard let expectedTrain = TarwinTrainVersion(
        year: initialTrust.expectedTrain.year,
        month: initialTrust.expectedTrain.month,
        week: initialTrust.expectedTrain.week),
        let keyPair = unsafe initialTrust.keyring.pointee.deviceSigningPair(
          classical: initialTrust.classical, postQuantum: initialTrust.postQuantum),
        unsafe copyProbeDeviceVerificationKeys(
          keyring: initialTrust.keyring.pointee,
          classical: keyPair.classical,
          postQuantum: keyPair.postQuantum,
          intoEd25519: ed25519Key,
          intoMLDSA65: mldsa65Key,
          work: initialTrust.keyWork),
        unsafe trainLayout.installDeviceSerial(in: trainRegion, serial: initialTrust.deviceSerial)
      else {
        eraseIdentity()
        return nil
      }
      guard case .installed = unsafe revocationValue.installInitial(
        initialTrust.initialTrain, expectedTrain: expectedTrain)
      else {
        eraseIdentity()
        return nil
      }
    }

    unsafe hookDirectory.initialize(to: hookValue)
    unsafe probeSpace.initialize(to: spaceValue)
    unsafe revocationDirectory.initialize(to: revocationValue)
    unsafe verifier.initialize(to: verifierValue)
    unsafe backingStore.initialize(to: backingValue)
    unsafe dispatcher.initialize(to: dispatcherValue)
    unsafe instructionMeters.initialize(to: meterValue)
    return unsafe VerifiedProbeBootObjects(
      hookDirectory: hookDirectory, probeSpace: probeSpace,
      revocationDirectory: revocationDirectory, verifier: verifier,
      backingStore: backingStore, dispatcher: dispatcher,
      instructionMeters: instructionMeters, canonicalHooks: canonicalHooks)
  }
}
