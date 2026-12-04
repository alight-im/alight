import KCore
import TarwinBoot

/// A whole-page physical allocation owned by tarboot until kernel entry.
/// The value names an extent in the firmware memory map; it is not by itself
/// evidence that the memory is private or immutable.
public struct KernelPhysicalAllocation: Equatable, Sendable {
  public let base: UInt64
  public let length: UInt64

  public init(base: UInt64, length: UInt64) {
    self.base = base
    self.length = length
  }
}

/// Proof-carrying result of publishing the post-exit Appendix A.1 handoff
/// for an installed measured kernel. Construction is internal to the writer
/// that serialized and validated the exact TBIB and memory map returned here.
/// Secondary-processor hold evidence was required for publication. The
/// architecture entry path still owes cache maintenance, final register state
/// and the control transfer itself, and must never restart a held processor.
public struct PreparedMeasuredKernelHandoff {
  public let installed: InstalledMeasuredKernel
  public let bootInfo: BootInfo
  public let bootInformation: KernelPhysicalAllocation
  public let memoryMapCount: Int

  /// Physical address passed in the architecture's boot-information register.
  public var tbibPhysical: UInt64 { bootInformation.base }
  /// Physical first instruction of the measured kernel image.
  public var entryPhysical: UInt64 { installed.entryPhysical }

  init(
    installed: InstalledMeasuredKernel,
    bootInfo: BootInfo,
    bootInformation: KernelPhysicalAllocation,
    memoryMapCount: Int
  ) {
    self.installed = installed
    self.bootInfo = bootInfo
    self.bootInformation = bootInformation
    self.memoryMapCount = memoryMapCount
  }
}

func processorHoldMatches(machine: UInt16, hold: SecondaryProcessorHold) -> Bool {
  switch (machine, hold) {
  case (ElfMachine.aarch64, .aarch64), (ElfMachine.x64, .x64), (ElfMachine.rv64, .rv64):
    return true
  default:
    return false
  }
}

/// Firmware-table evidence every UEFI handoff must carry. Section 5.2 makes
/// ACPI mandatory on UEFI platforms, while section 6.6 and Appendix A.1 make
/// the UEFI system table part of TBIB. Raw SoC handoffs do not use this
/// UEFI-only composition and may validly carry zero in both fields.
func validUEFIHandoffFirmwareTables(_ info: BootInfo) -> Bool {
  info.rsdp != 0 && info.uefiTable != 0
}

