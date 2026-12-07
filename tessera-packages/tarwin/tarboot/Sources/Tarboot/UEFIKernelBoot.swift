import KCore
import TarwinBoot

/// Number of whole UEFI pages needed for a TBIB page plus the largest memory
/// map that can result from a firmware-map snapshot bounded by
/// `regionCapacity` descriptors. The four pinned extents (boot set, boot
/// information, kernel and panic record) each add at most their start and end
/// as output boundaries, however many input descriptors they cross: at most
/// two emitted descriptors per extent. Overflow or a zero-capacity snapshot is
/// not a bootable handoff geometry.
func uefiHandoffPageCount(regionCapacity: Int) -> UInt? {
  guard regionCapacity > 0, regionCapacity <= (Int.max - 4096) / 32 - 8 else { return nil }
  let mapBytes = 32 * (regionCapacity + 8)
  let bytes = 4096 + mapBytes
  let pages = bytes / 4096 + (bytes % 4096 == 0 ? 0 : 1)
  guard pages <= UInt.max else { return nil }
  return UInt(pages)
}

/// Number of whole nonzero 4 KiB UEFI pages needed to hold `bytes`, or nil
/// when the result cannot be represented by the firmware page-count type.
func uefiWholePageCount(bytes: UInt64) -> UInt? {
  guard bytes > 0 else { return nil }
  let pages = bytes / 4096 + (bytes % 4096 == 0 ? 0 : 1)
  guard pages <= UInt64(UInt.max >> 12) else { return nil }
  return UInt(pages)
}

