import KCore
internal import _Volatile

/// The virtual-memory extent of a caller-supplied byte or element buffer,
/// or nothing when the pointer arithmetic itself is not representable. These
/// addresses are used only for overlap refusal; they never confer ownership.
private func compositionBufferExtent(_ base: UnsafeRawPointer?, byteCount: Int) -> Range<UInt>? {
  guard let base, byteCount >= 0 else { return nil }
  let start = UInt(bitPattern: base)
  let (end, overflow) = start.addingReportingOverflow(UInt(byteCount))
  guard !overflow else { return nil }
  return start..<end
}

/// The virtual-memory extent of `count` contiguous elements, or nothing when
/// their byte arithmetic itself is not representable.
private func compositionElementExtent(
  _ base: UnsafeRawPointer?, count: Int, stride: Int
) -> Range<UInt>? {
  guard count >= 0, stride >= 0 else { return nil }
  let (bytes, overflow) = count.multipliedReportingOverflow(by: stride)
  guard !overflow else { return nil }
  return compositionBufferExtent(base, byteCount: bytes)
}


/// SHA-256 evidence of exactly the memory-map descriptor stream admitted
/// with the handoff. Only `mapCount` descriptors participate; unused pinning
/// capacity after them is caller memory, not immutable boot evidence.
private func compositionMemoryMapFingerprint(
  _ map: UnsafeRawBufferPointer, mapCount: UInt64
) -> InlineArray<32, UInt8>? {
  let (mapBytes, overflow) = mapCount.multipliedReportingOverflow(by: 32)
  guard !overflow, mapBytes <= UInt64(map.count), mapBytes <= UInt64(Int.max),
    let base = map.baseAddress
  else { return nil }
  return bootMeasurementSHA256(UnsafeRawBufferPointer(start: base, count: Int(mapBytes)))
}

/// Whether two map fingerprints are identical. The digest is evidence rather
/// than a secret, but the fixed-length loop avoids exposing a variable-time
/// prefix comparison as a matter of boot hygiene.
private func compositionSameMemoryMapFingerprint(
  _ left: borrowing InlineArray<32, UInt8>, _ right: borrowing InlineArray<32, UInt8>
) -> Bool {
  var difference: UInt8 = 0
  for index in 0..<32 { difference |= left[index] ^ right[index] }
  return difference == 0
}

/// A bounded byte-source window inside the pinned boot-set archive. It owns
/// no memory and is used only for canonical measurement-event identity bytes;
/// the payload itself is passed as the raw buffer the TPM sequence streams.
private struct BootSetArchiveSlice: ByteSource {
  let bytes: UnsafeRawBufferPointer
  let offset: UInt64
  let length: UInt64

  func byteCount() -> UInt64 { length }
  func byteAt(_ index: UInt64) -> UInt8 { bytes[Int(offset + index)] }
}

/// Byte-source view of a canonical path copied into composition-owned fixed
/// storage for the duration of one measurement transaction.
private struct CopiedMeasurementLabelBytes: ByteSource {
  let bytes: UnsafeRawBufferPointer

  func byteCount() -> UInt64 { UInt64(bytes.count) }
  func byteAt(_ index: UInt64) -> UInt8 { bytes[Int(index)] }
}

/// Continuity evidence and the fixed-storage canonical label snapshot used
/// by one boot-set process measurement transaction.
private struct BootSetProcessContinuity {
  var imageSHA256: InlineArray<32, UInt8>
  var pathBytes: InlineArray<256, UInt8>
  var pathLength: Int
}

/// The exact public DICE state after one successful runtime measurement.
private struct DiceMeasurementAdvance {
  var chain: InlineArray<32, UInt8>
  var derivations: UInt32
}

