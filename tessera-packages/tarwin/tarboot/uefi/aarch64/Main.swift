import KCore
import Tarboot
import TarwinBoot
import TarwinSecurity

// tarboot as a PE32+ UEFI application for aarch64 (Tarwin.md sections 5, 6.2
// and 6.6; decision BO-057).
//
// Order: firmware tables and memory map; section 5.2 platform facts; every
// CPU from its own registers; platform admission; then the one composition
// `enterMeasuredKernelOnUEFI`: slot selection, boot set and signature,
// rollback floor, PCR 8/9, random placement, install, ExitBootServices,
// section 6.6 entry. A refusal before ExitBootServices prints its section 35
// code when one is defined and returns an error status to firmware, which
// moves on to its next boot option; after it, the CPU stops. tarboot never
// offers a shell and never reads a command.

@_silgen_name("tarboot_processor_evidence")
func readProcessorEvidence(_ words: UnsafeMutablePointer<UInt64>)
@_silgen_name("tarboot_entry_state")
func readEntryState(_ words: UnsafeMutablePointer<UInt64>)
@_silgen_name("tarboot_current_el")
func currentExceptionLevel() -> UInt64
@_silgen_name("tarboot_smc")
func secureMonitorCall(_ function: UInt64, _ a: UInt64, _ b: UInt64, _ c: UInt64) -> UInt64
@_silgen_name("tarboot_clean_range")
func cleanRange(_ base: UInt64, _ bytes: UInt64)
@_silgen_name("tarboot_discard_cached")
func discardCached(_ base: UInt64, _ bytes: UInt64)
@_silgen_name("tarboot_leave_translation")
func leaveTranslation()
@_silgen_name("tarboot_enter_kernel")
func enterKernel(_ entry: UInt64, _ tbib: UInt64) -> Never
@_silgen_name("tarboot_stop")
func stopProcessor() -> Never
@_silgen_name("tarboot_secondary_entry")
func secondaryProbeEntry() -> UInt64

/// The train this tarboot build belongs to (Tarwin 26.11.1).
let applicationTrain = (year: UInt8(26), month: UInt8(11), week: UInt8(1))

/// The positions section 7.6 draws the kernel's virtual base from: those of
/// a Tarwin kernel for this architecture.
let kernelPositions = KernelPositions(machine: ElfMachine.aarch64).unsafelyUnwrapped

/// Probe one powered-off CPU: start it at the register probe, wait for its
/// identification registers, and wait until PSCI reports it off again. The CPU writes with
/// its caches off, so every read here first drops the boot CPU's cached copy.
func probeSecondary(
  _ hardwareID: UInt64, words: UnsafeMutablePointer<UInt64>
) -> UnsafeBufferPointer<UInt64>? {
  let address = UInt64(UInt(bitPattern: words))
  for index in 0..<18 { words[index] = 0 }
  discardCached(address, 18 * 8)
  guard secureMonitorCall(0xc400_0004, hardwareID, 0, 0) == 1,
    secureMonitorCall(0xc400_0003, hardwareID, secondaryProbeEntry(), address) == 0
  else { return nil }
  var spins = 0
  while true {
    discardCached(address, 18 * 8)
    if words[17] == 1 { break }
    spins += 1
    guard spins < 50_000_000 else { return nil }
  }
  spins = 0
  while secureMonitorCall(0xc400_0004, hardwareID, 0, 0) != 1 {
    spins += 1
    guard spins < 50_000_000 else { return nil }
  }
  discardCached(address, 18 * 8)
  return UnsafeBufferPointer(start: words, count: 17)
}

func sameSignerClass(_ a: BootSignerClass, _ b: BootSignerClass) -> Bool {
  switch (a, b) {
  case (.tesseraRelease, .tesseraRelease), (.device, .device), (.developer, .developer),
    (.userPlatform, .userPlatform):
    return true
  default: return false
  }
}

