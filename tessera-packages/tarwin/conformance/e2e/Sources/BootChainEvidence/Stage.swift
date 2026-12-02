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
  /// The tree's kernel-entering boot image does not build.
  case bootImageUnbuildable = "boot-image-unbuildable"
  /// The kernel-entering boot image was built and booted, and its owner's
  /// runner did not confirm the kernel's self-test.
  case kernelSelfTestUnconfirmed = "kernel-self-test-unconfirmed"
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