/// The exact reason one early-boot composition transition cannot occur.
/// Ordering refusals come from the heap establishment ordering evidence and
/// are never renumbered here; every other case is a consistency or admission
/// refusal of the phase that named it, in the phase's own evidence terms.
public enum EarlyBootCompositionFailure: Error, Equatable {
  case ordering(KernelHeapEstablishmentFailure)
  case handoffAdmission(HandoffAdmissionFailure)
  /// The map bytes presented for inventory establishment do not begin at the
  /// address the admitted boot information block published. The block's
  /// evidence is immutable, so a mismatch is never a second opinion about
  /// where the inventory lives: it is corruption or caller substitution.
  case memoryMapAddressMismatch(admitted: UInt64, presented: UInt64)
  case memoryMapTruncated(requiredBytes: UInt64, providedBytes: UInt64)
  /// The pinned map bytes no longer carry the exact descriptor stream they
  /// carried at handoff admission. Admission already proved these bytes
  /// well-formed, so malformed evidence here means they changed afterwards.
  case inventoryMapMutated(entryIndex: Int)
  case inventoryMapIncomplete
  /// The pinned descriptor stream is still well-formed enough to read but no
  /// longer carries the cryptographic fingerprint it had when handoff
  /// admission proved ownership. Because that stream is immutable machine
  /// evidence, every later ownership walk must refuse it rather than accept
  /// a well-formed substituted map as a second opinion.
  case memoryMapFingerprintMismatch
  case zeroUsableMemory
  case usableMemoryOverflow(entryIndex: Int)
  /// The inventory scratch cannot hold even the worst case of one usable
  /// extent per memory-map descriptor. The exact maximum is derivable from
  /// the immutable map before the first output write.
  case memoryInventoryScratchTooSmall(required: Int, provided: Int)
  /// The inventory scratch's pointer arithmetic is not representable.
  case invalidMemoryInventoryScratch
  /// The inventory scratch is not aligned for the region records it must
  /// carry. Writing there would manufacture corrupted inventory evidence.
  case misalignedMemoryInventoryScratch
  /// The inventory scratch overlaps the immutable boot-information block.
  case memoryInventoryScratchOverlapsBootBlock
  /// The inventory scratch overlaps the map bytes it is validated from.
  case memoryInventoryScratchOverlapsMap
  /// The inventory scratch overlaps an admitted processor-inventory artifact.
  /// Establishing memory inventory is a write transition too: it cannot
  /// destroy the immutable firmware order publication is bound to.
  case memoryInventoryScratchOverlapsProcessorInventory
  /// The inventory scratch overlaps the pinned event-log bytes of the
  /// admitted measured-boot evidence. The log is immutable handoff authority
  /// beyond its verification: attestation and DICE evidence read exactly
  /// these bytes, so a write transition cannot destroy them either.
  case memoryInventoryScratchOverlapsEventLog
  /// The inventory scratch overlaps the pinned boot-set bytes of the
  /// admitted measured-boot evidence, for the same immutable-evidence
  /// reason.
  case memoryInventoryScratchOverlapsBootSet
  /// Processor-inventory output overlaps the immutable boot-information block.
  case processorInventoryScratchOverlapsBootBlock
  /// Processor-inventory output overlaps the immutable memory-map bytes.
  case processorInventoryScratchOverlapsMap
  /// Processor-inventory output overlaps the admitted usable-memory inventory
  /// artifact.
  case processorInventoryScratchOverlapsMemoryInventory
  /// Processor-inventory output overlaps the other admitted processor-inventory
  /// artifact. Parsing may use every element of caller scratch before producing
  /// its final count, so the whole capacity is write evidence.
  case processorInventoryScratchOverlapsProcessorInventory
  /// Processor-inventory output overlaps admitted startup-controller mutable
  /// state. Inventory discovery is not a machine-ordering phase, so a caller
  /// can present another firmware inventory after startup admission; its
  /// parser still may not zero or write through the drive's transition bytes.
  case processorInventoryScratchOverlapsStartupState
  /// Processor-inventory output overlaps admitted capability-reduction mutable
  /// state.
  case processorInventoryScratchOverlapsCapabilityState
  /// Processor-inventory output overlaps the processor-publication artifact.
  /// Once publication has completed its entries are immutable machine evidence
  /// for security activation and later boot composition, never reusable scratch.
  case processorInventoryScratchOverlapsProcessorPublication
  /// Processor-inventory output overlaps the pinned event-log bytes of the
  /// admitted measured-boot evidence.
  case processorInventoryScratchOverlapsEventLog
  /// Processor-inventory output overlaps the pinned boot-set bytes of the
  /// admitted measured-boot evidence.
  case processorInventoryScratchOverlapsBootSet
  case processorPublication(CPUPublicationFailure)
  /// The publication output overlaps the immutable boot-information block.
  /// CPU publication is all-or-nothing, so this is exact pre-write evidence:
  /// accepting it would destroy the handoff authority while publishing the
  /// processors that handoff described.
  case processorPublicationScratchOverlapsBootBlock
  /// The publication output overlaps the immutable memory-map bytes.
  case processorPublicationScratchOverlapsMap
  /// The publication output overlaps the admitted usable-memory inventory
  /// artifact. The startup controller can only prove disjointness from its
  /// own inventory and state; this composition artifact is separate evidence.
  case processorPublicationScratchOverlapsMemoryInventory
  /// The publication output overlaps the admitted ACPI or device-tree
  /// processor-inventory artifact selected by the handoff.
  case processorPublicationScratchOverlapsProcessorInventory
  /// The publication output overlaps the pinned event-log bytes of the
  /// admitted measured-boot evidence. Publication's all-or-nothing write
  /// cannot destroy the immutable measurement authority of the machine it
  /// publishes.
  case processorPublicationScratchOverlapsEventLog
  /// The publication output overlaps the pinned boot-set bytes of the
  /// admitted measured-boot evidence.
  case processorPublicationScratchOverlapsBootSet
  /// The publication output overlaps admitted startup-controller mutable
  /// state. A controller proves disjointness only from its own state scratch;
  /// composition must also protect the mediated startup artifact when a
  /// substituted controller carrying separate state is presented.
  case processorPublicationScratchOverlapsStartupState
  /// The publication output overlaps admitted capability-reduction mutable
  /// state. Capability admission can precede publication even though security
  /// activation follows it, so the all-or-nothing publication write must not
  /// destroy the reduction evidence it will later intersect.
  case processorPublicationScratchOverlapsCapabilityState
  /// The startup controller's mutable state scratch overlaps the immutable
  /// boot-information block. Startup-state writes begin at controller
  /// admission and continue through every drive transition; composition
  /// refuses before its first use so the machine never boots over handoff
  /// evidence destroyed by the drive itself.
  case startupStateOverlapsBootBlock
  /// The startup controller's mutable state scratch overlaps the immutable
  /// memory-map bytes.
  case startupStateOverlapsMap
  /// The startup controller's mutable state scratch overlaps the admitted
  /// usable-memory inventory artifact.
  case startupStateOverlapsMemoryInventory
  /// The startup controller's mutable state scratch overlaps an admitted
  /// processor-inventory artifact. The controller proves its state disjoint
  /// only from its own inventory copy; the composition's admitted artifact
  /// is separate evidence the drive's writes must never destroy.
  case startupStateOverlapsProcessorInventory
  /// The startup controller's mutable state scratch overlaps the pinned
  /// event-log bytes of the admitted measured-boot evidence.
  case startupStateOverlapsEventLog
  /// The startup controller's mutable state scratch overlaps the pinned
  /// boot-set bytes of the admitted measured-boot evidence.
  case startupStateOverlapsBootSet
  /// The startup controller's mutable state scratch overlaps the admitted
  /// capability-reduction state scratch. Neither fixed state owner may
  /// corrupt the other's one-shot transition evidence.
  case startupStateOverlapsCapabilityState
  /// The unchanged failure evidence of startup-controller validation after
  /// the composition has proved the controller's state memory safe to write.
  case startupControllerAdmission(CPUStartupAdmissionFailure)
  /// The startup controller presented for a composition transition was not
  /// admitted through the composition. Direct construction zeroes its state
  /// scratch before the composition can prove that scratch disjoint from the
  /// immutable handoff, memory-map, inventory and measurement evidence, so
  /// it is never write-nothing boot evidence.
  case startupControllerNotAdmitted
  /// The composition's one startup-controller artifact already exists. A
  /// replacement cannot inherit or erase the first controller's admission
  /// and drive evidence.
  case startupControllerAlreadyAdmitted
  /// The controller presented for a composition transition no longer carries
  /// the exact memory identity admission proved. Copying an admitted
  /// controller value preserves the same backing evidence; reconstructing
  /// one over even the same memory does not.
  case startupControllerEvidenceMismatch(
    inventoryMemoryMatches: Bool, stateMemoryMatches: Bool)
  /// The capability reduction's mutable state scratch overlaps the immutable
  /// boot-information block.
  case capabilityStateOverlapsBootBlock
  /// The capability reduction's mutable state scratch overlaps the immutable
  /// memory-map bytes.
  case capabilityStateOverlapsMap
  /// The capability reduction's mutable state scratch overlaps the admitted
  /// usable-memory inventory artifact.
  case capabilityStateOverlapsMemoryInventory
  /// The capability reduction's mutable state scratch overlaps an admitted
  /// processor-inventory artifact.
  case capabilityStateOverlapsProcessorInventory
  /// The capability reduction's mutable state scratch overlaps the pinned
  /// event-log bytes of the admitted measured-boot evidence.
  case capabilityStateOverlapsEventLog
  /// The capability reduction's mutable state scratch overlaps the pinned
  /// boot-set bytes of the admitted measured-boot evidence.
  case capabilityStateOverlapsBootSet
  /// The capability reduction's mutable state scratch overlaps the admitted
  /// startup-controller state scratch.
  case capabilityStateOverlapsStartupState
  /// The capability reduction's mutable state scratch overlaps the published
  /// processor table. Admission zeroes the whole state buffer before the
  /// machine-security intersection begins, so a buffer aliasing publication
  /// would erase the machine population it claims to describe.
  case capabilityStateOverlapsProcessorPublication
  /// The unchanged failure evidence of capability-reduction validation after
  /// the composition has proved its state memory safe to write.
  case capabilityReductionAdmission(ProcessorCapabilityAdmissionFailure)
  /// The capability reduction presented for machine-security activation was
  /// not admitted through the composition. Direct construction zeroes its
  /// state scratch before the composition can prove that scratch disjoint
  /// from immutable boot evidence, so it is never write-nothing evidence.
  case capabilityReductionNotAdmitted
  /// The composition's one capability-reduction artifact already exists.
  /// Machine security has one machine-wide answer; a replacement cannot
  /// become a second opinion about it.
  case capabilityReductionAlreadyAdmitted
  /// The capability reduction presented for activation no longer carries the
  /// exact memory identity admission proved.
  case capabilityReductionEvidenceMismatch(
    stateMemoryMatches: Bool, populationMatches: Bool)
  /// The capability reduction's population is not the published processor
  /// population. Machine security cannot activate over a different machine
  /// than the one whose processors were published.
  case capabilityPopulationMismatch(publishedProcessors: Int, capabilityPopulation: Int)
  case capabilityEvidence(ProcessorCapabilityReductionFailure)
  /// A UEFI handoff must admit its runtime services before the memory
  /// inventory transition. Raw firmware with no system-table root does not
  /// use this phase at all.
  case runtimeServicesNotAdmitted
  /// Runtime-service admission was requested on a handoff whose UEFI
  /// system-table root is absent. Absence is exact machine evidence, not a
  /// service table to validate.
  case runtimeServicesAbsentInHandoff
  /// The complete runtime-services artifact already exists. Re-validation
  /// cannot replace it because the boot's authority is the first validated
  /// table, not whichever bytes a later caller pins.
  case runtimeServicesAlreadyAdmitted
  /// The unchanged failure evidence of total UEFI table validation.
  case runtimeServicesAdmission(UEFIRuntimeServicesFailure)
  /// The checksum-valid runtime-service evidence is not owned the way the
  /// immutable handoff memory map requires: table bytes overlap allocator
  /// memory or lack non-allocator backing, or a callable entry point is not
  /// firmware-runtime code. Invocation against unowned memory is never exact
  /// machine evidence.
  case runtimeServicesOwnership(UEFIRuntimeServicesOwnershipFailure)
  /// Processor publication requires the architecture firmware inventory as
  /// composition evidence. Discovery is one-shot and bound to the handoff's
  /// immutable root, never to a caller-supplied table address.
  case processorInventoryNotAdmitted
  /// x64 has no device-tree processor inventory format in Tarwin. Without
  /// the ACPI root there is no firmware processor inventory to publish.
  case processorInventoryAbsentInHandoff
  /// The complete processor inventory artifact already exists. Re-discovery
  /// cannot replace it because publication is bound to the first validated
  /// inventory, not whichever bytes a later caller pins.
  case processorInventoryAlreadyAdmitted
  /// The unchanged failure evidence of ACPI root-chain and MADT validation.
  case processorInventoryAdmission(ACPIProcessorDiscoveryFailure)
  /// The complete checksum-covered ACPI root chain whose inventory was
  /// admitted is not owned the way the immutable handoff memory map
  /// requires. The structural handoff proof covers only the RSDP prefix;
  /// allocator overlap or missing non-allocator backing anywhere in the
  /// root, XSDT or MADT extents is exact refusal evidence before the
  /// inventory artifact exists.
  case acpiInventoryOwnership(ACPIInventoryOwnershipFailure)
  /// The unchanged failure evidence of flattened-device-tree `/cpus`
  /// validation for a device-tree processor inventory.
  case deviceTreeInventoryAdmission(DeviceTreeProcessorInventoryFailure)
  /// The complete device tree whose inventory was admitted is not owned the
  /// way the immutable handoff memory map requires. The structural handoff
  /// proof covers only the header prefix; allocator overlap or missing
  /// non-allocator backing anywhere in the full tree is exact refusal
  /// evidence before the inventory artifact exists.
  case deviceTreeInventoryOwnership(DeviceTreeOwnershipFailure)
  /// The startup controller is for a different processor family than the
  /// inventory admission parsed. Equal hardware numbers in another family are
  /// not evidence for this machine.
  case processorInventoryFamilyMismatch(admitted: ProcessorFamily, startup: ProcessorFamily)
  /// The startup controller's population is not the admitted firmware
  /// inventory's population.
  case processorInventoryPopulationMismatch(admittedProcessors: Int, startupProcessors: Int)
  /// One startup-controller entry does not carry the admitted inventory's
  /// exact hardware and ACPI identities at the same immutable index.
  case processorInventoryIdentityMismatch(inventoryIndex: Int)
  /// Startup-controller admission requires the typestate proof that the
  /// architecture entry path freshly established the §6.6 processor-hold
  /// invariant. Without it, the composition has only a firmware inventory,
  /// not evidence that every secondary was still held when the kernel was
  /// handed control.
  case secondaryProcessorHoldNotAdmitted
  /// The machine's one processor-hold artifact already exists. The proof is
  /// live entry evidence, so a second artifact cannot replace the answer the
  /// machine gave at handoff.
  case secondaryProcessorHoldAlreadyAdmitted
  /// The hold artifact was gathered for another processor family than the
  /// firmware inventory or startup controller it is presented with.
  case secondaryProcessorHoldFamilyMismatch(hold: ProcessorFamily, startup: ProcessorFamily)
  /// The hold artifact covers a different processor population than the
  /// admitted immutable firmware inventory.
  case secondaryProcessorHoldPopulationMismatch(holdProcessors: Int, admittedProcessors: Int)
  /// The hold artifact's immutable inventory fingerprint is not the admitted
  /// inventory's exact hardware/ACPI identity sequence in firmware order.
  case secondaryProcessorHoldInventoryMismatch
  /// The startup controller names a different boot processor than the one
  /// the handoff hold evidence proved running or started.
  case secondaryProcessorHoldBootMismatch(holdBootHardwareID: UInt64, startupBootHardwareID: UInt64)
  /// x64 publication over the ACPI multiprocessor-wakeup mailbox transport
  /// requires the mailbox binding artifact. Startup over a doorbell whose
  /// ownership and first-use state were never proven is not exact evidence.
  case wakeupMailboxNotAdmitted
  /// Wakeup-mailbox admission was requested on a handoff whose ACPI root is
  /// absent. x64 has no other firmware table the mailbox record can live in.
  case wakeupMailboxAbsentInHandoff
  /// The complete mailbox binding artifact already exists. Re-validation
  /// cannot replace it because the boot's authority is the first validated
  /// mechanism, not whichever bytes a later caller pins.
  case wakeupMailboxAlreadyAdmitted
  /// The checksum-valid MADT carries no multiprocessor-wakeup record. The
  /// machine's x64 startup transport is INIT-SIPI-SIPI; asking the mailbox
  /// phase to produce a mechanism firmware never offered is exact evidence
  /// of a caller mistake, not an empty artifact.
  case wakeupMailboxAbsentInFirmware
  /// The unchanged failure evidence of ACPI root-chain and MADT
  /// multiprocessor-wakeup record validation.
  case wakeupMailboxDiscovery(ACPIX64WakeupMailboxDiscoveryFailure)
  /// The complete checksum-covered ACPI root chain whose mailbox record was
  /// discovered is not owned the way the immutable handoff memory map
  /// requires. Without this binding, allocator-owned or unbacked table bytes
  /// could become startup-mechanism authority merely because their checksums
  /// were valid in one reading.
  case wakeupMailboxACPIOwnership(ACPIInventoryOwnershipFailure)
  /// The unchanged failure evidence of mailbox binding against the
  /// immutable handoff memory map and caller-pinned physical memory.
  case wakeupMailboxBinding(X64WakeupMailboxBindingFailure)
  /// aarch64 publication over the PSCI CPU_ON transport requires the
  /// admitted PSCI artifact. Startup over a secure-monitor interface
  /// whose presence, conduit and version-usable form were never proven is
  /// not exact evidence.
  case psciNotAdmitted
  /// The complete PSCI artifact already exists. Re-validation cannot
  /// replace it because the boot's authority is the first validated
  /// mechanism description, not whichever bytes a later caller pins.
  case psciAlreadyAdmitted
  /// The unchanged failure evidence of flattened-device-tree `/psci`
  /// validation when the handoff carries the device-tree root.
  case psciTreeAdmission(AArch64PSCITreeFailure)
  /// The complete device tree whose `/psci` mechanism was admitted is not
  /// owned the way the immutable handoff memory map requires. Without this
  /// binding, allocator-owned or unbacked tree bytes could become
  /// startup-mechanism authority merely because they parsed in one reading.
  case psciTreeOwnership(DeviceTreeOwnershipFailure)
  /// The unchanged failure evidence of fixed-ACPI-table PSCI validation
  /// when the handoff carries only the ACPI root.
  case psciACPIAdmission(AArch64PSCIACPIFailure)
  /// The complete checksum-covered ACPI root chain whose fixed-table PSCI
  /// evidence was admitted is not owned the way the immutable handoff
  /// memory map requires. The processor-inventory binding covers the MADT
  /// chain only: allocator overlap or missing non-allocator backing of the
  /// root, XSDT or fixed table is exact refusal evidence before the
  /// mechanism artifact exists.
  case psciACPIOwnership(ACPIAArch64PSCIOwnershipFailure)
  /// rv64 publication over the SBI HSM `hart_start` transport requires the
  /// admitted HSM presence evidence. Startup over a machine-mode interface
  /// whose extension was never probed present is not exact evidence.
  case sbiHSMNotAdmitted
  /// The HSM presence evidence is already admitted. Admission is the probe
  /// answer itself, so re-admission cannot replace the first answer the
  /// machine gave; a probe refusal or absence is not consumed and may be
  /// retried because the probe changes no machine state.
  case sbiHSMAlreadyAdmitted
  /// The unchanged failure evidence of the base-extension probe for the
  /// HSM extension identifier.
  case sbiHSMProbe(RV64SBIHSMProbeFailure)
  /// x64 publication or the secondary-startup drive over either x64
  /// transport requires the admitted trampoline artifact. Both x64
  /// transactions release the secondary onto one copied real-mode page:
  /// startup over a page whose ownership by the boot memory composition
  /// was never proven is not exact evidence.
  case x64TrampolineNotAdmitted
  /// The complete trampoline artifact already exists. Re-validation
  /// cannot replace it because the boot's authority is the first
  /// validated page, not whichever address a later caller pins.
  case x64TrampolineAlreadyAdmitted
  /// The presented trampoline page is zero, not aligned to its one
  /// 4 KiB page or outside the architectural below-1-MiB startup window.
  case malformedX64Trampoline(address: UInt64)
  /// The presented trampoline page is not wholly inside exactly one
  /// admitted usable-memory-inventory region. The copy would either
  /// destroy memory the boot allocator does not own — firmware tables,
  /// the immutable handoff evidence itself or nothing backed at all —
  /// or straddle a hole no single region backs.
  case x64TrampolineOutsideUsableMemory(address: UInt64)
  /// aarch64 or rv64 startup over a direct kernel-memory entry, and heap
  /// establishment over a randomized allocator range, require the admitted
  /// measured-kernel extent. Without that artifact the composition can prove
  /// allocator memory wrong but can prove neither that a presented entry is
  /// kernel memory nor that the allocator draw is disjoint from the kernel
  /// image.
  case kernelImageExtentNotAdmitted
  /// The complete measured-kernel extent artifact already exists. The
  /// boot's authority is the first extent proven against the immutable
  /// handoff map, not whichever length a later caller presents.
  case kernelImageExtentAlreadyAdmitted
  /// The presented kernel extent does not begin at the immutable block's
  /// physical kernel base. The block cannot have two opinions about where
  /// the measured image starts.
  case kernelImageExtentBaseMismatch(admitted: UInt64, presented: UInt64)
  /// The presented kernel extent is zero bytes, shorter than the 4 KiB
  /// structural kernel prefix handoff admission already proved, or not
  /// representable without wraparound.
  case malformedKernelImageExtent(base: UInt64, length: UInt64)
  /// The same measured length does not form a representable virtual extent
  /// at the immutable kernel virtual base. Tarwin's loader installs one
  /// zero-based image extent by sliding it to that base, so the physical and
  /// virtual reservations have the same length; a wrapped virtual extent can
  /// never be the image the handoff describes.
  case malformedKernelVirtualExtent(base: UInt64, length: UInt64)
  /// The randomized allocator range presented for heap establishment
  /// overlaps the measured kernel image's virtual extent. Mapping heap
  /// backing there would destroy or contend with kernel code and data, so
  /// the draw is exact pre-establishment refusal evidence rather than a
  /// layout the composition may consume.
  case allocatorRangeOverlapsKernelImage(
    allocatorBase: UInt64, allocatorLength: UInt64,
    kernelBase: UInt64, kernelLength: UInt64)
  /// The immutable handoff memory map does not own the complete measured
  /// kernel reservation as reserved memory, or the pinned map bytes were
  /// mutated after admission.
  case kernelImageOwnership(KernelImageOwnershipFailure)
  /// A transport-specific startup drive was requested for a controller
  /// admitted for another transport. The controller's transport is
  /// immutable admission evidence, so issuing the requested doorbell would
  /// start the same processor through a mechanism the composition never
  /// proved for this controller. On x64 the mismatch can be the other x64
  /// transport; on every architecture it is also exact evidence when the
  /// caller reaches for a drive surface of a different architecture than
  /// the machine the controller was validated against.
  case startupTransportMismatch(
    required: CPUStartupTransport, presented: CPUStartupTransport)
  /// The composition's one secondary-startup drive attempt is already
  /// consumed. Consumption happens before the first machine-visible
  /// doorbell and is never reset, whether the drive completed or failed:
  /// a second attempt could start the same processor twice, because an
  /// architecture transaction failure does not prove its doorbell never
  /// reached the machine.
  case secondaryStartupAlreadyDriven
  /// Publication of a population with secondary processors was requested
  /// without any startup drive through the composition. The controller's
  /// all-or-nothing entry evidence can only prove what its state scratch
  /// records, not how those transitions were driven: the raw drive outside
  /// the composition, or a substitute issue closure, writes the same
  /// one-shot states without any of the composition's mechanism,
  /// trampoline or entry-point proofs. A population of one has no
  /// secondaries to drive, so a boot-processor-only machine publishes
  /// without the drive. A drive that was consumed and failed does not
  /// reach this evidence: its unentered secondaries are the controller's
  /// own all-or-nothing publication refusal instead.
  case secondaryStartupNotDriven
  /// The controller presented for publication is not the controller evidence
  /// the composition's one secondary-startup drive consumed. The boolean
  /// fields report exactly which evidence still matches the drive: a
  /// controller copied as a value after the drive shares the same immutable
  /// inventory memory, mutable startup-state memory and internal drive proof
  /// and is the same evidence, while a freshly written controller only
  /// repeats identities and can manufacture the same terminal states outside
  /// the composition's mechanism, trampoline and entry-point proofs — even
  /// when the caller reuses the same backing memory for the replacement.
  case secondaryStartupControllerEvidenceMismatch(
    inventoryMemoryMatches: Bool, stateMemoryMatches: Bool,
    compositionDriveEvidenceMatches: Bool)
  /// The secondary kernel entry presented to an aarch64 or rv64 startup
  /// drive lies inside one admitted usable-memory-inventory region. Those
  /// drives release the processor directly at the entry in kernel memory,
  /// and kernel memory is never allocator-usable: the handoff covers the
  /// kernel image outside the usable inventory, because memory the boot
  /// allocator can hand out and overwrite cannot hold the entry code of a
  /// processor that has not started yet. An entry inside usable memory is
  /// therefore exact evidence that the address is not kernel memory at
  /// all — caller substitution or corruption — rather than a valid entry
  /// the composition cannot prove. The x64 drives have no such refusal
  /// because their architectural entry is the copied trampoline, which
  /// BO-139 requires inside exactly one usable region.
  case startupEntryInUsableMemory(entryPoint: UInt64, regionIndex: Int)
  /// The secondary kernel entry presented to an aarch64 or rv64 startup
  /// drive is outside the admitted measured-kernel extent. CPU_ON and
  /// `hart_start` release the processor directly at that physical entry;
  /// once the exact kernel reservation is composition evidence, an entry
  /// outside it is caller substitution or corruption rather than kernel
  /// memory the composition merely failed to prove. Containment is
  /// half-open: the first byte beyond the image is outside it.
  case startupEntryOutsideKernelImage(entryPoint: UInt64)
  /// Heap establishment requires the admitted boot-processor entry-state
  /// artifact. Section 6.6 is part of the handoff contract: without the
  /// validated artifact the composition has a boot block and processor
  /// population but no proof that the machine handed control in the
  /// architectural state those artifacts presume.
  case kernelEntryNotAdmitted
  /// The machine's one boot-processor entry-state artifact already exists.
  /// The sample is evidence of the handoff instant, so a later sample cannot
  /// replace or reconsider it.
  case kernelEntryAlreadyAdmitted
  /// The entry-state sample names a different physical boot-information
  /// block than the composition independently admitted. Even architecturally
  /// valid registers are then evidence for another handoff, not this machine.
  case kernelEntryHandoffAddressMismatch(admitted: UInt64, evidence: UInt64)
  /// The entry-state artifact's architecture is not the processor family
  /// whose population was published. A valid sample for another architecture
  /// can never satisfy this machine's §6.6 handoff contract.
  case kernelEntryFamilyMismatch(entry: ProcessorFamily, published: ProcessorFamily)
  /// On rv64 the hart identity carried in `a0` is not the boot processor
  /// whose identity the published firmware inventory and startup controller
  /// used. AArch64 and x64 carry no architectural boot-processor identity in
  /// their entry registers, so this evidence is rv64-specific.
  case kernelEntryBootProcessorMismatch(entryBootHardwareID: UInt64, publishedBootHardwareID: UInt64)
  /// RV64 interrupt-file admission requires the validated rv64 kernel-entry
  /// artifact because only that handoff-instant evidence names which hart is
  /// the boot hart. A firmware inventory alone cannot choose it.
  case rv64BootInterruptFileKernelEntryNotAdmitted
  /// The boot hart's exact interrupt-file width artifact already exists.
  /// Firmware topology evidence is immutable for this boot, so a later root
  /// or reading cannot replace the first owned answer.
  case rv64BootInterruptFileAlreadyAdmitted
  /// Heap establishment on rv64 requires the exact interrupt-file width
  /// artifact. The soft-reboot ownership boundary erases indirect IMSIC
  /// banks by that width; without it the kernel cannot both make the machine
  /// usable and preserve an exact later handoff boundary.
  case rv64BootInterruptFileNotAdmitted
  /// The handoff contains neither a device-tree root nor an ACPI root from
  /// which rv64 interrupt topology can be proven.
  case rv64BootInterruptEvidenceAbsentInHandoff
  /// The unchanged failure evidence of locating the checksum-covered ACPI
  /// root chain and MADT for interrupt-topology admission.
  case rv64BootInterruptACPILocation(ACPIFirmwareDiscoveryFailure)
  /// The complete ACPI root chain whose interrupt topology was read is not
  /// owned as immutable non-allocator firmware evidence by the handoff map.
  case rv64BootInterruptACPIOwnership(ACPIInventoryOwnershipFailure)
  /// The complete device tree whose interrupt topology was read is not owned
  /// as immutable non-allocator firmware evidence by the handoff map.
  case rv64BootInterruptDeviceTreeOwnership(DeviceTreeOwnershipFailure)
  /// Firmware does not prove one enabled supervisor IMSIC interrupt file
  /// with an architecturally valid implemented-width count routed to the
  /// boot hart. Missing, malformed, ambiguous and impossible evidence are
  /// all inert negative evidence here because none names banks the kernel
  /// may later erase.
  case rv64BootInterruptFileAbsent(bootHardwareID: UInt64)
  /// Firmware proves the boot hart's interrupt file but no enabled wired
  /// APLIC domain whose messages reach that file. Tarwin's rv64 interrupt
  /// admission requires the complete file-plus-wired-domain pair.
  case rv64BootInterruptWiredDomainAbsent(bootHardwareID: UInt64)
  /// The admitted interrupt-file artifact names a different hart than the
  /// published boot processor. This should already be impossible through the
  /// kernel-entry binding; retaining the exact comparison at the terminal
  /// heap transition prevents a substituted artifact from becoming machine
  /// evidence.
  case rv64BootInterruptFileBootProcessorMismatch(
    artifactBootHardwareID: UInt64, publishedBootHardwareID: UInt64)
  /// The unchanged exact failure evidence of the aarch64 entry-state
  /// validator.
  case aarch64KernelEntryState(AArch64KernelEntryStateFailure)
  /// The unchanged exact failure evidence of the x64 entry-state validator.
  case x64KernelEntryState(X64KernelEntryStateFailure)
  /// The unchanged exact failure evidence of the rv64 entry-state validator.
  case rv64KernelEntryState(RV64KernelEntryStateFailure)
  /// Heap establishment requires the admitted boot entropy evidence. The
  /// randomized allocator-range draw has no authority on a machine whose
  /// boot seed was never validated, because nothing proves the draw is not
  /// a caller-chosen fixed layout.
  case bootEntropyNotAdmitted
  /// The boot entropy evidence is already admitted. Re-validation cannot
  /// replace it because the seed's authority is the immutable admitted
  /// block, not whichever reading a later caller prefers.
  case bootEntropyAlreadyAdmitted
  /// Every entropy word of the admitted immutable block is zero. The boot
  /// loader's entropy collection fails closed rather than handing over an
  /// absent seed, so zero words in an admitted block are corruption or
  /// substitution evidence, never an empty machine secret.
  case zeroBootEntropy
  /// The admitted seed was already handed to its one consumer. A second
  /// handout would copy the machine's boot secret into a second owner, so
  /// the composition refuses exactly rather than aliasing it.
  case bootSeedAlreadyTaken
  /// Heap establishment requires the seed's exact-once handout to kernel
  /// randomness. The allocator-range base is caller-supplied, so a seed
  /// still owned by the composition is proof that randomness did not
  /// consume the machine secret through the one transfer the composition
  /// provides; admitting entropy alone cannot authorise the range draw.
  case bootSeedNotTaken
  /// Heap establishment requires the verified measured-boot artifact.
  /// Without it the machine has only a handed log claim, not proof that
  /// the live measurement registers carry this boot's boot-set and
  /// configuration measurements.
  case measuredBootNotAdmitted
  /// The complete measured-boot artifact already exists. Re-verification
  /// cannot replace it because the boot's authority is the first log
  /// proven against the live machine, not whichever bytes a later caller
  /// pins.
  case measuredBootAlreadyAdmitted
  /// The immutable admitted block carries no event log. A Tarwin boot
  /// measures its boot set, so the absent extent is exact machine evidence
  /// of an unmeasured boot, never an empty artifact.
  case measuredBootLogAbsentInHandoff
  /// The log bytes presented for verification do not begin at, or do not
  /// exactly cover, the extent the admitted boot information block
  /// published. The block's evidence is immutable, so a mismatch is never
  /// a second opinion about where the log lives: it is corruption or
  /// caller substitution.
  case measuredBootLogExtentMismatch(
    admittedAddress: UInt64, admittedBytes: UInt64,
    presentedAddress: UInt64, presentedBytes: UInt64)
  /// The boot-set bytes presented for verification do not begin at, or do
  /// not exactly cover, the extent the admitted boot information block
  /// published, for the same immutable-evidence reason.
  case measuredBootSetExtentMismatch(
    admittedAddress: UInt64, admittedBytes: UInt64,
    presentedAddress: UInt64, presentedBytes: UInt64)
  /// The unchanged failure evidence of measured-boot log verification
  /// against the handed boot set and the machine's live PCRs.
  case measuredBootVerification(MeasuredBootVerificationFailure)
  /// The unchanged failure evidence of measured-boot log verification on a
  /// DICE secure-element machine, including exact derivation-count binding.
  case diceMeasuredBootVerification(DiceMeasuredBootVerificationFailure)
  /// The secure element's public state could not be read at a measurement
  /// boundary. The mailbox itself terminal-stops on transport uncertainty;
  /// composition does not pretend the measurement chain is known.
  case diceSecureElementStateUnreadable
  /// A DICE runtime measurement was requested without a DICE-admitted
  /// measured-boot artifact. On a TPM handoff, or before either admission,
  /// the composition has no baseline public chain whose continuity it can
  /// protect.
  case diceMeasurementAuthorityAbsent
  /// The secure element's public chain or derivation count no longer equals
  /// the composition's tracked measurement state. An unrecorded derivation
  /// cannot be adopted into the TCG log as though it had been measured there.
  case diceMeasurementChainDiverged
  /// Runtime measurement was requested after derivation was locked. This is
  /// machine-state refusal before any derivation and does not stop the log.
  case diceMeasurementDerivationLocked
  /// Runtime measurement was requested with the derivation count exhausted.
  /// This is machine-state refusal before any derivation and does not stop
  /// the log.
  case diceMeasurementDerivationCountExhausted
  /// A TPM runtime measurement was requested after the handoff had been
  /// admitted as a DICE secure-element machine. The two machine measurement
  /// authorities are never interchangeable within one boot composition.
  case tpmMeasurementOnDiceMachine
  /// The immutable handoff's developer-mode security bit disagrees with the
  /// measured-boot log proven against the live machine. Tarboot derives both
  /// facts from the same protected developer-mode state and measures the mode
  /// explicitly so attestation can expose it; a difference is therefore never
  /// a valid machine variation. It is exact corruption or substitution
  /// evidence of either the handoff block or the log.
  case measuredBootSecurityStateMismatch(
    handoffDeveloperMode: Bool, measuredDeveloperMode: Bool)
  /// Heap establishment requires the digest-validated inventory of the
  /// measured boot set. Without it the kernel has measurement evidence but
  /// not the fixed early-process, driver and system-root extents it must
  /// compose before dynamic allocation exists.
  case bootSetInventoryNotAdmitted
  /// The composition's one boot-set inventory artifact already exists. The
  /// inventory is the first complete digest-validated reading of immutable
  /// measured bytes, not a replaceable later opinion.
  case bootSetInventoryAlreadyAdmitted
  /// The pinned boot-set bytes changed after measured-boot verification.
  /// A well-formed archive replacement is still substitution evidence rather
  /// than inventory of the software the live machine measured.
  case measuredBootSetMutated
  /// The unchanged failure evidence of complete kernel boot-set inventory
  /// validation and member-digest verification.
  case bootSetInventory(KernelBootSetInventoryFailure)
  /// The verified PCR 9 configuration event does not carry SHA-256 over the
  /// exact `boot.json` payload bytes of the measured boot-set inventory.
  /// PCR replay and live-register equality prove only that the machine
  /// extended whatever digest the event carries; they do not prove that
  /// digest describes the configuration member. A mismatch is therefore
  /// exact measurement substitution evidence, not an archive-shape failure.
  case bootConfigurationMeasurementDigestMismatch
  /// The composition's one boot-configuration artifact already exists. The
  /// closed canonical bytes are immutable measured evidence, so a later parse
  /// is never a replacement answer.
  case bootConfigurationAlreadyAdmitted
  /// A security-critical boot-state transition was requested before the
  /// measured configuration had been admitted and bound to the handoff.
  /// Without that artifact the slot being confirmed is only a loader-written
  /// field, not evidence proven consistent with the measured boot set.
  case bootConfigurationNotAdmitted
  /// The digest-validated `boot.json` member is not the closed canonical
  /// configuration format of this train.
  case bootConfigurationParse(KernelBootConfigurationParseFailure)
  /// TBIB's slot does not equal the slot named by the measured boot
  /// configuration. Tarboot derives both facts from the same authenticated
  /// bytes; a difference is handoff corruption or substitution evidence.
  case bootConfigurationSlotMismatch(configuration: UInt8, handoff: UInt8)
  /// TBIB's command-option bits do not equal the measured configuration's
  /// requested kernel options. The bits themselves remain train policy, but
  /// equality is boot-protocol evidence rather than interpretation.
  case bootCommandOptionsMismatch(configuration: UInt64, handoff: UInt64)
  /// The composition's one writable measured-boot log continuation has
  /// already been issued. The continuation owns append authority for the
  /// machine's one measurement chain; a second owner could fork the log even
  /// if both began from the same verified prefix.
  case measuredBootLogContinuationAlreadyAdmitted
  /// The verified handed log changed after admission, before its exact prefix
  /// could be copied into continuation memory. Structural well-formedness is
  /// not enough here because a well-formed substituted log is still not the
  /// evidence the live PCRs were verified against.
  case measuredBootLogMutated
  /// The continuation buffer's pointer arithmetic is not representable, so
  /// the composition cannot prove what its writes would overlap.
  case invalidMeasuredBootLogContinuationMemory
  /// The continuation buffer cannot hold the verified prefix plus the
  /// smallest one-byte-label runtime event. Such a boot could never perform
  /// the runtime measurements §6.4 requires, so this is exact caller evidence
  /// before any byte is copied.
  case measuredBootLogContinuationCapacityTooSmall(required: Int, provided: Int)
  /// The continuation memory overlaps the immutable boot-information block.
  case measuredBootLogContinuationOverlapsBootBlock
  /// The continuation memory overlaps the immutable memory-map bytes.
  case measuredBootLogContinuationOverlapsMap
  /// The continuation memory overlaps the immutable handed event log it is
  /// meant to copy. Copying through an alias could turn source mutation into
  /// fabricated append evidence.
  case measuredBootLogContinuationOverlapsEventLog
  /// The continuation memory overlaps the immutable measured boot-set bytes.
  case measuredBootLogContinuationOverlapsBootSet
  /// The continuation memory overlaps the admitted usable-memory inventory
  /// artifact.
  case measuredBootLogContinuationOverlapsMemoryInventory
  /// The continuation memory overlaps an admitted processor-inventory artifact.
  case measuredBootLogContinuationOverlapsProcessorInventory
  /// The continuation memory overlaps admitted startup-controller mutable state.
  case measuredBootLogContinuationOverlapsStartupState
  /// The continuation memory overlaps admitted capability-reduction mutable state.
  case measuredBootLogContinuationOverlapsCapabilityState
  /// The continuation memory overlaps the published processor table. Copying
  /// the verified log prefix is itself a write transition and may happen after
  /// publication, so it cannot erase the machine's processor evidence.
  case measuredBootLogContinuationOverlapsProcessorPublication
  /// Memory-inventory scratch overlaps the writable measured-boot continuation.
  case memoryInventoryScratchOverlapsMeasurementContinuation
  /// Processor-inventory output overlaps the writable measured-boot continuation.
  case processorInventoryScratchOverlapsMeasurementContinuation
  /// Processor-publication output overlaps the writable measured-boot continuation.
  case processorPublicationScratchOverlapsMeasurementContinuation
  /// Startup-controller mutable state overlaps the writable measured-boot continuation.
  case startupStateOverlapsMeasurementContinuation
  /// Capability-reduction mutable state overlaps the writable measured-boot continuation.
  case capabilityStateOverlapsMeasurementContinuation
  /// Runtime boot-success confirmation was requested before early boot had
  /// established the kernel heap. Section 6.5 allows `tessera.init` to mark
  /// the slot successful only after system services are up; those services
  /// cannot exist before the kernel completed this composition, so an earlier
  /// request is exact ordering evidence rather than a durable success write.
  case bootSuccessBeforeHeapEstablished
  /// The composition's one early-console admission has already been consumed.
  /// This includes admissions that answered no console because the machine is
  /// not a debug image or has no usable linear aperture: that negative answer
  /// is machine evidence too, not an invitation to ask again with different
  /// caller intent.
  case debugConsoleAlreadyAdmitted
  /// The composition's one 16550A serial-console admission has already been
  /// consumed. This includes an admission that answered no console because
  /// the machine is not a debug image: that negative answer is immutable
  /// machine evidence, not an invitation to ask again.
  case uartConsoleAlreadyAdmitted
  /// ACPI serial-console discovery was requested on a handoff whose RSDP
  /// root is absent. A device-tree or board-specific boot must use its own
  /// hardware evidence rather than manufacturing ACPI evidence from nothing.
  case acpiSerialConsoleAbsentInHandoff
  /// The complete ACPI serial-console evidence answer already exists. This
  /// includes a positive artifact and negative evidence that firmware
  /// publishes no usable 16550 console; neither answer can be replaced by a
  /// later reading of mutable table memory.
  case acpiSerialConsoleAlreadyAdmitted
  /// The unchanged failure evidence of checksum-valid ACPI root-chain and
  /// SPCR validation.
  case acpiSerialConsoleDiscovery(ACPISerial16550DiscoveryFailure)
  /// The checksum-covered RSDP, XSDT and SPCR bytes of the serial-console
  /// evidence are not owned the way the immutable handoff memory map
  /// requires. Ownership is bound even for valid negative evidence because
  /// deciding that no console exists is still a decision about the machine.
  case acpiSerialConsoleOwnership(ACPISerialConsoleOwnershipFailure)
  /// ACPI TPM2 discovery was requested on a handoff with no RSDP root.
  case acpiTPM2AbsentInHandoff
  /// The complete TPM2 evidence answer, including valid absence, already exists.
  case acpiTPM2AlreadyAdmitted
  /// Checksum-valid ACPI root-chain or TPM2-table validation refused the evidence.
  case acpiTPM2Discovery(ACPITPM2DiscoveryFailure)
  /// The checksum-covered TPM2 evidence chain is not owned as immutable
  /// firmware memory, or its control area overlaps allocator memory.
  case acpiTPM2Ownership(ACPITPM2OwnershipFailure)
  /// The TPM2 table's nonzero event-log address contradicts TBIB's immutable
  /// event-log address.
  case acpiTPM2EventLogAddressMismatch(table: UInt64, handoff: UInt64)
  /// The TPM2 table's nonzero firmware log area is smaller than the used log
  /// extent TBIB carries.
  case acpiTPM2EventLogCapacityTooSmall(tableBytes: UInt32, handoffBytes: UInt64)
  /// CRB control-surface admission was requested before the composition had
  /// admitted the complete ACPI TPM2 table answer. Table evidence is the
  /// machine proof selecting the transport; a caller cannot substitute it.
  case tpmCRBBeforeACPITPM2
  /// ACPI's complete answer is valid absence of a TPM2 table, so the machine
  /// has no CRB control surface to admit.
  case tpmCRBInterfaceAbsent
  /// The machine's one CRB control-surface authority has already been issued.
  case tpmCRBControlAlreadyAdmitted
  /// The TPM2 table selects a command-buffer form whose start doorbell is not
  /// the direct CRB start write this early transport can execute. ACPI start,
  /// SMC, FF-A and Pluton methods are separate machine mechanisms rather than
  /// reasons to guess at a register write.
  case tpmCRBUnsupportedStartMethod(ACPITPM2StartMethod)
  /// Direct CRB start-method evidence carries no method parameters. Nonzero
  /// bytes are not ignored because they may change firmware's interpretation.
  case tpmCRBNonzeroMethodParameters
  /// The published control address cannot be the base of Tarwin's exact
  /// contiguous locality-zero/control-area population.
  case malformedTPMCRBControlArea(address: UInt64)
  /// The contiguous CRB register aperture is not a hole in the immutable
  /// memory map. Device-owned bytes cannot overlap any memory-ownership kind.
  case tpmCRBControlOwnership(TPMCRBControlOwnershipFailure)
  /// TIS/FIFO control-surface admission was requested before the composition
  /// had admitted the complete ACPI TPM2 table answer. Table evidence is the
  /// machine proof selecting the transport; a caller cannot substitute it.
  case tpmFIFOBeforeACPITPM2
  /// ACPI's complete answer is valid absence of a TPM2 table, so the machine
  /// has no TIS/FIFO control surface to admit.
  case tpmFIFOInterfaceAbsent
  /// The machine's one TIS/FIFO control-surface authority has already been
  /// issued.
  case tpmFIFOControlAlreadyAdmitted
  /// The TPM2 table selects a start method other than the PC Client
  /// memory-mapped FIFO interface. CRB, ACPI-start, SMC, FF-A and Pluton
  /// methods are separate machine mechanisms rather than reasons to guess at
  /// a fixed register window.
  case tpmFIFOUnsupportedStartMethod(ACPITPM2StartMethod)
  /// Memory-mapped FIFO admission supports the PC Client fixed register
  /// population. Server-platform TPM2 evidence can describe a different
  /// resource contract and is refusal evidence rather than an invitation to
  /// manufacture the client address.
  case tpmFIFOUnsupportedPlatformClass(UInt16)
  /// The fixed PC Client register aperture is not a hole in the immutable
  /// memory map. Device-owned bytes cannot overlap any memory-ownership kind.
  case tpmFIFOControlOwnership(TPMFIFOControlOwnershipFailure)
  /// Device-tree serial-console discovery was requested on a handoff whose
  /// flattened-tree root is absent. An ACPI or board-specific boot must use
  /// its own hardware evidence rather than manufacturing tree evidence.
  case deviceTreeSerialConsoleAbsentInHandoff
  /// The complete device-tree serial-console evidence answer already exists.
  /// This includes positive register-window evidence and negative evidence
  /// that the tree selects no usable 16550 console.
  case deviceTreeSerialConsoleAlreadyAdmitted
  /// The unchanged failure evidence of flattened-tree console path, 16550
  /// binding and bus-translation validation.
  case deviceTreeSerialConsoleDiscovery(DeviceTreeSerial16550DiscoveryFailure)
  /// The complete tree or positive register window is not owned the way the
  /// immutable handoff memory map requires. Ownership is bound even for valid
  /// negative evidence because deciding that no console exists is still a
  /// decision about the machine.
  case deviceTreeSerialConsoleOwnership(DeviceTreeOwnershipFailure)
  /// Device-tree secure-element discovery was requested on a handoff whose
  /// flattened-tree root is absent. An ACPI boot's TPM evidence or a
  /// board-specific machine description must use its own hardware evidence
  /// rather than manufacturing tree evidence.
  case deviceTreeSecureElementAbsentInHandoff
  /// The complete device-tree secure-element evidence answer already exists.
  /// This includes positive mailbox-window evidence and negative evidence
  /// that the tree contains no enabled secure-element node.
  case deviceTreeSecureElementAlreadyAdmitted
  /// The unchanged failure evidence of flattened-tree secure-element binding
  /// and bus-translation validation.
  case deviceTreeSecureElementDiscovery(DeviceTreeSecureElementDiscoveryFailure)
  /// The complete tree or positive mailbox window is not owned the way the
  /// immutable handoff memory map requires. Ownership is bound even for valid
  /// negative evidence because deciding that no secure element exists is
  /// still a decision about the machine.
  case deviceTreeSecureElementOwnership(DeviceTreeOwnershipFailure)
  /// A boot-set process measurement was requested before heap establishment.
  /// Early processes cannot run before the kernel's dynamic composition exists;
  /// measuring one earlier would fabricate launch evidence for a machine state
  /// that cannot yet admit or enter it.
  case bootSetProcessMeasurementBeforeHeapEstablished
  /// The requested driver index is not part of the digest-validated boot-set
  /// inventory's installation-policy driver population.
  case bootSetProcessMemberAbsent
  /// The requested process has already been measured by this composition.
  /// Initial early-process launch is exact-once; a later restart of the same
  /// image is outside early-boot composition rather than a second boot event.
  case bootSetProcessAlreadyMeasured
  /// Correctable measurement geometry was rejected before any TPM command or
  /// log mutation. The nested evidence is exact and the continuation remains
  /// usable because no machine transaction was attempted.
  case bootSetProcessMeasurementGeometry(EarlyProcessMeasurementRejection)
  /// The process payload bytes no longer carry the SHA-256 they carried when
  /// the digest-validated boot-set inventory was admitted. Measurement would
  /// otherwise authenticate substituted bytes under the inventory's identity.
  case bootSetProcessPayloadMutated(KernelBootSetProcessMember)
  /// The canonical archive-path bytes no longer carry the SHA-256 they
  /// carried at inventory admission. Measurement would otherwise publish a
  /// substituted identity beside even an unchanged payload.
  case bootSetProcessPathMutated(KernelBootSetProcessMember)
  /// The TPM transaction or live-register proof failed after all geometry was
  /// validated. This is terminal measurement uncertainty and stops the log.
  case bootSetProcessMeasurementFailed
  /// A boot-set system-root measurement was requested before heap
  /// establishment. The system image cannot be mounted before the kernel's
  /// dynamic composition and boot-device drivers exist, so measuring one
  /// earlier would fabricate mount evidence for an impossible machine state.
  case bootSetSystemRootMeasurementBeforeHeapEstablished
  /// The initial system image of this boot has already been measured. Later
  /// activation measurements are update composition rather than a second
  /// early-boot mount measurement.
  case bootSetSystemRootAlreadyMeasured
  /// The observed snapshot root is not the nonzero root hash the measured
  /// boot set names. No TPM command or log mutation has occurred: this is
  /// exact pre-machine mismatch evidence, with the first differing byte.
  case bootSetSystemRootMismatch(firstDifference: Int)
  /// Correctable system-root measurement geometry was rejected before any
  /// TPM command or log mutation. The continuation remains usable because no
  /// machine transaction was attempted.
  case bootSetSystemRootMeasurementGeometry(SystemRootMeasurementRejection)
  /// The TPM transaction or live-register proof failed after all system-root
  /// geometry was validated. This is terminal measurement uncertainty and
  /// stops the log.
  case bootSetSystemRootMeasurementFailed
  /// A soft-reboot boot-set measurement was requested before heap
  /// establishment. The update path can exist only after dynamic kernel
  /// composition, so measuring one earlier would fabricate transition
  /// evidence for a machine state that cannot yet perform the reboot.
  case softRebootMeasurementBeforeHeapEstablished
  /// This composition has already measured a soft-reboot boot set. The
  /// measurement is the commit edge of one firmware-independent reboot;
  /// repeating it for another archive would make PCR 12 describe a candidate
  /// that never became the running software.
  case softRebootBootSetAlreadyMeasured
  /// Correctable soft-reboot measurement geometry was rejected before any
  /// TPM command or log mutation. The continuation remains usable because no
  /// machine transaction was attempted.
  case softRebootMeasurementGeometry(SoftRebootMeasurementRejection)
  /// The TPM transaction or live-register proof failed after all soft-reboot
  /// measurement geometry was validated. This is terminal measurement
  /// uncertainty and stops the log.
  case softRebootMeasurementFailed
  /// The machine's panic-record handoff answer already exists. A positive
  /// extent and the exact negative answer that the boot carries no previous
  /// record are both immutable machine evidence; neither may be replaced by
  /// a later reading of mutable map bytes.
  case panicRecordAlreadyAdmitted
  /// The immutable memory map cannot produce the exact panic-record extent
  /// whose base the admitted block carries. The nested evidence names the
  /// truncated, malformed, incomplete or mutated descriptor stream exactly.
  case panicRecordOwnership(PanicRecordOwnershipFailure)
}

/// The kernel's boot entropy evidence: the exact 64 seed bytes the boot
/// loader transferred into the handoff block, validated nonzero by the
/// composition. The seed is evidence for exactly one consumer, the kernel
/// randomness establishment; it is never a general-purpose random word
/// store for callers of the composition.
public struct BootEntropySeed: Equatable, Sendable {
  public var entropy0: UInt64
  public var entropy1: UInt64
  public var entropy2: UInt64
  public var entropy3: UInt64
  public var entropy4: UInt64
  public var entropy5: UInt64
  public var entropy6: UInt64
  public var entropy7: UInt64

  public init(
    entropy0: UInt64, entropy1: UInt64, entropy2: UInt64, entropy3: UInt64,
    entropy4: UInt64, entropy5: UInt64, entropy6: UInt64, entropy7: UInt64
  ) {
    self.entropy0 = entropy0
    self.entropy1 = entropy1
    self.entropy2 = entropy2
    self.entropy3 = entropy3
    self.entropy4 = entropy4
    self.entropy5 = entropy5
    self.entropy6 = entropy6
    self.entropy7 = entropy7
  }

  /// True when every word is zero, which an admitted handoff can never
  /// legitimately carry: the loader's collection failure is terminal there,
  /// so a zero seed reached the block only through corruption or
  /// substitution after the loader wrote it.
  public var isZero: Bool {
    (entropy0 | entropy1 | entropy2 | entropy3 | entropy4 | entropy5 | entropy6 | entropy7) == 0
  }
}

/// The exact reason the composition's secondary-startup drive cannot
/// complete. Composition cases are the drive's own precondition and
/// pre-doorbell validation refusals in the composition's evidence terms;
/// drive cases are the unchanged terminal evidence of the one-at-a-time
/// startup drive itself, carrying the architecture transaction's failure.
public enum SecondaryStartupCompositionFailure<IssueFailure>: Error, Equatable
where IssueFailure: Error & Equatable {
  case composition(EarlyBootCompositionFailure)
  case drive(SecondaryCPUStartupDriveFailure<IssueFailure>)
}

/// The kernel's early-boot composition: the one machine-reaching sequence
/// from structural handoff admission to an established kernel heap.
///
/// Each transition both drives the IM-044 ordering evidence and threads the
/// real artifacts of the boot through it: the admitted boot information
/// block, the checksum-valid UEFI runtime services of a UEFI boot, the
/// physical memory inventory's usable-memory total computed from the same
/// pinned map bytes admission validated, the processor inventory admitted
/// through the immutable RSDP root on x64 or through the immutable flattened
/// device-tree root on arm64 and rv64 (falling back to RSDP when the handoff
/// has no device tree), the x64 multiprocessor-wakeup mailbox binding of an
/// x64 mailbox-transport boot, the all-or-nothing CPU publication of that
/// inventory, the rv64 boot hart's exact firmware-attested IMSIC width,
/// the completed machine-wide capability reduction and finally the heap
/// layout whose sizing derives from the admitted inventory rather than
/// from any caller assertion.
///
/// Phase preconditions are gated on the composition's own artifact evidence
/// before any work, so a refused transition changes no state; the ordering
/// object is the independent fixed-storage witness that the same sequence
/// happened exactly once. The composition performs no architecture work
/// itself: it owns no memory, maps no page and starts no processor.
public struct EarlyBootComposition {
  private var ordering = KernelHeapEstablishment()