/// Publish the Appendix A.1 block and memory map for the kernel produced by
/// `prepareMeasuredKernelBoot`, after firmware boot services have exited.
///
/// This is the UEFI-side counterpart of the raw-SoC proof composition. The
/// preparation token is mandatory, so unauthenticated or unmeasured bytes can
/// never reach handoff publication through this entry point. TBIB's kernel
/// bases, command options and slot come only from the installed measured
/// kernel; TBIB's boot-set byte count comes only from the measurement proof.
/// The caller supplies platform evidence in `initialBootInfo` (train revision,
/// firmware tables, framebuffer, entropy, event log, security state and panic
/// record) and the final sorted, disjoint post-exit firmware memory regions.
///
/// `handoffMemory` must be the exact writable identity-mapped bytes beginning
/// at the aligned `handoffPhysicalBase`; it remains boot-information memory
/// until the kernel consumes it. `archive` is the whole-page loader allocation
/// holding the pinned boot-set archive. `kernel` must exactly match the
/// measured reservation base and byte count carried by the installation proof.
/// All three extents must be covered by ordinary writable firmware-RAM
/// descriptors so they can be retyped in the published map. As with the
/// lower-level writer, the kernel extent is emitted as reserved memory because
/// Appendix A.1 revision 1 has no kernel-specific type. `panicRecord` is the
/// panic record region, when the machine has one (decision BO-081): a fourth
/// such extent, published with the type "panic record"; offset 208 of
/// `initialBootInfo` is then zero or that region's address, and is zero
/// without a region.
///
/// `processorHold` must be fresh architecture evidence for the same machine
/// as the measured kernel: aarch64 requires a PSCI 1.1 proof that the boot CPU
/// is on and every other firmware-enabled CPU is off, x64 requires every AP to
/// be not-started, and rv64 requires every non-boot hart to be stopped. The
/// proof is required before publication so an unquiesced machine has no path
/// to a supposedly complete kernel handoff. It remains the caller's
/// architecture-specific duty to query that evidence at the final pre-entry
/// point and not to start another processor afterwards.
///
/// The writer performs a complete no-output validation pass before changing a
/// byte and writes the TBIB magic byte last. Nil means no partial handoff was
/// published. Successful publication still does not transfer control: cache
/// cleaning and the architecture entry registers remain the caller's final
/// architecture-specific proof.
@unsafe public func publishMeasuredKernelHandoffAfterFirmwareExit(
  preparation: KernelBootPreparation,
  processorHold: SecondaryProcessorHold,
  initialBootInfo: BootInfo,
  regions: UnsafeBufferPointer<FirmwareRegion>,
  handoffMemory: UnsafeMutableRawBufferPointer,
  handoffPhysicalBase: UInt64,
  archive: KernelPhysicalAllocation,
  kernel: KernelPhysicalAllocation,
  panicRecord: KernelPhysicalAllocation? = nil,
  debugFixedGeneration: DebugQEMUFixedGeneration? = nil,
  mapCapacity: Int? = nil
) -> PreparedMeasuredKernelHandoff? {
  guard case .prepared(let installed) = preparation,
    validUEFIHandoffFirmwareTables(initialBootInfo),
    bootHandoffMachineEvidencePresent(initialBootInfo),
    processorHoldMatches(machine: installed.machine, hold: processorHold),
    kernel.base == installed.physicalBase,
    kernel.length == installed.reservationBytes,
    validExtent(kernel.base, length: kernel.length),
    installed.entryPhysical >= kernel.base,
    installed.entryPhysical - kernel.base < kernel.length
  else { return nil }

  let info = bootInfoForInstalledKernel(initialBootInfo, installed: installed)
  guard
    let written = writeCompleteHandoff(
      info,
      regions: regions,
      handoffMemory: handoffMemory,
      handoffPhysicalBase: handoffPhysicalBase,
      archive: LoaderExtent(base: archive.base, length: archive.length, kind: 7),
      archiveBytes: installed.measured.archiveBytes,
      kernel: LoaderExtent(base: kernel.base, length: kernel.length, kind: 1),
      panicRecord: panicRecord.map { LoaderExtent(base: $0.base, length: $0.length, kind: 9) },
      debugFixedGeneration: debugFixedGeneration,
      mapCapacity: mapCapacity),
    written.info.kernelVirtual == installed.virtualBase,
    written.info.kernelPhysical == installed.physicalBase,
    written.info.bootSetSize == installed.measured.archiveBytes
  else { return nil }

  return PreparedMeasuredKernelHandoff(
    installed: installed,
    bootInfo: written.info,
    bootInformation: KernelPhysicalAllocation(
      base: handoffPhysicalBase, length: UInt64(handoffMemory.count)),
    memoryMapCount: written.mapCount)
}

#if arch(arm64) || arch(riscv64) || (arch(x86_64) && (os(Windows) || TARBOOT_EFI_PE_COFF))
  /// UEFI adaptation of the measured-handoff composition. The loader page
  /// extents are still owned by this boot invocation and are identity-mapped
  /// after a successful `ExitBootServices`; they are never released back to
  /// firmware or reused for another boot attempt.
  @unsafe public func publishMeasuredKernelHandoffAfterFirmwareExit(
    preparation: KernelBootPreparation,
    processorHold: SecondaryProcessorHold,
    initialBootInfo: BootInfo,
    regions: UnsafeBufferPointer<FirmwareRegion>,
    storage: borrowing FirmwareBootServices.LoaderPages,
    archive: borrowing FirmwareBootServices.LoaderPages,
    kernel: borrowing FirmwareBootServices.LoaderPages,
    panicRecord: KernelPhysicalAllocation? = nil,
    debugFixedGeneration: DebugQEMUFixedGeneration? = nil,
    mapCapacity: Int? = nil
  ) -> PreparedMeasuredKernelHandoff? {
    guard storage.length <= UInt64(Int.max),
      let handoff = UnsafeMutableRawPointer(bitPattern: UInt(storage.base))
    else { return nil }
    return publishMeasuredKernelHandoffAfterFirmwareExit(
      preparation: preparation,
      processorHold: processorHold,
      initialBootInfo: initialBootInfo,
      regions: regions,
      handoffMemory: .init(start: handoff, count: Int(storage.length)),
      handoffPhysicalBase: storage.base,
      archive: KernelPhysicalAllocation(base: archive.base, length: archive.length),
      kernel: KernelPhysicalAllocation(base: kernel.base, length: kernel.length),
      panicRecord: panicRecord,
      debugFixedGeneration: debugFixedGeneration,
      mapCapacity: mapCapacity)
  }
#endif
