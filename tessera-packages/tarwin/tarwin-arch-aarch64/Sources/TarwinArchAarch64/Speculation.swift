/// Process-boundary prediction policy for Tarwin §25.8.
///
/// Job identities are kernel object identifiers, so zero is never valid
/// evidence that two threads share a job. Unknown or malformed identities are
/// treated as a boundary: the conservative result costs one barrier, while a
/// false negative can leak branch-prediction state across mutually distrusting
/// processes. "Share a job" means the same job object, not merely a common
/// ancestor in the job tree; every process otherwise shares the root job and
/// the mitigation would never run.
@_semantics("tarwin.context.any")
public func armProcessPredictionBarrierRequired(fromJob: UInt64, toJob: UInt64) -> Bool {
  if fromJob == 0 || toJob == 0 { return true }
  return fromJob != toJob
}

#if arch(arm64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_extern(c, "tarwin_aarch64_context_switch_process")
  @_semantics("tarwin.context.any")
  private func armContextSwitchProcess(_ save: UInt64, _ restore: UInt64)

  @_extern(c, "tarwin_aarch64_context_switch_process_gcs")
  @_semantics("tarwin.context.any")
  private func armContextSwitchProcessGCS(_ save: UInt64, _ restore: UInt64)

  /// Switch machine contexts across a process boundary when the two owning
  /// jobs differ. This is the scheduler-facing composition of the ordinary
  /// primitive and the §25.8 barrier: the architecture layer cannot know job
  /// membership itself, so the caller supplies both job object identifiers
  /// and remains responsible for choosing matching user roots/ASIDs. Invalid
  /// or unknown job identity fails closed by taking the barrier form.
  // Invariant: Passes the caller's two machine-context addresses unchanged to
  // the context switch; the caller of this `@unsafe` function vouches that both
  // are valid, pinned context blocks and that `restore` is not running on
  // another CPU.
  @_semantics("tarwin.context.any")
  @unsafe public func switchArmMachineContextBetweenJobs(
    save: UInt64, restore: UInt64, fromJob: UInt64, toJob: UInt64
  ) {
    if armProcessPredictionBarrierRequired(fromJob: fromJob, toJob: toJob) {
      armContextSwitchProcess(save, restore)
    } else {
      unsafe switchArmMachineContext(save: save, restore: restore)
    }
  }

  /// The FEAT_GCS form of `switchArmMachineContextBetweenJobs`. Select it
  /// only under the same machine-wide GCS proof and consistent-use contract
  /// as `switchArmMachineContextGCS`.
  // Invariant: Passes the caller's two machine-context addresses unchanged to
  // the context switch; the caller of this `@unsafe` function vouches that both
  // are valid, pinned context blocks and that `restore` is not running on
  // another CPU.
  @_semantics("tarwin.context.any")
  @unsafe public func switchArmMachineContextBetweenJobsGCS(
    save: UInt64, restore: UInt64, fromJob: UInt64, toJob: UInt64
  ) {
    if armProcessPredictionBarrierRequired(fromJob: fromJob, toJob: toJob) {
      armContextSwitchProcessGCS(save, restore)
    } else {
      unsafe switchArmMachineContextGCS(save: save, restore: restore)
    }
  }
#endif

// MARK: - User-to-kernel branch-history mitigation (Tarwin §18.4, §25.8)

/// The per-CPU word the exception-entry assembly reads at
/// `ArmPerCPUExceptionLayout.speculation`. Bits 7:0 select the form and bits
/// 23:8 carry the iteration count of the branch loop; every other bit is zero.
/// The value has no public raw initializer: only the forms below exist, so a
/// composition cannot publish a word the entry would interpret differently.
public struct ArmEntrySpeculationControl: Equatable, Sendable {
  public let rawValue: UInt64
  @_semantics("tarwin.context.any")
  private init(rawValue: UInt64) { self.rawValue = rawValue }

  /// The CPU declares architecturally (CSV2_3 or ECBHB), or the train's table
  /// records, that user-trained branch history cannot steer kernel branches.
  public static let none = Self(rawValue: 0)
  /// FEAT_CLRBHB: one `clrbhb` instruction followed by a context
  /// synchronization event.
  public static let clearInstruction = Self(rawValue: 1)
  /// SMCCC_ARCH_WORKAROUND_3 through the SMC conduit. Selected only with
  /// firmware evidence that the call is implemented for this CPU. The entry
  /// issues `smc`: Tarwin runs at EL2, where `hvc` would trap to itself.
  public static let firmwareWorkaround3 = Self(rawValue: 3)