  /// The admitted boot information block, present from the moment the
  /// structural handoff is admitted.
  public private(set) var bootInfo: BootInfo?
  /// The physical address independently supplied for the admitted block.
  /// Entry-state evidence must name exactly this address; a register value
  /// inside the handoff is never allowed to become the authority by itself.
  private var bootBlockPhysicalAddress: UInt64?
  /// The boot processor's validated §6.6 entry-state artifact, bound to the
  /// admitted handoff block. Heap establishment requires it so the terminal
  /// boot transition cannot complete over an evidenceless entry.
  public private(set) var kernelEntryAdmission: KernelEntryAdmission?
  /// The rv64 boot hart's exact firmware-attested supervisor IMSIC width.
  /// The artifact is present only after immutable root ownership has been
  /// bound, and heap establishment requires it on rv64 so the later
  /// soft-reboot boundary never has to accept an unauthenticated width.
  public private(set) var rv64BootInterruptFile: RV64BootInterruptFile?
  /// Whether the machine's panic-record handoff answer has been admitted.
  /// The bit is separate from `panicRecordExtent` because a boot with no
  /// previous record produces the exact negative answer nil; that answer is
  /// immutable machine evidence too and cannot be reconsidered.
  public private(set) var panicRecordEvidenceAdmitted = false
  /// The exact physical extent of the previous kernel's panic record, or nil
  /// when the admitted handoff carries no previous record. The artifact joins
  /// the block's base address with the length and attributes of its owning
  /// memory-map descriptor; it neither maps nor reads the record.
  public private(set) var panicRecordExtent: PanicRecordExtent?
  /// The validated UEFI runtime services of a UEFI boot, present only after
  /// their complete table chain has been admitted inside pinned firmware
  /// memory. Raw firmware boots carry no such object.
  public private(set) var runtimeServices: UEFIRuntimeServiceTable?
  /// Total bytes of usable (kind 0) memory in the admitted inventory.
  public private(set) var usableMemoryBytes: UInt64?
  /// The number of usable physical regions the inventory artifact carries.
  /// The records themselves remain in caller-pinned scratch because the
  /// composition performs no allocation; this count and the accessor below
  /// copy evidence out without exposing the scratch's lifetime.
  public private(set) var usableMemoryRegionCount: Int?
  private var usableMemoryRegions: UnsafeBufferPointer<PhysicalRegion>?
  /// The admitted boot-information block's virtual-memory extent, retained
  /// only so later output scratch cannot overwrite the immutable evidence.
  private var bootBlockMemory: Range<UInt>?
  /// The admitted memory-map bytes' virtual-memory extent, retained for the
  /// same immutable-evidence overlap proof after handoff admission.
  private var bootMapMemory: Range<UInt>?
  /// Cryptographic fingerprint of the exact descriptor stream admitted with
  /// the handoff. The stream itself remains pinned external memory; this
  /// digest lets every later ownership walk detect a well-formed substituted
  /// map rather than merely a malformed one.
  private var bootMapFingerprint: InlineArray<32, UInt8>?
  /// The number of processors ACPI discovery wrote in immutable firmware
  /// order. The buffer below is the caller-pinned artifact those entries
  /// occupy; publication compares the startup controller against exactly
  /// these identities before any publication write.
  public private(set) var admittedACPIProcessorCount: Int?
  private var acpiProcessorInventory: UnsafeBufferPointer<FirmwareProcessor>?
  private var acpiProcessorInventoryFamily: ProcessorFamily?
  /// The number of processors device-tree discovery wrote in immutable
  /// firmware order. Device-tree inventories carry no ACPI UID; identity
  /// comparison below therefore binds exactly the hardware identifier.
  public private(set) var admittedDeviceTreeProcessorCount: Int?
  private var deviceTreeProcessorInventory: UnsafeBufferPointer<FirmwareProcessor>?
  private var deviceTreeProcessorInventoryFamily: ProcessorFamily?
  /// The bound x64 multiprocessor-wakeup mailbox, present only after the
  /// mechanism has been discovered through the immutable handoff RSDP root
  /// and proven against the immutable handoff memory map and caller-pinned
  /// physical memory. Machines without the mechanism, and every non-x64
  /// machine, carry no such object.
  public private(set) var x64WakeupMailbox: X64WakeupMailboxBinding?
  /// The discovery path of the admitted aarch64 PSCI mechanism, present
  /// only after the immutable handoff's device-tree root or fixed ACPI
  /// table has proven the interface's presence and SMC conduit. Machines
  /// of every other family carry no such object.
  public private(set) var aarch64PSCIDiscovery: AArch64PSCIDiscoveryPath?
  /// Whether the machine's SBI HSM extension has been probed present.
  /// SBI carries no table or memory artifact to bind: the probe answer is
  /// the entire mechanism evidence, read through exactly one ECALL at
  /// admission. The probe is read-only, so only a present answer is
  /// admitted state; machines of every other family never carry it.
  public private(set) var rv64SBIHSMAdmitted = false
  /// The admitted x64 secondary-entry trampoline page: the one copied
  /// real-mode page both x64 startup transactions release secondaries
  /// onto, proven wholly inside one usable-memory-inventory region so
  /// the copy can never destroy firmware or immutable handoff memory.
  /// Machines of every other family carry no such artifact: their
  /// startup entries are kernel-image or caller-proven addresses rather
  /// than an architectural below-1-MiB real-mode page.
  public private(set) var x64TrampolinePage: UInt64?
  /// The measured physical kernel-image reservation, present after its
  /// exact extent has been bound to the immutable handoff memory map.
  /// Revision 1 of the block carries only the base, so the kernel image's
  /// measured geometry is what completes the ownership proof handoff
  /// admission begins for the first 4 KiB.
  public private(set) var kernelImageExtent: KernelImageExtent?
  /// Typestate evidence that the architecture entry path freshly established
  /// §6.6's processor-hold invariant for the admitted immutable inventory.
  /// The artifact is immutable entry evidence: the boot processor was the
  /// one running processor and every secondary remained in its architecture's
  /// held state at handoff. It is not permission to start anything later.
  public private(set) var secondaryProcessorHoldEvidence: SecondaryProcessorHold?
  /// Whether the seed words of the immutable admitted block have been
  /// proven nonzero. Validation is one-shot and changes no machine state,
  /// so it is not an IM-044 phase, but heap establishment cannot occur
  /// without it: the randomized allocator-range draw has no authority over
  /// a machine whose seed was never validated. This is admission evidence,
  /// not access to the secret.
  public private(set) var bootEntropyAdmitted = false
  /// Whether the composition still holds the admitted seed. Once the one
  /// consumer takes it the composition erases its copy; admission evidence
  /// remains in `bootEntropyAdmitted` because heap establishment is later.
  public private(set) var bootEntropySeedHeld = false
  private var bootEntropySecret = BootEntropySeed(
    entropy0: 0, entropy1: 0, entropy2: 0, entropy3: 0,
    entropy4: 0, entropy5: 0, entropy6: 0, entropy7: 0)
  /// Whether the admitted seed has been handed to its one consumer. The
  /// handout is exact-once so the machine's boot secret never gains a
  /// second owner through this composition.
  private var bootSeedConsumed = false
  /// Whether the machine's one early-console answer has been issued. The
  /// answer may be the noncopyable admission or the exact negative evidence
  /// that a non-debug machine or a machine without a usable aperture has no
  /// such console; either way it is a single-writer artifact and cannot be
  /// re-issued.
  public private(set) var debugConsoleAdmissionConsumed = false
  /// Whether the machine's one 16550A serial-console answer has been issued.
  /// The token itself is noncopyable and consumed by architecture code; this
  /// bit is the exact-once evidence for both positive and negative answers.
  public private(set) var uartConsoleAdmissionConsumed = false
  /// Whether ACPI serial-console hardware evidence has been admitted. This
  /// evidence bit is separate from `acpiSerialConsole` because a valid SPCR
  /// that disables redirection or names another UART interface is a negative
  /// machine answer, not absence of admission.
  public private(set) var acpiSerialConsoleEvidenceAdmitted = false
  /// The admitted ACPI 16550A register-window evidence, or nil when firmware
  /// publishes no usable evidence. The artifact carries no mapping or port
  /// authority and is independent of the debug-image console token.
  public private(set) var acpiSerialConsole: ACPISerial16550Console?
  /// Whether ACPI TPM2 measurement-interface evidence has been admitted.
  /// Valid absence is a complete negative machine answer, so this bit is
  /// separate from the optional interface artifact.
  public private(set) var acpiTPM2EvidenceAdmitted = false
  /// The admitted ACPI TPM2 interface evidence, or nil when firmware
  /// publishes no TPM2 table. This artifact does not map or start a TPM; it
  /// binds firmware's table evidence and its event-log tail before transport
  /// composition uses machine-specific register-window evidence.
  public private(set) var acpiTPM2Interface: ACPITPM2Interface?
  /// Whether the machine's one direct-CRB control-surface authority has been
  /// issued. The token itself is noncopyable and consumed by architecture
  /// code; this bit is the exact-once composition evidence. Valid negative
  /// TPM2 evidence never consumes it because it proves there is no CRB
  /// surface rather than hiding one behind a later answer.
  public private(set) var tpmCRBControlAdmissionConsumed = false
  /// Whether the machine's one memory-mapped TIS/FIFO control-surface
  /// authority has been issued. The token itself is noncopyable and consumed
  /// by architecture code; this bit is the exact-once composition evidence.
  /// Valid negative TPM2 evidence never consumes it because it proves there
  /// is no FIFO surface rather than hiding one behind a later answer.
  public private(set) var tpmFIFOControlAdmissionConsumed = false
  /// Whether device-tree serial-console hardware evidence has been admitted.
  /// This evidence bit is separate from `deviceTreeSerialConsole` because a
  /// valid tree can select no console, another UART interface or a disabled
  /// device: those are negative machine answers, not absence of admission.
  public private(set) var deviceTreeSerialConsoleEvidenceAdmitted = false
  /// The admitted device-tree 16550 register-window evidence, or nil when
  /// firmware publishes no usable evidence. The artifact carries no mapping
  /// authority and is independent of the debug-image console token.
  public private(set) var deviceTreeSerialConsole: DeviceTreeSerial16550Console?
  /// Whether device-tree secure-element hardware evidence has been admitted.
  /// This evidence bit is separate from the optional artifact because valid
  /// absence of a secure element is a complete negative machine answer.
  public private(set) var deviceTreeSecureElementEvidenceAdmitted = false
  /// The admitted secure-element mailbox register-window evidence, or nil
  /// when the immutable tree publishes no enabled secure element. The artifact
  /// carries no mapping or transaction authority; architecture composition
  /// establishes the device-memory mapping before constructing the mailbox.
  public private(set) var deviceTreeSecureElement: DeviceTreeSecureElementInterface?
  /// The number of processors publication wrote in immutable firmware order.
  public private(set) var publishedProcessorCount: Int?
  /// The exact virtual-memory extent of the published processor entries.
  /// Publication transfers no ownership away from the caller, but once the
  /// all-or-nothing write succeeds those entries are immutable machine evidence
  /// for the rest of early boot: later parser, reduction or measurement-copy
  /// scratch must never overwrite them. Only the written count participates;
  /// spare caller capacity after it is not boot evidence.
  private var processorPublicationMemory: Range<UInt>?
  /// The processor family of the published startup controller. This is the
  /// machine-family evidence the boot-processor entry artifact must match.
  private var publishedProcessorFamily: ProcessorFamily?
  /// The boot processor identity of the published startup controller, used
  /// for rv64's architectural `a0` entry evidence binding.
  private var publishedBootHardwareID: UInt64?
  /// The completion evidence of the composition's secondary-startup drive,
  /// present once every secondary has completed kernel entry through it.
  public private(set) var secondaryStartupReport: SecondaryCPUStartupDriveReport?
  /// Whether the composition's one drive attempt is consumed. Set before
  /// the first doorbell the drive issues and never cleared, so a terminal
  /// drive failure cannot be retried into a double processor start.
  private var startupDriveConsumed = false
  /// Identity of the controller evidence the composition admitted before any
  /// startup-state byte was zeroed. Admission is exact-once for a distinct
  /// backing artifact because the boot has one firmware processor inventory
  /// and one startup state machine.
  private var admittedStartupControllerIdentity: CPUStartupCompositionMemoryIdentity?
  /// Identity of the capability-reduction evidence the composition admitted
  /// before any reduction-state byte was zeroed. Admission is exact-once for
  /// a distinct backing artifact because machine security has one
  /// machine-wide capability answer.
  private var admittedCapabilityReductionIdentity: ProcessorCapabilityCompositionMemoryIdentity?
  /// Identity of the controller evidence whose startup drive the composition
  /// consumed: the immutable inventory and mutable startup-state backing
  /// extents. The driven controller carries the same identity internally, so
  /// publication can distinguish a post-drive value copy from a replacement
  /// constructed over even exactly the same memory.
  private var drivenStartupControllerIdentity: CPUStartupCompositionMemoryIdentity?
  /// Whether the composition's one write-safe startup controller artifact
  /// exists. The controller value itself remains caller-owned fixed memory.
  public var startupControllerAdmitted: Bool { admittedStartupControllerIdentity != nil }
  /// Whether the composition's one write-safe capability-reduction artifact
  /// exists. The reduction value itself remains caller-owned fixed memory.
  public var capabilityReductionAdmitted: Bool { admittedCapabilityReductionIdentity != nil }
  /// Whether machine security has consumed its one activation. The evidence
  /// value itself is returned to the caller; this bit only prevents mediated
  /// re-admission from erasing the mutable reduction states that evidence
  /// was reduced over.
  private var machineSecurityActivated = false
  /// The established heap layout, present once the heap is established.
  public private(set) var heapLayout: KernelHeapLayout?
  /// The verified measured-boot evidence, present once the handed-off
  /// event log has been proven against the immutable boot-set extent and
  /// the machine's live PCRs. Boots whose immutable block carries no log
  /// never carry this artifact.
  public private(set) var measuredBootEvidence: MeasuredBootEvidence?
  /// The virtual-memory extent of the pinned event-log bytes the admitted
  /// measured-boot evidence was verified over, retained so later output
  /// scratch cannot overwrite the immutable measurement authority. An
  /// unrepresentable extent carries no overlap the composition can name,
  /// exactly as the other pinned-artifact proofs treat nil arithmetic.
  private var measuredLogMemory: Range<UInt>?
  /// The exact pinned bytes of the verified handed log. They remain immutable
  /// handoff evidence; continuation admission reads them once more through
  /// this pinned extent and proves their fingerprint before copying.
  private var measuredLogBytes: UnsafeRawBufferPointer?
  /// SHA-256 over exactly the verified handed log bytes. Continuation
  /// admission compares the copy against this fingerprint so mutation after
  /// verification cannot become a second well-formed measurement history.
  private var measuredLogFingerprint: InlineArray<32, UInt8>?
  /// The virtual-memory extent of the pinned boot-set bytes of the admitted
  /// measured-boot evidence, retained for the same overlap proof.
  private var measuredBootSetMemory: Range<UInt>?
  /// The exact pinned bytes of the verified measured boot set. They remain
  /// immutable handoff evidence; inventory admission reads them through this
  /// pinning only after proving their fingerprint is unchanged.
  private var measuredBootSetBytes: UnsafeRawBufferPointer?
  /// SHA-256 over exactly the boot-set bytes whose measurement the live PCRs
  /// proved. The digest is also the log's measurement input, but retaining it
  /// here lets inventory admission detect mutation without reparsing the log.
  private var measuredBootSetFingerprint: InlineArray<32, UInt8>?
  /// The DICE public measurement chain admitted with the handoff, when this
  /// machine's measurement authority is a secure element. Runtime measurement
  /// must advance exactly this chain; an unrecorded derivation is never
  /// silently adopted as though it belonged to the TCG log.
  private var diceMeasurementChain: InlineArray<32, UInt8>?
  /// The DICE derivation count paired with `diceMeasurementChain`.
  private var diceMeasurementDerivations: UInt32?
  /// The digest-validated kernel boot-set inventory of the immutable measured
  /// archive. Member extents refer to the admitted pinned boot-set bytes.
  public private(set) var kernelBootSetInventory: KernelBootSetInventory?
  /// The canonical slot, kernel-option and security-version facts of the
  /// measured `boot.json` member after they have been proved consistent with
  /// the admitted handoff. This is consistency evidence, not authorization of
  /// any individual command option.
  public private(set) var bootConfiguration: KernelBootConfiguration?
  /// Bit 0 is `tessera.init`, bit 1 the DeviceKit manager and bits 2...17
  /// installation-policy drivers in load order. A set bit is proof that this
  /// composition has already published that initial early-process measurement;
  /// it is evidence for launch composition, not process-launch authority itself.
  public private(set) var measuredBootSetProcessMask: UInt32 = 0
  /// Whether the initial system image named by this boot set has already been
  /// measured into PCR 11 by this composition. Later live-activation snapshot
  /// measurements are update composition, not a second early-boot answer.
  public private(set) var bootSetSystemRootMeasured = false
  /// Whether this composition has already measured one verified replacement
  /// boot set into PCR 12 as the commit edge of a soft reboot. The bit does
  /// not authorize or enter that kernel; it prevents a second candidate from
  /// being represented as the one transition this machine committed to.
  public private(set) var softRebootBootSetMeasured = false
  /// The writable continuation memory whose ownership has been transferred to
  /// the machine's one `BootMeasurementLog`. Later boot write transitions must
  /// not overlap it, and no second continuation may be issued.
  private var measurementContinuationMemory: Range<UInt>?
  /// Whether the composition's one continuation artifact has been issued.
  public var measuredBootLogContinuationAdmitted: Bool {
    measurementContinuationMemory != nil
  }

  public init() {}

  /// True once the kernel heap is established and the machine's early boot
  /// is complete.
  public var heapEstablished: Bool { ordering.heapEstablished }

  /// Admit the structural handoff as the composition's first transition.
  /// The deep ownership admission proof runs exactly as it does standalone,
  /// including the producer's membership in the receiving kernel's approved
  /// train window; the composition adds only the ordering evidence that
  /// nothing else happened before it. `trainHistory` is immutable approved
  /// window storage owned by the kernel image for the duration of the call.
  @unsafe public mutating func admitHandoff(
    block: UnsafeRawBufferPointer, at address: UInt64,
    map: UnsafeRawBufferPointer, at mapAddress: UInt64,
    currentTrain: TarwinTrainVersion,
    trainHistory: UnsafeBufferPointer<TarwinTrainVersion>
  ) -> Result<Void, EarlyBootCompositionFailure> {
    guard bootInfo == nil else { return .failure(.ordering(.handoffAlreadyAdmitted)) }
    switch TarwinBoot.admitHandoffOwnership(
      block: block, at: address, map: map, at: mapAddress,
      currentTrain: currentTrain, trainHistory: trainHistory)
    {
    case .failure(let failure):
      return .failure(.handoffAdmission(failure))
    case .success(let info):
      guard let fingerprint = compositionMemoryMapFingerprint(map, mapCount: info.mapCount)
      else { return .failure(.handoffAdmission(.invalidMapMemory)) }
      guard case .success = ordering.admitHandoff() else {
        return .failure(.ordering(.handoffAlreadyAdmitted))
      }
      bootInfo = info
      bootBlockPhysicalAddress = address
      bootBlockMemory = compositionBufferExtent(block.baseAddress, byteCount: 4096)
      bootMapMemory = compositionBufferExtent(
        map.baseAddress, byteCount: Int(info.mapCount) * 32)
      bootMapFingerprint = fingerprint
      return .success(())
    }
  }

  /// Record one already validated boot-processor entry-state sample as the
  /// machine's one artifact. Binding is deliberately separate from the
  /// architectural proof: even correct registers are not evidence for this
  /// composition until their claimed block address is the physical address
  /// independently admitted with the handoff.
  private mutating func recordKernelEntryAdmission(
    family: ProcessorFamily, tbibPhysical: UInt64, bootHardwareID: UInt64?
  ) -> Result<Void, EarlyBootCompositionFailure> {
    guard let admittedBlock = bootBlockPhysicalAddress else {
      return .failure(.ordering(.handoffNotAdmitted))
    }
    guard kernelEntryAdmission == nil else { return .failure(.kernelEntryAlreadyAdmitted) }
    guard tbibPhysical == admittedBlock else {
      return .failure(
        .kernelEntryHandoffAddressMismatch(admitted: admittedBlock, evidence: tbibPhysical))
    }
    kernelEntryAdmission = KernelEntryAdmission(
      family: family, bootInformationPhysical: tbibPhysical, bootHardwareID: bootHardwareID)
    return .success(())
  }

  /// Admit the boot processor's aarch64 entry state as composition evidence.
  /// `evidence` must be the atomic register sample captured at the kernel
  /// entry instruction, and `loadedImageExtents` must be the boot path's
  /// external evidence of what was loaded. The cache closure is a proof of
  /// already completed maintenance, never permission to perform maintenance
  /// here. Admission validates the architectural state first, then binds its
  /// TBIB address to the independently admitted handoff. Failure consumes
  /// nothing; success is exact-once because the handoff instant cannot be
  /// sampled again later.
  public mutating func admitAArch64KernelEntry(
    evidence: AArch64KernelEntryEvidence,
    loadedImageExtents: UnsafeBufferPointer<Range<UInt64>>,
    cacheCleanToPointOfCoherency: (Range<UInt64>) -> Bool
  ) -> Result<Void, EarlyBootCompositionFailure> {
    guard bootInfo != nil else { return .failure(.ordering(.handoffNotAdmitted)) }
    switch checkAArch64KernelEntryState(
      evidence: evidence, loadedImageExtents: loadedImageExtents,
      cacheCleanToPointOfCoherency: cacheCleanToPointOfCoherency)
    {
    case .failure(let failure): return .failure(.aarch64KernelEntryState(failure))
    case .success:
      return recordKernelEntryAdmission(
        family: .arm64, tbibPhysical: evidence.tbibPhysical, bootHardwareID: nil)
    }
  }

  /// Admit the boot processor's x64 entry state as composition evidence.
  /// `physicalMemory` is the byte-source view of machine physical memory in
  /// which the entry root is walked; the walker only reads it. Admission
  /// validates 64-bit long mode, the interrupt and register contract, the
  /// identity map of every loaded-image extent and the TBIB page, then binds
  /// the claimed block address to the independently admitted handoff.
  public mutating func admitX64KernelEntry<S: ByteSource>(
    evidence: X64KernelEntryEvidence,
    loadedImageExtents: UnsafeBufferPointer<Range<UInt64>>,
    physicalMemory memory: S
  ) -> Result<Void, EarlyBootCompositionFailure> {
    guard bootInfo != nil else { return .failure(.ordering(.handoffNotAdmitted)) }
    switch checkX64KernelEntryState(
      evidence: evidence, loadedImageExtents: loadedImageExtents, physicalMemory: memory)
    {
    case .failure(let failure): return .failure(.x64KernelEntryState(failure))
    case .success:
      return recordKernelEntryAdmission(
        family: .x64, tbibPhysical: evidence.tbibPhysical, bootHardwareID: nil)
    }
  }

  /// Admit the boot hart's rv64 entry state as composition evidence. In
  /// addition to the handoff address binding common to every architecture,
  /// the artifact preserves the boot-hart hardware identity carried in `a0`;
  /// heap establishment compares it with the boot processor of the published
  /// firmware inventory so a valid sample from another hart cannot satisfy
  /// this machine's entry contract.
  public mutating func admitRV64KernelEntry(
    evidence: RV64KernelEntryEvidence
  ) -> Result<Void, EarlyBootCompositionFailure> {
    guard bootInfo != nil else { return .failure(.ordering(.handoffNotAdmitted)) }
    switch checkRV64KernelEntryState(evidence) {
    case .failure(let failure): return .failure(.rv64KernelEntryState(failure))
    case .success:
      return recordKernelEntryAdmission(
        family: .rv64, tbibPhysical: evidence.tbibPhysical,
        bootHardwareID: evidence.bootHartID)
    }
  }

  /// Admit the exact supervisor IMSIC interrupt-file width of the rv64 boot
  /// hart through immutable firmware topology.
  ///
  /// `source` is stable caller-pinned memory indexed by physical address.
  /// The device-tree root is authoritative when the handoff carries one;
  /// otherwise the checksum-covered ACPI root chain is used. In either case
  /// the scanner is re-based only at the address the admitted boot
  /// information block published. Positive evidence must name one enabled
  /// supervisor interrupt file routed to the boot hart, an architecturally
  /// valid implemented-width count and an enabled wired APLIC domain whose
  /// messages reach that same file. The complete tree or ACPI root chain is
  /// then rebound against the exact immutable memory-map fingerprint before
  /// the artifact exists. Failure consumes nothing and records no partial
  /// answer.
  ///
  /// The boot-hart identity is never an argument: it comes from the already
  /// admitted rv64 kernel-entry artifact, so a caller cannot select whichever
  /// inventory row has convenient topology. The returned artifact is the
  /// only composition-owned input whose width may later be passed to the
  /// soft-reboot jump boundary.
  @_semantics("tarwin.context.any")
  @unsafe public mutating func admitRV64BootInterruptFile<S: ByteSource>(
    _ source: S, map: UnsafeRawBufferPointer, at mapAddress: UInt64
  ) -> Result<RV64BootInterruptFile, EarlyBootCompositionFailure> {
    guard let info = bootInfo else { return .failure(.ordering(.handoffNotAdmitted)) }
    guard rv64BootInterruptFile == nil else {
      return .failure(.rv64BootInterruptFileAlreadyAdmitted)
    }
    guard info.mapAddress == mapAddress else {
      return .failure(
        .memoryMapAddressMismatch(admitted: info.mapAddress, presented: mapAddress))
    }
    if admittedMemoryMapSubstitution(map, info: info) {
      return .failure(.memoryMapFingerprintMismatch)
    }
    guard let entry = kernelEntryAdmission, entry.family == .rv64,
      let bootHardwareID = entry.bootHardwareID
    else { return .failure(.rv64BootInterruptFileKernelEntryNotAdmitted) }

    let evidence: RV64InterruptEvidence
    if info.deviceTree != 0 {
      let tree = WindowedSource(source: source, base: info.deviceTree)
      // Positive evidence is never enough to know the owned extent. Consume
      // the flattened token stream exactly once here so malformed structure
      // cannot become either a width artifact or a smaller ownership claim.
      var cursor = openTree(tree)
      guard !cursor.failed else {
        return .failure(.rv64BootInterruptFileAbsent(bootHardwareID: bootHardwareID))
      }
      while !cursor.ended {
        _ = nextItem(tree, c: &cursor)
        if cursor.failed {
          return .failure(.rv64BootInterruptFileAbsent(bootHardwareID: bootHardwareID))
        }
      }
      evidence = treeRV64InterruptEvidence(tree, hardwareID: bootHardwareID)
      guard evidence.interruptFile, let lastIdentity = evidence.interruptLastIdentity else {
        return .failure(.rv64BootInterruptFileAbsent(bootHardwareID: bootHardwareID))
      }
      guard evidence.wiredDomain else {
        return .failure(.rv64BootInterruptWiredDomainAbsent(bootHardwareID: bootHardwareID))
      }
      switch bindDeviceTreeOwnership(
        base: info.deviceTree, bytes: cursor.total, map: map, mapCount: info.mapCount)
      {
      case .failure(let failure):
        return .failure(.rv64BootInterruptDeviceTreeOwnership(failure))
      case .success:
        guard let artifact = RV64BootInterruptFile(
          bootHardwareID: bootHardwareID, interruptLastIdentity: lastIdentity)
        else {
          return .failure(.rv64BootInterruptFileAbsent(bootHardwareID: bootHardwareID))
        }
        rv64BootInterruptFile = artifact
        return .success(artifact)
      }
    }

    guard info.rsdp != 0 else { return .failure(.rv64BootInterruptEvidenceAbsentInHandoff) }
    let location: ACPIMADTLocation
    switch locateACPIMADT(source, rsdp: info.rsdp) {
    case .failure(let failure): return .failure(.rv64BootInterruptACPILocation(failure))
    case .success(let located): location = located
    }
    let table = WindowedSource(source: source, base: location.physicalAddress)
    evidence = madtRV64InterruptEvidence(table, hardwareID: bootHardwareID)
    guard evidence.interruptFile, let lastIdentity = evidence.interruptLastIdentity else {
      return .failure(.rv64BootInterruptFileAbsent(bootHardwareID: bootHardwareID))
    }
    guard evidence.wiredDomain else {
      return .failure(.rv64BootInterruptWiredDomainAbsent(bootHardwareID: bootHardwareID))
    }
    switch bindACPIInventoryOwnership(location: location, map: map, mapCount: info.mapCount) {
    case .failure(let failure):
      return .failure(.rv64BootInterruptACPIOwnership(failure))
    case .success:
      guard let artifact = RV64BootInterruptFile(
        bootHardwareID: bootHardwareID, interruptLastIdentity: lastIdentity)
      else {
        return .failure(.rv64BootInterruptFileAbsent(bootHardwareID: bootHardwareID))
      }
      rv64BootInterruptFile = artifact
      return .success(artifact)
    }
  }

