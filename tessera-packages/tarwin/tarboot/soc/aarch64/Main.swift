import KCore
import Tarboot
import TarwinBoot
import TarwinSecurity

// tarboot as a raw payload for aarch64 SoC boot chains (Tarwin.md sections
// 5.2 and 6.2; decisions BO-051, BO-053, BO-054, BO-055).
//
// Order: console; chain declarations; memory; root of trust and entropy;
// every CPU; platform admission; protected slot selection; signature;
// rollback floor; PCR 8/9; random placement; install; section 6.6 entry.
// Any refusal prints its reason and halts: tarboot never offers a shell.

@_silgen_name("tarboot_processor_evidence")
func readProcessorEvidence(_ words: UnsafeMutablePointer<UInt64>)
@_silgen_name("tarboot_entry_state")
func readEntryState(_ words: UnsafeMutablePointer<UInt64>)
@_silgen_name("tarboot_smc")
func secureMonitorCall(_ function: UInt64, _ a: UInt64, _ b: UInt64, _ c: UInt64) -> UInt64
@_silgen_name("tarboot_clean_range")
func cleanRange(_ base: UInt64, _ bytes: UInt64)
@_silgen_name("tarboot_enter_kernel")
func enterKernel(_ entry: UInt64, _ tbib: UInt64) -> Never
@_silgen_name("tarboot_stop")
func stopProcessor() -> Never
@_silgen_name("tarboot_secondary_entry")
func secondaryProbeEntry() -> UInt64

/// The train this tarboot build belongs to (Tarwin 26.11.1).
let payloadTrain = (year: UInt8(26), month: UInt8(11), week: UInt8(1))

/// The positions section 7.6 draws the kernel's virtual base from: those of
/// a Tarwin kernel for this architecture.
let kernelPositions = KernelPositions(machine: ElfMachine.aarch64).unsafelyUnwrapped

/// Zeroed working memory inside the payload image. Nothing is ever freed:
/// the payload runs once and the kernel reclaims the whole image.
struct Arena {
  var next: UInt64
  let end: UInt64

  mutating func bytes(_ count: Int, alignment: UInt64 = 16) -> UnsafeMutableRawBufferPointer? {
    guard count > 0 else { return nil }
    let base = (next + alignment - 1) & ~(alignment - 1)
    guard base >= next, base <= end, UInt64(count) <= end - base else { return nil }
    next = base + UInt64(count)
    return UnsafeMutableRawBufferPointer(
      start: UnsafeMutableRawPointer(bitPattern: UInt(base)), count: count)
  }

  mutating func array<T>(_ type: T.Type, _ count: Int) -> UnsafeMutableBufferPointer<T>? {
    guard
      let raw = bytes(
        count * MemoryLayout<T>.stride, alignment: UInt64(MemoryLayout<T>.alignment))
    else { return nil }
    return raw.bindMemory(to: T.self)
  }
}

/// Locality 0 of a TCG TIS FIFO interface behind a memory-mapped window.
struct TISWindow: TPMFIFORegisters {
  let base: UInt64
  mutating func access() -> UInt8 { mmioRead8(base) }
  mutating func setAccess(_ value: UInt8) { mmioWrite8(base, value) }
  mutating func status() -> UInt32 { mmioRead32(base + 0x18) }
  mutating func setStatus(_ value: UInt8) { mmioWrite8(base + 0x18, value) }
  mutating func receive() -> UInt8 { mmioRead8(base + 0x24) }
  mutating func send(_ value: UInt8) { mmioWrite8(base + 0x24, value) }
}

typealias PayloadTPM = TPMFIFO<TISWindow>

func physical(_ span: SoCMemorySpan) -> UnsafeRawBufferPointer {
  PhysicalBytes(base: span.base, count: span.length).raw
}

func halt(_ console: Console, _ reason: StaticString) -> Never {
  console.text("tarboot: ")
  console.line(reason)
  console.line("tarboot: stopped")
  stopProcessor()
}

func refuseMachine(_ console: Console, _ reason: StaticString) -> Never {
  console.diagnostic(.mandatoryHardwareMissing)
  halt(console, reason)
}