/// Bytes of installed RAM the firmware memory map describes: every region
/// that is memory (not a device window, not reserved or unusable address
/// space, not persistent memory).
func installedMemoryBytes(_ regions: UnsafeBufferPointer<FirmwareRegion>) -> UInt64 {
  var total: UInt64 = 0
  for region in regions {
    switch region.type {
    case 1...7, 9, 10:
      let (sum, overflow) = total.addingReportingOverflow(region.length)
      total = overflow ? UInt64.max : sum
    default: break
    }
  }
  return total
}

/// The first section 5.2 requirement the observed facts miss, for the line
/// printed after TARWIN-B0004. Admission itself is `admitTarwinPlatform`.
func platformShortfall(_ facts: PlatformFacts) -> StaticString {
  if !facts.verified { return "Secure Boot is not enforcing" }
  if facts.firmwareMajor < 2 || (facts.firmwareMajor == 2 && facts.firmwareMinor < 9) {
    return "firmware is older than UEFI 2.9"
  }
  if facts.tableMajor < 6 || (facts.tableMajor == 6 && facts.tableMinor < 4) {
    return "ACPI is older than 6.4"
  }
  if !facts.iommuCoversAll { return "no IOMMU covers every DMA-capable device" }
  if !facts.protectedRoot || !facts.monotonicCounter || !facts.sealedStorage {
    return "no TPM 2.0 with Tarwin's slot state and rollback counter"
  }
  if !facts.entropySource { return "no hardware entropy source" }
  if facts.storageBytes == 0 { return "boot storage is not an NVMe namespace" }
  if facts.storageMajor < 1 || (facts.storageMajor == 1 && facts.storageMinor < 4) {
    return "boot storage is older than NVMe 1.4"
  }
  if facts.storageBytes < 256_000_000_000 { return "boot storage is smaller than 256 GB" }
  return "less than 16 GiB of memory"
}

let efiUnsupported = (UInt(1) << 63) | 3
let efiSecurityViolation = (UInt(1) << 63) | 26

/// Section 35, TARWIN-B0004: the machine lacks something section 5 makes
/// mandatory. Print the code and the reason, then hand back to firmware.
func refuseMachine(_ console: Console, _ reason: StaticString) -> UInt {
  console.diagnostic(.mandatoryHardwareMissing)
  console.reason(reason)
  return efiUnsupported
}

/// Loader working memory. A global because the signature closures that draw
/// from it may not capture a boxed variable: nothing in tarboot allocates.
nonisolated(unsafe) var arena = Arena(next: 0, end: 0)

func copied(_ name: some Any, into arena: inout Arena) -> UnsafeRawBufferPointer? {
  var name = name
  return withUnsafeBytes(of: &name) { bytes -> UnsafeRawBufferPointer? in
    guard let storage = arena.bytes(bytes.count) else { return nil }
    storage.copyMemory(from: bytes)
    return UnsafeRawBufferPointer(storage)
  }
}

@_cdecl("efi_main")
public func efiMain(_ image: UnsafeRawPointer?, _ system: UnsafeRawPointer?) -> UInt {
  let status = boot(image, system)
  // Only a boot that did not leave firmware comes back here: say that
  // tarboot is done before firmware moves to its next boot option.
  guard let image, let system else { return status }
  // Whatever firmware starts next must not be able to raise the
  // anti-rollback counter (decision BO-067). Without a TPM or the index
  // there is nothing to close.
  if let firmware = FirmwareBootServices(image: image, system: system),
    var name = firmwareSecurityFloorNVName()
  {
    _ = withUnsafeBytes(of: &name) {
      firmware.lockSecurityVersionFloor(index: socSecurityFloorNVIndex, name: $0)
    }
  }
  Console(system: system).line("tarboot: stopped")
  return status
}