  /// Admit the machine's previous-panic-record handoff answer.
  ///
  /// Revision 1 of the boot-information block carries only the record base at
  /// offset 208. For a nonzero base this method rewalks the same pinned
  /// memory-map bytes handoff admission validated and binds that base to the
  /// complete panic-record-kind descriptor owning it, producing the exact
  /// physical extent a diagnostic or recovery consumer may read. The complete
  /// descriptor stream is validated even after a match: trailing mutation is
  /// still mutation of the immutable handoff evidence. A zero base is the
  /// positive negative answer that the boot carries no previous record; it is
  /// not a failure and needs no descriptor search.
  ///
  /// Admission is independent of the heap-ordering chain because exporting or
  /// preserving panic evidence can precede memory inventory. It writes
  /// nothing, maps nothing and reads no byte of the record itself. Validation
  /// refusals consume nothing, while either a positive extent or the negative
  /// answer is exact-once: mutable map bytes cannot later manufacture a
  /// different machine answer. The returned artifact is ownership evidence
  /// only; its consumer must still validate the committed panic-record format
  /// before believing its contents.
  @_semantics("tarwin.context.any")
  @unsafe public mutating func admitPanicRecord(
    map: UnsafeRawBufferPointer, at mapAddress: UInt64
  ) -> Result<PanicRecordExtent?, EarlyBootCompositionFailure> {
    guard let info = bootInfo else { return .failure(.ordering(.handoffNotAdmitted)) }
    guard !panicRecordEvidenceAdmitted else { return .failure(.panicRecordAlreadyAdmitted) }
    guard info.mapAddress == mapAddress else {
      return .failure(
        .memoryMapAddressMismatch(admitted: info.mapAddress, presented: mapAddress))
    }
    if admittedMemoryMapSubstitution(map, info: info) {
      return .failure(.memoryMapFingerprintMismatch)
    }
    guard info.panicRecord != 0 else {
      panicRecordEvidenceAdmitted = true
      return .success(nil)
    }
    switch bindPanicRecordOwnership(base: info.panicRecord, map: map, mapCount: info.mapCount) {
    case .failure(let failure):
      return .failure(.panicRecordOwnership(failure))
    case .success(let extent):
      panicRecordEvidenceAdmitted = true
      panicRecordExtent = extent
      return .success(extent)
    }
  }

  /// Confirm the successful normal-slot boot in protected slot state using
  /// the composition's own admitted handoff, never a caller-constructed
  /// `BootInfo` value.
  ///
  /// The raw `confirmRuntimeBootSuccess` helper remains the compatibility
  /// form for callers that already carry independent handoff authority. The
  /// production composition path is this method because the slot being marked
  /// successful must be the slot tarboot actually selected for this kernel:
  /// `BootInfo` is a public mutable value type, so accepting another copy at
  /// the confirmation boundary would let a caller substitute slot A or B for
  /// the slot in the admitted handoff. Here there is no handoff parameter;
  /// the method reuses the immutable artifact copied at composition admission.
  ///
  /// Confirmation is gated on heap establishment because section 6.5 makes
  /// the durable success transition `tessera.init`'s after-system-services
  /// operation. The boot package cannot observe those services, but no
  /// legitimate init can exist before the kernel completes early boot; a
  /// request before that point is therefore exact ordering evidence. It is
  /// also gated on the measured-configuration artifact: durable confirmation
  /// of a slot must never be written from TBIB's loader-written slot field
  /// before that field has been proved equal to the slot in the measured
  /// `boot.json` member. The method deliberately performs no composition
  /// state transition of its own and is not exact-once: protected-state
  /// confirmation is already the idempotent durable state machine, including
  /// the readback rules needed after an uncertain write acknowledgement.
  /// Recovery boots remain exact `ProtectedBootConfirmation.rejected`
  /// evidence because recovery has no normal-slot success bit to set.
  ///
  /// - Parameter store: Exclusively held authenticated durable slot store.
  /// - Returns: The protected store's exact confirmation outcome, or the
  ///   composition ordering refusal before any store access.
  public mutating func confirmBootSuccess<S: ProtectedSlotStore>(
    store: inout S
  ) -> Result<ProtectedBootConfirmation, EarlyBootCompositionFailure> {
    guard let info = bootInfo else { return .failure(.ordering(.handoffNotAdmitted)) }
    guard heapEstablished else { return .failure(.bootSuccessBeforeHeapEstablished) }
    // Recovery has no normal-slot success bit and is rejected before the
    // store is read, so it cannot create the durable-write substitution this
    // gate exists to prevent.
    if info.slot != 2 {
      guard bootConfiguration != nil else { return .failure(.bootConfigurationNotAdmitted) }
    }
    return .success(confirmRuntimeBootSuccess(info: info, store: &store))
  }

  /// Admit the machine's one early framebuffer console answer from the
  /// immutable handoff's security state and display description.
  ///
  /// The early console exists only on an authenticated debug image. A release
  /// machine therefore receives nil as positive machine evidence, not a hidden
  /// console with a caller-supplied boolean. A debug machine with no linear
  /// aperture, or an aperture too small for one glyph cell, also receives nil:
  /// the specification permits tarboot to describe no display and console
  /// absence is not a boot failure. When the handoff does describe a usable
  /// aperture this method returns the composition's single noncopyable
  /// admission token. Architecture code then maps exactly that physical
  /// aperture and consumes the token to create the writer. The train's
  /// suppress-early-console option is deliberately outside this admission:
  /// suppression only removes output, so the higher boot-options layer may
  /// drop the token without creating a second authority or weakening the
  /// debug-image proof. Keep-console policy likewise concerns the later
  /// display-driver handoff, not creation of the early writer.
  ///
  /// This admission is independent of the heap-ordering chain because the
  /// console is needed before memory inventory and processor startup. It still
  /// requires the admitted handoff, never maps or writes memory itself, and is
  /// exact-once even when its answer is nil.
  public mutating func admitDebugConsole() -> Result<DebugConsoleAdmission?, EarlyBootCompositionFailure> {
    guard let info = bootInfo else { return .failure(.ordering(.handoffNotAdmitted)) }
    guard !debugConsoleAdmissionConsumed else { return .failure(.debugConsoleAlreadyAdmitted) }
    debugConsoleAdmissionConsumed = true
    // Appendix A.1 bit 1 is the signed debug-image fact. The canonical full
    // security-state representation belongs to TarwinSecurity (LD-155); this
    // composition uses only the one boot-protocol bit that gates the console.
    guard info.security & 2 != 0 else { return .success(nil) }
    guard let described = describedFramebuffer(info), described.mode.width >= 6,
      described.mode.height >= 8
    else { return .success(nil) }
    return .success(
      DebugConsoleAdmission(physicalBase: described.base, mode: described.mode))
  }

  /// Admit the machine's 16550A serial-console authority from the admitted
  /// immutable handoff's security state.
  ///
  /// The serial early console exists only on an authenticated debug image.
  /// A release machine receives nil as positive machine evidence. On a debug
  /// machine the method returns one noncopyable admission token. The token
  /// deliberately carries no UART address: device-tree, ACPI or board evidence
  /// selects the hardware window and architecture code owns its mapping or
  /// port access, while this composition owns only the handoff's debug-image
  /// authority. Consuming the token in `UART16550.start` then creates the
  /// machine's single ordered serial writer. Admission is independent of the
  /// heap-ordering chain because console output is needed before memory
  /// inventory, never maps or writes memory itself, and is exact-once even
  /// when its answer is nil.
  public mutating func admitUART16550Console() -> Result<UART16550ConsoleAdmission?, EarlyBootCompositionFailure> {
    guard let info = bootInfo else { return .failure(.ordering(.handoffNotAdmitted)) }
    guard !uartConsoleAdmissionConsumed else { return .failure(.uartConsoleAlreadyAdmitted) }
    uartConsoleAdmissionConsumed = true
    guard info.security & 2 != 0 else { return .success(nil) }
    return .success(UART16550ConsoleAdmission())
  }

  /// Admit ACPI's serial-console hardware evidence through the immutable
  /// handoff RSDP root. `source` is stable caller-pinned memory indexed by
  /// physical address and `map` must be the same pinned memory-map byte
  /// extent handoff admission validated. The one-pass discovery validates
  /// the complete RSDP and XSDT chain and any SPCR it names; the composition
  /// then binds those checksum-covered bytes against immutable memory-map
  /// ownership before recording either the positive register-window artifact
  /// or the negative answer that ACPI publishes no usable 16550 console.
  ///
  /// This hardware evidence is deliberately separate from
  /// `admitUART16550Console`: the token carries the signed debug-image
  /// authority, while this artifact carries firmware's selection of the
  /// register window. Architecture composition needs both before it maps a
  /// memory window or claims an I/O port range. Discovery writes nothing,
  /// reaches no device and is independent of the heap-ordering chain. A
  /// validation or ownership refusal consumes nothing, so corrected pinned
  /// memory can still be presented; a successful positive or negative answer
  /// is exact-once because mutable firmware memory cannot replace it later.
  @_semantics("tarwin.context.any")
  @unsafe public mutating func admitACPISerial16550Console<S: ByteSource>(
    _ source: S, map: UnsafeRawBufferPointer, at mapAddress: UInt64
  ) -> Result<ACPISerial16550Console?, EarlyBootCompositionFailure> {
    guard let info = bootInfo else { return .failure(.ordering(.handoffNotAdmitted)) }
    guard info.rsdp != 0 else { return .failure(.acpiSerialConsoleAbsentInHandoff) }
    guard !acpiSerialConsoleEvidenceAdmitted else {
      return .failure(.acpiSerialConsoleAlreadyAdmitted)
    }
    guard info.mapAddress == mapAddress else {
      return .failure(
        .memoryMapAddressMismatch(admitted: info.mapAddress, presented: mapAddress))
    }
    if admittedMemoryMapSubstitution(map, info: info) {
      return .failure(.memoryMapFingerprintMismatch)
    }
    let evidence: ACPISerialConsoleDiscoveryEvidence
    switch TarwinBoot.locateACPISerial16550Console(source, rsdp: info.rsdp) {
    case .failure(let failure): return .failure(.acpiSerialConsoleDiscovery(failure))
    case .success(let discovered): evidence = discovered
    }
    switch bindACPISerialConsoleOwnership(
      location: evidence.location, console: evidence.console, map: map,
      mapCount: info.mapCount)
    {
    case .failure(let failure): return .failure(.acpiSerialConsoleOwnership(failure))
    case .success: break
    }
    acpiSerialConsoleEvidenceAdmitted = true
    acpiSerialConsole = evidence.console
    return .success(evidence.console)
  }

  /// Admit ACPI TPM2 measurement-interface evidence from the immutable
  /// handoff's RSDP root. `source` is stable caller-pinned memory indexed by
  /// physical address and `map` must be the exact pinned memory-map extent
  /// handoff admission validated. Discovery consumes the complete checksum-
  /// covered root chain before interpreting the table, ownership is then
  /// rebound by walking the same immutable map, and a nonzero revision-4
  /// event-log tail is cross-checked against TBIB's immutable log address and
  /// used extent. A zero tail is valid absence of ACPI log-area evidence, not
  /// a contradiction: TBIB remains the authoritative handoff extent.
  ///
  /// The returned artifact is evidence only. It neither maps nor starts a
  /// TPM transport; CRB/TIS register windows, `_CRS` interpretation and
  /// mailbox doorbells remain the transport composition's separate machine
  /// proofs. Validation failure is inert, while positive or valid negative
  /// discovery is exact-once because mutable firmware memory cannot later
  /// replace the machine answer.
  @_semantics("tarwin.context.any")
  @unsafe public mutating func admitACPITPM2Interface<S: ByteSource>(
    _ source: S, map: UnsafeRawBufferPointer, at mapAddress: UInt64
  ) -> Result<ACPITPM2Interface?, EarlyBootCompositionFailure> {
    guard let info = bootInfo else { return .failure(.ordering(.handoffNotAdmitted)) }
    guard info.rsdp != 0 else { return .failure(.acpiTPM2AbsentInHandoff) }
    guard !acpiTPM2EvidenceAdmitted else { return .failure(.acpiTPM2AlreadyAdmitted) }
    guard info.mapAddress == mapAddress else {
      return .failure(
        .memoryMapAddressMismatch(admitted: info.mapAddress, presented: mapAddress))
    }
    if admittedMemoryMapSubstitution(map, info: info) {
      return .failure(.memoryMapFingerprintMismatch)
    }
    let evidence: ACPITPM2DiscoveryEvidence
    switch locateACPITPM2Interface(source, rsdp: info.rsdp) {
    case .failure(let failure): return .failure(.acpiTPM2Discovery(failure))
    case .success(let discovered): evidence = discovered
    }
    switch bindACPITPM2Ownership(
      location: evidence.location, interface: evidence.interface,
      map: map, mapCount: info.mapCount)
    {
    case .failure(let failure): return .failure(.acpiTPM2Ownership(failure))
    case .success: break
    }
    if let interface = evidence.interface, interface.logAddress != 0 {
      guard interface.logAddress == info.logAddress else {
        return .failure(
          .acpiTPM2EventLogAddressMismatch(
            table: interface.logAddress, handoff: info.logAddress))
      }
      guard UInt64(interface.logMinimumLength) >= info.logSize else {
        return .failure(
          .acpiTPM2EventLogCapacityTooSmall(
            tableBytes: interface.logMinimumLength, handoffBytes: info.logSize))
      }
    }
    acpiTPM2EvidenceAdmitted = true
    acpiTPM2Interface = evidence.interface
    return .success(evidence.interface)
  }

  /// Admit the machine's one direct command-response-buffer control surface
  /// from already admitted ACPI TPM2 evidence. `map` must be the exact pinned
  /// memory-map byte stream handoff admission validated; it is fingerprinted
  /// and rewalked before the register aperture becomes machine authority.
  /// This composition supports the contiguous CRB population in which the
  /// locality-zero window immediately precedes the 48-byte control area whose
  /// base ACPI publishes. It does not infer disjoint windows from AML `_CRS`,
  /// invoke ACPI start methods or manufacture SMC/FF-A doorbells: those are
  /// separate machine mechanisms and remain refusal evidence here.
  ///
  /// A successful admission returns a noncopyable physical-address token. It
  /// performs no mapping and no device access. Architecture composition maps
  /// exactly the named aperture with device-memory attributes and consumes
  /// the token in `TPMCRBMemoryMappedRegisters`; command and response window
  /// addresses remain device-published evidence validated by `TPMCRB` before
  /// every command. A validation or ownership refusal consumes nothing, while
  /// a successful token is exact-once because the machine has one TPM
  /// measurement transport owner.
  @_semantics("tarwin.context.any")
  @unsafe public mutating func admitTPMCRBControlSurface(
    map: UnsafeRawBufferPointer, at mapAddress: UInt64
  ) -> Result<TPMCRBControlAdmission, EarlyBootCompositionFailure> {
    guard let info = bootInfo else { return .failure(.ordering(.handoffNotAdmitted)) }
    guard acpiTPM2EvidenceAdmitted else { return .failure(.tpmCRBBeforeACPITPM2) }
    guard let interface = acpiTPM2Interface else { return .failure(.tpmCRBInterfaceAbsent) }
    guard !tpmCRBControlAdmissionConsumed else {
      return .failure(.tpmCRBControlAlreadyAdmitted)
    }
    guard info.mapAddress == mapAddress else {
      return .failure(
        .memoryMapAddressMismatch(admitted: info.mapAddress, presented: mapAddress))
    }
    if admittedMemoryMapSubstitution(map, info: info) {
      return .failure(.memoryMapFingerprintMismatch)
    }
    guard interface.startMethod == .commandBuffer else {
      return .failure(.tpmCRBUnsupportedStartMethod(interface.startMethod))
    }
    var parametersZero = true
    for index in 0..<12 {
      if interface.methodParameters[index] != 0 { parametersZero = false }
    }
    guard parametersZero else { return .failure(.tpmCRBNonzeroMethodParameters) }
    guard let surface = tpmCRBControlSurface(controlAddress: interface.controlAddress) else {
      return .failure(.malformedTPMCRBControlArea(address: interface.controlAddress))
    }
    switch bindTPMCRBControlOwnership(
      localityWindowAddress: surface.locality,
      registerWindowBytes: surface.bytes,
      map: map, mapCount: info.mapCount)
    {
    case .failure(let failure): return .failure(.tpmCRBControlOwnership(failure))
    case .success: break
    }
    tpmCRBControlAdmissionConsumed = true
    return .success(
      TPMCRBControlAdmission(
        localityWindowAddress: surface.locality,
        controlAreaAddress: interface.controlAddress,
        registerWindowBytes: surface.bytes))
  }

  /// Admit the machine's one fixed PC Client memory-mapped TIS/FIFO control
  /// surface from already admitted ACPI TPM2 evidence. `map` must be the
  /// exact pinned memory-map byte stream handoff admission validated; it is
  /// fingerprinted and rewalked before the register aperture becomes machine
  /// authority. This composition supports the PC Client population whose
  /// five 4 KiB locality windows occupy the fixed `0xfed4_0000` aperture;
  /// only locality zero becomes the transport token. It does not interpret
  /// AML `_CRS`, invoke ACPI start methods or manufacture server-platform,
  /// CRB, SMC, FF-A or Pluton mechanisms: those are separate machine
  /// contracts and remain refusal evidence here.
  ///
  /// A successful admission returns a noncopyable physical-address token. It
  /// performs no mapping and no device access. Architecture composition maps
  /// exactly locality zero's window with device-memory attributes and
  /// consumes the token in `TPMFIFOMemoryMappedRegisters`; the FIFO data
  /// register is itself the command/response transport, so there is no
  /// device-published shared-memory window to validate. A validation or
  /// ownership refusal consumes nothing, while a successful token is
  /// exact-once because the machine has one TPM measurement transport owner.
  @_semantics("tarwin.context.any")
  @unsafe public mutating func admitTPMFIFOControlSurface(
    map: UnsafeRawBufferPointer, at mapAddress: UInt64
  ) -> Result<TPMFIFOControlAdmission, EarlyBootCompositionFailure> {
    guard let info = bootInfo else { return .failure(.ordering(.handoffNotAdmitted)) }
    guard acpiTPM2EvidenceAdmitted else { return .failure(.tpmFIFOBeforeACPITPM2) }
    guard let interface = acpiTPM2Interface else { return .failure(.tpmFIFOInterfaceAbsent) }
    guard !tpmFIFOControlAdmissionConsumed else {
      return .failure(.tpmFIFOControlAlreadyAdmitted)
    }
    guard info.mapAddress == mapAddress else {
      return .failure(
        .memoryMapAddressMismatch(admitted: info.mapAddress, presented: mapAddress))
    }
    if admittedMemoryMapSubstitution(map, info: info) {
      return .failure(.memoryMapFingerprintMismatch)
    }
    guard interface.startMethod == .memoryMapped else {
      return .failure(.tpmFIFOUnsupportedStartMethod(interface.startMethod))
    }
    guard interface.platformClass == 0 else {
      return .failure(.tpmFIFOUnsupportedPlatformClass(interface.platformClass))
    }
    switch bindTPMFIFOControlOwnership(map: map, mapCount: info.mapCount) {
    case .failure(let failure): return .failure(.tpmFIFOControlOwnership(failure))
    case .success: break
    }
    tpmFIFOControlAdmissionConsumed = true
    return .success(
      TPMFIFOControlAdmission(
        localityWindowAddress: TPMFIFOControlSurfaceShape.pcClientApertureAddress,
        registerWindowBytes: TPMFIFOControlSurfaceShape.localityWindowBytes))
  }

  /// Admit device-tree serial-console hardware evidence through the
  /// immutable handoff flattened-tree root. `source` is stable caller-pinned
  /// memory indexed by physical address and `map` must be the same pinned
  /// memory-map byte extent handoff admission validated. Discovery consumes
  /// the complete tree structure before interpreting `/chosen/stdout-path`,
  /// resolves a direct path or `/aliases` reference in place, validates the
  /// selected 16550 binding and translates its register window through exact
  /// `ranges` evidence. The composition then binds the complete consumed tree
  /// against immutable memory ownership and refuses a positive window that
  /// overlaps allocator-owned memory before recording either answer.
  ///
  /// This hardware evidence is deliberately separate from
  /// `admitUART16550Console`: the token carries the signed debug-image
  /// authority, while this artifact carries firmware's selection of the
  /// register window. Architecture composition needs both before it maps the
  /// window. Discovery writes nothing, reaches no device and is independent
  /// of the heap-ordering chain. A validation or ownership refusal consumes
  /// nothing, so corrected pinned memory can still be presented; a successful
  /// positive or negative answer is exact-once because mutable firmware
  /// memory cannot replace it later.
  @_semantics("tarwin.context.any")
  @unsafe public mutating func admitDeviceTreeSerial16550Console<S: ByteSource>(
    _ source: S, map: UnsafeRawBufferPointer, at mapAddress: UInt64
  ) -> Result<DeviceTreeSerial16550Console?, EarlyBootCompositionFailure> {
    guard let info = bootInfo else { return .failure(.ordering(.handoffNotAdmitted)) }
    guard info.deviceTree != 0 else { return .failure(.deviceTreeSerialConsoleAbsentInHandoff) }
    guard !deviceTreeSerialConsoleEvidenceAdmitted else {
      return .failure(.deviceTreeSerialConsoleAlreadyAdmitted)
    }
    guard info.mapAddress == mapAddress else {
      return .failure(
        .memoryMapAddressMismatch(admitted: info.mapAddress, presented: mapAddress))
    }
    if admittedMemoryMapSubstitution(map, info: info) {
      return .failure(.memoryMapFingerprintMismatch)
    }
    let tree = WindowedSource(source: source, base: info.deviceTree)
    let evidence: (console: DeviceTreeSerial16550Console?, treeBytes: UInt64)
    switch TarwinBoot.locateDeviceTreeSerial16550Console(tree) {
    case .failure(let failure): return .failure(.deviceTreeSerialConsoleDiscovery(failure))
    case .success(let discovered): evidence = discovered
    }
    let window = evidence.console.map { (base: $0.baseAddress, bytes: $0.windowBytes) }
    switch bindDeviceTreeOwnership(
      base: info.deviceTree, bytes: evidence.treeBytes, map: map,
      mapCount: info.mapCount, deviceMemoryWindow: window)
    {
    case .failure(let failure): return .failure(.deviceTreeSerialConsoleOwnership(failure))
    case .success: break
    }
    deviceTreeSerialConsoleEvidenceAdmitted = true
    deviceTreeSerialConsole = evidence.console
    return .success(evidence.console)
  }

  /// Admit device-tree secure-element mailbox evidence through the immutable
  /// handoff flattened-tree root. `source` is stable caller-pinned memory
  /// indexed by physical address and `map` must be the same pinned memory-map
  /// byte extent handoff admission validated. Discovery consumes the complete
  /// flattened structure before returning positive evidence, selects only the
  /// unique enabled `tarwin,secure-element` node, validates exactly one
  /// register tuple and translates its window through exact `ranges` evidence.
  /// The composition then binds the complete consumed tree and positive
  /// mailbox window against immutable memory ownership before recording either
  /// answer.
  ///
  /// This artifact is deliberately hardware-selection evidence only: it does
  /// not map the window, construct a mailbox, describe the interface or touch
  /// a counter. Architecture composition owns those ordered device-memory
  /// steps. Validation refusal consumes nothing, so corrected pinned memory
  /// can still be presented; a successful positive or valid negative answer is
  /// exact-once because mutable firmware memory cannot replace it later.
  @_semantics("tarwin.context.any")
  @unsafe public mutating func admitDeviceTreeSecureElementInterface<S: ByteSource>(
    _ source: S, map: UnsafeRawBufferPointer, at mapAddress: UInt64
  ) -> Result<DeviceTreeSecureElementInterface?, EarlyBootCompositionFailure> {
    guard let info = bootInfo else { return .failure(.ordering(.handoffNotAdmitted)) }
    guard info.deviceTree != 0 else { return .failure(.deviceTreeSecureElementAbsentInHandoff) }
    guard !deviceTreeSecureElementEvidenceAdmitted else {
      return .failure(.deviceTreeSecureElementAlreadyAdmitted)
    }
    guard info.mapAddress == mapAddress else {
      return .failure(
        .memoryMapAddressMismatch(admitted: info.mapAddress, presented: mapAddress))
    }
    if admittedMemoryMapSubstitution(map, info: info) {
      return .failure(.memoryMapFingerprintMismatch)
    }
    let tree = WindowedSource(source: source, base: info.deviceTree)
    let evidence: (interface: DeviceTreeSecureElementInterface?, treeBytes: UInt64)
    switch TarwinBoot.locateDeviceTreeSecureElementInterface(tree) {
    case .failure(let failure): return .failure(.deviceTreeSecureElementDiscovery(failure))
    case .success(let discovered): evidence = discovered
    }
    let window = evidence.interface.map { (base: $0.baseAddress, bytes: $0.windowBytes) }
    switch bindDeviceTreeOwnership(
      base: info.deviceTree, bytes: evidence.treeBytes, map: map,
      mapCount: info.mapCount, deviceMemoryWindow: window)
    {
    case .failure(let failure): return .failure(.deviceTreeSecureElementOwnership(failure))
    case .success: break
    }
    deviceTreeSecureElementEvidenceAdmitted = true
    deviceTreeSecureElement = evidence.interface
    return .success(evidence.interface)
  }

  /// Admit the runtime services of a UEFI handoff before any post-handoff
  /// machine transition and vend their one serialized caller. The system-table
  /// address is never caller-supplied: it is the root the immutable boot
  /// information block carried, so a substituted table is validation failure
  /// rather than a second opinion. `source` is stable caller-pinned memory
  /// indexed by physical address. `map` must be the same pinned memory-map
  /// byte extent handoff admission validated: after checksum validation the
  /// complete table extents and every callable entry point are bound against
  /// that immutable ownership evidence, so allocator memory can never become
  /// firmware table or instruction authority. Validation changes no
  /// composition state until it succeeds; because admission is one-shot, the
  /// returned noncopyable caller is the machine's only serialization domain.
  @_semantics("tarwin.context.any")
  @unsafe public mutating func admitUEFIRuntimeServices<S: ByteSource>(
    _ source: S, map: UnsafeRawBufferPointer, at mapAddress: UInt64
  ) -> Result<UEFIRuntimeServiceCaller, EarlyBootCompositionFailure> {
    guard let info = bootInfo else { return .failure(.ordering(.handoffNotAdmitted)) }
    guard info.uefiTable != 0 else { return .failure(.runtimeServicesAbsentInHandoff) }
    guard runtimeServices == nil else { return .failure(.runtimeServicesAlreadyAdmitted) }
    guard info.mapAddress == mapAddress else {
      return .failure(
        .memoryMapAddressMismatch(admitted: info.mapAddress, presented: mapAddress))
    }
    if admittedMemoryMapSubstitution(map, info: info) {
      return .failure(.memoryMapFingerprintMismatch)
    }
    let table: UEFIRuntimeServiceTable
    switch TarwinBoot.admitUEFIRuntimeServices(source, systemTable: info.uefiTable) {
    case .failure(let failure):
      return .failure(.runtimeServicesAdmission(failure))
    case .success(let admitted):
      table = admitted
    }
    switch bindUEFIRuntimeServicesOwnership(table: table, map: map, mapCount: info.mapCount) {
    case .failure(let failure):
      return .failure(.runtimeServicesOwnership(failure))
    case .success:
      runtimeServices = table
      return .success(UEFIRuntimeServiceCaller(table: table))
    }
  }

  /// Admit the machine's ACPI processor inventory through the immutable
  /// handoff RSDP root. `source` is stable caller-pinned memory indexed by
  /// physical address; `storage` is caller-pinned inventory scratch whose
  /// first returned entries become the composition's immutable publication
  /// evidence. `map` must be the same pinned memory-map byte extent handoff
  /// admission validated: after the one-pass root-chain discovery the
  /// complete checksum-covered RSDP, XSDT and MADT extents are bound against
  /// that ownership evidence before the artifact exists, so allocator memory
  /// can never become processor-inventory authority. Discovery changes no
  /// machine state and is therefore not an IM-044 phase, but publication
  /// cannot occur without this artifact.
  @_semantics("tarwin.context.any")
  @unsafe public mutating func admitACPIProcessorInventory<S: ByteSource>(
    _ source: S, family: ProcessorFamily,
    into storage: UnsafeMutableBufferPointer<FirmwareProcessor>,
    map: UnsafeRawBufferPointer, at mapAddress: UInt64
  ) -> Result<Int, EarlyBootCompositionFailure> {
    guard let info = bootInfo else { return .failure(.ordering(.handoffNotAdmitted)) }
    guard info.rsdp != 0 else { return .failure(.processorInventoryAbsentInHandoff) }
    guard acpiProcessorInventory == nil else {
      return .failure(.processorInventoryAlreadyAdmitted)
    }
    guard info.mapAddress == mapAddress else {
      return .failure(
        .memoryMapAddressMismatch(admitted: info.mapAddress, presented: mapAddress))
    }
    if admittedMemoryMapSubstitution(map, info: info) {
      return .failure(.memoryMapFingerprintMismatch)
    }
    if let refusal = processorInventoryScratchOverlapFailure(storage) {
      return .failure(refusal)
    }
    switch TarwinBoot.admitACPIProcessors(source, rsdp: info.rsdp, family: family, into: storage) {
    case .failure(let failure):
      return .failure(.processorInventoryAdmission(failure))
    case .success(let inventory):
      switch bindACPIInventoryOwnership(
        location: inventory.madt, map: map, mapCount: info.mapCount)
      {
      case .failure(let failure):
        return .failure(.acpiInventoryOwnership(failure))
      case .success:
        let count = inventory.processorCount
        acpiProcessorInventory = UnsafeBufferPointer(rebasing: storage[..<count])
        acpiProcessorInventoryFamily = family
        admittedACPIProcessorCount = count
        return .success(count)
      }
    }
  }

