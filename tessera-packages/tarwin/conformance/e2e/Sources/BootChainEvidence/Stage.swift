/// The steps of the boot chain in the order section 6 of the Tarwin
/// specification fixes them. A boot reaches a stage only after every stage
/// before it; the first stage it does not reach is its boundary.
public enum BootStage: String, CaseIterable, Sendable, Comparable {
  /// Section 6.1: firmware starts tarboot's image.
  case firmwareStart = "firmware-start"
  /// tarboot binds the firmware's boot services.
  case bootServices = "boot-services"
  /// Section 5.2: the firmware meets the platform requirements tarboot checks
  /// before anything else (UEFI revision, Secure Boot, ACPI tables).
  case firmwareAdmission = "firmware-admission"
  /// Section 6.2 steps 1 and 2: protected boot configuration and slot.
  case slotSelection = "slot-selection"
  /// Section 6.2 step 3: the slot's boot set is loaded.
  case bootSetLoad = "boot-set-load"
  /// Section 6.2 step 3: signature and security version.
  case authentication = "authentication"
  /// Section 6.2 step 4: PCR 8 and PCR 9.
  case measurement = "measurement"
  /// Section 6.2 step 5: kernel image placed.
  case kernelPlacement = "kernel-placement"
  /// Section 6.2 step 7: firmware boot services exited.
  case firmwareExit = "firmware-exit"
  /// Section 6.6: the kernel's entry point runs with the boot information block.
  case kernelEntry = "kernel-entry"
  /// Sections 7.6 and 13.14: the kernel runs at its randomized virtual base
  /// on its own tables, with its trap vectors installed.
  case kernelBootstrap = "kernel-bootstrap"
  /// Section 6.1: boot-critical drivers, memory and scheduler are up.
  case kernelCore = "kernel-core"
  /// Section 6.1: the early processes from the boot set run.
  case earlyProcesses = "early-processes"
  /// Section 6.1: the system image is mounted.
  case systemImage = "system-image"
  /// Section 6.1: init has started the system services.
  case systemServices = "system-services"

  private var order: Int { Self.allCases.firstIndex(of: self)! }

  public static func < (a: Self, b: Self) -> Bool { a.order < b.order }

  /// The stage after this one, or nil for the last.
  public var next: BootStage? {
    let all = Self.allCases
    let index = order + 1
    return index < all.count ? all[index] : nil
  }
}