/// Probe one powered-off CPU: start it at the register probe, wait for its
/// evidence, and wait until PSCI reports it off again.
func probeSecondary(
  _ hardwareID: UInt64, words: UnsafeMutablePointer<UInt64>
) -> AArch64ProcessorAdmission? {
  for index in 0..<18 { words[index] = 0 }
  guard secureMonitorCall(0xc400_0004, hardwareID, 0, 0) == 1,
    secureMonitorCall(
      0xc400_0003, hardwareID, secondaryProbeEntry(), UInt64(UInt(bitPattern: words))) == 0
  else { return nil }
  var spins = 0
  while mmioRead32(UInt64(UInt(bitPattern: words + 17))) != 1 {
    spins += 1
    guard spins < 50_000_000 else { return nil }
  }
  spins = 0
  while secureMonitorCall(0xc400_0004, hardwareID, 0, 0) != 1 {
    spins += 1
    guard spins < 50_000_000 else { return nil }
  }
  return admitAArch64ProcessorEvidence(UnsafeBufferPointer(start: words, count: 17))
}

func sameSignerClass(_ a: BootSignerClass, _ b: BootSignerClass) -> Bool {
  switch (a, b) {
  case (.tesseraRelease, .tesseraRelease), (.device, .device), (.developer, .developer),
    (.userPlatform, .userPlatform):
    return true
  default: return false
  }
}

/// A boot set refused after selection ends this attempt (decision BO-062):
/// the slot is charged in protected state and the machine restarts, so
/// selection counts the slot down and then leaves it. When nothing else can
/// be selected the processor stops.
func rejectBootSet<S: ProtectedSlotStore>(
  _ console: Console, _ reason: StaticString, _ store: inout S,
  _ selection: ProtectedBootSelection
) -> Never {
  console.text("tarboot: ")
  console.line(reason)
  guard chargeRefusedBootSet(&store, selection: selection) == .restart else {
    halt(console, "no other boot set can be selected")
  }
  console.line("tarboot: restarting to select again")
  _ = secureMonitorCall(0x8400_0009, 0, 0, 0)  // PSCI SYSTEM_RESET
  stopProcessor()
}

/// Print why no kernel was entered, with the section 35 code where one is
/// defined (B0001 invalid signature, B0002 below the rollback floor).
func refusePreparation<S: ProtectedSlotStore>(
  _ console: Console, _ result: borrowing SoCKernelBootPreparation, _ store: inout S,
  _ selection: ProtectedBootSelection
) -> Never {
  switch result {
  case .authenticationRefused(let refusal):
    switch refusal {
    case .archiveSignatureInvalid:
      console.diagnostic(.bootSetSignatureInvalid)
      rejectBootSet(console, "the boot set signature is invalid", &store, selection)
    case .missing:
      rejectBootSet(console, "the signed boot set lacks a mandatory member", &store, selection)
    case .digestInvalid:
      rejectBootSet(console, "a boot set member does not match its digest", &store, selection)
    case .invalidDriverPolicy: halt(console, "no boot driver policy for this storage")
    default: rejectBootSet(console, "the signed boot set is malformed", &store, selection)
    }
  case .rollback:
    console.diagnostic(.bootSetBelowRollbackFloor)
    rejectBootSet(console, "the boot set is below the anti-rollback version", &store, selection)
  case .invalidMemoryLayout: halt(console, "the memory layout is unusable")
  case .processorHoldUnavailable: halt(console, "secondary CPUs are not held")
  case .selectionUnavailable: halt(console, "slot selection is unavailable")
  case .slotMismatch:
    rejectBootSet(console, "the boot set is signed for another slot", &store, selection)
  case .securityFloorUnavailable: halt(console, "the anti-rollback counter is unreadable")
  case .securityFloorAdvanceFailed: halt(console, "the anti-rollback counter did not advance")
  case .nativeImageRefused:
    rejectBootSet(console, "a boot set image was refused", &store, selection)
  case .measurementFailed: halt(console, "measured boot failed")
  case .kernelGeometryRefused:
    rejectBootSet(console, "the kernel image geometry was refused", &store, selection)
  case .kernelPlacementUnavailable: halt(console, "no memory for the kernel")
  default: halt(console, "the kernel could not be prepared")
  }
}