  /// Admit the machine's device-tree processor inventory through the
  /// immutable handoff device-tree root. `source` is stable caller-pinned
  /// memory indexed by physical address; the flattened tree parser itself is
  /// re-based at that root, so no caller-supplied table address can become a
  /// second opinion. `storage` is caller-pinned inventory scratch whose first
  /// returned entries become the composition's immutable publication evidence.
  /// `map` must be the same pinned memory-map byte extent handoff admission
  /// validated: after the one-pass tree parse the complete consumed tree
  /// extent is bound against that ownership evidence before the artifact
  /// exists, so allocator memory can never become processor-inventory
  /// authority.
  @_semantics("tarwin.context.any")
  @unsafe public mutating func admitDeviceTreeProcessorInventory<S: ByteSource>(
    _ source: S, family: ProcessorFamily,
    into storage: UnsafeMutableBufferPointer<FirmwareProcessor>,
    map: UnsafeRawBufferPointer, at mapAddress: UInt64
  ) -> Result<Int, EarlyBootCompositionFailure> {
    guard let info = bootInfo else { return .failure(.ordering(.handoffNotAdmitted)) }
    guard info.deviceTree != 0 else { return .failure(.processorInventoryAbsentInHandoff) }
    guard deviceTreeProcessorInventory == nil else {
      return .failure(.processorInventoryAlreadyAdmitted)
    }
    guard info.mapAddress == mapAddress else {
      return .failure(
        .memoryMapAddressMismatch(admitted: info.mapAddress, presented: mapAddress))
    }
    if admittedMemoryMapSubstitution(map, info: info) {
      return .failure(.memoryMapFingerprintMismatch)
    }
    if let refusal = processorInventoryScratchOverlapFailure(storage) {
      return .failure(refusal)
    }
    let tree = WindowedSource(source: source, base: info.deviceTree)
    switch TarwinBoot.admitTreeProcessors(tree, family: family, into: storage) {
    case .failure(let failure):
      return .failure(.deviceTreeInventoryAdmission(failure))
    case .success(let inventory):
      switch bindDeviceTreeOwnership(
        base: info.deviceTree, bytes: inventory.treeBytes,
        map: map, mapCount: info.mapCount)
      {
      case .failure(let failure):
        return .failure(.deviceTreeInventoryOwnership(failure))
      case .success:
        let count = inventory.processorCount
        deviceTreeProcessorInventory = UnsafeBufferPointer(rebasing: storage[..<count])
        deviceTreeProcessorInventoryFamily = family
        admittedDeviceTreeProcessorCount = count
        return .success(count)
      }
    }
  }

  /// Admit x64's ACPI multiprocessor-wakeup mailbox as boot evidence through
  /// the immutable handoff RSDP root and the immutable handoff memory map.
  /// The system discovers the mechanism at the point of use, revalidating
  /// the complete root chain rather than trusting bytes located earlier;
  /// the binding then proves the admitted mailbox against the same pinned
  /// map bytes handoff admission validated, so `map` must begin at the
  /// block's immutable map address. `source` is stable caller-pinned memory
  /// indexed by physical address. A checksum-valid MADT without the
  /// type-0x10 record is exact absent-mechanism evidence rather than an
  /// empty artifact. Validation changes no machine state and is therefore
  /// not an IM-044 phase, but x64 publication over the mailbox transport
  /// cannot occur without this artifact.
  @_semantics("tarwin.context.any")
  @unsafe public mutating func admitX64WakeupMailbox<S: ByteSource>(
    _ source: S, map: UnsafeRawBufferPointer, at mapAddress: UInt64
  ) -> Result<X64WakeupMailboxBinding, EarlyBootCompositionFailure> {
    guard let info = bootInfo else { return .failure(.ordering(.handoffNotAdmitted)) }
    guard info.rsdp != 0 else { return .failure(.wakeupMailboxAbsentInHandoff) }
    guard x64WakeupMailbox == nil else { return .failure(.wakeupMailboxAlreadyAdmitted) }
    guard info.mapAddress == mapAddress else {
      return .failure(
        .memoryMapAddressMismatch(admitted: info.mapAddress, presented: mapAddress))
    }
    if admittedMemoryMapSubstitution(map, info: info) {
      return .failure(.memoryMapFingerprintMismatch)
    }
    let discovery: ACPIX64WakeupMailboxDiscoveryEvidence
    switch locateACPIX64WakeupMailbox(source, rsdp: info.rsdp) {
    case .failure(let failure):
      return .failure(.wakeupMailboxDiscovery(failure))
    case .success(let admitted):
      discovery = admitted
    }
    // A checksum-valid table is not yet machine authority: the complete
    // chain must be backed the way the immutable handoff map requires before
    // even its absent-mechanism answer can be trusted. Validation remains
    // inert either way, but the ordering of the public evidence never treats
    // allocator-owned or unbacked bytes as a firmware fact.
    switch bindACPIInventoryOwnership(
      location: discovery.madt, map: map, mapCount: info.mapCount)
    {
    case .failure(let failure):
      return .failure(.wakeupMailboxACPIOwnership(failure))
    case .success:
      break
    }
    guard let mailbox = discovery.mailbox else {
      return .failure(.wakeupMailboxAbsentInFirmware)
    }
    switch X64WakeupMailboxBinding.admit(
      mailbox: mailbox, map: map, mapCount: info.mapCount, source: source)
    {
    case .failure(let failure):
      return .failure(.wakeupMailboxBinding(failure))
    case .success(let binding):
      x64WakeupMailbox = binding
      return .success(binding)
    }
  }

  /// Admit aarch64's PSCI CPU_ON mechanism as boot evidence through the
  /// immutable handoff's firmware roots and the immutable handoff memory
  /// map. The device-tree root is the authoritative description when the
  /// block carries one, exactly as it is for the processor inventory; the
  /// fixed ACPI table is the evidence only when no device-tree root
  /// exists, because Tarwin has no other firmware table the mechanism can
  /// live in. Both paths prove presence and the SMC conduit an EL2 kernel
  /// requires; neither carries a mechanism address to bind, because the
  /// doorbell is an architectural secure-monitor call rather than memory
  /// firmware owns. `map` must be the same pinned memory-map byte extent
  /// handoff admission validated: after the one-pass mechanism scan the
  /// complete consumed tree extent, or the complete checksum-covered root,
  /// XSDT and fixed-table chain, is bound against that ownership evidence
  /// before the artifact exists, so allocator-owned or unbacked bytes can
  /// never become startup-mechanism authority. Validation is one-shot,
  /// changes no machine state and is therefore not an IM-044 phase, but
  /// aarch64 publication over the PSCI transport cannot occur without this
  /// artifact.
  @_semantics("tarwin.context.any")
  @unsafe public mutating func admitAArch64PSCI<S: ByteSource>(
    _ source: S, map: UnsafeRawBufferPointer, at mapAddress: UInt64
  ) -> Result<Void, EarlyBootCompositionFailure> {
    guard let info = bootInfo else { return .failure(.ordering(.handoffNotAdmitted)) }
    guard aarch64PSCIDiscovery == nil else { return .failure(.psciAlreadyAdmitted) }
    guard info.mapAddress == mapAddress else {
      return .failure(
        .memoryMapAddressMismatch(admitted: info.mapAddress, presented: mapAddress))
    }
    if admittedMemoryMapSubstitution(map, info: info) {
      return .failure(.memoryMapFingerprintMismatch)
    }
    if info.deviceTree != 0 {
      let tree = WindowedSource(source: source, base: info.deviceTree)
      let treeBytes: UInt64
      switch TarwinBoot.scanTreePSCI(tree) {
      case .failure(let failure):
        return .failure(.psciTreeAdmission(failure))
      case .success(let consumed):
        treeBytes = consumed
      }
      switch bindDeviceTreeOwnership(
        base: info.deviceTree, bytes: treeBytes, map: map, mapCount: info.mapCount)
      {
      case .failure(let failure):
        return .failure(.psciTreeOwnership(failure))
      case .success:
        aarch64PSCIDiscovery = .deviceTree
        return .success(())
      }
    }
    // One of the two roots is nonzero in every admitted handoff, so the
    // fixed-table path always has its root; a zero root inside the table
    // discovery itself remains the unchanged null-RSDP chain evidence.
    let location: ACPIAArch64PSCILocation
    switch TarwinBoot.locateACPIAArch64PSCI(source, rsdp: info.rsdp) {
    case .failure(let failure):
      return .failure(.psciACPIAdmission(failure))
    case .success(let found):
      location = found
    }
    switch bindACPIAArch64PSCIOwnership(location: location, map: map, mapCount: info.mapCount) {
    case .failure(let failure):
      return .failure(.psciACPIOwnership(failure))
    case .success:
      aarch64PSCIDiscovery = .acpiFixedTable
      return .success(())
    }
  }

  /// Admit the rv64 SBI HSM mechanism as boot evidence through exactly one
  /// probe ECALL. SBI has no firmware table or memory artifact: the base
  /// extension's `sbi_probe_extension` answer for the HSM identifier is
  /// the whole mechanism evidence, and it is read at the point of
  /// admission because nothing earlier can prove firmware still answers
  /// the same way. A present answer is admitted one-shot; a refusal or
  /// absent answer is exact failure evidence but consumes nothing, because
  /// the probe is read-only and a retried probe cannot start a hart.
  /// Admission is not an IM-044 phase, but rv64 publication or the startup
  /// drive over `.sbiHartStart` cannot occur without this evidence.
  @_semantics("tarwin.context.any")
  public mutating func admitRV64SBIHSM(
    invoke: (UInt64, UInt64, UInt64) -> (error: UInt64, value: UInt64)
  ) -> Result<Void, EarlyBootCompositionFailure> {
    guard bootInfo != nil else { return .failure(.ordering(.handoffNotAdmitted)) }
    guard !rv64SBIHSMAdmitted else { return .failure(.sbiHSMAlreadyAdmitted) }
    switch RV64SBIHSMProbe.probeHSM(invoke: invoke) {
    case .failure(let failure):
      return .failure(.sbiHSMProbe(failure))
    case .success:
      rv64SBIHSMAdmitted = true
      return .success(())
    }
  }

  /// Admit the x64 secondary-entry trampoline page as boot evidence
  /// before the first doorbell that can release a processor onto it.
  /// The shape proof is the architectural one both x64 transactions
  /// apply: nonzero, aligned to its one 4 KiB page and inside the
  /// below-1-MiB startup window. The ownership proof is containment in
  /// exactly one admitted usable-memory-inventory region, which is
  /// complete rather than a sample: the immutable handoff objects are
  /// all covered by non-usable memory at admission, so a page wholly
  /// inside usable memory cannot overlap the boot-information block,
  /// the memory-map bytes, the boot set, the kernel image, the event
  /// log or any firmware table — including the acpiNVS wakeup mailbox —
  /// while a page outside every usable region is memory the boot
  /// allocator never owned. Admission is one-shot and changes no
  /// machine state and is therefore not an IM-044 phase, but x64
  /// publication or the startup drive over either x64 transport cannot
  /// occur without this artifact.
  public mutating func admitX64TrampolinePage(
    physical: UInt64
  ) -> Result<Void, EarlyBootCompositionFailure> {
    guard bootInfo != nil else { return .failure(.ordering(.handoffNotAdmitted)) }
    guard usableMemoryBytes != nil else {
      return .failure(.ordering(.memoryInventoryNotEstablished))
    }
    guard x64TrampolinePage == nil else { return .failure(.x64TrampolineAlreadyAdmitted) }
    guard physical != 0, physical & 4095 == 0, physical < 1 << 20 else {
      return .failure(.malformedX64Trampoline(address: physical))
    }
    let pageEnd = physical + 4096
    var backed = false
    if let regions = usableMemoryRegions {
      for index in regions.indices {
        let region = regions[index]
        let (regionEnd, overflow) = region.base.addingReportingOverflow(region.length)
        guard !overflow else { continue }
        if region.base <= physical && pageEnd <= regionEnd {
          backed = true
          break
        }
      }
    }
    guard backed else {
      return .failure(.x64TrampolineOutsideUsableMemory(address: physical))
    }
    x64TrampolinePage = physical
    return .success(())
  }

  /// Admit the kernel image's exact measured physical extent as boot
  /// evidence. The revision-1 handoff block carries the base but no
  /// length, so the kernel image supplies the measured length as its own
  /// evidence; admission binds the complete extent to the same immutable
  /// memory-map bytes handoff admission validated. Coverage may be
  /// piecewise across sorted reserved entries, but usable-memory overlap,
  /// overlap with another map owner or a hole is exact refusal evidence.
  /// The same length must also form a representable virtual extent at the
  /// immutable kernel virtual base because the loader installs one zero-based
  /// image extent by sliding it to that base. Validation is one-shot and
  /// inert and is therefore not an IM-044 phase; aarch64 and rv64 startup
  /// drives cannot positively prove their direct kernel-memory entry without
  /// the artifact, and heap establishment cannot prove its allocator draw
  /// disjoint from the virtual image without it.
  @unsafe public mutating func admitKernelImageExtent(
    physicalBase: UInt64, length: UInt64,
    map: UnsafeRawBufferPointer, at mapAddress: UInt64
  ) -> Result<Void, EarlyBootCompositionFailure> {
    guard let info = bootInfo else { return .failure(.ordering(.handoffNotAdmitted)) }
    guard kernelImageExtent == nil else { return .failure(.kernelImageExtentAlreadyAdmitted) }
    guard info.mapAddress == mapAddress else {
      return .failure(
        .memoryMapAddressMismatch(admitted: info.mapAddress, presented: mapAddress))
    }
    if admittedMemoryMapSubstitution(map, info: info) {
      return .failure(.memoryMapFingerprintMismatch)
    }
    guard length >= 4096, validExtent(physicalBase, length: length) else {
      return .failure(.malformedKernelImageExtent(base: physicalBase, length: length))
    }
    guard validExtent(info.kernelVirtual, length: length) else {
      return .failure(.malformedKernelVirtualExtent(base: info.kernelVirtual, length: length))
    }
    guard physicalBase == info.kernelPhysical else {
      return .failure(
        .kernelImageExtentBaseMismatch(admitted: info.kernelPhysical, presented: physicalBase))
    }
    switch bindKernelImageOwnership(
      base: physicalBase, length: length, map: map, mapCount: info.mapCount)
    {
    case .failure(let failure):
      return .failure(.kernelImageOwnership(failure))
    case .success:
      kernelImageExtent = KernelImageExtent(base: physicalBase, length: length)
      return .success(())
    }
  }

  /// Admit the boot entropy seed of the immutable handoff block as boot
  /// evidence. The seed needs no firmware table or pinned memory beyond the
  /// block itself: admission proves only that the words are not all zero,
  /// which is every legitimate seed the loader can transfer because its
  /// collection failure is terminal rather than a zero handoff. Validation
  /// is one-shot and changes no machine state and is therefore not an
  /// IM-044 phase, but heap establishment cannot occur without this
  /// artifact.
  public mutating func admitBootEntropy() -> Result<Void, EarlyBootCompositionFailure> {
    guard let info = bootInfo else { return .failure(.ordering(.handoffNotAdmitted)) }
    guard !bootEntropyAdmitted else { return .failure(.bootEntropyAlreadyAdmitted) }
    let seed = BootEntropySeed(
      entropy0: info.entropy0, entropy1: info.entropy1, entropy2: info.entropy2,
      entropy3: info.entropy3, entropy4: info.entropy4, entropy5: info.entropy5,
      entropy6: info.entropy6, entropy7: info.entropy7)
    guard !seed.isZero else { return .failure(.zeroBootEntropy) }
    bootEntropySecret = seed
    bootEntropySeedHeld = true
    bootEntropyAdmitted = true
    return .success(())
  }

  /// Hand the admitted seed to its one consumer, the kernel randomness
  /// establishment. The handout is exact-once and moves the secret out of
  /// the composition: the returned value is the consumer's copy, while the
  /// composition's fixed storage is erased through volatile stores before
  /// the handout completes. Admission evidence remains for the later heap
  /// transition. A second take is exact refusal evidence rather than a
  /// second copy of the machine's boot secret, and a take before admission
  /// is the same absent-artifact evidence heap establishment produces.
  public mutating func takeBootEntropySeed() -> Result<BootEntropySeed, EarlyBootCompositionFailure> {
    guard bootEntropyAdmitted else { return .failure(.bootEntropyNotAdmitted) }
    guard !bootSeedConsumed else { return .failure(.bootSeedAlreadyTaken) }
    let seed = bootEntropySecret
    withUnsafeMutableBytes(of: &bootEntropySecret) { bytes in
      guard let base = bytes.baseAddress else { return }
      for offset in 0..<bytes.count {
        VolatileMappedRegister<UInt8>(unsafeBitPattern: UInt(bitPattern: base + offset)).store(0)
      }
    }
    bootEntropySeedHeld = false
    bootSeedConsumed = true
    return .success(seed)
  }

  /// Admit the measured-boot evidence of the immutable handoff: the pinned
  /// event log must exactly cover the extent the admitted block published,
  /// the pinned boot-set bytes must exactly cover its immutable boot-set
  /// extent, and the log must verify against those bytes and the machine's
  /// live PCRs. Replay alone authenticates nothing — a substituted log
  /// replays to substituted values — so PCRs 8, 9 and 12 are replayed over
  /// the complete log and compared with the caller's live reads; only
  /// equality proves the machine's measurements are what the handed log
  /// records. A firmware boot binds the archive through PCR 8 and must have
  /// no PCR 12 extension. The handoff's soft-reboot bit instead requires the
  /// final log record to be the canonical PCR 12 measurement of exactly the
  /// handed replacement archive, while PCRs 8 and 9 remain evidence of the
  /// original firmware boot chain.
  /// Admission is one-shot and changes no machine state beyond the reads,
  /// so it is not an IM-044 phase; a handoff whose immutable block carries
  /// no log is exact absent evidence rather than an empty artifact.
  /// `readPCR` answers the live SHA-256 register value for indices 8, 9 and
  /// 12 or nothing when the TPM read fails.
  @unsafe public mutating func admitMeasuredBoot(
    log: UnsafeRawBufferPointer, at logAddress: UInt64,
    bootSet: UnsafeRawBufferPointer, at bootSetAddress: UInt64,
    readPCR: (UInt8) -> InlineArray<32, UInt8>?
  ) -> Result<MeasuredBootEvidence, EarlyBootCompositionFailure> {
    guard let info = bootInfo else { return .failure(.ordering(.handoffNotAdmitted)) }
    guard measuredBootEvidence == nil else { return .failure(.measuredBootAlreadyAdmitted) }
    guard info.logSize != 0 else { return .failure(.measuredBootLogAbsentInHandoff) }
    guard info.logAddress == logAddress, UInt64(log.count) == info.logSize else {
      return .failure(
        .measuredBootLogExtentMismatch(
          admittedAddress: info.logAddress, admittedBytes: info.logSize,
          presentedAddress: logAddress, presentedBytes: UInt64(log.count)))
    }
    guard info.bootSet == bootSetAddress, UInt64(bootSet.count) == info.bootSetSize else {
      return .failure(
        .measuredBootSetExtentMismatch(
          admittedAddress: info.bootSet, admittedBytes: info.bootSetSize,
          presentedAddress: bootSetAddress, presentedBytes: UInt64(bootSet.count)))
    }
    switch verifyMeasuredBootLog(
      log, bootSet: bootSet, readPCR: readPCR, softReboot: info.security & 0x10 != 0)
    {
    case .failure(let failure):
      return .failure(.measuredBootVerification(failure))
    case .success(let evidence):
      // Developer mode is both a handoff security bit and an explicit PCR 9
      // measurement. The measurement is the attestation evidence, while the
      // handoff bit is what kernel policy reads; tarboot derives them from
      // the same protected state, so any disagreement is substitution or
      // corruption evidence rather than a boot variation. Check before the
      // artifact exists: a failed comparison changes no composition state.
      let handoffDeveloperMode = info.security & 4 != 0
      guard handoffDeveloperMode == evidence.developerMode else {
        return .failure(
          .measuredBootSecurityStateMismatch(
            handoffDeveloperMode: handoffDeveloperMode,
            measuredDeveloperMode: evidence.developerMode))
      }
      // The verified pinning is immutable evidence for every later write
      // transition: publication, inventory parsing, inventory establishment
      // and the startup drive all refuse scratch overlapping these bytes,
      // so the machine's measurement authority survives the boot that
      // verified it. Before this admission the composition cannot know
      // where the caller pinned the log, so the proof begins here.
      measuredLogMemory = compositionBufferExtent(log.baseAddress, byteCount: log.count)
      measuredLogBytes = log
      measuredLogFingerprint = bootMeasurementSHA256(log)
      measuredBootSetMemory = compositionBufferExtent(bootSet.baseAddress, byteCount: bootSet.count)
      measuredBootSetBytes = bootSet
      measuredBootSetFingerprint = bootMeasurementSHA256(bootSet)
      measuredBootEvidence = evidence
      return .success(evidence)
    }
  }

  /// Admit the measured-boot evidence of a DICE secure-element handoff.
  ///
  /// The pinned log and boot-set extents are bound to the immutable block
  /// exactly as they are on a TPM machine, and the TCG log keeps the same
  /// closed measurement shape. The machine binding is not a PCR read because
  /// a DICE element has none: the element's public state must be readable and
  /// unlocked, and its derivation count must exactly account for the initial
  /// boot-set derivation, a developer-mode derivation when present and every
  /// runtime measurement in the continuous log history. The chain value and
  /// count admitted here become the composition's baseline for every later
  /// DICE runtime measurement, so an unrecorded derivation cannot be silently
  /// adopted into software evidence.
  ///
  /// Admission is exact-once and inert on refusal. The returned evidence's
  /// PCR fields are the logical TCG replay values used by the continuation;
  /// they are not live-register claims on a machine without PCRs.
  @available(macOS 26, *)
  @unsafe public mutating func admitDiceMeasuredBoot<R: SecureElementRegisters>(
    log: UnsafeRawBufferPointer, at logAddress: UInt64,
    bootSet: UnsafeRawBufferPointer, at bootSetAddress: UInt64,
    secureElement: inout SecureElementMailbox<R>
  ) -> Result<MeasuredBootEvidence, EarlyBootCompositionFailure> {
    guard let info = bootInfo else { return .failure(.ordering(.handoffNotAdmitted)) }
    guard measuredBootEvidence == nil else { return .failure(.measuredBootAlreadyAdmitted) }
    guard info.logSize != 0 else { return .failure(.measuredBootLogAbsentInHandoff) }
    guard info.logAddress == logAddress, UInt64(log.count) == info.logSize else {
      return .failure(
        .measuredBootLogExtentMismatch(
          admittedAddress: info.logAddress, admittedBytes: info.logSize,
          presentedAddress: logAddress, presentedBytes: UInt64(log.count)))
    }
    guard info.bootSet == bootSetAddress, UInt64(bootSet.count) == info.bootSetSize else {
      return .failure(
        .measuredBootSetExtentMismatch(
          admittedAddress: info.bootSet, admittedBytes: info.bootSetSize,
          presentedAddress: bootSetAddress, presentedBytes: UInt64(bootSet.count)))
    }
    guard let elementState = secureElement.state() else {
      return .failure(.diceSecureElementStateUnreadable)
    }
    switch verifyDiceMeasuredBootLog(
      log, bootSet: bootSet, secureElementState: elementState,
      softReboot: info.security & 0x10 != 0)
    {
    case .failure(let failure):
      return .failure(.diceMeasuredBootVerification(failure))
    case .success(let evidence):
      let handoffDeveloperMode = info.security & 4 != 0
      guard handoffDeveloperMode == evidence.developerMode else {
        return .failure(
          .measuredBootSecurityStateMismatch(
            handoffDeveloperMode: handoffDeveloperMode,
            measuredDeveloperMode: evidence.developerMode))
      }
      measuredLogMemory = compositionBufferExtent(log.baseAddress, byteCount: log.count)
      measuredLogBytes = log
      measuredLogFingerprint = bootMeasurementSHA256(log)
      measuredBootSetMemory = compositionBufferExtent(bootSet.baseAddress, byteCount: bootSet.count)
      measuredBootSetBytes = bootSet
      measuredBootSetFingerprint = bootMeasurementSHA256(bootSet)
      diceMeasurementChain = elementState.chain
      diceMeasurementDerivations = elementState.derivations
      measuredBootEvidence = evidence
      return .success(evidence)
    }
  }

  /// Admit the digest-validated inventory of the immutable measured boot set.
  ///
  /// The archive bytes are not caller-selected input: they are exactly the
  /// pinning measured-boot verification proved against the handed log and the
  /// live PCRs. Admission first recomputes their SHA-256 fingerprint so a
  /// well-formed replacement after verification cannot become a second boot
  /// inventory. The complete TIRA scan then fixes the required early-process,
  /// library, system-root, policy-driver and overlay extents, and every
  /// selected member's BLAKE3-256 is compared with the archive directory in
  /// deterministic role order. On a firmware boot the PCR 9 configuration
  /// digest captured during measured-boot verification is then compared with
  /// SHA-256 over exactly the inventory's `boot.json` payload: live-register
  /// equality alone proves only that firmware extended the digest written in
  /// the log, never that the digest describes this configuration. On a soft
  /// reboot PCR 9 remains the original firmware chain's evidence and the
  /// replacement configuration is instead covered by the final PCR 12 digest
  /// of this complete archive. `driverNames` remains trusted installation
  /// policy in load order rather than archive input.
  ///
  /// Validation is inert and exact-once. Failure consumes nothing, writes no
  /// archive byte and leaves the artifact absent so corrected policy evidence
  /// can still be presented; success records the machine's one inventory
  /// reading because the immutable boot cannot later become a second valid
  /// inventory. Image format, signature notes, entitlements, command-option
  /// interpretation and loader-record validation remain the consumers' own
  /// proofs over these fixed extents.
  public mutating func admitKernelBootSetInventory(
    driverNames: UnsafeBufferPointer<UnsafeRawBufferPointer>,
    digestScratch: inout BootSetBlake3Scratch
  ) -> Result<KernelBootSetInventory, EarlyBootCompositionFailure> {
    guard measuredBootEvidence != nil else { return .failure(.measuredBootNotAdmitted) }
    guard kernelBootSetInventory == nil else { return .failure(.bootSetInventoryAlreadyAdmitted) }
    guard let bytes = measuredBootSetBytes,
      let admittedFingerprint = measuredBootSetFingerprint,
      let currentFingerprint = bootMeasurementSHA256(bytes),
      compositionSameMemoryMapFingerprint(admittedFingerprint, currentFingerprint)
    else { return .failure(.measuredBootSetMutated) }

    switch TarwinBoot.admitKernelBootSetInventory(
      archive: PinnedBootSetBytes(bytes: bytes),
      driverNames: driverNames,
      digestScratch: &digestScratch)
    {
    case .failure(let failure):
      return .failure(.bootSetInventory(failure))
    case .success(let inventory):
      guard let evidence = measuredBootEvidence, let archiveBase = bytes.baseAddress,
        inventory.configuration.offset <= UInt64(bytes.count),
        inventory.configuration.size <= UInt64(bytes.count) - inventory.configuration.offset,
        inventory.configuration.size <= UInt64(Int.max)
      else { return .failure(.measuredBootSetMutated) }
      let configuration = UnsafeRawBufferPointer(
        start: archiveBase.advanced(by: Int(inventory.configuration.offset)),
        count: Int(inventory.configuration.size))
      if evidence.bootConfigurationDigestIsCurrent {
        guard let configurationDigest = bootMeasurementSHA256(configuration),
          compositionSameMemoryMapFingerprint(
            configurationDigest, evidence.bootConfigurationDigest)
        else { return .failure(.bootConfigurationMeasurementDigestMismatch) }
      }
      kernelBootSetInventory = inventory
      return .success(inventory)
    }
  }

  /// Admit the canonical boot-configuration facts of the measured inventory
  /// member and bind them to the immutable handoff.
  ///
  /// The bytes parsed here are not caller-selected configuration input. They
  /// are exactly the digest-validated `boot.json` payload sliced out of the
  /// pinned measured archive, after the archive fingerprint is re-proved.
  /// PCR 9 already binds those bytes' SHA-256 to the machine's measurement;
  /// this admission parses their closed canonical form and proves that TBIB's
  /// slot and command-option bits are the same facts rather than a second
  /// loader-written opinion. Flag spellings are validated for canonical order
  /// and form but are not interpreted here: signature policy already decided
  /// which flags the image allows, and individual kernel-option meanings
  /// remain train-specific consumers' policy.
  ///
  /// Admission is inert and exact-once. Parse or consistency failure consumes
  /// nothing and writes no machine state. Boot-options consumers require the
  /// resulting artifact before interpreting TBIB options, while the heap
  /// ordering chain itself remains independent of train-specific option policy.
  public mutating func admitBootConfiguration(
  ) -> Result<KernelBootConfiguration, EarlyBootCompositionFailure> {
    guard let info = bootInfo else { return .failure(.ordering(.handoffNotAdmitted)) }
    guard let inventory = kernelBootSetInventory else { return .failure(.bootSetInventoryNotAdmitted) }
    guard bootConfiguration == nil else { return .failure(.bootConfigurationAlreadyAdmitted) }
    guard let archive = measuredBootSetBytes, let archiveBase = archive.baseAddress,
      let admittedFingerprint = measuredBootSetFingerprint,
      let currentFingerprint = bootMeasurementSHA256(archive),
      compositionSameMemoryMapFingerprint(admittedFingerprint, currentFingerprint),
      inventory.configuration.offset <= UInt64(archive.count),
      inventory.configuration.size <= UInt64(archive.count) - inventory.configuration.offset,
      inventory.configuration.size <= UInt64(Int.max)
    else { return .failure(.measuredBootSetMutated) }

    let member = UnsafeRawBufferPointer(
      start: archiveBase.advanced(by: Int(inventory.configuration.offset)),
      count: Int(inventory.configuration.size))
    let configuration: KernelBootConfiguration
    switch parseKernelBootConfiguration(member) {
    case .failure(let failure): return .failure(.bootConfigurationParse(failure))
    case .success(let parsed): configuration = parsed
    }
    guard configuration.slot == info.slot else {
      return .failure(
        .bootConfigurationSlotMismatch(configuration: configuration.slot, handoff: info.slot))
    }
    guard configuration.kernelOptions == info.options else {
      return .failure(
        .bootCommandOptionsMismatch(
          configuration: configuration.kernelOptions, handoff: info.options))
    }
    bootConfiguration = configuration
    return .success(configuration)
  }

