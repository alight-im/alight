import KCore
import TarwinBoot

/// Number of whole UEFI pages needed for a TBIB page plus the largest memory
/// map that can result from a firmware-map snapshot bounded by
/// `regionCapacity` descriptors. The three pinned extents (boot set, boot
/// information and kernel) can each split one input descriptor, adding at most
/// two emitted descriptors per extent. Overflow or a zero-capacity snapshot is
/// not a bootable handoff geometry.
func uefiHandoffPageCount(regionCapacity: Int) -> UInt? {
  guard regionCapacity > 0, regionCapacity <= (Int.max - 4096) / 32 - 6 else { return nil }
  let mapBytes = 32 * (regionCapacity + 6)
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

  /// One selected boot-set object held in exactly the loader pages into which
  /// its open file was read. The reservation is deliberately not released on a
  /// failed boot attempt: after authentication, measurement or kernel staging
  /// has begun, memory reuse would make ownership and measurement provenance
  /// ambiguous. The object remains noncopyable until the post-exit handoff is
  /// published.
  public struct UEFIBootSetObject: ~Copyable {
    public let pages: FirmwareBootServices.LoaderPages
    public let bytes: Int

    fileprivate init(pages: consuming FirmwareBootServices.LoaderPages, bytes: Int) {
      self.pages = pages
      self.bytes = bytes
    }

    /// Exact immutable file bytes. The page-rounded tail is not part of the
    /// boot set and is never measured or interpreted.
    @unsafe public var contents: UnsafeRawBufferPointer {
      UnsafeRawBufferPointer(
        start: UnsafeRawPointer(bitPattern: UInt(pages.base)), count: bytes)
    }
  }

  /// Read the object selected by protected state while it is open, allocating
  /// exactly enough whole UEFI loader pages for that same file instance.
  ///
  /// This adapter is small on purpose: `readSelectedBootFile` already keeps
  /// size measurement and byte transfer inside one file lifetime, while this
  /// noncopyable result keeps the allocation ownership needed by the post-exit
  /// handoff. A short or impossible allocation is a boot refusal, never a
  /// partial object.
  @unsafe public func readSelectedUEFIBootSetObject(
    firmware: borrowing FirmwareBootServices,
    selection: ProtectedBootSelection,
    pathScratch: UnsafeMutableBufferPointer<UInt16>,
    handleScratch: UnsafeMutableRawBufferPointer
  ) -> UEFIBootSetObject? {
    var allocation: FirmwareBootServices.LoaderPages?
    guard
      let read = firmware.readSelectedBootFile(
        selection: selection,
        pathScratch: pathScratch,
        handleScratch: handleScratch,
        reserve: { size in
          guard size <= UInt64(Int.max), let count = uefiWholePageCount(bytes: size),
            let pages = firmware.reserveLoaderPages(count),
            pages.length <= UInt64(Int.max),
            let base = UnsafeMutableRawPointer(bitPattern: UInt(pages.base))
          else { return nil }
          let length = Int(pages.length)
          allocation = consume pages
          return UnsafeMutableRawBufferPointer(start: base, count: length)
        })
    else { return nil }
    guard let pages = allocation, read.bytes > 0, UInt64(read.bytes) <= pages.length,
      read.storage.count == Int(pages.length),
      read.storage.baseAddress == UnsafeMutableRawPointer(bitPattern: UInt(pages.base))
    else { return nil }
    return UEFIBootSetObject(pages: pages, bytes: read.bytes)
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
    case nativeImageRefused(BootSetMemberRole)
    case measurementFailed
    case kernelGeometryRefused
    case kernelReservationUnavailable
    case handoffPreparationRefused
    case kernelInstallationRefused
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
    case .nativeImageRefused(let role): return .nativeImageRefused(role)
    case .measurementFailed: return .measurementFailed
    case .kernelGeometryRefused: return .kernelGeometryRefused
    case .kernelReservationUnavailable: return .kernelReservationUnavailable
    case .handoffPreparationRefused: return .handoffPreparationRefused
    case .kernelInstallationRefused: return .kernelInstallationRefused
    }
  }

  /// Execute tarboot's complete UEFI boot composition through the kernel-entry
  /// boundary.
  ///
  /// This is the production ordering that the individual boot proofs encode:
  /// firmware Secure-Boot admission and nonblocking recovery-key input come
  /// first; protected selection then names exactly one boot object; that same
  /// open file is measured, page-reserved and read; the independent TBIB seed
  /// is captured; authentication, configuration/slot/rollback admission,
  /// native-image admission and the previous confirmed boot's floor transition
  /// run before PCR 8/9 measurement; measured geometry drives independent
  /// virtual/physical random reservation; complete image validation and
  /// relative relocation run before firmware exit; the event log is captured;
  /// boot services exit exactly once; ACPI, final log suffix, fresh processor
  /// hold and memory-map evidence publish one proof-bound TBIB; and only then
  /// is the caller's architecture entry boundary invoked.
  ///
  /// `initialBootInfo` supplies the producing train, security policy bits other
  /// than Secure Boot, panic-record provenance and any platform fields the
  /// composition cannot discover. This composition itself supplies or
  /// overwrites the UEFI system-table, framebuffer, entropy, firmware-table,
  /// event-log, boot-set, memory-map, slot, option and kernel-base fields.
  /// `framebuffer` is populated when GOP is present; absence of GOP on a
  /// headless machine is not manufactured into failure because Appendix A.1
  /// permits a zero framebuffer description.
  ///
  /// The scratch buffers are caller-owned fixed storage. `map` and `regions`
  /// receive the final firmware memory map and therefore must be disjoint from
  /// one another and from every allocated boot object. `pathScratch` and
  /// `handleScratch` bound file-path and recovery-volume enumeration.
  /// `eventLogPages` is installation policy: capture either covers the complete
  /// pre-exit log plus final-events suffix or the boot fails; no truncated log
  /// is published. `processorHold` is invoked only after successful firmware
  /// exit and must sample the live machine at that point. `enterKernel` is the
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
    virtualRegion: Range<UInt64>,
    eventLogPages: UInt,
    map: UnsafeMutableRawBufferPointer,
    regions: inout UnsafeMutableBufferPointer<FirmwareRegion>,
    pathScratch: UnsafeMutableBufferPointer<UInt16>,
    handleScratch: UnsafeMutableRawBufferPointer,
    securityFloor: UInt64?,
    driverNames: UnsafeBufferPointer<UnsafeRawBufferPointer>,
    authenticationScratch: UnsafeMutableRawBufferPointer,
    digestScratch: inout BootBlake3Scratch,
    allowedKernelOptions: UInt64,
    flagBit: (UnsafeRawBufferPointer) -> UInt8?,
    archiveSignature: (UnsafeRawBufferPointer) -> Bool,
    machine: UInt16,
    currentTrain: LoaderTrainVersion,
    architectureBaselineSupported: Bool,
    trustedFeatures: UnsafeRawBufferPointer,
    processVScale: UInt8?,
    kernelAdmission: (UnsafeRawBufferPointer, ImageNotes) -> Bool,
    afterAdmission: (ProtectedBootSetAdmission) -> Bool,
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

    var info = initialBootInfo
    info.uefiTable = firmware.systemTablePhysicalAddress()
    info.security = (info.security & ~UInt8(1)) | 1
    if let display = firmware.display() {
      info.framebuffer = display.base
      info.width = UInt32(display.mode.width)
      info.height = UInt32(display.mode.height)
      info.stride = UInt32(display.mode.stride)
      info.format = display.mode.format
    } else {
      info.framebuffer = 0
      info.width = 0
      info.height = 0
      info.stride = 0
      info.format = 0
    }

    let selection = selectProtectedBootSlot(
      &protectedStore, recoveryRequested: firmware.recoveryKeyRequested())
    if case .persistenceUncertain = selection { return .selectionUnavailable }
    guard
      let bootObject = readSelectedUEFIBootSetObject(
        firmware: firmware,
        selection: selection,
        pathScratch: pathScratch,
        handleScratch: handleScratch),
      let archiveBase = bootObject.contents.baseAddress
    else { return .bootObjectUnavailable }
    let archive = UnsafeRawBufferPointer(start: archiveBase, count: bootObject.bytes)

    var seed = InlineArray<64, UInt8>(repeating: 0)
    guard
      withUnsafeMutableBytes(of: &seed, { seedBytes in
        firmware.readBootSeed(into: seedBytes, scratch: map)
          && transferBootEntropy(&info, seed: seedBytes)
      })
    else { return .bootSeedUnavailable }

    var ownedKernel: UEFIKernelReservation?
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
      archiveSignature: archiveSignature,
      measure: { bootSet, configuration in
        firmware.measureBootSet(bootSet, configuration: configuration)
      },
      machine: machine,
      currentTrain: currentTrain,
      architectureBaselineSupported: architectureBaselineSupported,
      trustedFeatures: trustedFeatures,
      processVScale: processVScale,
      kernelAdmission: kernelAdmission,
      afterAdmission: afterAdmission,
      reserveKernel: { geometry in
        guard
          let reservation = reserveUEFIKernel(
            geometry: geometry,
            firmware: firmware,
            virtualRegion: virtualRegion,
            map: map,
            into: &regions)
        else { return nil }
        let exact = reservation.reservation
        ownedKernel = consume reservation
        return exact
      })

    guard case .prepared = preparation else {
      return uefiPreparationFailure(preparation)
    }
    guard let kernelReservation = ownedKernel else { return .kernelReservationUnavailable }

    guard let handoffPagesCount = uefiHandoffPageCount(regionCapacity: regions.count),
      eventLogPages > 0, eventLogPages <= UInt.max >> 12,
      let handoffPages = firmware.reserveLoaderPages(handoffPagesCount),
      let logPages = firmware.reserveLoaderPages(eventLogPages),
      let pendingLog = firmware.captureEventLog(storage: logPages, map: map, into: &regions)
    else { return .measurementLogUnavailable }

    guard case .exited(let regionCount) = firmware.finish(map: map, into: &regions),
      regionCount > 0, regionCount <= regions.count
    else { return .firmwareExitFailed }
    let finalRegions = UnsafeBufferPointer(rebasing: regions[..<regionCount])

    guard let inspected = inspectFirmwareTables(tables, in: finalRegions), inspected.rsdp != 0
    else { return .handoffPublicationRefused }
    info.rsdp = inspected.rsdp
    info.deviceTree = inspected.deviceTree

    guard let logSize = pendingLog.finish(in: logPages, regions: finalRegions), logSize > 0
    else { return .handoffPublicationRefused }
    info.logAddress = logPages.base
    info.logSize = UInt64(logSize)

    guard let hold = processorHold() else { return .processorHoldUnavailable }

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
        archive: bootObject.pages,
        kernel: kernelPages)
    else { return .handoffPublicationRefused }

    return enterKernel(handoff) ? .entered : .kernelEntryFailed
  }
#endif