  /// The architected sequence of `iterations` taken branches that overwrites
  /// the branch history buffer. Zero iterations is not a mitigation.
  @_semantics("tarwin.context.any")
  public static func branchLoop(iterations: UInt16) -> Self? {
    iterations == 0 ? nil : Self(rawValue: 2 | UInt64(iterations) << 8)
  }

  @_semantics("tarwin.context.any")
  public var loopIterations: UInt16? {
    rawValue & 0xff == 2 ? UInt16(truncatingIfNeeded: rawValue >> 8) : nil
  }
}

/// Why a CPU cannot be given a conforming §25.8 user-to-kernel transition.
/// Section 1.4 rule 5 applies: such a CPU is not supported, rather than run
/// with a weaker boundary.
public enum ArmSpeculationRejection: UInt8, Equatable, Sendable {
  /// ID_AA64PFR0.CSV3 is zero: data loaded under speculation with a
  /// permission fault may be used, and Tarwin keeps the kernel mapped through
  /// TTBR1 while user code runs.
  case speculativeFaultedLoads = 0
  /// ID_AA64PFR0.CSV2 is zero: branch targets trained in one context steer
  /// another, which needs a predictor flush on every entry and switch.
  case crossContextBranchTargets = 1
  /// The CPU is exposed to branch-history injection, is not in the train's
  /// table, has no FEAT_CLRBHB and its firmware offers no workaround.
  case unknownBranchHistoryExposure = 2
}

public enum ArmSpeculationAdmission: Equatable, Sendable {
  case mitigated(ArmEntrySpeculationControl)
  case unsupported(ArmSpeculationRejection)
}

/// One row of the CPU-model table: MIDR implementer and part number (every
/// variant and revision), and the entry mitigation that model requires.
public struct ArmSpeculationModel: Equatable, Sendable {
  public let implementer: UInt8
  public let part: UInt16
  /// Branch-loop iterations; zero records a model known not to be exposed.
  public let loopIterations: UInt16

  @_semantics("tarwin.context.any")
  public func matches(midr: UInt64) -> Bool {
    UInt8(truncatingIfNeeded: midr >> 24) == implementer
      && UInt16(truncatingIfNeeded: midr >> 4) & 0xfff == part
  }
}

/// The aarch64 half of the table of CPU models and their required
/// mitigations that §25.8 says the kernel keeps, versioned with the train.
/// `tarwin-security` decides which mitigation classes a model requires; this
/// table holds what only the architecture package can know, the entry
/// sequence that implements branch-history clearing on each model. Loop counts are the vendors'
/// published branch-history-buffer lengths for each core. A model absent
/// from the table is not assumed safe: see `armSpeculationAdmission`.
public enum ArmSpeculationModelTable {
  public static let train: (year: UInt8, month: UInt8, revision: UInt8) = (26, 11, 1)
  public static let count = 23

  @_semantics("tarwin.context.any")
  public static func model(at index: Int) -> ArmSpeculationModel? {
    @_semantics("tarwin.context.any")
    func arm(_ part: UInt16, _ k: UInt16) -> ArmSpeculationModel {
      ArmSpeculationModel(implementer: 0x41, part: part, loopIterations: k)
    }
    switch index {
    // In-order cores: no branch history shared across the boundary.
    case 0: return arm(0xd46, 0)  // Cortex-A510
    case 1: return arm(0xd80, 0)  // Cortex-A520
    case 2: return arm(0xd07, 8)  // Cortex-A57
    case 3: return arm(0xd08, 8)  // Cortex-A72
    case 4: return arm(0xd0b, 24)  // Cortex-A76
    case 5: return arm(0xd0e, 24)  // Cortex-A76AE
    case 6: return arm(0xd0d, 24)  // Cortex-A77
    case 7: return arm(0xd0c, 24)  // Neoverse N1
    case 8: return ArmSpeculationModel(implementer: 0x51, part: 0x804, loopIterations: 24)  // Kryo 4xx Gold
    case 9: return arm(0xd41, 32)  // Cortex-A78
    case 10: return arm(0xd42, 32)  // Cortex-A78AE
    case 11: return arm(0xd4b, 32)  // Cortex-A78C
    case 12: return arm(0xd44, 32)  // Cortex-X1
    case 13: return arm(0xd47, 32)  // Cortex-A710
    case 14: return arm(0xd48, 32)  // Cortex-X2
    case 15: return arm(0xd49, 32)  // Neoverse N2
    case 16: return arm(0xd40, 32)  // Neoverse V1
    case 17: return arm(0xd4d, 38)  // Cortex-A715
    case 18: return arm(0xd81, 38)  // Cortex-A720
    case 19: return arm(0xd4e, 132)  // Cortex-X3
    case 20: return arm(0xd4f, 132)  // Neoverse V2
    case 21: return ArmSpeculationModel(implementer: 0xc0, part: 0xac3, loopIterations: 11)  // Ampere-1
    case 22: return arm(0xd4c, 32)  // Cortex-X1C
    default: return nil
    }
  }

