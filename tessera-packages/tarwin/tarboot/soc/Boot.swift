import KCore
import Tarboot
import TarwinBoot
import TarwinSecurity

// tarboot as a raw payload for SoC boot chains (Tarwin.md sections 5.2 and
// 6.2; decisions BO-051, BO-053, BO-054, BO-055, BO-068, BO-080, BO-081, BO-082).
//
// Order: console; chain declarations; memory; root of trust and entropy;
// every CPU; platform admission; protected slot selection; signature;
// rollback floor; PCR 8/9; random placement; install; section 6.6 entry.
// Any refusal prints its reason and halts: tarboot never offers a shell.
//
// This file is the sequence every architecture shares. What differs lives in
// <architecture>/Main.swift, which supplies `payloadMachine`,
// `admitMachineProcessors`, `holdSecondaryProcessors`, `resetMachine` and
// `enterMeasuredKernel`, and in <architecture>/Entry.S.

@_silgen_name("tarboot_stop")
func stopProcessor() -> Never

/// The train this tarboot build belongs to (Tarwin 26.11.1).
let payloadTrain = (year: UInt8(26), month: UInt8(11), week: UInt8(1))

/// Bytes the handed-over device tree can grow by when the boot set's
/// overlays are merged; also the largest overlay accepted (BO-070).
let deviceTreeOverlayRoom = bootDeviceTreeOverlayRoom

/// The positions section 7.6 draws the kernel's virtual base from: those of
/// a Tarwin kernel for this architecture.
let kernelPositions = KernelPositions(machine: payloadMachine).unsafelyUnwrapped

/// Every CPU of the machine, admitted from its own evidence (section 5.1).
struct MachineProcessors {
  /// What all CPUs have in common.
  var intersection: CpuIntersection
  let inventory: UnsafeBufferPointer<FirmwareProcessor>
  let bootHardwareID: UInt64
}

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
  resetMachine()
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
  case .handoffEvidenceUnavailable: halt(console, "boot evidence is unavailable")
  case .processorHoldUnavailable: halt(console, "secondary CPUs are not held")
  case .selectionUnavailable: halt(console, "slot selection is unavailable")
  case .slotMismatch:
    rejectBootSet(console, "the boot set is signed for another slot", &store, selection)
  case .securityFloorUnavailable: halt(console, "the anti-rollback counter is unreadable")
  case .securityFloorAdvanceFailed: halt(console, "the anti-rollback counter did not advance")
  case .nativeImageRefused(_):
    rejectBootSet(console, "a boot set image was refused", &store, selection)
  case .measurementFailed: halt(console, "measured boot failed")
  case .kernelGeometryRefused(_):
    rejectBootSet(console, "the kernel image geometry was refused", &store, selection)
  case .kernelPlacementUnavailable: halt(console, "no memory for the kernel")
  case .deviceTreeOverlayRefused:
    rejectBootSet(console, "a device-tree overlay does not apply to this platform", &store, selection)
  default: halt(console, "the kernel could not be prepared")
  }
}

/// Count the memory inventory entries of one immutable tree without sizing
/// the payload to a fixed small machine shape. The tree is read again by
/// `discoverSoCMemoryInventory`, which validates every entry into the exact
/// storage this count reserves.
struct CountingMemoryBankSink: MemoryBankSink {
  var bankCount = 0
  var reservationCount = 0

  mutating func bank(_ base: UInt64, length: UInt64) -> Bool {
    bankCount += 1
    return true
  }

