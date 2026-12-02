import TarwinSecurity

/// §27.4's kernel-profile hardening word for probe code. The bits are the
/// architecture-independent outcomes owned by tarwin-security; this policy
/// decides which of those outcomes a signed probe may omit. A probe executes
/// kernel code, so the word is not a per-probe request: it must at least name
/// the mandatory kernel hardening for its target, may name optional hardware
/// outcomes the target actually uses, and may not name unassigned or
/// architecturally impossible outcomes.
public enum ProbeHardeningPolicy {
  public static let knownMask: UInt64 = KernelHardening.userExecutionPrevention.rawValue
    | KernelHardening.userAccessPrevention.rawValue
    | KernelHardening.forwardEdgeIntegrity.rawValue
    | KernelHardening.backwardEdgeIntegrity.rawValue
    | KernelHardening.codePointerAuthentication.rawValue
    | KernelHardening.memoryTagging.rawValue
    | KernelHardening.readOnlyAfterInitialization.rawValue
    | KernelHardening.protectedDataGating.rawValue
    | KernelHardening.heapTypeIsolation.rawValue
    | KernelHardening.heapZeroInitialization.rawValue
    | KernelHardening.stackProtector.rawValue
    | KernelHardening.heapQuarantine.rawValue
    | KernelHardening.addressRandomization.rawValue
    | KernelHardening.userModeInstructionPrevention.rawValue
    | KernelHardening.faultingPointerAuthentication.rawValue
    | KernelHardening.hardwareShadowStack.rawValue
    | KernelHardening.protectedDataPermissionOverlay.rawValue
    | KernelHardening.enhancedUserAccessSeparation.rawValue

  /// Hardening outcomes section 25.2 requires independent of optional CPU
  /// hardware. These exactly mirror `requiredKernelHardening` before optional
  /// AArch64 MTE is considered; duplicating the architecture choice here keeps
  /// probe manifest validation available when only the signed target word is
  /// present, while `requiredWord` below remains the feature-complete helper.
  public static func minimumWord(for architecture: ProbeArchitecture) -> UInt64 {
    // OptionSet array literals allocate in Swift even when every element is
    // constant. Build the fixed word bit-by-bit so the kernel-profile compile
    // remains allocation-free rather than merely equivalent on host builds.
    var required = KernelHardening.userExecutionPrevention
    required.insert(.userAccessPrevention)
    required.insert(.forwardEdgeIntegrity)
    required.insert(.backwardEdgeIntegrity)
    required.insert(.readOnlyAfterInitialization)
    required.insert(.protectedDataGating)
    required.insert(.heapTypeIsolation)
    required.insert(.heapZeroInitialization)
    required.insert(.stackProtector)
    required.insert(.addressRandomization)
    switch architecture {
    case .aarch64:
      required.insert(.codePointerAuthentication)
    case .x64:
      required.insert(.heapQuarantine)
      required.insert(.userModeInstructionPrevention)
    case .rv64:
      required.insert(.heapQuarantine)
    }
    return required.rawValue
  }

  private static func allowedMask(for architecture: ProbeArchitecture) -> UInt64 {
    switch architecture {
    case .aarch64:
      // Section 25.2 permits quarantine in addition to MTE on AArch64.
      // UMIP is an x64 control-register protection and has no meaning there.
      return knownMask & ~KernelHardening.userModeInstructionPrevention.rawValue
    case .x64:
      // Code-pointer signing, allocation tagging, FPAC and a supplemental
      // architectural shadow-stack bit have no x64 mechanism in the security
      // package's outcome table; CET is already backward-edge integrity.
      return knownMask & ~(KernelHardening.codePointerAuthentication.rawValue
        | KernelHardening.memoryTagging.rawValue
        | KernelHardening.faultingPointerAuthentication.rawValue
        | KernelHardening.hardwareShadowStack.rawValue)
    case .rv64:
      // rv64 has none of the architecture-specific optional mechanisms named
      // by the current outcome word. Zicfiss is backward-edge integrity.
      return knownMask & ~(KernelHardening.codePointerAuthentication.rawValue
        | KernelHardening.memoryTagging.rawValue
        | KernelHardening.userModeInstructionPrevention.rawValue
        | KernelHardening.faultingPointerAuthentication.rawValue
        | KernelHardening.hardwareShadowStack.rawValue
        | KernelHardening.protectedDataPermissionOverlay.rawValue
        | KernelHardening.enhancedUserAccessSeparation.rawValue)
    }
  }

  /// Whether `word` is a plausible complete kernel-probe hardening word for
  /// the target: every mandatory outcome present, no unknown bits, and no
  /// outcome the architecture cannot provide. Exact equality with the active
  /// kernel word remains a separate manifest comparison.
  public static func validWord(_ word: UInt64, architecture: ProbeArchitecture) -> Bool {
    let minimum = minimumWord(for: architecture)
    return word & ~allowedMask(for: architecture) == 0 && word & minimum == minimum
  }

  private static func cpuArchitecture(_ architecture: ProbeArchitecture) -> CpuArchitecture {
    switch architecture {
    case .aarch64: return .aarch64
    case .x64: return .x64
    case .rv64: return .rv64
    }
  }

  /// The exact hardening word for one supported target CPU feature set. This
  /// is the compile-service composition path: it uses tarwin-security's CPU
  /// admission and optional-hardware rules rather than letting probe source
  /// choose a word. Unsupported or incompletely described CPUs produce nil.
  public static func requiredWord(
    for architecture: ProbeArchitecture, features: CpuFeatures
  ) -> UInt64? {
    requiredKernelHardening(cpuArchitecture(architecture), features: features)?.rawValue
  }

  /// Validate a signed/attach-time word against the exact target feature set.
  /// The structural validity check is redundant when the security package's
  /// required-word calculation succeeds, but keeping both sides explicit makes
  /// an impossible optional bit fail closed even if the hardening table grows.
  public static func word(
    _ word: UInt64, matches architecture: ProbeArchitecture, features: CpuFeatures
  ) -> Bool {
    guard validWord(word, architecture: architecture),
      let required = requiredWord(for: architecture, features: features)
    else { return false }
    return word == required
  }
}