@_cdecl("tarboot_payload_main")
public func payloadMain(
  _ treeAddress: UInt64, _ imageBase: UInt64, _ imageEnd: UInt64,
  _ arenaStart: UInt64, _ arenaEnd: UInt64
) {
  // The allocator's own state lives at the front of the arena so closures
  // share it without a heap box.
  guard arenaEnd > arenaStart, arenaEnd - arenaStart > 64,
    let arenaState = UnsafeMutablePointer<Arena>(bitPattern: UInt(arenaStart))
  else { stopProcessor() }
  arenaState.initialize(to: Arena(next: arenaStart + 64, end: arenaEnd))

  // The tree header is trusted for its own length only after the magic is
  // checked; every reader below validates the whole tree again.
  let header = PhysicalBytes(base: treeAddress, count: 8)
  guard treeAddress != 0, treeAddress & 7 == 0,
    header.byteAt(0) == 0xd0, header.byteAt(1) == 0x0d, header.byteAt(2) == 0xfe,
    header.byteAt(3) == 0xed
  else { stopProcessor() }
  let treeBytes =
    UInt64(header.byteAt(4)) << 24 | UInt64(header.byteAt(5)) << 16
    | UInt64(header.byteAt(6)) << 8 | UInt64(header.byteAt(7))
  let tree = PhysicalBytes(base: treeAddress, count: treeBytes)
  let treeSpan = SoCMemorySpan(base: treeAddress, length: treeBytes)

  let console = Console(base: socDeviceWindow(tree, compatible: "arm,pl011")?.base)
  console.line("tarboot: raw payload")

  // Section 5.2: what the verified chain declares, and what is observed.
  guard let chain = socChainEvidence(tree) else {
    refuseMachine(console, "the boot chain supplied no platform declarations")
  }
  guard let banks = arenaState.pointee.array(SoCMemorySpan.self, 64),
    // One more than the tree may name: the event log joins them below.
    let reservations = arenaState.pointee.array(SoCMemorySpan.self, 65),
    let inventory = discoverSoCMemoryInventory(
      deviceTree: tree, pageSize: 4096, banks: banks,
      reservations: UnsafeMutableBufferPointer(rebasing: reservations[..<64]))
  else { refuseMachine(console, "the device tree describes no usable memory") }
  var memoryBytes: UInt64 = 0
  for index in 0..<inventory.bankCount { memoryBytes += banks[index].length }

  guard let tpmWindow = socDeviceWindow(tree, compatible: "tcg,tpm-tis-mmio"),
    let tpmScratch = arenaState.pointee.bytes(4096),
    let tpmStorage = arenaState.pointee.array(PayloadTPM.self, 1),
    let opened = PayloadTPM(
      registers: TISWindow(base: tpmWindow.base), scratch: tpmScratch, pollLimit: 20_000_000)
  else { refuseMachine(console, "no TPM 2.0 root of trust") }
  tpmStorage.initializeElement(at: 0, to: opened)
  guard let tpm = tpmStorage.baseAddress, startSoCTPM(&tpm.pointee) else {
    refuseMachine(console, "the TPM did not start")
  }
  var sample = InlineArray<32, UInt8>(repeating: 0)
  let entropySource = readTPMEntropy32(&tpm.pointee, into: &sample)

  // Section 5.1: every CPU is admitted from its own registers.
  guard treeSupportsEL2PSCI(tree),
    let processors = arenaState.pointee.array(FirmwareProcessor.self, 256),
    let processorCount = treeProcessors(tree, family: .arm64, into: processors),
    processorCount > 0,
    let words = arenaState.pointee.array(UInt64.self, 18)?.baseAddress
  else { refuseMachine(console, "no PSCI processor inventory") }
  let processorInventory = UnsafeBufferPointer(rebasing: processors[..<processorCount])
  readProcessorEvidence(words)
  let bootHardwareID = words[11] & 0xff_00ff_ffff
  let psciVersion = UInt32(truncatingIfNeeded: secureMonitorCall(0x8400_0000, 0, 0, 0))
  var intersection = CpuIntersection(count: 0, common: 0, refused: false)
  guard let bootCPU = admitAArch64ProcessorEvidence(UnsafeBufferPointer(start: words, count: 17)),
    addProcessor(&intersection, mandatory: bootCPU.mandatory, optional: bootCPU.optionalFeatures)
  else { refuseMachine(console, "the boot CPU lacks a mandatory feature") }
  for processor in processorInventory where processor.hardwareID != bootHardwareID {
    guard let secondary = probeSecondary(processor.hardwareID, words: words),
      addProcessor(
        &intersection, mandatory: secondary.mandatory, optional: secondary.optionalFeatures)
    else { refuseMachine(console, "a secondary CPU lacks a mandatory feature") }
  }
  guard
    let platform = admitTarwinPlatform(
      facts: socPlatformFacts(
        chain: chain, memoryBytes: memoryBytes, rootOfTrust: true,
        entropySource: entropySource),
      processors: intersection)
  else { refuseMachine(console, "the platform does not meet section 5.2") }
  guard
    let held = admitAArch64SecondaryCPUHold(
      inventory: processorInventory, bootHardwareID: bootHardwareID,
      packedPSCIVersion: psciVersion,
      powerState: { PSCIProcessorPowerState(rawValue: secureMonitorCall(0xc400_0004, $0, 0, 0)) })
  else { refuseMachine(console, "secondary CPUs are not held by PSCI 1.1") }
  let hold = SecondaryProcessorHold.aarch64(held)
  console.line("tarboot: platform admitted")

  // Section 6.5: protected slot selection, with the try already spent.
  let noAuthorization = UnsafeRawBufferPointer(start: UnsafeRawPointer(tpm), count: 0)
  guard let slotBytes = SoCProtectedSlotBytes(port: tpm, authorization: noAuthorization),
    let objects = socBootObjects(tree)
  else { halt(console, "protected slot state or boot objects unavailable") }
  var store = EncodedProtectedSlotStore(backend: slotBytes)
  let before = store.read()
  let selection = selectProtectedBootSlot(&store, recoveryRequested: false)
  if let fallback = bootDiagnostic(forSelection: selection, before: before) {
    console.diagnostic(fallback)
  }
  guard let object = socBootObject(objects, for: selection) else {
    rejectBootSet(console, "no boot set for the selected slot", &store, selection)
  }
  let archive = physical(object.archive)
  let signature = physical(object.signature)

  guard var floorName = socSecurityFloorNVName() else { halt(console, "no counter name") }
  let securityFloor = withUnsafeBytes(of: &floorName) { name in
    readTPMSecurityFloor(&tpm.pointee, index: socSecurityFloorNVIndex, name: name)
  }

  // Boot information the kernel receives; preparation fills the rest.
  var info = emptyBootInfo()
  info.year = payloadTrain.year
  info.month = payloadTrain.month
  info.week = payloadTrain.week
  info.deviceTree = treeAddress
  info.security = (chain.verifiedBoot ? 1 : 0) | (chain.developerMode ? 4 : 0)
  guard let seed = arenaState.pointee.bytes(64) else { halt(console, "out of working memory") }
  for half in 0..<2 {
    guard readTPMEntropy32(&tpm.pointee, into: &sample) else {
      halt(console, "no boot entropy")
    }
    for index in 0..<32 { seed[half * 32 + index] = sample[index] }
  }
  guard transferBootEntropy(&info, seed: seed) else { halt(console, "no boot entropy") }
  guard let log = arenaState.pointee.bytes(4096, alignment: 4096), var logState = beginSoCEventLog(log),
    let bootInformation = arenaState.pointee.bytes(16384, alignment: 4096)
  else { halt(console, "out of working memory") }
  info.logAddress = UInt64(UInt(bitPattern: log.baseAddress))
  info.logSize = socBootSetEventLogBytes
  // The kernel reads the log after tarboot is gone, so its page is reserved
  // memory in the map the kernel receives, like the tree's own reservations.
  reservations[inventory.reservationCount] = SoCMemorySpan(base: info.logAddress, length: 4096)
  guard
    let reservationCount = normalizeSoCPinnedSpans(
      reservations, count: inventory.reservationCount + 1, pageSize: 4096)
  else { halt(console, "the memory layout is unusable") }

  // Everything that must survive into the kernel or must not be overwritten
  // by its placement.
  guard let pinned = arenaState.pointee.array(SoCMemorySpan.self, 8) else {
    halt(console, "out of working memory")
  }
  var pinnedCount = 0
  func pin(_ span: SoCMemorySpan?) {
    guard let span else { return }
    pinned[pinnedCount] = span
    pinnedCount += 1
  }
  pin(SoCMemorySpan(base: imageBase, length: imageEnd - imageBase))
  pin(treeSpan)
  pin(object.archive)
  pin(object.signature)
  pin(chain.releaseRoot)
  pin(chain.platformRoot)
  pin(chain.revocations)
  guard let normalized = normalizeSoCPinnedSpans(pinned, count: pinnedCount, pageSize: 4096),
    let cuts = arenaState.pointee.array(UInt64.self, 1024),
    let scratch = arenaState.pointee.bytes(8192),
    let transcript = arenaState.pointee.bytes(bootSetSigningTranscriptBytes),
    let revocations = RevocationWireList(physical(chain.revocations)),
    let train = LoaderTrainVersion(
      year: payloadTrain.year, month: payloadTrain.month, week: payloadTrain.week),
    let features = arenaState.pointee.bytes(max(baselineCPUFeatureSetByteCount(ElfMachine.aarch64), 1)),
    let featureBytes = writeBaselineCPUFeatureSet(ElfMachine.aarch64, into: features),
    let driverName = arenaState.pointee.array(UnsafeRawBufferPointer.self, 1)
  else { halt(console, "boot inputs unavailable") }
  let archivePages = SoCMemorySpan(
    base: object.archive.base, length: (object.archive.length + 4095) & ~UInt64(4095))
  let layout = SoCBootMemoryLayout(
    memoryBanks: UnsafeBufferPointer(rebasing: banks[..<inventory.bankCount]),
    reservations: UnsafeBufferPointer(rebasing: reservations[..<reservationCount]),
    pinned: UnsafeBufferPointer(rebasing: pinned[..<normalized]),
    deviceTree: treeSpan,
    bootSet: archivePages,
    bootInformation: SoCMemorySpan(
      base: UInt64(UInt(bitPattern: bootInformation.baseAddress)), length: 16384),
    pageSize: 4096,
    positions: kernelPositions)
  // The boot driver this platform needs is the one for the storage the
  // chain read the boot set from.
  let nvmeName: StaticString = "drivers/nvme"
  let ufsName: StaticString = "drivers/ufs"
  let chosenName = chain.storage.nvme ? nvmeName : ufsName
  driverName.initializeElement(
    at: 0,
    to: UnsafeRawBufferPointer(start: chosenName.utf8Start, count: chosenName.utf8CodeUnitCount))

  let release = chain.releaseRoot.map(physical)
  let owner = chain.platformRoot.map(physical)
  func enrolled(_ root: UnsafeRawBufferPointer) -> BootSignerClass? {
    socEnrolledSignerClass(root: root, release: release, platform: owner)
  }
  func workspace(_ sizes: BootSignatureAuthenticationBufferSizes)
    -> BootSignatureAuthenticationWorkspace?
  {
    guard let a = arenaState.pointee.bytes(sizes.ed25519LeafCertificateBytes),
      let b = arenaState.pointee.bytes(sizes.mldsa65LeafCertificateBytes),
      let c = arenaState.pointee.bytes(sizes.rootCertificateBytes),
      let d = arenaState.pointee.bytes(sizes.ed25519LeafSubjectBytes),
      let e = arenaState.pointee.bytes(sizes.mldsa65LeafSubjectBytes),
      let f = arenaState.pointee.bytes(sizes.chainWorkBytes),
      let g = arenaState.pointee.bytes(sizes.chainWorkBytes),
      let h = arenaState.pointee.array(Int32.self, 2048)
    else { return nil }
    return BootSignatureAuthenticationWorkspace(
      ed25519LeafCertificate: a, mldsa65LeafCertificate: b, rootCertificate: c,
      ed25519LeafSubject: d, mldsa65LeafSubject: e, chainWorkA: f, chainWorkB: g,
      mldsaWork: h)
  }

  var digestScratch = BootBlake3Scratch()
  var kernelDigestScratch = BootBlake3Scratch()
  var signer: BootSignerClass?
  let preparation = prepareMeasuredKernelBootOnSoC(
    platform: platform,
    processorHold: hold,
    selection: selection,
    archive: archive,
    layout: layout,
    cuts: cuts,
    entropyWord: {
      guard readTPMEntropy32(&tpm.pointee, into: &sample) else { return nil }
      var word: UInt64 = 0
      for index in 0..<8 { word |= UInt64(sample[index]) << UInt64(8 * index) }
      return word
    },
    memoryForPhysical: { base, bytes in
      guard base != 0, bytes > 0, bytes <= UInt64(Int.max), base <= UInt64.max - bytes
      else { return nil }
      return UnsafeMutableRawBufferPointer(
        start: UnsafeMutableRawPointer(bitPattern: UInt(base)), count: Int(bytes))
    },
    initialBootInfo: info,
    securityFloor: securityFloor,
    driverNames: UnsafeBufferPointer(driverName),
    scratch: scratch,
    digestScratch: &digestScratch,
    allowedKernelOptions: 0,
    flagBit: { _ in nil },
    archiveSignature: { bytes in
      guard let sizes = bootSignatureAuthenticationBufferSizes(envelope: signature),
        let buffers = workspace(sizes)
      else { return false }
      var scratch = BootBlake3Scratch()
      signer = verifyBootSetArchiveSignature(
        archive: PhysicalBytes(
          base: UInt64(UInt(bitPattern: bytes.baseAddress)), count: UInt64(bytes.count)),
        envelope: signature, revocations: revocations, at: chain.trustedUTC,
        transcriptScratch: transcript, digestScratch: &scratch, workspace: buffers,
        trustStore: enrolled)
      return signer != nil
    },
    measure: { bootSet, configuration in
      measureSoCBootSet(
        &tpm.pointee, state: &logState, log: log, bootSet: bootSet,
        configuration: configuration)
    },
    machine: ElfMachine.aarch64,
    currentTrain: train,
    architectureBaselineSupported: true,
    trustedFeatures: UnsafeRawBufferPointer(rebasing: features[..<featureBytes]),
    processVScale: bootVectorScale(machine: ElfMachine.aarch64),
    kernelAdmission: { kernel, notes in
      // Decision BO-052: the kernel's own signature, by the boot set's signer.
      guard let signer,
        let sizes = bootKernelAuthenticationBufferSizes(kernel: kernel, notes: notes),
        let buffers = workspace(sizes),
        let count = bootKernelSigningTranscriptBytes(kernel: kernel, notes: notes),
        let message = arenaState.pointee.bytes(count),
        let kernelSigner = authenticateBootKernelImage(
          kernel: kernel, notes: notes, revocations: revocations, at: chain.trustedUTC,
          transcriptScratch: message, digestScratch: &kernelDigestScratch,
          workspace: buffers, trustStore: enrolled)
      else { return false }
      return sameSignerClass(kernelSigner, signer)
    },
    afterAdmission: { admission in
      withUnsafeBytes(of: &floorName) { name in
        confirmedBootFloorAdvancePermitsBoot(
          advanceConfirmedBootFloor(
            for: admission, store: &store, port: &tpm.pointee,
            index: socSecurityFloorNVIndex, name: name,
            platformAuthorization: noAuthorization, incrementBudget: 4096))
      }
    })

  guard case .prepared(let boot) = preparation else {
    refusePreparation(console, preparation, &store, selection)
  }
  // Nothing after tarboot may advance the counter or redefine the indices.
  guard lockSoCPlatformHierarchy(&tpm.pointee) else {
    halt(console, "the TPM platform hierarchy could not be closed")
  }
  console.line("tarboot: kernel measured and installed")

  // Section 6.6: prove the live entry state, then leave.
  var state = InlineArray<3, UInt64>(repeating: 0)
  withUnsafeMutablePointer(to: &state) {
    $0.withMemoryRebound(to: UInt64.self, capacity: 3) { readEntryState($0) }
  }
  let tbib = boot.bootInformation.base
  let outcome = transferAArch64MeasuredKernel(
    handoff: boot.handoff,
    processorHold: hold,
    evidence: AArch64KernelEntryEvidence(
      currentEL: state[0], sctlrEL2: state[1], daif: state[2], x0: tbib, tbibPhysical: tbib),
    cacheCleanToPointOfCoherency: { range in
      cleanRange(range.lowerBound, range.upperBound - range.lowerBound)
      return true
    },
    transfer: { entry, block in enterKernel(entry, block) })
  _ = outcome
  halt(console, "the kernel entry state was refused")
}