#if arch(arm64) || arch(riscv64) || (arch(x86_64) && (os(Windows) || TARBOOT_EFI_PE_COFF))

  /// A loader-page copy of firmware's flattened device tree with the admitted
  /// boot set's overlays merged. The pages are never released: after
  /// ExitBootServices their LoaderData extent is reserved memory in the handoff
  /// map, and TBIB names the copy rather than firmware's original tree.
  private struct UEFIDeviceTreeCopy: ~Copyable {
    let pages: FirmwareBootServices.LoaderPages
    let bytes: Int

    init(pages: consuming FirmwareBootServices.LoaderPages, bytes: Int) {
      self.pages = pages
      self.bytes = bytes
    }
  }

  /// Copy `source` into fresh loader pages with decision BO-070's fixed room
  /// behind it and merge every authenticated overlay of `measured` in boot-set
  /// order. The copy happens only after the archive was authenticated, floor-
  /// checked and measured; the caller uses it before the first kernel image
  /// byte is installed. Nil refuses this boot attempt. Scratch pages are
  /// released when the merge succeeds; the tree pages deliberately are not.
  @unsafe private func copyUEFIDeviceTreeWithOverlays(
    firmware: borrowing FirmwareBootServices,
    source: UnsafeRawBufferPointer,
    measured: MeasuredBootSet,
    archive: UnsafeRawBufferPointer
  ) -> UEFIDeviceTreeCopy? {
    let overlays = measured.bootSet.inventory.deviceTreeOverlayCount
    guard overlays > 0, source.count > 0,
      source.count <= Int.max - bootDeviceTreeOverlayRoom - 4095
    else { return nil }
    let storageBytes = source.count + bootDeviceTreeOverlayRoom
    let scratchBytes = bootDeviceTreeOverlayRoom + deviceTreeOverlayPathBytes
    guard let treePageCount = uefiWholePageCount(bytes: UInt64(storageBytes)),
      let scratchPageCount = uefiWholePageCount(bytes: UInt64(scratchBytes)),
      let treePages = firmware.reserveLoaderPages(treePageCount)
    else { return nil }
    guard treePages.length <= UInt64(Int.max),
      let treeBase = UnsafeMutableRawPointer(bitPattern: UInt(treePages.base))
    else {
      _ = firmware.releaseLoaderPages(treePages)
      return nil
    }
    guard let scratchPages = firmware.reserveLoaderPages(scratchPageCount) else {
      _ = firmware.releaseLoaderPages(treePages)
      return nil
    }
    guard scratchPages.length <= UInt64(Int.max),
      let scratchBase = UnsafeMutableRawPointer(bitPattern: UInt(scratchPages.base))
    else {
      _ = firmware.releaseLoaderPages(scratchPages)
      _ = firmware.releaseLoaderPages(treePages)
      return nil
    }
    let storage = UnsafeMutableRawBufferPointer(start: treeBase, count: Int(treePages.length))
    let scratch = UnsafeMutableRawBufferPointer(start: scratchBase, count: Int(scratchPages.length))
    guard openDeviceTree(source, into: storage) != nil else {
      _ = firmware.releaseLoaderPages(scratchPages)
      _ = firmware.releaseLoaderPages(treePages)
      return nil
    }

    guard mergeMeasuredBootSetDeviceTreeOverlays(
      measured, archive: archive, into: storage, scratch: scratch)
    else {
      _ = firmware.releaseLoaderPages(scratchPages)
      _ = firmware.releaseLoaderPages(treePages)
      return nil
    }
    // The scratch is loader work memory only. Whether firmware accepts the
    // release or not, nothing names it after boot services exit; the tree copy
    // remains pinned by design.
    _ = firmware.releaseLoaderPages(scratchPages)
    guard let bytes = deviceTreeByteCount(UnsafeRawBufferPointer(storage)), bytes <= storage.count
    else {
      _ = firmware.releaseLoaderPages(treePages)
      return nil
    }
    return UEFIDeviceTreeCopy(pages: consume treePages, bytes: bytes)
  }

  /// Page-owned selected archive and detached signature bytes. The signature
  /// remains pinned for authentication but is not part of the measured boot
  /// set handoff; the archive pages are the same pages later published in the
  /// Appendix A.1 memory map.
  public struct UEFIBootSetPair: ~Copyable {
    public let archivePages: FirmwareBootServices.LoaderPages
    public let archiveBytes: Int
    public let signaturePages: FirmwareBootServices.LoaderPages
    public let signatureBytes: Int

    init(
      archivePages: consuming FirmwareBootServices.LoaderPages, archiveBytes: Int,
      signaturePages: consuming FirmwareBootServices.LoaderPages, signatureBytes: Int
    ) {
      self.archivePages = archivePages
      self.archiveBytes = archiveBytes
      self.signaturePages = signaturePages
      self.signatureBytes = signatureBytes
    }

    @unsafe public var archiveContents: UnsafeRawBufferPointer {
      UnsafeRawBufferPointer(
        start: UnsafeRawPointer(bitPattern: UInt(archivePages.base)), count: archiveBytes)
    }

    @unsafe public var signatureContents: UnsafeRawBufferPointer {
      UnsafeRawBufferPointer(
        start: UnsafeRawPointer(bitPattern: UInt(signaturePages.base)), count: signatureBytes)
    }
  }

  /// Return both loader-page reservations of a boot-set pair before boot
  /// services exit.
  ///
  /// This is the ownership counterpart of `readSelectedUEFIBootSetPair` for a
  /// pair whose boot object was rejected or whose composition never started
  /// kernel preparation. Both releases are attempted even when the first one
  /// fails; the result is their conjunction. Do not use this operation after
  /// the pair has become part of a measured handoff or after any boot-services
  /// exit attempt.
  public func releaseUEFIBootSetPair(
    firmware: borrowing FirmwareBootServices, pair: consuming UEFIBootSetPair
  ) -> Bool {
    let signatureReleased = firmware.releaseLoaderPages(pair.signaturePages)
    let archiveReleased = firmware.releaseLoaderPages(pair.archivePages)
    return signatureReleased && archiveReleased
  }

  /// Read the selected archive/signature pair into independent exact-size
  /// loader-page reservations. Recovery pairing is enforced by the firmware
  /// file scan; normal A/B objects share the launching volume by construction.
  /// A nil result returns every reservation this function acquired: failure
  /// must not turn a half-read pair into anonymous boot-services memory while
  /// protected-slot fallback may still select another object.
  @unsafe public func readSelectedUEFIBootSetPair(
    firmware: borrowing FirmwareBootServices,
    selection: ProtectedBootSelection,
    archivePathScratch: UnsafeMutableBufferPointer<UInt16>,
    signaturePathScratch: UnsafeMutableBufferPointer<UInt16>,
    handleScratch: UnsafeMutableRawBufferPointer
  ) -> UEFIBootSetPair? {
    var archiveAllocation: FirmwareBootServices.LoaderPages?
    var signatureAllocation: FirmwareBootServices.LoaderPages?
    func reserve(
      _ size: UInt64, storing allocation: inout FirmwareBootServices.LoaderPages?
    ) -> UnsafeMutableRawBufferPointer? {
      guard size <= UInt64(Int.max), let count = uefiWholePageCount(bytes: size),
        let pages = firmware.reserveLoaderPages(count),
        pages.length <= UInt64(Int.max),
        let base = UnsafeMutableRawPointer(bitPattern: UInt(pages.base))
      else { return nil }
      let length = Int(pages.length)
      allocation = consume pages
      return UnsafeMutableRawBufferPointer(start: base, count: length)
    }
    guard
      let pair = firmware.readSelectedBootSetPair(
        selection: selection,
        archivePathScratch: archivePathScratch,
        signaturePathScratch: signaturePathScratch,
        handleScratch: handleScratch,
        reserveArchive: { reserve($0, storing: &archiveAllocation) },
        reserveSignature: { reserve($0, storing: &signatureAllocation) })
    else {
      if let archivePages = archiveAllocation { _ = firmware.releaseLoaderPages(archivePages) }
      if let signaturePages = signatureAllocation { _ = firmware.releaseLoaderPages(signaturePages) }
      return nil
    }
    guard let archivePages = archiveAllocation else {
      if let signaturePages = signatureAllocation { _ = firmware.releaseLoaderPages(signaturePages) }
      return nil
    }
    guard let signaturePages = signatureAllocation else {
      _ = firmware.releaseLoaderPages(archivePages)
      return nil
    }
    guard pair.archive.bytes > 0, UInt64(pair.archive.bytes) <= archivePages.length,
      pair.archive.storage.count == Int(archivePages.length),
      pair.archive.storage.baseAddress == UnsafeMutableRawPointer(bitPattern: UInt(archivePages.base)),
      pair.signature.bytes > 0, UInt64(pair.signature.bytes) <= signaturePages.length,
      pair.signature.storage.count == Int(signaturePages.length),
      pair.signature.storage.baseAddress
        == UnsafeMutableRawPointer(bitPattern: UInt(signaturePages.base))
    else {
      _ = firmware.releaseLoaderPages(archivePages)
      _ = firmware.releaseLoaderPages(signaturePages)
      return nil
    }
    return UEFIBootSetPair(
      archivePages: archivePages, archiveBytes: pair.archive.bytes,
      signaturePages: signaturePages, signatureBytes: pair.signature.bytes)
  }

  /// Terminal outcomes of the complete UEFI measured-kernel boot composition.
  public enum UEFIMeasuredKernelBoot {
    /// Firmware evidence, slot/object admission, measurement, randomized
    /// installation, boot-services exit, handoff publication and the platform
    /// entry boundary all succeeded. A production entry boundary does not
    /// return; this case is reachable only when that boundary reports entry
    /// through the test/implementation shim contract.
    case entered
    /// UEFI is below 2.9, Secure Boot is off or insecure setup/audit state is
    /// active, or the firmware configuration table lacks mandatory ACPI.
    case firmwareUnsupported
    /// Protected-state selection could not produce a usable boot path.
    case selectionUnavailable
    /// The exact selected A/B object or singleton recovery object could not be
    /// measured, reserved and read as one open file.
    case bootObjectUnavailable
    /// The platform entropy source could not supply the separate TBIB seed.
    case bootSeedUnavailable
    case authenticationRefused(BootSetAuthenticationRefusal)
    case rollback
    case slotMismatch
    case securityFloorUnavailable
    case securityFloorAdvanceFailed
    case nativeImageRefused(BootSetNativeImageRefusal)
    case measurementFailed
    case kernelGeometryRefused(MeasuredKernelGeometryRefusal)
    case kernelReservationUnavailable
    case handoffPreparationRefused
    case kernelInstallationRefused(MeasuredKernelInstallationRefusal)
    /// The complete TCG event log could not be copied into dedicated pinned
    /// pages before exit. Because measurement may already have extended PCRs,
    /// this is terminal rather than a retry of measured boot.
    case measurementLogUnavailable
    /// ExitBootServices never completed with a validated final map.
    case firmwareExitFailed
    /// Fresh same-architecture secondary-processor hold evidence was absent
    /// after exit.
    case processorHoldUnavailable
    /// The post-exit memory map, ACPI tables, finalized event log or proof-
    /// bound TBIB did not validate; no complete handoff was published.
    case handoffPublicationRefused
    /// The proof-bound architecture entry boundary rejected the handoff or
    /// reported failure. A production composition has no next boot action.
    case kernelEntryFailed
    /// An authenticated overlay could not be merged into the loader-owned
    /// copy of firmware's flattened device tree before kernel installation.
    /// The malformed tree or overlay is part of the authenticated boot set's
    /// platform payload, so this refusal is charged to the selected boot set
    /// rather than treated as an unowned handoff-preparation failure.
    case deviceTreeOverlayRefused
  }

  /// Whether a preparation refusal is chargeable to the selected boot set.
  ///
  /// Device-tree overlays are authenticated members of that set even though
  /// they are applied by the shared `beforeKernelInstallation` hook: the hook
  /// has only a Boolean result, so the composition carries this exact bit of
  /// provenance across it. Ordinary handoff-preparation failures (memory-map,
  /// entropy-publication or reservation evidence) are machine state and are
  /// never charged as a bad slot.
  func uefiPreparationChargesRefusedBootSet(
    _ result: KernelBootPreparation, deviceTreeOverlayRefused: Bool
  ) -> Bool {
    if deviceTreeOverlayRefused { return true }
    switch result {
    case .authenticationRefused, .rollback, .slotMismatch, .nativeImageRefused(_),
      .kernelGeometryRefused(_):
      return true
    case .prepared, .selectionUnavailable, .securityFloorUnavailable,
      .securityFloorAdvanceFailed, .measurementFailed, .kernelReservationUnavailable,
      .handoffPreparationRefused, .kernelInstallationRefused(_):
      return false
    }
  }

  /// The exact UEFI outcome for a failed preparation. `deviceTreeOverlayRefused`
  /// is provenance captured by the overlay hook, not a second failure result.
  func uefiMeasuredKernelPreparationFailure(
    _ result: KernelBootPreparation, deviceTreeOverlayRefused: Bool
  ) -> UEFIMeasuredKernelBoot {
    if deviceTreeOverlayRefused { return .deviceTreeOverlayRefused }
    return uefiPreparationFailure(result)
  }

  private func uefiPreparationFailure(
    _ result: KernelBootPreparation
  ) -> UEFIMeasuredKernelBoot {
    switch result {
    case .prepared:
      preconditionFailure("successful preparation is not a failure outcome")
    case .selectionUnavailable: return .selectionUnavailable
    case .authenticationRefused(let refusal): return .authenticationRefused(refusal)
    case .rollback: return .rollback
    case .slotMismatch: return .slotMismatch
    case .securityFloorUnavailable: return .securityFloorUnavailable
    case .securityFloorAdvanceFailed: return .securityFloorAdvanceFailed
    case .nativeImageRefused(let refusal): return .nativeImageRefused(refusal)
    case .measurementFailed: return .measurementFailed
    case .kernelGeometryRefused(let refusal): return .kernelGeometryRefused(refusal)
    case .kernelReservationUnavailable: return .kernelReservationUnavailable
    case .handoffPreparationRefused: return .handoffPreparationRefused
    case .kernelInstallationRefused(let refusal): return .kernelInstallationRefused(refusal)
    }
  }

  /// Execute tarboot's complete UEFI boot composition through the kernel-entry
  /// boundary.
  ///
  /// This is the production ordering that the individual boot proofs encode:
  /// firmware Secure-Boot admission and nonblocking recovery-key input come
  /// first; protected selection then names exactly one boot object and the
  /// detached signature beside it; those same open files are measured,
  /// page-reserved and read as one pair (for recovery, necessarily on one
  /// singleton complete recovery volume); the independent TBIB seed is
  /// captured; authentication, configuration/slot/rollback admission,
  /// native-image admission and the previous confirmed boot's floor transition
  /// run before PCR 8/9 measurement; measured geometry drives independent
  /// virtual/physical random reservation; complete image validation and
  /// relative relocation run before firmware exit; the event log is captured;
  /// boot services exit exactly once; ACPI, final log suffix, fresh processor
  /// hold and memory-map evidence publish one proof-bound TBIB; and only then
  /// is the caller's architecture entry boundary invoked.
  ///
  /// `initialBootInfo` supplies the producing train, the soft-reboot bit
  /// and any platform fields the composition cannot discover. The panic
  /// record region is the boot's own region (decision BO-081): named in the
  /// memory map and stated at offset 208 when the previous kernel left a
  /// record in it; a machine that cannot keep one boots without.
  /// `preclaimedPanicRecord` is the result of that claim and must have been
  /// made before any other loader allocation of the boot, as BO-081 requires;
  /// the composition never allocates a replacement region itself. The other security bits are the composition's: Secure Boot
  /// from firmware, developer mode from the protected slot object, debug
  /// image from the signed boot configuration and standard installation from
  /// `standardInstallation`, asked once after the boot set was admitted. This composition itself supplies or
  /// overwrites the UEFI system-table, framebuffer, entropy, firmware-table,
  /// event-log, boot-set, memory-map, slot, option and kernel-base fields.
  /// `framebuffer` is populated when GOP is present; absence of GOP on a
  /// headless machine is not manufactured into failure because Appendix A.1
  /// permits a zero framebuffer description.
  ///
  /// The scratch buffers are caller-owned fixed storage. `map` and `regions`
  /// receive the final firmware memory map and therefore must be disjoint from
  /// one another and from every allocated boot object. `archivePathScratch`,
  /// `signaturePathScratch` and `handleScratch` bound file-path and
  /// recovery-volume enumeration.
  /// `securityFloorIndex` and `securityFloorName` pin the anti-rollback TPM
  /// counter; the composition reads the floor itself and, when protected state
  /// shows the admitted slot confirmed, raises the counter to the admitted
  /// version (at most `floorIncrementBudget` increments, authorized by
  /// `platformAuthorization` or, with `securityFloorWriter` `.indexUntilLocked`,
  /// by the index, which is then write-locked for this boot) before measurement. Recovery raises nothing.
  /// `nativeImageAdmission` is the boot chain's per-member embedded-proof
  /// authentication boundary for init, the DeviceKit manager, LibTessera and
  /// every boot driver, returning the enrolled signer class. It receives exact
  /// archive-resident bytes after structural, train, CPU and scalable-vector
  /// admission and before measurement; it must not treat archive membership
  /// as a substitute for the member's own section 7.1 certificate-chain proof.
  /// The shared preparation applies the section 25.3 signer matrix to the
  /// returned class. `kernelAdmission` remains the stricter
  /// kernel boundary, including boot-set signer equality under BO-052.
  /// `eventLogPages` is installation policy: capture either covers the complete
  /// pre-exit log plus final-events suffix or the boot fails; no truncated log
  /// is published. `processorHold` is invoked only after successful firmware
  /// exit and must sample the live machine at that point. `refusedBootSet`
  /// is told how a refused boot set was charged to its slot
  /// (`chargeRefusedBootSet`) while boot services still run; on `.restart`
  /// the application resets the machine so selection runs again.
  /// `kernelInstalled` runs once the authenticated, measured kernel has been
  /// installed at its randomized placement and before the handoff allocations
  /// and firmware exit; it exists so the application can report that fact on
  /// a console that is gone after the exit. `enterKernel` is the
  /// narrow nonreturning architecture boundary, normally one of
  /// `transferAArch64MeasuredKernel`, `transferX64MeasuredKernel` or
  /// `transferRV64MeasuredKernel` with fresh live entry evidence.
  ///
  /// There is intentionally no error recovery after a failed exit attempt,
  /// measurement or kernel installation. Tarwin offers recovery through a
  /// subsequent verified boot-set selection, never by returning to a shell or
  /// reinterpreting memory whose ownership is uncertain.
  @unsafe public func enterMeasuredKernelOnUEFI<Store: ProtectedSlotStore>(
    firmware: consuming FirmwareBootServices,
    platform: PlatformAdmission,
    protectedStore: inout Store,
    initialBootInfo: BootInfo,
    preclaimedPanicRecord: FirmwareBootServices.PanicRecordPages?,
    positions: KernelPositions,
    eventLogPages: UInt,
    map: UnsafeMutableRawBufferPointer,
    regions: inout UnsafeMutableBufferPointer<FirmwareRegion>,
    archivePathScratch: UnsafeMutableBufferPointer<UInt16>,
    signaturePathScratch: UnsafeMutableBufferPointer<UInt16>,
    handleScratch: UnsafeMutableRawBufferPointer,
    securityFloorIndex: UInt32,
    securityFloorName: UnsafeRawBufferPointer,
    platformAuthorization: UnsafeRawBufferPointer,
    securityFloorWriter: TPMCounterWriter = .platformHierarchy,
    floorIncrementBudget: UInt64,
    driverNames: UnsafeBufferPointer<UnsafeRawBufferPointer>,
    authenticationScratch: UnsafeMutableRawBufferPointer,
    digestScratch: inout BootBlake3Scratch,
    allowedKernelOptions: () -> UInt64,
    flagBit: (UnsafeRawBufferPointer) -> UInt8?,
    archiveSignature: (
      _ archive: UnsafeRawBufferPointer, _ signature: UnsafeRawBufferPointer
    ) -> BootSignerClass?,
    machine: UInt16,
    currentTrain: LoaderTrainVersion,
    architectureBaselineSupported: Bool,
    trustedFeatures: UnsafeRawBufferPointer,
    processVScale: UInt8?,
    nativeImageAdmission: (BootSetMemberRole, UnsafeRawBufferPointer, ImageNotes) -> BootSignerClass?,
    kernelAdmission: (UnsafeRawBufferPointer, ImageNotes) -> Bool,
    standardInstallation: () -> Bool = { false },
    kernelInstalled: () -> Void,
    refusedBootSet: (RefusedBootSetCharge) -> Void,
    processorHold: () -> SecondaryProcessorHold?,
    enterKernel: (PreparedMeasuredKernelHandoff) -> Bool
  ) -> UEFIMeasuredKernelBoot {
    guard platform.processorCount > 0,
      let mode = firmware.firmwareBootMode(), mode.meetsFirmwareMinimum,
      let tables = firmware.locateTables(), tables.rsdp != 0,
      let preflightCount = firmware.memoryMapSnapshot(map: map, into: &regions),
      preflightCount > 0,
      let acpiVersion = firmwareACPIVersion(
        tables, in: UnsafeBufferPointer(rebasing: regions[..<preflightCount])),
      admitsFirmwareACPIVersion(acpiVersion)
    else { return .firmwareUnsupported }

    // Firmware's optional flattened tree is validated against the pre-boot
    // map once. If a set carries overlays, the tree copy merged below is what
    // TBIB names; without overlays the existing pass-through is unchanged.
    let preflightRegions = UnsafeBufferPointer(rebasing: regions[..<preflightCount])
    let firmwareTablesBeforeBoot = inspectFirmwareTables(tables, in: preflightRegions)

    var info = initialBootInfo
    info.panicRecord = preclaimedPanicRecord?.previousRecord ?? 0
    info.uefiTable = firmware.systemTablePhysicalAddress()
    info.security = (info.security & ~UInt8(1)) | 1
    var splash: (base: UInt64, mode: DisplayMode)?
    if let display = firmware.display() {
      info.framebuffer = display.base
      info.width = UInt32(display.mode.width)
      info.height = UInt32(display.mode.height)
      info.stride = UInt32(display.mode.stride)
      info.format = display.mode.format
      if let framebuffer = UnsafeMutableRawPointer(bitPattern: UInt(display.base)) {
        // Section 6.6, decision BO-091: the first image of the boot is
        // tarboot's static splash, drawn while firmware still owns the display.
        if drawBootSplash(
          mapped: UnsafeMutableRawBufferPointer(
            start: framebuffer, count: display.mode.byteCount),
          mode: display.mode)
        {
          splash = (base: display.base, mode: display.mode)
        }
      }
    } else {
      info.framebuffer = 0
      info.width = 0
      info.height = 0
      info.stride = 0
      info.format = 0
    }

    // The state is read once more inside selection; this copy only decides
    // whether leaving the active slot is the TARWIN-B0003 fallback. A key
    // request selects recovery without consulting slot state at all.
    let recoveryKey = firmware.recoveryKeyRequested()
    let protectedState = protectedStore.read()
    let stateBeforeSelection = recoveryKey ? nil : protectedState
    // Section 6.6, decision BO-077: developer mode is the protected object's
    // statement; an unreadable object states nothing. It is measured with
    // the boot set below and reported in the security state.
    let developerMode = protectedState?.developerMode ?? false
    info.security = bootSecurityState(
      info.security, debugImage: false, developerMode: developerMode,
      standardInstallation: false)
    let selection = selectProtectedBootSlot(&protectedStore, recoveryRequested: recoveryKey)
    if let fallback = bootDiagnostic(forSelection: selection, before: stateBeforeSelection) {
      firmware.report(fallback)
    }
    if case .persistenceUncertain = selection { return .selectionUnavailable }
    guard
      let bootPair = readSelectedUEFIBootSetPair(
        firmware: firmware,
        selection: selection,
        archivePathScratch: archivePathScratch,
        signaturePathScratch: signaturePathScratch,
        handleScratch: handleScratch),
      let archiveBase = bootPair.archiveContents.baseAddress,
      bootPair.signatureContents.baseAddress != nil
    else {
      // A slot whose boot set cannot be read is charged like one whose set
      // was refused (decision BO-062).
      refusedBootSet(chargeRefusedBootSet(&protectedStore, selection: selection))
      return .bootObjectUnavailable
    }
    let archive = UnsafeRawBufferPointer(start: archiveBase, count: bootPair.archiveBytes)
    let signature = bootPair.signatureContents

    var seed = InlineArray<64, UInt8>(repeating: 0)
    let seedTransferred = withUnsafeMutableBytes(of: &seed, { seedBytes in
      firmware.readBootSeed(into: seedBytes, scratch: map)
        && transferBootEntropy(&info, seed: seedBytes)
    })
    // The immutable TBIB copy is the only copy that may survive composition.
    for index in 0..<64 { seed[index] = 0 }
    guard seedTransferred else {
      // No measurement or kernel preparation has started. The rejected boot
      // object must not remain as anonymous loader memory while boot services
      // are still owned by firmware.
      _ = releaseUEFIBootSetPair(firmware: firmware, pair: consume bootPair)
      return .bootSeedUnavailable
    }

    // Section 6.5 rule 3: the floor is the pinned TPM counter, read here and
    // never supplied by the caller; an unreadable counter is no floor at all.
    let securityFloor = firmware.securityVersionFloor(
      index: securityFloorIndex, name: securityFloorName, writer: securityFloorWriter)

    var ownedKernel: UEFIKernelReservation?
    var ownedDeviceTree: UEFIDeviceTreeCopy?
    var deviceTreeOverlayRefused = false
    let preparation = prepareMeasuredKernelBoot(
      platform: platform,
      selection: selection,
      archive: archive,
      securityFloor: securityFloor,
      driverNames: driverNames,
      scratch: authenticationScratch,
      digestScratch: &digestScratch,
      allowedKernelOptions: allowedKernelOptions,
      flagBit: flagBit,
      archiveSignature: { archiveBytes in archiveSignature(archiveBytes, signature) },
      measure: { bootSet, configuration in
        firmware.measureBootSet(
          bootSet, configuration: configuration, developerMode: developerMode)
      },
      machine: machine,
      currentTrain: currentTrain,
      architectureBaselineSupported: architectureBaselineSupported,
      trustedFeatures: trustedFeatures,
      processVScale: processVScale,
      developerMode: developerMode,
      nativeImageAdmission: nativeImageAdmission,
      kernelAdmission: kernelAdmission,
      afterAdmission: { admission in
        // A slot the previous boot confirmed raises the counter to its
        // version now, before anything is measured or installed. A counter
        // the index itself may write is then closed for the rest of this
        // boot, whichever set boots.
        var raised = true
        if case .normal(let slot, let bootSet) = admission {
          guard let current = protectedStore.read(), current.active == slot.rawValue,
            current.a.tries <= 3, current.b.tries <= 3
          else { return false }
          let state = slot == .a ? current.a : current.b
          if state.confirmed {
            raised = firmware.advanceConfirmedSecurityFloor(
              slot: state, authenticated: true,
              version: bootSet.configuration.securityVersion,
              index: securityFloorIndex, name: securityFloorName,
              platformAuthorization: platformAuthorization,
              incrementBudget: floorIncrementBudget, writer: securityFloorWriter)
          }
        }
        guard raised else { return false }
        return securityFloorWriter == .platformHierarchy
          || firmware.lockSecurityVersionFloor(
            index: securityFloorIndex, name: securityFloorName)
      },
      beforeKernelInstallation: { measured, _, _ in
        // Section 6.3 on a UEFI machine that also publishes a flattened tree:
        // the tree the kernel receives is a loader-owned copy with this just-
        // measured set's overlays merged. UEFI platforms whose description is
        // ACPI alone have no tree for those overlays to alter, so they remain
        // inert signed payload there. The merge is terminal before the first
        // image byte is written, exactly as on the raw payload.
        let overlays = measured.bootSet.inventory.deviceTreeOverlayCount
        guard overlays > 0 else { return true }
        guard let firmwareTables = firmwareTablesBeforeBoot, firmwareTables.deviceTree != 0
        else { return true }
        deviceTreeOverlayRefused = true
        guard firmwareTables.treeBytes > 0, firmwareTables.treeBytes <= UInt64(Int.max),
          let sourceBase = UnsafeRawPointer(bitPattern: UInt(firmwareTables.deviceTree)),
          let copy = copyUEFIDeviceTreeWithOverlays(
            firmware: firmware,
            source: UnsafeRawBufferPointer(
              start: sourceBase, count: Int(firmwareTables.treeBytes)),
            measured: measured,
            archive: archive)
        else { return false }
        ownedDeviceTree = consume copy
        deviceTreeOverlayRefused = false
        return true
      },
      reserveKernel: { geometry in
        guard
          let reservation = reserveUEFIKernel(
            geometry: geometry,
            firmware: firmware,
            positions: positions,
            map: map,
            into: &regions)
        else { return nil }
        let exact = reservation.reservation
        ownedKernel = consume reservation
        return exact
      })

    guard case .prepared = preparation else {
      // TARWIN-B0001/B0002: the set is rejected with nothing measured,
      // installed or entered, and the console names why.
      if let rejection = bootDiagnostic(for: preparation) { firmware.report(rejection) }
      // Decision BO-062: a set refused for what it holds is charged to its
      // slot, and the caller restarts the machine when that leaves another
      // selection to make. Boot services are still running here.
      if uefiPreparationChargesRefusedBootSet(
        preparation, deviceTreeOverlayRefused: deviceTreeOverlayRefused)
      {
        refusedBootSet(chargeRefusedBootSet(&protectedStore, selection: selection))
      }
      // The selected archive/signature pair is the rejected object's own
      // storage, not successful-handoff memory. Kernel and device-tree
      // reservations, when preparation reached them, deliberately remain
      // terminal boot state; this exact object pair does not.
      _ = releaseUEFIBootSetPair(firmware: firmware, pair: consume bootPair)
      return uefiMeasuredKernelPreparationFailure(
        preparation, deviceTreeOverlayRefused: deviceTreeOverlayRefused)
    }
    guard let kernelReservation = ownedKernel else {
      // Successful preparation implies a reservation; if that internal proof
      // is absent the object was nevertheless not handed off.
      _ = releaseUEFIBootSetPair(firmware: firmware, pair: consume bootPair)
      return .kernelReservationUnavailable
    }

    // Decision BO-095 bit 0: a boot set signed for headless or manufacturing
    // contexts suppresses the splash. The bit is signed evidence, so it is
    // known only now that the set is authenticated, measured and installed;
    // a suppressed boot erases the mark before the handoff is built, while
    // the framebuffer is still firmware-mapped display memory.
    if case .prepared(let installed) = preparation,
      bootSplashSuppressed(options: installed.measured.bootSet.configuration.kernelOptions),
      let drawn = splash,
      let framebuffer = UnsafeMutableRawPointer(bitPattern: UInt(drawn.base))
    {
      _ = eraseBootSplash(
        mapped: UnsafeMutableRawBufferPointer(start: framebuffer, count: drawn.mode.byteCount),
        mode: drawn.mode)
    }

    // The console is still firmware's here. Let the application say exactly
    // what preparation proved before the handoff allocations and firmware
    // exit, after which tarboot can report nothing more.
    kernelInstalled()

    guard let handoffPagesCount = uefiHandoffPageCount(regionCapacity: regions.count),
      eventLogPages > 0, eventLogPages <= UInt.max >> 12
    else { return .measurementLogUnavailable }
    guard let handoffPages = firmware.reserveLoaderPages(handoffPagesCount)
    else { return .measurementLogUnavailable }
    guard let logPages = firmware.reserveLoaderPages(eventLogPages) else {
      _ = firmware.releaseLoaderPages(handoffPages)
      return .measurementLogUnavailable
    }
    guard let pendingLog = firmware.captureEventLog(storage: logPages, map: map, into: &regions)
    else {
      // The capture owns neither allocation. A partial or absent log is
      // terminal for this boot, but its pages are still exact pre-exit loader
      // ownership and are returned in reverse acquisition order.
      _ = firmware.releaseLoaderPages(logPages)
      _ = firmware.releaseLoaderPages(handoffPages)
      return .measurementLogUnavailable
    }

    guard case .exited(let regionCount) = firmware.finish(map: map, into: &regions),
      regionCount > 0, regionCount <= regions.count
    else { return .firmwareExitFailed }
    let finalRegions = UnsafeBufferPointer(rebasing: regions[..<regionCount])

    guard let inspected = inspectFirmwareTables(tables, in: finalRegions), inspected.rsdp != 0
    else { return .handoffPublicationRefused }
    info.rsdp = inspected.rsdp
    info.deviceTree = inspected.deviceTree
    if let treeCopy = ownedDeviceTree {
      // The copy is not one of the handoff writer's specially retyped
      // extents: its LoaderData pages remain reserved in the published map.
      // Require that backing and revalidate the exact merged flattened tree
      // after exit before TBIB may name it. AllocatePages may cross firmware
      // descriptor boundaries, so ownership is the same piecewise LoaderData
      // cover the handoff pins receive (decision BO-101).
      guard piecewiseLoaderDataCoverage(
        base: treeCopy.pages.base, length: treeCopy.pages.length, in: finalRegions),
        UInt64(treeCopy.bytes) <= treeCopy.pages.length,
        let copyBase = UnsafeRawPointer(bitPattern: UInt(treeCopy.pages.base))
      else { return .handoffPublicationRefused }
      let copyBytes = UnsafeRawBufferPointer(start: copyBase, count: treeCopy.bytes)
      guard deviceTreeByteCount(copyBytes) == treeCopy.bytes
      else { return .handoffPublicationRefused }
      info.deviceTree = treeCopy.pages.base
    }

    guard let logSize = pendingLog.finish(in: logPages, regions: finalRegions), logSize > 0
    else { return .handoffPublicationRefused }
    info.logAddress = logPages.base
    info.logSize = UInt64(logSize)

    guard let hold = processorHold() else { return .processorHoldUnavailable }
    // Section 25.5 rule 2: the class of the signature the boot set was
    // admitted under, known only after authentication.
    if standardInstallation() { info.security |= 8 }

    let ownedKernelReservation = kernelReservation
    let kernelPlacement = consume ownedKernelReservation.placement
    let kernelPages = kernelPlacement.takePages()
    guard
      let handoff = publishMeasuredKernelHandoffAfterFirmwareExit(
        preparation: preparation,
        processorHold: hold,
        initialBootInfo: info,
        regions: finalRegions,
        storage: handoffPages,
        archive: bootPair.archivePages,
        kernel: kernelPages,
        panicRecord: preclaimedPanicRecord?.region)
    else { return .handoffPublicationRefused }

    return enterKernel(handoff) ? .entered : .kernelEntryFailed
  }
#endif
