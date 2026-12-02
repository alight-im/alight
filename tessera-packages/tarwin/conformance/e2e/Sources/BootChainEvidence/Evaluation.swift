/// The platform minimums of section 5.2 that explain a firmware refusal.
/// tarboot decides the refusal; these only name which requirement the
/// observed firmware misses.
public enum PlatformMinimum {
  /// UEFI 2.9, in the system table's revision encoding.
  public static let uefiRevision: UInt64 = (2 << 16) | 90
  /// ACPI 6.4.
  public static let acpiVersion: (major: UInt64, minor: UInt64) = (6, 4)
}

extension GuestReport {
  /// Where the boot this report describes stopped.
  ///
  /// The verdict at each stage is tarboot's own, as the guest reported it. The
  /// observations (revision, Secure Boot state, tables) only explain a refusal.
  public func chainResult() -> ChainResult {
    guard has("entered") else {
      return ChainResult(reached: nil, boundary: .firmwareStart, reasons: [.noReport])
    }
    guard has("boot-services") else {
      return ChainResult(
        reached: .firmwareStart, boundary: .bootServices,
        reasons: [has("boot-services-refused") ? .bootServicesRefused : .reportEnded])
    }
    if has("firmware-admission") {
      // The guest image ends here: the tree has no tarboot image that
      // continues from firmware admission to slot selection.
      return ChainResult(
        reached: .firmwareAdmission, boundary: .slotSelection, reasons: [.chainEnds])
    }
    guard has("firmware-admission-refused") else {
      return ChainResult(
        reached: .bootServices, boundary: .firmwareAdmission, reasons: [.reportEnded])
    }
    var reasons: [BoundaryReason] = []
    if has("firmware-mode-unreadable") { reasons.append(.firmwareModeUnreadable) }
    if let revision = value("uefi-revision"), revision < PlatformMinimum.uefiRevision {
      reasons.append(.uefiRevisionBelowMinimum)
    }
    if value("secure-boot") == 0 { reasons.append(.secureBootNotEnforcing) }
    if value("setup-mode") == 1 { reasons.append(.firmwareInSetupMode) }
    if value("acpi-rsdp") == 0 { reasons.append(.acpiTablesAbsent) }
    if value("memory-map-regions") == 0 { reasons.append(.memoryMapUnavailable) }
    if value("acpi-rsdp") == 1, value("memory-map-regions") != 0, has("acpi-version-unavailable") {
      reasons.append(.acpiVersionUnavailable)
    }
    if let major = value("acpi-major"), let minor = value("acpi-minor"),
      (major, minor) < PlatformMinimum.acpiVersion
    {
      reasons.append(.acpiVersionBelowMinimum)
    }
    if reasons.isEmpty { reasons = [.firmwareRefused] }
    return ChainResult(reached: .bootServices, boundary: .firmwareAdmission, reasons: reasons)
  }
}

/// How an attempt to boot the signed W0 kernel through tarboot's
/// kernel-entering diagnostic image ended.
public enum KernelEntryOutcome: String, CaseIterable, Sendable {
  /// No kernel image can be produced for the architecture.
  case kernelImageUnbuildable = "kernel-image-unbuildable"
  /// The signed boot set was assembled; nothing in the tree boots it.
  case noEntryPath = "no-entry-path"
  /// The kernel-entering boot image failed to build.
  case bootImageUnbuildable = "boot-image-unbuildable"
  /// The image booted; the kernel's self-test was not confirmed.
  case selfTestUnconfirmed = "self-test-unconfirmed"
  /// The image authenticated and entered the kernel, whose self-test (memory,
  /// allocator, run queue on the boot processor) reported success.
  case selfTestPassed = "self-test-passed"

  /// Where that leaves the chain. Before the kernel's self-test is confirmed
  /// no stage is credited: the diagnostic image reports one result for the
  /// whole path from firmware start to the kernel.
  public var chainResult: ChainResult {
    switch self {
    case .kernelImageUnbuildable:
      ChainResult(reached: nil, boundary: .firmwareStart, reasons: [.kernelImageUnbuildable])
    case .noEntryPath:
      ChainResult(reached: nil, boundary: .firmwareStart, reasons: [.noKernelEntryPath])
    case .bootImageUnbuildable:
      ChainResult(reached: nil, boundary: .firmwareStart, reasons: [.bootImageUnbuildable])
    case .selfTestUnconfirmed:
      ChainResult(reached: nil, boundary: .firmwareStart, reasons: [.kernelSelfTestUnconfirmed])
    case .selfTestPassed:
      // The W0 boot set holds a kernel and no early processes.
      ChainResult(reached: .kernelCore, boundary: .earlyProcesses, reasons: [.chainEnds])
    }
  }
}