  /// Whether the initial measurement of `process` has already been published
  /// by this composition. Driver indexes use the inventory's installation
  /// policy load order.
  public func bootSetProcessMeasured(_ process: KernelBootSetProcessMember) -> Bool {
    let bit: UInt32
    switch process {
    case .initProcess: bit = 1
    case .deviceKitManager: bit = 2
    case .bootDriver(let index):
      guard index >= 0, index < 16 else { return false }
      bit = UInt32(1) << UInt32(index + 2)
    }
    return measuredBootSetProcessMask & bit != 0
  }

  /// Prove that one process payload and its canonical path are still the
  /// bytes inventory admission validated, returning the payload digest that
  /// the measurement machine must prove. Both TPM and DICE composition use
  /// this one continuity check so neither machine form can drift into a
  /// different validation order or digest source.
  @available(macOS 26, *)
  @unsafe private func bootSetProcessContinuitySHA256(
    _ process: KernelBootSetProcessMember,
    inventory: borrowing KernelBootSetInventory,
    member: borrowing KernelBootSetMember,
    archiveBase: UnsafeRawPointer,
    image: UnsafeRawBufferPointer
  ) -> Result<BootSetProcessContinuity, EarlyBootCompositionFailure> {
    guard let binding = inventory.measurementBinding(for: process) else {
      return .failure(.bootSetProcessMemberAbsent)
    }
    let imageDigest = firmwareSHA256(image)
    guard compositionSameMemoryMapFingerprint(imageDigest, binding.payloadSHA256) else {
      return .failure(.bootSetProcessPayloadMutated(process))
    }
    var pathStorage = InlineArray<256, UInt8>(repeating: 0)
    let pathLength = Int(member.pathLength)
    for index in 0..<pathLength {
      pathStorage[index] = archiveBase.load(
        fromByteOffset: Int(member.pathOffset) + index, as: UInt8.self)
    }
    let pathMatches = withUnsafeBytes(of: &pathStorage) { storage in
      let bytes = UnsafeRawBufferPointer(start: storage.baseAddress, count: pathLength)
      guard let digest = bootMeasurementSHA256(bytes) else { return false }
      return compositionSameMemoryMapFingerprint(digest, binding.pathSHA256)
    }
    guard pathMatches else { return .failure(.bootSetProcessPathMutated(process)) }
    return .success(
      BootSetProcessContinuity(
        imageSHA256: imageDigest, pathBytes: pathStorage, pathLength: pathLength))
  }

  /// Prove that the secure element still carries exactly the public DICE
  /// state this composition admitted or advanced, and compute the state that
  /// one successful measurement must produce. The read is performed only
  /// after correctable caller geometry, so machine-state refusal cannot be
  /// mistaken for shape failure; no derivation is attempted here.
  @available(macOS 26, *)
  @unsafe private func preflightDiceMeasurement<R: SecureElementRegisters>(
    pcr: UInt8, digest: borrowing InlineArray<32, UInt8>,
    secureElement: inout SecureElementMailbox<R>
  ) -> Result<DiceMeasurementAdvance, EarlyBootCompositionFailure> {
    guard let expectedChain = diceMeasurementChain,
      let expectedDerivations = diceMeasurementDerivations
    else { return .failure(.diceMeasurementAuthorityAbsent) }
    guard let current = secureElement.state() else {
      return .failure(.diceSecureElementStateUnreadable)
    }
    guard !current.derivationLocked else { return .failure(.diceMeasurementDerivationLocked) }
    guard current.derivations != .max else {
      return .failure(.diceMeasurementDerivationCountExhausted)
    }
    guard current.derivations == expectedDerivations,
      compositionSameMemoryMapFingerprint(current.chain, expectedChain)
    else { return .failure(.diceMeasurementChainDiverged) }

    let digestCopy = copy digest
    var input = InlineArray<65, UInt8>(repeating: 0)
    guard withUnsafeMutableBytes(of: &input, {
      tarwinDiceKernelMeasurementInput(pcr: pcr, eventDigest: digestCopy, into: $0)
    }), let nextChain = withUnsafeBytes(of: &input, {
      tarwinDiceExtendedMeasurementChain(before: current.chain, input: $0)
    }) else { return .failure(.diceMeasurementChainDiverged) }
    return .success(
      DiceMeasurementAdvance(chain: nextChain, derivations: current.derivations + 1))
  }

  /// Record the public DICE state proven by a successful runtime measurement.
  @available(macOS 26, *)
  private mutating func recordDiceMeasurementAdvance(_ advance: DiceMeasurementAdvance) {
    diceMeasurementChain = advance.chain
    diceMeasurementDerivations = advance.derivations
  }

  /// Measure one exact early-process member of the admitted boot-set inventory
  /// into the machine's owned measurement continuation.
  ///
  /// This is the composition boundary at which PCR 10 measurement becomes
  /// launch evidence. The image bytes are not caller-selected: the inventory's
  /// digest-validated member extent is sliced out of the same immutable archive
  /// pinning whose measurement was proved against the event log and live PCRs
  /// and whose fingerprint heap establishment re-proved. The event label is
  /// likewise the member's canonical path bytes inside that measured archive,
  /// never a second identity string supplied beside the image. For a policy
  /// driver this preserves installation-policy load order in evidence while
  /// still naming the exact measured member path.
  ///
  /// The method requires heap establishment because an early process cannot
  /// be admitted or entered before the kernel's dynamic composition exists.
  /// Before the machine transaction it recomputes SHA-256 over exactly the
  /// image payload and canonical path bytes and compares them with the fixed
  /// continuity digests retained by inventory admission; the path bytes are
  /// copied once into fixed storage while they are proved, and that copy is
  /// the label the machine transaction publishes. Mutation of either
  /// is exact pre-machine substitution evidence, never measurement evidence
  /// for replacement bytes. Correctable continuation, image, label,
  /// TPM-window and capacity geometry
  /// is pre-flighted and returned without touching the TPM or log. Only after
  /// that validation does the noncopyable continuation perform its machine
  /// transaction; a failure there remains terminal measurement uncertainty and
  /// stops the log. A successful initial measurement is exact-once in this
  /// composition. It does not authorize, load or enter the process: executable
  /// format, signatures, entitlements, dependencies and launch ownership remain
  /// the loader and process compositions' own proofs.
  @available(macOS 26, *)
  @unsafe public mutating func measureBootSetProcess<P: TpmPort>(
    _ process: KernelBootSetProcessMember,
    continuation: inout BootMeasurementLog, port: inout P
  ) -> Result<Void, EarlyBootCompositionFailure> {
    guard heapEstablished else { return .failure(.bootSetProcessMeasurementBeforeHeapEstablished) }
    guard diceMeasurementChain == nil else { return .failure(.tpmMeasurementOnDiceMachine) }
    guard let inventory = kernelBootSetInventory else { return .failure(.bootSetInventoryNotAdmitted) }
    guard !bootSetProcessMeasured(process) else { return .failure(.bootSetProcessAlreadyMeasured) }
    let member: KernelBootSetMember
    let bit: UInt32
    switch process {
    case .initProcess:
      member = inventory.initProcess
      bit = 1
    case .deviceKitManager:
      member = inventory.deviceKitManager
      bit = 2
    case .bootDriver(let index):
      guard index >= 0, index < inventory.driverCount, index < 16,
        let driver = inventory.bootDriver(index)
      else { return .failure(.bootSetProcessMemberAbsent) }
      member = driver
      bit = UInt32(1) << UInt32(index + 2)
    }
    guard let archive = measuredBootSetBytes, let archiveBase = archive.baseAddress,
      member.validArchive, member.found,
      member.offset <= UInt64(archive.count), member.size <= UInt64(archive.count) - member.offset,
      member.size <= UInt64(Int.max),
      member.pathOffset <= UInt64(archive.count),
      member.pathLength <= UInt64(archive.count) - member.pathOffset,
      member.pathLength >= 1, member.pathLength <= 256
    else { return .failure(.bootSetProcessMemberAbsent) }

    let image = UnsafeRawBufferPointer(
      start: archiveBase.advanced(by: Int(member.offset)), count: Int(member.size))
    let label = BootSetArchiveSlice(
      bytes: archive, offset: member.pathOffset, length: member.pathLength)
    if let rejection = continuation.earlyProcessMeasurementRejection(
      image: image, label: label, portByteCount: port.byteCount())
    {
      return .failure(.bootSetProcessMeasurementGeometry(rejection))
    }
    var continuity: BootSetProcessContinuity
    switch bootSetProcessContinuitySHA256(
      process, inventory: inventory, member: member, archiveBase: archiveBase, image: image)
    {
    case .success(let evidence): continuity = evidence
    case .failure(let failure): return .failure(failure)
    }
    let pathLength = continuity.pathLength
    let imageDigest = continuity.imageSHA256
    let measured = withUnsafeBytes(of: &continuity.pathBytes) { storage in
      let machineLabel = CopiedMeasurementLabelBytes(
        bytes: UnsafeRawBufferPointer(start: storage.baseAddress, count: pathLength))
      return continuation.measureEarlyProcess(
        image, imageSHA256: imageDigest, port: &port, byteSourceLabel: machineLabel)
    }
    guard measured else { return .failure(.bootSetProcessMeasurementFailed) }
    measuredBootSetProcessMask |= bit
    return .success(())
  }

  /// DICE form of `measureBootSetProcess`. The member extent and canonical
  /// archive-path label are bound exactly as they are for a TPM machine;
  /// the machine transaction is instead one domain-separated secure-element
  /// derivation followed by the matching TCG event append. Geometry is
  /// pre-flighted before the element is touched, while derivation uncertainty
  /// or post-derivation proof failure remains terminal measurement evidence.
  @available(macOS 26, *)
  @unsafe public mutating func measureBootSetProcess<R: SecureElementRegisters>(
    _ process: KernelBootSetProcessMember,
    continuation: inout BootMeasurementLog,
    secureElement: inout SecureElementMailbox<R>
  ) -> Result<Void, EarlyBootCompositionFailure> {
    guard heapEstablished else { return .failure(.bootSetProcessMeasurementBeforeHeapEstablished) }
    guard let inventory = kernelBootSetInventory else { return .failure(.bootSetInventoryNotAdmitted) }
    guard !bootSetProcessMeasured(process) else { return .failure(.bootSetProcessAlreadyMeasured) }
    let member: KernelBootSetMember
    let bit: UInt32
    switch process {
    case .initProcess:
      member = inventory.initProcess
      bit = 1
    case .deviceKitManager:
      member = inventory.deviceKitManager
      bit = 2
    case .bootDriver(let index):
      guard index >= 0, index < inventory.driverCount, index < 16,
        let driver = inventory.bootDriver(index)
      else { return .failure(.bootSetProcessMemberAbsent) }
      member = driver
      bit = UInt32(1) << UInt32(index + 2)
    }
    guard let archive = measuredBootSetBytes, let archiveBase = archive.baseAddress,
      member.validArchive, member.found,
      member.offset <= UInt64(archive.count), member.size <= UInt64(archive.count) - member.offset,
      member.size <= UInt64(Int.max),
      member.pathOffset <= UInt64(archive.count),
      member.pathLength <= UInt64(archive.count) - member.pathOffset,
      member.pathLength >= 1, member.pathLength <= 256
    else { return .failure(.bootSetProcessMemberAbsent) }

    let image = UnsafeRawBufferPointer(
      start: archiveBase.advanced(by: Int(member.offset)), count: Int(member.size))
    let label = BootSetArchiveSlice(
      bytes: archive, offset: member.pathOffset, length: member.pathLength)
    if let rejection = continuation.diceEarlyProcessMeasurementRejection(
      image: image, label: label)
    {
      return .failure(.bootSetProcessMeasurementGeometry(rejection))
    }
    var continuity: BootSetProcessContinuity
    switch bootSetProcessContinuitySHA256(
      process, inventory: inventory, member: member, archiveBase: archiveBase, image: image)
    {
    case .success(let evidence): continuity = evidence
    case .failure(let failure): return .failure(failure)
    }
    let pathLength = continuity.pathLength
    let imageDigest = continuity.imageSHA256
    let advance: DiceMeasurementAdvance
    switch preflightDiceMeasurement(
      pcr: 10, digest: imageDigest, secureElement: &secureElement)
    {
    case .failure(let failure): return .failure(failure)
    case .success(let value): advance = value
    }
    let measured = withUnsafeBytes(of: &continuity.pathBytes) { storage in
      let machineLabel = CopiedMeasurementLabelBytes(
        bytes: UnsafeRawBufferPointer(start: storage.baseAddress, count: pathLength))
      return continuation.measureEarlyProcess(
        image, imageSHA256: imageDigest, secureElement: &secureElement, byteSourceLabel: machineLabel)
    }
    guard measured else { return .failure(.bootSetProcessMeasurementFailed) }
    recordDiceMeasurementAdvance(advance)
    measuredBootSetProcessMask |= bit
    return .success(())
  }

  /// Measure the initial system image root named by the admitted boot-set
  /// inventory into PCR 11 before that image is mounted.
  ///
  /// The expected root is not caller-selected input: it is the nonzero
  /// thirty-two-byte payload of `system.trfs.root` fixed by the complete
  /// digest-validated inventory of the immutable measured boot set. The
  /// caller still owes the independent snapshot proof that `observed` is the
  /// root of the bytes it is about to mount and that those bytes remain
  /// pinned through mount; this composition binds that observed evidence to
  /// the boot set's expectation and to the canonical `Tarwin system
  /// snapshot` event identity.
  ///
  /// The method requires heap establishment because the initial system image
  /// cannot be mounted before dynamic kernel composition and boot-device
  /// drivers exist. Root mismatch, continuation capacity, digest-bank shape
  /// and TPM-window geometry are pre-flighted without touching the TPM or
  /// log. Only after that validation does the continuation perform its
  /// machine transaction; failure there is terminal measurement uncertainty
  /// and stops the log. A successful initial early-boot measurement is
  /// exact-once. It is mount measurement evidence only, not TRFS root
  /// authentication, snapshot pinning or mount authority.
  @available(macOS 26, *)
  @unsafe public mutating func measureBootSetSystemSnapshotRoot<P: TpmPort>(
    observed: borrowing InlineArray<32, UInt8>,
    continuation: inout BootMeasurementLog, port: inout P
  ) -> Result<Void, EarlyBootCompositionFailure> {
    guard heapEstablished else {
      return .failure(.bootSetSystemRootMeasurementBeforeHeapEstablished)
    }
    guard diceMeasurementChain == nil else { return .failure(.tpmMeasurementOnDiceMachine) }
    guard let inventory = kernelBootSetInventory else { return .failure(.bootSetInventoryNotAdmitted) }
    guard !bootSetSystemRootMeasured else { return .failure(.bootSetSystemRootAlreadyMeasured) }
    let expected = inventory.systemImageRootHash
    var difference: UInt8 = 0
    var firstDifference = 0
    var differenceSeen = false
    for index in 0..<32 {
      let byteDifference = expected[index] ^ observed[index]
      difference |= byteDifference
      if byteDifference != 0, !differenceSeen {
        firstDifference = index
        differenceSeen = true
      }
    }
    guard difference == 0 else {
      return .failure(.bootSetSystemRootMismatch(firstDifference: firstDifference))
    }

    let label = tarwinSystemSnapshotMeasurementLabel
    if let rejection = continuation.systemRootMeasurementRejection(
      labelByteCount: UInt64(label.utf8CodeUnitCount), portByteCount: port.byteCount())
    {
      return .failure(.bootSetSystemRootMeasurementGeometry(rejection))
    }
    guard continuation.measureSystemSnapshotRoot(
      expected: expected, observed: observed, port: &port, label: label)
    else { return .failure(.bootSetSystemRootMeasurementFailed) }
    bootSetSystemRootMeasured = true
    return .success(())
  }

  /// DICE form of `measureBootSetSystemSnapshotRoot`. The expected root is
  /// still only the digest-validated inventory's `system.trfs.root` payload
  /// and the event keeps the canonical PCR 11 label. The machine commit is
  /// one domain-separated secure-element derivation followed by the matching
  /// TCG event append and exact public-chain readback.
  @available(macOS 26, *)
  @unsafe public mutating func measureBootSetSystemSnapshotRoot<R: SecureElementRegisters>(
    observed: borrowing InlineArray<32, UInt8>,
    continuation: inout BootMeasurementLog,
    secureElement: inout SecureElementMailbox<R>
  ) -> Result<Void, EarlyBootCompositionFailure> {
    guard heapEstablished else {
      return .failure(.bootSetSystemRootMeasurementBeforeHeapEstablished)
    }
    guard let inventory = kernelBootSetInventory else { return .failure(.bootSetInventoryNotAdmitted) }
    guard !bootSetSystemRootMeasured else { return .failure(.bootSetSystemRootAlreadyMeasured) }
    let expected = inventory.systemImageRootHash
    var difference: UInt8 = 0
    var firstDifference = 0
    var differenceSeen = false
    for index in 0..<32 {
      let byteDifference = expected[index] ^ observed[index]
      difference |= byteDifference
      if byteDifference != 0, !differenceSeen {
        firstDifference = index
        differenceSeen = true
      }
    }
    guard difference == 0 else {
      return .failure(.bootSetSystemRootMismatch(firstDifference: firstDifference))
    }

    let label = tarwinSystemSnapshotMeasurementLabel
    if let rejection = continuation.diceSystemRootMeasurementRejection(
      labelByteCount: UInt64(label.utf8CodeUnitCount))
    {
      return .failure(.bootSetSystemRootMeasurementGeometry(rejection))
    }
    let advance: DiceMeasurementAdvance
    switch preflightDiceMeasurement(pcr: 11, digest: observed, secureElement: &secureElement) {
    case .failure(let failure): return .failure(failure)
    case .success(let value): advance = value
    }
    guard continuation.measureSystemSnapshotRoot(
      expected: expected, observed: observed, secureElement: &secureElement, label: label)
    else { return .failure(.bootSetSystemRootMeasurementFailed) }
    recordDiceMeasurementAdvance(advance)
    bootSetSystemRootMeasured = true
    return .success(())
  }

  /// Measure one verified replacement boot set into PCR 12 as the commit
  /// edge of this machine's soft reboot.
  ///
  /// The archive bytes are the exact pinned copy the update composition has
  /// already loaded into reserved memory and authenticated as Tarwin §29.3
  /// step 2 requires, including the embedded kernel-image proof. This method
  /// deliberately does not re-perform signature, target, rollback or loader
  /// validation: measurement is evidence about bytes, not authority to enter
  /// them. Its composition role is narrower and exact. The caller cannot
  /// choose a parallel event identity; the event uses the canonical
  /// `Tarwin soft reboot boot set` label shared with the measurement
  /// verifier. Archive shape, overlap, digest-bank form, TPM-window size and
  /// continuation capacity are pre-flighted before any machine transaction,
  /// so correctable caller geometry neither stops nor consumes the log.
  ///
  /// A successful measurement is exact-once for this boot composition. It is
  /// the point after which the soft-reboot path must either enter the measured
  /// kernel or lose the machine; measuring a second candidate would make PCR
  /// 12 describe software that never ran. A TPM or live-register failure after
  /// validation remains terminal measurement uncertainty in the continuation,
  /// exactly as it does for process and system-root measurements.
  @available(macOS 26, *)
  @unsafe public mutating func measureSoftRebootBootSet<P: TpmPort>(
    archive: UnsafeRawBufferPointer,
    continuation: inout BootMeasurementLog, port: inout P
  ) -> Result<Void, EarlyBootCompositionFailure> {
    guard heapEstablished else {
      return .failure(.softRebootMeasurementBeforeHeapEstablished)
    }
    guard diceMeasurementChain == nil else { return .failure(.tpmMeasurementOnDiceMachine) }
    guard !softRebootBootSetMeasured else {
      return .failure(.softRebootBootSetAlreadyMeasured)
    }
    let label = tarwinSoftRebootBootSetMeasurementLabel
    if let rejection = continuation.softRebootMeasurementRejection(
      archive: archive, labelByteCount: UInt64(label.utf8CodeUnitCount),
      portByteCount: port.byteCount())
    {
      return .failure(.softRebootMeasurementGeometry(rejection))
    }
    guard continuation.measureSoftRebootBootSet(archive: archive, port: &port, label: label)
    else { return .failure(.softRebootMeasurementFailed) }
    softRebootBootSetMeasured = true
    return .success(())
  }

  /// DICE form of `measureSoftRebootBootSet`. The pinned archive bytes and
  /// canonical PCR 12 event identity are unchanged; the machine commit is one
  /// domain-separated secure-element derivation before the matching TCG event
  /// append. Exact-once composition evidence still prevents a second candidate
  /// from being represented as the soft reboot this machine committed to.
  @available(macOS 26, *)
  @unsafe public mutating func measureSoftRebootBootSet<R: SecureElementRegisters>(
    archive: UnsafeRawBufferPointer,
    continuation: inout BootMeasurementLog,
    secureElement: inout SecureElementMailbox<R>
  ) -> Result<Void, EarlyBootCompositionFailure> {
    guard heapEstablished else {
      return .failure(.softRebootMeasurementBeforeHeapEstablished)
    }
    guard !softRebootBootSetMeasured else {
      return .failure(.softRebootBootSetAlreadyMeasured)
    }
    let label = tarwinSoftRebootBootSetMeasurementLabel
    if let rejection = continuation.diceSoftRebootMeasurementRejection(
      archive: archive, labelByteCount: UInt64(label.utf8CodeUnitCount))
    {
      return .failure(.softRebootMeasurementGeometry(rejection))
    }
    let digest = firmwareSHA256(archive)
    let advance: DiceMeasurementAdvance
    switch preflightDiceMeasurement(pcr: 12, digest: digest, secureElement: &secureElement) {
    case .failure(let failure): return .failure(failure)
    case .success(let value): advance = value
    }
    guard continuation.measureSoftRebootBootSet(
      archive: archive, archiveSHA256: digest, secureElement: &secureElement, label: label)
    else { return .failure(.softRebootMeasurementFailed) }
    recordDiceMeasurementAdvance(advance)
    softRebootBootSetMeasured = true
    return .success(())
  }

  /// Issue the machine's one writable continuation of the verified measured
  /// boot log.
  ///
  /// The handoff names only the used extent of the immutable firmware log,
  /// not append capacity. This method copies that exact verified prefix into
  /// caller-pinned memory with spare capacity, proves the copy against the
  /// fingerprint of the bytes live-PCR verification used, validates the copied
  /// structure once and replays PCRs 10 through 12 once in the same pass. The
  /// returned noncopyable object is then the only append owner: its runtime
  /// measurements use tracked chain state rather than reparsing or replaying
  /// the whole log for every early process, system snapshot or soft reboot.
  ///
  /// Continuation memory is write evidence before it is measurement evidence,
  /// so every overlap refusal is made before the first copy byte. The proof
  /// covers immutable handoff evidence and the mutable startup, capability
  /// and published-processor artifacts that already exist; a refusal consumes
  /// nothing and leaves the admission available to corrected memory. Only a
  /// successful copy and replay consumes the machine's one artifact.
  @unsafe public mutating func admitMeasuredBootLogContinuation(
    into continuation: UnsafeMutableRawBufferPointer
  ) -> Result<BootMeasurementLog, EarlyBootCompositionFailure> {
    guard measuredBootEvidence != nil else { return .failure(.measuredBootNotAdmitted) }
    guard measurementContinuationMemory == nil else {
      return .failure(.measuredBootLogContinuationAlreadyAdmitted)
    }
    guard let source = measuredLogBytes, let admittedFingerprint = measuredLogFingerprint,
      let currentFingerprint = bootMeasurementSHA256(source),
      compositionSameMemoryMapFingerprint(admittedFingerprint, currentFingerprint),
      let format = EventLogFormat(source)
    else { return .failure(.measuredBootLogMutated) }

    let minimumEventBytes = 12 + format.digestListBytes + 1
    let (requiredBytes, requiredOverflow) = source.count.addingReportingOverflow(minimumEventBytes)
    guard !requiredOverflow, continuation.count >= requiredBytes else {
      return .failure(
        .measuredBootLogContinuationCapacityTooSmall(
          required: requiredOverflow ? Int.max : requiredBytes,
          provided: continuation.count))
    }
    guard let continuationBase = continuation.baseAddress,
      let continuationMemory = compositionBufferExtent(
        UnsafeRawPointer(continuationBase), byteCount: continuation.count)
    else { return .failure(.invalidMeasuredBootLogContinuationMemory) }

    if let bootBlockMemory, continuationMemory.overlaps(bootBlockMemory) {
      return .failure(.measuredBootLogContinuationOverlapsBootBlock)
    }
    if let bootMapMemory, continuationMemory.overlaps(bootMapMemory) {
      return .failure(.measuredBootLogContinuationOverlapsMap)
    }
    if let measuredLogMemory, continuationMemory.overlaps(measuredLogMemory) {
      return .failure(.measuredBootLogContinuationOverlapsEventLog)
    }
    if let measuredBootSetMemory, continuationMemory.overlaps(measuredBootSetMemory) {
      return .failure(.measuredBootLogContinuationOverlapsBootSet)
    }
    if let regions = usableMemoryRegions,
      let inventoryMemory = compositionElementExtent(
        UnsafeRawPointer(regions.baseAddress), count: regions.count,
        stride: MemoryLayout<PhysicalRegion>.stride),
      continuationMemory.overlaps(inventoryMemory)
    {
      return .failure(.measuredBootLogContinuationOverlapsMemoryInventory)
    }
    if processorInventoryArtifactsOverlap(continuationMemory) {
      return .failure(.measuredBootLogContinuationOverlapsProcessorInventory)
    }
    if let startupMemory = admittedStartupControllerIdentity?.stateMemory,
      continuationMemory.overlaps(startupMemory)
    {
      return .failure(.measuredBootLogContinuationOverlapsStartupState)
    }
    if let capabilityMemory = admittedCapabilityReductionIdentity?.stateMemory,
      continuationMemory.overlaps(capabilityMemory)
    {
      return .failure(.measuredBootLogContinuationOverlapsCapabilityState)
    }
    if let processorPublicationMemory, continuationMemory.overlaps(processorPublicationMemory) {
      return .failure(.measuredBootLogContinuationOverlapsProcessorPublication)
    }

    for index in 0..<source.count { continuation[index] = source[index] }
    let copiedPrefix = UnsafeRawBufferPointer(start: continuationBase, count: source.count)
    guard let copiedFingerprint = bootMeasurementSHA256(copiedPrefix),
      compositionSameMemoryMapFingerprint(admittedFingerprint, copiedFingerprint),
      let copiedFormat = EventLogFormat(copiedPrefix),
      copiedFormat.banks == format.banks,
      copiedFormat.digestListBytes == format.digestListBytes,
      copiedFormat.firstEvent == format.firstEvent,
      let chains = replayRuntimeMeasurementPCRs(copiedPrefix, format: copiedFormat)
    else { return .failure(.measuredBootLogMutated) }

    measurementContinuationMemory = continuationMemory
    return .success(
      BootMeasurementLog(
        base: continuationBase, capacityBytes: continuation.count,
        usedBytes: source.count, banks: copiedFormat.banks,
        digestListBytes: copiedFormat.digestListBytes,
        pcr10: chains.pcr10, pcr11: chains.pcr11, pcr12: chains.pcr12))
  }

  /// Whether the pinned map bytes are a well-formed descriptor stream whose
  /// fingerprint differs from the stream admitted with the handoff. Malformed,
  /// truncated or incomplete bytes are deliberately not reported here: the
  /// phase's ownership walker must retain its exact entry-index or byte-count
  /// mutation evidence. A valid but different stream has no such structural
  /// witness, so its fingerprint mismatch is the exact substitution evidence.
  private func admittedMemoryMapSubstitution(
    _ map: UnsafeRawBufferPointer, info: BootInfo
  ) -> Bool {
    let (mapBytes, overflow) = info.mapCount.multipliedReportingOverflow(by: 32)
    guard !overflow, mapBytes <= UInt64(map.count) else { return false }

    var cursor = beginMemoryMap(info.mapCount, available: UInt64(map.count))
    for index in 0..<Int(info.mapCount) {
      func word(_ offset: Int) -> UInt64 {
        UInt64(littleEndian: map.loadUnaligned(fromByteOffset: index * 32 + offset, as: UInt64.self))
      }
      guard acceptRegion(
        &cursor, base: word(0), length: word(8), typeAndAttributes: word(16),
        reserved: word(24))
      else { return false }
    }
    guard completeMemoryMap(cursor) else { return false }
    guard let admitted = bootMapFingerprint,
      let current = compositionMemoryMapFingerprint(map, mapCount: info.mapCount)
    else { return true }
    return !compositionSameMemoryMapFingerprint(admitted, current)
  }

  /// Copy one usable-memory region out of the admitted inventory. The copy
  /// is evidence, not ownership: the caller-pinned artifact must remain
  /// pinned and unmutated for the boot memory composition that consumes it.
  public func usableMemoryRegion(at index: Int) -> PhysicalRegion? {
    guard let regions = usableMemoryRegions, index >= 0, index < regions.count else { return nil }
    return regions[index]
  }