  mutating func reserve(_ base: UInt64, length: UInt64) -> Bool {
    reservationCount += 1
    return true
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

  let console = Console(tree)
  console.line("tarboot: raw payload")

  // Section 5.2: what the verified chain declares, and what is observed.
  guard let chain = socChainEvidence(tree) else {
    refuseMachine(console, "the boot chain supplied no platform declarations")
  }
  // Real firmware does not shape its memory inventory to an arbitrary small
  // node limit. Count the immutable tree first, then reserve exactly its
  // bank and reservation storage; the extra reservation slot is the event
  // log joined below. Discovery validates the tree again into that storage.
  var inventoryCount = CountingMemoryBankSink()
  guard stageMemoryBanks(tree, sink: &inventoryCount), inventoryCount.bankCount > 0,
    inventoryCount.reservationCount < Int.max,
    let banks = arenaState.pointee.array(SoCMemorySpan.self, inventoryCount.bankCount),
    let reservations = arenaState.pointee.array(
      SoCMemorySpan.self, inventoryCount.reservationCount + 1),
    let inventory = discoverSoCMemoryInventory(
      deviceTree: tree, pageSize: 4096, banks: banks,
      reservations: UnsafeMutableBufferPointer(
        rebasing: reservations[..<inventoryCount.reservationCount]))
  else { refuseMachine(console, "the device tree describes no usable memory") }
  // Sections 6.6 and 28.4, decision BO-081: the memory the chain keeps
  // across a warm reset for the kernel's panic record, if it keeps any.
  var panicRecord: SoCMemorySpan?
  switch socPanicRecordRegion(tree) {
  case .none: break
  case .region(let region): panicRecord = region
  case .malformed: halt(console, "the panic record region is malformed")
  }
  if let region = panicRecord {
    var inMemory = false
    for index in 0..<inventory.bankCount
    where region.base >= banks[index].base
      && region.base - banks[index].base <= banks[index].length
      && region.length <= banks[index].length - (region.base - banks[index].base)
    { inMemory = true }
    if !inMemory { halt(console, "the panic record region is not memory") }
  }
  // Section 6.6, decision BO-082: the framebuffer the chain left configured,
  // described to the kernel only when the map keeps it out of usable memory.
  var framebuffer: SoCFramebuffer?
  if let declared = socFramebuffer(tree),
    socFramebufferIsKeptFromMemory(
      declared.aperture,
      banks: UnsafeBufferPointer(rebasing: banks[..<inventory.bankCount]),
      reservations: UnsafeBufferPointer(rebasing: reservations[..<inventory.reservationCount]))
  {
    framebuffer = declared
  }
  var memoryBytes: UInt64 = 0
  for index in 0..<inventory.bankCount { memoryBytes += banks[index].length }

  // Section 5.2's IOMMU fact is still the verified chain's declaration, but
  // it is no longer blind text: the payload independently validates every
  // explicit DMA/IOMMU binding in the immutable tree. A positive DMA device
  // without a valid binding, or a binding the fixed scratch cannot even
  // represent, contradicts `tarwin,iommu-covers-all` before platform facts
  // are composed. Trees that declare no positive DMA master still need the
  // chain declaration because device trees do not architecturally enumerate
  // every DMA-capable device.
  guard let iommuCapacity = countSoCDeviceTreeIOMMUObservationCapacity(tree),
    let iommuNodes = arenaState.pointee.array(
      SoCIOMMUObservationNode.self, iommuCapacity.nodes),
    let iommuOrdering = arenaState.pointee.array(Int.self, iommuCapacity.nodes),
    let iommuMapRows = arenaState.pointee.array(
      SoCIOMMUMapRowObservation.self, max(iommuCapacity.mapRows, 1))
  else { refuseMachine(console, "the device tree cannot supply IOMMU evidence") }
  let iommuObservation = observeSoCDeviceTreeIOMMUBindings(
    tree, nodes: iommuNodes, ordering: iommuOrdering, mapRows: iommuMapRows)
  if chain.iommuCoversAll && soCIOMMUObservationContradictsCoverage(iommuObservation) {
    refuseMachine(console, "the device tree contradicts IOMMU coverage")
  }

  let root = PayloadRoot.open(tree, console, arenaState)
  var sample = InlineArray<32, UInt8>(repeating: 0)
  let entropySource = root.entropy32(into: &sample)

  // Section 5.1: every CPU is admitted from its own evidence. Section 5.2's
  // root-of-trust rows are evidence too: read the exact rollback counter and
  // sealed slot object before issuing the platform token instead of inferring
  // them from a transport that merely started.
  let securityFloor = root.securityFloor()
  let sealedStorage = root.sealedStorageEvidence()
  let processors = admitMachineProcessors(tree, console, arenaState)
  let facts = socPlatformFacts(
    chain: chain, memoryBytes: memoryBytes, rootOfTrust: true,
    monotonicCounter: securityFloor != nil, sealedStorage: sealedStorage,
    entropySource: entropySource)
  if let refusal = tarwinPlatformAdmissionRefusal(
    facts: facts, processors: processors.intersection)
  {
    refuseMachine(console, platformAdmissionRefusalReason(refusal))
  }
  guard let platform = admitTarwinPlatform(facts: facts, processors: processors.intersection)
  else { refuseMachine(console, "the platform does not meet section 5.2") }
  let hold = holdSecondaryProcessors(processors, console)
  console.line("tarboot: platform admitted")

  // Section 6.5: protected slot selection, with the try already spent.
  guard var store = root.slotStore(), let objects = socBootObjects(tree)
  else { halt(console, "protected slot state or boot objects unavailable") }
  let before = store.read()
  // Section 6.2 rule 3: the key combination, which the chain reads from the
  // device's keys (decision BO-078), selects recovery whatever the slot
  // state says, and so is no fallback from the active slot.
  let selection = selectProtectedBootSlot(&store, recoveryRequested: chain.recoveryKey)
  if let fallback = bootDiagnostic(
    forSelection: selection, before: chain.recoveryKey ? nil : before)
  {
    console.diagnostic(fallback)
  }
  guard let object = socBootObject(objects, for: selection) else {
    rejectBootSet(console, "no boot set for the selected slot", &store, selection)
  }
  let archive = physical(object.archive)
  let signature = physical(object.signature)

  // Boot information the kernel receives; preparation fills the rest.
  var info = emptyBootInfo()
  info.year = payloadTrain.year
  info.month = payloadTrain.month
  info.week = payloadTrain.week
  if let panicRecord {
    info.panicRecord = previousPanicRecordAddress(
      region: panicRecord.base,
      firstByte: PhysicalBytes(base: panicRecord.base, count: 1).byteAt(0))
  }
  if let framebuffer {
    info.framebuffer = framebuffer.base
    info.width = UInt32(framebuffer.mode.width)
    info.height = UInt32(framebuffer.mode.height)
    info.stride = UInt32(framebuffer.mode.stride)
    info.format = framebuffer.mode.format
    if let pixels = UnsafeMutableRawPointer(bitPattern: UInt(framebuffer.base)) {
      // Section 6.6, decision BO-091: the static splash is already on the
      // panel while the boot set is verified and measured.
      _ = drawBootSplash(
        mapped: UnsafeMutableRawBufferPointer(
          start: pixels, count: framebuffer.mode.byteCount),
        mode: framebuffer.mode)
    }
  }
  // The kernel receives a copy of the chain's tree in loader memory, with
  // room behind it for the boot set's device-tree overlays (section 6.3).
  // The chain's totalsize is hostile input until the whole tree validates.
  // Bound it before conversion to Int or rounding: either operation on an
  // unchecked value could trap or wrap before this halt path ran.
  guard treeBytes <= UInt64(Int.max - deviceTreeOverlayRoom - 4095),
    let treeCapacityExtent = soCMemorySpanRoundedOutward(
      SoCMemorySpan(base: 0, length: treeBytes + UInt64(deviceTreeOverlayRoom)),
      alignment: 4096),
    treeCapacityExtent.length <= UInt64(Int.max)
  else { halt(console, "the device tree cannot be copied") }
  let treeCapacity = Int(treeCapacityExtent.length)
  guard
    let handedTree = arenaState.pointee.bytes(treeCapacity, alignment: 4096),
    let overlayScratch = arenaState.pointee.bytes(
      deviceTreeOverlayRoom + deviceTreeOverlayPathBytes),
    openDeviceTree(
      UnsafeRawBufferPointer(
        start: UnsafeRawPointer(bitPattern: UInt(treeAddress)), count: Int(treeBytes)),
      into: handedTree) != nil
  else { halt(console, "the device tree cannot be copied") }
  let handedTreeSpan = SoCMemorySpan(
    base: UInt64(UInt(bitPattern: handedTree.baseAddress)), length: UInt64(treeCapacity))
  info.deviceTree = handedTreeSpan.base
  // Section 6.6, decision BO-077: developer mode is the chain's statement or
  // the protected object's; it is measured with the boot set below.
  let developerMode = chain.developerMode || (before?.developerMode ?? false)
  info.security = bootSecurityState(
    chain.verifiedBoot ? 1 : 0, debugImage: false, developerMode: developerMode,
    standardInstallation: false)
  guard let seed = arenaState.pointee.bytes(64) else { halt(console, "out of working memory") }
  for half in 0..<2 {
    guard root.entropy32(into: &sample) else {
      halt(console, "no boot entropy")
    }
    for index in 0..<32 { seed[half * 32 + index] = sample[index] }
  }
  guard transferBootEntropy(&info, seed: seed) else { halt(console, "no boot entropy") }
  guard let log = arenaState.pointee.bytes(4096, alignment: 4096), var logState = beginSoCEventLog(log),
    let bootInformation = arenaState.pointee.bytes(16384, alignment: 4096)
  else { halt(console, "out of working memory") }
  info.logAddress = UInt64(UInt(bitPattern: log.baseAddress))
  info.logSize = socBootEventLogBytes(developerMode: developerMode)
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
  guard let normalized = normalizeSoCPinnedSpans(pinned, count: pinnedCount, pageSize: 4096)
  else { halt(console, "the memory layout is unusable") }
  // Memory-map composition sizes its cut scratch from the memory inventory,
  // not from a fixed small machine shape. Placement itself is a constant-memory
  // sweep. The kernel extent is always present when the map is written; the
  // panic record may be.
  guard reservationCount < Int.max / 2 - 16 else { halt(console, "the memory layout is unusable") }
  let mapCutCount = 2 * (reservationCount + 3) + 4 + (panicRecord == nil ? 0 : 2)
  guard let cuts = arenaState.pointee.array(UInt64.self, mapCutCount),
    let scratch = arenaState.pointee.bytes(8192),
    let transcript = arenaState.pointee.bytes(bootSetSigningTranscriptBytes),
    let revocations = RevocationWireList(physical(chain.revocations)),
    let train = LoaderTrainVersion(
      year: payloadTrain.year, month: payloadTrain.month, week: payloadTrain.week),
    let features = arenaState.pointee.bytes(max(
      admittedCPUFeatureSetByteCount(
        machine: payloadMachine,
        commonOptionalFeatures: platform.commonOptionalFeatures), 1)),
    let featureBytes = writeAdmittedCPUFeatureSet(
      machine: payloadMachine,
      commonOptionalFeatures: platform.commonOptionalFeatures,
      into: features),
    let driverName = arenaState.pointee.array(UnsafeRawBufferPointer.self, 1)
  else { halt(console, "boot inputs unavailable") }
  guard let archivePages = soCMemorySpanRoundedOutward(object.archive, alignment: 4096)
  else { halt(console, "the memory layout is unusable") }
  let layout = SoCBootMemoryLayout(
    memoryBanks: UnsafeBufferPointer(rebasing: banks[..<inventory.bankCount]),
    reservations: UnsafeBufferPointer(rebasing: reservations[..<reservationCount]),
    pinned: UnsafeBufferPointer(rebasing: pinned[..<normalized]),
    deviceTree: handedTreeSpan,
    bootSet: archivePages,
    bootInformation: SoCMemorySpan(
      base: UInt64(UInt(bitPattern: bootInformation.baseAddress)), length: 16384),
    pageSize: 4096,
    positions: kernelPositions,
    panicRecord: panicRecord)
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
      guard root.entropy32(into: &sample) else { return nil }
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
    // Section 6.3: what the signature verified just before allows. The
    // closure runs at configuration parsing, after verification, when the
    // signer class is known; an unverified set parses nothing.
    allowedKernelOptions: { allowedBootKernelOptions(signer: signer) },
    flagBit: { name in bootFlagBit(name, signer: signer) },
    archiveSignature: { bytes in
      guard let sizes = bootSignatureAuthenticationBufferSizes(envelope: signature),
        let buffers = workspace(sizes)
      else { return nil }
      var scratch = BootBlake3Scratch()
      signer = verifyBootSetArchiveSignature(
        archive: PhysicalBytes(
          base: UInt64(UInt(bitPattern: bytes.baseAddress)), count: UInt64(bytes.count)),
        envelope: signature, revocations: revocations, at: chain.trustedUTC,
        transcriptScratch: transcript, digestScratch: &scratch, workspace: buffers,
        trustStore: enrolled)
      return signer
    },
    measure: { bootSet, configuration in
      root.measure(
        state: &logState, log: log, bootSet: bootSet, configuration: configuration,
        developerMode: developerMode)
    },
    machine: payloadMachine,
    currentTrain: train,
    architectureBaselineSupported: true,
    trustedFeatures: UnsafeRawBufferPointer(rebasing: features[..<featureBytes]),
    processVScale: bootVectorScale(machine: payloadMachine),
    nativeImageAdmission: { _, image, notes in
      // Section 7.1 for every early native image: its own embedded proof.
      // The archive signature proves membership, never certificate-chain
      // enrollment, revocation or the hybrid signatures of the member.
      guard let sizes = bootKernelAuthenticationBufferSizes(kernel: image, notes: notes),
        let buffers = workspace(sizes),
        let count = bootKernelSigningTranscriptBytes(kernel: image, notes: notes),
        let message = arenaState.pointee.bytes(count)
      else { return nil }
      return authenticateBootNativeImage(
        image: image, notes: notes, revocations: revocations, at: chain.trustedUTC,
        transcriptScratch: message, digestScratch: &kernelDigestScratch,
        workspace: buffers, trustStore: enrolled)
    },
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
      root.advanceFloor(for: admission, store: &store)
    },
    standardInstallation: { bootIsStandardInstallation(signer: signer) },
    overlayScratch: overlayScratch)

  guard case .prepared(let boot) = preparation else {
    refusePreparation(console, preparation, &store, selection)
  }
  // Decision BO-095 bit 0: a boot set signed for headless or manufacturing
  // contexts suppresses the splash. The bit is signed evidence, so it is
  // known only now that the set is authenticated, measured and installed;
  // a suppressed boot erases the mark before control leaves tarboot.
  if bootSplashSuppressed(options: boot.bootInfo.options), let framebuffer,
    let pixels = UnsafeMutableRawPointer(bitPattern: UInt(framebuffer.base))
  {
    _ = eraseBootSplash(
      mapped: UnsafeMutableRawBufferPointer(start: pixels, count: framebuffer.mode.byteCount),
      mode: framebuffer.mode)
  }
  guard root.close() else { halt(console, "the root of trust could not be closed") }
  console.line("tarboot: kernel measured and installed")

  // Section 6.6: prove the live entry state, then leave.
  enterMeasuredKernel(boot.handoff, hold: hold, tbib: boot.bootInformation.base)
  halt(console, "the kernel entry state was refused")
}