/// Why a boot stopped at its boundary.
public enum BoundaryReason: String, CaseIterable, Sendable, Comparable {
  /// The guest never reported: firmware did not start the image, or it hung.
  case noReport = "no-report"
  /// tarboot refused the firmware's system or boot-services tables.
  case bootServicesRefused = "boot-services-refused"
  /// The firmware does not publish a consistent Secure Boot state (its
  /// `SecureBoot`, `SetupMode` and `AuditMode` variables).
  case firmwareModeUnreadable = "firmware-mode-unreadable"
  /// The firmware's UEFI revision is below the section 5.2 minimum.
  case uefiRevisionBelowMinimum = "uefi-revision-below-minimum"
  /// Secure Boot is not enforcing.
  case secureBootNotEnforcing = "secure-boot-not-enforcing"
  /// The firmware is in setup mode.
  case firmwareInSetupMode = "firmware-in-setup-mode"
  /// The firmware published no ACPI root table.
  case acpiTablesAbsent = "acpi-tables-absent"
  /// The firmware memory map could not be taken.
  case memoryMapUnavailable = "memory-map-unavailable"
  /// No ACPI version could be established from the firmware's tables.
  case acpiVersionUnavailable = "acpi-version-unavailable"
  /// The firmware's ACPI tables are older than the section 5.2 minimum.
  case acpiVersionBelowMinimum = "acpi-version-below-minimum"
  /// tarboot refused the firmware for a reason the observations do not name.
  case firmwareRefused = "firmware-refused"
  /// The guest stopped reporting between two stages.
  case reportEnded = "report-ended"
  /// The tree has no producer for this architecture's kernel image.
  case kernelImageUnbuildable = "kernel-image-unbuildable"
  /// The signed boot set assembles, but the tree has no boot image that
  /// enters a kernel on this architecture.
  case noKernelEntryPath = "no-kernel-entry-path"
  /// No firmware enforcing Secure Boot exists for this architecture's QEMU
  /// machine, so the Secure Boot chain was not started.
  case secureFirmwareUnavailable = "secure-firmware-unavailable"
  /// The tree's kernel-entering boot image does not build.
  case bootImageUnbuildable = "boot-image-unbuildable"
  /// The kernel-entering boot image was built and booted, and its owner's
  /// runner did not confirm the kernel's self-test.
  case kernelSelfTestUnconfirmed = "kernel-self-test-unconfirmed"
  /// The tree's composed kernel image does not build for this architecture.
  case kernelCompositionUnbuildable = "kernel-composition-unbuildable"
  /// The composed kernel links only without some kernel packages, which do
  /// not compile in the kernel profile.
  case kernelCompositionPartial = "kernel-composition-partial"
  /// The complete boot set could not be linked, signed or packed.
  case bootSetUnbuildable = "boot-set-unbuildable"
  /// The boot image printed nothing and its processor is executing outside
  /// the machine's memory (a trap taken before it had vectors or a console).
  case bootImageLeftMemory = "boot-image-left-memory"
  /// tarboot stopped the boot without a section 35 code.
  case tarbootRefused = "tarboot-refused"
  /// Section 35 `TARWIN-B0001`: the boot set's signature is invalid.
  case bootSetSignatureInvalid = "boot-set-signature-invalid"
  /// Section 35 `TARWIN-B0002`: the boot set is below the anti-rollback version.
  case bootSetBelowRollbackFloor = "boot-set-below-rollback-floor"
  /// Section 35 `TARWIN-B0003`: the active slot's tries are exhausted.
  case slotTriesExhausted = "slot-tries-exhausted"
  /// Section 35 `TARWIN-B0004`: a mandatory hardware feature is missing.
  case mandatoryHardwareMissing = "mandatory-hardware-missing"
  /// tarboot installed the kernel; the kernel published no stage, so nothing
  /// shows its entry point ran.
  case kernelStageUnpublished = "kernel-stage-unpublished"
  /// The kernel admitted the handoff and built its tables, and did not get
  /// to its virtual base.
  case kernelStoppedAtPhysicalStage = "kernel-stopped-at-physical-stage"
  /// The kernel runs at its virtual base and did not finish its bootstrap
  /// (startup ranges, direct map, trap vectors, processor admission).
  case kernelStoppedAtVirtualStage = "kernel-stopped-at-virtual-stage"
  /// The kernel finished its bootstrap and did not finish its memory stage
  /// (page allocator, kernel regions, placed stacks and control block).
  case kernelStoppedAtEstablishedStage = "kernel-stopped-at-established-stage"
  /// The kernel finished its memory stage and did not finish its scheduler
  /// stage (the boot processor's clock, local timer and run queue).
  case kernelStoppedAtMemoryStage = "kernel-stopped-at-memory-stage"
  /// The kernel finished its scheduler stage and did not finish its heap
  /// stage (the kernel heap of section 14 and its startup check).
  case kernelStoppedAtScheduledStage = "kernel-stopped-at-scheduled-stage"
  /// The kernel finished its heap stage and did not finish its processors
  /// stage (every processor firmware describes started and online).
  case kernelStoppedAtHeapStage = "kernel-stopped-at-heap-stage"
  /// The kernel took an exception while bootstrapping.
  case kernelException = "kernel-exception"
  /// The preemption probe finished the composition's stages, and its two threads
  /// were not seen preempting each other (sections 12.9 and 17).
  case preemptionUnobserved = "preemption-unobserved"
  /// The panic probe took no exception: the fault it provokes never happened.
  case probeFaultNotTaken = "probe-fault-not-taken"
  /// The panic probe faulted, and the boot that followed published no panic
  /// cause: the record was not written, not kept across the reset or not
  /// read back, or the machine did not reset (sections 30.1 and 28.4).
  case panicRecordUnrecovered = "panic-record-unrecovered"
  /// The observation probe panicked and found its record, and the record's
  /// tails did not hold its log entries ending in the cause and records of
  /// both trace classes (sections 28.1, 28.2 and 28.4).
  case panicTailsUnrecovered = "panic-tails-unrecovered"
  /// The lockup probe's boot after the reset did not publish the hard-lockup
  /// panic the wedged processor had to cause (section 30.2 item 2).
  case hardLockupUnobserved = "hard-lockup-unobserved"
  /// The shootdown probe finished the composition's stages, and memory of
  /// the heap's large range was not read on every processor through the
  /// remote-call mechanism before it was freed (section 18.3).
  case crossProcessorUnobserved = "cross-processor-unobserved"
  /// The kernel published a stage this harness does not know.
  case kernelStageUnknown = "kernel-stage-unknown"
  /// Everything the booted image implements passed; nothing in the tree
  /// continues the chain past this stage.
  case chainEnds = "chain-ends"

  public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}

/// Where one boot stopped: the last stage it reached, the stage it did not,
/// and why. A boot that reached the last stage has no boundary.
public struct ChainResult: Equatable, Sendable {
  public var reached: BootStage?
  public var boundary: BootStage?
  public var reasons: [BoundaryReason]

  public init(reached: BootStage?, boundary: BootStage?, reasons: [BoundaryReason]) {
    self.reached = reached
    self.boundary = boundary
    self.reasons = reasons.sorted()
  }

  public var complete: Bool { boundary == nil }
}