  /// Establish the physical memory inventory from the same pinned map bytes
  /// admission validated, preserving every usable extent as boot evidence
  /// and computing the machine's usable-memory total from it. `scratch` is
  /// caller-pinned fixed storage with worst-case capacity of one region per
  /// memory-map descriptor: validating the complete map before writing would
  /// make the artifact depend on a second reading of mutable bytes, while an
  /// allocation-sized exact count is unavailable before that first reading.
  /// A short, misaligned, unrepresentable or overlapping scratch is exact
  /// caller evidence before any output write. The sum is checked arithmetic:
  /// an overflowing inventory is corruption evidence, never a wrapped
  /// machine size.
  @unsafe public mutating func establishMemoryInventory(
    map: UnsafeRawBufferPointer, at mapAddress: UInt64,
    scratch: UnsafeMutableBufferPointer<PhysicalRegion>
  ) -> Result<UInt64, EarlyBootCompositionFailure> {
    guard bootInfo != nil else { return .failure(.ordering(.handoffNotAdmitted)) }
    guard usableMemoryBytes == nil else {
      return .failure(.ordering(.memoryInventoryAlreadyEstablished))
    }
    guard let info = bootInfo else { return .failure(.ordering(.handoffNotAdmitted)) }
    if info.uefiTable != 0 && runtimeServices == nil {
      return .failure(.runtimeServicesNotAdmitted)
    }
    guard info.mapAddress == mapAddress else {
      return .failure(
        .memoryMapAddressMismatch(admitted: info.mapAddress, presented: mapAddress))
    }
    if admittedMemoryMapSubstitution(map, info: info) {
      return .failure(.memoryMapFingerprintMismatch)
    }
    let mapBytes = info.mapCount * 32
    guard mapBytes <= UInt64(map.count) else {
      return .failure(
        .memoryMapTruncated(requiredBytes: mapBytes, providedBytes: UInt64(map.count)))
    }

    let descriptorCount = Int(info.mapCount)
    guard scratch.count >= descriptorCount else {
      return .failure(
        .memoryInventoryScratchTooSmall(required: descriptorCount, provided: scratch.count))
    }
    guard let scratchBase = scratch.baseAddress else { return .failure(.invalidMemoryInventoryScratch) }
    guard UInt(bitPattern: scratchBase) % UInt(MemoryLayout<PhysicalRegion>.alignment) == 0 else {
      return .failure(.misalignedMemoryInventoryScratch)
    }
    let (scratchByteCount, scratchBytesOverflow) = UInt(scratch.count)
      .multipliedReportingOverflow(by: UInt(MemoryLayout<PhysicalRegion>.stride))
    guard !scratchBytesOverflow,
      let scratchMemory = compositionBufferExtent(
        UnsafeRawPointer(scratchBase), byteCount: Int(scratchByteCount)),
      let mapMemory = compositionBufferExtent(map.baseAddress, byteCount: map.count)
    else { return .failure(.invalidMemoryInventoryScratch) }
    if let bootBlockMemory, scratchMemory.overlaps(bootBlockMemory) {
      return .failure(.memoryInventoryScratchOverlapsBootBlock)
    }
    guard !scratchMemory.overlaps(mapMemory) else {
      return .failure(.memoryInventoryScratchOverlapsMap)
    }
    if processorInventoryArtifactsOverlap(scratchMemory) {
      return .failure(.memoryInventoryScratchOverlapsProcessorInventory)
    }
    if let measuredLogMemory, scratchMemory.overlaps(measuredLogMemory) {
      return .failure(.memoryInventoryScratchOverlapsEventLog)
    }
    if let measuredBootSetMemory, scratchMemory.overlaps(measuredBootSetMemory) {
      return .failure(.memoryInventoryScratchOverlapsBootSet)
    }
    if let measurementContinuationMemory, scratchMemory.overlaps(measurementContinuationMemory) {
      return .failure(.memoryInventoryScratchOverlapsMeasurementContinuation)
    }

    var cursor = beginMemoryMap(info.mapCount, available: UInt64(map.count))
    var usable: UInt64 = 0
    var regionCount = 0
    for i in 0..<descriptorCount {
      func word(_ offset: Int) -> UInt64 {
        UInt64(littleEndian: map.loadUnaligned(fromByteOffset: i * 32 + offset, as: UInt64.self))
      }
      let base = word(0)
      let length = word(8)
      let flags = word(16)
      guard acceptRegion(&cursor, base: base, length: length, typeAndAttributes: flags,
        reserved: word(24))
      else { return .failure(.inventoryMapMutated(entryIndex: i)) }
      let kind = UInt32(truncatingIfNeeded: flags)
      if kind == 0 {
        let (sum, overflow) = usable.addingReportingOverflow(length)
        guard !overflow else { return .failure(.usableMemoryOverflow(entryIndex: i)) }
        scratch[regionCount] = PhysicalRegion(
          base: base, length: length, kind: kind,
          attributes: UInt32(truncatingIfNeeded: flags >> 32))
        regionCount += 1
        usable = sum
      }
    }
    guard completeMemoryMap(cursor) else { return .failure(.inventoryMapIncomplete) }
    guard usable != 0 else { return .failure(.zeroUsableMemory) }
    guard case .success = ordering.establishMemoryInventory() else {
      return .failure(.ordering(.memoryInventoryAlreadyEstablished))
    }
    usableMemoryBytes = usable
    usableMemoryRegionCount = regionCount
    usableMemoryRegions = UnsafeBufferPointer(start: scratchBase, count: regionCount)
    return .success(usable)
  }

  /// Whether a written extent overlaps either admitted processor-inventory
  /// artifact. Only the entries whose immutable firmware order publication
  /// compares are evidence; unused tail capacity of an earlier scratch is not.
  private func processorInventoryArtifactsOverlap(_ memory: Range<UInt>) -> Bool {
    for inventory in [acpiProcessorInventory, deviceTreeProcessorInventory] {
      guard let inventory,
        let inventoryMemory = compositionElementExtent(
          UnsafeRawPointer(inventory.baseAddress), count: inventory.count,
          stride: MemoryLayout<FirmwareProcessor>.stride)
      else { continue }
      if memory.overlaps(inventoryMemory) { return true }
    }
    return false
  }

  /// Validate processor-inventory output scratch against every artifact the
  /// composition already owns before the parser's first write. The parsers
  /// prove count, alignment and arithmetic locally, but they cannot know the
  /// immutable handoff, memory inventory or the other inventory artifact.
  /// The proof covers the scratch's whole capacity because parsing may write
  /// any element before producing the smaller admitted count. A nil answer
  /// leaves locally invalid scratch to the parser's unchanged exact evidence.
  private func processorInventoryScratchOverlapFailure(
    _ storage: UnsafeMutableBufferPointer<FirmwareProcessor>
  ) -> EarlyBootCompositionFailure? {
    guard storage.count > 0, storage.count <= FirmwareProcessor.maximumCount,
      let base = storage.baseAddress,
      UInt(bitPattern: base) % UInt(MemoryLayout<FirmwareProcessor>.alignment) == 0,
      let scratchMemory = compositionElementExtent(
        UnsafeRawPointer(base), count: storage.count,
        stride: MemoryLayout<FirmwareProcessor>.stride)
    else { return nil }
    if let bootBlockMemory, scratchMemory.overlaps(bootBlockMemory) {
      return .processorInventoryScratchOverlapsBootBlock
    }
    if let bootMapMemory, scratchMemory.overlaps(bootMapMemory) {
      return .processorInventoryScratchOverlapsMap
    }
    if let regions = usableMemoryRegions,
      let inventoryMemory = compositionElementExtent(
        UnsafeRawPointer(regions.baseAddress), count: regions.count,
        stride: MemoryLayout<PhysicalRegion>.stride),
      scratchMemory.overlaps(inventoryMemory)
    {
      return .processorInventoryScratchOverlapsMemoryInventory
    }
    if processorInventoryArtifactsOverlap(scratchMemory) {
      return .processorInventoryScratchOverlapsProcessorInventory
    }
    if let measuredLogMemory, scratchMemory.overlaps(measuredLogMemory) {
      return .processorInventoryScratchOverlapsEventLog
    }
    if let measuredBootSetMemory, scratchMemory.overlaps(measuredBootSetMemory) {
      return .processorInventoryScratchOverlapsBootSet
    }
    if let measurementContinuationMemory, scratchMemory.overlaps(measurementContinuationMemory) {
      return .processorInventoryScratchOverlapsMeasurementContinuation
    }
    if let startupMemory = admittedStartupControllerIdentity?.stateMemory,
      scratchMemory.overlaps(startupMemory)
    {
      return .processorInventoryScratchOverlapsStartupState
    }
    if let capabilityMemory = admittedCapabilityReductionIdentity?.stateMemory,
      scratchMemory.overlaps(capabilityMemory)
    {
      return .processorInventoryScratchOverlapsCapabilityState
    }
    if let processorPublicationMemory, scratchMemory.overlaps(processorPublicationMemory) {
      return .processorInventoryScratchOverlapsProcessorPublication
    }
    return nil
  }

  /// Validate the publication output's written extent against every boot
  /// artifact only the composition knows. The startup controller proves
  /// disjointness from its own inventory and state, but it cannot know the
  /// immutable handoff block, memory map, usable-memory inventory or the
  /// composition's admitted firmware inventory artifact. A nil answer either
  /// proves disjointness or leaves a locally invalid/short buffer to the
  /// controller's own exact publication evidence; no overlap refusal here
  /// ever follows a write.
  private func publicationScratchOverlapFailure(
    _ publication: UnsafeMutableBufferPointer<PublishedCPU>, processorCount: Int
  ) -> EarlyBootCompositionFailure? {
    guard publication.count >= processorCount,
      let publicationBase = publication.baseAddress,
      UInt(bitPattern: publicationBase) % UInt(MemoryLayout<PublishedCPU>.alignment) == 0,
      let publicationMemory = compositionElementExtent(
        UnsafeRawPointer(publicationBase), count: processorCount,
        stride: MemoryLayout<PublishedCPU>.stride)
    else { return nil }
    if let bootBlockMemory, publicationMemory.overlaps(bootBlockMemory) {
      return .processorPublicationScratchOverlapsBootBlock
    }
    if let bootMapMemory, publicationMemory.overlaps(bootMapMemory) {
      return .processorPublicationScratchOverlapsMap
    }
    if let regions = usableMemoryRegions,
      let inventoryMemory = compositionElementExtent(
        UnsafeRawPointer(regions.baseAddress), count: regions.count,
        stride: MemoryLayout<PhysicalRegion>.stride),
      publicationMemory.overlaps(inventoryMemory)
    {
      return .processorPublicationScratchOverlapsMemoryInventory
    }
    if processorInventoryArtifactsOverlap(publicationMemory) {
      return .processorPublicationScratchOverlapsProcessorInventory
    }
    if let measuredLogMemory, publicationMemory.overlaps(measuredLogMemory) {
      return .processorPublicationScratchOverlapsEventLog
    }
    if let measuredBootSetMemory, publicationMemory.overlaps(measuredBootSetMemory) {
      return .processorPublicationScratchOverlapsBootSet
    }
    if let measurementContinuationMemory, publicationMemory.overlaps(measurementContinuationMemory) {
      return .processorPublicationScratchOverlapsMeasurementContinuation
    }
    if let startupMemory = admittedStartupControllerIdentity?.stateMemory,
      publicationMemory.overlaps(startupMemory)
    {
      return .processorPublicationScratchOverlapsStartupState
    }
    if let capabilityMemory = admittedCapabilityReductionIdentity?.stateMemory,
      publicationMemory.overlaps(capabilityMemory)
    {
      return .processorPublicationScratchOverlapsCapabilityState
    }
    return nil
  }

  /// Publish the machine's processor population through the startup
  /// controller's all-or-nothing publication. On x64 the controller is first
  /// compared against the composition's admitted ACPI inventory: publication
  /// writes nothing for an absent, unadmitted or substituted inventory. The
  /// output is then bound against the immutable handoff, mutable startup and
  /// capability evidence, and every other composition artifact before the
  /// controller's own pre-write validation, so a publication scratch that
  /// would destroy the evidence being published is exact refusal evidence
  /// rather than a partially overwritten boot. A successful write records
  /// exactly the written population extent as immutable machine evidence;
  /// spare output capacity after it remains caller memory. Later inventory,
  /// capability and measurement-copy transitions must prove themselves
  /// disjoint from that population before their first write. A
  /// population with secondary processors must have been started through
  /// the composition's own drive, and the controller presented here must
  /// carry the same inventory memory, startup-state memory and internal
  /// drive proof that drive consumed: a post-drive value copy shares that
  /// evidence, while a replacement controller can copy the same identities
  /// and write the same terminal states outside the composition's mechanism,
  /// trampoline and entry-point proofs, even over reused backing memory.
  /// Publication without the drive, or over replacement evidence, is exact
  /// refusal evidence even when every state reads entered.
  /// The count the composition records remains the controller's
  /// own publication evidence, so a partially entered machine cannot reach
  /// machine-security activation through this composition at all.
  @unsafe public mutating func publishProcessorPopulation(
    controller: CPUStartupController,
    into publication: UnsafeMutableBufferPointer<PublishedCPU>
  ) -> Result<Int, EarlyBootCompositionFailure> {
    guard bootInfo != nil else { return .failure(.ordering(.handoffNotAdmitted)) }
    guard usableMemoryBytes != nil else {
      return .failure(.ordering(.memoryInventoryNotEstablished))
    }
    guard publishedProcessorCount == nil else {
      return .failure(.ordering(.processorPopulationAlreadyPublished))
    }
    if let refusal = validateStartupControllerAgainstInventory(controller) {
      return .failure(refusal)
    }
    if let refusal = publicationScratchOverlapFailure(
      publication, processorCount: controller.processorCount)
    {
      return .failure(refusal)
    }
    // The drive artifact is the composition's own evidence and therefore
    // follows every corruption and substitution proof: a controller whose
    // inventory, state or publication memory already disagrees with the
    // machine has more exact evidence to report than the missing drive.
    // Consumption rather than the report is the first evidence: a drive
    // that consumed its attempt and failed leaves at least one secondary
    // unentered, so the controller's own all-or-nothing publication refusal
    // below names that machine more exactly than this gate can. Once a drive
    // was consumed, the controller presented here must also be the same
    // evidence the drive consumed. A post-drive value copy shares the backing
    // extents and the internal drive proof; a replacement controller over
    // other memory, or reconstructed over even the same memory, can copy the
    // same firmware identities and write the same terminal states without
    // any of the composition's mechanism, trampoline or entry-point proofs.
    // Both checks are pre-write and change no state.
    if controller.processorCount > 1 {
      guard startupDriveConsumed else { return .failure(.secondaryStartupNotDriven) }
      let inventoryMemoryMatches =
        controller.inventoryMemory == drivenStartupControllerIdentity?.inventoryMemory
      let stateMemoryMatches =
        controller.stateMemory == drivenStartupControllerIdentity?.stateMemory
      let compositionDriveEvidenceMatches =
        controller.compositionDriveIdentity == drivenStartupControllerIdentity
      guard inventoryMemoryMatches && stateMemoryMatches && compositionDriveEvidenceMatches else {
        return .failure(
          .secondaryStartupControllerEvidenceMismatch(
            inventoryMemoryMatches: inventoryMemoryMatches,
            stateMemoryMatches: stateMemoryMatches,
            compositionDriveEvidenceMatches: compositionDriveEvidenceMatches))
      }
    }
    if let refusal = startupControllerAdmissionFailure(controller) {
      return .failure(refusal)
    }
    switch controller.publishKernelEnteredCPUs(into: publication) {
    case .failure(let failure):
      return .failure(.processorPublication(failure))
    case .success(let count):
      guard case .success = ordering.publishProcessorPopulation() else {
        return .failure(.ordering(.processorPopulationAlreadyPublished))
      }
      publishedProcessorCount = count
      processorPublicationMemory = compositionElementExtent(
        UnsafeRawPointer(publication.baseAddress), count: count,
        stride: MemoryLayout<PublishedCPU>.stride)
      publishedProcessorFamily = controller.family
      publishedBootHardwareID = controller.bootHardwareID
      return .success(count)
    }
  }

  /// The firmware processor inventory artifact selected by the immutable
  /// handoff for one processor family, together with the family the firmware
  /// records were parsed for. This is evidence selection only; it performs
  /// no writes and admits nothing.
  private struct CompositionProcessorInventory {
    var entries: UnsafeBufferPointer<FirmwareProcessor>
    var family: ProcessorFamily
  }

  private func admittedProcessorInventory(
    for family: ProcessorFamily
  ) -> Result<CompositionProcessorInventory, EarlyBootCompositionFailure> {
    guard let info = bootInfo else { return .failure(.ordering(.handoffNotAdmitted)) }
    switch family {
    case .x64:
      guard info.rsdp != 0 else { return .failure(.processorInventoryAbsentInHandoff) }
      guard let inventory = acpiProcessorInventory, let inventoryFamily = acpiProcessorInventoryFamily
      else { return .failure(.processorInventoryNotAdmitted) }
      return .success(CompositionProcessorInventory(entries: inventory, family: inventoryFamily))
    case .arm64, .rv64:
      if info.deviceTree != 0 {
        guard let inventory = deviceTreeProcessorInventory,
          let inventoryFamily = deviceTreeProcessorInventoryFamily
        else { return .failure(.processorInventoryNotAdmitted) }
        return .success(CompositionProcessorInventory(entries: inventory, family: inventoryFamily))
      }
      if info.rsdp != 0 {
        guard let inventory = acpiProcessorInventory, let inventoryFamily = acpiProcessorInventoryFamily
        else { return .failure(.processorInventoryNotAdmitted) }
        return .success(CompositionProcessorInventory(entries: inventory, family: inventoryFamily))
      }
      return .failure(.processorInventoryAbsentInHandoff)
    }
  }

  /// Bind the architecture entry path's fresh secondary-processor hold proof
  /// to the admitted immutable firmware inventory. The hold artifact is
  /// produced by the architecture-specific admission functions in
  /// `SecondaryProcessorHold.swift` from live PSCI, x64 startup-control or SBI
  /// HSM evidence; this composition admission does not interrogate firmware
  /// again. It proves instead that the artifact's architecture tag, population
  /// and immutable inventory fingerprint are exactly the inventory the handoff
  /// selected, then records the answer exactly once. Validation failure is a
  /// caller or substitution refusal and consumes nothing because hold admission
  /// itself writes no machine or composition state.
  public mutating func admitSecondaryProcessorHold(
    _ hold: SecondaryProcessorHold
  ) -> Result<Void, EarlyBootCompositionFailure> {
    guard bootInfo != nil else { return .failure(.ordering(.handoffNotAdmitted)) }
    guard secondaryProcessorHoldEvidence == nil else {
      return .failure(.secondaryProcessorHoldAlreadyAdmitted)
    }
    let inventory: CompositionProcessorInventory
    switch admittedProcessorInventory(for: hold.family) {
    case .failure(let failure): return .failure(failure)
    case .success(let selected): inventory = selected
    }
    guard inventory.family == hold.family else {
      return .failure(
        .secondaryProcessorHoldFamilyMismatch(hold: hold.family, startup: inventory.family))
    }
    guard hold.processorCount == inventory.entries.count else {
      return .failure(
        .secondaryProcessorHoldPopulationMismatch(
          holdProcessors: hold.processorCount, admittedProcessors: inventory.entries.count))
    }
    guard hold.inventoryFingerprint == secondaryProcessorInventoryFingerprint(inventory.entries)
    else { return .failure(.secondaryProcessorHoldInventoryMismatch) }
    secondaryProcessorHoldEvidence = hold
    return .success(())
  }

  /// Admit the composition's one startup controller with write-nothing
  /// scratch ownership. Unlike direct `CPUStartupController` construction,
  /// this transition first proves the whole mutable state buffer disjoint
  /// from the immutable handoff, memory-map, memory-inventory,
  /// processor-inventory and measured-boot artifacts and from the admitted
  /// capability-reduction state. Only after that proof may controller
  /// admission zero the state bytes. The processor inventory is compared
  /// before construction as well, so a wrong-family, wrong-population or
  /// substituted inventory neither reaches the machine nor manufactures a
  /// half-valid controller artifact. Admission is exact-once for a distinct
  /// backing artifact. Re-admitting the same state memory and startup shape
  /// before the startup drive is consumed is idempotent because it is the
  /// same artifact, while copying the returned controller value shares that
  /// backing evidence; a replacement constructed outside this transition
  /// never carries the internal admission proof required by drive and
  /// publication.
  @unsafe public mutating func admitStartupController(
    family: ProcessorFamily, transport: CPUStartupTransport,
    processors: UnsafeBufferPointer<FirmwareProcessor>,
    states: UnsafeMutableBufferPointer<UInt8>, bootHardwareID: UInt64
  ) -> Result<CPUStartupController, EarlyBootCompositionFailure> {
    guard bootInfo != nil else { return .failure(.ordering(.handoffNotAdmitted)) }
    guard usableMemoryBytes != nil else {
      return .failure(.ordering(.memoryInventoryNotEstablished))
    }
    // State bytes are write evidence before they are a controller. Prove the
    // whole scratch disjoint from immutable and admitted boot evidence before
    // any inventory, hold or identity comparison can become the reported
    // failure: after corruption those comparisons would describe only the
    // downstream symptom. The proof itself writes nothing, so a refusal
    // leaves admission available to corrected scratch.
    guard let stateMemory = compositionElementExtent(
      UnsafeRawPointer(states.baseAddress), count: states.count,
      stride: MemoryLayout<UInt8>.stride)
    else { return .failure(.startupControllerAdmission(.invalidStateMemory)) }
    if let refusal = startupStateOverlapFailure(memory: stateMemory) { return .failure(refusal) }
    let inventory: CompositionProcessorInventory
    switch admittedProcessorInventory(for: family) {
    case .failure(let failure): return .failure(failure)
    case .success(let selected): inventory = selected
    }
    guard inventory.family == family else {
      return .failure(.processorInventoryFamilyMismatch(admitted: inventory.family, startup: family))
    }
    guard inventory.entries.count == processors.count else {
      return .failure(
        .processorInventoryPopulationMismatch(
          admittedProcessors: inventory.entries.count, startupProcessors: processors.count))
    }
    for index in inventory.entries.indices {
      let admitted = inventory.entries[index]
      let presented = processors[index]
      guard admitted.hardwareID == presented.hardwareID && admitted.acpiUID == presented.acpiUID
      else { return .failure(.processorInventoryIdentityMismatch(inventoryIndex: index)) }
    }
    // The inventory comparison alone does not prove the entry-state half of
    // §6.6: firmware can enumerate processors that were already running at
    // handoff. Require the exact typestate artifact the entry path collected,
    // bound above to this same immutable inventory, before controller
    // admission is allowed to write even one startup-state byte.
    guard let hold = secondaryProcessorHoldEvidence else {
      return .failure(.secondaryProcessorHoldNotAdmitted)
    }
    guard hold.family == family else {
      return .failure(.secondaryProcessorHoldFamilyMismatch(hold: hold.family, startup: family))
    }
    guard hold.bootHardwareID == bootHardwareID else {
      return .failure(
        .secondaryProcessorHoldBootMismatch(
          holdBootHardwareID: hold.bootHardwareID, startupBootHardwareID: bootHardwareID))
    }
    let inventoryMemory = compositionElementExtent(
      UnsafeRawPointer(processors.baseAddress), count: processors.count,
      stride: MemoryLayout<FirmwareProcessor>.stride)
    let candidateIdentity = CPUStartupCompositionMemoryIdentity(
      inventoryMemory: inventoryMemory, stateMemory: stateMemory,
      family: family, transport: transport, bootHardwareID: bootHardwareID)
    if let admitted = admittedStartupControllerIdentity,
      admitted.stateMemory != candidateIdentity.stateMemory
        || admitted.family != candidateIdentity.family
        || admitted.transport != candidateIdentity.transport
        || admitted.bootHardwareID != candidateIdentity.bootHardwareID
        || startupDriveConsumed
    {
      return .failure(.startupControllerAlreadyAdmitted)
    }
    switch CPUStartupController.admit(
      family: family, transport: transport, processors: processors,
      states: states, bootHardwareID: bootHardwareID)
    {
    case .failure(let failure):
      return .failure(.startupControllerAdmission(failure))
    case .success(var controller):
      let identity = CPUStartupCompositionMemoryIdentity(
        inventoryMemory: controller.inventoryMemory, stateMemory: controller.stateMemory,
        family: controller.family, transport: controller.transport,
        bootHardwareID: controller.bootHardwareID)
      controller.compositionAdmissionIdentity = identity
      admittedStartupControllerIdentity = identity
      return .success(controller)
    }
  }

  /// Admit the composition's one machine-capability reduction with the same
  /// write-nothing scratch ownership rule. Direct reduction construction
  /// zeroes caller state before the composition can know whether those bytes
  /// are the immutable handoff, memory map, inventory evidence, measured-boot
  /// evidence, startup state or published processor population. This
  /// admission performs the overlap proof first and only then invokes the
  /// reduction's own validating constructor.
  /// It is exact-once for a distinct backing artifact because machine
  /// security has one machine-wide answer. Re-admitting the same state memory
  /// and population before machine-security activation is idempotent because
  /// it is the same artifact, while copying the returned reduction value
  /// shares that backing evidence.
  @unsafe public mutating func admitCapabilityReduction<Evidence: MachineCapabilityEvidence>(
    population: Int, states: UnsafeMutableBufferPointer<UInt8>
  ) -> Result<ProcessorCapabilityReduction<Evidence>, EarlyBootCompositionFailure> {
    guard bootInfo != nil else { return .failure(.ordering(.handoffNotAdmitted)) }
    guard usableMemoryBytes != nil else {
      return .failure(.ordering(.memoryInventoryNotEstablished))
    }
    guard let stateMemory = compositionElementExtent(
      UnsafeRawPointer(states.baseAddress), count: states.count,
      stride: MemoryLayout<UInt8>.stride)
    else { return .failure(.capabilityReductionAdmission(.invalidStateMemory)) }
    let candidateIdentity = ProcessorCapabilityCompositionMemoryIdentity(
      stateMemory: stateMemory, population: population)
    if let admitted = admittedCapabilityReductionIdentity,
      admitted != candidateIdentity || machineSecurityActivated
    {
      return .failure(.capabilityReductionAlreadyAdmitted)
    }
    if let refusal = capabilityStateOverlapFailure(memory: stateMemory) { return .failure(refusal) }

    switch ProcessorCapabilityReduction<Evidence>.admit(population: population, states: states) {
    case .failure(let failure):
      return .failure(.capabilityReductionAdmission(failure))
    case .success(var reduction):
      let identity = ProcessorCapabilityCompositionMemoryIdentity(
        stateMemory: reduction.stateMemory, population: reduction.population)
      reduction.compositionAdmissionIdentity = identity
      admittedCapabilityReductionIdentity = identity
      return .success(reduction)
    }
  }

  /// Validate the composition-mediated admission artifact after every more
  /// specific memory, inventory, mechanism and corruption proof. The marker
  /// is internal proof that overlap validation preceded the constructor's
  /// state initialization; it is deliberately late in the evidence order so
  /// publication-overlap and driven-controller substitution failures keep
  /// their exact names rather than collapsing into missing admission proof.
  private func startupControllerAdmissionFailure(
    _ controller: CPUStartupController
  ) -> EarlyBootCompositionFailure? {
    guard controller.compositionAdmissionIdentity != nil else {
      return .startupControllerNotAdmitted
    }
    let inventoryMemoryMatches =
      controller.inventoryMemory == admittedStartupControllerIdentity?.inventoryMemory
    let stateMemoryMatches =
      controller.stateMemory == admittedStartupControllerIdentity?.stateMemory
    let admissionEvidenceMatches =
      controller.compositionAdmissionIdentity == admittedStartupControllerIdentity
    guard inventoryMemoryMatches && stateMemoryMatches && admissionEvidenceMatches else {
      return .startupControllerEvidenceMismatch(
        inventoryMemoryMatches: inventoryMemoryMatches,
        stateMemoryMatches: stateMemoryMatches)
    }
    return nil
  }