/// The boot sequence. Returns, with the status for firmware, only while boot
/// services are still up; past ExitBootServices it ends in the kernel or
/// stops the processor.
func boot(_ image: UnsafeRawPointer?, _ system: UnsafeRawPointer?) -> UInt {
  guard let image, let system, let firmware = FirmwareBootServices(image: image, system: system)
  else { return efiUnsupported }
  let console = Console(system: system)
  console.line("tarboot")
  // All working memory is loader pages: the memory map, its decoded regions
  // and the processor inventory outlive ExitBootServices.
  guard let work = firmware.reserveLoaderPages(4096) else { return efiUnsupported }
  arena = Arena(next: work.base, end: work.base + work.length)
  guard let map = arena.bytes(1 << 17, alignment: 4096),
    var regions = arena.array(FirmwareRegion.self, 2048),
    let words = arena.array(UInt64.self, 18)?.baseAddress,
    let identify = arena.bytes(8192, alignment: 4096),
    let seedProbe = arena.bytes(64),
    let inventoryScratch = arena.array(FirmwareProcessor.self, 4096),
    let slotName = socProtectedSlotNVName(), let floorName = firmwareSecurityFloorNVName(),
    let slotNameBytes = copied(slotName, into: &arena),
    let floorNameBytes = copied(floorName, into: &arena)
  else { return efiUnsupported }
  let none = UnsafeRawBufferPointer(start: UnsafeRawPointer(system), count: 0)

  // Section 5.2: firmware, tables, IOMMU, root of trust, memory, storage,
  // entropy, each observed here and none assumed.
  guard let mode = firmware.firmwareBootMode() else {
    return refuseMachine(console, "Secure Boot state is unreadable")
  }
  guard let tables = firmware.locateTables(), tables.rsdp != 0,
    let regionCount = firmware.memoryMapSnapshot(map: map, into: &regions), regionCount > 0
  else { return refuseMachine(console, "no ACPI tables or memory map") }
  let snapshot = UnsafeBufferPointer(rebasing: regions[..<regionCount])
  guard let acpi = firmwareACPIVersion(tables, in: snapshot) else {
    return refuseMachine(console, "no ACPI version")
  }
  // Firmware closed the platform hierarchy before starting this application:
  // the counter is the index its own password writes (decision BO-067).
  let floor = firmware.securityVersionFloor(
    index: socSecurityFloorNVIndex, name: floorNameBytes, writer: .indexUntilLocked)
  let opened = firmware.protectedSlotStore(
    index: socProtectedSlotNVIndex, name: slotNameBytes, authorization: none)
  let entropy = firmware.readBootSeed(into: seedProbe, scratch: map)
  let storage = firmwareBootStorage(
    image: image, system: system,
    scratch: identify)
  let facts = PlatformFacts(
    mobile: false, uefi: true, verified: mode.secureBoot && !mode.setupMode,
    firmwareMajor: UInt16(mode.revision >> 16),
    firmwareMinor: UInt16((mode.revision & 0xffff) / 10),
    tableMajor: UInt16(acpi.major), tableMinor: UInt16(acpi.minor),
    iommuCoversAll: firmwareIOMMUCoversAllDevices(tables, in: snapshot),
    protectedRoot: opened != nil, monotonicCounter: floor != nil,
    sealedStorage: opened != nil, entropySource: entropy,
    memoryBytes: installedMemoryBytes(snapshot),
    storageBytes: storage?.bytes ?? 0, nvme: storage?.nvme ?? true,
    storageMajor: storage?.major ?? 0, storageMinor: storage?.minor ?? 0)

  // Section 5.1: every CPU is admitted from its own registers. Tarwin
  // runs at EL2, so PSCI is reached by SMC and never by HVC.
  guard currentExceptionLevel() == 8 else {
    return refuseMachine(console, "not entered at EL2")
  }
  guard let conduit = armPSCIConduit(tables, in: snapshot), conduit == .smc else {
    return refuseMachine(console, "PSCI is not reachable by SMC")
  }
  guard
    let processorCount = firmwareProcessors(
      tables, family: .arm64, in: snapshot, into: inventoryScratch), processorCount > 0
  else { return refuseMachine(console, "no processor inventory") }
  let inventory = UnsafeBufferPointer(rebasing: inventoryScratch[..<processorCount])
  let psciVersion = UInt32(truncatingIfNeeded: secureMonitorCall(0x8400_0000, 0, 0, 0))
  var intersection = CpuIntersection(count: 0, common: 0, refused: false)
  readProcessorEvidence(words)
  let bootHardwareID = words[11] & 0xff_00ff_ffff
  guard
    let bootCPU = admitAArch64ProcessorEvidence(UnsafeBufferPointer(start: words, count: 17)),
    addProcessor(&intersection, mandatory: bootCPU.mandatory, optional: bootCPU.optionalFeatures)
  else { return refuseMachine(console, "the boot CPU lacks a mandatory feature") }
  for processor in inventory where processor.hardwareID != bootHardwareID {
    guard let evidence = probeSecondary(processor.hardwareID, words: words) else {
      return refuseMachine(console, "a CPU did not report its features")
    }
    guard let secondary = admitAArch64ProcessorEvidence(evidence),
      addProcessor(
        &intersection, mandatory: secondary.mandatory, optional: secondary.optionalFeatures)
    else { return refuseMachine(console, "a CPU lacks a mandatory feature") }
  }
  guard let platform = admitTarwinPlatform(facts: facts, processors: intersection),
    var store = opened, let storage
  else { return refuseMachine(console, platformShortfall(facts)) }
  console.line("tarboot: platform admitted")

  // Enrolled trust material and working memory for signature checking.
  let roots = enrolledTrust()
  guard let revocations = RevocationWireList(roots.revocations) else {
    return refuseMachine(console, "no revocation list")
  }
  guard
    let now = trustedBootUTC(
      firmwareClock: firmwareClockUTC(system: system),
      trainYear: applicationTrain.year, trainMonth: applicationTrain.month)
  else { return efiUnsupported }
  func enrolled(_ root: UnsafeRawBufferPointer) -> BootSignerClass? {
    socEnrolledSignerClass(root: root, release: roots.release, platform: roots.platform)
  }
  func workspace(_ sizes: BootSignatureAuthenticationBufferSizes)
    -> BootSignatureAuthenticationWorkspace?
  {
    guard let a = arena.bytes(sizes.ed25519LeafCertificateBytes),
      let b = arena.bytes(sizes.mldsa65LeafCertificateBytes),
      let c = arena.bytes(sizes.rootCertificateBytes),
      let d = arena.bytes(sizes.ed25519LeafSubjectBytes),
      let e = arena.bytes(sizes.mldsa65LeafSubjectBytes),
      let f = arena.bytes(sizes.chainWorkBytes),
      let g = arena.bytes(sizes.chainWorkBytes),
      let h = arena.array(Int32.self, 2048)
    else { return nil }
    return BootSignatureAuthenticationWorkspace(
      ed25519LeafCertificate: a, mldsa65LeafCertificate: b, rootCertificate: c,
      ed25519LeafSubject: d, mldsa65LeafSubject: e, chainWorkA: f, chainWorkB: g,
      mldsaWork: h)
  }
  guard let scratch = arena.bytes(8192),
    let transcript = arena.bytes(bootSetSigningTranscriptBytes),
    let archivePath = arena.array(UInt16.self, 64),
    let signaturePath = arena.array(UInt16.self, 64),
    let handles = arena.bytes(4096),
    let train = LoaderTrainVersion(
      year: applicationTrain.year, month: applicationTrain.month,
      week: applicationTrain.week),
    let features = arena.bytes(max(baselineCPUFeatureSetByteCount(ElfMachine.aarch64), 1)),
    let featureBytes = writeBaselineCPUFeatureSet(ElfMachine.aarch64, into: features),
    let driverName = arena.array(UnsafeRawBufferPointer.self, 1)
  else { return efiUnsupported }
  // The boot driver this machine needs is the one for the storage the
  // boot set was read from.
  let nvmeName: StaticString = "drivers/nvme"
  let ufsName: StaticString = "drivers/ufs"
  let chosenName = storage.nvme ? nvmeName : ufsName
  driverName.initializeElement(
    at: 0,
    to: UnsafeRawBufferPointer(
      start: chosenName.utf8Start, count: chosenName.utf8CodeUnitCount))

  var info = emptyBootInfo()
  info.year = applicationTrain.year
  info.month = applicationTrain.month
  info.week = applicationTrain.week

  var digestScratch = BootBlake3Scratch()
  var kernelDigestScratch = BootBlake3Scratch()
  var signer: BootSignerClass?
  var hold: SecondaryProcessorHold?
  let outcome =
    enterMeasuredKernelOnUEFI(
      firmware: firmware,
      platform: platform,
      protectedStore: &store,
      initialBootInfo: info,
      positions: kernelPositions,
      eventLogPages: 64,
      map: map,
      regions: &regions,
      archivePathScratch: archivePath,
      signaturePathScratch: signaturePath,
      handleScratch: handles,
      securityFloorIndex: socSecurityFloorNVIndex,
      securityFloorName: floorNameBytes,
      platformAuthorization: none,
      securityFloorWriter: .indexUntilLocked,
      floorIncrementBudget: 4096,
      driverNames: UnsafeBufferPointer(driverName),
      authenticationScratch: scratch,
      digestScratch: &digestScratch,
      allowedKernelOptions: 0,
      flagBit: { _ in nil },
      archiveSignature: { archive, signature in
        guard let sizes = bootSignatureAuthenticationBufferSizes(envelope: signature),
          let buffers = workspace(sizes)
        else { return false }
        var scratch = BootBlake3Scratch()
        signer = verifyBootSetArchiveSignature(
          archive: MemoryBytes(archive), envelope: signature, revocations: revocations,
          at: now, transcriptScratch: transcript, digestScratch: &scratch,
          workspace: buffers, trustStore: enrolled)
        return signer != nil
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
          let message = arena.bytes(count),
          let kernelSigner = authenticateBootKernelImage(
            kernel: kernel, notes: notes, revocations: revocations, at: now,
            transcriptScratch: message, digestScratch: &kernelDigestScratch,
            workspace: buffers, trustStore: enrolled)
        else { return false }
        return sameSignerClass(kernelSigner, signer)
      },
      refusedBootSet: { charge in
        guard charge == .restart else { return }
        console.reason("the boot set was refused; restarting to select again")
        coldReset(system: system)
      },
      processorHold: {
        // Boot services are gone: leave firmware's translation first, so
        // the hold and the entry state are sampled as the kernel finds them.
        leaveTranslation()
        guard
          let held = admitAArch64SecondaryCPUHold(
            inventory: inventory, bootHardwareID: bootHardwareID,
            packedPSCIVersion: psciVersion,
            powerState: {
              PSCIProcessorPowerState(rawValue: secureMonitorCall(0xc400_0004, $0, 0, 0))
            })
        else { return nil }
        hold = .aarch64(held)
        return hold
      },
      enterKernel: { handoff in
        guard let hold else { return false }
        var state = InlineArray<3, UInt64>(repeating: 0)
        withUnsafeMutablePointer(to: &state) {
          $0.withMemoryRebound(to: UInt64.self, capacity: 3) { readEntryState($0) }
        }
        let tbib = handoff.tbibPhysical
        _ = transferAArch64MeasuredKernel(
          handoff: handoff,
          processorHold: hold,
          evidence: AArch64KernelEntryEvidence(
            currentEL: state[0], sctlrEL2: state[1], daif: state[2], x0: tbib,
            tbibPhysical: tbib),
          cacheCleanToPointOfCoherency: { range in
            cleanRange(range.lowerBound, range.upperBound - range.lowerBound)
            return true
          },
          transfer: { entry, block in enterKernel(entry, block) })
        return false
      })

  // Reaching here means no kernel was entered.
  switch outcome {
  case .firmwareExitFailed, .handoffPublicationRefused, .processorHoldUnavailable,
    .kernelEntryFailed, .entered:
    // Boot services are gone or their state is uncertain: nothing can
    // be returned to. A later boot selects again from protected state.
    stopProcessor()
  case .firmwareUnsupported:
    return refuseMachine(
      console, "firmware is below UEFI 2.9, ACPI 6.4 or Secure Boot is off")
  case .authenticationRefused, .rollback, .slotMismatch, .nativeImageRefused:
    console.reason("the boot set was refused")
    return efiSecurityViolation
  default:
    console.reason("no kernel could be prepared")
    return efiUnsupported
  }
}