  @_semantics("tarwin.context.any")
  public static func lookup(midr: UInt64) -> ArmSpeculationModel? {
    var index = 0
    while index < count {
      if let model = model(at: index), model.matches(midr: midr) { return model }
      index += 1
    }
    return nil
  }
}

/// Resolve one CPU's user-to-kernel mitigation from its own identification
/// registers. Run on (or with the registers of) every CPU: heterogeneous
/// systems resolve a different word per core, and one unsupported core makes
/// the machine unsupported (§5.1).
///
/// Order of evidence: architectural immunity (CSV2_3, ECBHB) first, then the
/// architected clearing instruction, then the model table, then firmware.
/// The table precedes firmware because a table row needs no SMC on the
/// system-call path; firmware is the only answer for a model the train's
/// table does not know.
@_semantics("tarwin.context.any")
public func armSpeculationAdmission(
  midr: UInt64, pfr0: UInt64, mmfr1: UInt64, isar2: UInt64,
  firmware: ArmSpeculationFirmwareAnswer
) -> ArmSpeculationAdmission {
  let csv2 = pfr0 >> 56 & 15
  let csv3 = pfr0 >> 60 & 15
  if csv3 == 0 { return .unsupported(.speculativeFaultedLoads) }
  if csv2 == 0 { return .unsupported(.crossContextBranchTargets) }
  if csv2 >= 3 { return .mitigated(.none) }  // FEAT_CSV2_3
  if mmfr1 >> 40 & 15 >= 1 { return .mitigated(.none) }  // FEAT_ECBHB
  if isar2 >> 28 & 15 >= 1 { return .mitigated(.clearInstruction) }  // FEAT_CLRBHB
  if let model = ArmSpeculationModelTable.lookup(midr: midr) {
    guard let loop = ArmEntrySpeculationControl.branchLoop(iterations: model.loopIterations)
    else { return .mitigated(.none) }
    return .mitigated(loop)
  }
  switch firmware {
  case .required: return .mitigated(.firmwareWorkaround3)
  case .unaffected: return .mitigated(.none)
  case .notSupported: return .unsupported(.unknownBranchHistoryExposure)
  }
}

/// What this CPU's firmware answered to
/// `SMCCC_ARCH_FEATURES(SMCCC_ARCH_WORKAROUND_3)`.
public enum ArmSpeculationFirmwareAnswer: UInt8, Equatable, Sendable {
  /// No SMCCC 1.1 conduit, NOT_SUPPORTED, or any unrecognized value.
  case notSupported = 0
  /// Zero: the workaround call is implemented and this CPU needs it.
  case required = 1
  /// One: firmware states this CPU is not affected; the call is not needed.
  case unaffected = 2
}

/// SMCCC function identifiers used to obtain the firmware evidence.
public enum ArmSpeculationFirmwareCall {
  public static let archFeatures: UInt32 = 0x8000_0001
  public static let workaround3: UInt32 = 0x8000_3fff

  /// Decode the 32-bit `SMCCC_ARCH_FEATURES` result for workaround 3. Every
  /// value other than zero and one, including the negative error codes,
  /// fails closed.
  @_semantics("tarwin.context.any")
  public static func answer(featuresResult: UInt64) -> ArmSpeculationFirmwareAnswer {
    switch Int32(truncatingIfNeeded: featuresResult) {
    case 0: return .required
    case 1: return .unaffected
    default: return .notSupported
    }
  }
}