  /// Compare a startup controller against the composition's admitted
  /// firmware inventory without changing any state. This is the one
  /// validation both the secondary-startup drive and publication perform:
  /// the drive runs it before the first machine-visible doorbell so a
  /// substituted controller never reaches the machine, and publication runs
  /// it again because the controller presented there is caller input.
  private func validateStartupControllerAgainstInventory(
    _ controller: CPUStartupController
  ) -> EarlyBootCompositionFailure? {
    // The overlap proof outranks every comparison below: a state scratch
    // overlapping immutable evidence is the root cause of any corruption
    // the drive already wrote, while a family, population or identity
    // mismatch after such corruption is only its downstream symptom.
    if let refusal = startupStateOverlapFailure(controller) { return refusal }
    let inventory: UnsafeBufferPointer<FirmwareProcessor>
    let inventoryFamily: ProcessorFamily
    switch controller.family {
    case .x64:
      guard let info = bootInfo, info.rsdp != 0 else {
        return .processorInventoryAbsentInHandoff
      }
      guard let acpiInventory = acpiProcessorInventory,
        let acpiFamily = acpiProcessorInventoryFamily
      else { return .processorInventoryNotAdmitted }
      if controller.transport == .x64AcpiWakeupMailbox, x64WakeupMailbox == nil {
        return .wakeupMailboxNotAdmitted
      }
      inventory = acpiInventory
      inventoryFamily = acpiFamily
    case .arm64, .rv64:
      guard let info = bootInfo else { return .ordering(.handoffNotAdmitted) }
      if info.deviceTree != 0 {
        guard let treeInventory = deviceTreeProcessorInventory,
          let treeFamily = deviceTreeProcessorInventoryFamily
        else { return .processorInventoryNotAdmitted }
        inventory = treeInventory
        inventoryFamily = treeFamily
      } else if info.rsdp != 0 {
        guard let acpiInventory = acpiProcessorInventory,
          let acpiFamily = acpiProcessorInventoryFamily
        else { return .processorInventoryNotAdmitted }
        inventory = acpiInventory
        inventoryFamily = acpiFamily
      } else {
        return .processorInventoryAbsentInHandoff
      }
    }
    if controller.transport == .psciCPUOn, aarch64PSCIDiscovery == nil {
      return .psciNotAdmitted
    }
    if controller.transport == .sbiHartStart, !rv64SBIHSMAdmitted {
      return .sbiHSMNotAdmitted
    }
    guard inventoryFamily == controller.family else {
      return .processorInventoryFamilyMismatch(
        admitted: inventoryFamily, startup: controller.family)
    }
    guard inventory.count == controller.processorCount else {
      return .processorInventoryPopulationMismatch(
        admittedProcessors: inventory.count, startupProcessors: controller.processorCount)
    }
    for index in inventory.indices {
      let processor = inventory[index]
      guard controller.inventoryEntryMatches(
        index, hardwareID: processor.hardwareID, acpiUID: processor.acpiUID)
      else {
        return .processorInventoryIdentityMismatch(inventoryIndex: index)
      }
    }
    // The controller now provably describes this machine's inventory, so
    // the machine-reached memory artifacts are the remaining evidence. A
    // substituted or mismatched controller outranks the trampoline
    // question because its startup requests are not this machine's at
    // all; only the exact controller's x64 doorbell can release a
    // secondary onto the copied real-mode page.
    if controller.family == .x64, x64TrampolinePage == nil {
      return .x64TrampolineNotAdmitted
    }
    return nil
  }

  /// Bind the controller's mutable startup-state scratch against every boot
  /// artifact only the composition knows. The controller proves its state
  /// disjoint from its own inventory at admission, but it cannot know the
  /// immutable handoff block, the immutable memory-map bytes, the admitted
  /// usable-memory inventory or the admitted processor-inventory artifacts;
  /// every drive transition writes this scratch, so an overlapping extent
  /// would destroy the evidence the machine is being driven over. A nil
  /// extent is impossible for an admitted controller and leaves no overlap
  /// the composition can name. The proof is pre-write for every transition
  /// the composition itself drives and changes no machine or ordering state.
  private func startupStateOverlapFailure(
    memory stateMemory: Range<UInt>
  ) -> EarlyBootCompositionFailure? {
    if let bootBlockMemory, stateMemory.overlaps(bootBlockMemory) {
      return .startupStateOverlapsBootBlock
    }
    if let bootMapMemory, stateMemory.overlaps(bootMapMemory) {
      return .startupStateOverlapsMap
    }
    if let regions = usableMemoryRegions,
      let inventoryMemory = compositionElementExtent(
        UnsafeRawPointer(regions.baseAddress), count: regions.count,
        stride: MemoryLayout<PhysicalRegion>.stride),
      stateMemory.overlaps(inventoryMemory)
    {
      return .startupStateOverlapsMemoryInventory
    }
    if processorInventoryArtifactsOverlap(stateMemory) {
      return .startupStateOverlapsProcessorInventory
    }
    if let measuredLogMemory, stateMemory.overlaps(measuredLogMemory) {
      return .startupStateOverlapsEventLog
    }
    if let measuredBootSetMemory, stateMemory.overlaps(measuredBootSetMemory) {
      return .startupStateOverlapsBootSet
    }
    if let measurementContinuationMemory, stateMemory.overlaps(measurementContinuationMemory) {
      return .startupStateOverlapsMeasurementContinuation
    }
    if let capabilityMemory = admittedCapabilityReductionIdentity?.stateMemory,
      stateMemory.overlaps(capabilityMemory)
    {
      return .startupStateOverlapsCapabilityState
    }
    return nil
  }

  private func startupStateOverlapFailure(
    _ controller: CPUStartupController
  ) -> EarlyBootCompositionFailure? {
    guard let stateMemory = controller.stateMemory else { return nil }
    return startupStateOverlapFailure(memory: stateMemory)
  }

  /// Bind capability-reduction mutable state against the same immutable boot
  /// evidence before admission zeroes it. The overlap cases are distinct
  /// from startup's so the caller can identify which fixed state owner is
  /// being admitted, while the ownership rule is exactly the same.
  private func capabilityStateOverlapFailure(
    memory stateMemory: Range<UInt>
  ) -> EarlyBootCompositionFailure? {
    if let bootBlockMemory, stateMemory.overlaps(bootBlockMemory) {
      return .capabilityStateOverlapsBootBlock
    }
    if let bootMapMemory, stateMemory.overlaps(bootMapMemory) {
      return .capabilityStateOverlapsMap
    }
    if let regions = usableMemoryRegions,
      let inventoryMemory = compositionElementExtent(
        UnsafeRawPointer(regions.baseAddress), count: regions.count,
        stride: MemoryLayout<PhysicalRegion>.stride),
      stateMemory.overlaps(inventoryMemory)
    {
      return .capabilityStateOverlapsMemoryInventory
    }
    if processorInventoryArtifactsOverlap(stateMemory) {
      return .capabilityStateOverlapsProcessorInventory
    }
    if let measuredLogMemory, stateMemory.overlaps(measuredLogMemory) {
      return .capabilityStateOverlapsEventLog
    }
    if let measuredBootSetMemory, stateMemory.overlaps(measuredBootSetMemory) {
      return .capabilityStateOverlapsBootSet
    }
    if let measurementContinuationMemory, stateMemory.overlaps(measurementContinuationMemory) {
      return .capabilityStateOverlapsMeasurementContinuation
    }
    if let startupMemory = admittedStartupControllerIdentity?.stateMemory,
      stateMemory.overlaps(startupMemory)
    {
      return .capabilityStateOverlapsStartupState
    }
    if let processorPublicationMemory, stateMemory.overlaps(processorPublicationMemory) {
      return .capabilityStateOverlapsProcessorPublication
    }
    return nil
  }

  /// The composition refusal that must be answered before any secondary
  /// startup issue closure can run. This is one proof shared by the raw
  /// architecture-transaction drive and the transport-specific drives:
  /// ordering and one-shot consumption outrank controller substitution,
  /// inventory mismatch and missing mechanism artifacts, and every refusal
  /// is pre-machine.
  private func secondaryStartupDriveRefusal(
    _ controller: CPUStartupController
  ) -> EarlyBootCompositionFailure? {
    guard bootInfo != nil else { return .ordering(.handoffNotAdmitted) }
    guard usableMemoryBytes != nil else { return .ordering(.memoryInventoryNotEstablished) }
    guard !startupDriveConsumed else { return .secondaryStartupAlreadyDriven }
    if let refusal = validateStartupControllerAgainstInventory(controller) { return refusal }
    return startupControllerAdmissionFailure(controller)
  }

  /// The composition refusal when a direct kernel-memory entry point is
  /// provably wrong for aarch64 or rv64 startup. Allocator memory is the
  /// more exact negative proof because it can never be kernel memory;
  /// outside that inventory the admitted measured-kernel extent is the
  /// positive proof, and an entry beyond the half-open extent is exact
  /// substitution evidence. A missing extent is exact missing-artifact
  /// evidence. Every refusal is pre-machine and consumes nothing.
  private func startupEntryOverlapRefusal(
    entryPoint: UInt64
  ) -> EarlyBootCompositionFailure? {
    if let regions = usableMemoryRegions {
      for index in 0..<regions.count {
        let region = regions[index]
        guard region.length != 0, entryPoint >= region.base else { continue }
        if entryPoint - region.base < region.length {
          return .startupEntryInUsableMemory(entryPoint: entryPoint, regionIndex: index)
        }
      }
    }
    guard let kernelImageExtent else { return .kernelImageExtentNotAdmitted }
    if !kernelImageExtent.contains(entryPoint) {
      return .startupEntryOutsideKernelImage(entryPoint: entryPoint)
    }
    return nil
  }

  /// Consume the one drive attempt and run the architecture drive after
  /// `secondaryStartupDriveRefusal` has proven the composition and controller.
  /// The consumption point is deliberately after every pre-machine refusal
  /// and before the first doorbell the issue closure can publish. The exact
  /// backing extents are part of the consumed evidence and are also admitted
  /// into the controller as internal drive proof: a post-drive value copy
  /// still names them, while a replacement controller cannot later claim the
  /// transitions this drive admitted, even over reused backing memory.
  private mutating func driveValidatedSecondaryStartup<IssueFailure: Error & Equatable>(
    controller: inout CPUStartupController,
    issue: (CPUStartupRequest) -> Result<Void, IssueFailure>,
    securityEvidence: (CPUStartupRequest) -> CPUStartupSecurityFeatureSet?,
    kernelEntryEvidence: (CPUStartupRequest) -> Bool,
    now: () -> UInt64
  ) -> Result<SecondaryCPUStartupDriveReport, SecondaryStartupCompositionFailure<IssueFailure>> {
    startupDriveConsumed = true
    let identity = CPUStartupCompositionMemoryIdentity(
      inventoryMemory: controller.inventoryMemory,
      stateMemory: controller.stateMemory,
      family: controller.family, transport: controller.transport,
      bootHardwareID: controller.bootHardwareID)
    controller.compositionDriveIdentity = identity
    drivenStartupControllerIdentity = identity
    switch driveSecondaryCPUStartup(
      controller: &controller, issue: issue, securityEvidence: securityEvidence,
      kernelEntryEvidence: kernelEntryEvidence, now: now)
    {
    case .failure(let failure):
      return .failure(.drive(failure))
    case .success(let report):
      secondaryStartupReport = report
      return .success(report)
    }
  }

  /// Drive every secondary processor of the machine from issuance through
  /// security evidence and kernel entry, one at a time in immutable
  /// firmware inventory order. This is the composition's machine-reaching
  /// startup transition: the controller is validated against the admitted
  /// firmware inventory before the first doorbell, so a substituted,
  /// wrong-population or wrong-family controller, and an x64 mailbox
  /// transport whose mechanism was never admitted, are exact refusal
  /// evidence that never reaches the machine.
  ///
  /// Starting processors is part of the publication path, so the memory
  /// inventory must be established first: a kernel-entered secondary runs
  /// in a machine whose inventory already exists. The attempt is consumed
  /// before the first doorbell and never repeated, whether the drive
  /// completes or fails, because an architecture transaction failure does
  /// not prove its doorbell never started the processor. `issue` is the
  /// architecture transaction for one admitted request; the evidence
  /// closures are non-destructive polling readers of the per-processor
  /// publication the boot composition owns, and `now` is monotonic
  /// nanoseconds on the boot processor.
  @_semantics("tarwin.context.any")
  public mutating func driveSecondaryStartup<IssueFailure: Error & Equatable>(
    controller: inout CPUStartupController,
    issue: (CPUStartupRequest) -> Result<Void, IssueFailure>,
    securityEvidence: (CPUStartupRequest) -> CPUStartupSecurityFeatureSet?,
    kernelEntryEvidence: (CPUStartupRequest) -> Bool,
    now: () -> UInt64
  ) -> Result<SecondaryCPUStartupDriveReport, SecondaryStartupCompositionFailure<IssueFailure>> {
    if let refusal = secondaryStartupDriveRefusal(controller) {
      return .failure(.composition(refusal))
    }
    return driveValidatedSecondaryStartup(
      controller: &controller, issue: issue, securityEvidence: securityEvidence,
      kernelEntryEvidence: kernelEntryEvidence, now: now)
  }

  /// Drive x64 secondaries through the INIT-SIPI-SIPI transaction using the
  /// one trampoline page admitted into the composition. Unlike the raw drive,
  /// this surface has no trampoline parameter: a caller cannot validate one
  /// owned low-memory page and then release processors onto a substitute.
  /// `send` is the architecture's atomic x2APIC interrupt-command write,
  /// `wait` its monotonic nanosecond delay and `now` its monotonic clock;
  /// the evidence closures are the same non-destructive per-processor
  /// publication readers the raw drive consumes.
  @_semantics("tarwin.context.any")
  public mutating func driveX64InitSipiSipiStartup(
    controller: inout CPUStartupController,
    send: (UInt64) -> Void,
    wait: (UInt64) -> Void,
    securityEvidence: (CPUStartupRequest) -> CPUStartupSecurityFeatureSet?,
    kernelEntryEvidence: (CPUStartupRequest) -> Bool,
    now: () -> UInt64
  ) -> Result<
    SecondaryCPUStartupDriveReport,
    SecondaryStartupCompositionFailure<X64InitSipiSipiStartFailure>
  > {
    if let refusal = secondaryStartupDriveRefusal(controller) {
      return .failure(.composition(refusal))
    }
    guard controller.transport == .x64InitSipiSipi else {
      return .failure(
        .composition(
          .startupTransportMismatch(
            required: .x64InitSipiSipi, presented: controller.transport)))
    }
    guard let trampoline = x64TrampolinePage else {
      return .failure(.composition(.x64TrampolineNotAdmitted))
    }
    return driveValidatedSecondaryStartup(
      controller: &controller,
      issue: { request -> Result<Void, X64InitSipiSipiStartFailure> in
        switch X64InitSipiSipiTransaction.start(
          request: request, trampolinePhysical: trampoline, send: send, wait: wait)
        {
        case .success: return .success(())
        case .failure(let failure): return .failure(failure)
        }
      },
      securityEvidence: securityEvidence,
      kernelEntryEvidence: kernelEntryEvidence,
      now: now)
  }

  /// Drive x64 secondaries through the ACPI multiprocessor-wakeup mailbox
  /// using the one mailbox binding and trampoline page admitted into the
  /// composition. The mailbox mapping and ACPI entry remain caller evidence
  /// because the composition owns neither the mapping nor the copied code
  /// layout, but the doorbell physical page, mailbox binding and trampoline
  /// page are not parameters: a caller cannot validate one artifact and
  /// then ring or enter through a substitute. `now` is the monotonic
  /// nanosecond clock used both for firmware acknowledgment and the drive's
  /// processor-online evidence budget.
  @_semantics("tarwin.context.any")
  @unsafe public mutating func driveX64WakeupMailboxStartup(
    controller: inout CPUStartupController,
    into mailbox: UnsafeMutableRawBufferPointer,
    mappedMailboxPhysical: UInt64,
    entryPhysical: UInt64,
    securityEvidence: (CPUStartupRequest) -> CPUStartupSecurityFeatureSet?,
    kernelEntryEvidence: (CPUStartupRequest) -> Bool,
    now: () -> UInt64
  ) -> Result<
    SecondaryCPUStartupDriveReport,
    SecondaryStartupCompositionFailure<X64WakeupMailboxStartFailure>
  > {
    if let refusal = secondaryStartupDriveRefusal(controller) {
      return .failure(.composition(refusal))
    }
    guard controller.transport == .x64AcpiWakeupMailbox else {
      return .failure(
        .composition(
          .startupTransportMismatch(
            required: .x64AcpiWakeupMailbox, presented: controller.transport)))
    }
    guard let binding = x64WakeupMailbox else {
      return .failure(.composition(.wakeupMailboxNotAdmitted))
    }
    guard let trampoline = x64TrampolinePage else {
      return .failure(.composition(.x64TrampolineNotAdmitted))
    }
    return driveValidatedSecondaryStartup(
      controller: &controller,
      issue: { request -> Result<Void, X64WakeupMailboxStartFailure> in
        switch X64WakeupMailboxTransaction.start(
          into: mailbox, binding: binding, mappedMailboxPhysical: mappedMailboxPhysical,
          request: request, trampolinePhysical: trampoline, entryPhysical: entryPhysical,
          now: now)
        {
        case .success: return .success(())
        case .failure(let failure): return .failure(failure)
        }
      },
      securityEvidence: securityEvidence,
      kernelEntryEvidence: kernelEntryEvidence,
      now: now)
  }

  /// Drive aarch64 secondaries through the PSCI CPU_ON secure-monitor
  /// transaction. Unlike the raw drive, this surface has no issue closure:
  /// the composition itself constructs exactly one validated CPU_ON
  /// transaction per request, so a caller cannot validate the mechanism
  /// artifact and then doorbell through a substitute closure. The entry
  /// point is bound to the admitted usable-memory inventory before any
  /// monitor call: CPU_ON releases the processor directly at the entry in
  /// kernel memory, and kernel memory is never allocator-usable, so an
  /// entry inside a usable region is exact pre-machine
  /// `startupEntryInUsableMemory` evidence rather than a doorbell into
  /// memory the allocator can hand out. Outside the usable inventory the
  /// admitted measured-kernel extent is the positive proof: an entry
  /// beyond its half-open end is exact pre-machine
  /// `startupEntryOutsideKernelImage` evidence, while the missing extent
  /// artifact is `kernelImageExtentNotAdmitted`. The context remains
  /// caller evidence exactly as the transaction defines it; `invoke` is
  /// the architecture's SMC primitive taking x0 through x3 and returning
  /// the x0 result word,
  /// performing exactly one secure monitor call per invocation. The
  /// evidence closures are the same non-destructive per-processor
  /// publication readers the raw drive consumes.
  @_semantics("tarwin.context.any")
  public mutating func driveAArch64PSCIStartup(
    controller: inout CPUStartupController,
    entryPoint: UInt64,
    contextID: UInt64,
    invoke: (UInt64, UInt64, UInt64, UInt64) -> UInt64,
    securityEvidence: (CPUStartupRequest) -> CPUStartupSecurityFeatureSet?,
    kernelEntryEvidence: (CPUStartupRequest) -> Bool,
    now: () -> UInt64
  ) -> Result<
    SecondaryCPUStartupDriveReport,
    SecondaryStartupCompositionFailure<AArch64PSCIStartFailure>
  > {
    if let refusal = secondaryStartupDriveRefusal(controller) {
      return .failure(.composition(refusal))
    }
    guard controller.transport == .psciCPUOn else {
      return .failure(
        .composition(
          .startupTransportMismatch(
            required: .psciCPUOn, presented: controller.transport)))
    }
    guard aarch64PSCIDiscovery != nil else {
      return .failure(.composition(.psciNotAdmitted))
    }
    if let refusal = startupEntryOverlapRefusal(entryPoint: entryPoint) {
      return .failure(.composition(refusal))
    }
    return driveValidatedSecondaryStartup(
      controller: &controller,
      issue: { request -> Result<Void, AArch64PSCIStartFailure> in
        switch AArch64PSCIStartTransaction.start(
          request: request, entryPoint: entryPoint, contextID: contextID, invoke: invoke)
        {
        case .success: return .success(())
        case .failure(let failure): return .failure(failure)
        }
      },
      securityEvidence: securityEvidence,
      kernelEntryEvidence: kernelEntryEvidence,
      now: now)
  }

  /// Drive rv64 secondaries through the SBI HSM `hart_start` transaction.
  /// Unlike the raw drive, this surface has no issue closure: the
  /// composition itself constructs exactly one validated hart-start ECALL
  /// per request, so a caller cannot probe the mechanism present and then
  /// doorbell through a substitute closure. The entry point is bound to
  /// the admitted usable-memory inventory before any ECALL: `hart_start`
  /// releases the hart directly at the entry in kernel memory, and kernel
  /// memory is never allocator-usable, so an entry inside a usable region
  /// is exact pre-machine `startupEntryInUsableMemory` evidence rather
  /// than a doorbell into memory the allocator can hand out. Outside the
  /// usable inventory the admitted measured-kernel extent is the positive
  /// proof: an entry beyond its half-open end is exact pre-machine
  /// `startupEntryOutsideKernelImage` evidence, while the missing extent
  /// artifact is `kernelImageExtentNotAdmitted`. The context remains
  /// caller evidence exactly as the transaction defines it; `invoke` is
  /// the architecture's ECALL primitive taking a0, a1, a2, a6 and a7 in that
  /// order and returning the a0 error word, performing exactly one ECALL
  /// per invocation. The evidence closures are the same non-destructive
  /// per-processor publication readers the raw drive consumes.
  @_semantics("tarwin.context.any")
  public mutating func driveRV64SBIHartStartup(
    controller: inout CPUStartupController,
    entryPoint: UInt64,
    contextID: UInt64,
    invoke: (UInt64, UInt64, UInt64, UInt64, UInt64) -> UInt64,
    securityEvidence: (CPUStartupRequest) -> CPUStartupSecurityFeatureSet?,
    kernelEntryEvidence: (CPUStartupRequest) -> Bool,
    now: () -> UInt64
  ) -> Result<
    SecondaryCPUStartupDriveReport,
    SecondaryStartupCompositionFailure<RV64SBIHartStartFailure>
  > {
    if let refusal = secondaryStartupDriveRefusal(controller) {
      return .failure(.composition(refusal))
    }
    guard controller.transport == .sbiHartStart else {
      return .failure(
        .composition(
          .startupTransportMismatch(
            required: .sbiHartStart, presented: controller.transport)))
    }
    guard rv64SBIHSMAdmitted else {
      return .failure(.composition(.sbiHSMNotAdmitted))
    }
    if let refusal = startupEntryOverlapRefusal(entryPoint: entryPoint) {
      return .failure(.composition(refusal))
    }
    return driveValidatedSecondaryStartup(
      controller: &controller,
      issue: { request -> Result<Void, RV64SBIHartStartFailure> in
        switch RV64SBIHartStartTransaction.start(
          request: request, entryPoint: entryPoint, contextID: contextID, invoke: invoke)
        {
        case .success: return .success(())
        case .failure(let failure): return .failure(failure)
        }
      },
      securityEvidence: securityEvidence,
      kernelEntryEvidence: kernelEntryEvidence,
      now: now)
  }

  /// Activate machine security over exactly the published population. The
  /// reduction must answer its machine-wide capability evidence here: an
  /// incomplete reduction cannot produce one, and a reduction admitted over
  /// a different population than the published one is exact evidence that
  /// the machine's security answer does not describe its processors.
  @unsafe public mutating func activateMachineSecurity<Evidence: MachineCapabilityEvidence>(
    reduction: ProcessorCapabilityReduction<Evidence>
  ) -> Result<Evidence, EarlyBootCompositionFailure> {
    guard bootInfo != nil else { return .failure(.ordering(.handoffNotAdmitted)) }
    guard usableMemoryBytes != nil else {
      return .failure(.ordering(.memoryInventoryNotEstablished))
    }
    guard let published = publishedProcessorCount else {
      return .failure(.ordering(.processorPopulationNotPublished))
    }
    if let stateMemory = reduction.stateMemory,
      let refusal = capabilityStateOverlapFailure(memory: stateMemory)
    { return .failure(refusal) }
    guard reduction.population == published else {
      return .failure(
        .capabilityPopulationMismatch(
          publishedProcessors: published, capabilityPopulation: reduction.population))
    }
    let evidence: Evidence
    switch reduction.machineEvidence() {
    case .failure(let failure):
      return .failure(.capabilityEvidence(failure))
    case .success(let reduced):
      evidence = reduced
    }
    guard reduction.compositionAdmissionIdentity != nil else {
      return .failure(.capabilityReductionNotAdmitted)
    }
    let stateMemoryMatches =
      reduction.stateMemory == admittedCapabilityReductionIdentity?.stateMemory
    let populationMatches =
      reduction.population == admittedCapabilityReductionIdentity?.population
    let admissionEvidenceMatches =
      reduction.compositionAdmissionIdentity == admittedCapabilityReductionIdentity
    guard stateMemoryMatches && populationMatches && admissionEvidenceMatches else {
      return .failure(
        .capabilityReductionEvidenceMismatch(
          stateMemoryMatches: stateMemoryMatches, populationMatches: populationMatches))
    }
    guard case .success = ordering.activateMachineSecurity() else {
      return .failure(.ordering(.machineSecurityAlreadyActivated))
    }
    machineSecurityActivated = true
    return .success(evidence)
  }

  /// Establish the kernel heap as the composition's terminal transition.
  /// The usable-memory total is the inventory's own computed evidence, the
  /// same number the heap's sizing policy is defined over; the caller
  /// supplies only the randomized allocator-range draw and the page size.
  /// The boot seed must already have moved to kernel randomness through its
  /// exact-once handout: without that transfer the supplied range draw has
  /// no seed-ownership evidence behind it. The measured-boot artifact must
  /// likewise already exist: a machine whose live PCRs were never proven
  /// against the handed log has no measured-boot authority for the kernel
  /// heap that makes the boot usable. The measured-kernel extent is the
  /// remaining ownership input: the same length that is physically reserved
  /// is the length of the zero-based image extent at the immutable virtual
  /// base, so only then can the composition prove the randomized allocator
  /// range disjoint from kernel memory before consuming the one-shot heap
  /// transition.
  public mutating func establishHeap(
    allocatorRangeBase: UInt64,
    allocatorRangeLength: UInt64,
    pageSize: UInt64
  ) -> Result<KernelHeapLayout, EarlyBootCompositionFailure> {
    guard let info = bootInfo else { return .failure(.ordering(.handoffNotAdmitted)) }
    guard let usable = usableMemoryBytes else {
      return .failure(.ordering(.memoryInventoryNotEstablished))
    }
    guard publishedProcessorCount != nil else {
      return .failure(.ordering(.processorPopulationNotPublished))
    }
    guard heapLayout == nil else { return .failure(.ordering(.heapAlreadyEstablished)) }
    guard bootEntropyAdmitted else { return .failure(.bootEntropyNotAdmitted) }
    guard bootSeedConsumed else { return .failure(.bootSeedNotTaken) }
    guard measuredBootEvidence != nil else { return .failure(.measuredBootNotAdmitted) }
    guard let kernelImageExtent else { return .failure(.kernelImageExtentNotAdmitted) }
    if let refusal = ordering.heapOrderingFailure { return .failure(.ordering(refusal)) }
    guard kernelBootSetInventory != nil else { return .failure(.bootSetInventoryNotAdmitted) }
    guard let bootSetBytes = measuredBootSetBytes,
      let bootSetFingerprint = measuredBootSetFingerprint,
      let currentBootSetFingerprint = bootMeasurementSHA256(bootSetBytes),
      compositionSameMemoryMapFingerprint(bootSetFingerprint, currentBootSetFingerprint)
    else { return .failure(.measuredBootSetMutated) }
    // Only after every ordering refusal has been ruled out does the terminal
    // transition require the independent handoff-instant artifact. Keeping
    // this check here preserves the more exact phase-ordering evidence of an
    // incomplete boot while still making an evidenceless entry unable to
    // complete the composition.
    guard let kernelEntryAdmission else { return .failure(.kernelEntryNotAdmitted) }
    guard let publishedFamily = publishedProcessorFamily,
      let publishedBootHardwareID = publishedBootHardwareID
    else { return .failure(.ordering(.processorPopulationNotPublished)) }
    guard kernelEntryAdmission.family == publishedFamily else {
      return .failure(
        .kernelEntryFamilyMismatch(entry: kernelEntryAdmission.family, published: publishedFamily))
    }
    if let entryBootHardwareID = kernelEntryAdmission.bootHardwareID,
      entryBootHardwareID != publishedBootHardwareID
    {
      return .failure(
        .kernelEntryBootProcessorMismatch(
          entryBootHardwareID: entryBootHardwareID,
          publishedBootHardwareID: publishedBootHardwareID))
    }
    if publishedFamily == .rv64 {
      // A machine can pass tarboot's AIA admission yet still leave the
      // runtime composition without the exact width the soft-reboot
      // trampoline must erase. Make that width terminal heap evidence rather
      // than an optional fact a later update path might forget to preserve.
      guard let interruptFile = rv64BootInterruptFile else {
        return .failure(.rv64BootInterruptFileNotAdmitted)
      }
      guard interruptFile.bootHardwareID == publishedBootHardwareID else {
        return .failure(
          .rv64BootInterruptFileBootProcessorMismatch(
            artifactBootHardwareID: interruptFile.bootHardwareID,
            publishedBootHardwareID: publishedBootHardwareID))
      }
    }
    switch KernelHeapLayout.plan(
      usableMemoryBytes: usable,
      allocatorRangeBase: allocatorRangeBase,
      allocatorRangeLength: allocatorRangeLength,
      pageSize: pageSize)
    {
    case .success:
      break
    case .failure(let failure):
      return .failure(.ordering(.invalidHeapLayout(failure)))
    }
    // The allocator range and kernel image are independently randomized
    // upper-half virtual extents. Layout validation proves only the range's
    // arithmetic and size; disjointness from the measured image is separate
    // ownership evidence and must exist before the one-shot heap phase is
    // consumed. Adjacency is valid: overlap bytes, not nearby positions,
    // are what would give two owners the same virtual memory.
    if bootOwnershipOverlap(
      allocatorRangeBase, allocatorRangeLength,
      info.kernelVirtual, kernelImageExtent.length) != 0
    {
      return .failure(
        .allocatorRangeOverlapsKernelImage(
          allocatorBase: allocatorRangeBase, allocatorLength: allocatorRangeLength,
          kernelBase: info.kernelVirtual, kernelLength: kernelImageExtent.length))
    }
    // The preflight plan above is deterministic, so reaching the ordering
    // transition here either produces that same layout or preserves the more
    // exact one-shot ordering refusal. No mapping or phase state changes
    // during the overlap proof itself.
    switch ordering.establishHeap(
      usableMemoryBytes: usable,
      allocatorRangeBase: allocatorRangeBase,
      allocatorRangeLength: allocatorRangeLength,
      pageSize: pageSize)
    {
    case .success(let layout):
      heapLayout = layout
      return .success(layout)
    case .failure(let failure):
      return .failure(.ordering(failure))
    }
  }
}
